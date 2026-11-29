import Foundation
import Observation
import Supabase

/// Feed for one family: paged posts (30 at a time, newest first), live
/// inserts via Realtime, posting with an optional photo, and deletion.
@MainActor
@Observable
final class FeedModel {
    private(set) var posts: [Post] = []
    private(set) var authorNames: [UUID: String] = [:]
    private(set) var imageURLs: [String: URL] = [:]
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var hasMore = true
    private(set) var isPosting = false
    private(set) var hasLoadedOnce = false
    var errorMessage: String?

    let familyId: UUID
    let currentUserId: UUID?
    let role: MemberRole?
    @ObservationIgnored private let repository: Repository

    init(repository: Repository, familyId: UUID, currentUserId: UUID?, role: MemberRole?) {
        self.repository = repository
        self.familyId = familyId
        self.currentUserId = currentUserId
        self.role = role
    }

    func canDelete(_ post: Post) -> Bool {
        Permissions.canDeletePost(authorId: post.authorId, currentUserId: currentUserId, role: role)
    }

    func authorName(for post: Post) -> String {
        let name = authorNames[post.authorId] ?? ""
        return name.isEmpty ? String(localized: "feed.author.unknown") : name
    }

    func imageURL(for post: Post) -> URL? {
        post.imagePath.flatMap { imageURLs[$0] }
    }

    // MARK: Loading

    /// First page (also used by pull-to-refresh). Re-signs image URLs.
    func refresh() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoadedOnce = true
        }
        do {
            async let membersTask = repository.members(familyId: familyId)
            async let pageTask = repository.posts(familyId: familyId, before: nil)
            let (members, page) = try await (membersTask, pageTask)
            authorNames = Dictionary(members.map { ($0.userId, $0.displayName) }, uniquingKeysWith: { a, _ in a })
            posts = page
            hasMore = page.count == Repository.pageSize
            imageURLs = [:]
            await signImages(for: page)
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    /// Call when a row appears; loads the next page once the last post shows.
    func loadMoreIfNeeded(after post: Post) async {
        guard post.id == posts.last?.id, hasMore, !isLoadingMore, !isLoading else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await repository.posts(familyId: familyId, before: posts.last?.createdAt)
            let known = Set(posts.map(\.id))
            let fresh = page.filter { !known.contains($0.id) }
            posts.append(contentsOf: fresh)
            hasMore = page.count == Repository.pageSize
            await signImages(for: fresh)
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    private func signImages(for newPosts: [Post]) async {
        let paths = newPosts.compactMap(\.imagePath).filter { imageURLs[$0] == nil }
        guard !paths.isEmpty else { return }
        if let urls = try? await repository.signedURLs(for: paths) {
            imageURLs.merge(urls) { _, new in new }
        }
    }

    private func insertSorted(_ post: Post) {
        guard !posts.contains(where: { $0.id == post.id }) else { return }
        let index = posts.firstIndex { $0.createdAt < post.createdAt } ?? posts.endIndex
        posts.insert(post, at: index)
    }

    // MARK: Realtime

    /// Long-running: subscribes to INSERTs on `posts` for this family until the
    /// calling task is cancelled (the view disappears or the family changes).
    func listenForNewPosts() async {
        let channel = repository.client.channel("feed-\(familyId.uuidString.lowercased())")
        let inserts = channel.postgresChange(
            InsertAction.self,
            schema: "public",
            table: "posts",
            filter: .eq("family_id", value: familyId)
        )

        do {
            try await channel.subscribeWithError()
        } catch {
            await repository.client.removeChannel(channel)
            return
        }

        for await insert in inserts {
            guard let idString = insert.record["id"]?.stringValue,
                  let id = UUID(uuidString: idString),
                  !posts.contains(where: { $0.id == id })
            else { continue }
            await handleRemoteInsert(postId: id)
        }

        await repository.client.removeChannel(channel)
    }

    private func handleRemoteInsert(postId: UUID) async {
        do {
            let post = try await repository.post(id: postId)
            if authorNames[post.authorId] == nil {
                let members = try await repository.members(familyId: familyId)
                for member in members {
                    authorNames[member.userId] = member.displayName
                }
            }
            await signImages(for: [post])
            insertSorted(post)
        } catch {
            // A missed live update is recovered by pull-to-refresh.
        }
    }

    // MARK: Writing

    /// Returns true when the post was published.
    func publish(body: String, photoData: Data?) async -> Bool {
        let text = InputRules.trimmed(body)
        guard !isPosting, !text.isEmpty || photoData != nil else { return false }
        isPosting = true
        defer { isPosting = false }
        do {
            var jpeg: Data?
            if let photoData {
                jpeg = await Task.detached(priority: .userInitiated) {
                    ImageProcessing.uploadJPEG(from: photoData)
                }.value
                if jpeg == nil {
                    errorMessage = String(localized: "error.photoUnreadable")
                    return false
                }
            }
            let post = try await repository.createPost(familyId: familyId, body: text, jpeg: jpeg)
            if let currentUserId, authorNames[currentUserId] == nil,
               let me = try? await repository.profile(userId: currentUserId) {
                authorNames[currentUserId] = me.displayName
            }
            await signImages(for: [post])
            insertSorted(post)
            return true
        } catch {
            errorMessage = ErrorText.message(for: error)
            return false
        }
    }

    func delete(_ post: Post) async {
        do {
            try await repository.deletePost(post)
            posts.removeAll { $0.id == post.id }
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }
}
