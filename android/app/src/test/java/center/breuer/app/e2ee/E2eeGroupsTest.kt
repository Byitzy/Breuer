package center.breuer.app.e2ee

import center.breuer.crypto.CryptoDevice
import center.breuer.crypto.backupKeyFromRecoveryCode
import center.breuer.crypto.generateStateKey
import center.breuer.crypto.openBackup
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume
import org.junit.Before
import org.junit.Test
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import java.time.LocalDate
import java.util.UUID

/**
 * Chats, joint events and the good-terms tracker (docs/CLIENT-PROTOCOL.md,
 * sections 7 to 9) with the real crypto core against the in-memory server.
 * Skipped without the host build of ../crypto, like [E2eeProtocolTest].
 */
class E2eeGroupsTest {
    private lateinit var backend: FakeBackend

    private class Phone(
        val user: String,
        val engine: E2eeEngine,
        val server: FakeE2eeServer,
        val feed: MemoryFeedStore,
        val chats: MemoryChatStore,
        val store: MemoryDeviceStore,
    ) {
        val chatService = ChatService(engine, server)
        val terms = TermsService(engine, server)

        /** What the sync loop does: welcomes, founding, catching up. */
        suspend fun sync() {
            engine.processWelcomes()
            for (g in engine.groups()) {
                engine.ensureGroup(g.id)
                engine.catchUp(g.id)
            }
            engine.resendTermsKeys()
        }

        suspend fun reconcileAll() {
            for (g in engine.groups()) {
                engine.ensureGroup(g.id)
                engine.reconcileDetailed(g.id)
            }
            engine.resendTermsKeys()
        }
    }

    @Before
    fun setUp() {
        val loaded = runCatching { generateStateKey() }.isSuccess
        if (!loaded && System.getProperty("breuer.requireCrypto") == "true") {
            error("The crypto core host library is missing: cd ../crypto && cargo build --release")
        }
        Assume.assumeTrue("crypto core host library not built (cd ../crypto && cargo build --release)", loaded)
        backend = FakeBackend()
    }

    private fun phone(user: String, platform: String = "android", store: MemoryDeviceStore = MemoryDeviceStore()): Phone {
        val server = backend.client(user)
        val feed = MemoryFeedStore()
        val chats = MemoryChatStore()
        return Phone(user, E2eeEngine(server, store, feed, chats, platform = platform), server, feed, chats, store)
    }

    private suspend fun firstDevice(user: String): Phone {
        val p = phone(user)
        assertEquals(SetupState.NEEDS_FIRST_DEVICE, p.engine.open())
        p.engine.createIdentity()
        p.engine.topUpKeyPackages()
        return p
    }

    /** Everyone syncs and reconciles until nothing changes (a few rounds). */
    private suspend fun settle(vararg phones: Phone) {
        repeat(3) {
            for (p in phones) p.sync()
            for (p in phones) p.reconcileAll()
        }
        for (p in phones) p.sync()
    }

    private fun assertServerNeverSaw(text: String) {
        val needle = text.toByteArray()
        for (blob in backend.seen) {
            assertFalse("server saw plaintext", indexOf(blob, needle) >= 0)
        }
    }

    private fun indexOf(hay: ByteArray, needle: ByteArray): Int {
        outer@ for (i in 0..hay.size - needle.size) {
            for (j in needle.indices) if (hay[i + j] != needle[j]) continue@outer
            return i
        }
        return -1
    }

    private fun photo() = PhotoInput(
        full = "chat-photo-bytes".toByteArray() + ByteArray(2000) { (it % 13).toByte() },
        width = 1600,
        height = 1200,
        thumb = "chat-thumb-bytes".toByteArray(),
        thumbWidth = 400,
        thumbHeight = 300,
    )

    // ---------------------------------------------------------------------------------
    // Chats
    // ---------------------------------------------------------------------------------

