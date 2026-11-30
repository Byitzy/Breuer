package center.breuer.app.e2ee

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The JSON merge of the backup history (docs/CLIENT-PROTOCOL.md, section 1a), without the crypto core. */
class BackupHistoryMergeTest {
    private fun entry(id: Long, extra: Pair<String, JsonElement>? = null) = JsonObject(
        mapOf("message_id" to JsonPrimitive(id), "group_id" to JsonPrimitive("g")) + listOfNotNull(extra),
    )

    private fun parse(bytes: ByteArray?) = E2eeJson.parseToJsonElement(String(bytes!!, Charsets.UTF_8)).jsonObject

    @Test
    fun unionKeepsUnknownKeysAndAppliesDeletedToPostsAndChats() {
        val previous = JsonObject(
            mapOf(
                "v" to JsonPrimitive(1),
                "posts" to JsonArray(listOf(entry(1, "pinned" to JsonPrimitive(true)), entry(3))),
                "chats" to JsonArray(listOf(entry(4), JsonObject(mapOf("note" to JsonPrimitive("no id"))))),
                "terms_keys" to JsonObject(mapOf("a" to JsonPrimitive("old"), "b" to JsonPrimitive("gone"))),
                "deleted" to JsonArray(listOf(JsonPrimitive(3))),
                "drafts" to JsonPrimitive("keep me"),
            ),
        ).toString().toByteArray()
        val merged = parse(
            mergeHistory(
                previous = previous,
                posts = listOf(1L to entry(1), 2L to entry(2)),
                chats = listOf(5L to entry(5), 6L to entry(6)),
                termsKeys = mapOf("a" to "new", "c" to "added"),
                pendingDeletions = listOf(6, 4),
                removedTermsKeys = setOf("b"),
            ),
        )
        assertEquals(JsonPrimitive("keep me"), merged["drafts"])
        val posts = merged["posts"] as JsonArray
        assertEquals(listOf(1L, 2L), posts.map { entryMessageId(it) })
        assertEquals(JsonPrimitive(true), posts[0].jsonObject["pinned"])
        val chats = merged["chats"] as JsonArray
        assertEquals(listOf(5L, null), chats.map { entryMessageId(it) })
        assertEquals(listOf(3L, 4L, 6L), longList(merged["deleted"]))
        assertEquals(JsonObject(mapOf("a" to JsonPrimitive("new"), "c" to JsonPrimitive("added"))), merged["terms_keys"])
    }

    @Test
    fun emptyOrMissingHistoryStartsFresh() {
        val merged = parse(mergeHistory(null, listOf(1L to entry(1)), emptyList(), emptyMap(), emptyList(), emptySet()))
        assertEquals(setOf("v", "posts", "chats", "terms_keys", "deleted"), merged.keys)
        assertEquals(JsonArray(emptyList()), merged["chats"])
    }

    @Test
    fun unknownHistoryVersionIsNotOverwritten() {
        assertNull(mergeHistory("""{"v":2,"posts":[]}""".toByteArray(), emptyList(), emptyList(), emptyMap(), emptyList(), emptySet()))
    }
}
