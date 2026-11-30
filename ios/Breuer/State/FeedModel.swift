import Foundation
import Observation
import UIKit

/// An encrypted feed: a family's (docs/CLIENT-PROTOCOL.md, section 5) or a
/// joint event's (section 8, same post format). Posts are MLS application
/// messages in the feed's group, read from the local store of decrypted
/// posts, 30 at a time, newest first.
@MainActor
@Observable
final class FeedModel {
    enum Source: Equatable {
        case family(UUID)
        /// A joint event's `event_feed` group. Posting stops when the event
        /// is archived.
        case eventFeed(groupId: String, canPost: Bool)
    }

    private(set) var posts: [FeedPost] = []
    private(set) var authorNames: [String: String] = [:]
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var hasMore = true
    private(set) var isPosting = false
    private(set) var hasLoadedOnce = false
    private(set) var groupId: String?
    var errorMessage: String?

    let source: Source
    let currentUserId: UUID?
    let role: MemberRole?
    /// Event feed: this person is an admin of a family linked to the event.
    let canDeleteOthersPosts: Bool
    let secure: SecureModel
    @ObservationIgnored private let repository: Repository
    @ObservationIgnored private let images = DecryptedImageCache.shared

    init(repository: Repository, secure: SecureModel, familyId: UUID, currentUserId: UUID?, role: MemberRole?) {
        self.repository = repository
        self.secure = secure
        self.source = .family(familyId)
        self.currentUserId = currentUserId
        self.role = role
        self.canDeleteOthersPosts = false
    }

    /// A joint event's feed; `names` are the event members' display names.
    init(repository: Repository, secure: SecureModel, eventFeed groupId: String, canPost: Bool,
         canDeleteOthersPosts: Bool, currentUserId: UUID?, names: [String: String]) {
        self.repository = repository
        self.secure = secure
        self.source = .eventFeed(groupId: groupId, canPost: canPost)
        self.currentUserId = currentUserId
        self.role = nil
        self.canDeleteOthersPosts = canDeleteOthersPosts
        self.groupId = groupId
        self.authorNames = names
    }

    var groupState: GroupState? { groupId.flatMap { secure.groupStates[$0] } }

    /// Posting is blocked until this phone is in the group, and while the
    /// group holds a device its owner never approved.
    var canCompose: Bool {
        switch source {
        case .family: Permissions.canPost(role: role) && groupState == .ready
        case .eventFeed(_, let canPost): canPost && groupState == .ready
        }
    }

    var revision: Int { groupId.flatMap { secure.postsRevision[$0] } ?? 0 }

    func canDelete(_ post: FeedPost) -> Bool {
        guard let author = UUID(uuidString: post.senderUser) else { return false }
        switch source {
        case .family:
            return Permissions.canDeletePost(authorId: author, currentUserId: currentUserId, role: role)
        case .eventFeed:
            // The sender, or an admin of a family linked to the event.
            return currentUserId != nil && (author == currentUserId || canDeleteOthersPosts)
        }
    }

    func authorName(for post: FeedPost) -> String {
        let name = authorNames[post.senderUser] ?? ""
        return name.isEmpty ? String(localized: "feed.author.unknown") : name
    }

    // MARK: Loading

    /// Syncs the family group (welcomes, founding, new messages, membership),
    /// then shows the first page. Also used by pull-to-refresh.
    func refresh() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoadedOnce = true
        }
        switch source {
        case .family(let familyId):
            if let members = try? await repository.members(familyId: familyId) {
                authorNames = Dictionary(members.map { ($0.userId.lowercasedString, $0.displayName) },
                                         uniquingKeysWith: { a, _ in a })
            }
            if let id = await secure.syncFamily(familyId) {
                groupId = id
            }
        case .eventFeed(let id, _):
            _ = await secure.syncGroup(id)
        }
        await reloadFromStore()
        if let groupId, !posts.isEmpty {
            try? await secure.core.checkDeletions(groupId: groupId, posts: posts)
        }
    }

    /// Re-reads the loaded range from the store (after new or deleted posts).
    func reloadFromStore() async {
        guard let groupId else { return }
        let count = max(Repository.pageSize, posts.count)
        do {
            let page = try await secure.store.posts(groupId: groupId, before: nil, limit: count)
            posts = page
            hasMore = page.count == count
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    /// Call when a row appears; loads the next page once the last post shows.
    func loadMoreIfNeeded(after post: FeedPost) async {
        guard let groupId, post.id == posts.last?.id, hasMore, !isLoadingMore, !isLoading else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await secure.store.posts(groupId: groupId, before: (post.sentAt, post.messageId),
                                                    limit: Repository.pageSize)
            let known = Set(posts.map(\.id))
            posts.append(contentsOf: page.filter { !known.contains($0.id) })
            hasMore = page.count == Repository.pageSize
            try? await secure.core.checkDeletions(groupId: groupId, posts: page)
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    /// Long-running: live updates for this family's group.
    func listen() async {
        guard let groupId else { return }
        await secure.listen(groupId: groupId)
    }

    // MARK: Writing

    /// Returns true when the post was published.
    func publish(body: String, photoData: Data?) async -> Bool {
        let text = InputRules.trimmed(body)
        guard !isPosting, let groupId, !text.isEmpty || photoData != nil else { return false }
        isPosting = true
        defer { isPosting = false }
        var prepared: [PreparedImage] = []
        if let photoData {
            let image = await Task.detached(priority: .userInitiated) {
                ImageProcessing.prepare(from: photoData)
            }.value
            guard let image else {
                errorMessage = String(localized: "error.photoUnreadable")
                return false
            }
            prepared.append(image)
        }
        do {
            let post = try await secure.core.publish(groupId: groupId, body: text, images: prepared)
            if let image = prepared.first, let full = post.payload.fullImage, let thumb = post.payload.thumbnail {
                rememberSentImages(image, full: full, thumb: thumb)
            }
            await reloadFromStore()
            return true
        } catch {
            errorMessage = SecureErrorText.message(for: error)
            return false
        }
    }

    /// Keeps the photo just sent in memory so it shows without a download.
    private func rememberSentImages(_ image: PreparedImage, full: PostPayload.Attachment, thumb: PostPayload.Attachment) {
        if let ui = UIImage(data: image.full) { images.insert(ui, for: full.path) }
        if let ui = UIImage(data: image.thumbnail) { images.insert(ui, for: thumb.path) }
    }

    func delete(_ post: FeedPost) async {
        do {
            try await secure.core.deletePost(post)
            posts.removeAll { $0.id == post.id }
        } catch {
            errorMessage = SecureErrorText.message(for: error)
        }
    }

    // MARK: Photos

    /// Downloads and decrypts an attachment (memory cache only; decrypted
    /// photos are not written to disk).
    func image(for attachment: PostPayload.Attachment, in post: FeedPost) async -> UIImage? {
        if let cached = images.image(for: attachment.path) { return cached }
        guard let data = try? await secure.core.attachmentData(attachment, groupId: post.groupId) else { return nil }
        let image = UIImage(data: data)
        if let image { images.insert(image, for: attachment.path) }
        return image
    }
}

/// Decrypted photos in memory, keyed by storage path.
final class DecryptedImageCache: @unchecked Sendable {
    static let shared = DecryptedImageCache()
    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 150 * 1024 * 1024
        return cache
    }()

    func image(for path: String) -> UIImage? { cache.object(forKey: path as NSString) }

    func insert(_ image: UIImage, for path: String) {
        let cost = Int(image.size.width * image.size.height * 4)
        cache.setObject(image, forKey: path as NSString, cost: cost)
    }
}