    @Test
    fun directChatIsUniqueAndGroupChatOfThreeExchangesMessages() = runBlocking {
        val alice = UUID.randomUUID().toString()
        val bob = UUID.randomUUID().toString()
        val carol = UUID.randomUUID().toString()
        val dave = UUID.randomUUID().toString()
        val outsider = UUID.randomUUID().toString()
        val family = backend.createFamily()
        backend.addMember(family, alice, "admin")
        listOf(bob, carol, dave).forEach { backend.addMember(family, it) }
        val a = firstDevice(alice)
        val b = firstDevice(bob)
        val c = firstDevice(carol)
        val d = firstDevice(dave)

        // Direct chat: unique per pair, whoever starts it.
        val direct = a.chatService.createChat(listOf(bob), isDirect = true, title = null)
        val again = b.chatService.createChat(listOf(alice), isDirect = true, title = null)
        assertEquals(direct, again)
        assertEquals(1, backend.chats.values.count { it.isDirect })
        // Someone who shares no family or event cannot be added.
        assertTrue(runCatching { a.chatService.createChat(listOf(outsider), isDirect = true, title = null) }.isFailure)

        settle(a, b)
        assertEquals(GroupStatus.Ready, b.engine.groupStatus(direct.groupId))
        a.engine.sendChatMessage(direct.groupId, "Just between us", emptyList(), null)
        b.sync()
        assertEquals(listOf("Just between us"), b.chats.bodies(direct.groupId))

        // Group chat of three, with a title only the members can read.
        val group = a.chatService.createChat(listOf(bob, carol), isDirect = false, title = "Cousins")
        settle(a, b, c)
        assertEquals("Cousins", b.chats.title(group.groupId))
        assertEquals("Cousins", c.chats.title(group.groupId))
        val first = a.engine.sendChatMessage(group.groupId, "Who is bringing the cake?", listOf(photo()), null)
        b.sync()
        c.sync()
        b.engine.sendChatMessage(group.groupId, "I am", emptyList(), replyTo = first.payload.id)
        c.engine.sendChatMessage(group.groupId, "I bring the drinks", emptyList(), null)
        settle(a, b, c)
        val expected = listOf("Who is bringing the cake?", "I am", "I bring the drinks")
        for (p in listOf(a, b, c)) assertEquals(expected, p.chats.bodies(group.groupId))
        val reply = c.chats.messages.values.first { it.payload.body == "I am" }
        assertEquals(first.payload.id, reply.payload.replyTo)
        assertEquals(bob, reply.senderUser)
        val received = c.chats.messages.values.first { it.payload.body == "Who is bringing the cake?" }
        assertArrayEquals(photo().full, c.engine.fetchAttachment(received.payload.attachments.first { it.role == null }))

        // Renaming: the newest title wins everywhere.
        c.chatService.rename(group.groupId, "Cake committee")
        settle(a, b, c)
        assertEquals("Cake committee", a.chats.title(group.groupId))

        // Adding Dave: his phone joins, and he learns the title.
        b.chatService.addMember(group.chatId, group.groupId, dave)
        settle(a, b, c, d)
        assertEquals(GroupStatus.Ready, d.engine.groupStatus(group.groupId))
        assertEquals("Cake committee", d.chats.title(group.groupId))
        a.engine.sendChatMessage(group.groupId, "Welcome Dave", emptyList(), null)
        d.sync()
        assertEquals(listOf("Welcome Dave"), d.chats.bodies(group.groupId))

        // Carol leaves: she reads nothing posted afterwards.
        c.chatService.leave(group.chatId, group.groupId)
        settle(a, b, d)
        b.engine.sendChatMessage(group.groupId, "After Carol left", emptyList(), null)
        settle(a, b, c, d)
        assertTrue(a.chats.bodies(group.groupId).contains("After Carol left"))
        assertFalse(c.chats.bodies(group.groupId).contains("After Carol left"))
        assertTrue(c.server.chats().none { it.id == group.chatId })

        for (text in expected + listOf("Just between us", "Cousins", "Cake committee", "Welcome Dave", "After Carol left", "chat-photo-bytes")) {
            assertServerNeverSaw(text)
        }
    }

