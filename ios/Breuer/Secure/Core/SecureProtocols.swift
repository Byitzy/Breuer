import Foundation

// The seams of the encryption core. Production implementations:
// `BreuerCryptoEngine` (crypto core via UniFFI), `SupabaseSecureServer` (also
// `JointEventServer`), `KeychainDeviceVault`, `SwiftDataPostStore` (also the
// chat and tracker-key stores of LocalStores.swift). Tests use fakes.

/// One device's crypto state (crypto `CryptoDevice`).
protocol CryptoEngine: AnyObject, Sendable {
    var userId: String { get }
    var deviceId: String { get }

    func signaturePublicKey() throws -> Data
    func exportSealedState(stateKey: Data) throws -> Data

    func generateKeyPackages(count: Int) throws -> [Data]
    func generateLastResortKeyPackage() throws -> Data

    func generateIdentity() throws -> Data
    func setIdentitySecret(_ secret: Data) throws -> Data
    func identityPublicKey() throws -> Data?
    func signDeviceList(_ list: DeviceListValue) throws -> Data
    func sealBackup(backupKey: Data, history: Data) throws -> Data
    func approveLink(request: Data, backupKey: Data) throws -> LinkApprovalValue

    func createGroup(_ groupId: Data) throws
    func selfUpdate(_ groupId: Data) throws -> CommitValue
    func addDevices(_ groupId: Data, keyPackages: [Data]) throws -> CommitValue
    func removeDevices(_ groupId: Data, devices: [MemberRef]) throws -> CommitValue
    func hasPendingCommit(_ groupId: Data) throws -> Bool
    func mergePendingCommit(_ groupId: Data) throws -> UInt64
    func clearPendingCommit(_ groupId: Data) throws
    func joinGroup(welcome: Data) throws -> JoinedValue
    func encryptMessage(_ groupId: Data, plaintext: Data) throws -> Data
    func processMessage(_ groupId: Data, message: Data) throws -> ProcessedValue
    func groupEpoch(_ groupId: Data) throws -> UInt64
    func groupMembers(_ groupId: Data) throws -> [MLSMember]
    func isGroupActive(_ groupId: Data) throws -> Bool
    func groupIds() throws -> [Data]
    func deleteGroup(_ groupId: Data) throws
}

/// New device's side of linking (crypto `LinkRequester`).
protocol LinkRequesting: AnyObject, Sendable {
    func request() throws -> Data
    func complete(response: Data) throws -> LinkCompletion
}

/// Crypto functions that are not tied to one device.
protocol CryptoToolkit: Sendable {
    func newDevice(userId: String, deviceId: String) throws -> CryptoEngine
    func restoreDevice(sealed: Data, stateKey: Data) throws -> CryptoEngine
    func generateStateKey() throws -> Data
    func generateRecoveryCode() throws -> String
    func backupKey(fromRecoveryCode code: String) throws -> Data
    func openBackup(backupKey: Data, blob: Data) throws -> BackupValue
    func verifyDeviceList(signedList: Data, identityPublicKey: Data, previous: DeviceListValue?) throws -> DeviceListValue
    func encryptAttachment(_ plaintext: Data) throws -> EncryptedFile
    func decryptAttachment(_ ciphertext: Data, keyBytes: Data) throws -> Data
    func linkRequester(deviceId: String) throws -> LinkRequesting
}

/// The encryption tables, RPCs and storage bucket of the server.
protocol SecureServer: Sendable {
    // Devices and lists
    func registerDevice(id: String, platform: DevicePlatform, label: String?, signatureKey: Data) async throws
    func device(id: String) async throws -> DeviceRecord?
    func devices(userIds: [String]) async throws -> [DeviceRecord]
    func revokeDevice(id: String) async throws
    func deviceLists(userIds: [String]) async throws -> [SignedListRecord]
    func publishDeviceList(version: UInt64, signed: Data) async throws

    // Backups
    func backup() async throws -> BackupRecord?
    func putBackup(version: UInt64, blob: Data) async throws

    // Key packages
    func keyPackageStock(deviceId: String) async throws -> KeyPackageStock
    func uploadKeyPackages(deviceId: String, packages: [Data], lastResort: Bool) async throws
    func claimKeyPackage(deviceId: String, groupId: String) async throws -> Data

    // Groups and messages
    func familyGroup(familyId: String) async throws -> GroupRecord?
    func group(id: String) async throws -> GroupRecord?
    func groupMembers(groupId: String) async throws -> [String]
    func postMessage(groupId: String, epoch: UInt64, kind: String, ciphertext: Data,
                     senderDevice: String) async throws -> (id: Int64, epoch: UInt64)
    func messages(groupId: String, afterId: Int64, minEpoch: UInt64?, limit: Int) async throws -> [MessageRecord]
    func existingMessageIds(groupId: String, among ids: [Int64]) async throws -> Set<Int64>
    func deleteMessage(id: Int64) async throws

    // Welcomes
    func welcomes(deviceId: String) async throws -> [WelcomeRecord]
    func sendWelcome(recipientDevice: String, groupId: String, welcome: Data) async throws
    func deleteWelcome(id: String) async throws

    // Linking
    func createLinkRequest(request: Data) async throws -> String
    func linkRequests() async throws -> [LinkRequestRecord]
    func linkRequest(id: String) async throws -> LinkRequestRecord?
    func respondToLinkRequest(id: String, response: Data) async throws
    func deleteLinkRequest(id: String) async throws

