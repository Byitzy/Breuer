package center.breuer.app.ui.chats

import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.Badge
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import center.breuer.app.AppContainer
import center.breuer.app.R
import center.breuer.app.data.Membership
import center.breuer.app.data.Person
import center.breuer.app.e2ee.DeviceStatus
import center.breuer.app.e2ee.MAX_CHAT_TITLE
import center.breuer.app.e2ee.StoredChatMessage
import center.breuer.app.ui.SmallProgress
import center.breuer.app.ui.LoadingBox
import center.breuer.app.ui.appLocale
import center.breuer.app.ui.feed.StatusCard
import center.breuer.app.ui.keyedViewModel
import center.breuer.app.ui.shortDate
import center.breuer.app.ui.time
import java.time.LocalDate
import java.time.ZoneId

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChatsTab(
    container: AppContainer,
    userId: String,
    memberships: List<Membership>,
    onOpenChat: (groupId: String, chatId: String) -> Unit,
    onOpenSetup: () -> Unit,
) {
    val manager = container.e2ee(userId)
    val vm = keyedViewModel("chats-$userId-${memberships.joinToString { it.familyId }}") {
        ChatsViewModel(container.repository, manager, memberships, userId)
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
    var showNew by rememberSaveable { mutableStateOf(false) }

    Box(Modifier.fillMaxSize()) {
        when (state.deviceStatus) {
            DeviceStatus.LOADING -> LoadingBox()
            DeviceStatus.TRUSTED -> PullToRefreshBox(
                isRefreshing = state.refreshing,
                onRefresh = { vm.load(pull = true) },
                modifier = Modifier.fillMaxSize(),
            ) {
                if (state.loading) {
                    LoadingBox()
                } else {
                    LazyColumn(
                        modifier = Modifier.fillMaxSize(),
                        contentPadding = PaddingValues(start = 8.dp, end = 8.dp, top = 8.dp, bottom = 96.dp),
                    ) {
                        item(key = "note") {
                            Row(Modifier.padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                                Icon(Icons.Filled.Lock, null, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                                Spacer(Modifier.width(6.dp))
                                Text(
                                    stringResource(R.string.chats_encrypted_note),
                                    style = MaterialTheme.typography.labelMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        if (state.chats.isEmpty()) {
                            item(key = "empty") {
                                Text(
                                    stringResource(R.string.chats_empty),
                                    style = MaterialTheme.typography.bodyLarge,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 32.dp),
                                )
                            }
                        }
                        items(state.chats, key = { it.chatId }) { chat ->
                            ChatRowItem(chat, vm.manager, userId) { onOpenChat(chat.groupId, chat.chatId) }
                            HorizontalDivider(Modifier.padding(horizontal = 12.dp))
                        }
                    }
                }
            }
            else -> StatusCard(
                icon = Icons.Filled.Lock,
                title = stringResource(R.string.feed_setup_title),
                body = stringResource(R.string.chats_setup_body),
                actionLabel = stringResource(R.string.feed_setup_action),
                onAction = onOpenSetup,
            )
        }
        if (state.deviceStatus == DeviceStatus.TRUSTED) {
            ExtendedFloatingActionButton(
                onClick = {
                    vm.loadPeople()
                    showNew = true
                },
                icon = { Icon(Icons.Filled.Add, contentDescription = null) },
                text = { Text(stringResource(R.string.chats_new)) },
                modifier = Modifier.align(Alignment.BottomEnd).padding(16.dp),
            )
        }
        SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter))
    }

    if (showNew) {
        PeoplePickerDialog(
            title = stringResource(R.string.chats_new),
            confirmLabel = stringResource(R.string.chats_start),
            people = state.people,
            loading = state.peopleLoading,
            busy = state.creating,
            allowTitle = true,
            multiple = true,
            onDismiss = { showNew = false },
            onConfirm = { selected, title ->
                vm.create(selected, title) { created ->
                    showNew = false
                    onOpenChat(created.groupId, created.chatId)
                }
            },
        )
    }
}

@Composable
private fun ChatRowItem(chat: ChatListItem, manager: center.breuer.app.e2ee.E2eeManager, userId: String, onClick: () -> Unit) {
    val unknown = stringResource(R.string.unknown_member)
    val names = chat.otherNames.map { it.ifBlank { unknown } }
    val name = when {
        chat.isDirect -> names.firstOrNull() ?: unknown
        chat.title != null -> chat.title
        names.isEmpty() -> stringResource(R.string.chats_only_you)
        else -> names.joinToString(", ")
    }
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 72.dp)
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                name,
                style = MaterialTheme.typography.titleMedium,
                fontWeight = if (chat.unread > 0) FontWeight.Bold else FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                chat.last?.let { previewText(it, userId) } ?: stringResource(R.string.chats_no_messages),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            chat.last?.let { last ->
                val context = LocalContext.current
                val locale = appLocale()
                val sent = manager.sentAt(last)
                val day = sent.atZone(ZoneId.systemDefault()).toLocalDate()
                Text(
                    if (day == LocalDate.now()) time(context, sent, locale) else shortDate(day, locale),
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (chat.unread > 0) {
                Badge { Text(if (chat.unread > 99) "99+" else chat.unread.toString()) }
            }
        }
    }
}

@Composable
fun previewText(message: StoredChatMessage, userId: String): String {
    val body = message.payload.body.ifBlank {
        if (message.payload.attachments.isNotEmpty()) stringResource(R.string.chats_photo) else ""
    }
    return if (message.senderUser == userId) stringResource(R.string.chats_you_prefix, body) else body
}

/**
 * Full-screen picker of people (one or several), with an optional group
 * name when more than one is picked.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PeoplePickerDialog(
    title: String,
    confirmLabel: String,
    people: List<Person>,
    loading: Boolean,
    busy: Boolean,
    allowTitle: Boolean,
    multiple: Boolean,
    onDismiss: () -> Unit,
    onConfirm: (List<String>, String) -> Unit,
    exclude: Set<String> = emptySet(),
) {
    val selected = remember { mutableStateListOf<String>() }
    var groupTitle by rememberSaveable { mutableStateOf("") }
    val unknown = stringResource(R.string.unknown_member)
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(title) },
                    navigationIcon = {
                        IconButton(onClick = onDismiss) { Icon(Icons.Filled.Close, contentDescription = stringResource(R.string.action_cancel)) }
                    },
                    actions = {
                        TextButton(onClick = { onConfirm(selected.toList(), groupTitle) }, enabled = selected.isNotEmpty() && !busy) {
                            if (busy) SmallProgress() else Text(confirmLabel, style = MaterialTheme.typography.titleMedium)
                        }
                    },
                )
            },
        ) { padding ->
            Column(Modifier.fillMaxSize().padding(padding).imePadding()) {
                if (allowTitle && selected.size > 1) {
                    OutlinedTextField(
                        value = groupTitle,
                        onValueChange = { groupTitle = it.take(MAX_CHAT_TITLE) },
                        label = { Text(stringResource(R.string.chats_group_name)) },
                        supportingText = { Text(stringResource(R.string.chats_group_name_hint)) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth().padding(16.dp),
                    )
                }
                Text(
                    stringResource(if (multiple) R.string.chats_pick_people else R.string.chats_pick_person),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                )
                val visible = people.filter { it.userId !in exclude }
                when {
                    loading -> Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                    visible.isEmpty() -> Text(
                        stringResource(R.string.chats_no_people),
                        style = MaterialTheme.typography.bodyLarge,
                        modifier = Modifier.padding(16.dp),
                    )
                    else -> LazyColumn(Modifier.fillMaxSize()) {
                        items(visible, key = { it.userId }) { person ->
                            val checked = person.userId in selected
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .toggleable(
                                        value = checked,
                                        role = Role.Checkbox,
                                        onValueChange = { on ->
                                            if (!multiple) selected.clear()
                                            if (on) selected += person.userId else selected -= person.userId
                                        },
                                    )
                                    .padding(horizontal = 16.dp, vertical = 12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Checkbox(checked = checked, onCheckedChange = null)
                                Spacer(Modifier.width(12.dp))
                                Text(person.displayName.ifBlank { unknown }, style = MaterialTheme.typography.bodyLarge)
                            }
                        }
                    }
                }
            }
        }
    }
}
