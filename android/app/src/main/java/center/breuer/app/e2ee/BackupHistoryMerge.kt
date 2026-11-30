package center.breuer.app.e2ee

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull

/*
 * Merging the backup history (docs/CLIENT-PROTOCOL.md, section 1a) as JSON:
 * union of posts and chats by message_id, union of terms_keys, union of
 * deleted applied to posts and chats. Top-level keys and entries this app
 * does not use are written back unchanged, so one app never erases another's
 * data.
 */

internal const val HISTORY_VERSION = 1

/** The history object; an empty object for an empty history; null when it is not a JSON object. */
internal fun parseHistory(bytes: ByteArray?): JsonObject? {
    if (bytes == null || bytes.isEmpty()) return JsonObject(emptyMap())
    return runCatching { E2eeJson.parseToJsonElement(String(bytes, Charsets.UTF_8)).jsonObject }.getOrNull()
}

internal fun JsonElement?.asArray(): List<JsonElement> = (this as? JsonArray) ?: emptyList()

internal fun longList(element: JsonElement?): List<Long> =
    element.asArray().mapNotNull { (it as? JsonPrimitive)?.longOrNull }

/** The `message_id` of an entry (or `messageId`, as older web backups wrote it). */
internal fun entryMessageId(entry: JsonElement): Long? {
    val o = entry as? JsonObject ?: return null
    return ((o["message_id"] ?: o["messageId"]) as? JsonPrimitive)?.longOrNull
}

/**
 * Merges this device's entries into [previous] (the server's history, or
 * null when there is none or it could not be opened). Entries already in the
 * backup are kept as they are (they may carry fields this app does not
 * know); entries whose id is deleted are dropped; entries without a readable
 * id are kept. Returns null when [previous] is a history version this app
 * does not know, so it is not overwritten.
 */
internal fun mergeHistory(
    previous: ByteArray?,
    posts: List<Pair<Long, JsonElement>>,
    chats: List<Pair<Long, JsonElement>>,
    termsKeys: Map<String, String>,
    pendingDeletions: List<Long>,
    removedTermsKeys: Set<String>,
): ByteArray? {
    val old = parseHistory(previous) ?: JsonObject(emptyMap())
    val version = old["v"]
    if (version != null && version !is JsonNull && (version as? JsonPrimitive)?.longOrNull != HISTORY_VERSION.toLong()) return null
    val deleted = (longList(old["deleted"]) + pendingDeletions).distinct().sorted()
    val deletedSet = deleted.toSet()

    fun merge(oldEntries: JsonElement?, mine: List<Pair<Long, JsonElement>>): JsonArray {
        val byId = sortedMapOf<Long, JsonElement>()
        val unknown = mutableListOf<JsonElement>()
        for (e in oldEntries.asArray()) {
            val id = entryMessageId(e)
            if (id == null) unknown += e else byId.putIfAbsent(id, e)
        }
        for ((id, e) in mine) byId.putIfAbsent(id, e)
        return JsonArray(byId.filterKeys { it !in deletedSet }.values.toList() + unknown)
    }

    val keys = LinkedHashMap<String, JsonElement>()
    (old["terms_keys"] as? JsonObject)?.let { keys.putAll(it) }
    termsKeys.forEach { (id, key) -> keys[id] = JsonPrimitive(key) }
    removedTermsKeys.forEach { keys.remove(it) }

    val out = LinkedHashMap<String, JsonElement>(old)
    out["v"] = JsonPrimitive(HISTORY_VERSION)
    out["posts"] = merge(old["posts"], posts)
    out["chats"] = merge(old["chats"], chats)
    out["terms_keys"] = JsonObject(keys)
    out["deleted"] = JsonArray(deleted.map(::JsonPrimitive))
    return E2eeJson.encodeToString(JsonObject.serializer(), JsonObject(out)).toByteArray(Charsets.UTF_8)
}
