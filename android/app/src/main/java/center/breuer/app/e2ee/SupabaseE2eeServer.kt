package center.breuer.app.e2ee

import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import io.github.jan.supabase.postgrest.rpc
import io.github.jan.supabase.storage.storage
import io.ktor.http.ContentType
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.time.Instant

/** [E2eeServer] on Supabase (supabase/migrations/20261129000002_encryption.sql). */
class SupabaseE2eeServer(private val client: SupabaseClient) : E2eeServer {

    override fun currentUserId(): String = client.auth.currentUserOrNull()?.id ?: error("Not signed in")

    // ---- Devices -----------------------------------------------------------------

    override suspend fun registerDevice(id: String, platform: String, label: String?, signatureKey: ByteArray) {
        client.from("devices").insert(
            buildJsonObject {
                put("id", id)
                put("user_id", currentUserId())
                put("platform", platform)
                if (label != null) put("label", label.take(80))
                put("mls_signature_key", Bytea.encode(signatureKey))
            },
        )
    }

    override suspend fun devices(userIds: Collection<String>): List<DeviceRow> {
        if (userIds.isEmpty()) return emptyList()
        return client.from("devices").select(Columns.raw("id, user_id, platform, label, mls_signature_key, created_at, revoked_at")) {
            filter { isIn("user_id", userIds.toList()) }
        }.decodeList<DeviceJson>().map {
            DeviceRow(it.id, it.userId, it.platform, it.label, Bytea.decode(it.key), it.createdAt, it.revokedAt != null)
        }
    }

    override suspend fun revokeDevice(deviceId: String) {
        client.from("devices").update({ set("revoked_at", Instant.now().toString()) }) {
            filter { eq("id", deviceId) }
        }
    }

    override suspend fun deviceLists(userIds: Collection<String>): Map<String, SignedListRow> {
        if (userIds.isEmpty()) return emptyMap()
        return client.from("device_lists").select(Columns.raw("user_id, version, signed_list")) {
            filter { isIn("user_id", userIds.toList()) }
        }.decodeList<DeviceListJson>().associate { it.userId to SignedListRow(it.userId, it.version, Bytea.decode(it.signedList)) }
    }

    override suspend fun publishDeviceList(version: Long, signedList: ByteArray) {
        mapConflicts {
            client.postgrest.rpc(
                "publish_device_list",
                buildJsonObject {
                    put("new_version", version)
                    put("new_signed_list", Bytea.encode(signedList))
                },
            )
        }
    }

    // ---- Backups -----------------------------------------------------------------

    override suspend fun backup(): BackupRow? =
        client.from("backups").select(Columns.raw("version, blob")) {
            filter { eq("user_id", currentUserId()) }
        }.decodeSingleOrNull<BackupJson>()?.let { BackupRow(it.version, Bytea.decode(it.blob)) }

    override suspend fun putBackup(version: Long, blob: ByteArray) {
        mapConflicts {
            client.postgrest.rpc(
                "put_backup",
                buildJsonObject {
                    put("new_version", version)
                    put("new_blob", Bytea.encode(blob))
                },
            )
        }
    }

    // ---- Key packages ----------------------------------------------------------------

    override suspend fun keyPackageStock(deviceId: String): KeyPackageStock {
        val rows = client.from("key_packages").select(Columns.raw("id, last_resort")) {
            filter { eq("device_id", deviceId) }
        }.decodeList<KeyPackageJson>()
        return KeyPackageStock(rows.count { !it.lastResort }, rows.any { it.lastResort })
    }

    override suspend fun uploadKeyPackages(deviceId: String, packages: List<ByteArray>, lastResort: Boolean) {
        if (packages.isEmpty()) return
        client.from("key_packages").insert(
            packages.map {
                buildJsonObject {
                    put("device_id", deviceId)
                    put("key_package", Bytea.encode(it))
                    put("last_resort", lastResort)
                }
            },
        )
    }

    override suspend fun claimKeyPackage(targetDevice: String, groupId: String): ByteArray {
        try {
            val hex = client.postgrest.rpc(
                "claim_key_package",
                buildJsonObject {
                    put("target_device", targetDevice)
                    put("for_group", groupId)
                },
            ).decodeAs<String>()
            return Bytea.decode(hex)
        } catch (e: PostgrestRestException) {
            if (e.message.orEmpty().contains("no_key_package")) throw NoKeyPackageException()
            throw e
        }
    }

