// The web client of docs/CLIENT-PROTOCOL.md, sections 1 to 5: device setup,
// group founding, membership reconciliation, receiving, and the encrypted
// family feed. One instance per signed-in user in this browser.
//
// Every operation that touches the MLS device state runs under one lock
// (in this tab, and across tabs through the Web Locks API when the browser
// has it), reloads the state if another tab changed it, and saves the state
// after every change. Nothing here logs keys, recovery codes, plaintext or
// ciphertext.

import type { DeviceEntry, DeviceList, GroupMember, WebDevice, WebLinkRequester } from "./pkg/breuer_crypto.js";
import { bytesEqual, concatBytes, fromBase64, toBase64, utf8, uuidToBytes } from "./bytes";
import {
  decodeLinkCode,
  decodePublishedList,
  encodeLinkCode,
  encodePost,
  encodePublishedList,
  parsePost,
  type PostAttachment,
  type PostContent,
} from "./formats";
import type { KV } from "./kv";
import { ConflictError, type MessageRow, type ServerApi } from "./server";
import type { SecretBox } from "./vault";
import type { CryptoModule } from "./wasm";

export interface StoredPost {
  groupId: string;
  /** mls_messages.id: the server order, also used to delete the post */
  messageId: number;
  id: string;
  author: string;
  authorDevice: string;
  body: string;
  attachments: PostAttachment[];
  sentAt: string;
  createdAt: string;
}

export interface Photo {
  bytes: Uint8Array;
  w: number;
  h: number;
  mime: "image/jpeg";
}

/** "new": nobody set up encryption for this person yet; "untrusted": this
 * browser must be approved by another device or the recovery code. */
export type SetupStatus = "new" | "untrusted" | "ready";

export type GroupStatus =
  | { kind: "loading" }
  | { kind: "waiting" }
  | { kind: "ready"; unauthorized: boolean }
  | { kind: "error"; message: string };

export interface OwnDevice {
  id: string;
  platform: string;
  label: string | null;
  createdAt: string;
  current: boolean;
  trusted: boolean;
}

export interface Timing {
  /** catch-up polling while open (realtime may be unavailable) */
  pollMs: number;
  /** membership reconciliation, at most this often per group */
  reconcileMs: number;
  /** random wait before reconciling, to avoid a stampede */
  maxReconcileDelayMs: number;
  /** debounce for writing the encrypted backup */
  backupDelayMs: number;
}

export const DEFAULT_TIMING: Timing = { pollMs: 15_000, reconcileMs: 60_000, maxReconcileDelayMs: 20_000, backupDelayMs: 30_000 };
export const FAST_TIMING: Timing = { pollMs: 1_000, reconcileMs: 2_000, maxReconcileDelayMs: 300, backupDelayMs: 1_000 };

export const KEY_PACKAGE_TARGET = 20;
export const KEY_PACKAGE_LOW = 10;
const PAGE = 100;

export interface E2EEOptions {
  crypto: CryptoModule;
  server: ServerApi;
  kv: KV;
  box: SecretBox;
  userId: string;
  /** shown to the person's other devices and family, e.g. "Chrome, Windows" */
  label: string;
  timing?: Timing;
  /** cross-tab exclusive lock; defaults to the in-tab lock only */
  lock?: <T>(fn: () => Promise<T>) => Promise<T>;
  random?: () => number;
}

interface Meta {
  deviceId: string;
  registered: boolean;
  version: number;
}

interface GroupMeta {
  lastSeenId: number;
  joinedEpoch: number;
  /** "user/device" of members not authorized by their owner's signed device list */
  unauthorized: string[];
  /** welcome of our pending add commit, kept until delivered */
  pendingWelcome?: { welcome: Uint8Array; devices: string[] };
}

interface CachedList {
  version: number;
  bytes: Uint8Array;
  list: DeviceList;
}

export class E2EEError extends Error {
  constructor(
    readonly reason:
      | "not_ready"
      | "already_set_up"
      | "no_backup"
      | "wrong_recovery_code"
      | "identity_mismatch"
      | "link_expired"
      | "link_invalid"
      | "not_in_group"
      | "group_untrusted"
      | "busy"
      | "not_allowed",
  ) {
    super(reason);
    this.name = "E2EEError";
  }
}

const memberKey = (userId: string, deviceId: string) => `${userId}/${deviceId}`;
const pad = (n: number) => String(n).padStart(16, "0");

export class E2EE {
  readonly userId: string;
  status: SetupStatus = "untrusted";

  private c: CryptoModule;
  private server: ServerApi;
  private kv: KV;
  private box: SecretBox;
  private label: string;
  private timing: Timing;
  private lockFn: <T>(fn: () => Promise<T>) => Promise<T>;
  private random: () => number;
  private prefix: string;

  private device: WebDevice | null = null;
  private stateKey: Uint8Array | null = null;
  private loadedVersion = -1;
  private chain: Promise<unknown> = Promise.resolve();

  private families = new Map<string, string>(); // family id -> group id
  private groupStatus = new Map<string, GroupStatus>(); // family id -> status
  private listeners = new Set<() => void>();
  private postsVersion = 0;

  private watched: string[] = [];
  private timers: ReturnType<typeof setInterval>[] = [];
  private unsubscribe: (() => void) | null = null;
  private subscribedGroups = "";
  private reconcileScheduled = new Set<string>();
  private lastReconcile = new Map<string, number>();
  private backupTimer: ReturnType<typeof setTimeout> | null = null;
  private syncing = false;
  private stopped = false;
  identityWarning = false;

  constructor(o: E2EEOptions) {
    this.c = o.crypto;
    this.server = o.server;
    this.kv = o.kv;
    this.box = o.box;
    this.userId = o.userId;
    this.label = o.label.slice(0, 80);
    this.timing = o.timing ?? DEFAULT_TIMING;
    this.lockFn = o.lock ?? ((fn) => fn());
    this.random = o.random ?? Math.random;
    this.prefix = `${o.userId}/`;
  }

  /** Opens the device for this user and works out the setup status. */
  static async open(o: E2EEOptions): Promise<E2EE> {
    const e = new E2EE(o);
    await e.run(() => e.loadStatus());
    return e;
  }

  // ---------------------------------------------------------------------
  // Observers
  // ---------------------------------------------------------------------

  onChange(cb: () => void): () => void {
    this.listeners.add(cb);
    return () => this.listeners.delete(cb);
  }

  private notify() {
    for (const cb of this.listeners) cb();
  }

  get version() {
    return this.postsVersion;
  }

  get deviceId(): string | null {
    return this.device?.deviceId() ?? null;
  }

  familyStatus(familyId: string): GroupStatus {
    return this.groupStatus.get(familyId) ?? { kind: "loading" };
  }

