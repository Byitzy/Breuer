package center.breuer.app.e2ee

import center.breuer.crypto.CryptoDevice
import center.breuer.crypto.CryptoException
import center.breuer.crypto.DeviceEntry
import center.breuer.crypto.DeviceList
import center.breuer.crypto.GroupMember
import center.breuer.crypto.LinkRequester
import center.breuer.crypto.LinkResult
import center.breuer.crypto.MemberId
import center.breuer.crypto.ProcessedMessage
import center.breuer.crypto.attachmentKeyFromBytes
import center.breuer.crypto.attachmentKeyToBytes
import center.breuer.crypto.backupKeyFromRecoveryCode
import center.breuer.crypto.decryptAttachment
import center.breuer.crypto.encryptAttachment
import center.breuer.crypto.generateRecoveryCode
import center.breuer.crypto.openBackup
import center.breuer.crypto.verifyDeviceList
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import java.nio.ByteBuffer
import java.time.Instant
import java.util.Base64
import java.util.UUID

/** Where this device stands in device setup (docs/CLIENT-PROTOCOL.md, section 1). */
enum class SetupState {
    /** The person has no device list yet: this is their first device. */
    NEEDS_FIRST_DEVICE,

    /** The person has other devices: approve this one from one of them, or use the recovery code. */
    NEEDS_APPROVAL,

    /** This device holds the identity key and is in the signed device list. */
    TRUSTED,
}

/** State of one MLS group on this device. */
sealed interface GroupStatus {
    data object Ready : GroupStatus

    /** No local group yet; another device will add this one (a Welcome). */
    data object WaitingForWelcome : GroupStatus

    /** A device the owner's signed list does not authorize was added; do not use the group. */
    data object Blocked : GroupStatus
}

/** A photo ready to send: JPEG bytes of the full image (max 2048 px) and the thumbnail (400 px). */
class PhotoInput(
    val full: ByteArray,
    val width: Int,
    val height: Int,
    val thumb: ByteArray,
    val thumbWidth: Int,
    val thumbHeight: Int,
)

/** One of the signed-in person's devices, for the Devices screen. */
data class OwnDevice(
    val id: String,
    val platform: String,
    val label: String?,
    val createdAt: String?,
    val isThisDevice: Boolean,
    /** Listed in the person's verified, signed device list. */
    val trusted: Boolean,
)

/** New device's side of approval by QR code. Keep it in memory only. */
class LinkSession internal constructor(
    internal val requester: LinkRequester,
    val requestId: String,
    /** Text to show as a QR code ([LinkCode]). */
    val qrText: String,
) {
    internal var result: LinkResult? = null

    /** The 6-digit code to compare, once the other device has answered. */
    val code: String? get() = result?.code
}

/** What a reconciliation run did. */
data class ReconcileResult(
    /** False on `epoch_conflict` (caught up; try again later). */
    val ok: Boolean,
    val addedDevices: Int = 0,
    val removedDevices: Int = 0,
)

/** A sealed good-terms entry: the ciphertext for `terms_entries` and its key (base64; secret). */
class SealedTermsEntry(val ciphertext: ByteArray, val key: String)

/** Existing device's side: the code to compare after scanning. */
data class LinkApprovalInfo(val requestId: String, val code: String)

class WrongAccountException : Exception("backup belongs to another account")

/** The backup on the server cannot be found (no first device yet, or deleted). */
class NoBackupException : Exception("no backup")

/**
 * The protocol logic of docs/CLIENT-PROTOCOL.md, sections 1 to 5, on top of
 * the shared crypto core. Platform-free (no Android APIs), so the unit tests
 * run it with the real crypto against a fake server.
 *
 * Every public function takes one lock: the crypto device is used by one
 * operation at a time, and its sealed state is saved after every change.
 * Nothing here logs keys, codes, plaintext or ciphertext.
 */
