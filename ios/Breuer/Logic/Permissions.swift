import Foundation

/// Client-side mirror of the RLS policies in the init migration. The server is
/// the source of truth; these only decide which controls to show.
enum Permissions {
    /// "events: adults create" — admins and adults, never children.
    static func canCreateEvents(role: MemberRole?) -> Bool {
        role == .admin || role == .adult
    }

    /// Everyone in the family may post (children included).
    static func canPost(role: MemberRole?) -> Bool {
        role != nil
    }

    /// `create_invite` is admins only.
    static func canInvite(role: MemberRole?) -> Bool {
        role == .admin
    }

    /// "mls messages: sender or family admin deletes application messages"
    static func canDeletePost(authorId: UUID, currentUserId: UUID?, role: MemberRole?) -> Bool {
        guard let currentUserId else { return false }
        return authorId == currentUserId || role == .admin
    }

    /// "events: creator or admin deletes"
    static func canDeleteEvent(createdBy: UUID?, currentUserId: UUID?, role: MemberRole?) -> Bool {
        guard let currentUserId else { return false }
        if role == .admin { return true }
        return createdBy == currentUserId
    }
}
