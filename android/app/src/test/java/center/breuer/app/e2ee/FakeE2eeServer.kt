package center.breuer.app.e2ee

import java.util.UUID

/**
 * In-memory server with the rules of supabase/migrations/20261129000002_encryption.sql
 * that the protocol depends on: post_mls_message compare-and-set on the
 * epoch, claim_key_package (one-time first, then the last-resort package),
 * welcomes, group_members, device lists without rollback, link requests and
 * the encrypted-media bucket. Every byte string clients send is recorded in
 * [seen] so tests can check the server never gets plaintext.
 */
class FakeBackend {
    class Device(val id: String, val userId: String, val platform: String, val label: String?, val key: ByteArray, var revoked: Boolean = false)
    class KeyPackage(val deviceId: String, val bytes: ByteArray, val lastResort: Boolean)
    class Group(val id: String, val kind: String, val familyId: String?, var epoch: Long = 0)
    class Message(val id: Long, val groupId: String, val epoch: Long, val kind: String, val senderUser: String, val senderDevice: String, val ciphertext: ByteArray)
    class Welcome(val id: String, val recipient: String, val groupId: String, val bytes: ByteArray)
    class Link(val id: String, val userId: String, val request: ByteArray, var response: ByteArray? = null)
    class Media(val owner: String, val bytes: ByteArray)

    val devices = LinkedHashMap<String, Device>()
    val lists = HashMap<String, SignedListRow>()
    val backups = HashMap<String, BackupRow>()
    val keyPackages = mutableListOf<KeyPackage>()
    val groups = LinkedHashMap<String, Group>()

    /** group id to (user id to the last message id that existed when they were added). */
    val members = HashMap<String, LinkedHashMap<String, Long>>()
    val messages = mutableListOf<Message>()
    val welcomes = mutableListOf<Welcome>()
    val links = mutableListOf<Link>()
    val media = HashMap<String, Media>()
    val seen = mutableListOf<ByteArray>()
    private var nextMessageId = 1L

    /** If set, the next [E2eeServer.claimKeyPackage] for this device returns another device's package instead. */
    var swapKeyPackage: Pair<String, String>? = null

    /** If set, [E2eeServer.group] reports epoch 0 once for this user (two founders racing). */
    var staleGroupReadFor: String? = null

    fun createFamily(familyId: String = UUID.randomUUID().toString()): String {
        val g = Group(UUID.randomUUID().toString(), "family", familyId)
        groups[g.id] = g
        members[g.id] = LinkedHashMap()
        return g.id
    }

    fun addMember(groupId: String, userId: String) {
        members.getValue(groupId)[userId] = nextMessageId - 1
    }

    fun removeMember(groupId: String, userId: String) {
        members.getValue(groupId).remove(userId)
    }

    fun client(userId: String) = FakeE2eeServer(this, userId)

    @Synchronized
    fun postMessage(user: String, groupId: String, epoch: Long, kind: String, ciphertext: ByteArray, device: String): PostedMessage {
        val g = groups[groupId] ?: error("no group")
        check(members.getValue(groupId).containsKey(user)) { "not a member" }
        val d = devices[device]
        check(d != null && d.userId == user && !d.revoked) { "sender device is not yours or is revoked" }
        if (epoch != g.epoch) throw EpochConflictException()
        if (kind == "commit") g.epoch++
        val id = nextMessageId++
        messages += Message(id, groupId, epoch, kind, user, device, ciphertext.copyOf())
        seen += ciphertext.copyOf()
        return PostedMessage(id, g.epoch)
    }
}

class FakeE2eeServer(private val b: FakeBackend, private val me: String) : E2eeServer {
    override fun currentUserId() = me

    private fun record(bytes: ByteArray) {
        synchronized(b) { b.seen += bytes.copyOf() }
    }

    private fun isMember(groupId: String, user: String = me) = b.members[groupId]?.containsKey(user) == true

    override suspend fun registerDevice(id: String, platform: String, label: String?, signatureKey: ByteArray) = synchronized(b) {
        check(id !in b.devices)
        record(signatureKey)
        b.devices[id] = FakeBackend.Device(id, me, platform, label, signatureKey.copyOf())
    }