    @Test
    fun webDeviceIsNeverAddedToChatGroup() = runBlocking {
        val alice = UUID.randomUUID().toString()
        val bob = UUID.randomUUID().toString()
        val family = backend.createFamily()
        backend.addMember(family, alice, "admin")
        backend.addMember(family, bob)
        val a = firstDevice(alice)
        val b = firstDevice(bob)

        // Bob's browser, approved from his phone.
        val web = phone(bob, platform = "web")
        assertEquals(SetupState.NEEDS_APPROVAL, web.engine.open())
        val session = web.engine.startLink()
        b.engine.approveLink(session.qrText)
        assertNotNull(web.engine.pollLink(session))
        web.engine.confirmLink(session)
        web.engine.topUpKeyPackages()

        val chat = a.chatService.createChat(listOf(bob), isDirect = true, title = null)
        settle(a, b, web)
        // The family feed reaches the browser; the chat never does.
        assertEquals(GroupStatus.Ready, web.engine.groupStatus(family))
        assertEquals(GroupStatus.Ready, b.engine.groupStatus(chat.groupId))
        assertEquals(GroupStatus.WaitingForWelcome, web.engine.groupStatus(chat.groupId))
        val webDevice = web.engine.deviceId
        assertTrue(backend.keyPackages.any { it.deviceId == webDevice })
        a.engine.sendChatMessage(chat.groupId, "phones only", emptyList(), null)
        settle(a, b, web)
        assertEquals(listOf("phones only"), b.chats.bodies(chat.groupId))
        assertTrue(web.chats.bodies(chat.groupId).isEmpty())
        // The server refuses it too.
        assertTrue(runCatching { a.server.claimKeyPackage(webDevice, chat.groupId) }.isFailure)
    }

    // ---------------------------------------------------------------------------------
    // Joint events
    // ---------------------------------------------------------------------------------

    @Test
    fun jointEventLinksTwoFamiliesAndMembersShareItsFeedAndChat() = runBlocking {
        val alice = UUID.randomUUID().toString() // admin of family A
        val bob = UUID.randomUUID().toString() // admin of family B
        val beth = UUID.randomUUID().toString() // adult in family B
        val familyA = backend.createFamily()
        val familyB = backend.createFamily()
        backend.addMember(familyA, alice, "admin")
        backend.addMember(familyB, bob, "admin")
        backend.addMember(familyB, beth)
        val fidA = backend.familyOf(familyA)
        val fidB = backend.familyOf(familyB)
        val a = firstDevice(alice)
        val b = firstDevice(bob)
        val e = firstDevice(beth)

        val event = a.server.createJointEvent(fidA, "Wedding")
        assertTrue(runCatching { e.server.createJointEventLink(event) }.isFailure)
        val code = a.server.createJointEventLink(event)
        assertEquals(8, code.length)
        // Only an admin of the other family can accept it.
        assertTrue(runCatching { e.server.acceptJointEventLink(code, fidB) }.isFailure)
        assertEquals(event, b.server.acceptJointEventLink(code.lowercase(), fidB))
        assertTrue(runCatching { b.server.acceptJointEventLink(code, fidB) }.isFailure)

        // Beth sees the event (her family is linked) and joins it.
        assertEquals(listOf("Wedding"), e.server.jointEvents().map { it.title })
        e.server.joinJointEvent(event)
        settle(a, e)
        val feedGroup = e.server.groups().first { it.kind == GroupKind.EVENT_FEED && it.jointEventId == event }.id
        val chatGroup = e.server.groups().first { it.kind == GroupKind.EVENT_CHAT && it.jointEventId == event }.id
        assertEquals(GroupStatus.Ready, e.engine.groupStatus(feedGroup))
        assertEquals(GroupStatus.Ready, e.engine.groupStatus(chatGroup))

        a.engine.sendPost(feedGroup, "Chuppah at six", emptyList())
        e.sync()
        assertEquals(listOf("Chuppah at six"), e.feed.bodies(feedGroup))
        e.engine.sendChatMessage(chatGroup, "See you there", emptyList(), null)
        a.sync()
        assertEquals(listOf("See you there"), a.chats.bodies(chatGroup))
        // Bob did not join: he is not in the groups and reads nothing.
        b.sync()
        assertTrue(b.feed.bodies(feedGroup).isEmpty())

        // Sharing an active event lets members of the two families chat.
        val direct = e.chatService.createChat(listOf(alice), isDirect = true, title = null)
        settle(a, e)
        assertEquals(GroupStatus.Ready, a.engine.groupStatus(direct.groupId))

        // An admin of a linked family archives it: read-only from then on.
        b.server.archiveJointEvent(event)
        assertTrue(runCatching { a.engine.sendPost(feedGroup, "too late", emptyList()) }.isFailure)
        assertTrue(runCatching { e.server.joinJointEvent(event) }.isFailure)
        assertServerNeverSaw("Chuppah at six")
        assertServerNeverSaw("See you there")
    }

