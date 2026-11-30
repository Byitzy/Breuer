package center.breuer.app.data

import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.auth.OtpType
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.providers.builtin.OTP
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import io.github.jan.supabase.postgrest.rpc
import java.time.Instant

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

    // ---- People -------------------------------------------------------------

    /** Display names of [userIds] the caller may see (relatives, people sharing a chat or event). */
    suspend fun names(userIds: Collection<String>): Map<String, String> {
        if (userIds.isEmpty()) return emptyMap()
        return client.from("profiles").select {
            filter { isIn("id", userIds.distinct()) }
        }.decodeList<Profile>().associate { it.id to it.displayName }
    }

    /** Names of the caller's families (only families they belong to are readable). */
    suspend fun familyNames(familyIds: Collection<String>): Map<String, String> {
        if (familyIds.isEmpty()) return emptyMap()
        return client.from("families").select(Columns.raw("id, name")) {
            filter { isIn("id", familyIds.distinct()) }
        }.decodeList<Family>().associate { it.id to it.name }
    }

    // ---- Joint event schedule ------------------------------------------------

    suspend fun schedule(eventId: String): List<ScheduleItem> =
        client.from("joint_event_schedule").select {
            filter { eq("event_id", eventId) }
            order("starts_at", Order.ASCENDING)
        }.decodeList<ScheduleItem>()

    suspend fun addScheduleItem(item: NewScheduleItem) {
        client.from("joint_event_schedule").insert(item)
    }

    suspend fun updateScheduleItem(id: String, item: NewScheduleItem) {
        client.from("joint_event_schedule").update({
            set("title", item.title)
            set("starts_at", item.startsAt)
            set("ends_at", item.endsAt)
            set("location", item.location)
            set("notes", item.notes)
        }) { filter { eq("id", id) } }
    }

    suspend fun deleteScheduleItem(id: String) {
        client.from("joint_event_schedule").delete { filter { eq("id", id) } }
    }
}
