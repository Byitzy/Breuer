package center.breuer.app.data

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
enum class Role {
    @SerialName("admin") ADMIN,
    @SerialName("adult") ADULT,
    @SerialName("child") CHILD,
    ;

    val dbValue: String get() = name.lowercase()
}

@Serializable
data class Profile(
    val id: String,
    @SerialName("display_name") val displayName: String = "",
    @SerialName("avatar_path") val avatarPath: String? = null,
)

@Serializable
data class Family(
    val id: String,
    val name: String,
    @SerialName("created_by") val createdBy: String? = null,
    @SerialName("created_at") val createdAt: String? = null,
)

/** A row of `family_members`, optionally with the embedded family. */
@Serializable
data class Membership(
    @SerialName("family_id") val familyId: String,
    @SerialName("user_id") val userId: String,
    val role: Role,
    @SerialName("joined_at") val joinedAt: String? = null,
    val families: Family? = null,
)

@Serializable
data class Event(
    val id: String,
    @SerialName("family_id") val familyId: String,
    val title: String,
    val description: String = "",
    val location: String = "",
    @SerialName("starts_at") val startsAt: String,
    @SerialName("ends_at") val endsAt: String? = null,
    @SerialName("all_day") val allDay: Boolean = false,
    @SerialName("created_by") val createdBy: String? = null,
)

@Serializable
data class NewEvent(
    @SerialName("family_id") val familyId: String,
    val title: String,
    val description: String,
    val location: String,
    @SerialName("starts_at") val startsAt: String,
    @SerialName("ends_at") val endsAt: String?,
    @SerialName("all_day") val allDay: Boolean,
    @SerialName("created_by") val createdBy: String,
)

@Serializable
data class Invite(
    val code: String,
    @SerialName("family_id") val familyId: String,
    val role: Role,
    @SerialName("expires_at") val expiresAt: String,
    @SerialName("max_uses") val maxUses: Int = 25,
    val uses: Int = 0,
)

@Serializable
data class CreateFamilyParams(@SerialName("family_name") val familyName: String)

@Serializable
data class CreateInviteParams(val fid: String, @SerialName("invite_role") val inviteRole: Role)

@Serializable
data class AcceptInviteParams(@SerialName("invite_code") val inviteCode: String)

/** A family member with their display name, for the Family tab and author names. */
data class Member(val userId: String, val displayName: String, val role: Role)

/** A row of `joint_event_schedule` (server-readable, like the calendar). */
@Serializable
data class ScheduleItem(
    val id: String,
    @SerialName("event_id") val eventId: String,
    val title: String,
    @SerialName("starts_at") val startsAt: String,
    @SerialName("ends_at") val endsAt: String? = null,
    val location: String = "",
    val notes: String = "",
    @SerialName("created_by") val createdBy: String? = null,
)

@Serializable
data class NewScheduleItem(
    @SerialName("event_id") val eventId: String,
    val title: String,
    @SerialName("starts_at") val startsAt: String,
    @SerialName("ends_at") val endsAt: String?,
    val location: String,
    val notes: String,
    @SerialName("created_by") val createdBy: String,
)

/** Someone the person may start a chat with (shares a family or an active joint event). */
data class Person(val userId: String, val displayName: String)
