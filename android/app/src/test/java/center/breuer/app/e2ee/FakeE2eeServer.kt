package center.breuer.app.e2ee

import java.util.UUID

/**
 * In-memory server with the rules of supabase/migrations/20261129000002_encryption.sql
 * that the protocol depends on: post_mls_message compare-and-set on the
 * epoch, claim_key_package (one-time first, then the last-resort package;
 * never a web device for a chat group), welcomes, group_members, device
 * lists without rollback, link requests and the encrypted-media bucket; and
 * the RPCs of steps 5 to 6b with their checks and membership triggers:
 * create_chat / add_chat_member / leave_chat (can_chat_with), joint events
 * (create, link codes, accept, join, leave, remove, archive), the tracker
 * setting, terms_entries row-level security, create_pair_group,
 * create_circle_group and set_circle_members; deleting application messages
 * and their media (the sender, a family admin, or for an event feed an admin
 * of a linked family: is_group_family_admin) and family names readable by
 * people who share a joint event with the family. Every byte string clients
 * send is recorded in [seen] so tests can check the server never gets
 * plaintext.
 */
class FakeBackend {
    class Device(val id: String, val userId: String, val platform: String, val label: String?, val key: ByteArray, var revoked: Boolean = false)
    class KeyPackage(val deviceId: String, val bytes: ByteArray, val lastResort: Boolean)
    class Group(
        val id: String,
        val kind: String,
        val familyId: String?,
        var epoch: Long = 0,
        val chatId: String? = null,
        val eventId: String? = null,
        val ownerUserId: String? = null,
    ) {
        fun row() = GroupRow(id, kind, epoch, familyId, chatId, eventId, ownerUserId)
    }
    class Chat(val id: String, val isDirect: Boolean, val directKey: String?, val members: LinkedHashSet<String> = LinkedHashSet())
    class JointEvent(
        val id: String,
        val title: String,
        var status: String,
        val createdByFamily: String,
        val families: LinkedHashSet<String> = LinkedHashSet(),
        val members: LinkedHashSet<String> = LinkedHashSet(),
    )
    class EventLink(val code: String, val eventId: String, var used: Boolean = false)
    class Terms(
        val id: String,
        val authorId: String,
        val familyId: String,
        var audience: String,
        var groupId: String?,
        var ciphertext: ByteArray,
        var updatedAt: String,
    ) {
        fun row() = TermsEntryRow(id, authorId, familyId, audience, groupId, ciphertext.copyOf(), updatedAt)
    }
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

    /** family id to (user id to role). */
    val familyMembers = HashMap<String, LinkedHashMap<String, String>>()

    /** family id to its name. */
    val familyNames = HashMap<String, String>()
    val chats = LinkedHashMap<String, Chat>()
    val events = LinkedHashMap<String, JointEvent>()
    val eventLinks = HashMap<String, EventLink>()
    val trackerEnabled = HashMap<String, Boolean>()
    val terms = LinkedHashMap<String, Terms>()
    private var clock = 0L

    fun tick(): String = java.time.Instant.ofEpochSecond(1_790_000_000L + clock++).toString()

    /** If set, the next [E2eeServer.claimKeyPackage] for this device returns another device's package instead. */
    var swapKeyPackage: Pair<String, String>? = null

    /** If set, [E2eeServer.group] reports epoch 0 once for this user (two founders racing). */
    var staleGroupReadFor: String? = null

    /** A family and its family group (the server's trigger); returns the group id. */
    fun createFamily(familyId: String = UUID.randomUUID().toString(), name: String = "Family"): String {
        familyMembers[familyId] = LinkedHashMap()
        familyNames[familyId] = name
        return newGroup("family", familyId = familyId).id
    }

    fun familyOf(groupId: String): String = groups.getValue(groupId).familyId!!

    fun familyGroup(familyId: String): String = groups.values.first { it.kind == "family" && it.familyId == familyId }.id