    // ---- Groups and messages ------------------------------------------------------------

    override suspend fun familyGroups(): List<GroupRow> =
        client.from("mls_groups").select(Columns.raw("id, kind, epoch, family_id")) {
            filter { eq("kind", "family") }
        }.decodeList<GroupJson>().map { GroupRow(it.id, it.kind, it.epoch, it.familyId) }

    override suspend fun group(groupId: String): GroupRow? =
        client.from("mls_groups").select(Columns.raw("id, kind, epoch, family_id")) {
            filter { eq("id", groupId) }
        }.decodeSingleOrNull<GroupJson>()?.let { GroupRow(it.id, it.kind, it.epoch, it.familyId) }

    override suspend fun groupMembers(groupId: String): List<String> =
        client.from("group_members").select(Columns.raw("user_id")) {
            filter { eq("group_id", groupId) }
        }.decodeList<UserIdJson>().map { it.userId }

    override suspend fun postMessage(groupId: String, epoch: Long, kind: String, ciphertext: ByteArray, senderDevice: String): PostedMessage =
        mapConflicts {
            client.postgrest.rpc(
                "post_mls_message",
                buildJsonObject {
                    put("p_group", groupId)
                    put("p_epoch", epoch)
                    put("p_kind", kind)
                    put("p_ciphertext", Bytea.encode(ciphertext))
                    put("p_sender_device", senderDevice)
                },
            ).decodeList<PostedJson>().single().let { PostedMessage(it.id, it.epoch) }
        }

    override suspend fun messagesAfter(groupId: String, afterId: Long, minEpoch: Long, limit: Int): List<MessageRow> =
        client.from("mls_messages").select(Columns.raw("id, group_id, epoch, kind, sender_user, sender_device, ciphertext, created_at")) {
            filter {
                eq("group_id", groupId)
                gt("id", afterId)
                gte("epoch", minEpoch)
            }
            order("id", Order.ASCENDING)
            limit(limit.toLong())
        }.decodeList<MessageJson>().map { it.toRow() }

    override suspend fun existingMessageIds(groupId: String, ids: Collection<Long>): Set<Long> {
        if (ids.isEmpty()) return emptySet()
        return client.from("mls_messages").select(Columns.raw("id")) {
            filter {
                eq("group_id", groupId)
                isIn("id", ids.toList())
            }
        }.decodeList<IdJson>().map { it.id }.toSet()
    }

    override suspend fun deleteMessage(id: Long) {
        client.from("mls_messages").delete { filter { eq("id", id) } }
    }

    override suspend fun sendWelcome(recipientDevice: String, groupId: String, welcome: ByteArray) {
        client.from("mls_welcomes").insert(
            buildJsonObject {
                put("recipient_device", recipientDevice)
                put("group_id", groupId)
                put("sender_user", currentUserId())
                put("welcome", Bytea.encode(welcome))
            },
        )
    }

    override suspend fun welcomes(recipientDevice: String): List<WelcomeRow> =
        client.from("mls_welcomes").select(Columns.raw("id, group_id, welcome")) {
            filter { eq("recipient_device", recipientDevice) }
            order("created_at", Order.ASCENDING)
        }.decodeList<WelcomeJson>().map { WelcomeRow(it.id, it.groupId, Bytea.decode(it.welcome)) }

    override suspend fun deleteWelcome(id: String) {
        client.from("mls_welcomes").delete { filter { eq("id", id) } }
    }

    // ---- Linking -------------------------------------------------------------------------

    override suspend fun createLinkRequest(request: ByteArray): String =
        client.from("link_requests").insert(
            buildJsonObject {
                put("user_id", currentUserId())
                put("new_device_public_key", Bytea.encode(request))
            },
        ) { select(Columns.raw("id")) }.decodeSingle<StringIdJson>().id

    override suspend fun linkRequests(): List<LinkRequestRow> =
        client.from("link_requests").select(Columns.raw("id, new_device_public_key, response")) {
            filter { eq("user_id", currentUserId()) }
        }.decodeList<LinkJson>().map {
            LinkRequestRow(it.id, Bytea.decode(it.request), it.response?.let(Bytea::decode))
        }

