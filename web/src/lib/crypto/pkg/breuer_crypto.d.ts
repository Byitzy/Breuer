/* tslint:disable */
/* eslint-disable */

/** A device in a group, identified by its owner and device id. */
export interface MemberId {
    userId: string;
    deviceId: string;
}

/** A group member with its MLS signature public key (Ed25519, 32 bytes). */
export interface GroupMember extends MemberId {
    signaturePublicKey: Uint8Array;
}

/** One device of a person's signed device list. */
export interface DeviceEntry {
    deviceId: string;
    mlsSignaturePublicKey: Uint8Array;
    addedAtUnix: number;
}

/** A person's device list, as returned by verifyDeviceList. */
export interface DeviceList {
    userId: string;
    version: number;
    devices: DeviceEntry[];
}



/**
 * Encrypted file plus its 77-byte key record (see `AttachmentKey`).
 */
export class WebAttachment {
    private constructor();
    free(): void;
    [Symbol.dispose](): void;
    get ciphertext(): Uint8Array;
    set ciphertext(value: Uint8Array | number[]);
    get key(): Uint8Array;
    set key(value: Uint8Array | number[]);
}

/**
 * Opens a backup; returns the identity secret key and the history as one
 * object.
 */
export class WebBackup {
    private constructor();
    free(): void;
    [Symbol.dispose](): void;
    get history(): Uint8Array;
    set history(value: Uint8Array | number[]);
    get identity_secret_key(): Uint8Array;
    set identity_secret_key(value: Uint8Array | number[]);
    user_id: string;
}

/**
 * A commit for the server. Post `commit` with `epoch` as the
 * compare-and-set value; after the server accepts it call
 * `mergePendingCommit`, then deliver `welcome` (present when devices were
 * added). On `epoch_conflict` call `clearPendingCommit`.
 */
export class WebCommit {
    private constructor();
    free(): void;
    [Symbol.dispose](): void;
    get commit(): Uint8Array;
    set commit(value: Uint8Array | number[]);
    epoch: bigint;
    new_epoch: bigint;
    get welcome(): Uint8Array | undefined;
    set welcome(value: Uint8Array | number[] | null | undefined);
}

/**
 * One browser device.
 */
