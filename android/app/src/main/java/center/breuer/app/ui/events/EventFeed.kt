package center.breuer.app.ui.events

import android.content.Context
import android.net.Uri
import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import center.breuer.app.R
import center.breuer.app.data.ImageProcessing
import center.breuer.app.data.Repository
import center.breuer.app.e2ee.AttachmentPayload
import center.breuer.app.e2ee.E2eeManager
import center.breuer.app.e2ee.GroupStatus
import center.breuer.app.e2ee.MAX_POST_BODY
import center.breuer.app.e2ee.StoredPost
import center.breuer.app.ui.ConfirmDialog
import center.breuer.app.ui.feed.Composer
import center.breuer.app.ui.feed.InfoCard
import center.breuer.app.ui.feed.PhotoDialog
import center.breuer.app.ui.feed.PostCard
import center.breuer.app.ui.toMessageRes
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class EventFeedUiState(
    val status: GroupStatus? = null,
    val posts: List<StoredPost> = emptyList(),
    val names: Map<String, String> = emptyMap(),
    val limit: Int = EventFeedViewModel.PAGE_SIZE,
    val draft: String = "",
    val draftImage: Uri? = null,
    val posting: Boolean = false,
    @StringRes val errorRes: Int? = null,
) {
    val endReached: Boolean get() = posts.size < limit
}

/** A joint event's encrypted feed (group kind `event_feed`; same post format as the family feed). */
@OptIn(ExperimentalCoroutinesApi::class)
class EventFeedViewModel(
    private val repo: Repository,
    val manager: E2eeManager,
    private val appContext: Context,
    val groupId: String,
    val userId: String,
) : ViewModel() {
    private val _state = MutableStateFlow(EventFeedUiState())
    val state = _state.asStateFlow()
    private val limit = MutableStateFlow(PAGE_SIZE)

    init {
        viewModelScope.launch {
            limit.flatMapLatest { n -> manager.posts(groupId, n).map { it to n } }.collect { (posts, n) ->
                _state.update { it.copy(posts = posts, limit = n) }
                val unknown = posts.map { it.senderUser }.toSet() - _state.value.names.keys
                if (unknown.isNotEmpty()) {
                    runCatching { repo.names(unknown) }.onSuccess { n2 -> _state.update { it.copy(names = it.names + n2) } }
                }
            }
        }
        viewModelScope.launch {
            manager.allGroups.map { it[groupId]?.status }.collect { s -> if (s != null) _state.update { it.copy(status = s) } }
        }
        viewModelScope.launch {
            runCatching { manager.openGroup(groupId) }
                .onSuccess { s -> _state.update { it.copy(status = s) } }
                .onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes()) } }
        }
    }

    fun loadMore() {
        val s = _state.value
        if (!s.endReached) limit.value = s.limit + PAGE_SIZE
    }

    fun onDraftChange(text: String) = _state.update { it.copy(draft = text.take(MAX_POST_BODY)) }

    fun onImagePicked(uri: Uri?) = _state.update { it.copy(draftImage = uri) }

    fun submit() {
        val s = _state.value
        if (s.posting || (s.draft.isBlank() && s.draftImage == null)) return
        _state.update { it.copy(posting = true, errorRes = null) }
        viewModelScope.launch {
            runCatching {
                val photo = s.draftImage?.let { ImageProcessing.preparePhoto(appContext, it) }
                manager.sendPost(groupId, s.draft.trim(), listOfNotNull(photo))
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

/**
 * [canModerate]: the person is an admin of a family linked to the event, so
 * they may remove anyone's post and its photos (the server allows it).
 */
@Composable
fun EventFeed(vm: EventFeedViewModel, readOnly: Boolean, canModerate: Boolean) {
    val state by vm.state.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    val errorText = state.errorRes?.let { stringResource(it) }
    LaunchedEffect(errorText) {
        if (errorText != null) {
            snackbar.showSnackbar(errorText)
            vm.dismissError()
        }
    }
    var pendingDelete by remember { mutableStateOf<StoredPost?>(null) }
    var openPhoto by remember { mutableStateOf<AttachmentPayload?>(null) }
    val listState = rememberLazyListState()
    val nearEnd by remember {
        derivedStateOf {
            val last = listState.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0
            last >= listState.layoutInfo.totalItemsCount - 5
        }
    }
    LaunchedEffect(nearEnd, state.posts.size) { if (nearEnd) vm.loadMore() }
    val unknown = stringResource(R.string.unknown_member)

    Box(Modifier.fillMaxSize()) {
        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxSize(),
            verticalArrangement = Arrangement.spacedBy(14.dp),
            contentPadding = PaddingValues(16.dp),
        ) {
            when (state.status) {
                null -> item(key = "loading") {
                    Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                }
                GroupStatus.WaitingForWelcome -> item(key = "waiting") {
                    InfoCard(Icons.Filled.Lock, stringResource(R.string.feed_waiting_title), stringResource(R.string.event_feed_waiting_body))
                }
                GroupStatus.Blocked -> item(key = "blocked") {
                    InfoCard(Icons.Filled.Warning, stringResource(R.string.feed_blocked_title), stringResource(R.string.feed_blocked_body))
                }
                GroupStatus.Ready -> if (!readOnly) {
                    item(key = "composer") {
                        Composer(
                            text = state.draft,
                            hasImage = state.draftImage != null,
                            imageModel = state.draftImage,
                            posting = state.posting,
                            onTextChange = vm::onDraftChange,
                            onImagePicked = vm::onImagePicked,
                            onSubmit = vm::submit,
                            placeholder = stringResource(R.string.event_feed_placeholder),
                        )
                    }
                }
            }
            if (state.status == GroupStatus.Ready && state.posts.isEmpty()) {
                item(key = "empty") {
                    Text(
                        stringResource(R.string.event_feed_empty),
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(vertical = 24.dp, horizontal = 8.dp),
                    )
                }
            }
            items(state.posts, key = { it.messageId }) { post ->
                PostCard(
                    post = post,
                    manager = vm.manager,
                    authorName = state.names[post.senderUser]?.ifBlank { null } ?: unknown,
                    canDelete = (post.senderUser == vm.userId || canModerate) && !readOnly,
                    onDelete = { pendingDelete = post },
                    onOpenPhoto = { openPhoto = it },
                )
            }
        }
        SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter))
    }
    pendingDelete?.let { post ->
        ConfirmDialog(
            title = stringResource(R.string.feed_delete_title),
            text = stringResource(R.string.event_feed_delete_body),
            confirmLabel = stringResource(R.string.action_delete),
            onConfirm = { vm.delete(post) },
            onDismiss = { pendingDelete = null },
        )
    }
    openPhoto?.let { photo -> PhotoDialog(manager = vm.manager, attachment = photo, onDismiss = { openPhoto = null }) }
}