  private setFamilyStatus(familyId: string, s: GroupStatus) {
    const old = this.groupStatus.get(familyId);
    if (JSON.stringify(old) !== JSON.stringify(s)) {
      this.groupStatus.set(familyId, s);
      this.notify();
    }
  }

  // ---------------------------------------------------------------------
  // Locking and persistence
  // ---------------------------------------------------------------------

  private run<T>(fn: () => Promise<T>): Promise<T> {
    const p = this.chain.then(() =>
      this.lockFn(async () => {
        await this.reloadIfChanged();
        return fn();
      }),
    );
    this.chain = p.catch(() => undefined);
    return p;
  }

  private k(name: string) {
    return this.prefix + name;
  }

  private async meta(): Promise<Meta | undefined> {
    return this.kv.get<Meta>(this.k("meta"));
  }

  private async reloadIfChanged() {
    const meta = await this.meta();
    if (!meta) {
      if (this.device) {
        // Another tab wiped this device (it was revoked).
        this.device = null;
        this.stateKey = null;
        this.loadedVersion = -1;
      }
      return;
    }
    if (this.device && meta.version === this.loadedVersion) return;
    const sealedKey = await this.kv.get<Uint8Array>(this.k("statekey"));
    const sealed = await this.kv.get<Uint8Array>(this.k("state"));
    if (!sealedKey || !sealed) return;
    this.stateKey = await this.box.open(sealedKey);
    this.device = this.c.WebDevice.fromSealedState(sealed, this.stateKey);
    this.loadedVersion = meta.version;
  }

  private async save() {
    if (!this.device || !this.stateKey) return;
    const meta = (await this.meta())!;
    await this.kv.set(this.k("state"), this.device.exportSealedState(this.stateKey));
    meta.version += 1;
    await this.kv.set(this.k("meta"), meta);
    this.loadedVersion = meta.version;
  }

  private dev(): WebDevice {
    if (!this.device) throw new E2EEError("not_ready");
    return this.device;
  }

  private async wipeLocal() {
    const keep = await this.kv.entries<unknown>(this.prefix);
    for (const [key] of keep) await this.kv.delete(key);
    this.device = null;
    this.stateKey = null;
    this.loadedVersion = -1;
  }

  // ---------------------------------------------------------------------
  // Section 1: device setup
  // ---------------------------------------------------------------------

  private async loadStatus() {
    const meta = await this.meta();
    if (meta && this.device) {
      const row = await this.server.getDevice(meta.deviceId);
      if ((row && row.revoked_at) || (meta.registered && !row)) {
        // This browser was removed from the person's devices: start over.
        await this.wipeLocal();
      }
    }
    const lists = await this.getLists([this.userId]);
    const own = lists.get(this.userId);
    const rows = await this.server.getDeviceLists([this.userId]);
    if (!rows.length) {
      this.status = "new";
    } else if (
      this.device &&
      this.device.identityPublicKey() &&
      own &&
      this.c.deviceListAuthorizes(own, this.device.deviceId(), this.device.signaturePublicKey())
    ) {
      this.status = "ready";
    } else {
      this.status = "untrusted";
    }
    this.notify();
  }

  /** Re-checks whether this browser is set up (e.g. after another tab finished setup). */
  refreshStatus(): Promise<SetupStatus> {
    return this.run(async () => {
      await this.loadStatus();
      return this.status;
    });
  }

  /** Step 1.1: create this browser's device and register it with the server. */
  private async ensureRegistered() {
    if (!this.device) {
      const deviceId = crypto.randomUUID();
      const device = new this.c.WebDevice(this.userId, deviceId);
      const stateKey = this.c.generateStateKey();
      await this.kv.set(this.k("statekey"), await this.box.seal(stateKey));
      await this.kv.set(this.k("meta"), { deviceId, registered: false, version: 0 } satisfies Meta);
      this.device = device;
      this.stateKey = stateKey;
      await this.save();
    }
    const meta = (await this.meta())!;
    if (!meta.registered) {
      await this.server.insertDevice({
        id: meta.deviceId,
        platform: "web",
        label: this.label,
        mls_signature_key: this.device.signaturePublicKey(),
      });
      meta.registered = true;
      await this.kv.set(this.k("meta"), meta);
    }
  }

  /**
   * First device ever for this person: identity key, device list version 1,
   * recovery code and backup. Returns the recovery code, to be shown once
   * and never stored.
   */
  setupFirstDevice(): Promise<string> {
    return this.run(async () => {
      const existing = await this.server.getDeviceLists([this.userId]);
      if (existing.length) throw new E2EEError("already_set_up");
      await this.ensureRegistered();
      const device = this.dev();
      const idpk = device.identityPublicKey() ?? device.generateIdentity();
      await this.save();
      await this.kv.set(this.k(`pin/${this.userId}`), idpk);
      await this.publishOwnList((entries) => this.withSelf(entries));
      const code = this.c.generateRecoveryCode();
      const backupKey = this.c.backupKeyFromRecoveryCode(code);
      await this.kv.set(this.k("backupkey"), await this.box.seal(backupKey));
      await this.writeBackup(true);
      await this.ensureKeyPackagesLocked();
      this.status = "ready";
      this.notify();
      return code;
    });
  }

  /** Recovery code path: open the backup, take the identity key, sign this device in. */
  restoreWithRecoveryCode(code: string): Promise<void> {
    return this.run(async () => {
      let backupKey: Uint8Array;
      try {
        backupKey = this.c.backupKeyFromRecoveryCode(code);
      } catch {
        throw new E2EEError("wrong_recovery_code");
      }
      const backup = await this.server.getBackup();
      if (!backup) throw new E2EEError("no_backup");
      let opened;
      try {
        opened = this.c.openBackup(backupKey, backup.blob);
      } catch {
        throw new E2EEError("wrong_recovery_code");
      }
      if (opened.user_id !== this.userId) throw new E2EEError("wrong_recovery_code");
      await this.ensureRegistered();
      await this.adoptIdentity(opened.identity_secret_key, backupKey);
      await this.importHistory(opened.history);
      await this.kv.set(this.k("backupver"), backup.version);
    });
  }

  /**
   * New-device side of approval: creates the link request and returns the
   * text for the QR code. `poll` returns the 6-digit code once the other
   * device answered; `confirm` (after the person compared the codes) makes
   * this browser a trusted device.
   */
  async startLink(): Promise<LinkSession> {
    const { requester, requestId, text } = await this.run(async () => {
      await this.ensureRegistered();
      const requester = new this.c.WebLinkRequester(this.dev().deviceId());
      const request = requester.request();
      const requestId = await this.server.createLinkRequest(request);
      return { requester, requestId, text: encodeLinkCode(requestId, request) };
    });
    return new LinkSession(this, requester, requestId, text);
  }

  /** @internal used by LinkSession */
  async linkResponse(requestId: string): Promise<Uint8Array | null> {
    const row = await this.server.getLinkRequest(requestId);
    if (!row) throw new E2EEError("link_expired");
    return row.response;
  }

