// The server side of the client protocol (docs/CLIENT-PROTOCOL.md): every
// table, RPC and storage call the encryption code makes, behind one
// interface. `SupabaseServer` talks to Supabase; tests use the same class
// against an in-memory fake of the REST endpoints (web/e2e/fake-supabase.mjs).
// The server only ever receives public keys, signed lists and ciphertext.

import type { RealtimeChannel, SupabaseClient } from "@supabase/supabase-js";
import { fromBytea, toBytea } from "./bytes";

export const ENCRYPTED_MEDIA_BUCKET = "encrypted-media";

export interface DeviceRow {
  id: string;
  user_id: string;
  platform: "ios" | "android" | "web";
  label: string | null;
  mls_signature_key: Uint8Array;
  created_at: string;
  revoked_at: string | null;
}

export interface DeviceListRow {
  user_id: string;
  version: number;
  signed_list: Uint8Array;
}

export interface MessageRow {
  id: number;
  group_id: string;
  epoch: number;
  kind: "commit" | "application" | "proposal";
  sender_user: string | null;
  sender_device: string | null;
  ciphertext: Uint8Array;
  created_at: string;
}

export interface WelcomeRow {
  id: string;
  group_id: string;
  welcome: Uint8Array;
}

export type GroupKind = "family" | "chat" | "event_feed" | "event_chat" | "circle" | "pair";

export interface GroupRow {
  id: string;
  kind: GroupKind;
  epoch: number;
  family_id: string | null;
  joint_event_id: string | null;
  owner_user_id: string | null;
}

export type TermsAudience = "self" | "pair" | "family" | "circle";

export interface TermsRow {
  id: string;
  author_id: string;
  family_id: string;
  audience: TermsAudience;
  group_id: string | null;
  ciphertext: Uint8Array;
  updated_at: string;
}

export interface LinkRequestRow {
  id: string;
  new_device_public_key: Uint8Array;
  response: Uint8Array | null;
  expires_at: string;
}

/** The server refused a compare-and-set: `epoch_conflict` or `version_rollback` (HTTP 409). */
export class ConflictError extends Error {
  constructor(readonly reason: "epoch_conflict" | "version_rollback") {
    super(reason);
    this.name = "ConflictError";
  }
}

export interface RealtimeHandlers {
  groupIds: string[];
  deviceId: string;
  onMessage: (groupId: string) => void;
  onMessageDeleted: () => void;
  onWelcome: () => void;
}

export interface ServerApi {
  insertDevice(d: { id: string; platform: "web"; label: string; mls_signature_key: Uint8Array }): Promise<void>;
  getDevice(id: string): Promise<DeviceRow | null>;
  getDevices(userIds: string[]): Promise<DeviceRow[]>;
  revokeDevice(id: string): Promise<void>;

  getDeviceLists(userIds: string[]): Promise<DeviceListRow[]>;
  publishDeviceList(version: number, signed: Uint8Array): Promise<void>;

  getBackup(): Promise<{ version: number; blob: Uint8Array } | null>;
  putBackup(version: number, blob: Uint8Array): Promise<void>;

  countKeyPackages(deviceId: string): Promise<{ oneTime: number; lastResort: boolean }>;
  uploadKeyPackages(deviceId: string, packages: Uint8Array[], lastResort: boolean): Promise<void>;
  /** null when the device has no package left or is revoked. */
  claimKeyPackage(deviceId: string, groupId: string): Promise<Uint8Array | null>;

  getFamilyGroup(familyId: string): Promise<{ id: string; epoch: number } | null>;
  /** The feed group of a joint event (visible once the caller joined it). */
  getEventFeedGroup(eventId: string): Promise<{ id: string; epoch: number } | null>;
  getGroup(groupId: string): Promise<GroupRow | null>;
  /** Every MLS group the caller is in (row-level security limits it to those). */
  listMyGroups(): Promise<GroupRow[]>;
  getGroupEpoch(groupId: string): Promise<number | null>;
  getGroupMembers(groupId: string): Promise<string[]>;

