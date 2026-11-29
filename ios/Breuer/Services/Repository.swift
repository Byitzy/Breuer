import Foundation
import Supabase

/// All reads and writes against the Supabase backend contract
/// (tables + RPCs in supabase/migrations). Stateless and Sendable.
struct Repository: Sendable {
    let client: SupabaseClient

    static let mediaBucket = "family-media"
    static let pageSize = 30
    static let signedURLLifetime = 3600 // 1 hour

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

    // MARK: Posts

    /// Newest first. Pass the oldest loaded post's date as `before` for the next page.
    func posts(familyId: UUID, before: Date?, limit: Int = Repository.pageSize) async throws -> [Post] {
        var query = client.from("posts")
            .select("id, family_id, author_id, body, image_path, created_at")
            .eq("family_id", value: familyId)
        if let before {
            query = query.lt("created_at", value: before)
        }
        return try await query
            .order("created_at", ascending: false)
            .limit(limit)
            .execute()
            .value
    }

    func post(id: UUID) async throws -> Post {
        try await client.from("posts")
            .select("id, family_id, author_id, body, image_path, created_at")
            .eq("id", value: id)
            .single()
            .execute()
            .value
    }

    /// Uploads the (already downscaled) JPEG, then inserts the post row.
    func createPost(familyId: UUID, body: String, jpeg: Data?) async throws -> Post {
        var imagePath: String?
        if let jpeg {
            let path = ImageSizing.postImagePath(familyId: familyId)
            _ = try await client.storage
                .from(Self.mediaBucket)
                .upload(path, data: jpeg, options: FileOptions(contentType: "image/jpeg"))
            imagePath = path
        }

        do {
            return try await client.from("posts")
                .insert(NewPost(familyId: familyId, body: body, imagePath: imagePath), returning: .representation)
                .select("id, family_id, author_id, body, image_path, created_at")
                .single()
                .execute()
                .value
        } catch {
            if let imagePath {
                _ = try? await client.storage.from(Self.mediaBucket).remove(paths: [imagePath])
            }
            throw error
        }
    }

    func deletePost(_ post: Post) async throws {
        try await client.from("posts")
            .delete(returning: .minimal)
            .eq("id", value: post.id)
            .execute()
        // Storage only lets the uploader delete the object; ignore failures
        // (e.g. an admin removing someone else's post).
        if let path = post.imagePath {
            _ = try? await client.storage.from(Self.mediaBucket).remove(paths: [path])
        }
    }

    /// Signed URLs (1 hour) for private images, keyed by storage path.
    func signedURLs(for paths: [String]) async throws -> [String: URL] {
        let unique = Array(Set(paths))
        guard !unique.isEmpty else { return [:] }
        let results: [SignedURLResult] = try await client.storage
            .from(Self.mediaBucket)
            .createSignedURLs(paths: unique, expiresIn: Self.signedURLLifetime)
        var urls: [String: URL] = [:]
        for result in results {
            if let url = result.signedURL {
                urls[result.path] = url
            }
        }
        return urls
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
