import Foundation
import Observation
import Supabase

/// Top-level app state: auth session, profile, family memberships and the
/// currently selected family (remembered in UserDefaults).
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case launching
        case signedOut
        case onboarding
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .launching
    private(set) var userId: UUID?
    private(set) var email: String?
    private(set) var profile: Profile?
    private(set) var memberships: [Membership] = []
    private(set) var selectedFamilyId: UUID?
    /// End-to-end encryption for the signed-in person on this device.
    private(set) var secure: SecureModel?

    let repository: Repository
    @ObservationIgnored private let defaults: UserDefaults

    init(client: SupabaseClient, defaults: UserDefaults = .standard) {
        self.repository = Repository(client: client)
        self.defaults = defaults
    }

    var client: SupabaseClient { repository.client }

    var currentMembership: Membership? {
        memberships.first { $0.family.id == selectedFamilyId } ?? memberships.first
    }

    var currentFamily: Family? { currentMembership?.family }
    var currentRole: MemberRole? { currentMembership?.role }
    var displayName: String { profile?.displayName ?? "" }

    // MARK: Auth

    /// Long-running: call from the root view's `.task`.
    func observeAuthChanges() async {
        for await (event, session) in client.auth.authStateChanges {
            switch event {
            case .initialSession, .signedIn, .userUpdated:
                if let session {
                    await didSignIn(user: session.user)
                } else {
                    didSignOut()
                }
            case .signedOut, .userDeleted:
                didSignOut()
            default:
                break
            }
        }
    }

    private func didSignIn(user: User) async {
        let alreadyLoaded = userId == user.id && (phase == .ready || phase == .onboarding)
        userId = user.id
        email = user.email
        if !alreadyLoaded {
            await reload()
        }
        await startSecure(for: user.id)
    }

    /// After a failure to open the encrypted store or start device setup.
    func retrySecure() async {
        guard let userId else { return }
        secure = nil
        await startSecure(for: userId)
    }

    /// Device setup (docs/CLIENT-PROTOCOL.md, section 1) runs once per
    /// signed-in person; the feed and Devices screens use the result.
    private func startSecure(for userId: UUID) async {
        guard secure?.userId != userId else { return }
        do {
            let model = try SecureModel(client: client, userId: userId)
            secure = model
            await model.start()
        } catch {
            secure = nil
        }
    }

    private func didSignOut() {
        secure = nil
        userId = nil
        email = nil
        profile = nil
        memberships = []
        selectedFamilyId = nil
        phase = .signedOut
    }

    func signOut() async {
        await secure?.flushBackup()
        do {
            try await client.auth.signOut()
        } catch {
            // Even if the server call fails, the local session is cleared.
        }
        didSignOut()
    }

    // MARK: Loading

    /// Loads the profile and memberships, then decides onboarding vs. main.
    func reload() async {
        guard let userId else {
            phase = .signedOut
            return
        }
        do {
            async let profileTask = repository.profile(userId: userId)
            async let membershipsTask = repository.memberships(userId: userId)
            let (loadedProfile, loadedMemberships) = try await (profileTask, membershipsTask)
            profile = loadedProfile
            applyMemberships(loadedMemberships, preferring: nil)
        } catch {
            phase = .failed(ErrorText.message(for: error))
        }
    }

    func refreshMemberships(preferring familyId: UUID? = nil) async throws {
        guard let userId else { return }
        let loaded = try await repository.memberships(userId: userId)
        applyMemberships(loaded, preferring: familyId)
    }

    private func applyMemberships(_ loaded: [Membership], preferring familyId: UUID?) {
        memberships = loaded
        let stored = familyId?.uuidString ?? defaults.string(forKey: FamilySelection.storageKey)
        selectFamily(FamilySelection.resolve(stored: stored, memberships: loaded))
        phase = loaded.isEmpty ? .onboarding : .ready
    }

    func selectFamily(_ id: UUID?) {
        selectedFamilyId = id
        if let id {
            defaults.set(id.uuidString, forKey: FamilySelection.storageKey)
        }
    }

    // MARK: Profile & families

    func updateDisplayName(_ name: String) async throws {
        let trimmed = InputRules.trimmed(name)
        guard let userId, trimmed != profile?.displayName else { return }
        try await repository.updateDisplayName(trimmed, userId: userId)
        if profile != nil {
            profile?.displayName = trimmed
        } else {
            profile = Profile(id: userId, displayName: trimmed)
        }
    }

    func createFamily(named name: String) async throws {
        let family = try await repository.createFamily(name: InputRules.trimmed(name))
        try await refreshMemberships(preferring: family.id)
    }

    func joinFamily(code: String) async throws {
        let familyId = try await repository.acceptInvite(code: InputRules.sanitizeInviteCode(code))
        try await refreshMemberships(preferring: familyId)
    }

    func leaveCurrentFamily() async throws {
        guard let userId, let familyId = currentFamily?.id else { return }
        try await repository.leaveFamily(familyId: familyId, userId: userId)
        if selectedFamilyId == familyId {
            selectedFamilyId = nil
            defaults.removeObject(forKey: FamilySelection.storageKey)
        }
        try await refreshMemberships()
    }
}
