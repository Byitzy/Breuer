package center.breuer.app.ui.feed

import android.content.Context
import android.net.Uri
import androidx.annotation.StringRes
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import center.breuer.app.R
import center.breuer.app.data.ImageProcessing
import center.breuer.app.data.Post
import center.breuer.app.data.Repository
import center.breuer.app.ui.main.FamilyContext
import center.breuer.app.ui.toMessageRes
import center.breuer.app.util.parseTimestamp
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class FeedUiState(
    val posts: List<Post> = emptyList(),
    val imageUrls: Map<String, String> = emptyMap(),
    val authorNames: Map<String, String> = emptyMap(),
    val initialLoading: Boolean = true,
    val refreshing: Boolean = false,
    val loadingMore: Boolean = false,
    val endReached: Boolean = false,
    val draft: String = "",
    val draftImage: Uri? = null,
    val posting: Boolean = false,
    @StringRes val errorRes: Int? = null,
)

class FeedViewModel(
    private val repo: Repository,
    private val appContext: Context,
    val ctx: FamilyContext,
) : ViewModel() {

    private val _state = MutableStateFlow(FeedUiState())
    val state = _state.asStateFlow()
    private var pageJob: Job? = null

    init {
        refresh(initial = true)
        subscribeToNewPosts()
    }

    fun canDelete(post: Post) = post.authorId == ctx.userId || ctx.isAdmin

    fun refresh(initial: Boolean = false) {
        pageJob?.cancel()
        _state.update { it.copy(refreshing = !initial, errorRes = null) }
        pageJob = viewModelScope.launch {
            runCatching {
                val names = repo.members(ctx.familyId).associate { it.userId to it.displayName }
                val posts = repo.posts(ctx.familyId, 0, PAGE_SIZE)
                val urls = repo.signedUrls(posts.mapNotNull { it.imagePath })
                Triple(names, posts, urls)
            }.onSuccess { (names, posts, urls) ->
                _state.update {
                    it.copy(
                        posts = posts,
                        imageUrls = urls,
                        authorNames = names,
                        endReached = posts.size < PAGE_SIZE,
                        initialLoading = false,
                        refreshing = false,
                    )
                }
            }.onFailure { e ->
                _state.update { it.copy(initialLoading = false, refreshing = false, errorRes = e.toMessageRes()) }
            }
        }
    }

    fun loadMore() {
        val s = _state.value
        if (s.loadingMore || s.endReached || s.initialLoading || s.refreshing) return
        _state.update { it.copy(loadingMore = true) }
        viewModelScope.launch {
            runCatching {
                val page = repo.posts(ctx.familyId, s.posts.size.toLong(), PAGE_SIZE)
                page to repo.signedUrls(page.mapNotNull { it.imagePath })
            }.onSuccess { (page, urls) ->
                _state.update { cur ->
                    val known = cur.posts.mapTo(HashSet()) { it.id }
                    cur.copy(
                        posts = cur.posts + page.filter { it.id !in known },
                        imageUrls = cur.imageUrls + urls,
                        endReached = page.size < PAGE_SIZE,
                        loadingMore = false,
                    )
                }
            }.onFailure { e ->
                _state.update { it.copy(loadingMore = false, errorRes = e.toMessageRes()) }
            }
        }
    }

    private fun subscribeToNewPosts() {
        viewModelScope.launch {
            repo.newPosts(ctx.familyId)
                // If realtime is unavailable the feed still updates on pull-to-refresh.
                .catch { }
                .collect { addPost(it) }
        }
    }

    private suspend fun addPost(post: Post) {
        if (_state.value.posts.any { it.id == post.id }) return
        val urls = runCatching { repo.signedUrls(listOfNotNull(post.imagePath)) }.getOrDefault(emptyMap())
        val names = if (post.authorId !in _state.value.authorNames) {
            runCatching { repo.members(ctx.familyId).associate { it.userId to it.displayName } }.getOrNull()
        } else {
            null
        }
        _state.update { cur ->
            if (cur.posts.any { it.id == post.id }) {
                cur
            } else {
                cur.copy(
                    posts = (listOf(post) + cur.posts).sortedByDescending { parseTimestamp(it.createdAt) },
                    imageUrls = cur.imageUrls + urls,
                    authorNames = names ?: cur.authorNames,
                )
            }
        }
    }

    fun onDraftChange(text: String) = _state.update { it.copy(draft = text.take(MAX_BODY)) }

    fun onImagePicked(uri: Uri?) = _state.update { it.copy(draftImage = uri) }

    fun submit() {
        val s = _state.value
        if (s.posting || (s.draft.isBlank() && s.draftImage == null)) return
        _state.update { it.copy(posting = true, errorRes = null) }
        viewModelScope.launch {
            runCatching {
                val jpeg = s.draftImage?.let { ImageProcessing.prepareJpeg(appContext, it) }
                repo.createPost(ctx.familyId, s.draft, jpeg)
            }.onSuccess { post ->
                _state.update { it.copy(posting = false, draft = "", draftImage = null) }
                addPost(post)
            }.onFailure { e ->
                _state.update { it.copy(posting = false, errorRes = e.toMessageRes(R.string.feed_error_post)) }
            }
        }
    }

    fun delete(post: Post) {
        viewModelScope.launch {
            runCatching { repo.deletePost(post) }
                .onSuccess { _state.update { cur -> cur.copy(posts = cur.posts.filterNot { it.id == post.id }) } }
                .onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes(R.string.feed_error_delete)) } }
        }
    }

    fun dismissError() = _state.update { it.copy(errorRes = null) }

    companion object {
        const val PAGE_SIZE = 30L
        const val MAX_BODY = 5000
    }
}
