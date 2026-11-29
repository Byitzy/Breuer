package centre.breuer.app.ui.feed

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import centre.breuer.app.AppContainer
import centre.breuer.app.R
import centre.breuer.app.data.Post
import centre.breuer.app.ui.ButtonProgress
import centre.breuer.app.ui.ConfirmDialog
import centre.breuer.app.ui.LoadingBox
import centre.breuer.app.ui.keyedViewModel
import centre.breuer.app.ui.main.FamilyContext
import centre.breuer.app.ui.relativeTimeText
import centre.breuer.app.util.parseTimestamp
import centre.breuer.app.util.relativeTime
import coil3.compose.AsyncImage
import java.time.Instant
import java.time.ZoneId

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FeedTab(container: AppContainer, ctx: FamilyContext) {
    val vm = keyedViewModel("feed-${ctx.familyId}-${ctx.userId}") {
        FeedViewModel(container.repository, container.appContext, ctx)
    }
    val state by vm.state.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    val errorText = state.errorRes?.let { stringResource(it) }
    LaunchedEffect(errorText) {
        if (errorText != null) {
            snackbar.showSnackbar(errorText)
            vm.dismissError()
        }
    }
    var pendingDelete by remember { mutableStateOf<Post?>(null) }
    val listState = rememberLazyListState()
    val nearEnd by remember {
        derivedStateOf {
            val last = listState.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0
            last >= listState.layoutInfo.totalItemsCount - 5
        }
    }
    LaunchedEffect(nearEnd, state.posts.size) { if (nearEnd) vm.loadMore() }

    Box(Modifier.fillMaxSize()) {
        if (state.initialLoading) {
            LoadingBox()
        } else {
            PullToRefreshBox(
                isRefreshing = state.refreshing,
                onRefresh = { vm.refresh() },
                modifier = Modifier.fillMaxSize(),
            ) {
                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxSize(),
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                    contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp),
                ) {
                    item(key = "composer") {
                        Composer(
                            text = state.draft,
                            hasImage = state.draftImage != null,
                            imageModel = state.draftImage,
                            posting = state.posting,
                            onTextChange = vm::onDraftChange,
                            onImagePicked = vm::onImagePicked,
                            onSubmit = vm::submit,
                        )
                    }
                    if (state.posts.isEmpty()) {
                        item(key = "empty") {
                            Text(
                                stringResource(R.string.feed_empty),
                                style = MaterialTheme.typography.bodyLarge,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(vertical = 32.dp, horizontal = 8.dp),
                            )
                        }
                    }
                    items(state.posts, key = { it.id }) { post ->
                        PostCard(
                            post = post,
                            authorName = state.authorNames[post.authorId]?.takeIf { it.isNotBlank() }
                                ?: stringResource(R.string.unknown_member),
                            imageUrl = post.imagePath?.let { state.imageUrls[it] },
                            canDelete = vm.canDelete(post),
                            onDelete = { pendingDelete = post },
                        )
                    }
                    if (state.loadingMore) {
                        item(key = "more") {
                            Box(Modifier.fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator()
                            }
                        }
                    }
                }
            }
        }
        SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter))
    }

    pendingDelete?.let { post ->
        ConfirmDialog(
            title = stringResource(R.string.feed_delete_title),
            text = stringResource(R.string.feed_delete_body),
            confirmLabel = stringResource(R.string.action_delete),
            onConfirm = { vm.delete(post) },
            onDismiss = { pendingDelete = null },
        )
    }
}

@Composable
private fun Composer(
    text: String,
    hasImage: Boolean,
    imageModel: Any?,
    posting: Boolean,
    onTextChange: (String) -> Unit,
    onImagePicked: (android.net.Uri?) -> Unit,
    onSubmit: () -> Unit,
) {
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) onImagePicked(uri)
    }
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            OutlinedTextField(
                value = text,
                onValueChange = onTextChange,
                placeholder = { Text(stringResource(R.string.feed_composer_placeholder)) },
                enabled = !posting,
                minLines = 2,
                maxLines = 8,
                modifier = Modifier.fillMaxWidth(),
            )
            if (hasImage) {
                Box {
                    AsyncImage(
                        model = imageModel,
                        contentDescription = stringResource(R.string.feed_selected_photo),
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxWidth().heightIn(max = 220.dp).clip(RoundedCornerShape(12.dp)),
                    )
                    IconButton(
                        onClick = { onImagePicked(null) },
                        enabled = !posting,
                        modifier = Modifier.align(Alignment.TopEnd),
                    ) {
                        Icon(
                            Icons.Filled.Close,
                            contentDescription = stringResource(R.string.feed_remove_photo),
                            tint = MaterialTheme.colorScheme.onPrimary,
                        )
                    }
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                OutlinedButton(
                    onClick = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                    enabled = !posting,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Icon(Icons.Filled.Add, contentDescription = null, modifier = Modifier.size(20.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(stringResource(if (hasImage) R.string.feed_change_photo else R.string.feed_add_photo))
                }
                Spacer(Modifier.weight(1f))
                Button(
                    onClick = onSubmit,
                    enabled = !posting && (text.isNotBlank() || hasImage),
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    if (posting) {
                        ButtonProgress()
                    } else {
                        Icon(Icons.AutoMirrored.Filled.Send, contentDescription = null, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(stringResource(R.string.feed_post_action))
                    }
                }
            }
        }
    }
}

@Composable
private fun PostCard(
    post: Post,
    authorName: String,
    imageUrl: String?,
    canDelete: Boolean,
    onDelete: () -> Unit,
) {
    val created = remember(post.createdAt) { runCatching { parseTimestamp(post.createdAt) }.getOrNull() }
    Card(modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(authorName, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    if (created != null) {
                        Text(
                            relativeTimeText(relativeTime(created, Instant.now(), ZoneId.systemDefault())),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                if (canDelete) {
                    IconButton(onClick = onDelete) {
                        Icon(Icons.Filled.Delete, contentDescription = stringResource(R.string.feed_delete_post))
                    }
                }
            }
            if (post.body.isNotBlank()) {
                Text(post.body, style = MaterialTheme.typography.bodyLarge)
            }
            if (post.imagePath != null) {
                AsyncImage(
                    model = imageUrl,
                    contentDescription = stringResource(R.string.feed_photo_by, authorName),
                    contentScale = ContentScale.FillWidth,
                    modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)),
                )
            }
        }
    }
}
