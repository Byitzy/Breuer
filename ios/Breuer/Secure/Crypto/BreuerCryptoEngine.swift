import Foundation

// Adapter from the generated UniFFI binding (BreuerCrypto.swift, copied into
// the app by scripts/build-crypto.sh) to the core's protocols. Errors are
// mapped to `CryptoFailure`; their messages are never logged.

final class BreuerCryptoEngine: CryptoEngine, @unchecked Sendable {
    private let device: CryptoDevice
    let userId: String
    let deviceId: String

    init(device: CryptoDevice) throws {
        self.device = device
        self.userId = try mapped { try device.userId() }.lowercased()
        self.deviceId = try mapped { try device.deviceId() }.lowercased()
    }

    func signaturePublicKey() throws -> Data { try mapped { try device.signaturePublicKey() } }

    func exportSealedState(stateKey: Data) throws -> Data {
        try mapped { try device.exportSealedState(stateKey: stateKey) }
    }

    func generateKeyPackages(count: Int) throws -> [Data] {
        try mapped { try device.generateKeyPackages(count: UInt32(clamping: count)) }
    }

    func generateLastResortKeyPackage() throws -> Data {
        try mapped { try device.generateLastResortKeyPackage() }
    }

    func generateIdentity() throws -> Data { try mapped { try device.generateIdentity() } }

    func setIdentitySecret(_ secret: Data) throws -> Data {
        try mapped { try device.setIdentitySecret(secret: secret) }
    }

    func identityPublicKey() throws -> Data? { try mapped { try device.identityPublicKey() } }

    func signDeviceList(_ list: DeviceListValue) throws -> Data {
        try mapped { try device.signDeviceList(list: list.binding) }
    }

    func sealBackup(backupKey: Data, history: Data) throws -> Data {
        try mapped { try device.sealBackup(backupKey: backupKey, history: history) }
    }

    func approveLink(request: Data, backupKey: Data) throws -> LinkApprovalValue {
        let approval = try mapped { try device.approveLink(request: request, backupKey: backupKey) }
        return LinkApprovalValue(response: approval.response, code: approval.code)
    }

    func createGroup(_ groupId: Data) throws { try mapped { try device.createGroup(groupId: groupId) } }

    func selfUpdate(_ groupId: Data) throws -> CommitValue {
        try mapped { try device.selfUpdate(groupId: groupId) }.value
    }

    func addDevices(_ groupId: Data, keyPackages: [Data]) throws -> CommitValue {
        try mapped { try device.addDevices(groupId: groupId, keyPackages: keyPackages) }.value
    }

    func removeDevices(_ groupId: Data, devices: [MemberRef]) throws -> CommitValue {
        let ids = devices.map { MemberId(userId: $0.userId, deviceId: $0.deviceId) }
        return try mapped { try device.removeDevices(groupId: groupId, devices: ids) }.value
    }

    func hasPendingCommit(_ groupId: Data) throws -> Bool {
        try mapped { try device.hasPendingCommit(groupId: groupId) }
    }

    func mergePendingCommit(_ groupId: Data) throws -> UInt64 {
        try mapped { try device.mergePendingCommit(groupId: groupId) }
    }

    func clearPendingCommit(_ groupId: Data) throws {
        try mapped { try device.clearPendingCommit(groupId: groupId) }
    }

    func joinGroup(welcome: Data) throws -> JoinedValue {
        let joined = try mapped { try device.joinGroup(welcome: welcome) }
        return JoinedValue(groupId: joined.groupId, epoch: joined.epoch, addedBy: joined.addedBy.value,
                           members: joined.members.map(\.value))
    }

    func encryptMessage(_ groupId: Data, plaintext: Data) throws -> Data {
        try mapped { try device.encryptMessage(groupId: groupId, plaintext: plaintext) }
    }

    func processMessage(_ groupId: Data, message: Data) throws -> ProcessedValue {
        switch try mapped({ try device.processMessage(groupId: groupId, message: message) }) {
        case .application(let plaintext, let sender, let epoch):
            return .application(plaintext: plaintext, sender: sender.value, epoch: epoch)
        case .commitApplied(let committer, let newEpoch, let added, let removed, let selfRemoved, let discarded):
            return .commit(committer: committer.value, newEpoch: newEpoch, added: added.map(\.value),
                           removed: removed.map(\.value), selfRemoved: selfRemoved,
                           discardedOwnPendingCommit: discarded)
        case .ownMessage:
            return .ownMessage
        case .staleCommit(let epoch):
            return .staleCommit(epoch: epoch)
        }
    }

    func groupEpoch(_ groupId: Data) throws -> UInt64 { try mapped { try device.groupEpoch(groupId: groupId) } }

    func groupMembers(_ groupId: Data) throws -> [MLSMember] {
        try mapped { try device.groupMembers(groupId: groupId) }.map(\.value)
    }

    func isGroupActive(_ groupId: Data) throws -> Bool { try mapped { try device.isGroupActive(groupId: groupId) } }

    func groupIds() throws -> [Data] { try mapped { try device.groupIds() } }

    func deleteGroup(_ groupId: Data) throws { try mapped { try device.deleteGroup(groupId: groupId) } }
}

final class BreuerLinkRequester: LinkRequesting, @unchecked Sendable {
    private let requester: LinkRequester

    init(deviceId: String) throws {
        requester = try mapped { try LinkRequester(deviceId: deviceId) }
    }

    func request() throws -> Data { try mapped { try requester.request() } }

