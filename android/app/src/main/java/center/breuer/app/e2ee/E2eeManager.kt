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
import kotlinx.coroutines.flow.MutableStateFlow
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
    private val server = SupabaseE2eeServer(client)
    private val database = FeedDatabase.open(context, userId)
    private val engine = E2eeEngine(
        server = server,
        store = AndroidDeviceStore(context, userId),
        feed = RoomFeedStore(database.posts()),
        platform = "android",
        deviceLabel = deviceLabel(),
    )

    private val _status = MutableStateFlow(DeviceStatus.LOADING)
    val status: StateFlow<DeviceStatus> = _status.asStateFlow()

    /** Family id to its group on this device. */
    private val _groups = MutableStateFlow<Map<String, FamilyGroupState>>(emptyMap())
    val groups: StateFlow<Map<String, FamilyGroupState>> = _groups.asStateFlow()

    private var syncJob: Job? = null
    private val channels = mutableListOf<RealtimeChannel>()
    private val lastReconcile = HashMap<String, Long>()
    private val reconcileLock = Mutex()
    private val subscribeLock = Mutex()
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
        subscribe()
        while (scope.isActive) {
            for (state in _groups.value.values) syncGroup(state.groupId)
            reconcileAll(force = false)
            runCatching { engine.topUpKeyPackages() }.onFailure(::rethrowCancel)
            runCatching { engine.updateBackup() }.onFailure(::rethrowCancel)
            delay(SYNC_INTERVAL_MS)
            refreshGroups()
        }
    }

    /** Loads the person's family groups and founds or joins them (section 2). */
    private suspend fun refreshGroups() {
        val rows = runCatching { engine.familyGroups() }.onFailure(::rethrowCancel).getOrNull() ?: return
        val known = _groups.value
        for (row in rows) {
            val familyId = row.familyId ?: continue
            val status = runCatching { engine.ensureGroup(row.id) }.onFailure(::rethrowCancel)
                .getOrDefault(engine.groupStatus(row.id))
            _groups.update { it + (familyId to FamilyGroupState(row.id, status)) }
        }
        if (rows.any { r -> known.values.none { it.groupId == r.id } }) subscribe()
    }

    private fun publishStatus(groupId: String) {
        _groups.update { map ->
            map.mapValues { (_, v) -> if (v.groupId == groupId) v.copy(status = engine.groupStatus(groupId)) else v }
        }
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
        for (state in _groups.value.values) {
            val gid = state.groupId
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

    /** Realtime: new messages per group, welcomes for this device, deletions. */
    private suspend fun subscribe() = subscribeLock.withLock {
        channels.forEach { ch -> runCatching { client.realtime.removeChannel(ch) } }
        channels.clear()
        runCatching {
            for (state in _groups.value.values) {
                val gid = state.groupId
                val ch = client.channel("mls-$gid-${Random.nextInt()}")
                val inserts = ch.postgresChangeFlow<PostgresAction.Insert>(schema = "public") {
                    table = "mls_messages"
                    filter("group_id", FilterOperator.EQ, gid)
                }
                scope.launch {
                    inserts.catch { }.collect {
                        syncGroup(gid)
                        reconcileSoon()
                    }
                }
                ch.subscribe()
                channels += ch
            }
            val welcomes = client.channel("welcomes-${engine.deviceId}-${Random.nextInt()}")
            val welcomeFlow = welcomes.postgresChangeFlow<PostgresAction.Insert>(schema = "public") {
                table = "mls_welcomes"
                filter("recipient_device", FilterOperator.EQ, engine.deviceId)
            }
            val deletes = welcomes.postgresChangeFlow<PostgresAction.Delete>(schema = "public") {
                table = "mls_messages"
            }
            scope.launch {
                welcomeFlow.catch { }.collect {
                    runCatching { engine.processWelcomes() }.onFailure(::rethrowCancel)
                    refreshGroups()
                    for (s in _groups.value.values) syncGroup(s.groupId)
                }
            }
            scope.launch {
                deletes.catch { }.collect { action ->
                    val id = action.oldRecord["id"]?.jsonPrimitive?.longOrNull ?: return@collect
                    for (s in _groups.value.values) {
                        runCatching { engine.onMessageDeleted(s.groupId, id) }.onFailure(::rethrowCancel)
                    }
                }
            }
            welcomes.subscribe()
            channels += welcomes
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

    private fun rethrowCancel(e: Throwable) {
        if (e is CancellationException) throw e
    }

    companion object {
        private const val SYNC_INTERVAL_MS = 60_000L
        private const val RECONCILE_INTERVAL_MS = 60_000L
        private const val RECONCILE_JITTER_MS = 20_000L
        private const val NUDGE_DELAY_MS = 15_000L

        private fun deviceLabel(): String {
            val maker = Build.MANUFACTURER.orEmpty().replaceFirstChar { it.uppercase() }
            val model = Build.MODEL.orEmpty()
            val label = if (model.startsWith(maker, ignoreCase = true)) model else "$maker $model"
            return label.trim().take(80).ifEmpty { "Android" }
        }
    }
}
