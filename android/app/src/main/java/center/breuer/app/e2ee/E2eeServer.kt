package center.breuer.app.e2ee

/**
 * The server side of the encryption protocol (docs/CLIENT-PROTOCOL.md), as
 * the tables and RPCs of supabase/migrations/20261129000002_encryption.sql.
 * The server only stores and orders bytes it cannot read.
 *
 * [SupabaseE2eeServer] is the real implementation; the unit tests use an
 * in-memory fake with the same rules.
 */
interface E2eeServer {
    /** The signed-in user. */
    fun currentUserId(): String

    // ---- Devices and device lists ------------------------------------------

    /** Inserts a `devices` row with the given id (the id inside the device's MLS credential). */
    suspend fun registerDevice(id: String, platform: String, label: String?, signatureKey: ByteArray)

    /** `devices` rows of these people (only rows the caller may read). */
    suspend fun devices(userIds: Collection<String>): List<DeviceRow>

    suspend fun revokeDevice(deviceId: String)

    /** Latest signed device list of each person who has one. */
    suspend fun deviceLists(userIds: Collection<String>): Map<String, SignedListRow>

    /** `publish_device_list`; throws [VersionRollbackException] if not newer. */
    suspend fun publishDeviceList(version: Long, signedList: ByteArray)

    // ---- Backups ------------------------------------------------------------

    suspend fun backup(): BackupRow?

    /** `put_backup`; throws [VersionRollbackException] if not newer. */
    suspend fun putBackup(version: Long, blob: ByteArray)

    // ---- Key packages ---------------------------------------------------------

    /** Number of this device's one-time packages and whether it has a last-resort package. */
    suspend fun keyPackageStock(deviceId: String): KeyPackageStock

    suspend fun uploadKeyPackages(deviceId: String, packages: List<ByteArray>, lastResort: Boolean)

    /** `claim_key_package`; throws [NoKeyPackageException] when the device has none. */
    suspend fun claimKeyPackage(targetDevice: String, groupId: String): ByteArray

    // ---- Groups and messages ----------------------------------------------------

    /** The caller's family groups (`mls_groups` kind `family`). */
    suspend fun familyGroups(): List<GroupRow>

    suspend fun group(groupId: String): GroupRow?

    /** User ids in `group_members` for [groupId]. */
    suspend fun groupMembers(groupId: String): List<String>

    /**
     * `post_mls_message`. Throws [EpochConflictException] when [epoch] is not
     * the group's current epoch.
     */
    suspend fun postMessage(groupId: String, epoch: Long, kind: String, ciphertext: ByteArray, senderDevice: String): PostedMessage

    /** Messages of [groupId] with id > [afterId] and epoch >= [minEpoch], ascending id. */
    suspend fun messagesAfter(groupId: String, afterId: Long, minEpoch: Long, limit: Int): List<MessageRow>

    /** Which of [ids] still exist in `mls_messages`. */
    suspend fun existingMessageIds(groupId: String, ids: Collection<Long>): Set<Long>

    suspend fun deleteMessage(id: Long)

    suspend fun sendWelcome(recipientDevice: String, groupId: String, welcome: ByteArray)

    suspend fun welcomes(recipientDevice: String): List<WelcomeRow>

    suspend fun deleteWelcome(id: String)

    // ---- Linking a new device ---------------------------------------------------

    /** Inserts a `link_requests` row; returns its id. */
    suspend fun createLinkRequest(request: ByteArray): String

    /** The caller's unexpired link requests. */
    suspend fun linkRequests(): List<LinkRequestRow>

    suspend fun respondToLinkRequest(id: String, response: ByteArray)

    suspend fun deleteLinkRequest(id: String)

    // ---- Encrypted media (bucket encrypted-media) ------------------------------

    suspend fun uploadMedia(path: String, ciphertext: ByteArray)

    suspend fun downloadMedia(path: String): ByteArray

    /** Deletes what the caller may delete (its own uploads); never throws. */
    suspend fun deleteMedia(paths: List<String>)
}

data class DeviceRow(
    val id: String,
    val userId: String,
    val platform: String,
    val label: String?,
    val signatureKey: ByteArray,
    val createdAt: String?,
    val revoked: Boolean,
)

data class SignedListRow(val userId: String, val version: Long, val signedList: ByteArray)

data class BackupRow(val version: Long, val blob: ByteArray)

data class KeyPackageStock(val oneTime: Int, val hasLastResort: Boolean)

data class GroupRow(val id: String, val kind: String, val epoch: Long, val familyId: String?)

data class PostedMessage(val id: Long, val epoch: Long)

data class MessageRow(
    val id: Long,
    val groupId: String,
    val epoch: Long,
    val kind: String,
    val senderUser: String?,
    val senderDevice: String?,
    val ciphertext: ByteArray,
    val createdAt: String?,
)

data class WelcomeRow(val id: String, val groupId: String, val welcome: ByteArray)

data class LinkRequestRow(val id: String, val request: ByteArray, val response: ByteArray?)

/** `epoch_conflict` (SQLSTATE PT409, HTTP 409). */
class EpochConflictException : Exception("epoch_conflict")

/** `version_rollback` (SQLSTATE PT409, HTTP 409). */
class VersionRollbackException : Exception("version_rollback")

/** `no_key_package`: the device has no key package left. */
class NoKeyPackageException : Exception("no_key_package")
