import Foundation
import Observation

/// Members list and invite creation for one family.
@MainActor
@Observable
final class FamilyModel {
    private(set) var members: [FamilyMember] = []
    private(set) var isLoading = false
    private(set) var isCreatingInvite = false
    private(set) var invite: Invite?
    /// The good-terms tracker (section 9); nil until loaded.
    private(set) var trackerEnabled: Bool?
    private(set) var isChangingTracker = false
    var errorMessage: String?

    let familyId: UUID
    let role: MemberRole?
    @ObservationIgnored private let repository: Repository

    init(repository: Repository, familyId: UUID, role: MemberRole?) {
        self.repository = repository
        self.familyId = familyId
        self.role = role
    }

    var canInvite: Bool { Permissions.canInvite(role: role) }
    /// `set_terms_tracker` is admins only.
    var canChangeTracker: Bool { role == .admin }

    func loadTracker(secure: SecureModel?) async {
        guard let secure, secure.phase == .ready else { return }
        trackerEnabled = try? await secure.core.termsTrackerEnabled(familyId: familyId.lowercasedString)
    }

    func setTracker(_ enabled: Bool, secure: SecureModel?) async {
        guard canChangeTracker, let secure, !isChangingTracker else { return }
        isChangingTracker = true
        defer { isChangingTracker = false }
        do {
            try await secure.core.setTermsTracker(familyId: familyId.lowercasedString, enabled: enabled)
            trackerEnabled = enabled
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            members = try await repository.members(familyId: familyId)
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    func createInvite(role inviteRole: MemberRole) async {
        guard canInvite, !isCreatingInvite else { return }
        isCreatingInvite = true
        defer { isCreatingInvite = false }
        do {
            invite = try await repository.createInvite(familyId: familyId, role: inviteRole)
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    func clearInvite() {
        invite = nil
    }
}
