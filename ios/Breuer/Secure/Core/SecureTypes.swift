import Foundation

// Value types shared by the encrypted-feed core. They mirror the crypto
// core's records (crypto/bindings/swift) and the server rows
// (supabase/migrations/20261129000002_encryption.sql) without depending on
// either, so the protocol logic can be tested with fakes.
//
// Ids are lowercase strings everywhere in the core: user ids and device ids
// are UUIDs, and the same text is written into each device's MLS credential,
// so every platform must use the lowercase form.

/// One device of one person (an MLS credential).
struct MemberRef: Hashable, Sendable, Codable {
    let userId: String
    let deviceId: String

    init(userId: String, deviceId: String) {
        self.userId = userId.lowercased()
        self.deviceId = deviceId.lowercased()
    }
}

/// A member of an MLS group with its MLS signature public key.
struct MLSMember: Hashable, Sendable {
    let ref: MemberRef
    let signatureKey: Data

    init(userId: String, deviceId: String, signatureKey: Data) {
        self.ref = MemberRef(userId: userId, deviceId: deviceId)
        self.signatureKey = signatureKey
    }

    var userId: String { ref.userId }
    var deviceId: String { ref.deviceId }
}

/// A device listed in a person's device list.
struct TrustedDevice: Hashable, Sendable {
    let deviceId: String
    let signatureKey: Data
    let addedAtUnix: UInt64

    init(deviceId: String, signatureKey: Data, addedAtUnix: UInt64 = 0) {
        self.deviceId = deviceId.lowercased()
        self.signatureKey = signatureKey
        self.addedAtUnix = addedAtUnix
    }
}

/// A person's device list (the content that the identity key signs).
struct DeviceListValue: Hashable, Sendable {
    let userId: String
    let version: UInt64
    let devices: [TrustedDevice]

    init(userId: String, version: UInt64, devices: [TrustedDevice]) {
        self.userId = userId.lowercased()
        self.version = version
        self.devices = devices
    }

    /// `DeviceList::authorizes`: listed with exactly this signature key.
    func authorizes(deviceId: String, signatureKey: Data) -> Bool {
        devices.contains { $0.deviceId == deviceId.lowercased() && $0.signatureKey == signatureKey }
    }

    func contains(deviceId: String) -> Bool {
        devices.contains { $0.deviceId == deviceId.lowercased() }
    }
}

/// How far a device list could be checked.
enum DeviceListTrust: Hashable, Sendable {
    /// Signature checked with the owner's identity public key.
    case verified
    /// Decoded but not signature-checked: no identity public key is known for
    /// this person (the server does not publish identity keys yet).
    case unverified
}

struct KnownDeviceList: Hashable, Sendable {
    let list: DeviceListValue
    let trust: DeviceListTrust
}

/// `CommitBundle` from the crypto core.
struct CommitValue: Sendable {
    let commit: Data
    let welcome: Data?
    let epoch: UInt64
    let newEpoch: UInt64
}

/// `ProcessedMessage` from the crypto core.
enum ProcessedValue: Sendable {
    case application(plaintext: Data, sender: MemberRef, epoch: UInt64)
    case commit(committer: MemberRef, newEpoch: UInt64, added: [MLSMember], removed: [MLSMember],
                selfRemoved: Bool, discardedOwnPendingCommit: Bool)
    case ownMessage
    case staleCommit(epoch: UInt64)
}

/// `JoinedGroup` from the crypto core.
struct JoinedValue: Sendable {
    let groupId: Data
    let epoch: UInt64
    let addedBy: MemberRef
    let members: [MLSMember]
}

/// Linking result on the new device.
struct LinkCompletion: Sendable {
    let userId: String
    let identitySecretKey: Data
    let backupKey: Data
    let code: String
}

/// Approval on the existing device.
struct LinkApprovalValue: Sendable {
    let response: Data
    let code: String
}

/// Opened backup.
struct BackupValue: Sendable {
    let userId: String
    let identitySecretKey: Data
    let history: Data
}

/// Encrypted file plus the 77-byte attachment key encoding.
struct EncryptedFile: Sendable {
    let ciphertext: Data
    let keyBytes: Data
}

/// The crypto failures the protocol logic needs to tell apart.
enum CryptoFailureKind: Sendable, Equatable {
    case decryptionFailed
    case invalidSignature
    case rollback
    case invalidRecoveryCode
    case pendingCommit
    case groupNotFound
    case groupAlreadyExists
    case wrongGroup
    case unexpectedMessage
    case other
}

struct CryptoFailure: Error, Sendable, Equatable {
    let kind: CryptoFailureKind
}

// MARK: - Server rows

enum DevicePlatform: String, Sendable, Codable {
    case ios, android, web
}

struct DeviceRecord: Hashable, Sendable {
    let id: String
    let userId: String
    let platform: String
    let label: String?
    let signatureKey: Data
    let createdAt: Date
    let revokedAt: Date?

    var isRevoked: Bool { revokedAt != nil }
}

struct SignedListRecord: Hashable, Sendable {
    let userId: String
    let version: UInt64
    let signedList: Data
}

struct BackupRecord: Hashable, Sendable {
    let version: UInt64
    let blob: Data
}

struct GroupRecord: Hashable, Sendable {
    let id: String
    let epoch: UInt64
}

struct MessageRecord: Hashable, Sendable {
    let id: Int64
    let groupId: String
    let epoch: UInt64
    let kind: String
    let senderUser: String?
    let senderDevice: String?
    let ciphertext: Data
    let createdAt: Date
}

struct WelcomeRecord: Hashable, Sendable {
    let id: String
    let groupId: String
    let welcome: Data
}

struct LinkRequestRecord: Hashable, Sendable {
    let id: String
    let request: Data
    let response: Data?
    let expiresAt: Date
}

struct KeyPackageStock: Hashable, Sendable {
    let oneTime: Int
    let hasLastResort: Bool
}

/// Errors the server raises that the protocol reacts to.
enum ServerFailure: Error, Sendable, Equatable {
    /// `post_mls_message`: the epoch moved on (HTTP 409, SQLSTATE PT409).
    case epochConflict
    /// `publish_device_list` / `put_backup`: version not newer (HTTP 409, PT409).
    case versionRollback
    /// `claim_key_package`: the device has no package left.
    case noKeyPackage
    /// The device row is revoked or missing.
    case deviceRevoked
}
