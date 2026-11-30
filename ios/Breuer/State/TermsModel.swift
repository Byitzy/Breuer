import Foundation
import Observation

/// The good-terms tracker of one family (docs/CLIENT-PROTOCOL.md, section 9):
/// this person's entries and the entries others shared with them. Only shown
/// while a family admin has it switched on.
@MainActor
@Observable
final class TermsModel {
    private(set) var isEnabled = false
    private(set) var entries: [TermsEntry] = []
    private(set) var familyMembers: [FamilyMember] = []
    private(set) var isLoading = false
    private(set) var hasLoadedOnce = false
    private(set) var isSaving = false
    var errorMessage: String?

    let familyId: UUID
    let me: String
    let role: MemberRole?
    let secure: SecureModel
    @ObservationIgnored private let repository: Repository

    init(repository: Repository, secure: SecureModel, familyId: UUID, me: UUID, role: MemberRole?) {
        self.repository = repository
        self.secure = secure
        self.familyId = familyId
        self.me = me.lowercasedString
        self.role = role
    }

    var mine: [TermsEntry] { TermsRules.mine(entries, me: me) }
    var sharedWithMe: [TermsEntry] { TermsRules.sharedWithMe(entries, me: me) }

    /// Everyone else in the family, for the person picker.
    var otherMembers: [FamilyMember] { familyMembers.filter { $0.userId.lowercasedString != me } }

    private var memberIds: Set<String> { Set(familyMembers.map(\.userId.lowercasedString)) }

    func name(of user: String) -> String {
        let name = familyMembers.first { $0.userId.lowercasedString == user.lowercased() }?.displayName ?? ""
        return name.isEmpty ? String(localized: "feed.author.unknown") : name
    }

    func refresh() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoadedOnce = true
        }
        do {
            isEnabled = try await secure.core.termsTrackerEnabled(familyId: familyId.lowercasedString)
            familyMembers = try await repository.members(familyId: familyId)
            guard isEnabled else {
                entries = []
                return
            }
            entries = try await secure.core.termsEntries(familyId: familyId.lowercasedString,
                                                         familyMembers: memberIds)
        } catch {
            errorMessage = SecureErrorText.message(for: error)
        }
    }

    func save(_ draft: TermsDraft, replacing entry: TermsEntry?) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            try await secure.core.saveTermsEntry(familyId: familyId.lowercasedString, replacing: entry?.record,
                                                 draft: draft, familyMembers: memberIds)
            entries = try await secure.core.termsEntries(familyId: familyId.lowercasedString,
                                                         familyMembers: memberIds)
            return true
        } catch {
            errorMessage = SecureErrorText.message(for: error)
            return false
        }
    }

    func delete(_ entry: TermsEntry) async {
        do {
            try await secure.core.deleteTermsEntry(entry.record, familyMembers: memberIds)
            entries.removeAll { $0.id == entry.id }
        } catch {
            errorMessage = SecureErrorText.message(for: error)
        }
    }
}