class E2eeEngine(
    private val server: E2eeServer,
    private val store: DeviceStore,
    private val feed: FeedStore,
    private val chats: ChatStore = MemoryChatStore(),
    private val platform: String = "android",
    private val deviceLabel: String? = null,
    private val now: () -> Instant = Instant::now,
) {
    private val lock = Mutex()
    private var device: CryptoDevice? = null
    private lateinit var meta: EngineMeta
    private val userId: String get() = server.currentUserId()

    val deviceId: String get() = meta.deviceId

    // ---------------------------------------------------------------------------
    // Device setup
    // ---------------------------------------------------------------------------

    /**
     * Loads this device's state, or creates and registers a new device.
     * A device whose row was revoked (removed from another device) starts
     * over as a new device.
     */
    suspend fun open(): SetupState = lock.withLock {
        val key = store.stateKey()
        val sealedState = store.read(STATE_FILE)
        val sealedMeta = store.read(META_FILE)
        if (device == null && sealedState != null && sealedMeta != null) {
            val loadedMeta = runCatching {
                E2eeJson.decodeFromString(EngineMeta.serializer(), String(MetaSeal.open(key, sealedMeta)))
            }.getOrNull()
            val loaded = loadedMeta?.let { runCatching { CryptoDevice.fromSealedState(sealedState, key) }.getOrNull() }
            if (loadedMeta != null && loaded != null && loaded.userId() == userId) {
                device = loaded
                meta = loadedMeta
            }
        }
        if (device != null) {
            val row = server.devices(listOf(userId)).firstOrNull { it.id == meta.deviceId }
            if (row == null || row.revoked) {
                device?.destroy()
                device = null
                store.delete(STATE_FILE)
                store.delete(META_FILE)
            }
        }
        if (device == null) registerNewDevice()
        setupStateLocked()
    }

    private suspend fun registerNewDevice() {
        val id = UUID.randomUUID().toString()
        val d = CryptoDevice(userId, id)
        server.registerDevice(id, platform, deviceLabel, d.signaturePublicKey())
        device = d
        meta = EngineMeta(deviceId = id)
        saveLocked()
    }

    suspend fun setupState(): SetupState = op { setupStateLocked() }

    private suspend fun setupStateLocked(): SetupState {
        if (dev().identityPublicKey() != null) return SetupState.TRUSTED
        return if (server.deviceLists(listOf(userId))[userId] == null) SetupState.NEEDS_FIRST_DEVICE else SetupState.NEEDS_APPROVAL
    }

    /**
     * First device ever: creates the identity key, publishes the device list
     * (version 1) and the first backup. Returns the 24-word recovery code to
     * show once. Throws [VersionRollbackException] if another device of the
     * person got there first (then approve this one instead).
     */
    suspend fun createIdentity(): String = op {
        val d = dev()
        check(d.identityPublicKey() == null)
        val code = generateRecoveryCode()
        val backupKey = backupKeyFromRecoveryCode(code)
        d.generateIdentity()
        val list = DeviceList(userId, 1u, listOf(ownEntry(d)))
        try {
            server.publishDeviceList(1, publishable(d, list))
        } catch (e: Exception) {
            // Not published (another device of the person got there first, or no
            // network): the identity we just made is dropped by the rollback in [op].
            throw e
        }
        pin(userId, d.identityPublicKey()!!, 1)
        meta = meta.copy(backupKey = b64(backupKey))
        saveLocked()
        val blob = d.sealBackup(backupKey, encodeHistory(BackupHistory()))
        runCatching { server.putBackup(1, blob) }.onFailure { if (it is CancellationException) throw it }
        code
    }

    /** Recovery code path: opens the backup, takes the identity key, adds this device to the list. */
    suspend fun restoreWithRecoveryCode(code: String) = op {
        val backupKey = backupKeyFromRecoveryCode(code) // throws InvalidRecoveryCode
        val row = server.backup() ?: throw NoBackupException()
        val contents = openBackup(backupKey, row.blob) // throws DecryptionFailed for a wrong code
        if (contents.userId != userId) throw WrongAccountException()
        becomeTrusted(contents.identitySecretKey, backupKey)
        importHistory(contents.history)
    }

    /** New device: creates the link request and returns what to show in the QR code. */
    suspend fun startLink(): LinkSession = op {
        val requester = LinkRequester(meta.deviceId)
        val request = requester.request()
        val id = server.createLinkRequest(request)
        LinkSession(requester, id, LinkCode.encode(id, request))
    }

    /** New device: checks for the other device's answer; returns the code to compare once it is there. */
    suspend fun pollLink(session: LinkSession): String? = op {
        session.result?.let { return@op it.code }
        val row = server.linkRequests().firstOrNull { it.id == session.requestId } ?: return@op null
        val response = row.response ?: return@op null
        val result = session.requester.complete(response)
        if (result.userId != userId) throw WrongAccountException()
        session.result = result
        result.code
    }

    /** New device: the person confirmed the codes match. */
    suspend fun confirmLink(session: LinkSession) = op {
        val result = checkNotNull(session.result)
        becomeTrusted(result.identitySecretKey, result.backupKey)
        runCatching { server.deleteLinkRequest(session.requestId) }.onFailure { if (it is CancellationException) throw it }
        session.requester.destroy()
        // History from the backup, if there is one.
        runCatching {
            server.backup()?.let { importHistory(openBackup(result.backupKey, it.blob).history) }
        }.onFailure { if (it is CancellationException) throw it }
    }

    suspend fun cancelLink(session: LinkSession) {
        runCatching { server.deleteLinkRequest(session.requestId) }.onFailure { if (it is CancellationException) throw it }
        session.requester.destroy()
    }

    /** Existing device: approves a scanned QR code. Both screens then show the returned code. */
    suspend fun approveLink(qrText: String): LinkApprovalInfo = op {
        val d = dev()
        val backupKey = meta.backupKey?.let(::unb64)
        check(d.identityPublicKey() != null && backupKey != null)
        val code = LinkCode.decode(qrText) ?: throw IllegalArgumentException("not a link code")
        // The key comes from the scanned code; the row must hold the same key.
        val row = server.linkRequests().firstOrNull {
            it.request.contentEquals(code.request) && (code.requestId == null || it.id == code.requestId)
        } ?: throw NoSuchElementException("link request not found")
        val request = code.request
        val approval = d.approveLink(request, backupKey)
        server.respondToLinkRequest(row.id, approval.response)
        LinkApprovalInfo(row.id, approval.code)
    }

    /** Existing device: the codes did not match. */
    suspend fun rejectLink(requestId: String) {
        server.deleteLinkRequest(requestId)
    }

    private suspend fun becomeTrusted(identitySecret: ByteArray, backupKey: ByteArray) {
        val d = dev()
        val pub = d.setIdentitySecret(identitySecret)
        meta = meta.copy(
            backupKey = b64(backupKey),
            identityPins = meta.identityPins + (userId to b64(pub)),
        )
        publishOwnList { entries ->
            entries.removeAll { it.deviceId == meta.deviceId }
            entries += ownEntry(d)
        }
        saveLocked()
    }

    /** Signs and publishes a new version of the own device list after [change]. */
    private suspend fun publishOwnList(change: (MutableList<DeviceEntry>) -> Unit) {
        val d = dev()
        var lastError: Exception? = null
        repeat(3) {
            val row = server.deviceLists(listOf(userId))[userId]
            val current = row?.let { verifyList(it) }
            check(row == null || current != null) { "own device list does not verify" }
            val entries = current?.devices?.toMutableList() ?: mutableListOf()
            change(entries)
            val version = (current?.version?.toLong() ?: 0L) + 1
            val list = DeviceList(userId, version.toULong(), entries)
            try {
                server.publishDeviceList(version, publishable(d, list))
                meta = meta.copy(listVersions = meta.listVersions + (userId to version))
                return
            } catch (e: VersionRollbackException) {
                lastError = e
            }
        }
        throw lastError ?: IllegalStateException()
    }

    // ---------------------------------------------------------------------------
    // Devices screen
    // ---------------------------------------------------------------------------

    suspend fun ownDevices(): List<OwnDevice> = op {
        val rows = server.devices(listOf(userId)).filter { !it.revoked }
        val list = server.deviceLists(listOf(userId))[userId]?.let { verifyList(it) }
        rows.map { r ->
            OwnDevice(
                id = r.id,
                platform = r.platform,
                label = r.label,
                createdAt = r.createdAt,
                isThisDevice = r.id == meta.deviceId,
                trusted = list?.let { authorizes(it, r.id, r.signatureKey) } == true,
            )
        }.sortedWith(compareByDescending<OwnDevice> { it.isThisDevice }.thenBy { it.createdAt.orEmpty() })
    }

    /**
     * Removes another of the person's devices: revokes its row and publishes
     * the device list without it. Group reconciliation then removes it from
     * every group (call [reconcile] for each group, or let the sync loop).
     */
    suspend fun removeDevice(targetId: String) = op {
        require(targetId != meta.deviceId)
        check(dev().identityPublicKey() != null)
        server.revokeDevice(targetId)
        publishOwnList { entries -> entries.removeAll { it.deviceId == targetId } }
        saveLocked()
    }

    // ---------------------------------------------------------------------------
    // Key packages
    // ---------------------------------------------------------------------------

    /** Keeps at least [KEY_PACKAGE_TARGET] one-time packages and one last-resort package uploaded. */
    suspend fun topUpKeyPackages() = op {
        val d = dev()
        val stock = server.keyPackageStock(meta.deviceId)
        if (stock.oneTime < KEY_PACKAGE_LOW_WATER) {
            val packages = d.generateKeyPackages((KEY_PACKAGE_TARGET - stock.oneTime).toUInt())
            saveLocked()
            server.uploadKeyPackages(meta.deviceId, packages, lastResort = false)
        }
        if (!stock.hasLastResort) {
            val lastResort = d.generateLastResortKeyPackage()
            saveLocked()
            server.uploadKeyPackages(meta.deviceId, listOf(lastResort), lastResort = true)
        }
    }

    // ---------------------------------------------------------------------------
    // Groups: founding, welcomes, receiving
    // ---------------------------------------------------------------------------

    fun groupStatus(groupId: String): GroupStatus {
        val d = device ?: return GroupStatus.WaitingForWelcome
        if (groupId in meta.blockedGroups) return GroupStatus.Blocked
        return if (hasGroup(d, groupId)) GroupStatus.Ready else GroupStatus.WaitingForWelcome
    }

    /** Family groups the caller belongs to (from the server). */
    suspend fun familyGroups(): List<GroupRow> = server.familyGroups()

    /** Every group the caller belongs to (from the server); remembers their kinds. */
    suspend fun groups(): List<GroupRow> {
        val rows = server.groups()
        op {
            val known = rows.associate { it.id to it.kind }
            if (known.any { (id, kind) -> meta.groupKinds[id] != kind }) {
                meta = meta.copy(groupKinds = meta.groupKinds + known)
                if (device != null) saveLocked()
            }
        }
        return rows
    }

    /** The group's kind, asking the server the first time. */
    private suspend fun kindLocked(groupId: String): String? {
        meta.groupKinds[groupId]?.let { return it }
        val kind = server.group(groupId)?.kind ?: return null
        meta = meta.copy(groupKinds = meta.groupKinds + (groupId to kind))
        return kind
    }

    /**
     * Section 2: if this device has no local group for [groupId] and the
     * server's epoch is 0, found it; on `epoch_conflict` drop it and wait for
     * a Welcome. Returns the group's status afterwards.
     */
    suspend fun ensureGroup(groupId: String): GroupStatus = op {
        val d = dev()
        if (d.identityPublicKey() == null) return@op GroupStatus.WaitingForWelcome
        processWelcomesLocked()
        if (!hasGroup(d, groupId)) {
            val row = server.group(groupId) ?: return@op GroupStatus.WaitingForWelcome
            meta = meta.copy(groupKinds = meta.groupKinds + (groupId to row.kind))
            if (row.epoch == 0L) foundLocked(groupId)
        }
        groupStatus(groupId)
    }

    private suspend fun foundLocked(groupId: String) {
        val d = dev()
        val gid = groupIdBytes(groupId)
        d.createGroup(gid)
        val bundle = d.selfUpdate(gid)
        try {
            server.postMessage(groupId, 0, "commit", bundle.commit, meta.deviceId)
        } catch (e: EpochConflictException) {
            d.clearPendingCommit(gid)
            d.deleteGroup(gid)
            saveLocked()
            return
        } catch (e: Exception) {
            // Unknown outcome: keep nothing, the next sync decides again.
            d.clearPendingCommit(gid)
            d.deleteGroup(gid)
            saveLocked()
            throw e
        }
        val epoch = d.mergePendingCommit(gid).toLong()
        // Our own founding commit (epoch 0) and anything older are not for us.
        meta = meta.copy(minEpoch = meta.minEpoch + (groupId to epoch))
        saveLocked()
    }

    /** Joins every group a Welcome is waiting for. */
    suspend fun processWelcomes(): List<String> = op { processWelcomesLocked() }

    private suspend fun processWelcomesLocked(): List<String> {
        val d = dev()
        if (d.identityPublicKey() == null) return emptyList()
        val joined = mutableListOf<String>()
        for (w in server.welcomes(meta.deviceId)) {
            val gid = groupIdBytes(w.groupId)
            if (hasGroup(d, w.groupId) && d.isGroupActive(gid)) {
                server.deleteWelcome(w.id)
                continue
            }
            if (d.groupIds().any { it.contentEquals(gid) }) d.deleteGroup(gid)
            val result = try {
                d.joinGroup(w.welcome)
            } catch (e: CryptoException) {
                // Not for us (for example a key package we no longer hold): drop it.
                server.deleteWelcome(w.id)
                continue
            }
            val groupId = uuidFromBytes(result.groupId)
            meta = meta.copy(
                minEpoch = meta.minEpoch + (groupId to result.epoch.toLong()),
                lastSeen = meta.lastSeen - groupId,
                blockedGroups = meta.blockedGroups - groupId,
            )
            checkMembersLocked(groupId, result.members)
            saveLocked()
            server.deleteWelcome(w.id)
            joined += groupId
        }
        return joined
    }

    /**
     * Section 4: processes every message after the last one seen, in id
     * order. Returns the number of new posts stored.
     */
    suspend fun catchUp(groupId: String): Int = op { catchUpLocked(groupId) }

    private suspend fun catchUpLocked(groupId: String): Int {
        val d = dev()
        var added = 0
        if (hasGroup(d, groupId)) kindLocked(groupId)
        while (hasGroup(d, groupId)) {
            val after = meta.lastSeen[groupId] ?: 0L
            val minEpoch = meta.minEpoch[groupId] ?: 0L
            val page = server.messagesAfter(groupId, after, minEpoch, PAGE)
            if (page.isEmpty()) break
            for (m in page) {
                if (!hasGroup(d, groupId)) break
                if (m.kind == "commit" || m.kind == "application") {
                    if (processOne(groupId, m)) added++
                }
                meta = meta.copy(lastSeen = meta.lastSeen + (groupId to m.id))
            }
            saveLocked()
            if (page.size < PAGE) break
        }
        return added
    }

    /** Processes one message; returns true when a post was stored. */
    private suspend fun processOne(groupId: String, m: MessageRow): Boolean {
        val d = dev()
        val gid = groupIdBytes(groupId)
        val result = try {
            d.processMessage(gid, m.ciphertext)
        } catch (e: CryptoException) {
            // Expected for messages from before this device joined; skip silently.
            return false
        }
        when (result) {
            is ProcessedMessage.Application ->
                return storeApplicationLocked(groupId, m.id, result.sender.userId, result.sender.deviceId, result.plaintext)
            is ProcessedMessage.CommitApplied -> {
                if (result.selfRemoved) {
                    d.deleteGroup(gid)
                    meta = meta.copy(
                        lastSeen = meta.lastSeen - groupId,
                        minEpoch = meta.minEpoch - groupId,
                        blockedGroups = meta.blockedGroups - groupId,
                    )
                    return false
                }
                // Check every added device against its owner's signed list; once
                // blocked, a later commit can clear it (all members authorized again).
                if (result.added.isNotEmpty() || groupId in meta.blockedGroups) {
                    checkMembersLocked(groupId, d.groupMembers(gid))
                }
                // Section 9, audience changes: new devices get my entries' current keys;
                // after a removal my entries there get new keys.
                if (result.added.isNotEmpty()) meta = meta.copy(termsKeyResend = meta.termsKeyResend + groupId)
                if (result.removed.isNotEmpty()) meta = meta.copy(termsRekey = meta.termsRekey + groupId)
                return false
            }
            else -> return false // OwnMessage, StaleCommit
        }
    }

    /**
     * Stores a decrypted application message by its type, if the group's kind
     * carries that type and it is well formed. Returns true for a new feed
     * post or chat message.
     */
    private suspend fun storeApplicationLocked(groupId: String, messageId: Long, senderUser: String, senderDevice: String, plaintext: ByteArray): Boolean {
        val text = String(plaintext, Charsets.UTF_8)
        val envelope = runCatching { E2eeJson.decodeFromString(PayloadEnvelope.serializer(), text) }.getOrNull() ?: return false
        if (envelope.v != 1) return false
        val kind = kindLocked(groupId)
        when (envelope.type) {
            "post" -> {
                if (!GroupKind.carriesPosts(kind)) return false
                val payload = runCatching { E2eeJson.decodeFromString(PostPayload.serializer(), text) }.getOrNull() ?: return false
                if (!payload.isValidFor(groupId)) return false
                feed.upsert(StoredPost(groupId, messageId, senderUser, senderDevice, payload))
                meta = meta.copy(backupDirty = true)
                return true
            }
            "chat" -> {
                if (!GroupKind.carriesChat(kind)) return false
                val payload = runCatching { E2eeJson.decodeFromString(ChatPayload.serializer(), text) }.getOrNull() ?: return false
                if (!payload.isValidFor(groupId)) return false
                chats.upsertMessage(StoredChatMessage(groupId, messageId, senderUser, senderDevice, payload))
                meta = meta.copy(backupDirty = true)
                return true
            }
            "chat_title" -> {
                if (kind != GroupKind.CHAT) return false
                val payload = runCatching { E2eeJson.decodeFromString(ChatTitlePayload.serializer(), text) }.getOrNull() ?: return false
                val title = payload.title.trim()
                if (title.isEmpty() || title.length > MAX_CHAT_TITLE) return false
                chats.setTitle(StoredChatTitle(groupId, messageId, title, senderUser, senderDevice))
                meta = meta.copy(backupDirty = true)
                return false
            }
            "terms_key" -> {
                if (!GroupKind.carriesTermsKeys(kind)) return false
                val payload = runCatching { E2eeJson.decodeFromString(TermsKeyPayload.serializer(), text) }.getOrNull() ?: return false
                if (runCatching { java.util.UUID.fromString(payload.entryId) }.isFailure) return false
                val keyOk = runCatching { attachmentKeyFromBytes(unb64(payload.key)) }.isSuccess
                if (!keyOk) return false
                rememberTermsKeyLocked(payload.entryId, TermsKeyRecord(payload.key, groupId, senderUser))
                return false
            }
            else -> return false
        }
    }

    /** Blocks [groupId] if any member is not authorized by its owner's signed device list; unblocks otherwise. */
    private suspend fun checkMembersLocked(groupId: String, members: List<GroupMember>) {
        val lists = verifiedLists(members.map { it.userId }.toSet())
        val bad = members.filterNot { m -> lists[m.userId]?.let { authorizes(it, m.deviceId, m.signaturePublicKey) } == true }
        meta = if (bad.isEmpty()) {
            meta.copy(blockedGroups = meta.blockedGroups - groupId)
        } else {
            meta.copy(blockedGroups = meta.blockedGroups + (groupId to "unauthorized device"))
        }
    }

    // ---------------------------------------------------------------------------
    // Membership reconciliation (section 3)
    // ---------------------------------------------------------------------------

    /**
     * Adds the trusted devices of everyone in `group_members` who is missing,
     * and removes devices whose owner left or that are no longer in their
     * owner's signed list. Returns false on `epoch_conflict` (caught up; try
     * again later). [expectedEpoch], if given, skips the run when the group
     * moved on meanwhile.
     */
    suspend fun reconcile(groupId: String, expectedEpoch: Long? = null): Boolean = reconcileDetailed(groupId, expectedEpoch).ok

    /**
     * [reconcile] with what it changed. Web devices are never added to chat
     * groups (and are removed if present). After adding devices to a group
     * chat, this device sends the current title again so the new members
     * know it.
     */
    suspend fun reconcileDetailed(groupId: String, expectedEpoch: Long? = null): ReconcileResult = op {
        val d = dev()
        if (d.identityPublicKey() == null || !hasGroup(d, groupId)) return@op ReconcileResult(true)
        val gid = groupIdBytes(groupId)
        if (expectedEpoch != null && d.groupEpoch(gid).toLong() != expectedEpoch) return@op ReconcileResult(true)
        catchUpLocked(groupId)
        if (!hasGroup(d, groupId)) return@op ReconcileResult(true)
        val phonesOnly = GroupKind.isPhonesOnly(kindLocked(groupId))
        var removedCount = 0
        var addedCount = 0

        val wanted = server.groupMembers(groupId).toSet()
        val members = d.groupMembers(gid)
        val people = wanted + members.map { it.userId }
        val lists = verifiedLists(people)
        val rows = server.devices(people).associateBy { it.id }

        fun trusted(userId: String, deviceId: String, key: ByteArray): Boolean {
            val row = rows[deviceId] ?: return false
            return !row.revoked && row.userId == userId && !(phonesOnly && row.platform == "web") &&
                lists[userId]?.let { authorizes(it, deviceId, key) } == true
        }

        val extra = members.filter { m ->
            !(m.userId == userId && m.deviceId == meta.deviceId) &&
                (m.userId !in wanted || !trusted(m.userId, m.deviceId, m.signaturePublicKey))
        }
        if (extra.isNotEmpty()) {
            val bundle = d.removeDevices(gid, extra.map { MemberId(it.userId, it.deviceId) })
            if (!commitLocked(groupId, bundle.commit, bundle.epoch.toLong())) return@op ReconcileResult(false)
            removedCount = extra.size
            meta = meta.copy(termsRekey = meta.termsRekey + groupId)
            checkMembersLocked(groupId, d.groupMembers(gid))
            saveLocked()
        }

        val present = d.groupMembers(gid).map { it.userId to it.deviceId }.toSet()
        val missing = wanted.flatMap { u ->
            lists[u]?.devices.orEmpty()
                .filter { (u to it.deviceId) !in present && trusted(u, it.deviceId, it.mlsSignaturePublicKey) }
                .map { it.deviceId }
        }
        if (missing.isNotEmpty()) {
            val claimed = mutableListOf<Pair<String, ByteArray>>()
            for (deviceId in missing) {
                try {
                    claimed += deviceId to server.claimKeyPackage(deviceId, groupId)
                } catch (e: NoKeyPackageException) {
                    // That device has not uploaded key packages yet; try again later.
                }
            }
            if (claimed.isNotEmpty()) {
                val bundle = d.addDevices(gid, claimed.map { it.second })
                if (!commitLocked(groupId, bundle.commit, bundle.epoch.toLong())) {
                    return@op ReconcileResult(false, removedDevices = removedCount)
                }
                addedCount = claimed.size
                meta = meta.copy(termsKeyResend = meta.termsKeyResend + groupId)
                // The server could hand out a key package of a different device:
                // check what was actually added.
                checkMembersLocked(groupId, d.groupMembers(gid))
                saveLocked()
                val welcome = bundle.welcome
                if (welcome != null) {
                    for ((deviceId, _) in claimed) server.sendWelcome(deviceId, groupId, welcome)
                }
                if (kindLocked(groupId) == GroupKind.CHAT && groupId !in meta.blockedGroups) {
                    chats.title(groupId)?.let { title ->
                        runCatching { sendApplicationLocked(groupId, encodeTitle(title)) }
                            .onSuccess { posted ->
                                chats.setTitle(StoredChatTitle(groupId, posted.id, title, userId, meta.deviceId))
                                meta = meta.copy(backupDirty = true)
                            }
                            .onFailure { if (it is CancellationException) throw it }
                    }
                }
            }
        }
        ReconcileResult(true, addedDevices = addedCount, removedDevices = removedCount)
    }

    /** Posts a pending commit; merges on success, clears and catches up on `epoch_conflict`. */
    private suspend fun commitLocked(groupId: String, commit: ByteArray, epoch: Long): Boolean {
        val d = dev()
        val gid = groupIdBytes(groupId)
        try {
            server.postMessage(groupId, epoch, "commit", commit, meta.deviceId)
        } catch (e: EpochConflictException) {
            d.clearPendingCommit(gid)
            saveLocked()
            catchUpLocked(groupId)
            return false
        } catch (e: Exception) {
            d.clearPendingCommit(gid)
            saveLocked()
            throw e
        }
        d.mergePendingCommit(gid)
        saveLocked()
        return true
    }

    fun localEpoch(groupId: String): Long? {
        val d = device ?: return null
        return if (hasGroup(d, groupId)) d.groupEpoch(groupIdBytes(groupId)).toLong() else null
    }

    // ---------------------------------------------------------------------------
    // Feed (section 5)
    // ---------------------------------------------------------------------------

    /** Encrypts and sends a post (photos are encrypted and uploaded first). */
    suspend fun sendPost(groupId: String, body: String, photos: List<PhotoInput>): StoredPost = op {
        val d = dev()
        check(groupId !in meta.blockedGroups) { "group blocked" }
        check(hasGroup(d, groupId)) { "not in group" }
        val attachments = mutableListOf<AttachmentPayload>()
        for (p in photos) {
            attachments += uploadAttachment(groupId, p.full, p.width, p.height, role = null)
            attachments += uploadAttachment(groupId, p.thumb, p.thumbWidth, p.thumbHeight, role = "thumb")
        }
        val payload = PostPayload(
            id = UUID.randomUUID().toString(),
            body = body,
            attachments = attachments,
            sentAt = now().toString(),
        )
        val plaintext = E2eeJson.encodeToString(PostPayload.serializer(), payload).toByteArray(Charsets.UTF_8)
        val result = sendApplicationLocked(groupId, plaintext)
        val stored = StoredPost(groupId, result.id, userId, meta.deviceId, payload)
        feed.upsert(stored)
        meta = meta.copy(backupDirty = true)
        saveLocked()
        stored
    }

    /**
     * Encrypts and posts one application message at the current epoch,
     * catching up and retrying on `epoch_conflict` (up to 3 times).
     */
    private suspend fun sendApplicationLocked(groupId: String, plaintext: ByteArray): PostedMessage {
        val d = dev()
        check(groupId !in meta.blockedGroups) { "group blocked" }
        check(hasGroup(d, groupId)) { "not in group" }
        val gid = groupIdBytes(groupId)
        for (attempt in 0 until 3) {
            val message = d.encryptMessage(gid, plaintext)
            saveLocked()
            try {
                return server.postMessage(groupId, d.groupEpoch(gid).toLong(), "application", message, meta.deviceId)
            } catch (e: EpochConflictException) {
                catchUpLocked(groupId)
                check(hasGroup(d, groupId) && groupId !in meta.blockedGroups) { "group changed" }
            }
        }
        throw EpochConflictException()
    }

    // ---------------------------------------------------------------------------
    // Chats (section 7)
    // ---------------------------------------------------------------------------

    /** Encrypts and sends a chat message (photos are encrypted and uploaded first). */
    suspend fun sendChatMessage(groupId: String, body: String, photos: List<PhotoInput>, replyTo: String?): StoredChatMessage = op {
        val d = dev()
        check(groupId !in meta.blockedGroups) { "group blocked" }
        check(hasGroup(d, groupId)) { "not in group" }
        check(GroupKind.carriesChat(kindLocked(groupId))) { "not a chat" }
        val attachments = mutableListOf<AttachmentPayload>()
        for (p in photos) {
            attachments += uploadAttachment(groupId, p.full, p.width, p.height, role = null)
            attachments += uploadAttachment(groupId, p.thumb, p.thumbWidth, p.thumbHeight, role = "thumb")
        }
        val payload = ChatPayload(
            id = UUID.randomUUID().toString(),
            body = body,
            attachments = attachments,
            replyTo = replyTo,
            sentAt = now().toString(),
        )
        val plaintext = ChatJson.encodeToString(ChatPayload.serializer(), payload).toByteArray(Charsets.UTF_8)
        val result = sendApplicationLocked(groupId, plaintext)
        val stored = StoredChatMessage(groupId, result.id, userId, meta.deviceId, payload)
        chats.upsertMessage(stored)
        meta = meta.copy(backupDirty = true)
        saveLocked()
        stored
    }

    /** Names a group chat (an encrypted `chat_title` message; the server never sees it). */
    suspend fun sendChatTitle(groupId: String, title: String) = op {
        val clean = title.trim().take(MAX_CHAT_TITLE)
        require(clean.isNotEmpty())
        check(kindLocked(groupId) == GroupKind.CHAT) { "not a group chat" }
        val posted = sendApplicationLocked(groupId, encodeTitle(clean))
        chats.setTitle(StoredChatTitle(groupId, posted.id, clean, userId, meta.deviceId))
        meta = meta.copy(backupDirty = true)
        saveLocked()
    }

    private fun encodeTitle(title: String) =
        E2eeJson.encodeToString(ChatTitlePayload.serializer(), ChatTitlePayload(title = title)).toByteArray(Charsets.UTF_8)

    /** After leaving a chat: drops the local MLS group and its bookkeeping (the server no longer shows it). */
    suspend fun forgetGroup(groupId: String) = op {
        val d = dev()
        if (hasGroup(d, groupId)) d.deleteGroup(groupIdBytes(groupId))
        meta = meta.copy(
            lastSeen = meta.lastSeen - groupId,
            minEpoch = meta.minEpoch - groupId,
            blockedGroups = meta.blockedGroups - groupId,
            termsKeyResend = meta.termsKeyResend - groupId,
        )
        chats.forget(groupId)
        saveLocked()
    }

    // ---------------------------------------------------------------------------
    // Good-terms tracker (section 9)
    // ---------------------------------------------------------------------------

    /** Encrypts an entry with a fresh attachment key. */
    fun sealTermsEntry(entry: TermsEntryPayload): SealedTermsEntry {
        val plain = E2eeJson.encodeToString(TermsEntryPayload.serializer(), entry).toByteArray(Charsets.UTF_8)
        val encrypted = encryptAttachment(plain)
        return SealedTermsEntry(encrypted.ciphertext, b64(attachmentKeyToBytes(encrypted.key)))
    }

    /**
     * Keeps the key of one of the person's own entries: "only me" keys live
     * in the backup's `terms_keys`, so every device of the person reads them.
     */
    suspend fun rememberOwnTermsKey(entryId: String, key: String, groupId: String?) = op {
        rememberTermsKeyLocked(entryId, TermsKeyRecord(key, groupId, userId))
        saveLocked()
    }

    /** Sends an entry's key to its audience group (a `terms_key` message) and keeps it. */
    suspend fun sendTermsKey(groupId: String, entryId: String, key: String) = op {
        check(GroupKind.carriesTermsKeys(kindLocked(groupId))) { "not a tracker audience" }
        val payload = TermsKeyPayload(entryId = entryId, key = key)
        sendApplicationLocked(groupId, E2eeJson.encodeToString(TermsKeyPayload.serializer(), payload).toByteArray(Charsets.UTF_8))
        rememberTermsKeyLocked(entryId, TermsKeyRecord(key, groupId, userId))
        saveLocked()
    }

    /** A deleted entry: its keys go (also from the backup on the next upload). */
    suspend fun forgetTermsKeys(entryId: String) = op {
        meta = meta.copy(
            termsKeys = meta.termsKeys - entryId,
            pendingTermsKeyDeletions = meta.pendingTermsKeyDeletions + entryId,
            backupDirty = true,
        )
        saveLocked()
    }

    /**
     * Decrypts an entry with a key this device trusts for it: one from the
     * person's own backup, or one its author sent in the entry's audience
     * group. Returns null if no key opens it or the plaintext is not valid.
     */
    fun openTermsEntry(row: TermsEntryRow): TermsEntryPayload? {
        val records = meta.termsKeys[row.id].orEmpty()
        for (r in records.asReversed()) {
            val trusted = (r.sender == null && r.groupId == null) ||
                (r.sender == row.authorId && r.groupId == row.groupId) ||
                (row.audience == TermsAudience.SELF && row.authorId == userId && r.sender == userId)
            if (!trusted) continue
            val plain = runCatching { decryptAttachment(row.ciphertext, attachmentKeyFromBytes(unb64(r.key))) }.getOrNull() ?: continue
            val payload = runCatching {
                E2eeJson.decodeFromString(TermsEntryPayload.serializer(), String(plain, Charsets.UTF_8))
            }.getOrNull() ?: continue
            if (payload.isValidFor(row.id)) return payload
        }
        return null
    }

    /**
     * Section 9, audience changes, for this person's entries in each group:
     * where devices were removed, re-encrypts each entry with a new key and
     * sends it; where devices were added, sends the current key again; and
     * once a day, if the group's devices changed since the last full send,
     * sends all current keys again (for devices that missed one).
     */
    suspend fun resendTermsKeys() = op {
        val d = dev()
        if (d.identityPublicKey() == null) return@op
        // Daily re-send where the membership changed.
        val nowSec = now().epochSecond
        for (bytes in d.groupIds()) {
            val groupId = uuidFromBytes(bytes)
            if (!GroupKind.carriesTermsKeys(meta.groupKinds[groupId])) continue
            val members = membersFingerprint(groupId)
            val last = meta.termsKeySentAt[groupId] ?: 0L
            if (members != meta.termsKeyMembers[groupId] && nowSec - last >= DAY_SECONDS) {
                meta = meta.copy(termsKeyResend = meta.termsKeyResend + groupId)
            }
        }
        for (groupId in meta.termsRekey + meta.termsKeyResend) {
            val rekey = groupId in meta.termsRekey
            val usable = hasGroup(d, groupId) && groupId !in meta.blockedGroups && GroupKind.carriesTermsKeys(kindLocked(groupId))
            if (usable) {
                val mine = server.termsEntriesInGroup(groupId).filter { it.authorId == userId }
                for (row in mine) {
                    val current = currentOwnKeyLocked(row) ?: continue
                    val key = if (rekey) {
                        val plain = decryptAttachment(row.ciphertext, attachmentKeyFromBytes(unb64(current)))
                        val encrypted = encryptAttachment(plain)
                        val fresh = b64(attachmentKeyToBytes(encrypted.key))
                        server.updateTermsEntry(row.id, row.audience, row.groupId, encrypted.ciphertext)
                        rememberTermsKeyLocked(row.id, TermsKeyRecord(fresh, groupId, userId))
                        saveLocked()
                        fresh
                    } else {
                        current
                    }
                    val payload = TermsKeyPayload(entryId = row.id, key = key)
                    sendApplicationLocked(groupId, E2eeJson.encodeToString(TermsKeyPayload.serializer(), payload).toByteArray(Charsets.UTF_8))
                }
            }
            meta = meta.copy(
                termsRekey = meta.termsRekey - groupId,
                termsKeyResend = meta.termsKeyResend - groupId,
                termsKeyMembers = if (usable) meta.termsKeyMembers + (groupId to membersFingerprint(groupId)) else meta.termsKeyMembers,
                termsKeySentAt = if (usable) meta.termsKeySentAt + (groupId to nowSec) else meta.termsKeySentAt,
            )
            saveLocked()
        }
    }

    /** The newest own key that opens [row]'s ciphertext. */
    private fun currentOwnKeyLocked(row: TermsEntryRow): String? =
        meta.termsKeys[row.id].orEmpty().asReversed().firstOrNull { r ->
            runCatching { decryptAttachment(row.ciphertext, attachmentKeyFromBytes(unb64(r.key))) }.isSuccess
        }?.key

    private fun membersFingerprint(groupId: String): String {
        val d = dev()
        if (!hasGroup(d, groupId)) return ""
        return d.groupMembers(groupIdBytes(groupId)).map { it.deviceId }.sorted().joinToString(",")
    }

    private fun rememberTermsKeyLocked(entryId: String, record: TermsKeyRecord) {
        val old = meta.termsKeys[entryId].orEmpty().filterNot { it.key == record.key }
        meta = meta.copy(
            termsKeys = meta.termsKeys + (entryId to (old + record).takeLast(MAX_KEYS_PER_ENTRY)),
            pendingTermsKeyDeletions = meta.pendingTermsKeyDeletions - entryId,
            backupDirty = true,
        )
    }

    private suspend fun uploadAttachment(groupId: String, jpeg: ByteArray, w: Int, h: Int, role: String?): AttachmentPayload {
        val encrypted = encryptAttachment(jpeg)
        val path = "$groupId/${UUID.randomUUID()}"
        server.uploadMedia(path, encrypted.ciphertext)
        return AttachmentPayload(
            path = path,
            mime = "image/jpeg",
            w = w,
            h = h,
            key = b64(attachmentKeyToBytes(encrypted.key)),
            role = role,
        )
    }

    /** Downloads and decrypts an attachment (checks its hash first). */
    suspend fun fetchAttachment(attachment: AttachmentPayload): ByteArray {
        val key = attachmentKeyFromBytes(unb64(attachment.key))
        return decryptAttachment(server.downloadMedia(attachment.path), key)
    }

    /** Deletes a post for everyone and its files: the author, a family admin, or for an event feed an admin of a linked family. */
    suspend fun deletePost(post: StoredPost) {
        server.deleteMessage(post.messageId)
        server.deleteMedia(post.payload.attachments.map { it.path })
        op {
            feed.delete(post.groupId, listOf(post.messageId))
            recordDeletion(post.groupId, listOf(post.messageId))
            saveLocked()
        }
    }

    /** Drops local posts and chat messages whose `mls_messages` row is gone (deleted on another device). */
    suspend fun syncDeletions(groupId: String, window: Int = 200) {
        val ids = (feed.recentIds(groupId, window) + chats.recentIds(groupId, window)).distinct()
        if (ids.isEmpty()) return
        val alive = server.existingMessageIds(groupId, ids)
        val gone = ids.filter { it !in alive }
        if (gone.isEmpty()) return
        op {
            feed.delete(groupId, gone)
            chats.deleteMessages(groupId, gone)
            recordDeletion(groupId, gone)
            saveLocked()
        }
    }

    /** A post or chat message deleted elsewhere, reported by realtime. */
    suspend fun onMessageDeleted(groupId: String, messageId: Long) = op {
        feed.delete(groupId, listOf(messageId))
        chats.deleteMessages(groupId, listOf(messageId))
        recordDeletion(groupId, listOf(messageId))
        saveLocked()
    }

    private fun recordDeletion(groupId: String, ids: List<Long>) {
        meta = meta.copy(backupDirty = true, pendingDeletions = meta.pendingDeletions + ids)
    }

    // ---------------------------------------------------------------------------
    // Backup of the history
    // ---------------------------------------------------------------------------

    /**
     * Merges local posts, chat messages and tracker keys into the encrypted
     * backup and uploads a new version, if anything changed (section 1a).
     * The merge works on the JSON itself, so top-level keys and entries this
     * app does not use (another app's data, newer fields) are kept.
     */
    suspend fun updateBackup(force: Boolean = false) = op {
        val d = dev()
        val backupKey = meta.backupKey?.let(::unb64) ?: return@op
        if (d.identityPublicKey() == null || (!meta.backupDirty && !force)) return@op
        val localPosts = feed.all().map {
            it.messageId to E2eeJson.encodeToJsonElement(
                BackupPost.serializer(),
                BackupPost(it.groupId, it.messageId, it.senderUser, it.senderDevice, it.payload),
            )
        }
        val localChats = chats.allMessages().map {
            val message = ChatJson.encodeToJsonElement(ChatPayload.serializer(), it.payload).jsonObject
            it.messageId to E2eeJson.encodeToJsonElement(
                BackupChat.serializer(),
                BackupChat(it.messageId, it.groupId, it.senderUser, it.senderDevice, message),
            )
        } + chats.allTitles().map {
            val message = E2eeJson.encodeToJsonElement(ChatTitlePayload.serializer(), ChatTitlePayload(title = it.title)).jsonObject
            it.messageId to E2eeJson.encodeToJsonElement(
                BackupChat.serializer(),
                BackupChat(it.messageId, it.groupId, it.senderUser, it.senderDevice, message),
            )
        }
        val localKeys = meta.termsKeys.mapNotNull { (id, list) -> list.lastOrNull()?.let { id to it.key } }.toMap()
        repeat(3) {
            val row = server.backup()
            val oldBytes = row?.let { runCatching { openBackup(backupKey, it.blob).history }.getOrNull() }
            val merged = mergeHistory(
                previous = oldBytes,
                posts = localPosts,
                chats = localChats,
                termsKeys = localKeys,
                pendingDeletions = meta.pendingDeletions,
                removedTermsKeys = meta.pendingTermsKeyDeletions.toSet(),
            ) ?: return@op // a history version this app does not know: leave it alone
            val blob = d.sealBackup(backupKey, merged)
            try {
                server.putBackup((row?.version ?: 0) + 1, blob)
                meta = meta.copy(backupDirty = false, pendingDeletions = emptyList(), pendingTermsKeyDeletions = emptyList())
                saveLocked()
                return@op
            } catch (e: VersionRollbackException) {
                // Another device wrote a backup meanwhile: merge again.
            }
        }
    }

    private suspend fun importHistory(history: ByteArray) {
        val h = parseHistory(history) ?: return
        val deleted = longList(h["deleted"]).toSet()
        for (entry in h["posts"].asArray()) {
            val p = runCatching { E2eeJson.decodeFromJsonElement(BackupPost.serializer(), entry) }.getOrNull() ?: continue
            if (p.messageId in deleted) continue
            feed.upsert(StoredPost(p.groupId, p.messageId, p.senderUser, p.senderDevice, p.post))
        }
        val newestRestored = HashMap<String, Long>()
        for (entry in h["chats"].asArray()) {
            val c = runCatching { E2eeJson.decodeFromJsonElement(BackupChat.serializer(), entry) }.getOrNull() ?: continue
            if (c.messageId in deleted) continue
            val type = (c.message["type"] as? JsonPrimitive)?.contentOrNull
            when (type) {
                "chat" -> {
                    val payload = runCatching { E2eeJson.decodeFromJsonElement(ChatPayload.serializer(), c.message) }.getOrNull() ?: continue
                    if (!payload.isValidFor(c.groupId)) continue
                    chats.upsertMessage(StoredChatMessage(c.groupId, c.messageId, c.senderUser, c.senderDevice, payload))
                    newestRestored.merge(c.groupId, c.messageId, ::maxOf)
                }
                "chat_title" -> {
                    val payload = runCatching { E2eeJson.decodeFromJsonElement(ChatTitlePayload.serializer(), c.message) }.getOrNull() ?: continue
                    val title = payload.title.trim()
                    if (title.isEmpty() || title.length > MAX_CHAT_TITLE) continue
                    chats.setTitle(StoredChatTitle(c.groupId, c.messageId, title, c.senderUser, c.senderDevice))
                }
            }
        }
        // History from before this phone existed was already read on the person's other devices.
        for ((groupId, messageId) in newestRestored) chats.markRead(groupId, messageId)
        // Keys from the person's own backup were checked by the device that kept them.
        val keys = h["terms_keys"] as? JsonObject ?: JsonObject(emptyMap())
        for ((entryId, value) in keys) {
            val key = (value as? JsonPrimitive)?.takeIf { it.isString }?.content ?: continue
            if (meta.termsKeys[entryId].orEmpty().none { it.key == key }) {
                meta = meta.copy(termsKeys = meta.termsKeys + (entryId to (meta.termsKeys[entryId].orEmpty() + TermsKeyRecord(key)).takeLast(MAX_KEYS_PER_ENTRY)))
            }
        }
        saveLocked()
    }

    private fun encodeHistory(h: BackupHistory) = E2eeJson.encodeToString(BackupHistory.serializer(), h).toByteArray(Charsets.UTF_8)

    // ---------------------------------------------------------------------------
    // Device lists
    // ---------------------------------------------------------------------------

    /** Verified device lists of [people]; people without a list that verifies are absent. */
    private suspend fun verifiedLists(people: Set<String>): Map<String, DeviceList> {
        if (people.isEmpty()) return emptyMap()
        val rows = server.deviceLists(people)
        return rows.mapNotNull { (u, row) -> verifyList(row)?.let { u to it } }.toMap()
    }

    /**
     * Verifies a signed list with the person's pinned identity key (or, the
     * first time, the key the list carries, which is then pinned). Rejects a
     * different identity key, a list for another person and a version older
     * than the newest accepted.
     */
    private fun verifyList(row: SignedListRow): DeviceList? {
        val published = DeviceListCodec.decode(row.signedList) ?: return null
        val embedded = published.identityKey
        val own = if (row.userId == userId) device?.identityPublicKey() else null
        val pinned = own ?: meta.identityPins[row.userId]?.let(::unb64)
        if (pinned != null && embedded != null && !pinned.contentEquals(embedded)) return null
        val key = pinned ?: embedded ?: return null
        val list = try {
            verifyDeviceList(published.signedList, key, null)
        } catch (e: CryptoException) {
            return null
        }
        if (list.userId != row.userId) return null
        val newest = meta.listVersions[row.userId]
        if (newest != null && list.version.toLong() < newest) return null
        if (pinned == null || newest == null || list.version.toLong() > newest) {
            pin(row.userId, key, list.version.toLong())
        }
        return list
    }

    private fun pin(user: String, key: ByteArray, version: Long) {
        meta = meta.copy(
            identityPins = meta.identityPins + (user to b64(key)),
            listVersions = meta.listVersions + (user to maxOf(version, meta.listVersions[user] ?: 0L)),
        )
    }

    private fun authorizes(list: DeviceList, deviceId: String, key: ByteArray): Boolean =
        list.devices.any { it.deviceId == deviceId && it.mlsSignaturePublicKey.contentEquals(key) }

    /** Signs [list] and wraps it with the identity public key for `device_lists`. */
    private fun publishable(d: CryptoDevice, list: DeviceList): ByteArray =
        DeviceListCodec.encode(d.identityPublicKey()!!, d.signDeviceList(list))

    private fun ownEntry(d: CryptoDevice) =
        DeviceEntry(meta.deviceId, d.signaturePublicKey(), now().epochSecond.toULong())

    // ---------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------

    private fun dev(): CryptoDevice = checkNotNull(device) { "device not open" }

    /**
     * Runs [block] under the lock. If it fails, the in-memory device and
     * bookkeeping go back to the last saved state, so a half-processed
     * message (for example a commit whose device check could not reach the
     * server) is processed again, with all its checks, next time.
     */
    private suspend fun <T> op(block: suspend () -> T): T = lock.withLock {
        try {
            block()
        } catch (e: Throwable) {
            rollbackLocked()
            throw e
        }
    }

    private fun rollbackLocked() {
        val key = store.stateKey()
        val sealedState = store.read(STATE_FILE) ?: return
        val sealedMeta = store.read(META_FILE) ?: return
        val restored = runCatching { CryptoDevice.fromSealedState(sealedState, key) }.getOrNull() ?: return
        val restoredMeta = runCatching {
            E2eeJson.decodeFromString(EngineMeta.serializer(), String(MetaSeal.open(key, sealedMeta)))
        }.getOrNull() ?: return
        device?.destroy()
        device = restored
        meta = restoredMeta
    }

    private fun hasGroup(d: CryptoDevice, groupId: String): Boolean {
        val gid = groupIdBytes(groupId)
        return d.groupIds().any { it.contentEquals(gid) }
    }

    /** Saves the sealed crypto state and the sealed bookkeeping. */
    private fun saveLocked() {
        val key = store.stateKey()
        store.write(STATE_FILE, dev().exportSealedState(key))
        val json = E2eeJson.encodeToString(EngineMeta.serializer(), meta).toByteArray(Charsets.UTF_8)
        store.write(META_FILE, MetaSeal.seal(key, json))
    }

    /** Closes the native device (sign-out). Local state stays on disk. */
    suspend fun close() = op {
        device?.destroy()
        device = null
    }

    companion object {
        const val STATE_FILE = "device.state"
        const val META_FILE = "device.meta"
        const val KEY_PACKAGE_TARGET = 20
        const val KEY_PACKAGE_LOW_WATER = 10
        private const val PAGE = 100
        private const val MAX_KEYS_PER_ENTRY = 4
        private const val DAY_SECONDS = 86_400L

        /** A group's MLS id: the `mls_groups` UUID as 16 bytes. */
        fun groupIdBytes(groupId: String): ByteArray {
            val u = UUID.fromString(groupId)
            return ByteBuffer.allocate(16).putLong(u.mostSignificantBits).putLong(u.leastSignificantBits).array()
        }

        fun uuidFromBytes(bytes: ByteArray): String {
            val b = ByteBuffer.wrap(bytes)
            return UUID(b.long, b.long).toString()
        }

        private fun b64(bytes: ByteArray): String = Base64.getEncoder().encodeToString(bytes)
        private fun unb64(text: String): ByteArray = Base64.getDecoder().decode(text)
    }
}
