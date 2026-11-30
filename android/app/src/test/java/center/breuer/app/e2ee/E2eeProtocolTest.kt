package center.breuer.app.e2ee

import center.breuer.crypto.generateStateKey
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
import java.util.UUID

/**
 * The client protocol (docs/CLIENT-PROTOCOL.md) with the real crypto core
 * against an in-memory server. Needs the host build of ../crypto
 * (`cargo build --release`), loaded through JNA from jna.library.path; the
 * tests are skipped when it is missing (run with -Pbreuer.requireCrypto=true
 * to make that an error).
 */
class E2eeProtocolTest {
    private lateinit var backend: FakeBackend
    private lateinit var groupId: String
    private val alice = UUID.randomUUID().toString()
    private val bob = UUID.randomUUID().toString()

    private class Phone(val engine: E2eeEngine, val feed: MemoryFeedStore, val store: MemoryDeviceStore)

    private fun phone(user: String, store: MemoryDeviceStore = MemoryDeviceStore(), feed: MemoryFeedStore = MemoryFeedStore()) =
        Phone(E2eeEngine(backend.client(user), store, feed), feed, store)

    @Before
    fun setUp() {
        val loaded = runCatching { generateStateKey() }.isSuccess
        if (!loaded && System.getProperty("breuer.requireCrypto") == "true") {
            error("The crypto core host library is missing: cd ../crypto && cargo build --release")
        }
        Assume.assumeTrue("crypto core host library not built (cd ../crypto && cargo build --release)", loaded)
        backend = FakeBackend()
        groupId = backend.createFamily()
        backend.addMember(groupId, alice)
        backend.addMember(groupId, bob)
    }

    /** First device of a person, trusted and with key packages uploaded. */
    private suspend fun firstDevice(user: String): Phone {
        val p = phone(user)
        assertEquals(SetupState.NEEDS_FIRST_DEVICE, p.engine.open())
        val code = p.engine.createIdentity()
        assertEquals(24, code.trim().split(Regex("\\s+")).size)
        assertEquals(SetupState.TRUSTED, p.engine.setupState())
        p.engine.topUpKeyPackages()
        return p
    }

    private suspend fun sync(vararg phones: Phone) {
        for (p in phones) {
            p.engine.ensureGroup(groupId)
            p.engine.catchUp(groupId)
        }
    }

    private fun photo() = PhotoInput(
        full = "full-photo-bytes".toByteArray() + ByteArray(3000) { (it % 251).toByte() },
        width = 2048,
        height = 1536,
        thumb = "thumb-photo-bytes".toByteArray(),
        thumbWidth = 400,
        thumbHeight = 300,
    )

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

    @Test
    fun twoMembersFoundJoinAndExchangePosts() = runBlocking {
        val a = firstDevice(alice)
        val b = firstDevice(bob)
        assertEquals(20, backend.keyPackages.count { it.deviceId == a.engine.deviceId && !it.lastResort })
        assertEquals(1, backend.keyPackages.count { it.deviceId == a.engine.deviceId && it.lastResort })

        // Alice founds the group (epoch 0 -> 1); Bob sees epoch 1 and waits.
        assertEquals(GroupStatus.Ready, a.engine.ensureGroup(groupId))
        assertEquals(1L, backend.groups.getValue(groupId).epoch)
        assertEquals(GroupStatus.WaitingForWelcome, b.engine.ensureGroup(groupId))

        // Alice reconciles: Bob's device is added and gets a Welcome.
        assertTrue(a.engine.reconcile(groupId))
        assertEquals(1, backend.welcomes.size)
        assertEquals(GroupStatus.Ready, b.engine.ensureGroup(groupId))
        assertTrue(backend.welcomes.isEmpty())

        a.engine.sendPost(groupId, "Mazel tov from Alice", listOf(photo()))
        assertEquals(1, b.engine.catchUp(groupId))
        val received = b.feed.posts.values.single()
        assertEquals("Mazel tov from Alice", received.payload.body)
        assertEquals(alice, received.senderUser)
        assertEquals(a.engine.deviceId, received.senderDevice)
        assertEquals(2, received.payload.attachments.size)
        val full = received.payload.attachments.first { it.role == null }
        assertArrayEquals(photo().full, b.engine.fetchAttachment(full))
        val thumb = received.payload.attachments.first { it.role == "thumb" }
        assertArrayEquals(photo().thumb, b.engine.fetchAttachment(thumb))

        b.engine.sendPost(groupId, "Thank you, Bob here", emptyList())
        assertEquals(1, a.engine.catchUp(groupId))
        assertEquals(listOf("Mazel tov from Alice", "Thank you, Bob here"), a.feed.bodies(groupId))

        // Deleting: the row goes; the other device drops it on the next sync.
        val bobsPost = b.feed.posts.values.first { it.senderUser == bob }
        b.engine.deletePost(bobsPost)
        a.engine.syncDeletions(groupId)
        assertEquals(listOf("Mazel tov from Alice"), a.feed.bodies(groupId))

        assertServerNeverSaw("Mazel tov from Alice")
        assertServerNeverSaw("Thank you, Bob here")
        assertServerNeverSaw("full-photo-bytes")
        assertServerNeverSaw("thumb-photo-bytes")
    }