    // ---------------------------------------------------------------------------------
    // Good-terms tracker
    // ---------------------------------------------------------------------------------

    @Test
    fun termsTrackerAudiences() = runBlocking {
        val alice = UUID.randomUUID().toString() // admin
        val bob = UUID.randomUUID().toString()
        val carol = UUID.randomUUID().toString()
        val dave = UUID.randomUUID().toString()
        val familyGroup = backend.createFamily()
        backend.addMember(familyGroup, alice, "admin")
        listOf(bob, carol, dave).forEach { backend.addMember(familyGroup, it) }
        val fid = backend.familyOf(familyGroup)
        val a = firstDevice(alice)
        val bobStore = MemoryDeviceStore()
        val b = phone(bob, store = bobStore).also {
            it.engine.open()
        }
        val bobCode = b.engine.createIdentity()
        b.engine.topUpKeyPackages()
        val c = firstDevice(carol)
        val d = firstDevice(dave)
        settle(a, b, c, d)
        val since = LocalDate.of(2026, 11, 1)

        // Off by default; only an admin turns it on.
        assertFalse(b.terms.enabled(fid))
        assertTrue(runCatching { b.terms.save(fid, null, carol, TermsStatus.COOL, "", since, TermsAudience.SELF) }.isFailure)
        assertTrue(runCatching { b.terms.setEnabled(fid, true) }.isFailure)
        a.terms.setEnabled(fid, true)
        assertTrue(b.terms.enabled(fid))

        // Only me: nobody else gets the row; Bob's restored phone reads it from his backup.
        val selfId = b.terms.save(fid, null, carol, TermsStatus.COOL, "private note about Carol", since, TermsAudience.SELF)
        assertEquals("private note about Carol", b.terms.entries(fid).mine.single().payload?.note)
        for (p in listOf(a, c, d)) assertTrue(p.terms.entries(fid).let { it.shared.isEmpty() && it.unreadable == 0 })
        assertNull(a.engine.openTermsEntry(backend.terms.getValue(selfId).row()))
        val restored = phone(bob)
        restored.engine.open()
        restored.engine.restoreWithRecoveryCode(bobCode)
        assertEquals("private note about Carol", restored.terms.entries(fid).mine.single().payload?.note)

        // Whole family: everyone in the family reads it.
        b.terms.save(fid, null, dave, TermsStatus.FINE, "family note about Dave", since, TermsAudience.FAMILY)
        settle(a, b, c, d)
        for (p in listOf(a, c, d)) {
            assertEquals(listOf("family note about Dave"), p.terms.entries(fid).shared.map { it.payload?.note })
        }

        // Me and them: only Bob and Alice.
        b.terms.save(fid, null, alice, TermsStatus.GREAT, "pair note with Alice", since, TermsAudience.PAIR)
        settle(a, b, c, d)
        assertTrue(a.terms.entries(fid).shared.any { it.payload?.note == "pair note with Alice" })
        for (p in listOf(c, d)) assertFalse(p.terms.entries(fid).shared.any { it.payload?.note == "pair note with Alice" })

        // People I'm on good terms with: Bob's great/fine entries are Alice and Dave.
        b.terms.save(fid, null, carol, TermsStatus.NOT_TALKING, "circle note about Carol", since, TermsAudience.CIRCLE)
        settle(a, b, c, d)
        val circle = b.server.groups().single { it.kind == GroupKind.CIRCLE }
        assertEquals(setOf(bob, alice, dave), backend.members.getValue(circle.id).keys)
        for (p in listOf(a, d)) assertTrue(p.terms.entries(fid).shared.any { it.payload?.note == "circle note about Carol" })
        val carolView = c.terms.entries(fid)
        assertFalse(carolView.shared.any { it.payload?.note == "circle note about Carol" })
        assertEquals(0, carolView.unreadable)

        // Bob makes up with Carol: she joins the circle and gets the circle keys.
        val carolEntry = b.terms.entries(fid).mine.first { it.payload?.note == "circle note about Carol" }
        b.terms.save(fid, carolEntry, carol, TermsStatus.FINE, "made up with Carol", since, TermsAudience.CIRCLE)
        settle(a, b, c, d)
        assertEquals(setOf(bob, alice, dave, carol), backend.members.getValue(circle.id).keys)
        assertTrue(c.terms.entries(fid).shared.any { it.payload?.note == "made up with Carol" })
        assertTrue(a.terms.entries(fid).shared.any { it.payload?.note == "made up with Carol" })

        // Bob cools on Alice: she leaves the circle and no longer gets its rows.
        val aliceEntry = b.terms.entries(fid).mine.first { it.payload?.subjectUser == alice }
        b.terms.save(fid, aliceEntry, alice, TermsStatus.COOL, "pair note, cooler", since, TermsAudience.PAIR)
        settle(a, b, c, d)
        assertEquals(setOf(bob, dave, carol), backend.members.getValue(circle.id).keys)
        assertFalse(a.terms.entries(fid).shared.any { it.row.audience == TermsAudience.CIRCLE })
        assertTrue(a.terms.entries(fid).shared.any { it.payload?.note == "pair note, cooler" })

        // Deleting removes the row for everyone.
        val familyEntry = b.terms.entries(fid).mine.first { it.row.audience == TermsAudience.FAMILY }
        b.terms.delete(fid, familyEntry)
        assertFalse(d.terms.entries(fid).shared.any { it.id == familyEntry.id })

        for (text in listOf("private note about Carol", "family note about Dave", "pair note with Alice", "circle note about Carol", "made up with Carol", "not_talking")) {
            assertServerNeverSaw(text)
        }
    }