    func complete(response: Data) throws -> LinkCompletion {
        let result = try mapped { try requester.complete(response: response) }
        return LinkCompletion(userId: result.userId, identitySecretKey: result.identitySecretKey,
                              backupKey: result.backupKey, code: result.code)
    }
}

struct BreuerCryptoToolkit: CryptoToolkit {
    func newDevice(userId: String, deviceId: String) throws -> CryptoEngine {
        try BreuerCryptoEngine(device: mapped { try CryptoDevice(userId: userId.lowercased(), deviceId: deviceId.lowercased()) })
    }

    func restoreDevice(sealed: Data, stateKey: Data) throws -> CryptoEngine {
        try BreuerCryptoEngine(device: mapped { try CryptoDevice.fromSealedState(sealed: sealed, stateKey: stateKey) })
    }

    func generateStateKey() throws -> Data { try mapped { try BreuerCrypto_generateStateKey() } }

    func generateRecoveryCode() throws -> String { try mapped { try BreuerCrypto_generateRecoveryCode() } }

    func backupKey(fromRecoveryCode code: String) throws -> Data {
        try mapped { try backupKeyFromRecoveryCode(code: code) }
    }

    func openBackup(backupKey: Data, blob: Data) throws -> BackupValue {
        let contents = try mapped { try BreuerCrypto_openBackup(backupKey: backupKey, blob: blob) }
        return BackupValue(userId: contents.userId, identitySecretKey: contents.identitySecretKey,
                           history: contents.history)
    }

    func verifyDeviceList(signedList: Data, identityPublicKey: Data, previous: DeviceListValue?) throws -> DeviceListValue {
        try mapped {
            try BreuerCrypto_verifyDeviceList(signedList: signedList, identityPublicKey: identityPublicKey,
                                              previous: previous?.binding)
        }.value
    }

    func encryptAttachment(_ plaintext: Data) throws -> EncryptedFile {
        let encrypted = try mapped { try BreuerCrypto_encryptAttachment(plaintext: plaintext) }
        return EncryptedFile(ciphertext: encrypted.ciphertext,
                             keyBytes: try mapped { try attachmentKeyToBytes(key: encrypted.key) })
    }

    func decryptAttachment(_ ciphertext: Data, keyBytes: Data) throws -> Data {
        let key = try mapped { try attachmentKeyFromBytes(bytes: keyBytes) }
        return try mapped { try BreuerCrypto_decryptAttachment(ciphertext: ciphertext, key: key) }
    }

    func linkRequester(deviceId: String) throws -> LinkRequesting {
        try BreuerLinkRequester(deviceId: deviceId)
    }
}

// The binding's free functions share names with `CryptoToolkit`'s methods;
// these aliases call the module-level ones unambiguously.
private func BreuerCrypto_generateStateKey() throws -> Data { try generateStateKey() }
private func BreuerCrypto_generateRecoveryCode() throws -> String { try generateRecoveryCode() }
private func BreuerCrypto_openBackup(backupKey: Data, blob: Data) throws -> BackupContents {
    try openBackup(backupKey: backupKey, blob: blob)
}
private func BreuerCrypto_verifyDeviceList(signedList: Data, identityPublicKey: Data, previous: DeviceList?) throws -> DeviceList {
    try verifyDeviceList(signedList: signedList, identityPublicKey: identityPublicKey, previous: previous)
}
private func BreuerCrypto_encryptAttachment(plaintext: Data) throws -> EncryptedAttachment {
    try encryptAttachment(plaintext: plaintext)
}
private func BreuerCrypto_decryptAttachment(ciphertext: Data, key: AttachmentKey) throws -> Data {
    try decryptAttachment(ciphertext: ciphertext, key: key)
}

/// Runs a binding call and maps `CryptoError` to `CryptoFailure`.
private func mapped<T>(_ body: () throws -> T) throws -> T {
    do {
        return try body()
    } catch let error as CryptoError {
        throw CryptoFailure(kind: error.kind)
    }
}

private extension CryptoError {
    var kind: CryptoFailureKind {
        switch self {
        case .DecryptionFailed, .HashMismatch: .decryptionFailed
        case .InvalidSignature: .invalidSignature
        case .DeviceListRollback: .rollback
        case .InvalidRecoveryCode: .invalidRecoveryCode
        case .PendingCommit: .pendingCommit
        case .GroupNotFound: .groupNotFound
        case .GroupAlreadyExists: .groupAlreadyExists
        case .WrongGroup: .wrongGroup
        case .UnexpectedMessage: .unexpectedMessage
        default: .other
        }
    }
}

private extension CommitBundle {
    var value: CommitValue { CommitValue(commit: commit, welcome: welcome, epoch: epoch, newEpoch: newEpoch) }
}

private extension MemberId {
    var value: MemberRef { MemberRef(userId: userId, deviceId: deviceId) }
}

private extension GroupMember {
    var value: MLSMember { MLSMember(userId: userId, deviceId: deviceId, signatureKey: signaturePublicKey) }
}

private extension DeviceList {
    var value: DeviceListValue {
        DeviceListValue(userId: userId, version: version,
                        devices: devices.map { TrustedDevice(deviceId: $0.deviceId, signatureKey: $0.mlsSignaturePublicKey,
                                                             addedAtUnix: $0.addedAtUnix) })
    }
}

private extension DeviceListValue {
    var binding: DeviceList {
        DeviceList(userId: userId, version: version,
                   devices: devices.map { DeviceEntry(deviceId: $0.deviceId, mlsSignaturePublicKey: $0.signatureKey,
                                                      addedAtUnix: $0.addedAtUnix) })
    }
}