    @Test
    fun foundingRaceLoserWaitsForWelcome() = runBlocking {
        val a = firstDevice(alice)
        val b = firstDevice(bob)
        assertEquals(GroupStatus.Ready, a.engine.ensureGroup(groupId))
        // Bob read epoch 0 before Alice's commit landed: his commit loses.
        backend.staleGroupReadFor = bob
        assertEquals(GroupStatus.WaitingForWelcome, b.engine.ensureGroup(groupId))
        assertEquals(1L, backend.groups.getValue(groupId).epoch)
        a.engine.reconcile(groupId)
        assertEquals(GroupStatus.Ready, b.engine.ensureGroup(groupId))
        b.engine.sendPost(groupId, "after the race", emptyList())
        a.engine.catchUp(groupId)
        assertEquals(listOf("after the race"), a.feed.bodies(groupId))
    }

    @Test
    fun thirdDeviceIsAddedByReconciliationAndRemovedDeviceCannotRead() = runBlocking {
        val a = firstDevice(alice)
        val b = firstDevice(bob)
        a.engine.ensureGroup(groupId)
        a.engine.reconcile(groupId)
        sync(a, b)

        // Alice's tablet: approved from her phone by QR code.
        val tablet = phone(alice)
        assertEquals(SetupState.NEEDS_APPROVAL, tablet.engine.open())
        val session = tablet.engine.startLink()
        assertNull(tablet.engine.pollLink(session))
        val approval = a.engine.approveLink(session.qrText)
        val code = tablet.engine.pollLink(session)
        assertNotNull(code)
        assertEquals(approval.code, code)
        assertEquals(6, code!!.length)
        tablet.engine.confirmLink(session)
        assertEquals(SetupState.TRUSTED, tablet.engine.setupState())
        tablet.engine.topUpKeyPackages()
        assertTrue(backend.links.isEmpty())

        // Bob's device (any member) reconciles and adds the tablet.
        b.engine.reconcile(groupId)
        assertEquals(GroupStatus.Ready, tablet.engine.ensureGroup(groupId))
        a.engine.catchUp(groupId)
        b.engine.sendPost(groupId, "hello three devices", emptyList())
        sync(a, tablet)
        assertEquals(listOf("hello three devices"), tablet.feed.bodies(groupId))
        assertEquals(listOf("hello three devices"), a.feed.bodies(groupId))
        assertEquals(3, a.engine.ownDevices().size + b.engine.ownDevices().size)

        // The phone removes the tablet; reconciliation takes it out of the group.
        a.engine.removeDevice(tablet.engine.deviceId)
        assertFalse(a.engine.ownDevices().any { it.id == tablet.engine.deviceId })
        a.engine.reconcile(groupId)
        b.engine.sendPost(groupId, "secret after removal", emptyList())
        b.engine.catchUp(groupId)
        a.engine.catchUp(groupId)
        assertTrue(a.feed.bodies(groupId).contains("secret after removal"))
        tablet.engine.catchUp(groupId)
        assertFalse(tablet.feed.bodies(groupId).contains("secret after removal"))
        assertEquals(GroupStatus.WaitingForWelcome, tablet.engine.groupStatus(groupId))
        // The revoked tablet starts over as a new, untrusted device.
        assertEquals(SetupState.NEEDS_APPROVAL, phone(alice, tablet.store).engine.open())
        assertServerNeverSaw("secret after removal")
    }

