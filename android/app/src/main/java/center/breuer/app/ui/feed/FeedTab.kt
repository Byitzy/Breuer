package center.breuer.app.ui.feed

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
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
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Warning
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
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import center.breuer.app.AppContainer
import center.breuer.app.R
import center.breuer.app.e2ee.AttachmentPayload
import center.breuer.app.e2ee.DeviceStatus
import center.breuer.app.e2ee.E2eeManager
import center.breuer.app.e2ee.GroupStatus
import center.breuer.app.e2ee.StoredPost
import center.breuer.app.ui.ButtonProgress
import center.breuer.app.ui.ConfirmDialog
import center.breuer.app.ui.LoadingBox
import center.breuer.app.ui.keyedViewModel
import center.breuer.app.ui.main.FamilyContext
import center.breuer.app.ui.relativeTimeText
import center.breuer.app.util.relativeTime
import coil3.compose.AsyncImage
import java.io.File
import java.time.Instant
import java.time.ZoneId

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FeedTab(container: AppContainer, ctx: FamilyContext, onOpenSetup: () -> Unit) {
    val manager = container.e2ee(ctx.userId)
    val vm = keyedViewModel("feed-${ctx.familyId}-${ctx.userId}") {
        FeedViewModel(container.repository, manager, container.appContext, ctx)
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

    Box(Modifier.fillMaxSize()) {
        when (state.deviceStatus) {
            DeviceStatus.LOADING -> LoadingBox()
            DeviceStatus.FAILED -> StatusCard(
                icon = Icons.Filled.Warning,
                title = stringResource(R.string.feed_setup_title),
                body = stringResource(R.string.feed_device_failed),
                actionLabel = stringResource(R.string.action_try_again),
                onAction = vm::retrySetup,
            )
            DeviceStatus.NEEDS_FIRST_DEVICE, DeviceStatus.NEEDS_APPROVAL -> StatusCard(
                icon = Icons.Filled.Lock,
                title = stringResource(R.string.feed_setup_title),
                body = stringResource(R.string.feed_setup_body),
                actionLabel = stringResource(R.string.feed_setup_action),
                onAction = onOpenSetup,
            )
            DeviceStatus.TRUSTED -> PullToRefreshBox(
                isRefreshing = state.refreshing,
                onRefresh = vm::refresh,
                modifier = Modifier.fillMaxSize(),
            ) {
                val group = state.group
                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxSize(),
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                    contentPadding = PaddingValues(16.dp),
                ) {
                    when (group?.status) {
                        null -> item(key = "loading") {
                            Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator()
                            }
                        }
                        GroupStatus.WaitingForWelcome -> item(key = "waiting") {
                            InfoCard(Icons.Filled.Lock, stringResource(R.string.feed_waiting_title), stringResource(R.string.feed_waiting_body))
                        }
                        GroupStatus.Blocked -> item(key = "blocked") {
                            InfoCard(Icons.Filled.Warning, stringResource(R.string.feed_blocked_title), stringResource(R.string.feed_blocked_body))
                        }
                        GroupStatus.Ready -> item(key = "composer") {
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
                    }
                    if (group?.status == GroupStatus.Ready && state.loaded && state.posts.isEmpty()) {
                        item(key = "empty") {
                            Text(
                                stringResource(R.string.feed_empty),
                                style = MaterialTheme.typography.bodyLarge,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(vertical = 32.dp, horizontal = 8.dp),
                            )
                        }
                    }
                    items(state.posts, key = { it.messageId }) { post ->
                        PostCard(
                            post = post,
                            manager = vm.manager,
                            authorName = state.authorNames[post.senderUser]?.takeIf { it.isNotBlank() }
                                ?: stringResource(R.string.unknown_member),
                            canDelete = vm.canDelete(post),
                            onDelete = { pendingDelete = post },
                            onOpenPhoto = { openPhoto = it },
                        )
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
    openPhoto?.let { photo ->
        PhotoDialog(manager = vm.manager, attachment = photo, onDismiss = { openPhoto = null })
    }
}

@Composable
internal fun StatusCard(icon: ImageVector, title: String, body: String, actionLabel: String, onAction: () -> Unit) {
    Column(
        Modifier.fillMaxSize().padding(16.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        InfoCard(icon, title, body) {
            Button(onClick = onAction, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                Text(actionLabel)
            }
        }
    }
}

@Composable
internal fun InfoCard(icon: ImageVector, title: String, body: String, action: (@Composable () -> Unit)? = null) {
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(icon, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                Spacer(Modifier.width(10.dp))
                Text(title, style = MaterialTheme.typography.titleLarge)
            }
            Text(body, style = MaterialTheme.typography.bodyLarge)
            action?.invoke()
        }
    }
}

@Composable
internal fun Composer(
    text: String,
    hasImage: Boolean,
    imageModel: Any?,
    posting: Boolean,
    onTextChange: (String) -> Unit,
    onImagePicked: (android.net.Uri?) -> Unit,
    onSubmit: () -> Unit,
    placeholder: String? = null,
) {
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) onImagePicked(uri)
    }
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.Lock, contentDescription = null, modifier = Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.width(6.dp))
                Text(
                    stringResource(R.string.feed_encrypted_note),
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            OutlinedTextField(
                value = text,
                onValueChange = onTextChange,
                placeholder = { Text(placeholder ?: stringResource(R.string.feed_composer_placeholder)) },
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
internal fun PostCard(
    post: StoredPost,
    manager: E2eeManager,
    authorName: String,
    canDelete: Boolean,
    onDelete: () -> Unit,
    onOpenPhoto: (AttachmentPayload) -> Unit,
) {
    val created = remember(post.messageId) { manager.sentAt(post) }
    val photos = remember(post.messageId) { post.payload.attachments.filter { it.role == null } }
    val thumbs = remember(post.messageId) { post.payload.attachments.filter { it.role == "thumb" } }
    Card(modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(authorName, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text(
                        relativeTimeText(relativeTime(created, Instant.now(), ZoneId.systemDefault())),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (canDelete) {
                    IconButton(onClick = onDelete) {
                        Icon(Icons.Filled.Delete, contentDescription = stringResource(R.string.feed_delete_post))
                    }
                }
            }
            if (post.payload.body.isNotBlank()) {
                Text(post.payload.body, style = MaterialTheme.typography.bodyLarge)
            }
            photos.forEachIndexed { i, full ->
                val preview = thumbs.getOrNull(i) ?: full
                EncryptedImage(
                    manager = manager,
                    attachment = preview,
                    aspect = full.w.toFloat() / full.h.coerceAtLeast(1),
                    contentDescription = stringResource(R.string.feed_photo_by, authorName),
                    modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).clickable { onOpenPhoto(full) },
                )
            }
        }
    }
}

/** Downloads, decrypts and shows one attachment. */
@Composable
internal fun EncryptedImage(
    manager: E2eeManager,
    attachment: AttachmentPayload,
    aspect: Float,
    contentDescription: String,
    modifier: Modifier = Modifier,
    contentScale: ContentScale = ContentScale.Crop,
) {
    val result by produceState<Result<File>?>(null, attachment.path) {
        value = runCatching { manager.attachmentFile(attachment) }
    }
    Box(modifier.aspectRatio(aspect.coerceIn(0.3f, 3f)), contentAlignment = Alignment.Center) {
        val r = result
        when {
            r == null -> CircularProgressIndicator()
            r.isSuccess -> AsyncImage(
                model = r.getOrNull(),
                contentDescription = contentDescription,
                contentScale = contentScale,
                modifier = Modifier.fillMaxSize(),
            )
            else -> Text(
                stringResource(R.string.feed_photo_unavailable),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
internal fun PhotoDialog(manager: E2eeManager, attachment: AttachmentPayload, onDismiss: () -> Unit) {
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().clickable(onClick = onDismiss), contentAlignment = Alignment.Center) {
            EncryptedImage(
                manager = manager,
                attachment = attachment,
                aspect = attachment.w.toFloat() / attachment.h.coerceAtLeast(1),
                contentDescription = stringResource(R.string.feed_photo_open),
                contentScale = ContentScale.Fit,
                modifier = Modifier.fillMaxWidth(),
            )
            IconButton(onClick = onDismiss, modifier = Modifier.align(Alignment.TopEnd).padding(16.dp)) {
                Icon(Icons.Filled.Close, contentDescription = stringResource(R.string.action_back), tint = MaterialTheme.colorScheme.onPrimary)
            }
        }
    }
}
