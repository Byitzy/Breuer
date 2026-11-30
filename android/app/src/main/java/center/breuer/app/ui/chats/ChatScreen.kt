package center.breuer.app.ui.chats

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import center.breuer.app.AppContainer
import center.breuer.app.R
import center.breuer.app.data.Membership
import center.breuer.app.e2ee.AttachmentPayload
import center.breuer.app.e2ee.GroupStatus
import center.breuer.app.e2ee.MAX_CHAT_TITLE
import center.breuer.app.e2ee.StoredChatMessage
import center.breuer.app.ui.ButtonProgress
import center.breuer.app.ui.ConfirmDialog
import center.breuer.app.ui.appLocale
import center.breuer.app.ui.feed.EncryptedImage
import center.breuer.app.ui.feed.InfoCard
import center.breuer.app.ui.feed.PhotoDialog
import center.breuer.app.ui.keyedViewModel
import center.breuer.app.ui.mediumDate
import center.breuer.app.ui.time
import coil3.compose.AsyncImage
import java.time.LocalDate
import java.time.ZoneId

/** A chat as its own screen, with rename, add people and leave. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChatScreen(
    container: AppContainer,
    userId: String,
    memberships: List<Membership>,
    groupId: String,
    chatId: String,
    onBack: () -> Unit,
) {
    val vm = rememberChatViewModel(container, userId, memberships, groupId, chatId)
    val state by vm.state.collectAsStateWithLifecycle()
    var menu by remember { mutableStateOf(false) }
    var renaming by rememberSaveable { mutableStateOf(false) }
    var adding by rememberSaveable { mutableStateOf(false) }
    var confirmLeave by rememberSaveable { mutableStateOf(false) }
    var showMembers by rememberSaveable { mutableStateOf(false) }
    val unknown = stringResource(R.string.unknown_member)
    val others = state.members.filter { it != userId }.map { state.names[it]?.ifBlank { null } ?: unknown }
    val title = when {
        state.isDirect -> others.firstOrNull() ?: unknown
        state.title != null -> state.title!!
        others.isEmpty() -> stringResource(R.string.chats_only_you)
        else -> others.joinToString(", ")
    }
    LaunchedEffect(state.left) { if (state.left) onBack() }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.action_back)) }
                },
                actions = {
                    IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, contentDescription = stringResource(R.string.chat_menu)) }
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                        DropdownMenuItem(text = { Text(stringResource(R.string.chat_members)) }, onClick = { menu = false; showMembers = true })
                        if (!state.isDirect) {
                            DropdownMenuItem(text = { Text(stringResource(R.string.chat_rename)) }, onClick = { menu = false; renaming = true })
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.chat_add_people)) },
                                onClick = {
                                    menu = false
                                    vm.loadPeople()
                                    adding = true
                                },
                            )
                        }
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.chat_leave), color = MaterialTheme.colorScheme.error) },
                            onClick = { menu = false; confirmLeave = true },
                        )
                    }
                },
            )
        },
    ) { padding ->
        ChatConversation(vm, readOnly = false, modifier = Modifier.padding(padding))
    }

    if (renaming) {
        RenameDialog(initial = state.title.orEmpty(), busy = state.busy, onDismiss = { renaming = false }) {
            vm.rename(it)
            renaming = false
        }
    }
    if (adding) {
        PeoplePickerDialog(
            title = stringResource(R.string.chat_add_people),
            confirmLabel = stringResource(R.string.chat_add),
            people = state.people,
            loading = state.peopleLoading,
            busy = state.busy,
            allowTitle = false,
            multiple = true,
            exclude = state.members.toSet(),
            onDismiss = { adding = false },
            onConfirm = { selected, _ ->
                vm.addMembers(selected)
                adding = false
            },
        )
    }
    if (showMembers) {
        AlertDialog(
            onDismissRequest = { showMembers = false },
            title = { Text(stringResource(R.string.chat_members)) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    state.members.forEach { id ->
                        val name = state.names[id]?.ifBlank { null } ?: unknown
                        Text(if (id == userId) stringResource(R.string.family_member_you, name) else name, style = MaterialTheme.typography.bodyLarge)
                    }
                }
            },
            confirmButton = { TextButton(onClick = { showMembers = false }) { Text(stringResource(R.string.action_done)) } },
        )
    }
    if (confirmLeave) {
        ConfirmDialog(
            title = stringResource(R.string.chat_leave_title),
            text = stringResource(R.string.chat_leave_body),
            confirmLabel = stringResource(R.string.chat_leave),
            onConfirm = vm::leave,
            onDismiss = { confirmLeave = false },
        )
    }
}

@Composable
fun rememberChatViewModel(
    container: AppContainer,
    userId: String,
    memberships: List<Membership>,
    groupId: String,
    chatId: String?,
): ChatViewModel {
    val manager = container.e2ee(userId)
    return keyedViewModel("chat-$groupId-$userId") {
        ChatViewModel(container.repository, manager, container.appContext, groupId, chatId, userId, memberships)
    }
}

@Composable
private fun RenameDialog(initial: String, busy: Boolean, onDismiss: () -> Unit, onSave: (String) -> Unit) {
    var text by rememberSaveable { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.chat_rename)) },
        text = {
            OutlinedTextField(
                value = text,
                onValueChange = { text = it.take(MAX_CHAT_TITLE) },
                label = { Text(stringResource(R.string.chats_group_name)) },
                supportingText = { Text(stringResource(R.string.chats_group_name_hint)) },
                singleLine = true,
            )
        },
        confirmButton = { TextButton(onClick = { onSave(text) }, enabled = text.isNotBlank() && !busy) { Text(stringResource(R.string.action_save)) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}

/** Messages (newest at the bottom) and the composer; used for chats and joint event chats. */
@Composable
fun ChatConversation(vm: ChatViewModel, readOnly: Boolean, modifier: Modifier = Modifier) {
    val state by vm.state.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    val errorText = state.errorRes?.let { stringResource(it) }
    LaunchedEffect(errorText) {
        if (errorText != null) {
            snackbar.showSnackbar(errorText)
            vm.dismissError()
        }
    }
    var openPhoto by remember { mutableStateOf<AttachmentPayload?>(null) }
    val listState = rememberLazyListState()
    val nearEnd by remember {
        derivedStateOf {
            val last = listState.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0
            last >= listState.layoutInfo.totalItemsCount - 5
        }
    }
    LaunchedEffect(nearEnd, state.messages.size) { if (nearEnd) vm.loadMore() }
    val byId = remember(state.messages) { state.messages.associateBy { it.payload.id } }
    val unknown = stringResource(R.string.unknown_member)
    val showNames = !state.isDirect

    Box(modifier.fillMaxSize().imePadding()) {
        Column(Modifier.fillMaxSize()) {
            when (state.status) {
                GroupStatus.WaitingForWelcome -> Box(Modifier.padding(16.dp)) {
                    InfoCard(Icons.Filled.Lock, stringResource(R.string.chat_waiting_title), stringResource(R.string.chat_waiting_body))
                }
                GroupStatus.Blocked -> Box(Modifier.padding(16.dp)) {
                    InfoCard(Icons.Filled.Warning, stringResource(R.string.feed_blocked_title), stringResource(R.string.feed_blocked_body))
                }
                else -> Unit
            }
            LazyColumn(
                state = listState,
                reverseLayout = true,
                modifier = Modifier.weight(1f).fillMaxWidth(),
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (state.messages.isEmpty() && state.status == GroupStatus.Ready) {
                    item(key = "empty") {
                        Text(
                            stringResource(R.string.chat_empty),
                            style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(24.dp),
                        )
                    }
                }
                items(state.messages, key = { it.messageId }) { m ->
                    val replied = m.payload.replyTo?.let { byId[it] }
                    MessageBubble(
                        message = m,
                        mine = m.senderUser == vm.userId,
                        senderName = if (showNames) state.names[m.senderUser]?.ifBlank { null } ?: unknown else null,
                        replied = replied,
                        repliedName = replied?.let { state.names[it.senderUser]?.ifBlank { null } ?: unknown },
                        hasReply = m.payload.replyTo != null,
                        vm = vm,
                        onReply = { if (!readOnly) vm.replyTo(m) },
                        onOpenPhoto = { openPhoto = it },
                    )
                }
            }
            if (!readOnly && state.status == GroupStatus.Ready) {
                HorizontalDivider()
                ChatComposer(vm)
            }
        }
        SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter))
    }
    openPhoto?.let { photo -> PhotoDialog(manager = vm.manager, attachment = photo, onDismiss = { openPhoto = null }) }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun MessageBubble(
    message: StoredChatMessage,
    mine: Boolean,
    senderName: String?,
    replied: StoredChatMessage?,
    repliedName: String?,
    hasReply: Boolean,
    vm: ChatViewModel,
    onReply: () -> Unit,
    onOpenPhoto: (AttachmentPayload) -> Unit,
) {
    val context = LocalContext.current
    val locale = appLocale()
    val sent = remember(message.messageId) { vm.manager.sentAt(message) }
    val day = sent.atZone(ZoneId.systemDefault()).toLocalDate()
    val stamp = if (day == LocalDate.now()) time(context, sent, locale) else "${mediumDate(day, locale)} ${time(context, sent, locale)}"
    val photos = remember(message.messageId) { message.payload.attachments.filter { it.role == null } }
    val thumbs = remember(message.messageId) { message.payload.attachments.filter { it.role == "thumb" } }
    val replyLabel = stringResource(R.string.chat_reply)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = if (mine) Arrangement.End else Arrangement.Start) {
        Surface(
            color = if (mine) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surfaceContainerHigh,
            contentColor = if (mine) MaterialTheme.colorScheme.onPrimaryContainer else MaterialTheme.colorScheme.onSurface,
            shape = RoundedCornerShape(16.dp),
            modifier = Modifier
                .widthIn(max = 320.dp)
                .clip(RoundedCornerShape(16.dp))
                .combinedClickable(onClick = {}, onLongClick = onReply, onLongClickLabel = replyLabel),
        ) {
            Column(Modifier.padding(horizontal = 12.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                if (senderName != null && !mine) {
                    Text(senderName, style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
                }
                if (hasReply) {
                    Surface(color = MaterialTheme.colorScheme.surfaceVariant, shape = RoundedCornerShape(8.dp)) {
                        Column(Modifier.padding(8.dp)) {
                            if (replied != null) {
                                Text(repliedName.orEmpty(), style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold)
                                Text(
                                    replied.payload.body.ifBlank { stringResource(R.string.chats_photo) },
                                    style = MaterialTheme.typography.bodySmall,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            } else {
                                Text(stringResource(R.string.chat_reply_earlier), style = MaterialTheme.typography.bodySmall)
                            }
                        }
                    }
                }
                photos.forEachIndexed { i, full ->
                    val preview = thumbs.getOrNull(i) ?: full
                    EncryptedImage(
                        manager = vm.manager,
                        attachment = preview,
                        aspect = full.w.toFloat() / full.h.coerceAtLeast(1),
                        contentDescription = stringResource(R.string.chats_photo),
                        modifier = Modifier.width(240.dp).clip(RoundedCornerShape(10.dp)).clickable { onOpenPhoto(full) },
                    )
                }
                if (message.payload.body.isNotBlank()) {
                    Text(message.payload.body, style = MaterialTheme.typography.bodyLarge)
                }
                Text(stamp, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun ChatComposer(vm: ChatViewModel) {
    val state by vm.state.collectAsStateWithLifecycle()
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) vm.onImagePicked(uri)
    }
    val unknown = stringResource(R.string.unknown_member)
    Column(Modifier.fillMaxWidth().padding(8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        state.replyTo?.let { r ->
            Surface(color = MaterialTheme.colorScheme.surfaceVariant, shape = RoundedCornerShape(10.dp), modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(start = 12.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            stringResource(R.string.chat_replying_to, state.names[r.senderUser]?.ifBlank { null } ?: unknown),
                            style = MaterialTheme.typography.labelMedium,
                        )
                        Text(
                            r.payload.body.ifBlank { stringResource(R.string.chats_photo) },
                            style = MaterialTheme.typography.bodySmall,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    IconButton(onClick = { vm.replyTo(null) }) { Icon(Icons.Filled.Close, contentDescription = stringResource(R.string.chat_cancel_reply)) }
                }
            }
        }
        state.draftImage?.let { uri ->
            Box {
                AsyncImage(
                    model = uri,
                    contentDescription = stringResource(R.string.feed_selected_photo),
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.size(96.dp).clip(RoundedCornerShape(10.dp)),
                )
                IconButton(onClick = { vm.onImagePicked(null) }, enabled = !state.sending, modifier = Modifier.align(Alignment.TopEnd)) {
                    Icon(Icons.Filled.Close, contentDescription = stringResource(R.string.feed_remove_photo), tint = MaterialTheme.colorScheme.onPrimary)
                }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(
                onClick = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                enabled = !state.sending,
            ) { Icon(Icons.Filled.Add, contentDescription = stringResource(R.string.feed_add_photo)) }
            OutlinedTextField(
                value = state.draft,
                onValueChange = vm::onDraftChange,
                placeholder = { Text(stringResource(R.string.chat_placeholder)) },
                enabled = !state.sending,
                maxLines = 5,
                modifier = Modifier.weight(1f).heightIn(min = 52.dp),
            )
            Spacer(Modifier.width(4.dp))
            IconButton(onClick = vm::send, enabled = !state.sending && (state.draft.isNotBlank() || state.draftImage != null)) {
                if (state.sending) CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.5.dp) else Icon(Icons.AutoMirrored.Filled.Send, contentDescription = stringResource(R.string.chat_send))
            }
        }
    }
}