    @Test
    fun termsKeysAreResentToNewMembersAndReplacedWhenSomeoneLeaves() = runBlocking {
        val alice = UUID.randomUUID().toString() // admin
        val bob = UUID.randomUUID().toString() // author
        val carol = UUID.randomUUID().toString()
        val erin = UUID.randomUUID().toString() // joins later, then leaves
        val familyGroup = backend.createFamily()
        backend.addMember(familyGroup, alice, "admin")
        backend.addMember(familyGroup, bob)
        backend.addMember(familyGroup, carol)
        val fid = backend.familyOf(familyGroup)
        val a = firstDevice(alice)
        val b = firstDevice(bob)
        val c = firstDevice(carol)
        settle(a, b, c)
        a.terms.setEnabled(fid, true)
        val since = LocalDate.of(2026, 10, 1)
        val entryId = b.terms.save(fid, null, carol, TermsStatus.FINE, "written before Erin came", since, TermsAudience.FAMILY)
        settle(a, b, c)

        // Join: Erin's phone is added to the family group; Bob's phone re-sends the current key.
        backend.addMember(familyGroup, erin)
        val e = firstDevice(erin)
        settle(a, b, c, e)
        assertEquals(listOf("written before Erin came"), e.terms.entries(fid).shared.map { it.payload?.note })

        // Leave: Erin leaves the family; Bob's phone re-encrypts the entry with a new key.
        val before = backend.terms.getValue(entryId).ciphertext.copyOf()
        backend.removeMember(familyGroup, erin)
        settle(a, b, c)
        val after = backend.terms.getValue(entryId).row()
        assertFalse(before.contentEquals(after.ciphertext))
        // Erin's phone kept the old key, which does not open the new ciphertext.
        assertNull(e.engine.openTermsEntry(after))
        for (p in listOf(a, c)) {
            assertEquals(listOf("written before Erin came"), p.terms.entries(fid).shared.map { it.payload?.note })
        }
        assertEquals("written before Erin came", b.terms.entries(fid).mine.single().payload?.note)

        // Only keys sent by the author count: Carol sending a key for Bob's entry is ignored.
        val forged = b.engine.sealTermsEntry(
            TermsEntryPayload(entryId = entryId, subjectUser = carol, status = TermsStatus.NOT_TALKING, since = "2026-10-02"),
        )
        backend.terms.getValue(entryId).ciphertext = forged.ciphertext
        c.engine.sendTermsKey(familyGroup, entryId, forged.key)
        a.sync()
        assertNull(a.engine.openTermsEntry(backend.terms.getValue(entryId).row()))
        assertServerNeverSaw("written before Erin came")
    }

