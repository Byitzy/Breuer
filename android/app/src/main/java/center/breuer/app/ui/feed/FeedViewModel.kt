package center.breuer.app.ui.feed

import android.content.Context
import android.net.Uri
import androidx.annotation.StringRes
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import center.breuer.app.R
import center.breuer.app.data.ImageProcessing
import center.breuer.app.data.Repository
import center.breuer.app.e2ee.DeviceStatus
import center.breuer.app.e2ee.E2eeManager
import center.breuer.app.e2ee.FamilyGroupState
import center.breuer.app.e2ee.MAX_POST_BODY
import center.breuer.app.e2ee.StoredPost
import center.breuer.app.ui.main.FamilyContext
import center.breuer.app.ui.toMessageRes
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class FeedUiState(
    val deviceStatus: DeviceStatus = DeviceStatus.LOADING,
    val group: FamilyGroupState? = null,
    val posts: List<StoredPost> = emptyList(),
    val authorNames: Map<String, String> = emptyMap(),
    val limit: Int = FeedViewModel.PAGE_SIZE,
    val loaded: Boolean = false,
    val refreshing: Boolean = false,
    val draft: String = "",
    val draftImage: Uri? = null,
    val posting: Boolean = false,
    @StringRes val errorRes: Int? = null,
) {
    val endReached: Boolean get() = posts.size < limit
}

/**
 * The encrypted family feed: decrypted posts come from the phone's local
 * store (newest first, 30 more at a time); new posts are encrypted to the
 * family's MLS group.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class FeedViewModel(
    private val repo: Repository,
    val manager: E2eeManager,
    private val appContext: Context,
    val ctx: FamilyContext,
) : ViewModel() {

    private val _state = MutableStateFlow(FeedUiState())
    val state = _state.asStateFlow()
    private val limit = MutableStateFlow(PAGE_SIZE)

    init {
        viewModelScope.launch {
            manager.status.collect { s -> _state.update { it.copy(deviceStatus = s) } }
        }
        viewModelScope.launch {
            manager.groups.map { it[ctx.familyId] }.distinctUntilChanged().collect { g ->
                _state.update { it.copy(group = g) }
            }
        }
        viewModelScope.launch {
            manager.groups.map { it[ctx.familyId]?.groupId }.distinctUntilChanged()
                .flatMapLatest { gid ->
                    if (gid == null) flowOf(emptyList<StoredPost>() to PAGE_SIZE)
                    else limit.flatMapLatest { n -> manager.posts(gid, n).map { it to n } }
                }
                .collect { (posts, n) -> _state.update { it.copy(posts = posts, limit = n, loaded = true) } }
        }
        viewModelScope.launch {
            combine(manager.status, manager.groups.map { it[ctx.familyId] }) { s, g -> s to g }
                .collect { (s, g) -> if (s == DeviceStatus.TRUSTED && g == null) runCatching { manager.openFamily(ctx.familyId) } }
        }
        loadNames()
    }

    private fun loadNames() {
        viewModelScope.launch {
            runCatching { repo.members(ctx.familyId).associate { it.userId to it.displayName } }
                .onSuccess { names -> _state.update { it.copy(authorNames = names) } }
        }
    }

    fun canDelete(post: StoredPost) = post.senderUser == ctx.userId || ctx.isAdmin

    fun retrySetup() = manager.start()

    fun refresh() {
        if (_state.value.refreshing) return
        _state.update { it.copy(refreshing = true, errorRes = null) }
        viewModelScope.launch {
            runCatching { manager.refresh(ctx.familyId) }
                .onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes()) } }
            loadNames()
            _state.update { it.copy(refreshing = false) }
        }
    }

    fun loadMore() {
        val s = _state.value
        if (!s.loaded || s.endReached) return
        limit.value = s.limit + PAGE_SIZE
    }

    fun onDraftChange(text: String) = _state.update { it.copy(draft = text.take(MAX_POST_BODY)) }

    fun onImagePicked(uri: Uri?) = _state.update { it.copy(draftImage = uri) }

    fun submit() {
        val s = _state.value
        val group = s.group ?: return
        if (s.posting || (s.draft.isBlank() && s.draftImage == null)) return
        _state.update { it.copy(posting = true, errorRes = null) }
        viewModelScope.launch {
            runCatching {
                val photo = s.draftImage?.let { ImageProcessing.preparePhoto(appContext, it) }
                manager.sendPost(group.groupId, s.draft.trim(), listOfNotNull(photo))
            }.onSuccess {
                _state.update { it.copy(posting = false, draft = "", draftImage = null) }
            }.onFailure { e ->
                _state.update { it.copy(posting = false, errorRes = e.toMessageRes(R.string.feed_error_post)) }
            }
        }
    }

    fun delete(post: StoredPost) {
        viewModelScope.launch {
            runCatching { manager.deletePost(post) }
                .onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes(R.string.feed_error_delete)) } }
        }
    }

    fun dismissError() = _state.update { it.copy(errorRes = null) }

    companion object {
        const val PAGE_SIZE = 30
    }
}