    override suspend fun respondToLinkRequest(id: String, response: ByteArray) {
        client.from("link_requests").update(
            buildJsonObject { put("response", Bytea.encode(response)) },
        ) { filter { eq("id", id) } }
    }

    override suspend fun deleteLinkRequest(id: String) {
        client.from("link_requests").delete { filter { eq("id", id) } }
    }

    // ---- Media -------------------------------------------------------------------------------

    override suspend fun uploadMedia(path: String, ciphertext: ByteArray) {
        client.storage.from(MEDIA_BUCKET).upload(path, ciphertext) {
            upsert = false
            contentType = ContentType.Application.OctetStream
        }
    }

    override suspend fun downloadMedia(path: String): ByteArray =
        client.storage.from(MEDIA_BUCKET).downloadAuthenticated(path)

    override suspend fun deleteMedia(paths: List<String>) {
        if (paths.isEmpty()) return
        // Only the uploader may delete; a family admin deleting someone else's
        // post leaves ciphertext behind that nobody can read without the post.
        runCatching { client.storage.from(MEDIA_BUCKET).delete(paths) }
    }

    private inline fun <T> mapConflicts(block: () -> T): T = try {
        block()
    } catch (e: PostgrestRestException) {
        val text = e.message.orEmpty()
        when {
            text.contains("epoch_conflict") -> throw EpochConflictException()
            text.contains("version_rollback") -> throw VersionRollbackException()
            else -> throw e
        }
    }

    companion object {
        const val MEDIA_BUCKET = "encrypted-media"
    }
}

/** PostgREST sends and returns bytea as "\x" followed by hex digits. */
object Bytea {
    private val HEX = "0123456789abcdef".toCharArray()

    fun encode(bytes: ByteArray): String {
        val out = CharArray(2 + bytes.size * 2)
        out[0] = '\\'
        out[1] = 'x'
        bytes.forEachIndexed { i, b ->
            out[2 + i * 2] = HEX[(b.toInt() shr 4) and 0xf]
            out[3 + i * 2] = HEX[b.toInt() and 0xf]
        }
        return String(out)
    }

    fun decode(text: String): ByteArray {
        val hex = text.removePrefix("\\x")
        require(hex.length % 2 == 0) { "bad bytea" }
        return ByteArray(hex.length / 2) { i ->
            ((Character.digit(hex[i * 2], 16) shl 4) or Character.digit(hex[i * 2 + 1], 16)).toByte()
        }
    }
}

@Serializable
private data class DeviceJson(
    val id: String,
    @SerialName("user_id") val userId: String,
    val platform: String,
    val label: String? = null,
    @SerialName("mls_signature_key") val key: String,
    @SerialName("created_at") val createdAt: String? = null,
    @SerialName("revoked_at") val revokedAt: String? = null,
)

@Serializable
private data class DeviceListJson(
    @SerialName("user_id") val userId: String,
    val version: Long,
    @SerialName("signed_list") val signedList: String,
)

@Serializable
private data class BackupJson(val version: Long, val blob: String)

@Serializable
private data class KeyPackageJson(val id: String, @SerialName("last_resort") val lastResort: Boolean = false)

@Serializable
private data class GroupJson(
    val id: String,
    val kind: String,
    val epoch: Long,
    @SerialName("family_id") val familyId: String? = null,
)

@Serializable
private data class UserIdJson(@SerialName("user_id") val userId: String)

@Serializable
private data class PostedJson(val id: Long, val epoch: Long)

@Serializable
internal data class MessageJson(
    val id: Long,
    @SerialName("group_id") val groupId: String,
    val epoch: Long,
    val kind: String,
    @SerialName("sender_user") val senderUser: String? = null,
    @SerialName("sender_device") val senderDevice: String? = null,
    val ciphertext: String,
    @SerialName("created_at") val createdAt: String? = null,
) {
    fun toRow() = MessageRow(id, groupId, epoch, kind, senderUser, senderDevice, Bytea.decode(ciphertext), createdAt)
}

@Serializable
private data class IdJson(val id: Long)

@Serializable
private data class StringIdJson(val id: String)

@Serializable
private data class WelcomeJson(val id: String, @SerialName("group_id") val groupId: String, val welcome: String)

@Serializable
private data class LinkJson(
    val id: String,
    @SerialName("new_device_public_key") val request: String,
    val response: String? = null,
)
