package center.breuer.app.ui.chats

import android.content.Context
import android.net.Uri
import androidx.annotation.StringRes
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import center.breuer.app.R
import center.breuer.app.data.ImageProcessing
import center.breuer.app.data.Membership
import center.breuer.app.data.Person
import center.breuer.app.data.Repository
import center.breuer.app.e2ee.E2eeManager
import center.breuer.app.e2ee.GroupStatus
import center.breuer.app.e2ee.MAX_CHAT_BODY
import center.breuer.app.e2ee.StoredChatMessage
import center.breuer.app.ui.toMessageRes
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class ChatUiState(
    val status: GroupStatus? = null,
    val messages: List<StoredChatMessage> = emptyList(),
    val limit: Int = ChatViewModel.PAGE_SIZE,
    val names: Map<String, String> = emptyMap(),
    val members: List<String> = emptyList(),
    val isDirect: Boolean = false,
    val title: String? = null,
    val draft: String = "",
    val draftImage: Uri? = null,
    val replyTo: StoredChatMessage? = null,
    val sending: Boolean = false,
    val people: List<Person> = emptyList(),
    val peopleLoading: Boolean = false,
    val busy: Boolean = false,
    val left: Boolean = false,
    @StringRes val errorRes: Int? = null,
) {
    val endReached: Boolean get() = messages.size < limit
}

/**
 * One conversation: a chat (with [chatId]) or a joint event's chat
 * (without). Messages are decrypted into the phone's store and shown from
 * there, newest first.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ChatViewModel(
    private val repo: Repository,
    val manager: E2eeManager,
    private val appContext: Context,
    val groupId: String,
    val chatId: String?,
    val userId: String,
    private val memberships: List<Membership>,
) : ViewModel() {
    private val _state = MutableStateFlow(ChatUiState())
    val state = _state.asStateFlow()
    private val limit = MutableStateFlow(PAGE_SIZE)

    init {
        viewModelScope.launch {
            limit.flatMapLatest { n -> manager.chatMessages(groupId, n).map { it to n } }.collect { (list, n) ->
                _state.update { it.copy(messages = list, limit = n) }
                list.firstOrNull()?.let { manager.markChatRead(groupId, it.messageId) }
                val unknown = list.map { it.senderUser }.toSet() - _state.value.names.keys
                if (unknown.isNotEmpty()) loadNames(unknown)
            }
        }
        viewModelScope.launch {
            manager.chatTitles().map { it[groupId] }.collect { t -> _state.update { it.copy(title = t) } }
        }
        viewModelScope.launch {
            manager.allGroups.map { it[groupId]?.status }.collect { s -> if (s != null) _state.update { it.copy(status = s) } }
        }
        viewModelScope.launch { manager.changes.collect { loadChat() } }
        open()
    }

    private fun open() {
        viewModelScope.launch {
            runCatching { manager.openGroup(groupId) }
                .onSuccess { s -> _state.update { it.copy(status = s) } }
                .onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes()) } }
            loadChat()
        }
    }

    private suspend fun loadChat() {
        if (chatId == null) return
        runCatching { manager.chats().firstOrNull { it.id == chatId } }
            .onSuccess { row ->
                if (row == null) {
                    _state.update { it.copy(left = true) }
                } else {
                    _state.update { it.copy(members = row.members, isDirect = row.isDirect) }
                    loadNames(row.members.toSet())
                }
            }
    }

    private fun loadNames(ids: Set<String>) {
        viewModelScope.launch {
            runCatching { repo.names(ids) }.onSuccess { n -> _state.update { it.copy(names = it.names + n) } }
        }
    }

    fun refresh() = open()

    fun loadMore() {
        val s = _state.value
        if (s.endReached) return
        limit.value = s.limit + PAGE_SIZE
    }

    fun onDraftChange(text: String) = _state.update { it.copy(draft = text.take(MAX_CHAT_BODY)) }

    fun onImagePicked(uri: Uri?) = _state.update { it.copy(draftImage = uri) }

    fun replyTo(message: StoredChatMessage?) = _state.update { it.copy(replyTo = message) }

    fun send() {
        val s = _state.value
        if (s.sending || (s.draft.isBlank() && s.draftImage == null) || s.status != GroupStatus.Ready) return
        _state.update { it.copy(sending = true, errorRes = null) }
        viewModelScope.launch {
            runCatching {
                val photo = s.draftImage?.let { ImageProcessing.preparePhoto(appContext, it) }
                manager.sendChatMessage(groupId, s.draft.trim(), listOfNotNull(photo), s.replyTo?.payload?.id)
            }.onSuccess {
                _state.update { it.copy(sending = false, draft = "", draftImage = null, replyTo = null) }
            }.onFailure { e ->
                _state.update { it.copy(sending = false, errorRes = e.toMessageRes(R.string.chat_error_send)) }
            }
        }
    }

    fun rename(title: String) {
        if (title.isBlank()) return
        busy {
            manager.renameChat(groupId, title)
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

    fun addMembers(userIds: List<String>) {
        val chat = chatId ?: return
        busy {
            for (u in userIds) manager.addChatMember(chat, groupId, u)
            loadChat()
        }
    }

    /** Leaves the chat; the screen closes when [ChatUiState.left] turns true. */
    fun leave() {
        val chat = chatId ?: return
        busy {
            manager.leaveChat(chat, groupId)
            _state.update { it.copy(left = true) }
        }
    }

    private fun busy(block: suspend () -> Unit) {
        _state.update { it.copy(busy = true, errorRes = null) }
        viewModelScope.launch {
            runCatching { block() }.onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes()) } }
            _state.update { it.copy(busy = false) }
        }
    }

    fun dismissError() = _state.update { it.copy(errorRes = null) }

    companion object {
        const val PAGE_SIZE = 50
    }
}
