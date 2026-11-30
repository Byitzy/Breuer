package center.breuer.app.e2ee

import android.content.Context
import android.os.Build
import center.breuer.app.util.parseTimestamp
import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.realtime.PostgresAction
import io.github.jan.supabase.realtime.RealtimeChannel
import io.github.jan.supabase.realtime.channel
import io.github.jan.supabase.realtime.postgresChangeFlow
import io.github.jan.supabase.realtime.realtime
import io.github.jan.supabase.postgrest.query.filter.FilterOperator
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.io.File
import java.security.MessageDigest
import java.time.Instant
import kotlin.random.Random

/** Device setup as the UI sees it. */
enum class DeviceStatus { LOADING, NEEDS_FIRST_DEVICE, NEEDS_APPROVAL, TRUSTED, FAILED }

/** A family's encrypted feed group on this device. */
data class FamilyGroupState(val groupId: String, val status: GroupStatus)

/** Any group of the person (family, chat, event feed or chat, circle, pair) and its state on this device. */
data class GroupInfo(val row: GroupRow, val status: GroupStatus)

/**
 * The encryption service for the signed-in person: device setup, the sync
 * loop (realtime plus catch-up), membership reconciliation, the encrypted
 * feed and its photos. One instance per signed-in user, owned by the app
 * container. Runs on a background scope; never logs secrets or content.
 */