    // Encrypted media
    func uploadMedia(path: String, data: Data) async throws
    func downloadMedia(path: String) async throws -> Data
    func removeMedia(paths: [String]) async throws

    // Chats (section 7)
    /// `create_chat(member_ids, is_direct)`; a direct chat with the same
    /// person returns the existing one.
    func createChat(memberIds: [String], isDirect: Bool) async throws -> (chatId: String, groupId: String)
    func addChatMember(chatId: String, userId: String) async throws
    func leaveChat(chatId: String) async throws
    /// The chats this person is in, with members and group.
    func chats() async throws -> [ChatRecord]

    // Joint events (section 8)
    /// The `event_feed` and `event_chat` groups of an event this person joined.
    func eventGroups(eventId: String) async throws -> [GroupRecord]

    // Good-terms tracker (section 9)
    func termsTrackerEnabled(familyId: String) async throws -> Bool
    func setTermsTracker(familyId: String, enabled: Bool) async throws
    /// `create_pair_group(family_id, other_user)`; returns the group id.
    func createPairGroup(familyId: String, otherUser: String) async throws -> String
    /// `create_circle_group(family_id)`; returns the group id.
    func createCircleGroup(familyId: String) async throws -> String
    /// This person's circle group in the family, if it exists.
    func circleGroup(familyId: String) async throws -> GroupRecord?
    func setCircleMembers(groupId: String, userIds: [String]) async throws
    /// The entries of the family this person may read (row-level security).
    func termsEntries(familyId: String) async throws -> [TermsEntryRecord]
    func insertTermsEntry(id: String, familyId: String, audience: TermsAudience, groupId: String?,
                          ciphertext: Data) async throws
    func updateTermsEntry(id: String, audience: TermsAudience, groupId: String?, ciphertext: Data) async throws
    func deleteTermsEntry(id: String) async throws
}

/// The server-readable side of joint events (section 8): linking families,
/// joining, the schedule. The encrypted feed and chat are MLS groups.
protocol JointEventServer: Sendable {
    /// Events this person is a member of or that a family of theirs is linked to.
    func jointEvents() async throws -> [JointEventRecord]
    func jointEventMembers(eventId: String) async throws -> [String]
    /// `create_joint_event(fid, event_title)` (family admins); the creator joins.
    func createJointEvent(familyId: String, title: String) async throws -> String
    func createJointEventLink(eventId: String) async throws -> String
    /// `accept_joint_event_link(code, fid)`; returns the event id.
    func acceptJointEventLink(code: String, familyId: String) async throws -> String
    func joinJointEvent(eventId: String) async throws
    func leaveJointEvent(eventId: String) async throws
    func removeJointEventMember(eventId: String, userId: String) async throws
    func archiveJointEvent(eventId: String) async throws
    func schedule(eventId: String) async throws -> [ScheduleItemRecord]
    func addScheduleItem(eventId: String, _ item: ScheduleItemDraft) async throws
    func updateScheduleItem(id: String, _ item: ScheduleItemDraft) async throws
    func deleteScheduleItem(id: String) async throws
}

/// Where this device keeps its identity and secrets (Keychain + sealed file).
protocol DeviceVault: Sendable {
    /// The device id registered for `userId` on this phone, if any.
    func deviceId(for userId: String) throws -> String?
    func setDeviceId(_ deviceId: String?, for userId: String) throws
    /// The 32-byte key that seals the state file; created on first use.
    func stateKey(for userId: String, create: Bool) throws -> Data?
    func loadSealedState(for userId: String) throws -> Data?
    func saveSealedState(_ sealed: Data, for userId: String) throws
    func backupKey(for userId: String) throws -> Data?
    func setBackupKey(_ key: Data?, for userId: String) throws
    /// Removes this device's identity and secrets for `userId` (not the
    /// pinned identity keys of other people).
    func wipe(userId: String) throws
    /// Identity public keys of other people, pinned on first use by `owner`.
    func pinnedIdentityKey(of user: String, owner: String) throws -> Data?
    func pinIdentityKey(_ key: Data, of user: String, owner: String) throws
}

/// The local store of decrypted posts and per-group read positions.
protocol PostStore: Sendable {
    func save(_ posts: [FeedPost]) async throws
    func markDeleted(messageIds: [Int64]) async throws
    func deletedIds() async throws -> Set<Int64>
    /// Newest first; `before` pages backwards by send time.
    func posts(groupId: String, before: (sentAt: Date, messageId: Int64)?, limit: Int) async throws -> [FeedPost]
    func allPosts() async throws -> [FeedPost]
    func post(messageId: Int64) async throws -> FeedPost?
    func cursor(groupId: String) async throws -> Int64
    func setCursor(_ id: Int64, groupId: String) async throws
    /// True when the backup should be rewritten (posts changed since the last upload).
    func isBackupDirty() async throws -> Bool
    func setBackupDirty(_ dirty: Bool) async throws
}

/// Sleeping and randomness, replaceable in tests.
protocol SecureClock: Sendable {
    func now() -> Date
    func sleep(seconds: TimeInterval) async throws
    func randomJitter() -> TimeInterval
}

struct SystemSecureClock: SecureClock {
    func now() -> Date { Date() }
    func sleep(seconds: TimeInterval) async throws {
        guard seconds > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
    func randomJitter() -> TimeInterval {
        var generator = SystemRandomNumberGenerator()
        return ReconcileSchedule.jitter(using: &generator)
    }
}