    @Test
    fun memberWhoLeavesTheFamilyIsRemoved() = runBlocking {
        val a = firstDevice(alice)
        val b = firstDevice(bob)
        a.engine.ensureGroup(groupId)
        a.engine.reconcile(groupId)
        sync(a, b)
        backend.removeMember(groupId, bob)
        a.engine.reconcile(groupId)
        a.engine.sendPost(groupId, "only for the family", emptyList())
        runCatching { b.engine.catchUp(groupId) }
        assertFalse(b.feed.bodies(groupId).contains("only for the family"))
    }

    @Test
    fun recoveryCodeRestoresIdentityAndHistory() = runBlocking {
        val a = phone(alice)
        a.engine.open()
        val code = a.engine.createIdentity()
        a.engine.topUpKeyPackages()
        val b = firstDevice(bob)
        a.engine.ensureGroup(groupId)
        a.engine.reconcile(groupId)
        sync(a, b)
        b.engine.sendPost(groupId, "old news", emptyList())
        a.engine.catchUp(groupId)
        a.engine.updateBackup()

        val newPhone = phone(alice)
        assertEquals(SetupState.NEEDS_APPROVAL, newPhone.engine.open())
        val wrong = runCatching { newPhone.engine.restoreWithRecoveryCode("abandon ".repeat(23) + "art") }
        assertTrue(wrong.isFailure)
        newPhone.engine.restoreWithRecoveryCode(code.uppercase())
        assertEquals(SetupState.TRUSTED, newPhone.engine.setupState())
        // History from before it joined comes from the encrypted backup.
        assertEquals(listOf("old news"), newPhone.feed.bodies(groupId))
        newPhone.engine.topUpKeyPackages()
        b.engine.reconcile(groupId)
        assertEquals(GroupStatus.Ready, newPhone.engine.ensureGroup(groupId))
        b.engine.sendPost(groupId, "new news", emptyList())
        newPhone.engine.catchUp(groupId)
        assertEquals(listOf("old news", "new news"), newPhone.feed.bodies(groupId))
        assertServerNeverSaw("old news")
    }

    @Test
    fun unauthorizedDeviceBlocksGroupUntilRemoved() = runBlocking {
        val a = firstDevice(alice)
        val b = firstDevice(bob)
        a.engine.ensureGroup(groupId)

        // A device registered for Bob that his signed list does not contain.
        val rogueId = UUID.randomUUID().toString()
        val rogueDevice = center.breuer.crypto.CryptoDevice(bob, rogueId)
        backend.devices[rogueId] = FakeBackend.Device(rogueId, bob, "android", null, rogueDevice.signaturePublicKey())
        backend.keyPackages += FakeBackend.KeyPackage(rogueId, rogueDevice.generateKeyPackages(1u).single(), false)
        // A malicious server hands out the rogue's package when Alice claims Bob's real device.
        backend.swapKeyPackage = b.engine.deviceId to rogueId

        a.engine.reconcile(groupId)
        assertEquals(GroupStatus.Blocked, a.engine.groupStatus(groupId))
        assertTrue(runCatching { a.engine.sendPost(groupId, "must not send", emptyList()) }.isFailure)

        // The next reconciliation removes the rogue device, adds Bob's real one and unblocks.
        a.engine.reconcile(groupId)
        assertEquals(GroupStatus.Ready, a.engine.groupStatus(groupId))
        assertEquals(GroupStatus.Ready, b.engine.ensureGroup(groupId))
        a.engine.sendPost(groupId, "safe again", emptyList())
        b.engine.catchUp(groupId)
        assertEquals(listOf("safe again"), b.feed.bodies(groupId))
        rogueDevice.destroy()
    }

    @Test
    fun stateSurvivesRestart() = runBlocking {
        val a = firstDevice(alice)
        val b = firstDevice(bob)
        a.engine.ensureGroup(groupId)
        a.engine.reconcile(groupId)
        sync(a, b)
        b.engine.close()
        val b2 = phone(bob, b.store, b.feed)
        assertEquals(SetupState.TRUSTED, b2.engine.open())
        a.engine.sendPost(groupId, "after restart", emptyList())
        b2.engine.catchUp(groupId)
        assertEquals(listOf("after restart"), b2.feed.bodies(groupId))
    }
}