  /** @internal used by LinkSession */
  completeLink(requestId: string, identitySecret: Uint8Array, backupKey: Uint8Array): Promise<void> {
    return this.run(async () => {
      await this.adoptIdentity(identitySecret, backupKey);
      await this.server.deleteLinkRequest(requestId).catch(() => undefined);
      const backup = await this.server.getBackup();
      if (backup) {
        try {
          const opened = this.c.openBackup(backupKey, backup.blob);
          await this.importHistory(opened.history);
          await this.kv.set(this.k("backupver"), backup.version);
        } catch {
          // An unreadable backup only means no earlier history on this browser.
        }
      }
    });
  }

  /** @internal */
  cancelLink(requestId: string): Promise<void> {
    return this.server.deleteLinkRequest(requestId).catch(() => undefined);
  }

  /**
   * Existing-device side: approve a scanned (or pasted) link request. Sends
   * the identity key and backup key, encrypted to the new device, and
   * returns the 6-digit code to compare. `reject` withdraws the answer.
   */
  approveLink(text: string): Promise<{ code: string; reject: () => Promise<void> }> {
    return this.run(async () => {
      if (this.status !== "ready") throw new E2EEError("not_ready");
      const parsed = decodeLinkCode(text);
      if (!parsed) throw new E2EEError("link_invalid");
      const row = await this.server.getLinkRequest(parsed.requestId);
      if (!row || row.response) throw new E2EEError("link_expired");
      if (!bytesEqual(row.new_device_public_key, parsed.request)) throw new E2EEError("link_invalid");
      const backupKey = await this.backupKey();
      if (!backupKey) throw new E2EEError("not_ready");
      let approval;
      try {
        approval = this.dev().approveLink(parsed.request, backupKey);
      } catch {
        throw new E2EEError("link_invalid");
      }
      await this.server.respondLinkRequest(parsed.requestId, approval.response);
      return { code: approval.code, reject: () => this.server.deleteLinkRequest(parsed.requestId) };
    });
  }

  private async adoptIdentity(identitySecret: Uint8Array, backupKey: Uint8Array) {
    const device = this.dev();
    const rows = await this.server.getDeviceLists([this.userId]);
    if (!rows.length) throw new E2EEError("identity_mismatch");
    const { identityPublicKey } = decodePublishedList(rows[0].signed_list);
    const idpk = device.setIdentitySecret(identitySecret);
    if (!bytesEqual(idpk, identityPublicKey)) throw new E2EEError("identity_mismatch");
    await this.save();
    await this.kv.set(this.k(`pin/${this.userId}`), idpk);
    await this.kv.set(this.k("backupkey"), await this.box.seal(backupKey));
    await this.publishOwnList((entries) => this.withSelf(entries));
    await this.ensureKeyPackagesLocked();
    this.status = "ready";
    this.notify();
  }

  private withSelf(entries: DeviceEntry[]): DeviceEntry[] {
    const device = this.dev();
    const id = device.deviceId();
    return [
      ...entries.filter((e) => e.deviceId !== id),
      { deviceId: id, mlsSignaturePublicKey: device.signaturePublicKey(), addedAtUnix: Math.floor(Date.now() / 1000) },
    ];
  }

  private async backupKey(): Promise<Uint8Array | null> {
    const sealed = await this.kv.get<Uint8Array>(this.k("backupkey"));
    return sealed ? this.box.open(sealed) : null;
  }

  /** Signs and publishes a new version of this person's device list. */
  private async publishOwnList(change: (entries: DeviceEntry[]) => DeviceEntry[]) {
    const device = this.dev();
    const idpk = device.identityPublicKey();
    if (!idpk) throw new E2EEError("not_ready");
    for (let attempt = 0; ; attempt++) {
      const current = (await this.getLists([this.userId])).get(this.userId) ?? null;
      const entries = change(current?.devices ?? []);
      const version = (current?.version ?? 0) + 1;
      const keys = concatBytes(entries.map((e) => e.mlsSignaturePublicKey));
      const signed = device.signDeviceList(
        BigInt(version),
        entries.map((e) => e.deviceId),
        keys,
        BigUint64Array.from(entries.map((e) => BigInt(e.addedAtUnix))),
      );
      const published = encodePublishedList(idpk, signed);
      try {
        await this.server.publishDeviceList(version, published);
      } catch (e) {
        if (e instanceof ConflictError && attempt < 3) continue;
        throw e;
      }
      const list = this.c.verifyDeviceList(signed, idpk, current ?? undefined);
      await this.kv.set(this.k(`list/${this.userId}`), { version, bytes: published, list } satisfies CachedList);
      return list;
    }
  }

  /**
   * The verified, latest device list of each person (missing when there is
   * none, or it fails verification). Identity keys are pinned on first use.
   */
  private async getLists(userIds: string[]): Promise<Map<string, DeviceList>> {
    const out = new Map<string, DeviceList>();
    const ids = [...new Set(userIds)];
    if (!ids.length) return out;
    const rows = await this.server.getDeviceLists(ids);
    for (const row of rows) {
      try {
        const { identityPublicKey, signedList } = decodePublishedList(row.signed_list);
        const pinKey = this.k(`pin/${row.user_id}`);
        let pin = await this.kv.get<Uint8Array>(pinKey);
        if (!pin) {
          const own = row.user_id === this.userId ? this.device?.identityPublicKey() : undefined;
          pin = own ?? identityPublicKey;
          await this.kv.set(pinKey, pin);
        }
        if (!bytesEqual(pin, identityPublicKey)) {
          this.identityWarning = true;
          continue;
        }
        const cacheKey = this.k(`list/${row.user_id}`);
        const cached = await this.kv.get<CachedList>(cacheKey);
        if (cached && cached.version === row.version && bytesEqual(cached.bytes, row.signed_list)) {
          out.set(row.user_id, cached.list);
          continue;
        }
        if (cached && row.version <= cached.version) {
          // The server offered an older list than one already verified: keep ours.
          out.set(row.user_id, cached.list);
          continue;
        }
        const list = this.c.verifyDeviceList(signedList, pin, cached?.list ?? undefined);
        if (list.userId !== row.user_id || list.version !== row.version) continue;
        await this.kv.set(cacheKey, { version: row.version, bytes: row.signed_list, list } satisfies CachedList);
        out.set(row.user_id, list);
      } catch {
        // Unverifiable list: none of this person's devices are trusted.
      }
    }
    return out;
  }

  /** Step 1.4: keep a stock of one-time key packages plus one last-resort package. */
  ensureKeyPackages(): Promise<void> {
    return this.run(() => this.ensureKeyPackagesLocked());
  }

