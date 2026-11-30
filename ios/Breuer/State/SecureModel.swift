import Foundation
import Observation
import Supabase
import UIKit

/// Main-actor face of `SecureCore` for the views: device setup status, the
/// recovery code, linking, devices, and live updates of every group (family
/// feeds, chats, joint events, tracker audiences).
@MainActor
@Observable
final class SecureModel {
    enum Phase: Equatable {
        case starting
        case needsRecoveryCode
        case needsLink
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .starting
    private(set) var isWorking = false
    /// Bumped when the posts of a group change, so feeds reload.
    private(set) var postsRevision: [String: Int] = [:]
    private(set) var groupStates: [String: GroupState] = [:]
    /// Bumped when a chat's messages or title change.
    private(set) var chatsRevision: [String: Int] = [:]
    /// Bumped on any chat change or when this person joins or leaves a group
    /// (the Chats list reloads).
    private(set) var chatListRevision = 0
    /// Bumped when joint events, their members or schedules change (the
    /// Events list and the open event reload).
    private(set) var eventsRevision = 0
    /// Bumped when keys of tracker entries arrive.
    private(set) var termsRevision = 0
    /// Another person's identity key changed since it was pinned.
    private(set) var identityWarning = false
    var errorMessage: String?

    let userId: UUID
    @ObservationIgnored let core: SecureCore
    @ObservationIgnored private let client: SupabaseClient

    init(client: SupabaseClient, userId: UUID) throws {
        self.client = client
        self.userId = userId
        let store = try SwiftDataPostStore.open(userId: userId.lowercasedString)
        core = SecureCore(
            userId: userId.lowercasedString,
            platform: .ios,
            deviceLabel: UIDevice.current.model,
            server: SupabaseSecureServer(client: client),
            toolkit: BreuerCryptoToolkit(),
            vault: KeychainDeviceVault(),
            store: store
        )
    }

    /// The local store of decrypted posts, chat messages and tracker keys.
    var store: SecureStore { core.store }

    // MARK: Start

    func start() async {
        phase = .starting
        await core.setListener { [weak self] event in
            guard let self else { return }
            Task { @MainActor in self.apply(event) }
        }
        do {
            apply(.statusChanged(try await core.start()))
        } catch {
            phase = .failed(SecureErrorText.message(for: error))
        }
    }

    private func apply(_ event: SecureEvent) {
        switch event {
        case .statusChanged(let status):
            switch status {
            case .notStarted: phase = .starting
            case .needsRecoveryCode: phase = .needsRecoveryCode
            case .needsLink: phase = .needsLink
            case .ready: phase = .ready
            }
        case .postsChanged(let groupId):
            postsRevision[groupId, default: 0] += 1
        case .groupStateChanged(let groupId, let state):
            groupStates[groupId] = state
        case .chatsChanged(let groupId):
            chatsRevision[groupId, default: 0] += 1
            chatListRevision += 1
        case .termsKeysChanged:
            termsRevision += 1
        }
    }

    private func run<T: Sendable>(_ body: () async throws -> T) async -> T? {
        isWorking = true
        defer { isWorking = false }
        do {
            return try await body()
        } catch {
            errorMessage = SecureErrorText.message(for: error)
            return nil
        }
    }

    // MARK: Recovery code

    func recoveryCode() async -> String? {
        await core.recoveryCodeToShow
    }

    func confirmRecoveryCodeWritten() async -> Bool {
        await run { try await core.confirmRecoveryCodeWritten() } != nil
    }

    func restore(recoveryCode: String) async -> Bool {
        await run { try await core.restore(recoveryCode: recoveryCode) } != nil
    }

    // MARK: Linking

    /// New device: the text to show as a QR code.
    func beginLink() async -> String? {
        await run { try await core.beginLink() }
    }

