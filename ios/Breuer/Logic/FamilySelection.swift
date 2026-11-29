import Foundation

enum FamilySelection {
    /// UserDefaults / @AppStorage key holding the last selected family id.
    static let storageKey = "selectedFamilyId"

    /// Picks the remembered family if the user still belongs to it, otherwise
    /// the first family (memberships are sorted by name), or nil if none.
    static func resolve(stored: String?, memberships: [Membership]) -> UUID? {
        if let stored, let id = UUID(uuidString: stored),
           memberships.contains(where: { $0.family.id == id }) {
            return id
        }
        return memberships.first?.family.id
    }
}