class E2eeManager(
    private val context: Context,
    private val client: SupabaseClient,
    val userId: String,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    /** The server API (tables and RPCs); for screens that call it directly. */
    val server: E2eeServer = SupabaseE2eeServer(client)
    private val database = FeedDatabase.open(context, userId)
    private val chatDatabase = ChatDatabase.open(context, userId)
    private val chatStore = RoomChatStore(chatDatabase.chats())
    private val engine = E2eeEngine(
        server = server,
        store = AndroidDeviceStore(context, userId),
        feed = RoomFeedStore(database.posts()),
        chats = chatStore,
        platform = "android",
        deviceLabel = deviceLabel(),
    )
    private val chatService = ChatService(engine, server)
    private val termsService = TermsService(engine, server)

    private val _status = MutableStateFlow(DeviceStatus.LOADING)
    val status: StateFlow<DeviceStatus> = _status.asStateFlow()

    /** Family id to its group on this device. */
    private val _groups = MutableStateFlow<Map<String, FamilyGroupState>>(emptyMap())
    val groups: StateFlow<Map<String, FamilyGroupState>> = _groups.asStateFlow()

    /** Group id to every group of the person, with its state on this device. */
    private val _allGroups = MutableStateFlow<Map<String, GroupInfo>>(emptyMap())
    val allGroups: StateFlow<Map<String, GroupInfo>> = _allGroups.asStateFlow()

    /**
     * Ticks when the person's groups, chats or joint events change (a chat or
     * event added or left, someone joining or leaving, a schedule edit), so
     * lists and screens reload.
     */
    private val _changes = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    val changes: SharedFlow<Unit> = _changes.asSharedFlow()

    private var syncJob: Job? = null
    private val channels = mutableListOf<RealtimeChannel>()
    private val lastReconcile = HashMap<String, Long>()
    private val reconcileLock = Mutex()
    private val subscribeLock = Mutex()
    private val refreshLock = Mutex()
    @Volatile private var subscribed = false
    private val mediaDir = File(context.cacheDir, "e2ee-media/$userId")

    val thisDeviceId: String get() = engine.deviceId

    /** Opens (or registers) this device. Safe to call again after a failure. */
    fun start() {
        if (_status.value == DeviceStatus.TRUSTED && syncJob?.isActive == true) return
        _status.value = DeviceStatus.LOADING
        scope.launch {
            try {
                when (engine.open()) {
                    SetupState.NEEDS_FIRST_DEVICE -> _status.value = DeviceStatus.NEEDS_FIRST_DEVICE
                    SetupState.NEEDS_APPROVAL -> _status.value = DeviceStatus.NEEDS_APPROVAL
                    SetupState.TRUSTED -> onTrusted()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                _status.value = DeviceStatus.FAILED
            }
        }
    }

    /** Sign-out: stops syncing and closes the device (its state stays on disk). */
    fun stop() {
        scope.cancel()
        CoroutineScope(Dispatchers.IO).launch {
            subscribeLock.withLock {
                channels.forEach { ch -> runCatching { client.realtime.removeChannel(ch) } }
                channels.clear()
            }
            runCatching { engine.close() }
            database.close()
            chatDatabase.close()
        }
    }

    private fun onTrusted() {
        _status.value = DeviceStatus.TRUSTED
        syncJob?.cancel()
        syncJob = scope.launch { syncLoop() }
    }

    // ---------------------------------------------------------------------------
    // Setup (called from the setup screens; they run on the caller's scope)
    // ---------------------------------------------------------------------------

    /** First device: returns the recovery code to show once. */
    suspend fun createIdentity(): String = withContext(Dispatchers.IO) {
        engine.createIdentity()
    }

    /** After the person confirmed they wrote the recovery code down. */
    fun finishFirstDevice() = onTrusted()

    suspend fun restore(code: String) = withContext(Dispatchers.IO) {
        engine.restoreWithRecoveryCode(code)
        onTrusted()
    }

    suspend fun startLink(): LinkSession = withContext(Dispatchers.IO) { engine.startLink() }

    suspend fun pollLink(session: LinkSession): String? = withContext(Dispatchers.IO) { engine.pollLink(session) }

    suspend fun confirmLink(session: LinkSession) = withContext(Dispatchers.IO) {
        engine.confirmLink(session)
        onTrusted()
    }

    suspend fun cancelLink(session: LinkSession) = withContext(Dispatchers.IO) { engine.cancelLink(session) }

    suspend fun approveLink(qrText: String): LinkApprovalInfo = withContext(Dispatchers.IO) { engine.approveLink(qrText) }

    suspend fun rejectLink(requestId: String) = withContext(Dispatchers.IO) { engine.rejectLink(requestId) }

    suspend fun ownDevices(): List<OwnDevice> = withContext(Dispatchers.IO) { engine.ownDevices() }

    suspend fun removeDevice(deviceId: String) = withContext(Dispatchers.IO) {
        engine.removeDevice(deviceId)
        // Take the device out of every group now rather than at the next timer.
        scope.launch { reconcileAll(force = true) }
    }

    // ---------------------------------------------------------------------------
    // Sync
    // ---------------------------------------------------------------------------

    private suspend fun syncLoop() {
        runCatching { engine.topUpKeyPackages() }.onFailure(::rethrowCancel)
        refreshGroups()
        if (!subscribed) subscribe()
        while (scope.isActive) {
            for (id in _allGroups.value.keys) syncGroup(id)
            reconcileAll(force = false)
            runCatching { engine.resendTermsKeys() }.onFailure(::rethrowCancel)
            runCatching { engine.topUpKeyPackages() }.onFailure(::rethrowCancel)
            runCatching { engine.updateBackup() }.onFailure(::rethrowCancel)
            delay(SYNC_INTERVAL_MS)
            refreshGroups()
        }
    }

    /** Loads all the person's groups and founds or joins them (section 2). */
    private suspend fun refreshGroups(): Unit = refreshLock.withLock {
        val rows = runCatching { engine.groups() }.onFailure(::rethrowCancel).getOrNull() ?: return@withLock
        val before = _allGroups.value.keys
        val infos = LinkedHashMap<String, GroupInfo>()
        for (row in rows) {
            val status = runCatching { engine.ensureGroup(row.id) }.onFailure(::rethrowCancel)
                .getOrDefault(engine.groupStatus(row.id))
            infos[row.id] = GroupInfo(row, status)
        }
        _allGroups.value = infos
        _groups.value = rows.filter { it.kind == GroupKind.FAMILY && it.familyId != null }
            .associate { it.familyId!! to FamilyGroupState(it.id, infos.getValue(it.id).status) }
        if (infos.keys != before) {
            _changes.tryEmit(Unit)
            if (!subscribed) subscribe()
        }
    }

    private fun publishStatus(groupId: String) {
        val status = engine.groupStatus(groupId)
        _groups.update { map ->
            map.mapValues { (_, v) -> if (v.groupId == groupId) v.copy(status = status) else v }
        }
        _allGroups.update { map -> map[groupId]?.let { map + (groupId to it.copy(status = status)) } ?: map }
    }

    /** Catches up one group and drops posts deleted elsewhere. */
    private suspend fun syncGroup(groupId: String) {
        runCatching {
            engine.processWelcomes()
            engine.catchUp(groupId)
            engine.syncDeletions(groupId)
        }.onFailure(::rethrowCancel)
        publishStatus(groupId)
    }

    /** Section 3: at most once a minute per group, after a random 0 to 20 s wait. */
    private suspend fun reconcileAll(force: Boolean) {
        for (gid in _allGroups.value.keys) {
            val now = System.currentTimeMillis()
            val last = reconcileLock.withLock { lastReconcile[gid] ?: 0L }
            if (!force && now - last < RECONCILE_INTERVAL_MS) continue
            val epoch = engine.localEpoch(gid) ?: continue
            if (!force) delay(Random.nextLong(0, RECONCILE_JITTER_MS))
            runCatching { engine.reconcile(gid, expectedEpoch = if (force) null else epoch) }.onFailure(::rethrowCancel)
            reconcileLock.withLock { lastReconcile[gid] = System.currentTimeMillis() }
            publishStatus(gid)
        }
    }

    /**
     * Realtime: new messages in any of the person's groups (row-level
     * security limits what arrives), deletions, welcomes for this device,
     * group membership changes (someone joined or left a family, chat, event
     * or circle), and changes to chats, chat members, joint events, their
     * members and their schedules, so lists refresh by themselves.
     */
    private suspend fun subscribe(): Unit = subscribeLock.withLock {
        channels.forEach { ch -> runCatching { client.realtime.removeChannel(ch) } }
        channels.clear()
        runCatching {
            val ch = client.channel("e2ee-${engine.deviceId}-${Random.nextInt()}")
            val inserts = ch.postgresChangeFlow<PostgresAction.Insert>(schema = "public") { table = "mls_messages" }
            val deletes = ch.postgresChangeFlow<PostgresAction.Delete>(schema = "public") { table = "mls_messages" }
            val welcomeFlow = ch.postgresChangeFlow<PostgresAction.Insert>(schema = "public") {
                table = "mls_welcomes"
                filter("recipient_device", FilterOperator.EQ, engine.deviceId)
            }
            val membership = ch.postgresChangeFlow<PostgresAction>(schema = "public") { table = "group_members" }
            // Chats and joint events: the rows the person may see (row-level security).
            val listTables = LIST_TABLES.map { t -> ch.postgresChangeFlow<PostgresAction>(schema = "public") { table = t } }
            val schedule = ch.postgresChangeFlow<PostgresAction>(schema = "public") { table = "joint_event_schedule" }
            scope.launch {
                inserts.catch { }.collect { action ->
                    val gid = action.record["group_id"]?.jsonPrimitive?.contentOrNull ?: return@collect
                    if (gid in _allGroups.value) {
                        syncGroup(gid)
                        reconcileSoon()
                    } else {
                        refreshGroups()
                    }
                }
            }
            scope.launch {
                deletes.catch { }.collect { action ->
                    val id = action.oldRecord["id"]?.jsonPrimitive?.longOrNull ?: return@collect
                    for (gid in _allGroups.value.keys) {
                        runCatching { engine.onMessageDeleted(gid, id) }.onFailure(::rethrowCancel)
                    }
                }
            }
            scope.launch {
                welcomeFlow.catch { }.collect {
                    runCatching { engine.processWelcomes() }.onFailure(::rethrowCancel)
                    refreshGroups()
                    for (gid in _allGroups.value.keys) syncGroup(gid)
                }
            }
            scope.launch {
                membership.catch { }.collect {
                    refreshGroups()
                    _changes.tryEmit(Unit)
                    // Section 3: reconcile after every change, after a random wait.
                    delay(Random.nextLong(0, RECONCILE_JITTER_MS))
                    reconcileAll(force = true)
                    runCatching { engine.resendTermsKeys() }.onFailure(::rethrowCancel)
                }
            }
            for (flow in listTables) {
                scope.launch {
                    flow.catch { }.collect {
                        refreshGroups()
                        _changes.tryEmit(Unit)
                    }
                }
            }
            scope.launch {
                // Schedule edits change no group: only the screens reload.
                schedule.catch { }.collect { _changes.tryEmit(Unit) }
            }
            ch.subscribe()
            channels += ch
            subscribed = true
        }.onFailure(::rethrowCancel)
        // Without realtime the timer and pull-to-refresh still sync.
    }

    /** After approving a new device: add it to the groups once it has published its list. */
    fun nudgeReconcile() {
        scope.launch {
            delay(NUDGE_DELAY_MS)
            reconcileAll(force = true)
        }
    }

    private fun reconcileSoon() {
        scope.launch { reconcileAll(force = false) }
    }

    // ---------------------------------------------------------------------------
    // Feed
    // ---------------------------------------------------------------------------

    /** The group of [familyId], loading the person's groups if needed. */
    suspend fun openFamily(familyId: String): FamilyGroupState? = withContext(Dispatchers.IO) {
        if (_groups.value[familyId] == null && _status.value == DeviceStatus.TRUSTED) refreshGroups()
        _groups.value[familyId]
    }

    /** Pull-to-refresh: found/join, catch up, reconcile. */
    suspend fun refresh(familyId: String) = withContext(Dispatchers.IO) {
        refreshGroups()
        val gid = _groups.value[familyId]?.groupId ?: return@withContext
        syncGroup(gid)
        reconcileAll(force = false)
    }

    /** Newest first. */
    fun posts(groupId: String, limit: Int): Flow<List<StoredPost>> =
        database.posts().observe(groupId, limit).map { list -> list.map { it.toStored() } }

    fun postCount(groupId: String): Flow<Int> = database.posts().count(groupId)

    suspend fun sendPost(groupId: String, body: String, photos: List<PhotoInput>) = withContext(Dispatchers.IO) {
        engine.sendPost(groupId, body, photos)
        scope.launch { runCatching { engine.updateBackup() }.onFailure(::rethrowCancel) }
    }

    suspend fun deletePost(post: StoredPost) = withContext(Dispatchers.IO) {
        engine.deletePost(post)
        post.payload.attachments.forEach { mediaFile(it).delete() }
    }

    /** A decrypted attachment as a file in the app's private cache. */
    suspend fun attachmentFile(attachment: AttachmentPayload): File = withContext(Dispatchers.IO) {
        val file = mediaFile(attachment)
        if (!file.exists()) {
            val bytes = engine.fetchAttachment(attachment)
            mediaDir.mkdirs()
            val tmp = File(mediaDir, file.name + ".tmp")
            tmp.writeBytes(bytes)
            tmp.renameTo(file)
        }
        file
    }

    private fun mediaFile(attachment: AttachmentPayload): File {
        val digest = MessageDigest.getInstance("SHA-256").digest(attachment.path.toByteArray())
        return File(mediaDir, digest.joinToString("") { "%02x".format(it) })
    }

    /** When the post says it was sent (falls back to now for an unreadable time). */
    fun sentAt(post: StoredPost): Instant = runCatching { parseTimestamp(post.payload.sentAt) }.getOrElse { Instant.now() }

    // ---------------------------------------------------------------------------
    // Any group (event feeds, chats)
    // ---------------------------------------------------------------------------

    /** Reloads the person's groups now (after creating or joining a chat or event). */
    suspend fun refreshAll() = withContext(Dispatchers.IO) { refreshGroups() }

    /** Found or join one group, catch it up and reconcile it now. */
    suspend fun openGroup(groupId: String): GroupStatus = withContext(Dispatchers.IO) {
        if (groupId !in _allGroups.value) refreshGroups()
        runCatching { engine.ensureGroup(groupId) }.onFailure(::rethrowCancel)
        syncGroup(groupId)
        runCatching { engine.reconcileDetailed(groupId) }.onFailure(::rethrowCancel)
        publishStatus(groupId)
        engine.groupStatus(groupId)
    }

    fun groupStatus(groupId: String): GroupStatus = engine.groupStatus(groupId)

    // ---------------------------------------------------------------------------
    // Chats (section 7)
    // ---------------------------------------------------------------------------

    suspend fun chats(): List<ChatRow> = withContext(Dispatchers.IO) { server.chats() }

    suspend fun createChat(memberIds: List<String>, isDirect: Boolean, title: String?): ChatCreated = withContext(Dispatchers.IO) {
        val created = chatService.createChat(memberIds, isDirect, title)
        refreshGroups()
        created
    }

    suspend fun renameChat(groupId: String, title: String) = withContext(Dispatchers.IO) { chatService.rename(groupId, title) }

    suspend fun addChatMember(chatId: String, groupId: String, userId: String) = withContext(Dispatchers.IO) {
        chatService.addMember(chatId, groupId, userId)
    }

    suspend fun leaveChat(chatId: String, groupId: String) = withContext(Dispatchers.IO) {
        chatService.leave(chatId, groupId)
        refreshGroups()
    }

    suspend fun sendChatMessage(groupId: String, body: String, photos: List<PhotoInput>, replyTo: String?) = withContext(Dispatchers.IO) {
        engine.sendChatMessage(groupId, body, photos, replyTo)
    }

    /** Newest first. */
    fun chatMessages(groupId: String, limit: Int): Flow<List<StoredChatMessage>> =
        chatDatabase.chats().observe(groupId, limit).map { list -> list.map { it.toStored() } }

    /** The newest message of every chat (group id to message). */
    fun lastChatMessages(): Flow<Map<String, StoredChatMessage>> =
        chatDatabase.chats().observeLast().map { list -> list.associate { it.groupId to it.toStored() } }

    fun chatTitles(): Flow<Map<String, String>> =
        chatDatabase.chats().observeTitles().map { list -> list.associate { it.groupId to it.title } }

    fun unreadCounts(): Flow<Map<String, Int>> =
        chatDatabase.chats().observeUnread(userId).map { list -> list.associate { it.groupId to it.unread } }

    suspend fun markChatRead(groupId: String, messageId: Long) = withContext(Dispatchers.IO) {
        chatStore.markRead(groupId, messageId)
    }

    fun sentAt(message: StoredChatMessage): Instant = runCatching { parseTimestamp(message.payload.sentAt) }.getOrElse { Instant.now() }

    // ---------------------------------------------------------------------------
    // Good-terms tracker (section 9)
    // ---------------------------------------------------------------------------

    suspend fun termsEnabled(familyId: String): Boolean = withContext(Dispatchers.IO) { termsService.enabled(familyId) }

    suspend fun setTermsEnabled(familyId: String, enabled: Boolean) = withContext(Dispatchers.IO) {
        termsService.setEnabled(familyId, enabled)
    }

    /** Catches up the groups entry keys arrive in, then reads the entries. */
    suspend fun termsEntries(familyId: String): TermsService.Entries = withContext(Dispatchers.IO) {
        refreshGroups()
        for (info in _allGroups.value.values) {
            if (GroupKind.carriesTermsKeys(info.row.kind) && info.row.familyId == familyId) syncGroup(info.row.id)
        }
        termsService.entries(familyId)
    }

    suspend fun saveTermsEntry(
        familyId: String,
        existing: TermsEntry?,
        subjectUser: String,
        status: String,
        note: String,
        since: java.time.LocalDate,
        audience: String,
    ) = withContext(Dispatchers.IO) {
        termsService.save(familyId, existing, subjectUser, status, note, since, audience)
        refreshGroups()
    }

    suspend fun deleteTermsEntry(familyId: String, entry: TermsEntry) = withContext(Dispatchers.IO) {
        termsService.delete(familyId, entry)
    }

    private fun rethrowCancel(e: Throwable) {
        if (e is CancellationException) throw e
    }

    companion object {
        private const val SYNC_INTERVAL_MS = 60_000L
        private const val RECONCILE_INTERVAL_MS = 60_000L
        private const val RECONCILE_JITTER_MS = 20_000L
        private const val NUDGE_DELAY_MS = 15_000L

        /** Published for realtime by supabase/migrations/20261130000005_realtime_chats_and_events.sql. */
        private val LIST_TABLES = listOf("chats", "chat_members", "joint_events", "joint_event_members")

        private fun deviceLabel(): String {
            val maker = Build.MANUFACTURER.orEmpty().replaceFirstChar { it.uppercase() }
            val model = Build.MODEL.orEmpty()
            val label = if (model.startsWith(maker, ignoreCase = true)) model else "$maker $model"
            return label.trim().take(80).ifEmpty { "Android" }
        }
    }
}