    /// New device: waits (polling every 2 seconds) for the approval; returns
    /// the code to compare, or nil when cancelled or failed.
    func waitForApproval() async -> String? {
        while !Task.isCancelled {
            do {
                if let code = try await core.pollLink() { return code }
            } catch {
                errorMessage = SecureErrorText.message(for: error)
                return nil
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        return nil
    }

    func acceptLink() async -> Bool {
        await run { try await core.acceptLink() } != nil
    }

    func cancelLink() async {
        await core.cancelLink()
    }

    /// Existing device: approve a scanned QR code; returns the code to show.
    func approve(qrText: String) async -> String? {
        await run { try await core.approveLink(qrText: qrText) }
    }

    // MARK: Devices

    func ownDevices() async -> [OwnDevice]? {
        await run { try await core.ownDevices() }
    }

    func removeDevice(id: String) async -> Bool {
        await run { try await core.removeDevice(id: id) } != nil
    }

    // MARK: Family group

    /// Brings the family group up to date; returns its group id.
    func syncFamily(_ familyId: UUID) async -> String? {
        do {
            let groupId = try await core.syncFamily(familyId: familyId.lowercasedString)
            identityWarning = await core.identityWarning
            return groupId
        } catch {
            errorMessage = SecureErrorText.message(for: error)
            return nil
        }
    }

    /// Brings any group up to date (chat, event feed or chat, circle, pair).
    func syncGroup(_ groupId: String) async -> GroupState? {
        do {
            let state = try await core.syncGroup(id: groupId)
            identityWarning = await core.identityWarning
            return state
        } catch {
            errorMessage = SecureErrorText.message(for: error)
            return nil
        }
    }

    /// Long-running while signed in and set up: Realtime inserts and deletes
    /// of `mls_messages` in every group this person is in (row-level security
    /// filters them), welcomes for this device, changes to group membership,
    /// to chats and their members, and to joint events, their members and
    /// schedules; plus the once-a-minute pass over every local group.
    func listenEverywhere(familyIds: [UUID] = []) async {
        guard phase == .ready, let deviceId = await core.deviceId else { return }
        let core = core
        let me = userId.lowercasedString
        let channel = client.channel("e2ee-all-\(deviceId)")
        let inserts = channel.postgresChange(InsertAction.self, schema: "public", table: "mls_messages")
        let deletes = channel.postgresChange(DeleteAction.self, schema: "public", table: "mls_messages")
        let welcomes = channel.postgresChange(InsertAction.self, schema: "public", table: "mls_welcomes",
                                              filter: .eq("recipient_device", value: deviceId))
        let joined = channel.postgresChange(InsertAction.self, schema: "public", table: "group_members")
        let left = channel.postgresChange(DeleteAction.self, schema: "public", table: "group_members")
        // Lists only: what changed is read again from the server.
        let chatChanges = ["chats", "chat_members"].map {
            channel.postgresChange(AnyAction.self, schema: "public", table: $0)
        }
        let eventChanges = ["joint_events", "joint_event_members", "joint_event_schedule"].map {
            channel.postgresChange(AnyAction.self, schema: "public", table: $0)
        }
        do {
            try await channel.subscribeWithError()
        } catch {
            await client.removeChannel(channel)
            return
        }
        try? await core.welcomeArrived()

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await insertion in inserts {
                    if let groupId = insertion.record["group_id"]?.stringValue {
                        try? await core.messageArrived(groupId: groupId)
                    }
                }
            }
            group.addTask {
                for await deletion in deletes {
                    if let id = deletion.oldRecord["id"]?.intValue {
                        try? await core.messageDeleted(id: Int64(id))
                    }
                }
            }
            group.addTask {
                for await _ in welcomes {
                    try? await core.welcomeArrived()
                    await MainActor.run { self.chatListRevision += 1 }
                }
            }
            group.addTask {
                for await change in joined {
                    let groupId = change.record["group_id"]?.stringValue
                    if change.record["user_id"]?.stringValue?.lowercased() == me {
                        await MainActor.run { self.chatListRevision += 1 }
                    }
                    if let groupId { await core.membershipMayHaveChanged(groupId: groupId) }
                }
            }
            group.addTask {
                for await change in left {
                    if let groupId = change.oldRecord["group_id"]?.stringValue {
                        await core.membershipMayHaveChanged(groupId: groupId)
                    }
                    await MainActor.run { self.chatListRevision += 1 }
                }
            }
            for changes in chatChanges {
                group.addTask {
                    for await _ in changes {
                        await MainActor.run { self.chatListRevision += 1 }
                    }
                }
            }
            for changes in eventChanges {
                group.addTask {
                    for await _ in changes {
                        await MainActor.run { self.eventsRevision += 1 }
                    }
                }
            }
            let families = familyIds.map(\.lowercasedString)
            group.addTask {
                // Tracker keys follow audience changes (every 10 minutes).
                await core.maintainTerms(familyIds: families)
                var tick = 0
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(ReconcileSchedule.minimumInterval * 1_000_000_000))
                    if Task.isCancelled { break }
                    tick += 1
                    if tick % 10 == 0 { await core.maintainTerms(familyIds: families) }
                }
            }
            group.addTask {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(ReconcileSchedule.minimumInterval * 1_000_000_000))
                    if Task.isCancelled { break }
                    try? await core.welcomeArrived()
                    for groupId in await core.localGroupIds() {
                        try? await core.reconcile(groupId: groupId, triggeredByChange: false, jitter: true)
                    }
                    try? await core.ensureKeyPackages()
                    try? await core.flushBackupIfNeeded()
                }
            }
            await group.waitForAll()
        }
        await client.removeChannel(channel)
    }

    /// Long-running while the feed is on screen: Realtime inserts and deletes
    /// of `mls_messages` in the group and welcomes for this device, plus a
    /// once-a-minute pass (membership, key packages, backup).
    func listen(groupId: String) async {
        guard let deviceId = await core.deviceId else { return }
        let core = core
        let channel = client.channel("e2ee-\(groupId)")
        let inserts = channel.postgresChange(InsertAction.self, schema: "public", table: "mls_messages",
                                             filter: .eq("group_id", value: groupId))
        // Realtime cannot filter deletes; only the row id arrives.
        let deletes = channel.postgresChange(DeleteAction.self, schema: "public", table: "mls_messages")
        let welcomes = channel.postgresChange(InsertAction.self, schema: "public", table: "mls_welcomes",
                                              filter: .eq("recipient_device", value: deviceId))
        do {
            try await channel.subscribeWithError()
        } catch {
            await client.removeChannel(channel)
            return
        }
        // Anything that arrived before the subscription was active.
        try? await core.messageArrived(groupId: groupId)

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in inserts {
                    try? await core.messageArrived(groupId: groupId)
                }
            }
            group.addTask {
                for await deletion in deletes {
                    if let id = deletion.oldRecord["id"]?.intValue {
                        try? await core.messageDeleted(id: Int64(id))
                    }
                }
            }
            group.addTask {
                for await _ in welcomes {
                    try? await core.welcomeArrived()
                    try? await core.messageArrived(groupId: groupId)
                }
            }
            group.addTask {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(ReconcileSchedule.minimumInterval * 1_000_000_000))
                    if Task.isCancelled { break }
                    try? await core.welcomeArrived()
                    try? await core.reconcile(groupId: groupId, triggeredByChange: false, jitter: true)
                    try? await core.ensureKeyPackages()
                    try? await core.flushBackupIfNeeded()
                }
            }
            await group.waitForAll()
        }
        await client.removeChannel(channel)
    }

    /// When the app goes to the background.
    func flushBackup() async {
        try? await core.flushBackupIfNeeded()
    }
}

