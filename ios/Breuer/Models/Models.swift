import Foundation

// Codable mirrors of the tables in supabase/migrations/20261129000000_init.sql.
// Column names are snake_case in Postgres; CodingKeys map them explicitly
// (the supabase-swift JSON coders do not convert key case).

/// `public.member_role`
enum MemberRole: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case admin
    case adult
    case child

    var id: String { rawValue }

    var label: String {
        switch self {
        case .admin: String(localized: "role.admin")
        case .adult: String(localized: "role.adult")
        case .child: String(localized: "role.child")
        }
    }
}

/// `public.profiles`
struct Profile: Codable, Sendable, Identifiable, Hashable {
    let id: UUID
    var displayName: String

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
    }
}

/// `public.families`
struct Family: Codable, Sendable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var createdBy: UUID?
    var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case createdBy = "created_by"
        case createdAt = "created_at"
    }
}

/// A row of `family_members` for the signed-in user, with its family embedded:
/// `select("role, families(id, name, created_by, created_at)")`.
struct Membership: Codable, Sendable, Identifiable, Hashable {
    var role: MemberRole
    var family: Family

    var id: UUID { family.id }

    enum CodingKeys: String, CodingKey {
        case role
        case family = "families"
    }
}

/// `public.family_members`
struct FamilyMemberRow: Codable, Sendable, Hashable {
    let familyId: UUID
    let userId: UUID
    var role: MemberRole
    var joinedAt: Date

    enum CodingKeys: String, CodingKey {
        case familyId = "family_id"
        case userId = "user_id"
        case role
        case joinedAt = "joined_at"
    }
}

/// A family member joined with their profile, for display.
struct FamilyMember: Sendable, Identifiable, Hashable {
    let userId: UUID
    var role: MemberRole
    var displayName: String
    var joinedAt: Date

    var id: UUID { userId }
}

/// `public.invites`
struct Invite: Codable, Sendable, Identifiable, Hashable {
    let code: String
    let familyId: UUID
    var role: MemberRole
    var expiresAt: Date
    var maxUses: Int
    var uses: Int

    var id: String { code }

    enum CodingKeys: String, CodingKey {
        case code
        case familyId = "family_id"
        case role
        case expiresAt = "expires_at"
        case maxUses = "max_uses"
        case uses
    }
}

/// `public.posts`
struct Post: Codable, Sendable, Identifiable, Hashable {
    let id: UUID
    let familyId: UUID
    let authorId: UUID
    var body: String
    var imagePath: String?
    var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case familyId = "family_id"
        case authorId = "author_id"
        case body
        case imagePath = "image_path"
        case createdAt = "created_at"
    }
}

/// Insert payload for `public.posts` (`author_id` defaults to `auth.uid()`).
struct NewPost: Encodable, Sendable {
    let familyId: UUID
    let body: String
    let imagePath: String?

    enum CodingKeys: String, CodingKey {
        case familyId = "family_id"
        case body
        case imagePath = "image_path"
    }
}

/// `public.events`
struct FamilyEvent: Codable, Sendable, Identifiable, Hashable {
    let id: UUID
    let familyId: UUID
    var title: String
    var description: String
    var location: String
    var startsAt: Date
    var endsAt: Date?
    var allDay: Bool
    var createdBy: UUID?
    var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case familyId = "family_id"
        case title
        case description
        case location
        case startsAt = "starts_at"
        case endsAt = "ends_at"
        case allDay = "all_day"
        case createdBy = "created_by"
        case createdAt = "created_at"
    }
}

/// Insert payload for `public.events` (`created_by` defaults to `auth.uid()`).
struct NewFamilyEvent: Encodable, Sendable, Equatable {
    let familyId: UUID
    let title: String
    let description: String
    let location: String
    let startsAt: Date
    let endsAt: Date?
    let allDay: Bool

    enum CodingKeys: String, CodingKey {
        case familyId = "family_id"
        case title
        case description
        case location
        case startsAt = "starts_at"
        case endsAt = "ends_at"
        case allDay = "all_day"
    }
}

// MARK: - RPC parameters

/// `create_family(family_name text)`
struct CreateFamilyParams: Encodable, Sendable {
    let familyName: String
    enum CodingKeys: String, CodingKey { case familyName = "family_name" }
}

/// `create_invite(fid uuid, invite_role member_role)`
struct CreateInviteParams: Encodable, Sendable {
    let fid: UUID
    let inviteRole: MemberRole
    enum CodingKeys: String, CodingKey {
        case fid
        case inviteRole = "invite_role"
    }
}

/// `accept_invite(invite_code text)`
struct AcceptInviteParams: Encodable, Sendable {
    let inviteCode: String
    enum CodingKeys: String, CodingKey { case inviteCode = "invite_code" }
}

/// `profiles` update payload.
struct ProfileNameUpdate: Encodable, Sendable {
    let displayName: String
    enum CodingKeys: String, CodingKey { case displayName = "display_name" }
}
