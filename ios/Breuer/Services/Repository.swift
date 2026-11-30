import Foundation
import Supabase

/// All reads and writes against the Supabase backend contract
/// (tables + RPCs in supabase/migrations). Stateless and Sendable.
/// The encrypted feed lives in `SupabaseSecureServer`; the plaintext `posts`
/// table and `family-media` bucket are no longer used.
struct Repository: Sendable {
    let client: SupabaseClient

    static let pageSize = 30

    // MARK: Profiles

    func profile(userId: UUID) async throws -> Profile {
        try await client.from("profiles")
            .select("id, display_name")
            .eq("id", value: userId)
            .single()
            .execute()
            .value
    }

    func updateDisplayName(_ name: String, userId: UUID) async throws {
        try await client.from("profiles")
            .update(ProfileNameUpdate(displayName: name), returning: .minimal)
            .eq("id", value: userId)
            .execute()
    }

    // MARK: Families

    func memberships(userId: UUID) async throws -> [Membership] {
        let rows: [Membership] = try await client.from("family_members")
            .select("role, families(id, name, created_by, created_at)")
            .eq("user_id", value: userId)
            .execute()
            .value
        return rows.sorted {
            $0.family.name.localizedCaseInsensitiveCompare($1.family.name) == .orderedAscending
        }
    }

    func createFamily(name: String) async throws -> Family {
        try await client
            .rpc("create_family", params: CreateFamilyParams(familyName: name))
            .execute()
            .value
    }

    /// Returns the joined family's id.
    func acceptInvite(code: String) async throws -> UUID {
        try await client
            .rpc("accept_invite", params: AcceptInviteParams(inviteCode: code))
            .execute()
            .value
    }

    func createInvite(familyId: UUID, role: MemberRole) async throws -> Invite {
        try await client
            .rpc("create_invite", params: CreateInviteParams(fid: familyId, inviteRole: role))
            .execute()
            .value
    }

    func leaveFamily(familyId: UUID, userId: UUID) async throws {
        try await client.from("family_members")
            .delete(returning: .minimal)
            .eq("family_id", value: familyId)
            .eq("user_id", value: userId)
            .execute()
    }

    /// Members of a family with their display names. `family_members.user_id`
    /// references auth.users (not profiles), so profiles are fetched separately.
    func members(familyId: UUID) async throws -> [FamilyMember] {
        let rows: [FamilyMemberRow] = try await client.from("family_members")
            .select("family_id, user_id, role, joined_at")
            .eq("family_id", value: familyId)
            .execute()
            .value
        guard !rows.isEmpty else { return [] }

        let ids: [any PostgrestFilterValue] = rows.map(\.userId)
        let profiles: [Profile] = try await client.from("profiles")
            .select("id, display_name")
            .in("id", values: ids)
            .execute()
            .value
        let names = Dictionary(profiles.map { ($0.id, $0.displayName) }, uniquingKeysWith: { a, _ in a })

        return rows
            .map { row in
                FamilyMember(
                    userId: row.userId,
                    role: row.role,
                    displayName: names[row.userId] ?? "",
                    joinedAt: row.joinedAt
                )
            }
            .sorted { lhs, rhs in
                if lhs.role != rhs.role { return lhs.role.sortOrder < rhs.role.sortOrder }
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
    }

    /// Display names by lowercase user id: relatives, and people in a chat
    /// or joint event with this person ("profiles: read people you share a
    /// group with"). Unknown ids are left out.
    func displayNames(userIds: [String]) async throws -> [String: String] {
        let ids = Array(Set(userIds.map { $0.lowercased() })).sorted()
        guard !ids.isEmpty else { return [:] }
        let profiles: [Profile] = try await client.from("profiles")
            .select("id, display_name")
            .in("id", values: ids)
            .execute()
            .value
        return Dictionary(profiles.map { ($0.id.lowercasedString, $0.displayName) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Events

    func upcomingEvents(familyId: UUID, from start: Date) async throws -> [FamilyEvent] {
        try await client.from("events")
            .select()
            .eq("family_id", value: familyId)
            .gte("starts_at", value: start)
            .order("starts_at", ascending: true)
            .execute()
            .value
    }

    func createEvent(_ event: NewFamilyEvent) async throws -> FamilyEvent {
        try await client.from("events")
            .insert(event, returning: .representation)
            .select()
            .single()
            .execute()
            .value
    }

    func deleteEvent(id: UUID) async throws {
        try await client.from("events")
            .delete(returning: .minimal)
            .eq("id", value: id)
            .execute()
    }
}

extension MemberRole {
    /// Admins first, then adults, then children.
    var sortOrder: Int {
        switch self {
        case .admin: 0
        case .adult: 1
        case .child: 2
        }
    }
}