    /** Adds [userId] to the group; for a family group also to the family with [role]. */
    fun addMember(groupId: String, userId: String, role: String = "adult") {
        val g = groups.getValue(groupId)
        if (g.kind == "family") familyMembers.getValue(g.familyId!!)[userId] = role
        addGroupMember(groupId, userId)
    }

    /** Takes [userId] out of the group; for a family group, out of the family (as the trigger does). */
    fun removeMember(groupId: String, userId: String) {
        val g = groups.getValue(groupId)
        if (g.kind == "family") {
            val fid = g.familyId!!
            familyMembers[fid]?.remove(userId)
            groups.values.filter { it.familyId == fid }.forEach { members[it.id]?.remove(userId) }
            groups.values.filter { it.familyId == fid && it.kind in setOf("circle", "pair") && it.ownerUserId == userId }
                .map { it.id }.forEach(::dropGroup)
            terms.values.removeIf { it.familyId == fid && it.authorId == userId }
        } else {
            members.getValue(groupId).remove(userId)
        }
    }

    fun newGroup(kind: String, familyId: String? = null, chatId: String? = null, eventId: String? = null, owner: String? = null): Group {
        val g = Group(UUID.randomUUID().toString(), kind, familyId, 0, chatId, eventId, owner)
        groups[g.id] = g
        members[g.id] = LinkedHashMap()
        return g
    }

    fun addGroupMember(groupId: String, userId: String) {
        members.getValue(groupId).putIfAbsent(userId, nextMessageId - 1)
    }

    fun dropGroup(groupId: String) {
        groups.remove(groupId)
        members.remove(groupId)
        messages.removeIf { it.groupId == groupId }
        terms.values.removeIf { it.groupId == groupId }
    }

    fun isFamilyMember(user: String, familyId: String) = familyMembers[familyId]?.containsKey(user) == true

    fun isFamilyAdmin(user: String, familyId: String) = familyMembers[familyId]?.get(user) == "admin"

    fun sharesFamily(a: String, b: String) = familyMembers.values.any { it.containsKey(a) && it.containsKey(b) }

    /** can_chat_with: a shared family or a shared active joint event. */
    fun canChatWith(me: String, other: String) = sharesFamily(me, other) ||
        events.values.any { it.status == "active" && me in it.members && other in it.members }

    fun isLinkedFamilyMember(user: String, eventId: String) =
        events[eventId]?.families?.any { isFamilyMember(user, it) } == true

    fun isLinkedFamilyAdmin(user: String, eventId: String) =
        events[eventId]?.families?.any { isFamilyAdmin(user, it) } == true

    /** is_group_family_admin: an admin of the group's family, or for an event feed of a family linked to the event. */
    fun isGroupFamilyAdmin(user: String, groupId: String): Boolean {
        val g = groups[groupId] ?: return false
        return when (g.kind) {
            "family" -> g.familyId != null && isFamilyAdmin(user, g.familyId)
            "event_feed" -> g.eventId != null && isLinkedFamilyAdmin(user, g.eventId)
            else -> false
        }
    }

    fun canSeeJointEvent(user: String, eventId: String) =
        events[eventId]?.let { user in it.members || isLinkedFamilyMember(user, eventId) } == true

    /** families row-level security: members, and people who can see a joint event the family is linked to. */
    fun canReadFamilyName(user: String, familyId: String) = isFamilyMember(user, familyId) ||
        events.values.any { familyId in it.families && canSeeJointEvent(user, it.id) }

    fun eventGroups(eventId: String) = groups.values.filter { it.eventId == eventId }

    fun client(userId: String) = FakeE2eeServer(this, userId)