  private async ensureKeyPackagesLocked() {
    const device = this.dev();
    const id = device.deviceId();
    const { oneTime, lastResort } = await this.server.countKeyPackages(id);
    if (oneTime < KEY_PACKAGE_LOW) {
      const kps = device.generateKeyPackages(KEY_PACKAGE_TARGET - oneTime);
      await this.save(); // private keys first, then upload
      await this.server.uploadKeyPackages(id, kps, false);
    }
    if (!lastResort) {
      const kp = device.generateLastResortKeyPackage();
      await this.save();
      await this.server.uploadKeyPackages(id, [kp], true);
    }
  }

  /** Step 1.5: this person's devices. */
  listDevices(): Promise<OwnDevice[]> {
    return this.run(async () => {
      const rows = await this.server.getDevices([this.userId]);
      const list = (await this.getLists([this.userId])).get(this.userId);
      const current = this.device?.deviceId();
      return rows
        .filter((r) => r.user_id === this.userId && !r.revoked_at)
        .map((r) => ({
          id: r.id,
          platform: r.platform,
          label: r.label,
          createdAt: r.created_at,
          current: r.id === current,
          trusted: !!list && this.c.deviceListAuthorizes(list, r.id, r.mls_signature_key),
        }));
    });
  }

  /** Revokes another device of this person and drops it from the signed list; groups follow by reconciliation. */
  removeDevice(deviceId: string): Promise<void> {
    return this.run(async () => {
      if (this.status !== "ready") throw new E2EEError("not_ready");
      if (deviceId === this.dev().deviceId()) throw new E2EEError("not_allowed");
      await this.server.revokeDevice(deviceId);
      await this.publishOwnList((entries) => entries.filter((e) => e.deviceId !== deviceId));
      for (const gid of this.families.values()) this.requestReconcile(gid, true);
    });
  }

  /** Replaces the recovery code (the old one stops opening new backups). */
  newRecoveryCode(): Promise<string> {
    return this.run(async () => {
      if (this.status !== "ready") throw new E2EEError("not_ready");
      const code = this.c.generateRecoveryCode();
      const backupKey = this.c.backupKeyFromRecoveryCode(code);
      await this.kv.set(this.k("backupkey"), await this.box.seal(backupKey));
      await this.writeBackup(true);
      return code;
    });
  }

  // ---------------------------------------------------------------------
  // Backups (history of decrypted posts, sealed with the backup key)
  // ---------------------------------------------------------------------

  private scheduleBackup() {
    if (this.backupTimer || this.stopped) return;
    this.backupTimer = setTimeout(() => {
      this.backupTimer = null;
      void this.run(() => this.writeBackup(false)).catch(() => undefined);
    }, this.timing.backupDelayMs);
  }

  /** Writes a new backup version; on a race with another device, merges its history first. */
  private async writeBackup(replaceKey: boolean) {
    const backupKey = await this.backupKey();
    if (!backupKey || !this.device?.identityPublicKey()) return;
    for (let attempt = 0; attempt < 4; attempt++) {
      const current = await this.server.getBackup();
      const known = (await this.kv.get<number>(this.k("backupver"))) ?? 0;
      if (current && current.version > known && !replaceKey) {
        try {
          await this.importHistory(this.c.openBackup(backupKey, current.blob).history);
        } catch {
          // Sealed with an older recovery code: nothing to merge.
        }
      }
      const history = encodeHistory(await this.allPosts(), await this.deletedIds());
      const blob = this.device.sealBackup(backupKey, history);
      const version = (current?.version ?? 0) + 1;
      try {
        await this.server.putBackup(version, blob);
        await this.kv.set(this.k("backupver"), version);
        return;
      } catch (e) {
        if (!(e instanceof ConflictError)) throw e;
      }
    }
  }

  private async deletedIds(): Promise<number[]> {
    return (await this.kv.get<number[]>(this.k("deleted"))) ?? [];
  }

  /** Remembers deleted posts so merging an older backup does not bring them back. */
  private async markDeleted(ids: number[]) {
    if (!ids.length) return;
    const all = new Set([...(await this.deletedIds()), ...ids]);
    await this.kv.set(this.k("deleted"), [...all].sort((a, b) => a - b).slice(-5000));
  }

  private async importHistory(history: Uint8Array) {
    const parsed = decodeHistory(history);
    if (!parsed) return;
    await this.markDeleted(parsed.deleted);
    const deleted = new Set(await this.deletedIds());
    let changed = 0;
    if (parsed.deleted.length) {
      const gone = new Set(parsed.deleted.map((id) => pad(id)));
      for (const [key] of await this.kv.entries<Uint8Array>(this.k("post/"))) {
        if (gone.has(key.slice(key.lastIndexOf("/") + 1))) {
          await this.kv.delete(key);
          changed++;
        }
      }
    }
    const byGroup = new Map<string, StoredPost[]>();
    for (const p of parsed.posts) {
      if (deleted.has(p.messageId)) continue;
      byGroup.set(p.groupId, [...(byGroup.get(p.groupId) ?? []), p]);
    }
    for (const [gid, posts] of byGroup) {
      // Drop posts that were deleted since the backup was written.
      const alive = new Set<number>();
      for (let i = 0; i < posts.length; i += 200) {
        const chunk = posts.slice(i, i + 200).map((p) => p.messageId);
        try {
          for (const id of await this.server.existingMessageIds(gid, chunk)) alive.add(id);
        } catch {
          chunk.forEach((id) => alive.add(id));
        }
      }
      for (const p of posts) {
        if (!alive.has(p.messageId)) continue;
        const key = this.k(`post/${gid}/${pad(p.messageId)}`);
        if (await this.kv.get(key)) continue;
        await this.kv.set(key, await this.box.seal(utf8.encode(JSON.stringify(p))));
        changed++;
      }
    }
    if (changed) {
      this.postsVersion++;
      this.notify();
    }
  }

  // ---------------------------------------------------------------------
  // Groups: founding, welcomes, receiving, reconciliation (sections 2 to 4)
  // ---------------------------------------------------------------------

  private hasGroup(gid: Uint8Array): boolean {
    return !!this.device && this.device.groupIds().some((g) => bytesEqual(g, gid));
  }

  private isActive(gid: Uint8Array): boolean {
    return this.hasGroup(gid) && this.dev().isGroupActive(gid);
  }

  private async groupMeta(gid: string): Promise<GroupMeta> {
    return (await this.kv.get<GroupMeta>(this.k(`group/${gid}`))) ?? { lastSeenId: 0, joinedEpoch: 0, unauthorized: [] };
  }

  private async setGroupMeta(gid: string, m: GroupMeta) {
    await this.kv.set(this.k(`group/${gid}`), m);
  }

  /** Brings one family's group up to date: welcomes, founding, catch-up. */
  syncFamily(familyId: string): Promise<GroupStatus> {
    return this.run(() => this.syncFamilyLocked(familyId));
  }

