package center.breuer.app.ui.chats

import androidx.annotation.StringRes
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import center.breuer.app.R
import center.breuer.app.data.Membership
import center.breuer.app.data.Person
import center.breuer.app.data.Repository
import center.breuer.app.e2ee.ChatCreated
import center.breuer.app.e2ee.ChatRow
import center.breuer.app.e2ee.DeviceStatus
import center.breuer.app.e2ee.E2eeManager
import center.breuer.app.e2ee.GroupKind
import center.breuer.app.e2ee.StoredChatMessage
import center.breuer.app.ui.toMessageRes
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** One row of the chats list. */
data class ChatListItem(
    val chatId: String,
    val groupId: String,
    val isDirect: Boolean,
    /** The group chat's title (from the encrypted `chat_title`), null for direct chats or untitled groups. */
    val title: String?,
    /** Everyone but the person, by name. */
    val otherNames: List<String>,
    val last: StoredChatMessage?,
    val unread: Int,
)

data class ChatsUiState(
    val deviceStatus: DeviceStatus = DeviceStatus.LOADING,
    val loading: Boolean = true,
    val refreshing: Boolean = false,
    val chats: List<ChatListItem> = emptyList(),
    val people: List<Person> = emptyList(),
    val peopleLoading: Boolean = false,
    val creating: Boolean = false,
    @StringRes val errorRes: Int? = null,
)

/**
 * People the person may chat with: everyone in their families and in the
 * active joint events they joined (the server's can_chat_with rule).
 */
suspend fun loadChatCandidates(repo: Repository, manager: E2eeManager, memberships: List<Membership>, me: String): List<Person> {
    val ids = LinkedHashSet<String>()
    for (m in memberships) repo.members(m.familyId).forEach { ids += it.userId }
    manager.server.jointEvents().filter { !it.archived && me in it.members }.forEach { ids += it.members }
    ids.remove(me)
    val names = repo.names(ids)
    return ids.map { Person(it, names[it].orEmpty()) }.sortedBy { it.displayName.lowercase() }
}

/** The chats list: server membership plus the decrypted last message, title and unread count kept on the phone. */
class ChatsViewModel(
    private val repo: Repository,
    val manager: E2eeManager,
    private val memberships: List<Membership>,
    val userId: String,
) : ViewModel() {
    private val _state = MutableStateFlow(ChatsUiState())
    val state = _state.asStateFlow()
    private val rows = MutableStateFlow<List<ChatRow>>(emptyList())
    private val names = MutableStateFlow<Map<String, String>>(emptyMap())

    init {
        viewModelScope.launch { manager.status.collect { s -> _state.update { it.copy(deviceStatus = s) } } }
        viewModelScope.launch {
            combine(
                rows,
                names,
                manager.allGroups,
                manager.lastChatMessages(),
                combine(manager.chatTitles(), manager.unreadCounts()) { t, u -> t to u },
            ) { rows, names, groups, last, (titles, unread) ->
                val groupOfChat = groups.values.filter { it.row.kind == GroupKind.CHAT }.associate { it.row.chatId to it.row.id }
                rows.mapNotNull { row ->
                    val gid = groupOfChat[row.id] ?: return@mapNotNull null
                    ChatListItem(
                        chatId = row.id,
                        groupId = gid,
                        isDirect = row.isDirect,
                        title = if (row.isDirect) null else titles[gid],
                        otherNames = row.members.filter { it != userId }.map { names[it].orEmpty() },
                        last = last[gid],
                        unread = unread[gid] ?: 0,
                    )
                }.sortedByDescending { it.last?.messageId ?: 0L }
            }.collect { list -> _state.update { it.copy(chats = list) } }
        }
        viewModelScope.launch { manager.changes.collect { load() } }
        load()
    }

    fun load(pull: Boolean = false) {
        if (pull) _state.update { it.copy(refreshing = true) }
        viewModelScope.launch {
            runCatching {
                val list = manager.chats()
                if (list.any { c -> manager.allGroups.value.values.none { it.row.chatId == c.id } }) manager.refreshAll()
                rows.value = list
                names.value = repo.names(list.flatMap { it.members }.toSet())
            }.onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes()) } }
            _state.update { it.copy(loading = false, refreshing = false) }
        }
    }

    fun loadPeople() {
        _state.update { it.copy(peopleLoading = true) }
        viewModelScope.launch {
            runCatching { loadChatCandidates(repo, manager, memberships, userId) }
                .onSuccess { people -> _state.update { it.copy(people = people, peopleLoading = false) } }
                .onFailure { e -> _state.update { it.copy(peopleLoading = false, errorRes = e.toMessageRes()) } }
        }
    }

    /** One person: their direct chat (unique); more: a new group chat. */
    fun create(selected: List<String>, title: String, onCreated: (ChatCreated) -> Unit) {
        if (selected.isEmpty() || _state.value.creating) return
        _state.update { it.copy(creating = true, errorRes = null) }
        viewModelScope.launch {
            runCatching { manager.createChat(selected, isDirect = selected.size == 1, title = title.trim().ifBlank { null }) }
                .onSuccess { created ->
                    _state.update { it.copy(creating = false) }
                    load()
                    onCreated(created)
                }
                .onFailure { e -> _state.update { it.copy(creating = false, errorRes = e.toMessageRes(R.string.chats_error_create)) } }
        }
    }

    fun dismissError() = _state.update { it.copy(errorRes = null) }
}