export class WebDevice {
    free(): void;
    [Symbol.dispose](): void;
    /**
     * Pending commit adding the devices behind `keyPackages` (one commit,
     * one Welcome for all of them).
     */
    addDevices(group_id: Uint8Array | number[], key_packages: Uint8Array[]): WebCommit;
    /**
     * Existing device: approves a scanned link request (the QR code bytes),
     * sending the identity key and `backupKey` to the new device.
     */
    approveLink(request: Uint8Array | number[], backup_key: Uint8Array | number[]): WebLinkApproval;
    /**
     * After the server rejected our commit (`epoch_conflict`).
     */
    clearPendingCommit(group_id: Uint8Array | number[]): void;
    /**
     * Creates a group with this device as its only member (epoch 0).
     */
    createGroup(group_id: Uint8Array | number[]): void;
    deleteGroup(group_id: Uint8Array | number[]): void;
    deviceId(): string;
    encryptMessage(group_id: Uint8Array | number[], plaintext: Uint8Array | number[]): Uint8Array;
    exportSealedState(state_key: Uint8Array | number[]): Uint8Array;
    /**
     * Restores from `exportSealedState` output and its 32-byte key.
     */
    static fromSealedState(sealed: Uint8Array | number[], state_key: Uint8Array | number[]): WebDevice;
    /**
     * First device only: creates the identity key; returns its public key.
     */
    generateIdentity(): Uint8Array;
    /**
     * One KeyPackage (call repeatedly for several).
     */
    generateKeyPackage(): Uint8Array;
    /**
     * `count` one-time KeyPackages (1 to 500).
     */
    generateKeyPackages(count: number): Uint8Array[];
    /**
     * One last-resort KeyPackage: reusable for several Welcomes, handed out
     * by the server only when the one-time packages have run out.
     */
    generateLastResortKeyPackage(): Uint8Array;
    groupEpoch(group_id: Uint8Array | number[]): bigint;
    /**
     * Ids of the groups stored on this device.
     */
    groupIds(): Uint8Array[];
    /**
     * The group's current members (`GroupMember[]`, one per device).
     */
    groupMembers(group_id: Uint8Array | number[]): GroupMember[];
    hasPendingCommit(group_id: Uint8Array | number[]): boolean;
    identityPublicKey(): Uint8Array | undefined;
    /**
     * True while this device is a member of the group.
     */
    isGroupActive(group_id: Uint8Array | number[]): boolean;
    joinGroup(welcome: Uint8Array | number[]): WebJoined;
    /**
     * After the server accepted our commit. Returns the new epoch.
     */
    mergePendingCommit(group_id: Uint8Array | number[]): bigint;
    constructor(user_id: string, device_id: string);
    processMessage(group_id: Uint8Array | number[], message: Uint8Array | number[]): WebProcessed;
    /**
     * Pending commit removing the given devices (`MemberId[]`).
     */
    removeDevices(group_id: Uint8Array | number[], devices: MemberId[]): WebCommit;
    /**
     * Seals a backup of this person's identity key and `history`.
     */
    sealBackup(backup_key: Uint8Array | number[], history: Uint8Array | number[]): Uint8Array;
    /**
     * Pending commit refreshing only this device's leaf; claims a new group
     * at epoch 0.
     */
    selfUpdate(group_id: Uint8Array | number[]): WebCommit;
    setIdentitySecret(secret: Uint8Array | number[]): Uint8Array;
    /**
     * Signs a device list given as its parts: parallel arrays of device
     * ids, 32-byte keys (concatenated) and timestamps.
     */
    signDeviceList(version: bigint, device_ids: string[], signature_keys_concat: Uint8Array | number[], added_at_unix: BigUint64Array | bigint[]): Uint8Array;
    signaturePublicKey(): Uint8Array;
    userId(): string;
}

/**
 * Result of joining a group. `members` is `GroupMember[]`; check each
 * against its owner's verified device list.
 */
export class WebJoined {
    private constructor();
    free(): void;
    [Symbol.dispose](): void;
    added_by_device_id: string;
    added_by_user_id: string;
    epoch: bigint;
    get group_id(): Uint8Array;
    set group_id(value: Uint8Array | number[]);
    members: GroupMember[];
}

/**
 * Existing device's answer to a scanned link request: send `response` to
 * the new device through the server and show `code` to the person.
 */
export class WebLinkApproval {
    private constructor();
    free(): void;
    [Symbol.dispose](): void;
    code: string;
    get response(): Uint8Array;
    set response(value: Uint8Array | number[]);
}

/**
 * New-device side of linking.
 */
export class WebLinkRequester {
    free(): void;
    [Symbol.dispose](): void;
    complete(response: Uint8Array | number[]): WebLinkResult;
    constructor(device_id: string);
    /**
     * Bytes to show as a QR code.
     */
    request(): Uint8Array;
}

/**
 * What the browser receives from the approving phone.
 */
export class WebLinkResult {
    private constructor();
    free(): void;
    [Symbol.dispose](): void;
    get backup_key(): Uint8Array;
    set backup_key(value: Uint8Array | number[]);
    code: string;
    get identity_secret_key(): Uint8Array;
    set identity_secret_key(value: Uint8Array | number[]);
    user_id: string;
}

/**
 * Result of processing a group message. `kind` is `"application"`,
 * `"commit"`, `"own"` or `"stale"` (nothing to do for the last two).
 *
 * For `"commit"`: the sender fields name the committer, `epoch` is the new
 * epoch, `added` and `removed` are `GroupMember[]`. Check every added
 * device against its owner's verified device list
 * (`deviceListAuthorizes`) before trusting the group.
 */
export class WebProcessed {
    private constructor();
    free(): void;
    [Symbol.dispose](): void;
    added: GroupMember[];
    discarded_own_pending_commit: boolean;
    epoch: bigint;
    kind: string;
    get plaintext(): Uint8Array;
    set plaintext(value: Uint8Array | number[]);
    removed: GroupMember[];
    self_removed: boolean;
    sender_device_id: string;
    sender_user_id: string;
}