  private async syncFamilyLocked(familyId: string): Promise<GroupStatus> {
    if (this.status !== "ready" || !this.device) {
      const s: GroupStatus = { kind: "waiting" };
      this.setFamilyStatus(familyId, s);
      return s;
    }
    try {
      const g = await this.server.getFamilyGroup(familyId);
      if (!g) throw new Error("no family group");
      this.families.set(familyId, g.id);
      const gidB = uuidToBytes(g.id);
      await this.processWelcomes();
      if (!this.isActive(gidB) && g.epoch === 0) {
        if (await this.found(g.id)) this.requestReconcile(g.id, true);
      }
      let status: GroupStatus;
      if (this.isActive(gidB)) {
        await this.recoverPending(g.id);
        await this.catchUp(g.id);
        const meta = await this.groupMeta(g.id);
        status = this.isActive(gidB) ? { kind: "ready", unauthorized: meta.unauthorized.length > 0 } : { kind: "waiting" };
      } else {
        status = { kind: "waiting" };
      }
      this.setFamilyStatus(familyId, status);
      return status;
    } catch (e) {
      const s: GroupStatus = { kind: "error", message: e instanceof Error ? e.message : String(e) };
      this.setFamilyStatus(familyId, s);
      return s;
    }
  }

  /** Section 2: claim a family group that nobody founded yet. */
  private async found(gid: string): Promise<boolean> {
    const device = this.dev();
    const gidB = uuidToBytes(gid);
    if (this.hasGroup(gidB)) device.deleteGroup(gidB);
    device.createGroup(gidB);
    const commit = device.selfUpdate(gidB);
    await this.save();
    try {
      const r = await this.server.postMessage(gid, 0, "commit", commit.commit, device.deviceId());
      device.mergePendingCommit(gidB);
      await this.save();
      await this.setGroupMeta(gid, { lastSeenId: r.id, joinedEpoch: 1, unauthorized: [] });
      return true;
    } catch (e) {
      // Unknown outcome (network): keep the pending commit; recoverPending settles it.
      if (!(e instanceof ConflictError)) throw e;
      // Someone else founded it: drop ours and wait for a welcome.
      device.clearPendingCommit(gidB);
      device.deleteGroup(gidB);
      await this.save();
      return false;
    }
  }

  private async processWelcomes() {
    const device = this.dev();
    const welcomes = await this.server.fetchWelcomes(device.deviceId());
    for (const w of welcomes) {
      let gidB: Uint8Array;
      try {
        gidB = uuidToBytes(w.group_id);
      } catch {
        await this.server.deleteWelcome(w.id).catch(() => undefined);
        continue;
      }
      if (this.isActive(gidB)) {
        await this.server.deleteWelcome(w.id).catch(() => undefined);
        continue;
      }
      if (this.hasGroup(gidB)) device.deleteGroup(gidB);
      let joined;
      try {
        joined = device.joinGroup(w.welcome);
      } catch {
        await this.server.deleteWelcome(w.id).catch(() => undefined);
        continue;
      }
      if (!bytesEqual(joined.group_id, gidB)) {
        device.deleteGroup(joined.group_id);
        await this.save();
        await this.server.deleteWelcome(w.id).catch(() => undefined);
        continue;
      }
      await this.save();
      await this.setGroupMeta(w.group_id, { lastSeenId: 0, joinedEpoch: Number(joined.epoch), unauthorized: [] });
      await this.server.deleteWelcome(w.id).catch(() => undefined);
      await this.checkMembers(w.group_id);
      await this.catchUp(w.group_id);
    }
  }

  /**
   * A commit of ours may be pending from a run that stopped before it learned
   * the server's answer: merge it if the server accepted it, else drop it.
   * Then deliver any welcome that was not delivered yet.
   */
  private async recoverPending(gid: string) {
    const device = this.dev();
    const gidB = uuidToBytes(gid);
    const meta = await this.groupMeta(gid);
    if (device.hasPendingCommit(gidB)) {
      const epoch = Number(device.groupEpoch(gidB));
      const rows = await this.server.fetchMessages(gid, { afterId: meta.lastSeenId || undefined, minEpoch: epoch, limit: PAGE });
      const winner = rows.find((r) => r.kind === "commit" && r.epoch === epoch);
      if (winner && winner.sender_device === device.deviceId()) {
        device.mergePendingCommit(gidB);
      } else {
        device.clearPendingCommit(gidB);
        meta.pendingWelcome = undefined;
      }
      await this.save();
      await this.setGroupMeta(gid, meta);
    }
    if (meta.pendingWelcome && !device.hasPendingCommit(gidB)) {
      await this.deliverWelcome(gid, meta);
    }
  }

  private async deliverWelcome(gid: string, meta: GroupMeta) {
    const pw = meta.pendingWelcome;
    if (!pw) return;
    for (const d of pw.devices) {
      await this.server.sendWelcome(d, gid, pw.welcome).catch(() => undefined);
    }
    meta.pendingWelcome = undefined;
    await this.setGroupMeta(gid, meta);
  }

  /** Section 4: process every message after the last one seen, in id order. */
  private async catchUp(gid: string) {
    const device = this.dev();
    const gidB = uuidToBytes(gid);
    let meta = await this.groupMeta(gid);
    let membershipChanged = false;
    for (;;) {
      if (!this.isActive(gidB)) break;
      const rows = await this.server.fetchMessages(gid, {
        afterId: meta.lastSeenId || undefined,
        minEpoch: meta.lastSeenId ? undefined : meta.joinedEpoch,
        limit: PAGE,
      });
      if (!rows.length) break;
      let stored = 0;
      for (const row of rows) {
        meta.lastSeenId = row.id;
        if (!this.isActive(gidB)) break;
        let r;
        try {
          r = device.processMessage(gidB, row.ciphertext);
        } catch {
          // From before this device joined, or too old to decrypt: skip.
          continue;
        }
        if (r.kind === "application") {
          if (meta.unauthorized.includes(memberKey(r.sender_user_id, r.sender_device_id))) continue;
          if (await this.storeIncoming(gid, row, r.plaintext, r.sender_user_id, r.sender_device_id)) stored++;
        } else if (r.kind === "commit") {
          membershipChanged = true;
          if (r.discarded_own_pending_commit) meta.pendingWelcome = undefined;
          if (r.self_removed || !device.isGroupActive(gidB)) {
            device.deleteGroup(gidB);
            await this.save();
            meta = { lastSeenId: 0, joinedEpoch: 0, unauthorized: [] };
            await this.setGroupMeta(gid, meta);
            return;
          }
          if (r.added.length) {
            const bad = await this.unauthorizedOf(r.added);
            if (bad.length) meta.unauthorized = [...new Set([...meta.unauthorized, ...bad])];
          }
        }
      }
      await this.save();
      await this.setGroupMeta(gid, meta);
      if (stored) {
        this.postsVersion++;
        this.notify();
        this.scheduleBackup();
      }
      if (rows.length < PAGE) break;
    }
    if (membershipChanged && this.isActive(gidB)) {
      await this.checkMembers(gid);
      this.requestReconcile(gid, false);
    }
  }