/// Sentences for the errors the setup and feed screens show.
enum SecureErrorText {
    static func message(for error: Error) -> String {
        switch error {
        case let error as SecureError:
            switch error {
            case .notReady: return String(localized: "secure.error.notReady")
            case .noBackup: return String(localized: "secure.error.noBackup")
            case .wrongRecoveryCode: return String(localized: "secure.error.wrongRecoveryCode")
            case .wrongPerson: return String(localized: "secure.error.wrongPerson")
            case .linkNotFound: return String(localized: "secure.error.linkNotFound")
            case .linkExpired: return String(localized: "secure.error.linkExpired")
            case .groupUnavailable: return String(localized: "secure.error.groupUnavailable")
            case .unauthorizedMember: return String(localized: "secure.error.unauthorizedMember")
            case .cannotRemoveThisDevice: return String(localized: "secure.error.cannotRemoveThisDevice")
            case .conflict: return String(localized: "secure.error.conflict")
            }
        case let error as TermsError:
            switch error {
            case .invalidSubject: return String(localized: "terms.error.subject")
            case .notAuthor: return String(localized: "error.notAllowed")
            }
        case is CryptoFailure:
            return String(localized: "secure.error.crypto")
        case is ServerFailure:
            return String(localized: "secure.error.conflict")
        default:
            return ErrorText.message(for: error)
        }
    }
}
