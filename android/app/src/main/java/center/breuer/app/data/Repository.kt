package center.breuer.app.data

import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.auth.OtpType
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.providers.builtin.OTP
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import io.github.jan.supabase.postgrest.query.filter.FilterOperator
import io.github.jan.supabase.postgrest.rpc
import io.github.jan.supabase.realtime.PostgresAction
import io.github.jan.supabase.realtime.channel
import io.github.jan.supabase.realtime.decodeRecord
import io.github.jan.supabase.realtime.postgresChangeFlow
import io.github.jan.supabase.realtime.realtime
import io.github.jan.supabase.storage.storage
import io.ktor.http.ContentType
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.onCompletion
import kotlinx.coroutines.flow.onStart
import java.time.Instant
import java.util.UUID
import kotlin.time.Duration.Companion.hours

/** All backend access. Mirrors the contract in supabase/migrations. */
class Repository(val client: SupabaseClient) {

    // ---- Auth -------------------------------------------------------------

    val sessionStatus get() = client.auth.sessionStatus

    fun currentUserId(): String? = client.auth.currentUserOrNull()?.id

    fun currentUserEmail(): String? = client.auth.currentUserOrNull()?.email

    suspend fun sendCode(email: String) {
        client.auth.signInWith(OTP) {
            this.email = email
            createUser = true
        }
    }

    suspend fun verifyCode(email: String, code: String) {
        client.auth.verifyEmailOtp(type = OtpType.Email.EMAIL, email = email, token = code)
    }

    suspend fun signOut() {
        client.auth.signOut()
    }

    private fun requireUserId(): String = currentUserId() ?: error("Not signed in")

    // ---- Profiles ---------------------------------------------------------

    suspend fun myProfile(): Profile? {
        val uid = requireUserId()
        return client.from("profiles").select {
            filter { eq("id", uid) }
        }.decodeSingleOrNull<Profile>()
    }

    suspend fun updateDisplayName(name: String) {
        val uid = requireUserId()
        client.from("profiles").update({ set("display_name", name.trim()) }) {
            filter { eq("id", uid) }
        }
    }

    // ---- Families ---------------------------------------------------------

    suspend fun myMemberships(): List<Membership> {
        val uid = requireUserId()
        return client.from("family_members").select(
            Columns.raw("family_id, user_id, role, joined_at, families(id, name, created_by, created_at)"),
        ) {
            filter { eq("user_id", uid) }
            order("joined_at", Order.ASCENDING)
        }.decodeList<Membership>()
    }

    suspend fun createFamily(name: String): Family =
        client.postgrest.rpc("create_family", CreateFamilyParams(name.trim())).decodeAs<Family>()

    suspend fun acceptInvite(code: String): String =
        client.postgrest.rpc("accept_invite", AcceptInviteParams(code.trim().uppercase()))
            .decodeAs<String>()

    suspend fun createInvite(familyId: String, role: Role): Invite =
        client.postgrest.rpc("create_invite", CreateInviteParams(familyId, role)).decodeAs<Invite>()

    suspend fun members(familyId: String): List<Member> {
        val rows = client.from("family_members").select(Columns.raw("family_id, user_id, role, joined_at")) {
            filter { eq("family_id", familyId) }
            order("joined_at", Order.ASCENDING)
        }.decodeList<Membership>()
        if (rows.isEmpty()) return emptyList()
        val profiles = client.from("profiles").select {
            filter { isIn("id", rows.map { it.userId }) }
        }.decodeList<Profile>().associateBy { it.id }
        return rows.map { Member(it.userId, profiles[it.userId]?.displayName.orEmpty(), it.role) }
    }

    suspend fun leaveFamily(familyId: String) {
        val uid = requireUserId()
        client.from("family_members").delete {
            filter {
                eq("family_id", familyId)
                eq("user_id", uid)
            }
        }
    }

    // ---- Posts ------------------------------------------------------------

    suspend fun posts(familyId: String, offset: Long, limit: Long): List<Post> =
        client.from("posts").select {
            filter { eq("family_id", familyId) }
            order("created_at", Order.DESCENDING)
            range(offset, offset + limit - 1)
        }.decodeList<Post>()

    suspend fun createPost(familyId: String, body: String, jpeg: ByteArray?): Post {
        val uid = requireUserId()
        var imagePath: String? = null
        if (jpeg != null) {
            imagePath = "$familyId/posts/${UUID.randomUUID()}.jpg"
            client.storage.from(SupabaseConfig.MEDIA_BUCKET).upload(imagePath, jpeg) {
                upsert = false
                contentType = ContentType.Image.JPEG
            }
        }
        return client.from("posts").insert(NewPost(familyId, uid, body.trim(), imagePath)) {
            select()
        }.decodeSingle<Post>()
    }

    suspend fun deletePost(post: Post) {
        client.from("posts").delete { filter { eq("id", post.id) } }
        // Only the uploader may delete the object; an admin deleting someone else's
        // post leaves the file behind, which is harmless.
        post.imagePath?.let { path ->
            runCatching { client.storage.from(SupabaseConfig.MEDIA_BUCKET).delete(path) }
        }
    }

    /** Signed URLs (valid 1 hour) for the given storage paths. */
    suspend fun signedUrls(paths: Collection<String>): Map<String, String> {
        if (paths.isEmpty()) return emptyMap()
        return client.storage.from(SupabaseConfig.MEDIA_BUCKET)
            .createSignedUrls(1.hours, paths)
            .filter { it.error == null }
            .associate { it.path to it.signedURL }
    }

    /**
     * New posts in [familyId] as they are inserted. The channel is removed when the
     * collector is cancelled. Throws if realtime is unavailable; callers fall back to
     * pull-to-refresh.
     */
    fun newPosts(familyId: String): Flow<Post> {
        val channel = client.channel("posts-$familyId-${UUID.randomUUID()}")
        return channel.postgresChangeFlow<PostgresAction.Insert>(schema = "public") {
            table = "posts"
            filter("family_id", FilterOperator.EQ, familyId)
        }
            .map { it.decodeRecord<Post>() }
            .onStart { channel.subscribe() }
            .onCompletion { runCatching { client.realtime.removeChannel(channel) } }
    }

    // ---- Events -----------------------------------------------------------

    suspend fun upcomingEvents(familyId: String, from: Instant): List<Event> =
        client.from("events").select {
            filter {
                eq("family_id", familyId)
                gte("starts_at", from.toString())
            }
            order("starts_at", Order.ASCENDING)
        }.decodeList<Event>()

    suspend fun createEvent(event: NewEvent): Event =
        client.from("events").insert(event) { select() }.decodeSingle<Event>()

    suspend fun deleteEvent(eventId: String) {
        client.from("events").delete { filter { eq("id", eventId) } }
    }
}
