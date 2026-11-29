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