    // ---------------------------------------------------------------------------------
    // Chat history in the encrypted backup (section 1a)
    // ---------------------------------------------------------------------------------

    private fun historyOf(user: String, code: String): JsonObject {
        val blob = backend.backups.getValue(user).blob
        return E2eeJson.parseToJsonElement(String(openBackup(backupKeyFromRecoveryCode(code), blob).history, Charsets.UTF_8)).jsonObject
    }

    @Test
    fun chatHistoryIsRestoredOnANewPhoneWithTheRecoveryCode() = runBlocking {
        val alice = UUID.randomUUID().toString()
        val bob = UUID.randomUUID().toString()
        val family = backend.createFamily()
        backend.addMember(family, alice, "admin")
        backend.addMember(family, bob)
        val a = phone(alice)
        assertEquals(SetupState.NEEDS_FIRST_DEVICE, a.engine.open())
        val code = a.engine.createIdentity()
        a.engine.topUpKeyPackages()
        val b = firstDevice(bob)

        val chat = a.chatService.createChat(listOf(bob), isDirect = false, title = "Cousins")
        settle(a, b)
        a.engine.sendChatMessage(chat.groupId, "first", emptyList(), null)
        settle(a, b)
        b.engine.sendChatMessage(chat.groupId, "second", listOf(photo()), null)
        val removed = a.engine.sendChatMessage(chat.groupId, "taken back", emptyList(), null)
        settle(a, b)
        a.server.deleteMessage(removed.messageId)
        a.engine.syncDeletions(chat.groupId)
        assertEquals(listOf("first", "second"), a.chats.bodies(chat.groupId))
        a.engine.updateBackup()

        // Exactly the shape of section 1a.
        val history = historyOf(alice, code)
        val entries = (history["chats"] as JsonArray).map { it.jsonObject }
        assertEquals(3, entries.size) // the title and two messages
        for (e in entries) {
            assertEquals(setOf("message_id", "group_id", "sender_user", "sender_device", "message"), e.keys)
            assertEquals(chat.groupId, e["group_id"]!!.jsonPrimitive.content)
        }
        val types = entries.map { it["message"]!!.jsonObject["type"]!!.jsonPrimitive.content }
        assertEquals(listOf("chat_title", "chat", "chat"), types)
        val second = entries.first { it["message"]!!.jsonObject["body"]?.jsonPrimitive?.content == "second" }
        assertEquals(bob, second["sender_user"]!!.jsonPrimitive.content)
        assertEquals(b.engine.deviceId, second["sender_device"]!!.jsonPrimitive.content)
        assertTrue(removed.messageId in (history["deleted"] as JsonArray).map { it.jsonPrimitive.long })

        // A new phone, set up with the recovery code, shows the chat as it was.
        val newPhone = phone(alice)
        assertEquals(SetupState.NEEDS_APPROVAL, newPhone.engine.open())
        newPhone.engine.restoreWithRecoveryCode(code)
        assertEquals(listOf("first", "second"), newPhone.chats.bodies(chat.groupId))
        assertEquals("Cousins", newPhone.chats.title(chat.groupId))
        val restored = newPhone.chats.messages.values.first { it.payload.body == "second" }
        assertEquals(bob, restored.senderUser)
        assertEquals(2, restored.payload.attachments.size)
        // Restored history was already read on the old phone: nothing shows as unread.
        assertEquals(newPhone.chats.messages.keys.max(), newPhone.chats.read[chat.groupId])
        assertServerNeverSaw("second")
        assertServerNeverSaw("Cousins")
    }

