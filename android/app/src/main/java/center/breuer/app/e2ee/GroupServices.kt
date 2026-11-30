package center.breuer.app.e2ee

import java.time.LocalDate
import java.util.UUID

/** The group a chat or tracker entry needs is not ready on this device yet (waiting for a welcome, or blocked). */
class GroupNotReadyException : Exception("group not ready")

/**
 * Chats (docs/CLIENT-PROTOCOL.md, section 7) on top of [E2eeEngine]:
 * creating a chat founds its MLS group on this device and adds every
 * member's phones; adding and leaving go through the server first, then the
 * group follows by reconciliation. Platform-free, so it is unit-tested.
 */
class ChatService(private val engine: E2eeEngine, private val server: E2eeServer) {

    /**
     * Creates a chat (a direct chat with one person is unique: the existing
     * one comes back). A group chat's [title] is sent as an encrypted
     * `chat_title` message.
     */
    suspend fun createChat(memberIds: List<String>, isDirect: Boolean, title: String?): ChatCreated {
        val created = server.createChat(memberIds, isDirect)
        if (engine.ensureGroup(created.groupId) == GroupStatus.Ready) {
            engine.reconcileDetailed(created.groupId)
            if (!isDirect && !title.isNullOrBlank()) engine.sendChatTitle(created.groupId, title)
        }
        return created
    }

    suspend fun rename(groupId: String, title: String) {
        if (engine.ensureGroup(groupId) != GroupStatus.Ready) throw GroupNotReadyException()
        engine.sendChatTitle(groupId, title)
    }

    /** Adds someone (the same rule as creating: they share a family or an active joint event with the caller). */
    suspend fun addMember(chatId: String, groupId: String, userId: String) {
        server.addChatMember(chatId, userId)
        if (engine.ensureGroup(groupId) == GroupStatus.Ready) engine.reconcileDetailed(groupId)
    }

    /** Leaves the chat; the remaining devices remove this person's devices by reconciliation. */
    suspend fun leave(chatId: String, groupId: String) {
        server.leaveChat(chatId)
        engine.forgetGroup(groupId)
    }
}

/**
 * The "good terms" tracker (section 9): entries are encrypted with a fresh
 * attachment key each time; the key stays in the person's backup ("only
 * me") or travels as a `terms_key` message in the audience group. The
 * circle group follows the author's great/fine entries.
 */
class TermsService(
    private val engine: E2eeEngine,
    private val server: E2eeServer,
) {
    private val me get() = server.currentUserId()

    data class Entries(
        /** The person's own entries, newest first. */
        val mine: List<TermsEntry>,
        /** Entries others shared with the person that this device can read, newest first. */
        val shared: List<TermsEntry>,
        /** Rows shared with the person this device cannot read (yet). */
        val unreadable: Int,
    )

    suspend fun enabled(familyId: String): Boolean = server.termsTrackerEnabled(familyId)

    suspend fun setEnabled(familyId: String, enabled: Boolean) = server.setTermsTracker(familyId, enabled)

    suspend fun entries(familyId: String): Entries {
        val rows = server.termsEntries(familyId).sortedByDescending { it.updatedAt.orEmpty() }
        val opened = rows.map { TermsEntry(it, engine.openTermsEntry(it)) }
        val (mine, others) = opened.partition { it.row.authorId == me }
        return Entries(
            mine = mine,
            shared = others.filter { it.payload != null },
            unreadable = others.count { it.payload == null },
        )
    }

    /**
     * Creates or updates an entry. [existing] is the entry being edited
     * (same row id; a new key is made and sent).
     */
    suspend fun save(
        familyId: String,
        existing: TermsEntry?,
        subjectUser: String,
        status: String,
        note: String,
        since: LocalDate,
        audience: String,
    ): String {
        require(status in TermsStatus.ALL && audience in TermsAudience.ALL)
        require(subjectUser != me)
        val entryId = existing?.id ?: UUID.randomUUID().toString()
        val payload = TermsEntryPayload(
            entryId = entryId,
            subjectUser = subjectUser,
            status = status,
            note = note.trim().take(MAX_TERMS_NOTE),
            since = since.toString(),
        )
        val groupId = when (audience) {
            TermsAudience.SELF -> null
            TermsAudience.FAMILY -> server.groups().firstOrNull { it.kind == GroupKind.FAMILY && it.familyId == familyId }?.id
                ?: throw GroupNotReadyException()
            TermsAudience.PAIR -> server.createPairGroup(familyId, subjectUser)
            else -> server.createCircleGroup(familyId)
        }
        if (groupId != null) {
            if (audience == TermsAudience.CIRCLE) {
                // The circle as it will be once this entry is saved.
                val others = currentGoodTerms(familyId, exceptEntry = entryId)
                val members = if (TermsStatus.isGoodTerms(status)) others + subjectUser else others - subjectUser
                server.setCircleMembers(groupId, members.toList())
            }
            if (engine.ensureGroup(groupId) != GroupStatus.Ready) throw GroupNotReadyException()
            engine.reconcileDetailed(groupId)
            if (engine.groupStatus(groupId) != GroupStatus.Ready) throw GroupNotReadyException()
        }
        val sealed = engine.sealTermsEntry(payload)
        if (existing == null) {
            server.insertTermsEntry(entryId, familyId, audience, groupId, sealed.ciphertext)
        } else {
            server.updateTermsEntry(entryId, audience, groupId, sealed.ciphertext)
        }
        if (groupId == null) {
            engine.rememberOwnTermsKey(entryId, sealed.key, null)
            engine.updateBackup(force = true)
        } else {
            engine.sendTermsKey(groupId, entryId, sealed.key)
        }
        syncCircle(familyId)
        return entryId
    }

    suspend fun delete(familyId: String, entry: TermsEntry) {
        server.deleteTermsEntry(entry.id)
        engine.forgetTermsKeys(entry.id)
        syncCircle(familyId)
        engine.updateBackup()
    }

    /**
     * Keeps the person's circle group (if they have one in [familyId]) equal to
     * everyone whose newest entry from them is great or fine, then adds or
     * removes devices and re-sends circle entry keys to newcomers.
     */
    suspend fun syncCircle(familyId: String) {
        val circle = server.groups().firstOrNull {
            it.kind == GroupKind.CIRCLE && it.familyId == familyId && it.ownerUserId == me
        } ?: return
        server.setCircleMembers(circle.id, currentGoodTerms(familyId, exceptEntry = null).toList())
        if (engine.ensureGroup(circle.id) == GroupStatus.Ready) {
            engine.reconcileDetailed(circle.id)
            engine.resendTermsKeys()
        }
    }

    /** People whose newest readable entry by the person is great or fine. */
    private suspend fun currentGoodTerms(familyId: String, exceptEntry: String?): Set<String> {
        val mine = server.termsEntries(familyId)
            .filter { it.authorId == me && it.id != exceptEntry }
            .mapNotNull { row -> engine.openTermsEntry(row)?.let { row to it } }
        return mine.groupBy { it.second.subjectUser }
            .mapNotNull { (subject, list) ->
                val newest = list.maxBy { it.first.updatedAt.orEmpty() }
                subject.takeIf { TermsStatus.isGoodTerms(newest.second.status) }
            }
            .toSet()
    }
}
