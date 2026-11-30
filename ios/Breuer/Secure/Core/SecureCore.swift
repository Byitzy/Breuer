import Foundation

/// Where this device stands (docs/CLIENT-PROTOCOL.md, section 1).
enum SecureStatus: Equatable, Sendable {
    case notStarted
    /// First device: the identity exists; the recovery code must be shown and
    /// confirmed before the backup is uploaded.
    case needsRecoveryCode
    /// The person already has devices; this one must be approved or restored.
    case needsLink
    case ready
}

/// The family group as this device sees it.
enum GroupState: Equatable, Sendable {
    case ready
    /// No local group yet; a member will add this device (section 2).
    case waitingForWelcome
    /// A commit added a device its owner's list does not authorize: do not
    /// use the group until a member removes it (section 3).
    case unauthorizedMember
}

enum SecureError: Error, Equatable, Sendable {
    case notReady
    case noBackup
    case wrongRecoveryCode
    case wrongPerson
    case linkNotFound
    case linkExpired
    case groupUnavailable
    case unauthorizedMember
    case cannotRemoveThisDevice
    case conflict
}

enum SecureEvent: Sendable, Equatable {
    case statusChanged(SecureStatus)
    case postsChanged(groupId: String)
    case groupStateChanged(groupId: String, GroupState)
    /// Chat messages or the chat title of a group changed.
    case chatsChanged(groupId: String)
    /// Keys of tracker entries arrived.
    case termsKeysChanged
}

/// A photo ready to encrypt: JPEG data of the full image (at most 2048 px)
/// and of its 400 px thumbnail, with pixel sizes.
struct PreparedImage: Sendable {
    let full: Data
    let width: Int
    let height: Int
    let thumbnail: Data
    let thumbnailWidth: Int
    let thumbnailHeight: Int
}

/// One of the person's devices, for the Devices screen.
struct OwnDevice: Hashable, Sendable, Identifiable {
    let record: DeviceRecord
    let isThisDevice: Bool
    /// Listed in the signed device list.
    let isTrusted: Bool

    var id: String { record.id }
}