    @Synchronized
    fun postMessage(user: String, groupId: String, epoch: Long, kind: String, ciphertext: ByteArray, device: String): PostedMessage {
        val g = groups[groupId] ?: error("no group")
        check(members.getValue(groupId).containsKey(user)) { "not a member" }
        val d = devices[device]
        check(d != null && d.userId == user && !d.revoked) { "sender device is not yours or is revoked" }
        check(!(d.platform == "web" && g.kind in setOf("chat", "event_chat"))) { "chats are phones only" }
        if (kind == "application" && g.eventId != null) check(events.getValue(g.eventId).status == "active") { "event_archived" }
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
        check(!(d.platform == "web" && b.groups.getValue(groupId).kind in setOf("chat", "event_chat"))) { "chats are phones only" }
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
        b.groups.values.filter { it.kind == "family" && isMember(it.id) }.map { it.row() }
    }

    override suspend fun group(groupId: String) = synchronized(b) {
        val g = b.groups[groupId]?.takeIf { isMember(groupId) } ?: return@synchronized null
        if (b.staleGroupReadFor == me) {
            b.staleGroupReadFor = null
            return@synchronized g.row().copy(epoch = 0)
        }
        g.row()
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
        check(m.kind == "application" && (m.senderUser == me || b.isGroupFamilyAdmin(me, m.groupId))) { "not allowed" }
        b.messages.remove(m)
        Unit
    }

    override suspend fun sendWelcome(recipientDevice: String, groupId: String, welcome: ByteArray) = synchronized(b) {
        check(isMember(groupId))
        val d = b.devices.getValue(recipientDevice)
        check(!d.revoked && isMember(groupId, d.userId))
        check(!(d.platform == "web" && b.groups.getValue(groupId).kind in setOf("chat", "event_chat"))) { "chats are phones only" }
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
        paths.forEach { p ->
            val m = b.media[p] ?: return@forEach
            if (m.owner == me || b.isGroupFamilyAdmin(me, p.substringBefore('/'))) b.media.remove(p)
        }
    }

    // ---- Steps 5 to 6b ------------------------------------------------------------------

    override suspend fun groups() = synchronized(b) {
        b.groups.values.filter { isMember(it.id) }.map { it.row() }
    }

    override suspend fun createChat(memberIds: List<String>, isDirect: Boolean): ChatCreated = synchronized(b) {
        val people = (memberIds + me).distinct()
        require(people.size >= 2) { "a chat needs at least one other person" }
        require(people.size <= 256)
        people.filter { it != me }.forEach { check(b.canChatWith(me, it)) { "you can only chat with people you share a family or joint event with" } }
        val chat = if (isDirect) {
            require(people.size == 2) { "a direct chat has exactly two people" }
            val key = people.sorted().joinToString(":")
            b.chats.values.firstOrNull { it.directKey == key } ?: newChat(true, key)
        } else {
            newChat(false, null)
        }
        val group = b.groups.values.first { it.kind == "chat" && it.chatId == chat.id }
        people.forEach { u ->
            chat.members += u
            b.addGroupMember(group.id, u)
        }
        ChatCreated(chat.id, group.id)
    }

    private fun newChat(isDirect: Boolean, key: String?): FakeBackend.Chat {
        val chat = FakeBackend.Chat(UUID.randomUUID().toString(), isDirect, key)
        b.chats[chat.id] = chat
        b.newGroup("chat", chatId = chat.id)
        return chat
    }

    override suspend fun addChatMember(chatId: String, userId: String) = synchronized(b) {
        val chat = b.chats[chatId]
        check(chat != null && me in chat.members) { "not a member of this chat" }
        require(!chat.isDirect) { "a direct chat has exactly two people" }
        check(b.canChatWith(me, userId)) { "you can only chat with people you share a family or joint event with" }
        chat.members += userId
        b.addGroupMember(b.groups.values.first { it.chatId == chatId }.id, userId)
    }

    override suspend fun leaveChat(chatId: String) = synchronized(b) {
        val chat = b.chats[chatId] ?: return@synchronized
        chat.members.remove(me)
        val group = b.groups.values.first { it.chatId == chatId }
        b.members[group.id]?.remove(me)
        if (chat.members.isEmpty()) {
            b.chats.remove(chatId)
            b.dropGroup(group.id)
        }
    }

    override suspend fun chats() = synchronized(b) {
        b.chats.values.filter { me in it.members }.map { ChatRow(it.id, it.isDirect, null, it.members.toList()) }
    }