  private async storeIncoming(gid: string, row: MessageRow, plaintext: Uint8Array, sender: string, senderDevice: string) {
    const content = parsePost(plaintext, gid);
    if (!content) return false;
    const post: StoredPost = {
      groupId: gid,
      messageId: row.id,
      id: content.id,
      author: sender,
      authorDevice: senderDevice,
      body: content.body,
      attachments: content.attachments,
      sentAt: content.sent_at,
      createdAt: row.created_at,
    };
    await this.kv.set(this.k(`post/${gid}/${pad(row.id)}`), await this.box.seal(utf8.encode(JSON.stringify(post))));
    return true;
  }

  /** Members (from a commit or the whole group) whose owner's signed list does not authorize them. */
  private async unauthorizedOf(members: GroupMember[]): Promise<string[]> {
    const lists = await this.getLists(members.map((m) => m.userId));
    return members
      .filter((m) => {
        const list = lists.get(m.userId);
        return !list || !this.c.deviceListAuthorizes(list, m.deviceId, m.signaturePublicKey);
      })
      .map((m) => memberKey(m.userId, m.deviceId));
  }

  private async checkMembers(gid: string) {
    const gidB = uuidToBytes(gid);
    if (!this.isActive(gidB)) return;
    const meta = await this.groupMeta(gid);
    meta.unauthorized = await this.unauthorizedOf(this.dev().groupMembers(gidB));
    await this.setGroupMeta(gid, meta);
    for (const [fid, g] of this.families) {
      if (g === gid) this.setFamilyStatus(fid, { kind: "ready", unauthorized: meta.unauthorized.length > 0 });
    }
  }

  /** Schedules a reconciliation after a random wait; skipped if the epoch moved meanwhile. */
  private requestReconcile(gid: string, immediate: boolean) {
    if (this.stopped || this.reconcileScheduled.has(gid)) return;
    this.reconcileScheduled.add(gid);
    const delay = immediate ? 0 : Math.floor(this.random() * this.timing.maxReconcileDelayMs);
    const gidB = uuidToBytes(gid);
    const epochBefore = this.isActive(gidB) ? Number(this.dev().groupEpoch(gidB)) : -1;
    setTimeout(() => {
      this.reconcileScheduled.delete(gid);
      if (this.stopped) return;
      void this.run(async () => {
        if (!this.isActive(gidB)) return;
        await this.catchUp(gid);
        if (!this.isActive(gidB)) return;
        if (!immediate && Number(this.dev().groupEpoch(gidB)) !== epochBefore) return;
        this.lastReconcile.set(gid, Date.now());
        await this.reconcileLocked(gid);
      }).catch(() => undefined);
    }, delay);
  }

  /** Runs one reconciliation now (tests, and the periodic timer after its random wait). */
  reconcile(familyId: string): Promise<"done" | "conflict" | "skipped"> {
    return this.run(async () => {
      const gid = this.families.get(familyId);
      if (!gid || !this.isActive(uuidToBytes(gid))) return "skipped";
      await this.catchUp(gid);
      return this.reconcileLocked(gid);
    });
  }

  /** Section 3: make the MLS group match group_members and the signed device lists. */
  private async reconcileLocked(gid: string): Promise<"done" | "conflict" | "skipped"> {
    const device = this.dev();
    const gidB = uuidToBytes(gid);
    if (!this.isActive(gidB) || device.hasPendingCommit(gidB)) return "skipped";
    const me = memberKey(this.userId, device.deviceId());
    const users = await this.server.getGroupMembers(gid);
    const userSet = new Set(users);
    let members = device.groupMembers(gidB);
    const lists = await this.getLists([...users, ...members.map((m) => m.userId)]);
    const rows = await this.server.getDevices(users);
    const activeRows = new Map(rows.filter((r) => !r.revoked_at).map((r) => [r.id, r]));

    const allowed = (m: GroupMember) => {
      const list = lists.get(m.userId);
      const row = activeRows.get(m.deviceId);
      return (
        userSet.has(m.userId) &&
        !!list &&
        this.c.deviceListAuthorizes(list, m.deviceId, m.signaturePublicKey) &&
        !!row &&
        row.user_id === m.userId
      );
    };

    // Extra devices: one remove commit.
    const extra = members.filter((m) => !allowed(m) && memberKey(m.userId, m.deviceId) !== me);
    if (extra.length) {
      const commit = device.removeDevices(
        gidB,
        extra.map((m) => ({ userId: m.userId, deviceId: m.deviceId })),
      );
      await this.save();
      if (!(await this.postCommit(gid, commit.commit, Number(commit.epoch), null))) return "conflict";
      members = device.groupMembers(gidB);
    }

    // Missing devices: claim a key package for each, one add commit.
    const present = new Set(members.map((m) => memberKey(m.userId, m.deviceId)));
    const missing: string[] = [];
    for (const u of users) {
      const list = lists.get(u);
      if (!list) continue;
      for (const e of list.devices) {
        const row = activeRows.get(e.deviceId);
        if (!row || row.user_id !== u || !bytesEqual(row.mls_signature_key, e.mlsSignaturePublicKey)) continue;
        if (!present.has(memberKey(u, e.deviceId))) missing.push(e.deviceId);
      }
    }
    if (missing.length) {
      const kps: Uint8Array[] = [];
      const claimed: string[] = [];
      for (const d of missing) {
        const kp = await this.server.claimKeyPackage(d, gid).catch(() => null);
        if (!kp) continue;
        // Test each package alone first so one bad package cannot block the others.
        try {
          device.addDevices(gidB, [kp]);
          device.clearPendingCommit(gidB);
          kps.push(kp);
          claimed.push(d);
        } catch {
          if (device.hasPendingCommit(gidB)) device.clearPendingCommit(gidB);
        }
      }
      if (kps.length) {
        const commit = device.addDevices(gidB, kps);
        await this.save();
        const welcome = commit.welcome ? { welcome: commit.welcome, devices: claimed } : null;
        if (!(await this.postCommit(gid, commit.commit, Number(commit.epoch), welcome))) return "conflict";
      }
    }

    await this.checkMembers(gid);
    return "done";
  }