export function backupKeyFromRecoveryCode(code: string): Uint8Array;

/**
 * `key` is the 77-byte encoding from `encryptAttachment`.
 */
export function decryptAttachment(ciphertext: Uint8Array | number[], key: Uint8Array | number[]): Uint8Array;

/**
 * True when `list` (from `verifyDeviceList`) contains `deviceId` with
 * exactly this MLS signature key. Use it on every group member.
 */
export function deviceListAuthorizes(list: DeviceList, device_id: string, signature_public_key: Uint8Array | number[]): boolean;

export function encryptAttachment(plaintext: Uint8Array | number[]): WebAttachment;

/**
 * A new 24-word recovery code.
 */
export function generateRecoveryCode(): string;

export function generateStateKey(): Uint8Array;

export function openBackup(backup_key: Uint8Array | number[], blob: Uint8Array | number[]): WebBackup;

export function sealBackup(backup_key: Uint8Array | number[], user_id: string, identity_secret_key: Uint8Array | number[], history: Uint8Array | number[]): Uint8Array;

/**
 * Verifies a signed device list with its owner's identity public key and
 * returns it as a `DeviceList`. Pass the last list accepted for that person
 * as `previous` to reject rollbacks (the new version must be higher).
 */
export function verifyDeviceList(signed: Uint8Array | number[], identity_public_key: Uint8Array | number[], previous?: DeviceList | null): DeviceList;

export type InitInput = RequestInfo | URL | Response | BufferSource | WebAssembly.Module;