    override suspend fun createJointEvent(familyId: String, title: String): String = synchronized(b) {
        check(b.isFamilyAdmin(me, familyId)) { "only family admins can create joint events" }
        val e = FakeBackend.JointEvent(UUID.randomUUID().toString(), title.trim(), "active", familyId)
        b.events[e.id] = e
        b.newGroup("event_feed", eventId = e.id)
        b.newGroup("event_chat", eventId = e.id)
        e.families += familyId
        joinEventLocked(e, me)
        e.id
    }

    private fun joinEventLocked(e: FakeBackend.JointEvent, user: String) {
        e.members += user
        b.eventGroups(e.id).forEach { b.addGroupMember(it.id, user) }
    }

    private fun leaveEventLocked(e: FakeBackend.JointEvent, user: String) {
        e.members.remove(user)
        b.eventGroups(e.id).forEach { b.members[it.id]?.remove(user) }
    }

    override suspend fun createJointEventLink(eventId: String): String = synchronized(b) {
        check(b.isLinkedFamilyAdmin(me, eventId)) { "only admins of a linked family can invite another family" }
        check(b.events.getValue(eventId).status == "active") { "event_archived" }
        val alphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
        val code = (1..8).map { alphabet.random() }.joinToString("")
        b.eventLinks[code] = FakeBackend.EventLink(code, eventId)
        code
    }

    override suspend fun acceptJointEventLink(code: String, familyId: String): String = synchronized(b) {
        check(b.isFamilyAdmin(me, familyId)) { "only family admins can link a family to an event" }
        val link = b.eventLinks[code.trim().uppercase()]
        require(link != null && !link.used) { "link code is invalid or expired" }
        val e = b.events.getValue(link.eventId)
        check(e.status == "active") { "event_archived" }
        require(familyId !in e.families) { "family is already linked to this event" }
        link.used = true
        e.families += familyId
        e.id
    }

    override suspend fun joinJointEvent(eventId: String) = synchronized(b) {
        check(b.isLinkedFamilyMember(me, eventId)) { "only members of a linked family can join" }
        val e = b.events.getValue(eventId)
        check(e.status == "active") { "event_archived" }
        joinEventLocked(e, me)
    }

    override suspend fun leaveJointEvent(eventId: String) = synchronized(b) {
        b.events[eventId]?.let { leaveEventLocked(it, me) }
        Unit
    }

    override suspend fun removeJointEventMember(eventId: String, userId: String) = synchronized(b) {
        check(b.isLinkedFamilyAdmin(me, eventId)) { "only admins of a linked family can remove people" }
        leaveEventLocked(b.events.getValue(eventId), userId)
    }

    override suspend fun archiveJointEvent(eventId: String) = synchronized(b) {
        check(b.isLinkedFamilyAdmin(me, eventId)) { "only admins of a linked family can archive the event" }
        b.events.getValue(eventId).status = "archived"
    }

    override suspend fun jointEvents() = synchronized(b) {
        b.events.values.filter { b.canSeeJointEvent(me, it.id) }.map { e ->
            JointEventRow(
                e.id, e.title, e.status, e.createdByFamily, null, e.families.toList(), e.members.toList(),
                familyNames = e.families.filter { b.canReadFamilyName(me, it) }.associateWith { b.familyNames.getValue(it) },
            )
        }
    }

    override suspend fun termsTrackerEnabled(familyId: String) = synchronized(b) {
        check(b.isFamilyMember(me, familyId))
        b.trackerEnabled[familyId] == true
    }

    override suspend fun setTermsTracker(familyId: String, enabled: Boolean) = synchronized(b) {
        check(b.isFamilyAdmin(me, familyId)) { "only family admins can change this setting" }
        b.trackerEnabled[familyId] = enabled
    }

    /** RLS "terms: author and audience read". */
    private fun canRead(t: FakeBackend.Terms) = b.trackerEnabled[t.familyId] == true &&
        (t.authorId == me || (t.audience != "self" && t.groupId != null && isMember(t.groupId!!)))

