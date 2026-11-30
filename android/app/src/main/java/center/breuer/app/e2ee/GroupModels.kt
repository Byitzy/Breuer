package center.breuer.app.e2ee

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentSkipListMap

/** MLS group kinds (`mls_groups.kind`). */
object GroupKind {
    const val FAMILY = "family"
    const val CHAT = "chat"
    const val EVENT_FEED = "event_feed"
    const val EVENT_CHAT = "event_chat"
    const val CIRCLE = "circle"
    const val PAIR = "pair"

    /** Groups only phones join: web devices are never added (docs/CLIENT-PROTOCOL.md, sections 6 and 7). */
    fun isPhonesOnly(kind: String?) = kind == CHAT || kind == EVENT_CHAT

    fun carriesPosts(kind: String?) = kind == FAMILY || kind == EVENT_FEED

    fun carriesChat(kind: String?) = kind == CHAT || kind == EVENT_CHAT

    fun carriesTermsKeys(kind: String?) = kind == FAMILY || kind == PAIR || kind == CIRCLE
}

/** Writes chat messages with explicit nulls (`"reply_to":null`), as the protocol shows them. */
val ChatJson = kotlinx.serialization.json.Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
    explicitNulls = true
}

/** Just the `type` of an application message, to pick the right format. */
@Serializable
internal data class PayloadEnvelope(val v: Int = 0, val type: String = "")

/** A chat message (section 7). */
@Serializable
data class ChatPayload(
    val v: Int = 1,
    val type: String = "chat",
    val id: String,
    val body: String = "",
    val attachments: List<AttachmentPayload> = emptyList(),
    @SerialName("reply_to") val replyTo: String? = null,
    @SerialName("sent_at") val sentAt: String,
)

fun ChatPayload.isValidFor(groupId: String): Boolean {
    if (v != 1 || type != "chat" || body.length > MAX_CHAT_BODY || attachments.size > 20) return false
    if (runCatching { java.util.UUID.fromString(id) }.isFailure) return false
    if (replyTo != null && runCatching { java.util.UUID.fromString(replyTo) }.isFailure) return false
    if (runCatching { java.time.OffsetDateTime.parse(sentAt) }.isFailure) return false
    if (body.isBlank() && attachments.isEmpty()) return false
    return attachments.all { it.isValidFor(groupId) }
}

/** The checks for an attachment reference inside a post or chat message. */
fun AttachmentPayload.isValidFor(groupId: String): Boolean =
    path.startsWith("$groupId/") && !path.contains("..") &&
        mime in setOf("image/jpeg", "image/png", "image/webp") &&
        (role == null || role == "thumb") && w > 0 && h > 0 &&
        runCatching { java.util.Base64.getDecoder().decode(key).size == 77 }.getOrDefault(false)

const val MAX_CHAT_BODY = 5000
const val MAX_CHAT_TITLE = 100

/** A group chat's name; the newest one wins (section 7). */
@Serializable
data class ChatTitlePayload(val v: Int = 1, val type: String = "chat_title", val title: String)

/** The key of a good-terms entry, sent to the entry's audience group (section 9). */
@Serializable
data class TermsKeyPayload(
    val v: Int = 1,
    val type: String = "terms_key",
    @SerialName("entry_id") val entryId: String,
    val key: String,
)

/** A good-terms entry's plaintext (section 9). */
@Serializable
data class TermsEntryPayload(
    val v: Int = 1,
    val type: String = "terms",
    @SerialName("entry_id") val entryId: String,
    @SerialName("subject_user") val subjectUser: String,
    val status: String,
    val note: String = "",
    val since: String,
)

object TermsStatus {
    const val GREAT = "great"
    const val FINE = "fine"
    const val COOL = "cool"
    const val NOT_TALKING = "not_talking"
    const val COMPLICATED = "complicated"
    val ALL = listOf(GREAT, FINE, COOL, NOT_TALKING, COMPLICATED)

    /** Statuses that put someone in the author's circle ("people I'm on good terms with"). */
    fun isGoodTerms(status: String) = status == GREAT || status == FINE
}

object TermsAudience {
    const val SELF = "self"
    const val PAIR = "pair"
    const val FAMILY = "family"
    const val CIRCLE = "circle"
    val ALL = listOf(SELF, PAIR, FAMILY, CIRCLE)
}

const val MAX_TERMS_NOTE = 1000

fun TermsEntryPayload.isValidFor(rowId: String): Boolean =
    v == 1 && type == "terms" && entryId == rowId && status in TermsStatus.ALL && note.length <= MAX_TERMS_NOTE &&
        runCatching { java.util.UUID.fromString(subjectUser) }.isSuccess &&
        runCatching { java.time.LocalDate.parse(since) }.isSuccess