/// The client protocol for one signed-in person on this device: device
/// setup, key packages, MLS groups of every kind (founding, reconciliation,
/// receiving), the encrypted feeds, chats (SecureCore+Chats.swift) and the
/// good-terms tracker (SecureCore+Terms.swift). Every MLS state change is
/// serialized by an internal lock and followed by saving the sealed state.
actor SecureCore {
    static let messagePageSize = 100
    static let maxPostAttempts = 3

    let userId: String
    let platform: DevicePlatform
    private let deviceLabel: String?
    let server: SecureServer
    let toolkit: CryptoToolkit
    private let vault: DeviceVault
    /// The local store of decrypted posts, chat messages and tracker keys.
    let store: SecureStore
    let clock: SecureClock

    private var engine: CryptoEngine?
    private(set) var status: SecureStatus = .notStarted
    private var pendingRecoveryCode: String?
    private var pendingLink: (requestId: String, requester: LinkRequesting)?
    private var pendingCompletion: LinkCompletion?
    private var knownLists: [String: DeviceListValue] = [:]
    private var groupStates: [String: GroupState] = [:]
    /// Kinds of the groups seen so far (`mls_groups.kind`).
    private var groupKinds: [String: GroupKind] = [:]
    private var schedules: [String: ReconcileSchedule] = [:]
    private var reconcileInFlight: Set<String> = []
    /// Another person's published identity key differs from the one pinned.
    private(set) var identityWarning = false
    private(set) var listener: (@Sendable (SecureEvent) -> Void)?

    init(userId: String, platform: DevicePlatform = .ios, deviceLabel: String?,
         server: SecureServer, toolkit: CryptoToolkit, vault: DeviceVault, store: SecureStore,
         clock: SecureClock = SystemSecureClock()) {
        self.userId = userId.lowercased()
        self.platform = platform
        self.deviceLabel = deviceLabel
        self.server = server
        self.toolkit = toolkit
        self.vault = vault
        self.store = store
        self.clock = clock
    }

    func setListener(_ listener: (@Sendable (SecureEvent) -> Void)?) {
        self.listener = listener
    }

    var deviceId: String? { engine?.deviceId }

    func groupState(_ groupId: String) -> GroupState? { groupStates[groupId.lowercased()] }

    /// The recovery code to show once (status `.needsRecoveryCode`). Kept in
    /// memory only.
    var recoveryCodeToShow: String? { pendingRecoveryCode }

    // MARK: - Lock

    private var lockHeld = false
    private var lockWaiters: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        if !lockHeld {
            lockHeld = true
            return
        }
        await withCheckedContinuation { lockWaiters.append($0) }
    }

    private func release() {
        if lockWaiters.isEmpty {
            lockHeld = false
        } else {
            lockWaiters.removeFirst().resume()
        }
    }

    func locked<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }
        return try await body()
    }

    // MARK: - State

    func requireEngine() throws -> CryptoEngine {
        guard let engine else { throw SecureError.notReady }
        return engine
    }

    /// Seals and saves the whole device state. Called after every operation
    /// that changes it.
    func persist() throws {
        let engine = try requireEngine()
        guard let key = try vault.stateKey(for: userId, create: true) else { throw SecureError.notReady }
        try vault.saveSealedState(engine.exportSealedState(stateKey: key), for: userId)
    }

    private func setStatus(_ new: SecureStatus) {
        guard status != new else { return }
        status = new
        listener?(.statusChanged(new))
    }

    func setGroupState(_ groupId: String, _ state: GroupState) {
        guard groupStates[groupId] != state else { return }
        groupStates[groupId] = state
        listener?(.groupStateChanged(groupId: groupId, state))
    }

    // MARK: - Device setup (section 1)

    /// Loads or creates this device, registers it, and decides the status.
    @discardableResult
    func start() async throws -> SecureStatus {
        try await locked {
            try await bootstrap()
        }
        if status == .ready {
            try? await ensureKeyPackages()
        }
        return status
    }

    private func bootstrap() async throws {
        try loadOrCreateDevice()
        let engine = try requireEngine()

        // Registered on the server (a previous attempt may have failed)?
        if let row = try await server.device(id: engine.deviceId) {
            if row.isRevoked {
                try await startOver(revoke: false)
                return try await bootstrap()
            }
        } else {
            try await server.registerDevice(id: engine.deviceId, platform: platform, label: deviceLabel,
                                            signatureKey: engine.signaturePublicKey())
        }

        let lists = try await server.deviceLists(userIds: [userId])
        guard let record = lists.first(where: { $0.userId == userId }) else {
            try await becomeFirstDevice()
            return
        }
        guard let identity = try engine.identityPublicKey() else {
            setStatus(.needsLink)
            return
        }
        let list: DeviceListValue
        do {
            list = try verifyOwnList(record, identity: identity)
        } catch let failure as CryptoFailure where failure.kind == .invalidSignature {
            // Signed by another identity (another device won the race to be
            // first): this device is not trusted.
            try await startOver(revoke: true)
            setStatus(.needsLink)
            return
        }
        let me = TrustedDevice(deviceId: engine.deviceId, signatureKey: try engine.signaturePublicKey(),
                               addedAtUnix: unixNow())
        if !list.authorizes(deviceId: me.deviceId, signatureKey: me.signatureKey) {
            // We hold the identity key and our row is not revoked (checked
            // above), so an earlier publish did not finish: add ourselves.
            try await publishOwnList(identity: identity) { current in
                if let current, current.authorizes(deviceId: me.deviceId, signatureKey: me.signatureKey) {
                    return nil
                }
                return DeviceListChange.adding(me, to: current, userId: self.userId)
            }
        }
        let hasBackup = try await server.backup() != nil
        let hasBackupKey = try vault.backupKey(for: userId) != nil
        if !hasBackup || !hasBackupKey {
            pendingRecoveryCode = try toolkit.generateRecoveryCode()
            setStatus(.needsRecoveryCode)
        } else {
            setStatus(.ready)
        }
    }

    private func loadOrCreateDevice() throws {
        if engine != nil { return }
        if try vault.deviceId(for: userId) != nil,
           let key = try vault.stateKey(for: userId, create: false),
           let sealed = try vault.loadSealedState(for: userId),
           let restored = try? toolkit.restoreDevice(sealed: sealed, stateKey: key),
           restored.userId == userId {
            engine = restored
            return
        }
        try vault.wipe(userId: userId)
        let deviceId = UUID().lowercasedString
        engine = try toolkit.newDevice(userId: userId, deviceId: deviceId)
        try persist()
        try vault.setDeviceId(deviceId, for: userId)
    }

    /// Forget this device (revoking its row if asked) and create a new one,
    /// which then needs approval or the recovery code.
    private func startOver(revoke: Bool) async throws {
        if revoke, let id = engine?.deviceId {
            try? await server.revokeDevice(id: id)
        }
        engine = nil
        pendingRecoveryCode = nil
        knownLists[userId] = nil
        try vault.wipe(userId: userId)
        try loadOrCreateDevice()
        let engine = try requireEngine()
        try await server.registerDevice(id: engine.deviceId, platform: platform, label: deviceLabel,
                                        signatureKey: engine.signaturePublicKey())
    }

    private func becomeFirstDevice() async throws {
        let engine = try requireEngine()
        if try engine.identityPublicKey() == nil {
            _ = try engine.generateIdentity()
            try persist()
        }
        let me = TrustedDevice(deviceId: engine.deviceId, signatureKey: try engine.signaturePublicKey(),
                               addedAtUnix: unixNow())
        let list = DeviceListValue(userId: userId, version: 1, devices: [me])
        do {
            try await server.publishDeviceList(version: 1, signed: published(list, identity: identity(engine)))
        } catch ServerFailure.versionRollback {
            // Another device published first; its identity is the person's.
            try await startOver(revoke: true)
            setStatus(.needsLink)
            return
        }
        knownLists[userId] = list
        pendingRecoveryCode = try toolkit.generateRecoveryCode()
        setStatus(.needsRecoveryCode)
    }

    /// The person confirmed they wrote the code down: seal and upload the
    /// backup (section 1.3).
    func confirmRecoveryCodeWritten() async throws {
        try await locked {
            guard status == .needsRecoveryCode, let code = pendingRecoveryCode else { throw SecureError.notReady }
            let backupKey = try toolkit.backupKey(fromRecoveryCode: code)
            let history = try await localHistory().encoded()
            try await uploadBackup(history: history, backupKey: backupKey, replacingAnyExisting: true)
            try vault.setBackupKey(backupKey, for: userId)
            pendingRecoveryCode = nil
            try await store.setBackupDirty(false)
            setStatus(.ready)
        }
        try? await ensureKeyPackages()
    }

    /// Path B: restore with the 24-word recovery code.
    func restore(recoveryCode: String) async throws {
        try await locked {
            guard status == .needsLink else { throw SecureError.notReady }
            let backupKey: Data
            do {
                backupKey = try toolkit.backupKey(fromRecoveryCode: RecoveryCodeInput.normalized(recoveryCode))
            } catch {
                throw SecureError.wrongRecoveryCode
            }
            guard let record = try await server.backup() else { throw SecureError.noBackup }
            let opened: BackupValue
            do {
                opened = try toolkit.openBackup(backupKey: backupKey, blob: record.blob)
            } catch {
                throw SecureError.wrongRecoveryCode
            }
            guard opened.userId.lowercased() == userId else { throw SecureError.wrongPerson }
            try await adoptIdentity(secret: opened.identitySecretKey, backupKey: backupKey)
            try await importHistory(opened.history)
            setStatus(.ready)
        }
        try? await ensureKeyPackages()
    }

    /// Installs the person's identity key, then signs and publishes a device
    /// list (version + 1) that includes this device.
    private func adoptIdentity(secret: Data, backupKey: Data) async throws {
        let engine = try requireEngine()
        let identity = try engine.setIdentitySecret(secret)
        try persist()
        try vault.setBackupKey(backupKey, for: userId)
        let me = TrustedDevice(deviceId: engine.deviceId, signatureKey: try engine.signaturePublicKey(),
                               addedAtUnix: unixNow())
        try await publishOwnList(identity: identity) { current in
            if let current, current.authorizes(deviceId: me.deviceId, signatureKey: me.signatureKey) {
                return nil
            }
            return DeviceListChange.adding(me, to: current, userId: self.userId)
        }
    }

    /// Fetches and verifies the current list, applies `change`, signs and
    /// publishes it; retries when another device published in between.
    private func publishOwnList(identity: Data,
                                change: (DeviceListValue?) -> DeviceListValue?) async throws {
        for _ in 0..<3 {
            let record = try await server.deviceLists(userIds: [userId]).first { $0.userId == userId }
            let current = try record.map { try verifyOwnList($0, identity: identity) }
            guard let next = change(current) else { return }
            do {
                try await server.publishDeviceList(version: next.version,
                                                   signed: published(next, identity: identity))
                knownLists[userId] = next
                return
            } catch ServerFailure.versionRollback {
                continue
            }
        }
        throw SecureError.conflict
    }

    private func identity(_ engine: CryptoEngine) throws -> Data {
        guard let key = try engine.identityPublicKey() else { throw CryptoFailure(kind: .other) }
        return key
    }

    /// Signs `list` and wraps it with the identity public key for the server.
    private func published(_ list: DeviceListValue, identity: Data) throws -> Data {
        PublishedDeviceList.encode(identityKey: identity, signedList: try requireEngine().signDeviceList(list))
    }

    private func verifyOwnList(_ record: SignedListRecord, identity: Data) throws -> DeviceListValue {
        try verifiedList(record, identity: identity, user: userId)
    }

    /// Verifies a stored list with `identity`. A list older than one already
    /// accepted is refused; the same version must be the same list.
    private func verifiedList(_ record: SignedListRecord, identity: Data, user: String) throws -> DeviceListValue {
        guard let decoded = PublishedDeviceList.decode(record.signedList) else {
            throw CryptoFailure(kind: .invalidSignature)
        }
        if let embedded = decoded.identityKey, embedded != identity {
            throw CryptoFailure(kind: .invalidSignature)
        }
        let previous = knownLists[user]
        let list: DeviceListValue
        if let previous, previous.version == record.version {
            list = try toolkit.verifyDeviceList(signedList: decoded.signedList, identityPublicKey: identity, previous: nil)
            guard list == previous else { throw CryptoFailure(kind: .rollback) }
        } else {
            list = try toolkit.verifyDeviceList(signedList: decoded.signedList, identityPublicKey: identity,
                                                previous: previous)
        }
        guard list.userId == user, list.version == record.version else {
            throw CryptoFailure(kind: .invalidSignature)
        }
        knownLists[user] = list
        return list
    }

    // MARK: Linking, new device side (path A)

    /// Creates the link request; returns the text for the QR code.
    func beginLink() async throws -> String {
        try await locked {
            guard status == .needsLink else { throw SecureError.notReady }
            let engine = try requireEngine()
            let requester = try toolkit.linkRequester(deviceId: engine.deviceId)
            let request = try requester.request()
            let id = try await server.createLinkRequest(request: request)
            if let old = pendingLink {
                try? await server.deleteLinkRequest(id: old.requestId)
            }
            pendingLink = (id, requester)
            pendingCompletion = nil
            return LinkQRCode.text(requestId: id, request: request)
        }
    }

    /// Checks for the existing device's answer. Returns the 6-digit code to
    /// compare once it has arrived.
    func pollLink() async throws -> String? {
        try await locked {
            if let done = pendingCompletion { return done.code }
            guard let pending = pendingLink else { throw SecureError.linkNotFound }
            guard let row = try await server.linkRequest(id: pending.requestId) else {
                throw SecureError.linkExpired
            }
            guard let response = row.response else {
                if row.expiresAt < clock.now() { throw SecureError.linkExpired }
                return nil
            }
            let completion = try pending.requester.complete(response: response)
            guard completion.userId.lowercased() == userId else { throw SecureError.wrongPerson }
            pendingCompletion = completion
            return completion.code
        }
    }

    /// The person confirmed both codes match: keep the identity and join.
    func acceptLink() async throws {
        try await locked {
            guard status == .needsLink, let completion = pendingCompletion, let pending = pendingLink else {
                throw SecureError.linkNotFound
            }
            try await adoptIdentity(secret: completion.identitySecretKey, backupKey: completion.backupKey)
            try? await server.deleteLinkRequest(id: pending.requestId)
            pendingLink = nil
            pendingCompletion = nil
            if let record = try await server.backup(),
               let opened = try? toolkit.openBackup(backupKey: completion.backupKey, blob: record.blob) {
                try await importHistory(opened.history)
            }
            setStatus(.ready)
        }
        try? await ensureKeyPackages()
    }

    /// The codes did not match (or the person gave up): discard everything.
    func cancelLink() async {
        if let pending = pendingLink {
            try? await server.deleteLinkRequest(id: pending.requestId)
        }
        pendingLink = nil
        pendingCompletion = nil
    }

    // MARK: Linking, existing device side

    /// Approves a scanned QR code; returns the code to show. The response is
    /// written into the request row for the new device.
    func approveLink(qrText: String) async throws -> String {
        try await locked {
            guard status == .ready, let backupKey = try vault.backupKey(for: userId) else {
                throw SecureError.notReady
            }
            guard let scanned = LinkQRCode.decode(qrText) else { throw SecureError.linkNotFound }
            let request = scanned.request
            let candidates: [LinkRequestRecord]
            if let id = scanned.requestId {
                candidates = try await server.linkRequest(id: id).map { [$0] } ?? []
            } else {
                candidates = try await server.linkRequests()
            }
            // The row must hold the same key as the code scanned by proximity.
            guard let row = candidates.first(where: { $0.request == request && $0.response == nil }) else {
                throw SecureError.linkNotFound
            }
            guard row.expiresAt > clock.now() else { throw SecureError.linkExpired }
            let approval = try requireEngine().approveLink(request: request, backupKey: backupKey)
            try await server.respondToLinkRequest(id: row.id, response: approval.response)
            return approval.code
        }
    }

    // MARK: - Key packages (section 1.4)

    func ensureKeyPackages() async throws {
        try await locked {
            guard status == .ready else { return }
            let engine = try requireEngine()
            let stock = try await server.keyPackageStock(deviceId: engine.deviceId)
            let plan = KeyPackagePolicy.plan(for: stock)
            guard !plan.isEmpty else { return }
            // Save the private keys before the packages leave the device.
            let oneTime = plan.oneTimeToUpload > 0 ? try engine.generateKeyPackages(count: plan.oneTimeToUpload) : []
            let lastResort = plan.uploadLastResort ? try engine.generateLastResortKeyPackage() : nil
            try persist()
            if !oneTime.isEmpty {
                try await server.uploadKeyPackages(deviceId: engine.deviceId, packages: oneTime, lastResort: false)
            }
            if let lastResort {
                try await server.uploadKeyPackages(deviceId: engine.deviceId, packages: [lastResort], lastResort: true)
            }
        }
    }

    // MARK: - Devices screen (section 1.5)

    func ownDevices() async throws -> [OwnDevice] {
        let engine = try requireEngine()
        let rows = try await server.devices(userIds: [userId]).filter { !$0.isRevoked }
        var list = knownLists[userId]
        if let identity = try engine.identityPublicKey(),
           let record = try await server.deviceLists(userIds: [userId]).first(where: { $0.userId == userId }) {
            list = (try? verifyOwnList(record, identity: identity)) ?? list
        }
        return rows
            .map { row in
                OwnDevice(record: row, isThisDevice: row.id == engine.deviceId,
                          isTrusted: list?.authorizes(deviceId: row.id, signatureKey: row.signatureKey) ?? false)
            }
            .sorted { lhs, rhs in
                if lhs.isThisDevice != rhs.isThisDevice { return lhs.isThisDevice }
                return lhs.record.createdAt > rhs.record.createdAt
            }
    }

    /// Revokes the row, publishes the list without the device, and removes it
    /// from every group this device is in.
    func removeDevice(id: String) async throws {
        let deviceId = id.lowercased()
        try await locked {
            guard status == .ready else { throw SecureError.notReady }
            let engine = try requireEngine()
            guard deviceId != engine.deviceId else { throw SecureError.cannotRemoveThisDevice }
            guard let identity = try engine.identityPublicKey() else { throw SecureError.notReady }
            try await server.revokeDevice(id: deviceId)
            try await publishOwnList(identity: identity) { current in
                guard let current, current.contains(deviceId: deviceId) else { return nil }
                return DeviceListChange.removing(deviceId: deviceId, from: current)
            }
        }
        for groupBytes in (try? requireEngine().groupIds()) ?? [] {
            if let groupId = GroupIdCodec.groupId(from: groupBytes) {
                try? await reconcile(groupId: groupId, triggeredByChange: true, jitter: false)
            }
        }
    }

    // MARK: - Device lists of other people

    /// Verified lists for `users`; nil = unknown (none published, not
    /// verifiable, or signed by another key than the one pinned).
    private func loadLists(for users: Set<String>) async throws -> [String: DeviceListValue?] {
        let records = try await server.deviceLists(userIds: users.sorted())
        var result: [String: DeviceListValue?] = [:]
        for user in users { result[user] = .some(nil) }
        for record in records {
            let user = record.userId.lowercased()
            guard let key = try identityKey(for: user, record: record) else { continue }
            if let known = knownLists[user], known.version > record.version {
                result[user] = known   // the server offered an older list: keep ours
                continue
            }
            result[user] = (try? verifiedList(record, identity: key, user: user)) ?? knownLists[user]
        }
        return result
    }

    /// This person's own identity key, or another person's pinned key (pinned
    /// on first sight from the published list).
    private func identityKey(for user: String, record: SignedListRecord) throws -> Data? {
        if user == userId { return try engine?.identityPublicKey() }
        let embedded = PublishedDeviceList.decode(record.signedList)?.identityKey
        if let pinned = try vault.pinnedIdentityKey(of: user, owner: userId) {
            if let embedded, embedded != pinned {
                identityWarning = true
                return nil
            }
            return pinned
        }
        guard let embedded else { return nil }
        try vault.pinIdentityKey(embedded, of: user, owner: userId)
        return embedded
    }

    private func checkAuthorized(_ members: [MLSMember]) async throws -> Bool {
        guard !members.isEmpty else { return true }
        let lists = try await loadLists(for: Set(members.map(\.userId)))
        let known = lists.compactMapValues { $0 }
        return Reconciliation.unauthorized(members, lists: known).isEmpty
    }

    // MARK: - Groups (sections 2 to 4)

    /// Brings the family group up to date: welcomes, founding, catch-up,
    /// then reconciliation. Returns the group id.
    @discardableResult
    func syncFamily(familyId: String) async throws -> String {
        guard status == .ready else { throw SecureError.notReady }
        guard let group = try await server.familyGroup(familyId: familyId.lowercased()) else {
            throw SecureError.groupUnavailable
        }
        try await sync(group)
        return group.id
    }

    /// The same for any group this person is in (chat, event feed or chat,
    /// circle, pair): welcomes, founding (section 2 also applies to these),
    /// catch-up, reconciliation.
    @discardableResult
    func syncGroup(id: String) async throws -> GroupState? {
        guard status == .ready else { throw SecureError.notReady }
        guard let group = try await server.group(id: id.lowercased()) else { throw SecureError.groupUnavailable }
        try await sync(group)
        return groupStates[group.id]
    }

    private func sync(_ group: GroupRecord) async throws {
        groupKinds[group.id] = group.kind
        // Web devices never take part in chats (section 6).
        if platform == .web, group.kind.isChat { throw SecureError.groupUnavailable }
        try await locked {
            try await processWelcomesLocked()
            try await foundIfNeededLocked(group)
            try await catchUpLocked(groupId: group.id)
        }
        if groupStates[group.id] != .waitingForWelcome {
            try? await reconcile(groupId: group.id, triggeredByChange: false, jitter: false)
        }
        try? await flushBackupIfNeeded()
    }

    /// Every group this device is in (periodic pass).
    func localGroupIds() -> [String] {
        ((try? engine?.groupIds()) ?? []).compactMap(GroupIdCodec.groupId(from:))
    }

    /// The devices in this phone's copy of an MLS group (empty when it is
    /// not in it).
    func memberDevices(groupId: String) throws -> [MemberRef] {
        let groupId = groupId.lowercased()
        guard try hasActiveGroup(groupId) else { return [] }
        return try requireEngine().groupMembers(try groupBytes(groupId)).map(\.ref)
    }

    /// The kind of a group, from the server the first time.
    func kind(of groupId: String) async throws -> GroupKind {
        if let known = groupKinds[groupId] { return known }
        guard let record = try await server.group(id: groupId) else { throw SecureError.groupUnavailable }
        groupKinds[groupId] = record.kind
        return record.kind
    }

    /// Realtime: a welcome row for this device arrived.
    func welcomeArrived() async throws {
        try await locked { try await processWelcomesLocked() }
    }

    /// Realtime: a message row arrived in `groupId`.
    func messageArrived(groupId: String) async throws {
        try await locked { try await catchUpLocked(groupId: groupId.lowercased()) }
        try? await reconcile(groupId: groupId.lowercased(), triggeredByChange: true, jitter: true)
    }

    /// Realtime: `group_members` or devices changed; or the periodic tick.
    func membershipMayHaveChanged(groupId: String) async {
        try? await reconcile(groupId: groupId.lowercased(), triggeredByChange: true, jitter: true)
    }

    func groupBytes(_ groupId: String) throws -> Data {
        guard let bytes = GroupIdCodec.bytes(for: groupId) else { throw SecureError.groupUnavailable }
        return bytes
    }

    func hasActiveGroup(_ groupId: String) throws -> Bool {
        let engine = try requireEngine()
        let bytes = try groupBytes(groupId)
        guard try engine.groupIds().contains(bytes) else { return false }
        return try engine.isGroupActive(bytes)
    }

    private func foundIfNeededLocked(_ group: GroupRecord) async throws {
        let engine = try requireEngine()
        let bytes = try groupBytes(group.id)
        if try engine.groupIds().contains(bytes) {
            if try engine.isGroupActive(bytes) {
                if groupStates[group.id] == nil || groupStates[group.id] == .waitingForWelcome {
                    setGroupState(group.id, .ready)
                }
                return
            }
            // Removed from it: forget it and wait to be added again.
            try engine.deleteGroup(bytes)
            try persist()
            try await store.setCursor(0, groupId: group.id)
        }
        guard group.epoch == 0 else {
            setGroupState(group.id, .waitingForWelcome)
            return
        }
        try engine.createGroup(bytes)
        let commit = try engine.selfUpdate(bytes)
        try persist()
        do {
            let posted = try await server.postMessage(groupId: group.id, epoch: commit.epoch, kind: "commit",
                                                      ciphertext: commit.commit, senderDevice: engine.deviceId)
            _ = try engine.mergePendingCommit(bytes)
            try persist()
            try await store.setCursor(posted.id, groupId: group.id)
            setGroupState(group.id, .ready)
        } catch ServerFailure.epochConflict {
            try engine.clearPendingCommit(bytes)
            try engine.deleteGroup(bytes)
            try persist()
            setGroupState(group.id, .waitingForWelcome)
        }
    }

    private func processWelcomesLocked() async throws {
        let engine = try requireEngine()
        let welcomes = try await server.welcomes(deviceId: engine.deviceId)
        for welcome in welcomes {
            let groupId = welcome.groupId.lowercased()
            let bytes = try groupBytes(groupId)
            if try engine.groupIds().contains(bytes) {
                if try engine.isGroupActive(bytes) {
                    // Already in this group (a duplicate welcome).
                    try? await server.deleteWelcome(id: welcome.id)
                    continue
                }
                try engine.deleteGroup(bytes)
            }
            let joined: JoinedValue
            do {
                joined = try engine.joinGroup(welcome: welcome.welcome)
            } catch {
                // Not for us any more (for example a used key package): drop it.
                try? await server.deleteWelcome(id: welcome.id)
                continue
            }
            guard joined.groupId == bytes else {
                try? engine.deleteGroup(joined.groupId)
                try persist()
                try? await server.deleteWelcome(id: welcome.id)
                continue
            }
            try persist()
            try? await server.deleteWelcome(id: welcome.id)
            try await store.setCursor(0, groupId: groupId)
            let authorized = try await checkAuthorized(joined.members)
            setGroupState(groupId, authorized ? .ready : .unauthorizedMember)
            try await catchUpLocked(groupId: groupId, minEpoch: joined.epoch)
        }
    }

    /// Fetches and processes every message after the read position, in id
    /// order (section 4).
    func catchUpLocked(groupId: String, minEpoch explicitMinEpoch: UInt64? = nil) async throws {
        guard try hasActiveGroup(groupId) else { return }
        let engine = try requireEngine()
        let bytes = try groupBytes(groupId)
        let kind = try await kind(of: groupId)
        var cursor = try await store.cursor(groupId: groupId)
        // Right after joining, only messages from the joining epoch on are ours.
        var minEpoch = explicitMinEpoch
        if minEpoch == nil, cursor == 0 {
            minEpoch = try engine.groupEpoch(bytes)
        }
        var changedPosts = false
        var changedChats = false
        var changedKeys = false
        while true {
            let rows = try await server.messages(groupId: groupId, afterId: cursor, minEpoch: minEpoch,
                                                 limit: Self.messagePageSize)
            var posts: [FeedPost] = []
            var chats: [ChatMessage] = []
            var keys: [TermsKey] = []
            for row in rows {
                switch try await handle(row, groupId: groupId, bytes: bytes, kind: kind) {
                case .post(let post)?: posts.append(post)
                case .chat(let message)?: chats.append(message)
                case .termsKey(let key)?: keys.append(key)
                case nil: break
                }
                if try !engine.groupIds().contains(bytes) { break }
            }
            if !posts.isEmpty {
                try await store.save(posts)
                changedPosts = true
            }
            if !chats.isEmpty {
                try await store.saveChatMessages(chats)
                changedChats = true
            }
            if !keys.isEmpty {
                try await store.saveTermsKeys(keys)
                changedKeys = true
            }
            if !posts.isEmpty || !chats.isEmpty || !keys.isEmpty {
                try await store.setBackupDirty(true)
            }
            try persist()
            if let last = rows.last?.id { cursor = last }
            try await store.setCursor(cursor, groupId: groupId)
            let stillMember = try engine.groupIds().contains(bytes)
            if rows.count < Self.messagePageSize || !stillMember { break }
        }
        if changedPosts { listener?(.postsChanged(groupId: groupId)) }
        if changedChats { listener?(.chatsChanged(groupId: groupId)) }
        if changedKeys { listener?(.termsKeysChanged) }
    }

    /// What one application message turned out to be.
    private enum Received {
        case post(FeedPost)
        case chat(ChatMessage)
        case termsKey(TermsKey)
    }

    private func handle(_ row: MessageRecord, groupId: String, bytes: Data, kind: GroupKind) async throws -> Received? {
        let engine = try requireEngine()
        if row.kind == "application", row.senderDevice?.lowercased() == engine.deviceId {
            return nil   // our own message, stored when sent
        }
        let result: ProcessedValue
        do {
            result = try engine.processMessage(bytes, message: row.ciphertext)
        } catch {
            // An application message from before this device joined cannot be
            // decrypted; that is expected. A commit that does not apply is
            // skipped the same way.
            return nil
        }
        switch result {
        case .application(let plaintext, let sender, _):
            if let rowSender = row.senderUser?.lowercased(), rowSender != sender.userId { return nil }
            // Each kind of group carries only its own kinds of message.
            switch AppMessage.decode(plaintext) {
            case .post(let payload)? where kind.carriesPosts:
                let attachments = payload.attachments.filter { EncryptedMediaPath.belongs($0.path, to: groupId) }
                let clean = PostPayload(id: payload.id, body: payload.body, attachments: attachments,
                                        sentAt: payload.sentAt)
                return .post(FeedPost(messageId: row.id, groupId: groupId, senderUser: sender.userId,
                                      senderDevice: sender.deviceId, payload: clean, receivedAt: clock.now(),
                                      fromBackup: false))
            case .chat(let payload)? where kind.isChat:
                var clean = payload
                clean.attachments = payload.attachments.filter { EncryptedMediaPath.belongs($0.path, to: groupId) }
                return .chat(ChatMessage(messageId: row.id, groupId: groupId, senderUser: sender.userId,
                                         senderDevice: sender.deviceId, content: .message(clean),
                                         receivedAt: clock.now(), fromBackup: false))
            case .chatTitle(let payload)? where kind == .chat:
                return .chat(ChatMessage(messageId: row.id, groupId: groupId, senderUser: sender.userId,
                                         senderDevice: sender.deviceId, content: .title(payload.title),
                                         receivedAt: clock.now(), fromBackup: false))
            case .termsKey(let payload)? where kind.carriesTermsKeys:
                return .termsKey(TermsKey(entryId: payload.entryId, key: payload.key, senderUser: sender.userId,
                                          groupId: groupId, messageId: row.id, savedAt: clock.now()))
            default:
                return nil
            }
        case .commit(_, _, let added, let removed, let selfRemoved, _):
            if selfRemoved {
                try engine.deleteGroup(bytes)
                try persist()
                try await store.setCursor(0, groupId: groupId)
                setGroupState(groupId, .waitingForWelcome)
                return nil
            }
            if !(try await checkAuthorized(added)) {
                setGroupState(groupId, .unauthorizedMember)
            } else if groupStates[groupId] == .unauthorizedMember, !removed.isEmpty || !added.isEmpty {
                let everyone = try engine.groupMembers(bytes)
                if try await checkAuthorized(everyone) { setGroupState(groupId, .ready) }
            }
            return nil
        case .ownMessage, .staleCommit:
            return nil
        }
    }

    // MARK: - Reconciliation (section 3)

    func reconcile(groupId: String, triggeredByChange: Bool, jitter: Bool) async throws {
        let groupId = groupId.lowercased()
        guard status == .ready, !reconcileInFlight.contains(groupId) else { return }
        var schedule = schedules[groupId] ?? ReconcileSchedule()
        guard schedule.isDue(now: clock.now(), triggeredByChange: triggeredByChange) else { return }
        reconcileInFlight.insert(groupId)
        defer { reconcileInFlight.remove(groupId) }

        let engine = try requireEngine()
        let bytes = try groupBytes(groupId)
        guard try hasActiveGroup(groupId) else { return }
        // Catch up first, so "the epoch changed meanwhile" means during the
        // wait below, not commits this phone simply had not read yet.
        try await locked { try await catchUpLocked(groupId: groupId) }
        guard try hasActiveGroup(groupId) else { return }
        let epochBefore = try engine.groupEpoch(bytes)
        if jitter {
            try await clock.sleep(seconds: clock.randomJitter())
        }
        try await locked {
            try await catchUpLocked(groupId: groupId)
            guard try hasActiveGroup(groupId),
                  ReconcileSchedule.shouldProceed(epochBefore: epochBefore, epochNow: try engine.groupEpoch(bytes))
            else { return }
            schedule.markRun(at: clock.now())
            schedules[groupId] = schedule
            try await reconcileLocked(groupId: groupId, bytes: bytes)
        }
    }

    private func reconcileLocked(groupId: String, bytes: Data) async throws {
        let engine = try requireEngine()
        let members = Set(try await server.groupMembers(groupId: groupId).map { $0.lowercased() })
        let groupMembers = try engine.groupMembers(bytes)
        let lists = try await loadLists(for: members.union(groupMembers.map(\.userId)))
        let kind = try await kind(of: groupId)
        let active = Set(try await server.devices(userIds: members.sorted())
            .filter { !$0.isRevoked }
            // Web devices are never added to chats (sections 6 and 7).
            .filter { !(kind.isChat && $0.platform == DevicePlatform.web.rawValue) }
            .map { $0.id.lowercased() })
        let me = MemberRef(userId: userId, deviceId: engine.deviceId)
        let plan = Reconciliation.plan(members: members, lists: lists, activeDevices: active,
                                       groupMembers: groupMembers, me: me)
        guard !plan.isEmpty else { return }

        if !plan.remove.isEmpty {
            let commit = try engine.removeDevices(bytes, devices: plan.remove)
            try persist()
            guard try await postCommitLocked(commit, groupId: groupId, bytes: bytes) else { return }
            if groupStates[groupId] == .unauthorizedMember,
               try await checkAuthorized(try engine.groupMembers(bytes)) {
                setGroupState(groupId, .ready)
            }
        }

        guard !plan.add.isEmpty else { return }
        var claimed: [(MemberRef, Data)] = []
        for ref in plan.add {
            if let package = try? await server.claimKeyPackage(deviceId: ref.deviceId, groupId: groupId) {
                claimed.append((ref, package))
            }
        }
        guard !claimed.isEmpty else { return }
        let commit: CommitValue
        do {
            commit = try engine.addDevices(bytes, keyPackages: claimed.map(\.1))
        } catch {
            return   // a package that does not parse; try again on the next run
        }
        try persist()
        guard try await postCommitLocked(commit, groupId: groupId, bytes: bytes), let welcome = commit.welcome else {
            return
        }
        for (ref, _) in claimed {
            for attempt in 0..<3 {
                do {
                    try await server.sendWelcome(recipientDevice: ref.deviceId, groupId: groupId, welcome: welcome)
                    break
                } catch {
                    if attempt < 2 { try? await clock.sleep(seconds: 1) }
                }
            }
        }
    }

    /// Posts a pending commit. Accepted: merge. `epoch_conflict`: clear and
    /// catch up (the caller tries again later).
    private func postCommitLocked(_ commit: CommitValue, groupId: String, bytes: Data) async throws -> Bool {
        let engine = try requireEngine()
        do {
            let posted = try await server.postMessage(groupId: groupId, epoch: commit.epoch, kind: "commit",
                                                      ciphertext: commit.commit, senderDevice: engine.deviceId)
            _ = try engine.mergePendingCommit(bytes)
            try persist()
            // Our own commit comes back in the next catch-up as a stale
            // commit and is skipped there.
            _ = posted
            return true
        } catch ServerFailure.epochConflict {
            try engine.clearPendingCommit(bytes)
            try persist()
            try await catchUpLocked(groupId: groupId)
            return false
        } catch {
            try? engine.clearPendingCommit(bytes)
            try? persist()
            throw error
        }
    }

    // MARK: - Encrypted feed (section 5)

    /// Encrypts and uploads the photos, then posts the message. Returns the
    /// stored post.
    func publish(groupId: String, body: String, images: [PreparedImage]) async throws -> FeedPost {
        let groupId = groupId.lowercased()
        guard status == .ready else { throw SecureError.notReady }
        if groupStates[groupId] == .unauthorizedMember { throw SecureError.unauthorizedMember }

        var uploaded: [String] = []
        do {
            let attachments = try await encryptImages(images, groupId: groupId, uploaded: &uploaded)
            let payload = PostPayload(id: UUID().lowercasedString, body: body, attachments: attachments,
                                      sentAt: clock.now())
            let plaintext = try payload.encoded()
            let messageId = try await locked { try await sendApplicationLocked(plaintext, groupId: groupId) }
            let post = FeedPost(messageId: messageId, groupId: groupId, senderUser: userId,
                                senderDevice: try requireEngine().deviceId, payload: payload,
                                receivedAt: clock.now(), fromBackup: false)
            try await store.save([post])
            try await store.setBackupDirty(true)
            listener?(.postsChanged(groupId: groupId))
            return post
        } catch {
            if !uploaded.isEmpty { try? await server.removeMedia(paths: uploaded) }
            throw error
        }
    }

    /// Encrypts each photo and its thumbnail with fresh keys and uploads the
    /// ciphertext to `encrypted-media/<group_id>/<uuid>` (sections 5 and 7).
    /// Paths uploaded so far are appended to `uploaded`, for clean-up.
    func encryptImages(_ images: [PreparedImage], groupId: String,
                       uploaded: inout [String]) async throws -> [PostPayload.Attachment] {
        var attachments: [PostPayload.Attachment] = []
        for image in images {
            for (data, w, h, role) in [(image.full, image.width, image.height, nil as String?),
                                       (image.thumbnail, image.thumbnailWidth, image.thumbnailHeight,
                                        PostPayload.thumbRole)] {
                let encrypted = try toolkit.encryptAttachment(data)
                let path = EncryptedMediaPath.make(groupId: groupId)
                try await server.uploadMedia(path: path, data: encrypted.ciphertext)
                uploaded.append(path)
                attachments.append(.init(path: path, mime: "image/jpeg", width: w, height: h,
                                         key: encrypted.keyBytes, role: role))
            }
        }
        return attachments
    }

    /// Encrypts and posts one application message; on `epoch_conflict`
    /// catches up and tries again. Returns the `mls_messages` id.
    func sendApplicationLocked(_ plaintext: Data, groupId: String) async throws -> Int64 {
        guard try hasActiveGroup(groupId) else { throw SecureError.groupUnavailable }
        if groupStates[groupId] == .unauthorizedMember { throw SecureError.unauthorizedMember }
        let engine = try requireEngine()
        let bytes = try groupBytes(groupId)
        for _ in 0..<Self.maxPostAttempts {
            let epoch = try engine.groupEpoch(bytes)
            let message = try engine.encryptMessage(bytes, plaintext: plaintext)
            try persist()
            do {
                let posted = try await server.postMessage(groupId: groupId, epoch: epoch, kind: "application",
                                                          ciphertext: message, senderDevice: engine.deviceId)
                return posted.id
            } catch ServerFailure.epochConflict {
                try await catchUpLocked(groupId: groupId)
                guard try hasActiveGroup(groupId) else { throw SecureError.groupUnavailable }
                if groupStates[groupId] == .unauthorizedMember { throw SecureError.unauthorizedMember }
            }
        }
        throw SecureError.conflict
    }

    /// Deletes the message row (author or family admin) and the files.
    func deletePost(_ post: FeedPost) async throws {
        try await server.deleteMessage(id: post.messageId)
        let paths = post.payload.attachments.map(\.path)
        if !paths.isEmpty {
            // Storage lets the uploader and the group's family admins (for an
            // event feed: admins of a linked family) delete; anyone else's
            // attempt removes nothing.
            try? await server.removeMedia(paths: paths)
        }
        try await store.markDeleted(messageIds: [post.messageId])
        try await store.setBackupDirty(true)
        listener?(.postsChanged(groupId: post.groupId))
    }

    /// Realtime: a message row disappeared.
    func messageDeleted(id: Int64) async throws {
        if let post = try await store.post(messageId: id) {
            try await store.markDeleted(messageIds: [id])
            try await store.setBackupDirty(true)
            listener?(.postsChanged(groupId: post.groupId))
        } else if let message = try await store.chatMessage(messageId: id) {
            try await store.markDeleted(messageIds: [id])
            try await store.setBackupDirty(true)
            listener?(.chatsChanged(groupId: message.groupId))
        }
    }

    /// Drops loaded posts whose rows are gone (deleted while offline or
    /// before a backup was restored).
    func checkDeletions(groupId: String, posts: [FeedPost]) async throws {
        let ids = posts.map(\.messageId)
        guard !ids.isEmpty else { return }
        let existing = try await server.existingMessageIds(groupId: groupId.lowercased(), among: ids)
        let gone = ids.filter { !existing.contains($0) }
        guard !gone.isEmpty else { return }
        try await store.markDeleted(messageIds: gone)
        try await store.setBackupDirty(true)
        listener?(.postsChanged(groupId: groupId.lowercased()))
    }

    /// Downloads and decrypts one attachment.
    func attachmentData(_ attachment: PostPayload.Attachment, groupId: String) async throws -> Data {
        guard EncryptedMediaPath.belongs(attachment.path, to: groupId) else { throw SecureError.groupUnavailable }
        let ciphertext = try await server.downloadMedia(path: attachment.path)
        return try toolkit.decryptAttachment(ciphertext, keyBytes: attachment.key)
    }

    // MARK: - Backup of decrypted posts

    func flushBackupIfNeeded() async throws {
        guard status == .ready, try await store.isBackupDirty(),
              let backupKey = try vault.backupKey(for: userId) else { return }
        try await locked {
            let local = try await localHistory()
            try await uploadBackup(history: try local.encoded(), backupKey: backupKey, replacingAnyExisting: false)
            try await store.setBackupDirty(false)
        }
    }

    /// Seals `history` (merged with what other devices uploaded) and stores
    /// it with the next version; retries on `version_rollback`.
    private func uploadBackup(history: Data, backupKey: Data, replacingAnyExisting: Bool) async throws {
        let engine = try requireEngine()
        var merged = FeedHistory.decode(history) ?? FeedHistory()
        for _ in 0..<3 {
            let current = try await server.backup()
            if let current, !replacingAnyExisting,
               let opened = try? toolkit.openBackup(backupKey: backupKey, blob: current.blob),
               let theirs = FeedHistory.decode(opened.history) {
                merged = merged.merged(with: theirs)
                try await importHistory(try theirs.encoded())
            }
            let blob = try engine.sealBackup(backupKey: backupKey, history: merged.encoded())
            do {
                try await server.putBackup(version: (current?.version ?? 0) + 1, blob: blob)
                return
            } catch ServerFailure.versionRollback {
                continue
            }
        }
        throw SecureError.conflict
    }

    /// Everything the backup holds, from the local store.
    func localHistory() async throws -> FeedHistory {
        try await FeedHistory(posts: store.allPosts(), chats: store.allChatMessages(),
                              termsKeys: store.allTermsKeys(), deleted: store.deletedIds())
    }

    func importHistory(_ data: Data) async throws {
        guard let history = FeedHistory.decode(data) else { return }
        let deleted = Set(history.deleted)
        if !deleted.isEmpty { try await store.markDeleted(messageIds: Array(deleted)) }
        var fresh: [FeedPost] = []
        for post in history.feedPosts(receivedAt: clock.now()) where !deleted.contains(post.messageId) {
            if try await store.post(messageId: post.messageId) == nil { fresh.append(post) }
        }
        if !fresh.isEmpty {
            try await store.save(fresh)
            for groupId in Set(fresh.map(\.groupId)) { listener?(.postsChanged(groupId: groupId)) }
        }
        var freshChats: [ChatMessage] = []
        for message in history.chatMessages(receivedAt: clock.now()) where !deleted.contains(message.messageId) {
            if try await store.chatMessage(messageId: message.messageId) == nil { freshChats.append(message) }
        }
        if !freshChats.isEmpty {
            try await store.saveChatMessages(freshChats)
            for groupId in Set(freshChats.map(\.groupId)) { listener?(.chatsChanged(groupId: groupId)) }
        }
        var freshKeys: [TermsKey] = []
        // Restored keys count as the oldest, so a key this phone already has
        // for a newer version of the entry stays first.
        for key in history.restoredTermsKeys(savedAt: Date(timeIntervalSince1970: 0)) {
            let known = try await store.termsKeys(entryId: key.entryId)
            if !known.contains(where: { $0.key == key.key }) { freshKeys.append(key) }
        }
        if !freshKeys.isEmpty {
            try await store.saveTermsKeys(freshKeys)
            listener?(.termsKeysChanged)
        }
    }

    /// Reads the server's backup again (another of this person's devices may
    /// have added keys of "only me" tracker entries).
    func refreshFromBackup() async throws {
        guard status == .ready, let backupKey = try vault.backupKey(for: userId),
              let record = try await server.backup(),
              let opened = try? toolkit.openBackup(backupKey: backupKey, blob: record.blob) else { return }
        try await importHistory(opened.history)
    }

    // MARK: - Helpers

    func unixNow() -> UInt64 {
        UInt64(max(0, clock.now().timeIntervalSince1970))
    }
}