    override suspend fun termsEntries(familyId: String) = synchronized(b) {
        b.terms.values.filter { it.familyId == familyId && canRead(it) }.map { it.row() }
    }

    override suspend fun termsEntriesInGroup(groupId: String) = synchronized(b) {
        b.terms.values.filter { it.groupId == groupId && canRead(it) }.map { it.row() }
    }

    /** terms_audience_ok */
    private fun audienceOk(audience: String, groupId: String?, familyId: String): Boolean {
        val g = groupId?.let { b.groups[it] }
        return when (audience) {
            "self" -> groupId == null
            "family" -> g != null && g.kind == "family" && g.familyId == familyId
            "pair" -> g != null && g.kind == "pair" && g.familyId == familyId && isMember(g.id)
            "circle" -> g != null && g.kind == "circle" && g.familyId == familyId && g.ownerUserId == me
            else -> false
        }
    }

    override suspend fun insertTermsEntry(id: String, familyId: String, audience: String, groupId: String?, ciphertext: ByteArray) = synchronized(b) {
        check(b.isFamilyMember(me, familyId) && b.trackerEnabled[familyId] == true && audienceOk(audience, groupId, familyId)) { "rls" }
        check(id !in b.terms)
        record(ciphertext)
        b.terms[id] = FakeBackend.Terms(id, me, familyId, audience, groupId, ciphertext.copyOf(), b.tick())
    }

    override suspend fun updateTermsEntry(id: String, audience: String, groupId: String?, ciphertext: ByteArray) = synchronized(b) {
        val t = b.terms.getValue(id)
        check(t.authorId == me && b.isFamilyMember(me, t.familyId) && b.trackerEnabled[t.familyId] == true &&
            audienceOk(audience, groupId, t.familyId)) { "rls" }
        record(ciphertext)
        t.audience = audience
        t.groupId = groupId
        t.ciphertext = ciphertext.copyOf()
        t.updatedAt = b.tick()
    }

    override suspend fun deleteTermsEntry(id: String) = synchronized(b) {
        b.terms.values.removeIf { it.id == id && it.authorId == me }
        Unit
    }

    override suspend fun createPairGroup(familyId: String, otherUser: String): String = synchronized(b) {
        check(b.isFamilyMember(me, familyId) && b.trackerEnabled[familyId] == true) { "the tracker is not enabled for you in this family" }
        check(otherUser != me && b.isFamilyMember(otherUser, familyId)) { "the other person must belong to the family" }
        b.groups.values.firstOrNull { g ->
            g.kind == "pair" && g.familyId == familyId && isMember(g.id) && isMember(g.id, otherUser)
        }?.id ?: b.newGroup("pair", familyId = familyId, owner = me).also {
            b.addGroupMember(it.id, me)
            b.addGroupMember(it.id, otherUser)
        }.id
    }

    override suspend fun createCircleGroup(familyId: String): String = synchronized(b) {
        check(b.isFamilyMember(me, familyId) && b.trackerEnabled[familyId] == true) { "the tracker is not enabled for you in this family" }
        val g = b.groups.values.firstOrNull { it.kind == "circle" && it.familyId == familyId && it.ownerUserId == me }
            ?: b.newGroup("circle", familyId = familyId, owner = me)
        b.addGroupMember(g.id, me)
        g.id
    }

    override suspend fun setCircleMembers(groupId: String, userIds: List<String>) = synchronized(b) {
        val g = b.groups[groupId]
        check(g != null && g.kind == "circle" && g.ownerUserId == me) { "not your circle" }
        check(userIds.all { b.isFamilyMember(it, g.familyId!!) }) { "circle members must belong to the family" }
        val m = b.members.getValue(groupId)
        m.keys.filter { it != me && it !in userIds }.forEach { m.remove(it) }
        (userIds + me).forEach { b.addGroupMember(groupId, it) }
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