  /** Posts a pending commit (compare-and-set on the epoch); merges on success, clears on conflict. */
  private async postCommit(
    gid: string,
    commit: Uint8Array,
    epoch: number,
    welcome: { welcome: Uint8Array; devices: string[] } | null,
  ): Promise<boolean> {
    const device = this.dev();
    const gidB = uuidToBytes(gid);
    const meta = await this.groupMeta(gid);
    meta.pendingWelcome = welcome ?? undefined;
    await this.setGroupMeta(gid, meta);
    try {
      await this.server.postMessage(gid, epoch, "commit", commit, device.deviceId());
    } catch (e) {
      if (e instanceof ConflictError) {
        device.clearPendingCommit(gidB);
        await this.save();
        meta.pendingWelcome = undefined;
        await this.setGroupMeta(gid, meta);
        await this.catchUp(gid);
        return false;
      }
      throw e; // unknown outcome: recoverPending settles it on the next sync
    }
    device.mergePendingCommit(gidB);
    await this.save();
    await this.deliverWelcome(gid, meta);
    return true;
  }

  // ---------------------------------------------------------------------
  // Section 5: the encrypted feed
  // ---------------------------------------------------------------------

  private familyGroup(familyId: string): string {
    const gid = this.families.get(familyId);
    if (!gid) throw new E2EEError("not_in_group");
    return gid;
  }

  /** Encrypts and uploads the photos, then posts the encrypted post. */
  async sendPost(familyId: string, body: string, photos: { full: Photo; thumb: Photo }[]): Promise<StoredPost> {
    if (this.status !== "ready") throw new E2EEError("not_ready");
    const gid = this.familyGroup(familyId);
    const attachments: PostAttachment[] = [];
    const uploaded: string[] = [];
    try {
      for (const ph of photos) {
        for (const [img, role] of [
          [ph.full, undefined],
          [ph.thumb, "thumb"],
        ] as const) {
          const enc = this.c.encryptAttachment(img.bytes);
          const path = `${gid}/${crypto.randomUUID()}`;
          await this.server.uploadMedia(path, enc.ciphertext);
          uploaded.push(path);
          attachments.push({
            path,
            mime: img.mime,
            w: img.w,
            h: img.h,
            key: toBase64(enc.key),
            ...(role ? { role } : {}),
          });
        }
      }
      const content: PostContent = {
        v: 1,
        type: "post",
        id: crypto.randomUUID(),
        body,
        attachments,
        sent_at: new Date().toISOString(),
      };
      const plaintext = encodePost(content);
      if (!parsePost(plaintext, gid)) throw new Error("invalid post");
      return await this.run(async () => {
        const gidB = uuidToBytes(gid);
        for (let attempt = 0; attempt < 5; attempt++) {
          if (!this.isActive(gidB)) throw new E2EEError("not_in_group");
          await this.recoverPending(gid);
          await this.catchUp(gid);
          if (!this.isActive(gidB)) throw new E2EEError("not_in_group");
          if ((await this.groupMeta(gid)).unauthorized.length) throw new E2EEError("group_untrusted");
          const device = this.dev();
          const epoch = Number(device.groupEpoch(gidB));
          const ciphertext = device.encryptMessage(gidB, plaintext);
          await this.save();
          let r;
          try {
            r = await this.server.postMessage(gid, epoch, "application", ciphertext, device.deviceId());
          } catch (e) {
            if (e instanceof ConflictError) continue;
            throw e;
          }
          const post: StoredPost = {
            groupId: gid,
            messageId: r.id,
            id: content.id,
            author: this.userId,
            authorDevice: device.deviceId(),
            body,
            attachments,
            sentAt: content.sent_at,
            createdAt: new Date().toISOString(),
          };
          await this.kv.set(this.k(`post/${gid}/${pad(r.id)}`), await this.box.seal(utf8.encode(JSON.stringify(post))));
          this.postsVersion++;
          this.notify();
          this.scheduleBackup();
          return post;
        }
        throw new E2EEError("busy");
      });
    } catch (e) {
      if (uploaded.length) await this.server.removeMedia(uploaded).catch(() => undefined);
      throw e;
    }
  }

  private async allPosts(): Promise<StoredPost[]> {
    const out: StoredPost[] = [];
    for (const [, sealed] of await this.kv.entries<Uint8Array>(this.k("post/"))) {
      try {
        out.push(JSON.parse(utf8.decode(await this.box.open(sealed))));
      } catch {
        // unreadable local entry: skip
      }
    }
    return out;
  }

  /** Decrypted posts of a family, newest first, `limit` at a time. */
  async listPosts(familyId: string, opts: { beforeMessageId?: number; limit: number }): Promise<{ posts: StoredPost[]; more: boolean }> {
    const gid = this.families.get(familyId);
    if (!gid) return { posts: [], more: false };
    const prefix = this.k(`post/${gid}/`);
    let entries = (await this.kv.entries<Uint8Array>(prefix)).reverse();
    if (opts.beforeMessageId) {
      const before = prefix + pad(opts.beforeMessageId);
      entries = entries.filter(([k]) => k < before);
    }
    const page = entries.slice(0, opts.limit);
    const posts: StoredPost[] = [];
    for (const [, sealed] of page) {
      try {
        posts.push(JSON.parse(utf8.decode(await this.box.open(sealed))));
      } catch {
        // skip
      }
    }
    return { posts, more: entries.length > opts.limit };
  }

  /** Drops local posts whose server row is gone (deleted on another device). */
  async pruneDeleted(familyId: string, posts: StoredPost[]): Promise<number> {
    const gid = this.families.get(familyId);
    if (!gid || !posts.length) return 0;
    const alive = await this.server.existingMessageIds(gid, posts.map((p) => p.messageId));
    const gone = posts.filter((p) => !alive.has(p.messageId));
    for (const p of gone) await this.kv.delete(this.k(`post/${gid}/${pad(p.messageId)}`));
    await this.markDeleted(gone.map((p) => p.messageId));
    const removed = gone.length;
    if (removed) {
      this.postsVersion++;
      this.notify();
      this.scheduleBackup();
    }
    return removed;
  }

  /** Deletes the post's server row (author or family admin) and its files. */
  async deletePost(post: StoredPost): Promise<void> {
    await this.server.deleteMessage(post.messageId);
    const still = await this.server.existingMessageIds(post.groupId, [post.messageId]);
    if (still.has(post.messageId)) throw new E2EEError("not_allowed");
    await this.server.removeMedia(post.attachments.map((a) => a.path)).catch(() => undefined);
    await this.kv.delete(this.k(`post/${post.groupId}/${pad(post.messageId)}`));
    await this.markDeleted([post.messageId]);
    this.postsVersion++;
    this.notify();
    this.scheduleBackup();
  }

  /** Downloads and decrypts one attachment. */
  async attachmentBytes(a: PostAttachment): Promise<Uint8Array> {
    const ciphertext = await this.server.downloadMedia(a.path);
    return this.c.decryptAttachment(ciphertext, fromBase64(a.key));
  }

  // ---------------------------------------------------------------------
  // Background work while the app is open
  // ---------------------------------------------------------------------