    override suspend fun devices(userIds: Collection<String>) = synchronized(b) {
        b.devices.values.filter { it.userId in userIds }.map {
            DeviceRow(it.id, it.userId, it.platform, it.label, it.key, null, it.revoked)
        }
    }

    override suspend fun revokeDevice(deviceId: String) = synchronized(b) {
        val d = b.devices.getValue(deviceId)
        check(d.userId == me)
        d.revoked = true
        // Revoked devices lose their key packages (claim_key_package refuses them anyway).
        b.keyPackages.removeAll { it.deviceId == deviceId }
        Unit
    }

    override suspend fun deviceLists(userIds: Collection<String>) = synchronized(b) {
        userIds.mapNotNull { u -> b.lists[u]?.let { u to it } }.toMap()
    }

    override suspend fun publishDeviceList(version: Long, signedList: ByteArray) = synchronized(b) {
        record(signedList)
        val cur = b.lists[me]
        if (cur != null && cur.version >= version) throw VersionRollbackException()
        b.lists[me] = SignedListRow(me, version, signedList.copyOf())
    }

    override suspend fun backup() = synchronized(b) { b.backups[me] }

    override suspend fun putBackup(version: Long, blob: ByteArray) = synchronized(b) {
        record(blob)
        val cur = b.backups[me]
        if (cur != null && cur.version >= version) throw VersionRollbackException()
        b.backups[me] = BackupRow(version, blob.copyOf())
    }

    override suspend fun keyPackageStock(deviceId: String) = synchronized(b) {
        val mine = b.keyPackages.filter { it.deviceId == deviceId }
        KeyPackageStock(mine.count { !it.lastResort }, mine.any { it.lastResort })
    }

    override suspend fun uploadKeyPackages(deviceId: String, packages: List<ByteArray>, lastResort: Boolean) = synchronized(b) {
        val d = b.devices.getValue(deviceId)
        check(d.userId == me && !d.revoked)
        if (lastResort) check(b.keyPackages.none { it.deviceId == deviceId && it.lastResort })
        packages.forEach { record(it); b.keyPackages += FakeBackend.KeyPackage(deviceId, it.copyOf(), lastResort) }
    }

    override suspend fun claimKeyPackage(targetDevice: String, groupId: String): ByteArray = synchronized(b) {
        check(isMember(groupId)) { "not a member of this group" }
        val swap = b.swapKeyPackage
        val device = if (swap != null && swap.first == targetDevice) {
            b.swapKeyPackage = null
            swap.second
        } else {
            targetDevice
        }
        val d = b.devices[device]
        if (d == null || d.revoked) throw IllegalStateException("device not found or revoked")
        check(isMember(groupId, d.userId)) { "owner not in group" }
        val oneTime = b.keyPackages.firstOrNull { it.deviceId == device && !it.lastResort }
        if (oneTime != null) {
            b.keyPackages.remove(oneTime)
            return oneTime.bytes
        }
        b.keyPackages.firstOrNull { it.deviceId == device && it.lastResort }?.let { return it.bytes }
        throw NoKeyPackageException()
    }

    override suspend fun familyGroups() = synchronized(b) {
        b.groups.values.filter { it.kind == "family" && isMember(it.id) }.map { GroupRow(it.id, it.kind, it.epoch, it.familyId) }
    }

    override suspend fun group(groupId: String) = synchronized(b) {
        val g = b.groups[groupId]?.takeIf { isMember(groupId) } ?: return@synchronized null
        if (b.staleGroupReadFor == me) {
            b.staleGroupReadFor = null
            return@synchronized GroupRow(g.id, g.kind, 0, g.familyId)
        }
        GroupRow(g.id, g.kind, g.epoch, g.familyId)
    }

    override suspend fun groupMembers(groupId: String) = synchronized(b) {
        check(isMember(groupId))
        b.members.getValue(groupId).keys.toList()
    }

    override suspend fun postMessage(groupId: String, epoch: Long, kind: String, ciphertext: ByteArray, senderDevice: String) =
        b.postMessage(me, groupId, epoch, kind, ciphertext, senderDevice)