export interface InitOutput {
    readonly memory: WebAssembly.Memory;
    readonly __wbg_get_webattachment_ciphertext: (a: number) => [number, number];
    readonly __wbg_get_webattachment_key: (a: number) => [number, number];
    readonly __wbg_get_webbackup_history: (a: number) => [number, number];
    readonly __wbg_get_webbackup_identity_secret_key: (a: number) => [number, number];
    readonly __wbg_get_webbackup_user_id: (a: number) => [number, number];
    readonly __wbg_get_webcommit_commit: (a: number) => [number, number];
    readonly __wbg_get_webcommit_epoch: (a: number) => bigint;
    readonly __wbg_get_webcommit_new_epoch: (a: number) => bigint;
    readonly __wbg_get_webcommit_welcome: (a: number) => [number, number];
    readonly __wbg_get_webjoined_added_by_device_id: (a: number) => [number, number];
    readonly __wbg_get_webjoined_added_by_user_id: (a: number) => [number, number];
    readonly __wbg_get_webjoined_epoch: (a: number) => bigint;
    readonly __wbg_get_webjoined_group_id: (a: number) => [number, number];
    readonly __wbg_get_webjoined_members: (a: number) => any;
    readonly __wbg_get_weblinkapproval_code: (a: number) => [number, number];
    readonly __wbg_get_weblinkapproval_response: (a: number) => [number, number];
    readonly __wbg_get_weblinkresult_backup_key: (a: number) => [number, number];
    readonly __wbg_get_weblinkresult_code: (a: number) => [number, number];
    readonly __wbg_get_weblinkresult_identity_secret_key: (a: number) => [number, number];
    readonly __wbg_get_weblinkresult_user_id: (a: number) => [number, number];
    readonly __wbg_get_webprocessed_added: (a: number) => any;
    readonly __wbg_get_webprocessed_discarded_own_pending_commit: (a: number) => number;
    readonly __wbg_get_webprocessed_epoch: (a: number) => bigint;
    readonly __wbg_get_webprocessed_kind: (a: number) => [number, number];
    readonly __wbg_get_webprocessed_plaintext: (a: number) => [number, number];
    readonly __wbg_get_webprocessed_removed: (a: number) => any;
    readonly __wbg_get_webprocessed_self_removed: (a: number) => number;
    readonly __wbg_get_webprocessed_sender_device_id: (a: number) => [number, number];
    readonly __wbg_get_webprocessed_sender_user_id: (a: number) => [number, number];
    readonly __wbg_set_webattachment_ciphertext: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webattachment_key: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webbackup_history: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webbackup_identity_secret_key: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webbackup_user_id: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webcommit_commit: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webcommit_epoch: (a: number, b: bigint) => void;
    readonly __wbg_set_webcommit_new_epoch: (a: number, b: bigint) => void;
    readonly __wbg_set_webcommit_welcome: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webjoined_added_by_device_id: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webjoined_added_by_user_id: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webjoined_epoch: (a: number, b: bigint) => void;
    readonly __wbg_set_webjoined_group_id: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webjoined_members: (a: number, b: any) => void;
    readonly __wbg_set_weblinkapproval_code: (a: number, b: number, c: number) => void;
    readonly __wbg_set_weblinkapproval_response: (a: number, b: number, c: number) => void;
    readonly __wbg_set_weblinkresult_backup_key: (a: number, b: number, c: number) => void;
    readonly __wbg_set_weblinkresult_code: (a: number, b: number, c: number) => void;
    readonly __wbg_set_weblinkresult_identity_secret_key: (a: number, b: number, c: number) => void;
    readonly __wbg_set_weblinkresult_user_id: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webprocessed_added: (a: number, b: any) => void;
    readonly __wbg_set_webprocessed_discarded_own_pending_commit: (a: number, b: number) => void;
    readonly __wbg_set_webprocessed_epoch: (a: number, b: bigint) => void;
    readonly __wbg_set_webprocessed_kind: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webprocessed_plaintext: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webprocessed_removed: (a: number, b: any) => void;
    readonly __wbg_set_webprocessed_self_removed: (a: number, b: number) => void;
    readonly __wbg_set_webprocessed_sender_device_id: (a: number, b: number, c: number) => void;
    readonly __wbg_set_webprocessed_sender_user_id: (a: number, b: number, c: number) => void;
    readonly __wbg_webattachment_free: (a: number, b: number) => void;
    readonly __wbg_webbackup_free: (a: number, b: number) => void;
    readonly __wbg_webcommit_free: (a: number, b: number) => void;
    readonly __wbg_webdevice_free: (a: number, b: number) => void;
    readonly __wbg_webjoined_free: (a: number, b: number) => void;
    readonly __wbg_weblinkapproval_free: (a: number, b: number) => void;
    readonly __wbg_weblinkrequester_free: (a: number, b: number) => void;
    readonly __wbg_weblinkresult_free: (a: number, b: number) => void;
    readonly __wbg_webprocessed_free: (a: number, b: number) => void;
    readonly backupKeyFromRecoveryCode: (a: number, b: number) => [number, number, number, number];
    readonly decryptAttachment: (a: number, b: number, c: number, d: number) => [number, number, number, number];
    readonly deviceListAuthorizes: (a: any, b: number, c: number, d: number, e: number) => [number, number, number];
    readonly encryptAttachment: (a: number, b: number) => [number, number, number];
    readonly generateRecoveryCode: () => [number, number, number, number];
    readonly generateStateKey: () => [number, number, number, number];
    readonly openBackup: (a: number, b: number, c: number, d: number) => [number, number, number];
    readonly sealBackup: (a: number, b: number, c: number, d: number, e: number, f: number, g: number, h: number) => [number, number, number, number];
    readonly verifyDeviceList: (a: number, b: number, c: number, d: number, e: any) => [number, number, number];
    readonly webdevice_addDevices: (a: number, b: number, c: number, d: number, e: number) => [number, number, number];
    readonly webdevice_approveLink: (a: number, b: number, c: number, d: number, e: number) => [number, number, number];
    readonly webdevice_clearPendingCommit: (a: number, b: number, c: number) => [number, number];
    readonly webdevice_createGroup: (a: number, b: number, c: number) => [number, number];
    readonly webdevice_deleteGroup: (a: number, b: number, c: number) => [number, number];
    readonly webdevice_deviceId: (a: number) => [number, number];
    readonly webdevice_encryptMessage: (a: number, b: number, c: number, d: number, e: number) => [number, number, number, number];
    readonly webdevice_exportSealedState: (a: number, b: number, c: number) => [number, number, number, number];
    readonly webdevice_fromSealedState: (a: number, b: number, c: number, d: number) => [number, number, number];
    readonly webdevice_generateIdentity: (a: number) => [number, number, number, number];
    readonly webdevice_generateKeyPackage: (a: number) => [number, number, number, number];
    readonly webdevice_generateKeyPackages: (a: number, b: number) => [number, number, number, number];
    readonly webdevice_generateLastResortKeyPackage: (a: number) => [number, number, number, number];
    readonly webdevice_groupEpoch: (a: number, b: number, c: number) => [bigint, number, number];
    readonly webdevice_groupIds: (a: number) => [number, number];
    readonly webdevice_groupMembers: (a: number, b: number, c: number) => [number, number, number];
    readonly webdevice_hasPendingCommit: (a: number, b: number, c: number) => [number, number, number];
    readonly webdevice_identityPublicKey: (a: number) => [number, number];
    readonly webdevice_isGroupActive: (a: number, b: number, c: number) => [number, number, number];
    readonly webdevice_joinGroup: (a: number, b: number, c: number) => [number, number, number];
    readonly webdevice_mergePendingCommit: (a: number, b: number, c: number) => [bigint, number, number];
    readonly webdevice_new: (a: number, b: number, c: number, d: number) => [number, number, number];
    readonly webdevice_processMessage: (a: number, b: number, c: number, d: number, e: number) => [number, number, number];
    readonly webdevice_removeDevices: (a: number, b: number, c: number, d: any) => [number, number, number];
    readonly webdevice_sealBackup: (a: number, b: number, c: number, d: number, e: number) => [number, number, number, number];
    readonly webdevice_selfUpdate: (a: number, b: number, c: number) => [number, number, number];
    readonly webdevice_setIdentitySecret: (a: number, b: number, c: number) => [number, number, number, number];
    readonly webdevice_signDeviceList: (a: number, b: bigint, c: number, d: number, e: number, f: number, g: number, h: number) => [number, number, number, number];
    readonly webdevice_signaturePublicKey: (a: number) => [number, number];
    readonly webdevice_userId: (a: number) => [number, number];
    readonly weblinkrequester_complete: (a: number, b: number, c: number) => [number, number, number];
    readonly weblinkrequester_new: (a: number, b: number) => [number, number, number];
    readonly weblinkrequester_request: (a: number) => [number, number, number, number];
    readonly __wbindgen_malloc: (a: number, b: number) => number;
    readonly __wbindgen_realloc: (a: number, b: number, c: number, d: number) => number;
    readonly __wbindgen_free: (a: number, b: number, c: number) => void;
    readonly __wbindgen_exn_store: (a: number) => void;
    readonly __externref_table_alloc: () => number;
    readonly __wbindgen_externrefs: WebAssembly.Table;
    readonly __externref_table_dealloc: (a: number) => void;
    readonly __externref_drop_slice: (a: number, b: number) => void;
    readonly __wbindgen_start: () => void;
}

export type SyncInitInput = BufferSource | WebAssembly.Module;

/**
 * Instantiates the given `module`, which can either be bytes or
 * a precompiled `WebAssembly.Module`.
 *
 * @param {{ module: SyncInitInput }} module - Passing `SyncInitInput` directly is deprecated.
 *
 * @returns {InitOutput}
 */
export function initSync(module: { module: SyncInitInput } | SyncInitInput): InitOutput;

/**
 * If `module_or_path` is {RequestInfo} or {URL}, makes a request and
 * for everything else, calls `WebAssembly.instantiate` directly.
 *
 * @param {{ module_or_path: InitInput | Promise<InitInput> }} module_or_path - Passing `InitInput` directly is deprecated.
 *
 * @returns {Promise<InitOutput>}
 */
export default function __wbg_init (module_or_path?: { module_or_path: InitInput | Promise<InitInput> } | InitInput | Promise<InitInput>): Promise<InitOutput>;