  postMessage(
    groupId: string,
    epoch: number,
    kind: "commit" | "application",
    ciphertext: Uint8Array,
    senderDevice: string,
  ): Promise<{ id: number; epoch: number }>;
  /** Ascending id order. */
  fetchMessages(groupId: string, opts: { afterId?: number; minEpoch?: number; limit: number }): Promise<MessageRow[]>;
  existingMessageIds(groupId: string, ids: number[]): Promise<Set<number>>;
  deleteMessage(id: number): Promise<void>;

  fetchWelcomes(deviceId: string): Promise<WelcomeRow[]>;
  deleteWelcome(id: string): Promise<void>;
  sendWelcome(recipientDevice: string, groupId: string, welcome: Uint8Array): Promise<void>;

  createLinkRequest(newDevicePublicKey: Uint8Array): Promise<string>;
  getLinkRequest(id: string): Promise<LinkRequestRow | null>;
  respondLinkRequest(id: string, response: Uint8Array): Promise<void>;
  deleteLinkRequest(id: string): Promise<void>;

  // Good-terms tracker (docs/CLIENT-PROTOCOL.md, section 9)
  familyMemberIds(familyId: string): Promise<string[]>;
  createPairGroup(familyId: string, other: string): Promise<string>;
  createCircleGroup(familyId: string): Promise<string>;
  setCircleMembers(groupId: string, userIds: string[]): Promise<void>;
  /** Entries the caller may read in a family (row-level security). */
  listTermsRows(familyId: string): Promise<TermsRow[]>;
  insertTermsRow(r: { id: string; family_id: string; audience: TermsAudience; group_id: string | null; ciphertext: Uint8Array }): Promise<void>;
  updateTermsRow(id: string, r: { audience: TermsAudience; group_id: string | null; ciphertext: Uint8Array }): Promise<void>;
  deleteTermsRow(id: string): Promise<void>;

  uploadMedia(path: string, bytes: Uint8Array): Promise<void>;
  downloadMedia(path: string): Promise<Uint8Array>;
  removeMedia(paths: string[]): Promise<void>;

  /** Realtime notifications; returns an unsubscribe function. */
  subscribe(h: RealtimeHandlers): () => void;
}

interface PgError {
  code?: string;
  message?: string;
}

function fail(e: PgError | null | undefined): never {
  const err = new Error(e?.message || "request failed") as Error & { code?: string };
  err.code = e?.code;
  throw err;
}

function isConflict(e: PgError | null, reason: string): boolean {
  return !!e && (e.message ?? "").includes(reason);
}

const GROUP_COLUMNS = "id, kind, epoch, family_id, joint_event_id, owner_user_id";

function groupRow(r: Record<string, unknown>): GroupRow {
  return { ...(r as unknown as GroupRow), epoch: Number(r.epoch) };
}

function deviceRow(r: Record<string, unknown>): DeviceRow {
  return { ...(r as unknown as DeviceRow), mls_signature_key: fromBytea(r.mls_signature_key) };
}

export class SupabaseServer implements ServerApi {
  constructor(
    private sb: SupabaseClient,
    private userId: string,
  ) {}

  async insertDevice(d: { id: string; platform: "web"; label: string; mls_signature_key: Uint8Array }) {
    const { error } = await this.sb
      .from("devices")
      .insert({ id: d.id, platform: d.platform, label: d.label, mls_signature_key: toBytea(d.mls_signature_key) });
    if (error && error.code !== "23505") fail(error);
  }

  async getDevice(id: string) {
    const { data, error } = await this.sb.from("devices").select("*").eq("id", id).maybeSingle();
    if (error) fail(error);
    return data ? deviceRow(data) : null;
  }

  async getDevices(userIds: string[]) {
    if (!userIds.length) return [];
    const { data, error } = await this.sb.from("devices").select("*").in("user_id", userIds).order("created_at");
    if (error) fail(error);
    return (data ?? []).map(deviceRow);
  }

