package center.breuer.app.e2ee

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/** JSON wire formats carried inside MLS application messages and backups. */
val E2eeJson = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
    explicitNulls = false
}

/** A feed post (docs/CLIENT-PROTOCOL.md, section 5). */
@Serializable
data class PostPayload(
    val v: Int = 1,
    val type: String = "post",
    val id: String,
    val body: String = "",
    val attachments: List<AttachmentPayload> = emptyList(),
    @SerialName("sent_at") val sentAt: String,
)

/** The checks every app applies to a decrypted post before showing it. */
fun PostPayload.isValidFor(groupId: String): Boolean {
    if (v != 1 || type != "post" || body.length > MAX_POST_BODY || attachments.size > 20) return false
    if (runCatching { java.util.UUID.fromString(id) }.isFailure) return false
    if (runCatching { java.time.OffsetDateTime.parse(sentAt) }.isFailure) return false
    if (body.isBlank() && attachments.isEmpty()) return false
    return attachments.all { it.isValidFor(groupId) }
}

const val MAX_POST_BODY = 5000

@Serializable
data class AttachmentPayload(
    val path: String,
    val mime: String,
    val w: Int,
    val h: Int,
    /** Base64 of the 77-byte AttachmentKey encoding. */
    val key: String,
    /** "thumb" for the 400 px thumbnail; absent for the full image. */
    val role: String? = null,
)

/** A decrypted post as kept on this device. [messageId] is the `mls_messages` id (server order). */
data class StoredPost(
    val groupId: String,
    val messageId: Long,
    val senderUser: String,
    val senderDevice: String,
    val payload: PostPayload,
)

/** Local store of decrypted posts (Room on the phone, in memory in tests). */
interface FeedStore {
    suspend fun upsert(post: StoredPost)

    suspend fun delete(groupId: String, messageIds: Collection<Long>)

    /** The newest [limit] message ids of [groupId]. */
    suspend fun recentIds(groupId: String, limit: Int): List<Long>

    suspend fun all(): List<StoredPost>
}

/**
 * History inside the encrypted backup (opaque to the crypto core), one shape
 * for every app (docs/CLIENT-PROTOCOL.md, section 1a). The engine merges it
 * as JSON so top-level keys and entries this app does not use are kept.
 */
@Serializable
data class BackupHistory(
    val v: Int = 1,
    val posts: List<BackupPost> = emptyList(),
    /** Chat messages and chat titles (phones only; the web has no chats). */
    val chats: List<BackupChat> = emptyList(),
    /** `mls_messages` ids of deleted posts and chat messages, so a merge does not bring them back. */
    val deleted: List<Long> = emptyList(),
    /**
     * Keys of good-terms entries (`terms_entries` id to base64 AttachmentKey):
     * the person's "only me" entries and keys received for other audiences
     * (docs/CLIENT-PROTOCOL.md, section 9).
     */
    @SerialName("terms_keys") val termsKeys: Map<String, String> = emptyMap(),
)

@Serializable
data class BackupPost(
    @SerialName("group_id") val groupId: String,
    @SerialName("message_id") val messageId: Long,
    @SerialName("sender_user") val senderUser: String,
    @SerialName("sender_device") val senderDevice: String,
    val post: PostPayload,
)

/** A chat message or chat title in the backup; [message] is the `chat` or `chat_title` JSON as sent. */
@Serializable
data class BackupChat(
    @SerialName("message_id") val messageId: Long,
    @SerialName("group_id") val groupId: String,
    @SerialName("sender_user") val senderUser: String,
    @SerialName("sender_device") val senderDevice: String = "",
    val message: kotlinx.serialization.json.JsonObject,
)