  /** Keeps the given families in sync: realtime, catch-up polling, reconciliation, key packages. */
  watch(familyIds: string[]) {
    this.stopped = false;
    this.watched = [...familyIds];
    for (const t of this.timers) clearInterval(t);
    this.timers = [
      setInterval(() => void this.syncAll(), this.timing.pollMs),
      setInterval(() => {
        for (const gid of this.families.values()) {
          const last = this.lastReconcile.get(gid) ?? 0;
          if (Date.now() - last >= this.timing.reconcileMs) this.requestReconcile(gid, false);
        }
        if (this.status === "ready") void this.ensureKeyPackages().catch(() => undefined);
      }, this.timing.reconcileMs),
    ];
    void this.syncAll();
  }

  /** Syncs every watched family now. */
  async syncAll() {
    if (this.syncing || this.stopped) return;
    this.syncing = true;
    try {
      if (this.status !== "ready") {
        const now = await this.refreshStatus().catch(() => this.status);
        if (now !== "ready") return;
      }
      for (const fid of this.watched) await this.syncFamily(fid);
      this.resubscribe();
    } finally {
      this.syncing = false;
    }
  }

  private resubscribe() {
    const deviceId = this.device?.deviceId();
    if (!deviceId) return;
    const groups = [...new Set(this.families.values())].sort();
    const key = `${deviceId}:${groups.join(",")}`;
    if (key === this.subscribedGroups) return;
    this.unsubscribe?.();
    this.subscribedGroups = key;
    try {
      this.unsubscribe = this.server.subscribe({
        groupIds: groups,
        deviceId,
        onMessage: () => void this.syncAll(),
        onMessageDeleted: () => {
          this.postsVersion++;
          this.notify();
        },
        onWelcome: () => void this.syncAll(),
      });
    } catch {
      this.unsubscribe = null;
    }
  }

  stop() {
    this.stopped = true;
    for (const t of this.timers) clearInterval(t);
    this.timers = [];
    this.unsubscribe?.();
    this.unsubscribe = null;
    this.subscribedGroups = "";
    if (this.backupTimer) clearTimeout(this.backupTimer);
    this.backupTimer = null;
  }

  /** Test helper: id of the family's MLS group once synced. */
  groupIdOf(familyId: string): string | undefined {
    return this.families.get(familyId);
  }

  /** Test helper: MLS members of a family's group. */
  async groupMembersOf(familyId: string): Promise<GroupMember[]> {
    return this.run(async () => {
      const gid = this.families.get(familyId);
      if (!gid || !this.isActive(uuidToBytes(gid))) return [];
      return this.dev().groupMembers(uuidToBytes(gid));
    });
  }

  /** Writes the backup now (tests, and before signing out). */
  flushBackup(): Promise<void> {
    if (this.backupTimer) {
      clearTimeout(this.backupTimer);
      this.backupTimer = null;
    }
    return this.run(() => this.writeBackup(false));
  }
}

// ---------------------------------------------------------------------------
// Backup history: the person's decrypted posts inside the encrypted backup.
// Same shape as the iOS and Android apps (one backup per person, shared by
// all their devices):
//
//   {"v":1,
//    "posts":[{"message_id":12,"group_id":"<uuid>","sender_user":"<uuid>",
//              "sender_device":"<uuid>","post":{ ...post JSON... }}],
//    "deleted":[7, 9]}
// ---------------------------------------------------------------------------

export function encodeHistory(posts: StoredPost[], deleted: number[]): Uint8Array {
  return utf8.encode(
    JSON.stringify({
      v: 1,
      posts: posts.map((p) => ({
        message_id: p.messageId,
        group_id: p.groupId,
        sender_user: p.author,
        sender_device: p.authorDevice,
        post: { v: 1, type: "post", id: p.id, body: p.body, attachments: p.attachments, sent_at: p.sentAt },
      })),
      deleted,
    }),
  );
}

/** Reads a backup history (also the earlier flat web entries); invalid posts are skipped. */
export function decodeHistory(history: Uint8Array): { posts: StoredPost[]; deleted: number[] } | null {
  if (!history.length) return { posts: [], deleted: [] };
  let raw: { v?: unknown; posts?: unknown; deleted?: unknown };
  try {
    raw = JSON.parse(utf8.decode(history));
  } catch {
    return null;
  }
  if (!raw || raw.v !== 1) return null;
  const posts: StoredPost[] = [];
  for (const e of Array.isArray(raw.posts) ? raw.posts : []) {
    if (!e || typeof e !== "object") continue;
    const x = e as Record<string, unknown>;
    const nested = "post" in x;
    const groupId = nested ? x.group_id : x.groupId;
    const messageId = nested ? x.message_id : x.messageId;
    const author = nested ? x.sender_user : x.author;
    const authorDevice = (nested ? x.sender_device : x.authorDevice) ?? "";
    if (typeof groupId !== "string" || typeof messageId !== "number" || typeof author !== "string" || typeof authorDevice !== "string") {
      continue;
    }
    const content = nested
      ? x.post
      : { v: 1, type: "post", id: x.id, body: x.body, attachments: x.attachments, sent_at: x.sentAt };
    const post = parsePost(utf8.encode(JSON.stringify(content)), groupId);
    if (!post) continue;
    posts.push({
      groupId,
      messageId,
      id: post.id,
      author,
      authorDevice,
      body: post.body,
      attachments: post.attachments,
      sentAt: post.sent_at,
      createdAt: post.sent_at,
    });
  }
  const deleted = Array.isArray(raw.deleted) ? raw.deleted.filter((d): d is number => typeof d === "number") : [];
  return { posts, deleted };
}

/** The new-device side of an approval in progress. */
export class LinkSession {
  private result: { userId: string; identitySecret: Uint8Array; backupKey: Uint8Array; code: string } | null = null;

  constructor(
    private e2ee: E2EE,
    private requester: WebLinkRequester,
    readonly requestId: string,
    /** text for the QR code (also shown for copying) */
    readonly text: string,
  ) {}

  /** The 6-digit code once the other device answered, else null. */
  async poll(): Promise<string | null> {
    if (this.result) return this.result.code;
    const response = await this.e2ee.linkResponse(this.requestId);
    if (!response) return null;
    let r;
    try {
      r = this.requester.complete(response);
    } catch {
      throw new E2EEError("link_invalid");
    }
    if (r.user_id !== this.e2ee.userId) throw new E2EEError("link_invalid");
    this.result = { userId: r.user_id, identitySecret: r.identity_secret_key, backupKey: r.backup_key, code: r.code };
    return r.code;
  }

  /** The person confirmed both screens show the same code. */
  async confirm(): Promise<void> {
    if (!this.result) throw new E2EEError("link_invalid");
    await this.e2ee.completeLink(this.requestId, this.result.identitySecret, this.result.backupKey);
    this.result = null;
  }

  cancel(): Promise<void> {
    this.result = null;
    return this.e2ee.cancelLink(this.requestId);
  }
}