/** A received or sent key of a good-terms entry, kept sealed with the device state. */
@Serializable
data class TermsKeyRecord(
    /** Base64 AttachmentKey bytes. Secret. */
    val key: String,
    /** The audience group the key arrived in; null for "only me" keys and keys from the backup. */
    @SerialName("group_id") val groupId: String? = null,
    /** Who sent it (authenticated by MLS); null for keys from the person's own backup. */
    val sender: String? = null,
)

/** A decrypted chat message as kept on this device. [messageId] is the `mls_messages` id. */
data class StoredChatMessage(
    val groupId: String,
    val messageId: Long,
    val senderUser: String,
    val senderDevice: String,
    val payload: ChatPayload,
)

/** A group chat's newest title as kept on this device, with the message that set it. */
data class StoredChatTitle(
    val groupId: String,
    val messageId: Long,
    val title: String,
    val senderUser: String,
    val senderDevice: String,
)

/** Local store of decrypted chat messages and titles (Room on the phone, memory in tests). */
interface ChatStore {
    suspend fun upsertMessage(message: StoredChatMessage)

    suspend fun deleteMessages(groupId: String, messageIds: Collection<Long>)

    /** Keeps the title with the highest message id (the newest wins). */
    suspend fun setTitle(title: StoredChatTitle)

    suspend fun title(groupId: String): String?

    /** Every stored message, for the encrypted backup. */
    suspend fun allMessages(): List<StoredChatMessage>

    /** Every chat's current title, for the encrypted backup. */
    suspend fun allTitles(): List<StoredChatTitle>

    /** Marks everything up to [messageId] as read (never goes back). */
    suspend fun markRead(groupId: String, messageId: Long)

    suspend fun recentIds(groupId: String, limit: Int): List<Long>

    /** Drops everything of [groupId] (after leaving a chat). */
    suspend fun forget(groupId: String)
}

/** In-memory [ChatStore] (tests; also the default when none is given). */
class MemoryChatStore : ChatStore {
    val messages = ConcurrentSkipListMap<Long, StoredChatMessage>()
    val titles = ConcurrentHashMap<String, StoredChatTitle>()
    val read = ConcurrentHashMap<String, Long>()

    override suspend fun upsertMessage(message: StoredChatMessage) {
        messages[message.messageId] = message
    }

    override suspend fun deleteMessages(groupId: String, messageIds: Collection<Long>) {
        messageIds.forEach { id -> if (messages[id]?.groupId == groupId) messages.remove(id) }
    }

    override suspend fun setTitle(title: StoredChatTitle) {
        titles.compute(title.groupId) { _, old -> if (old == null || old.messageId <= title.messageId) title else old }
    }

    override suspend fun title(groupId: String): String? = titles[groupId]?.title

    override suspend fun allMessages() = messages.values.toList()

    override suspend fun allTitles() = titles.values.sortedBy { it.messageId }

    override suspend fun markRead(groupId: String, messageId: Long) {
        read.merge(groupId, messageId, ::maxOf)
    }

    override suspend fun recentIds(groupId: String, limit: Int) =
        messages.values.filter { it.groupId == groupId }.map { it.messageId }.sortedDescending().take(limit)

    override suspend fun forget(groupId: String) {
        messages.values.removeIf { it.groupId == groupId }
        titles.remove(groupId)
        read.remove(groupId)
    }

    fun bodies(groupId: String) = messages.values.filter { it.groupId == groupId }.map { it.payload.body }
}

// ---- Server rows for chats, joint events and the tracker ------------------------------

data class ChatCreated(val chatId: String, val groupId: String)

data class ChatRow(val id: String, val isDirect: Boolean, val createdAt: String?, val members: List<String>)

data class JointEventRow(
    val id: String,
    val title: String,
    val status: String,
    val createdByFamily: String?,
    val createdAt: String?,
    /** Linked families (ids). */
    val families: List<String>,
    /** User ids of event members. */
    val members: List<String>,
    /** Names of the linked families the person may read (family id to name). */
    val familyNames: Map<String, String> = emptyMap(),
) {
    val archived get() = status == "archived"

    /** The linked families' names in link order, or null while any of them cannot be read. */
    fun familyNamesInOrder(): List<String>? =
        families.map { familyNames[it] ?: return null }.takeIf { it.isNotEmpty() }
}

data class TermsEntryRow(
    val id: String,
    val authorId: String,
    val familyId: String,
    val audience: String,
    val groupId: String?,
    val ciphertext: ByteArray,
    val updatedAt: String?,
)

/** A tracker entry with its plaintext, when this device can read it. */
data class TermsEntry(val row: TermsEntryRow, val payload: TermsEntryPayload?) {
    val id get() = row.id
}