  async revokeDevice(id: string) {
    const { error } = await this.sb.from("devices").update({ revoked_at: new Date().toISOString() }).eq("id", id);
    if (error) fail(error);
  }

  async getDeviceLists(userIds: string[]) {
    if (!userIds.length) return [];
    const { data, error } = await this.sb.from("device_lists").select("user_id, version, signed_list").in("user_id", userIds);
    if (error) fail(error);
    return (data ?? []).map((r) => ({
      user_id: r.user_id as string,
      version: Number(r.version),
      signed_list: fromBytea(r.signed_list),
    }));
  }

  async publishDeviceList(version: number, signed: Uint8Array) {
    const { error } = await this.sb.rpc("publish_device_list", { new_version: version, new_signed_list: toBytea(signed) });
    if (isConflict(error, "version_rollback")) throw new ConflictError("version_rollback");
    if (error) fail(error);
  }

  async getBackup() {
    const { data, error } = await this.sb.from("backups").select("version, blob").eq("user_id", this.userId).maybeSingle();
    if (error) fail(error);
    return data ? { version: Number(data.version), blob: fromBytea(data.blob) } : null;
  }

  async putBackup(version: number, blob: Uint8Array) {
    const { error } = await this.sb.rpc("put_backup", { new_version: version, new_blob: toBytea(blob) });
    if (isConflict(error, "version_rollback")) throw new ConflictError("version_rollback");
    if (error) fail(error);
  }

  async countKeyPackages(deviceId: string) {
    const { data, error } = await this.sb.from("key_packages").select("id, last_resort").eq("device_id", deviceId);
    if (error) fail(error);
    const rows = (data ?? []) as { last_resort: boolean }[];
    return { oneTime: rows.filter((r) => !r.last_resort).length, lastResort: rows.some((r) => r.last_resort) };
  }

  async uploadKeyPackages(deviceId: string, packages: Uint8Array[], lastResort: boolean) {
    if (!packages.length) return;
    const { error } = await this.sb
      .from("key_packages")
      .insert(packages.map((p) => ({ device_id: deviceId, key_package: toBytea(p), last_resort: lastResort })));
    if (error && !(lastResort && error.code === "23505")) fail(error);
  }

  async claimKeyPackage(deviceId: string, groupId: string) {
    const { data, error } = await this.sb.rpc("claim_key_package", { target_device: deviceId, for_group: groupId });
    if (error) {
      if (error.code === "P0002") return null;
      fail(error);
    }
    return data ? fromBytea(data) : null;
  }

  async getFamilyGroup(familyId: string) {
    const { data, error } = await this.sb
      .from("mls_groups")
      .select("id, epoch")
      .eq("kind", "family")
      .eq("family_id", familyId)
      .maybeSingle();
    if (error) fail(error);
    return data ? { id: data.id as string, epoch: Number(data.epoch) } : null;
  }

  async getEventFeedGroup(eventId: string) {
    const { data, error } = await this.sb
      .from("mls_groups")
      .select("id, epoch")
      .eq("kind", "event_feed")
      .eq("joint_event_id", eventId)
      .maybeSingle();
    if (error) fail(error);
    return data ? { id: data.id as string, epoch: Number(data.epoch) } : null;
  }

  async getGroup(groupId: string) {
    const { data, error } = await this.sb.from("mls_groups").select(GROUP_COLUMNS).eq("id", groupId).maybeSingle();
    if (error) fail(error);
    return data ? groupRow(data) : null;
  }

  async listMyGroups() {
    const { data, error } = await this.sb.from("mls_groups").select(GROUP_COLUMNS).order("created_at");
    if (error) fail(error);
    return (data ?? []).map(groupRow);
  }

  async getGroupEpoch(groupId: string) {
    const { data, error } = await this.sb.from("mls_groups").select("epoch").eq("id", groupId).maybeSingle();
    if (error) fail(error);
    return data ? Number(data.epoch) : null;
  }