    @Test
    fun androidMergeKeepsTopLevelKeysAndEntriesItDoesNotUse() = runBlocking {
        val alice = UUID.randomUUID().toString()
        val bob = UUID.randomUUID().toString()
        val family = backend.createFamily()
        backend.addMember(family, alice, "admin")
        backend.addMember(family, bob)
        val a = phone(alice)
        a.engine.open()
        val code = a.engine.createIdentity()
        a.engine.topUpKeyPackages()
        val b = firstDevice(bob)
        settle(a, b)
        val kept = a.engine.sendPost(family, "from android", emptyList())
        a.engine.updateBackup()

        // Another app (a stand-in for the iPhone, holding the same identity)
        // writes a top-level key, an entry field and an entry Android does not know.
        val key = backupKeyFromRecoveryCode(code)
        val row = backend.backups.getValue(alice)
        val contents = openBackup(key, row.blob)
        val old = E2eeJson.parseToJsonElement(String(contents.history, Charsets.UTF_8)).jsonObject
        val posts = (old["posts"] as JsonArray).map { e ->
            JsonObject(e.jsonObject + ("pinned" to JsonPrimitive(true)))
        }
        val foreign = JsonObject(mapOf("note" to JsonPrimitive("no id here")))
        val written = JsonObject(
            old + mapOf(
                "posts" to JsonArray(posts),
                "chats" to JsonArray(listOf(foreign)),
                "drafts" to JsonObject(mapOf("x" to JsonPrimitive("keep me"))),
            ),
        )
        val other = CryptoDevice(alice, UUID.randomUUID().toString())
        other.setIdentitySecret(contents.identitySecretKey)
        val blob = other.sealBackup(key, E2eeJson.encodeToString(JsonObject.serializer(), written).toByteArray(Charsets.UTF_8))
        other.destroy()
        backend.backups[alice] = BackupRow(row.version + 1, blob)

        // Android merges its next post and uploads again.
        val added = a.engine.sendPost(family, "second from android", emptyList())
        a.engine.updateBackup()
        val after = historyOf(alice, code)
        assertEquals(JsonObject(mapOf("x" to JsonPrimitive("keep me"))), after["drafts"])
        val afterPosts = (after["posts"] as JsonArray).map { it.jsonObject }
        assertEquals(listOf(kept.messageId, added.messageId), afterPosts.map { it["message_id"]!!.jsonPrimitive.long })
        assertEquals(JsonPrimitive(true), afterPosts.first()["pinned"])
        assertTrue(foreign in (after["chats"] as JsonArray))
        assertEquals(1, after["v"]!!.jsonPrimitive.long)
    }

    // ---------------------------------------------------------------------------------
    // Event feed moderation and family names
    // ---------------------------------------------------------------------------------