    override suspend fun messagesAfter(groupId: String, afterId: Long, minEpoch: Long, limit: Int) = synchronized(b) {
        // RLS: members read only what was posted since they were added.
        val since = b.members[groupId]?.get(me) ?: return@synchronized emptyList()
        b.messages.filter { it.groupId == groupId && it.id > afterId && it.id > since && it.epoch >= minEpoch }
            .sortedBy { it.id }
            .take(limit)
            .map { MessageRow(it.id, it.groupId, it.epoch, it.kind, it.senderUser, it.senderDevice, it.ciphertext, null) }
    }

    override suspend fun existingMessageIds(groupId: String, ids: Collection<Long>) = synchronized(b) {
        b.messages.filter { it.groupId == groupId && it.id in ids }.map { it.id }.toSet()
    }

    override suspend fun deleteMessage(id: Long) = synchronized(b) {
        val m = b.messages.first { it.id == id }
        check(m.kind == "application" && m.senderUser == me) { "not allowed" }
        b.messages.remove(m)
        Unit
    }

    override suspend fun sendWelcome(recipientDevice: String, groupId: String, welcome: ByteArray) = synchronized(b) {
        check(isMember(groupId))
        val d = b.devices.getValue(recipientDevice)
        check(!d.revoked && isMember(groupId, d.userId))
        record(welcome)
        b.welcomes += FakeBackend.Welcome(UUID.randomUUID().toString(), recipientDevice, groupId, welcome.copyOf())
    }

    override suspend fun welcomes(recipientDevice: String) = synchronized(b) {
        check(b.devices.getValue(recipientDevice).userId == me)
        b.welcomes.filter { it.recipient == recipientDevice }.map { WelcomeRow(it.id, it.groupId, it.bytes) }
    }

    override suspend fun deleteWelcome(id: String) = synchronized(b) {
        b.welcomes.removeAll { it.id == id }
        Unit
    }

    override suspend fun createLinkRequest(request: ByteArray) = synchronized(b) {
        record(request)
        FakeBackend.Link(UUID.randomUUID().toString(), me, request.copyOf()).also { b.links += it }.id
    }

    override suspend fun linkRequests() = synchronized(b) {
        b.links.filter { it.userId == me }.map { LinkRequestRow(it.id, it.request, it.response) }
    }

    override suspend fun respondToLinkRequest(id: String, response: ByteArray) = synchronized(b) {
        record(response)
        b.links.first { it.id == id && it.userId == me }.response = response.copyOf()
    }

    override suspend fun deleteLinkRequest(id: String) = synchronized(b) {
        b.links.removeAll { it.id == id && it.userId == me }
        Unit
    }

    override suspend fun uploadMedia(path: String, ciphertext: ByteArray) = synchronized(b) {
        check(isMember(path.substringBefore('/')))
        check(path !in b.media)
        record(ciphertext)
        b.media[path] = FakeBackend.Media(me, ciphertext.copyOf())
    }

    override suspend fun downloadMedia(path: String) = synchronized(b) {
        check(isMember(path.substringBefore('/')))
        b.media.getValue(path).bytes.copyOf()
    }

    override suspend fun deleteMedia(paths: List<String>) = synchronized(b) {
        paths.forEach { p -> if (b.media[p]?.owner == me) b.media.remove(p) }
    }
}

class MemoryFeedStore : FeedStore {
    val posts = java.util.concurrent.ConcurrentSkipListMap<Long, StoredPost>()

    override suspend fun upsert(post: StoredPost) {
        posts[post.messageId] = post
    }

    override suspend fun delete(groupId: String, messageIds: Collection<Long>) {
        messageIds.forEach { posts.remove(it) }
    }

    override suspend fun recentIds(groupId: String, limit: Int) =
        posts.values.filter { it.groupId == groupId }.map { it.messageId }.sortedDescending().take(limit)

    override suspend fun all() = posts.values.toList()

    fun bodies(groupId: String) = posts.values.filter { it.groupId == groupId }.map { it.payload.body }
}