  async getGroupMembers(groupId: string) {
    const { data, error } = await this.sb.from("group_members").select("user_id").eq("group_id", groupId);
    if (error) fail(error);
    return (data ?? []).map((r) => r.user_id as string);
  }

  async postMessage(groupId: string, epoch: number, kind: "commit" | "application", ciphertext: Uint8Array, senderDevice: string) {
    const { data, error } = await this.sb.rpc("post_mls_message", {
      p_group: groupId,
      p_epoch: epoch,
      p_kind: kind,
      p_ciphertext: toBytea(ciphertext),
      p_sender_device: senderDevice,
    });
    if (isConflict(error, "epoch_conflict")) throw new ConflictError("epoch_conflict");
    if (error) fail(error);
    const row = (Array.isArray(data) ? data[0] : data) as { id: number; epoch: number };
    return { id: Number(row.id), epoch: Number(row.epoch) };
  }

  async fetchMessages(groupId: string, opts: { afterId?: number; minEpoch?: number; limit: number }) {
    let q = this.sb.from("mls_messages").select("*").eq("group_id", groupId);
    if (opts.afterId) q = q.gt("id", opts.afterId);
    if (opts.minEpoch !== undefined) q = q.gte("epoch", opts.minEpoch);
    const { data, error } = await q.order("id", { ascending: true }).limit(opts.limit);
    if (error) fail(error);
    return (data ?? []).map((r) => ({
      ...(r as unknown as MessageRow),
      id: Number(r.id),
      epoch: Number(r.epoch),
      ciphertext: fromBytea(r.ciphertext),
    }));
  }

  async existingMessageIds(groupId: string, ids: number[]) {
    if (!ids.length) return new Set<number>();
    const { data, error } = await this.sb.from("mls_messages").select("id").eq("group_id", groupId).in("id", ids);
    if (error) fail(error);
    return new Set((data ?? []).map((r) => Number(r.id)));
  }

  async deleteMessage(id: number) {
    const { error } = await this.sb.from("mls_messages").delete().eq("id", id);
    if (error) fail(error);
  }

  async fetchWelcomes(deviceId: string) {
    const { data, error } = await this.sb
      .from("mls_welcomes")
      .select("id, group_id, welcome")
      .eq("recipient_device", deviceId)
      .order("created_at");
    if (error) fail(error);
    return (data ?? []).map((r) => ({ id: r.id as string, group_id: r.group_id as string, welcome: fromBytea(r.welcome) }));
  }

  async deleteWelcome(id: string) {
    const { error } = await this.sb.from("mls_welcomes").delete().eq("id", id);
    if (error) fail(error);
  }

  async sendWelcome(recipientDevice: string, groupId: string, welcome: Uint8Array) {
    const { error } = await this.sb
      .from("mls_welcomes")
      .insert({ recipient_device: recipientDevice, group_id: groupId, sender_user: this.userId, welcome: toBytea(welcome) });
    if (error) fail(error);
  }

  async createLinkRequest(newDevicePublicKey: Uint8Array) {
    const { data, error } = await this.sb
      .from("link_requests")
      .insert({ new_device_public_key: toBytea(newDevicePublicKey) })
      .select("id")
      .single();
    if (error) fail(error);
    return data.id as string;
  }

  async getLinkRequest(id: string) {
    const { data, error } = await this.sb.from("link_requests").select("*").eq("id", id).maybeSingle();
    if (error) fail(error);
    if (!data) return null;
    return {
      id: data.id as string,
      new_device_public_key: fromBytea(data.new_device_public_key),
      response: data.response ? fromBytea(data.response) : null,
      expires_at: data.expires_at as string,
    };
  }

  async respondLinkRequest(id: string, response: Uint8Array) {
    const { data, error } = await this.sb
      .from("link_requests")
      .update({ response: toBytea(response) })
      .eq("id", id)
      .select("id");
    if (error) fail(error);
    if (!data?.length) fail({ message: "link request not found or expired" });
  }