    @Test
    fun adminsOfALinkedFamilyRemoveOtherPeoplesEventPostsAndPhotos() = runBlocking {
        val alice = UUID.randomUUID().toString() // admin of family A
        val ann = UUID.randomUUID().toString() // adult in family A
        val bob = UUID.randomUUID().toString() // admin of family B
        val beth = UUID.randomUUID().toString() // adult in family B
        val familyA = backend.createFamily(name = "Breuer")
        val familyB = backend.createFamily(name = "Klein")
        backend.addMember(familyA, alice, "admin")
        backend.addMember(familyA, ann)
        backend.addMember(familyB, bob, "admin")
        backend.addMember(familyB, beth)
        val a = firstDevice(alice)
        val n = firstDevice(ann)
        val b = firstDevice(bob)
        val e = firstDevice(beth)
        val event = a.server.createJointEvent(backend.familyOf(familyA), "Wedding")
        b.server.acceptJointEventLink(a.server.createJointEventLink(event), backend.familyOf(familyB))
        listOf(n, b, e).forEach { it.server.joinJointEvent(event) }
        settle(a, n, b, e)
        val feed = backend.eventGroups(event).first { it.kind == GroupKind.EVENT_FEED }.id
        val chat = backend.eventGroups(event).first { it.kind == GroupKind.EVENT_CHAT }.id

        val bethsPost = e.engine.sendPost(feed, "photo from Beth", listOf(photo()))
        val annsPost = n.engine.sendPost(feed, "words from Ann", emptyList())
        settle(a, n, b, e)
        assertEquals(listOf("photo from Beth", "words from Ann"), a.feed.bodies(feed))
        val paths = bethsPost.payload.attachments.map { it.path }
        assertTrue(paths.all { it in backend.media })

        // An adult who is not an admin cannot remove someone else's post.
        assertTrue(runCatching { n.engine.deletePost(n.feed.posts.getValue(bethsPost.messageId)) }.isFailure)
        // The admin of the other family removes Beth's post and its photos.
        b.engine.deletePost(b.feed.posts.getValue(bethsPost.messageId))
        assertTrue(backend.messages.none { it.id == bethsPost.messageId })
        assertTrue(paths.none { it in backend.media })
        // An admin of the creating family removes Ann's.
        a.engine.deletePost(a.feed.posts.getValue(annsPost.messageId))
        listOf(n, e).forEach { it.engine.syncDeletions(feed) }
        assertTrue(e.feed.bodies(feed).isEmpty())
        assertTrue(n.feed.bodies(feed).isEmpty())

        // The rule is for the event feed only, not the event chat.
        val said = e.engine.sendChatMessage(chat, "chat stays", emptyList(), null)
        assertTrue(runCatching { b.server.deleteMessage(said.messageId) }.isFailure)
    }

    @Test
    fun peopleWhoSeeAJointEventReadTheLinkedFamiliesNames() = runBlocking {
        val alice = UUID.randomUUID().toString()
        val bob = UUID.randomUUID().toString()
        val outsider = UUID.randomUUID().toString()
        val familyA = backend.createFamily(name = "Breuer")
        val familyB = backend.createFamily(name = "Klein")
        val familyC = backend.createFamily(name = "Weiss")
        backend.addMember(familyA, alice, "admin")
        backend.addMember(familyB, bob, "admin")
        backend.addMember(familyC, outsider, "admin")
        val a = phone(alice)
        val b = phone(bob)
        val o = phone(outsider)
        val event = a.server.createJointEvent(backend.familyOf(familyA), "Wedding")
        // Before linking, Bob does not see the event, and Alice sees only her own family.
        assertTrue(b.server.jointEvents().isEmpty())
        val before = a.server.jointEvents().single()
        assertEquals(listOf("Breuer"), before.familyNamesInOrder())
        b.server.acceptJointEventLink(a.server.createJointEventLink(event), backend.familyOf(familyB))

        // Both families read both names, in link order.
        assertEquals(listOf("Breuer", "Klein"), a.server.jointEvents().single().familyNamesInOrder())
        assertEquals(listOf("Breuer", "Klein"), b.server.jointEvents().single().familyNamesInOrder())
        // Someone who cannot see the event reads neither.
        assertTrue(o.server.jointEvents().isEmpty())
        assertFalse(backend.canReadFamilyName(outsider, backend.familyOf(familyA)))
        // A name that cannot be read falls back (the screens then show the count).
        val partial = JointEventRow("e", "t", "active", null, null, listOf("f1", "f2"), emptyList(), mapOf("f1" to "Breuer"))
        assertNull(partial.familyNamesInOrder())
    }
}