  async deleteLinkRequest(id: string) {
    const { error } = await this.sb.from("link_requests").delete().eq("id", id);
    if (error) fail(error);
  }

  async familyMemberIds(familyId: string) {
    const { data, error } = await this.sb.from("family_members").select("user_id").eq("family_id", familyId);
    if (error) fail(error);
    return (data ?? []).map((r) => r.user_id as string);
  }

  async createPairGroup(familyId: string, other: string) {
    const { data, error } = await this.sb.rpc("create_pair_group", { fid: familyId, other });
    if (error) fail(error);
    return data as string;
  }

  async createCircleGroup(familyId: string) {
    const { data, error } = await this.sb.rpc("create_circle_group", { fid: familyId });
    if (error) fail(error);
    return data as string;
  }

  async setCircleMembers(groupId: string, userIds: string[]) {
    const { error } = await this.sb.rpc("set_circle_members", { p_group: groupId, user_ids: userIds });
    if (error) fail(error);
  }

  async listTermsRows(familyId: string) {
    const { data, error } = await this.sb
      .from("terms_entries")
      .select("id, author_id, family_id, audience, group_id, ciphertext, updated_at")
      .eq("family_id", familyId)
      .order("updated_at", { ascending: false });
    if (error) fail(error);
    return (data ?? []).map((r) => ({ ...(r as unknown as TermsRow), ciphertext: fromBytea(r.ciphertext) }));
  }

  async insertTermsRow(r: { id: string; family_id: string; audience: TermsAudience; group_id: string | null; ciphertext: Uint8Array }) {
    const { error } = await this.sb.from("terms_entries").insert({ ...r, ciphertext: toBytea(r.ciphertext) });
    if (error) fail(error);
  }

  async updateTermsRow(id: string, r: { audience: TermsAudience; group_id: string | null; ciphertext: Uint8Array }) {
    const { data, error } = await this.sb
      .from("terms_entries")
      .update({ ...r, ciphertext: toBytea(r.ciphertext) })
      .eq("id", id)
      .select("id");
    if (error) fail(error);
    if (!data?.length) fail({ message: "entry not found" });
  }

  async deleteTermsRow(id: string) {
    const { error } = await this.sb.from("terms_entries").delete().eq("id", id);
    if (error) fail(error);
  }

  async uploadMedia(path: string, bytes: Uint8Array) {
    const { error } = await this.sb.storage
      .from(ENCRYPTED_MEDIA_BUCKET)
      .upload(path, bytes, { contentType: "application/octet-stream", upsert: false });
    if (error) fail(error);
  }

  async downloadMedia(path: string) {
    const { data, error } = await this.sb.storage.from(ENCRYPTED_MEDIA_BUCKET).download(path);
    if (error || !data) fail(error);
    return new Uint8Array(await data.arrayBuffer());
  }

  async removeMedia(paths: string[]) {
    if (!paths.length) return;
    const { error } = await this.sb.storage.from(ENCRYPTED_MEDIA_BUCKET).remove(paths);
    if (error) fail(error);
  }

  subscribe(h: RealtimeHandlers) {
    const channels: RealtimeChannel[] = [];
    for (const gid of h.groupIds) {
      channels.push(
        this.sb
          .channel(`mls:${gid}:${h.deviceId}`)
          .on("postgres_changes", { event: "INSERT", schema: "public", table: "mls_messages", filter: `group_id=eq.${gid}` }, () =>
            h.onMessage(gid),
          )
          .on("postgres_changes", { event: "DELETE", schema: "public", table: "mls_messages" }, () => h.onMessageDeleted())
          .subscribe(),
      );
    }
    channels.push(
      this.sb
        .channel(`welcomes:${h.deviceId}`)
        .on(
          "postgres_changes",
          { event: "INSERT", schema: "public", table: "mls_welcomes", filter: `recipient_device=eq.${h.deviceId}` },
          () => h.onWelcome(),
        )
        .subscribe(),
    );
    return () => {
      for (const c of channels) void this.sb.removeChannel(c);
    };
  }
}
