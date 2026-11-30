package center.breuer.app.ui.events

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import androidx.annotation.StringRes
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import center.breuer.app.AppContainer
import center.breuer.app.R
import center.breuer.app.data.Membership
import center.breuer.app.data.NewScheduleItem
import center.breuer.app.data.Repository
import center.breuer.app.data.Role
import center.breuer.app.data.ScheduleItem
import center.breuer.app.e2ee.E2eeManager
import center.breuer.app.e2ee.GroupKind
import center.breuer.app.e2ee.JointEventRow
import center.breuer.app.ui.ConfirmDialog
import center.breuer.app.ui.ErrorText
import center.breuer.app.ui.LoadingBox
import center.breuer.app.ui.SmallProgress
import center.breuer.app.ui.appLocale
import center.breuer.app.ui.calendar.DatePick
import center.breuer.app.ui.calendar.DateTimeRow
import center.breuer.app.ui.calendar.LabeledSwitch
import center.breuer.app.ui.calendar.TimePick
import center.breuer.app.ui.chats.ChatConversation
import center.breuer.app.ui.chats.rememberChatViewModel
import center.breuer.app.ui.dateTime
import center.breuer.app.ui.feed.InfoCard
import center.breuer.app.ui.gregorianDayHeader
import center.breuer.app.ui.hebrewDate
import center.breuer.app.ui.keyedViewModel
import center.breuer.app.ui.time
import center.breuer.app.ui.toMessageRes
import center.breuer.app.util.groupByDay
import center.breuer.app.util.parseTimestamp
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId

data class EventUiState(
    val event: JointEventRow? = null,
    val loading: Boolean = true,
    val missing: Boolean = false,
    val schedule: List<ScheduleItem> = emptyList(),
    val names: Map<String, String> = emptyMap(),
    val feedGroupId: String? = null,
    val chatGroupId: String? = null,
    val linkCode: String? = null,
    val busy: Boolean = false,
    @StringRes val errorRes: Int? = null,
)

/** One joint event: schedule, encrypted feed and chat, members and admin actions (section 8). */
class EventViewModel(
    private val repo: Repository,
    val manager: E2eeManager,
    val eventId: String,
    val userId: String,
    private val memberships: List<Membership>,
) : ViewModel() {
    private val _state = MutableStateFlow(EventUiState())
    val state = _state.asStateFlow()
    private val zone get() = ZoneId.systemDefault()

    init {
        viewModelScope.launch {
            manager.allGroups.map { groups ->
                val mine = groups.values.map { it.row }.filter { it.jointEventId == eventId }
                mine.firstOrNull { it.kind == GroupKind.EVENT_FEED }?.id to mine.firstOrNull { it.kind == GroupKind.EVENT_CHAT }?.id
            }.collect { (feed, chat) -> _state.update { it.copy(feedGroupId = feed, chatGroupId = chat) } }
        }
        // Realtime: members joining or leaving, schedule edits, archiving.
        viewModelScope.launch { manager.changes.collect { load() } }
        load()
    }

    val isMember get() = _state.value.event?.members?.contains(userId) == true

    /** An admin of a family linked to the event. */
    fun canAdmin(event: JointEventRow) = memberships.any { it.familyId in event.families && it.role == Role.ADMIN }

    /** Schedule editors: members who are an adult or admin of a linked family, while the event is active. */
    fun canEditSchedule(event: JointEventRow) = !event.archived && userId in event.members &&
        memberships.any { it.familyId in event.families && it.role != Role.CHILD }

    fun familyName(familyId: String): String? = memberships.firstOrNull { it.familyId == familyId }?.families?.name

    fun load() {
        viewModelScope.launch {
            runCatching {
                val event = manager.server.jointEvents().firstOrNull { it.id == eventId }
                if (event == null) {
                    _state.update { it.copy(loading = false, missing = true) }
                    return@runCatching
                }
                val schedule = repo.schedule(eventId)
                val names = repo.names(event.members)
                _state.update { it.copy(event = event, schedule = schedule, names = names, loading = false) }
            }.onFailure { e -> _state.update { it.copy(loading = false, errorRes = e.toMessageRes()) } }
        }
    }

    fun days(): List<Pair<LocalDate, List<ScheduleItem>>> =
        groupByDay(_state.value.schedule, zone) { parseTimestamp(it.startsAt) }

    fun join() = busy {
        manager.server.joinJointEvent(eventId)
        manager.refreshAll()
        load()
    }

    fun leave() = busy {
        manager.server.leaveJointEvent(eventId)
        manager.refreshAll()
        load()
    }

    fun createLink() = busy {
        val code = manager.server.createJointEventLink(eventId)
        _state.update { it.copy(linkCode = code) }
    }

    fun closeLink() = _state.update { it.copy(linkCode = null) }

    fun archive() = busy {
        manager.server.archiveJointEvent(eventId)
        load()
    }

    fun remove(member: String) = busy {
        manager.server.removeJointEventMember(eventId, member)
        load()
    }

    /** Validates and saves a schedule item; returns an error message or null when saving started. */
    @StringRes
    fun saveItem(existing: ScheduleItem?, draft: ScheduleDraft, onSaved: () -> Unit): Int? {
        if (draft.title.isBlank()) return R.string.event_error_title
        val start = draft.date.atTime(draft.startTime).atZone(zone)
        val end = if (draft.hasEnd) draft.endDate.atTime(draft.endTime).atZone(zone) else null
        if (end != null && end.isBefore(start)) return R.string.event_error_end
        val item = NewScheduleItem(
            eventId = eventId,
            title = draft.title.trim().take(200),
            startsAt = start.toInstant().toString(),
            endsAt = end?.toInstant()?.toString(),
            location = draft.location.trim().take(500),
            notes = draft.notes.trim().take(5000),
            createdBy = userId,
        )
        busy(R.string.event_error_save) {
            if (existing == null) repo.addScheduleItem(item) else repo.updateScheduleItem(existing.id, item)
            onSaved()
            load()
        }
        return null
    }

    fun deleteItem(item: ScheduleItem) = busy(R.string.event_error_delete) {
        repo.deleteScheduleItem(item.id)
        load()
    }

    private fun busy(@StringRes fallback: Int = R.string.error_generic, block: suspend () -> Unit) {
        _state.update { it.copy(busy = true, errorRes = null) }
        viewModelScope.launch {
            runCatching { block() }.onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes(fallback)) } }
            _state.update { it.copy(busy = false) }
        }
    }

    fun dismissError() = _state.update { it.copy(errorRes = null) }
}

data class ScheduleDraft(
    val title: String,
    val date: LocalDate,
    val startTime: LocalTime,
    val hasEnd: Boolean,
    val endDate: LocalDate,
    val endTime: LocalTime,
    val location: String,
    val notes: String,
)

private enum class EventTab(@StringRes val label: Int) {
    SCHEDULE(R.string.event_tab_schedule),
    FEED(R.string.event_tab_feed),
    CHAT(R.string.event_tab_chat),
    MEMBERS(R.string.event_tab_members),
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EventScreen(
    container: AppContainer,
    userId: String,
    memberships: List<Membership>,
    eventId: String,
    onBack: () -> Unit,
) {
    val manager = container.e2ee(userId)
    val vm = keyedViewModel("event-$eventId-$userId") { EventViewModel(container.repository, manager, eventId, userId, memberships) }
    val state by vm.state.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    val errorText = state.errorRes?.let { stringResource(it) }
    LaunchedEffect(errorText) {
        if (errorText != null) {
            snackbar.showSnackbar(errorText)
            vm.dismissError()
        }
    }
    var tab by rememberSaveable { mutableIntStateOf(0) }
    var menu by remember { mutableStateOf(false) }
    var confirmArchive by rememberSaveable { mutableStateOf(false) }
    var confirmLeave by rememberSaveable { mutableStateOf(false) }
    var pendingRemove by remember { mutableStateOf<String?>(null) }
    val event = state.event

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(event?.title ?: "", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.action_back)) }
                },
                actions = {
                    if (event != null && (vm.canAdmin(event) || userId in event.members)) {
                        IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, contentDescription = stringResource(R.string.chat_menu)) }
                        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                            if (vm.canAdmin(event) && !event.archived) {
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.event_invite_family)) },
                                    leadingIcon = { Icon(Icons.Filled.Share, null) },
                                    onClick = { menu = false; vm.createLink() },
                                )
                                DropdownMenuItem(text = { Text(stringResource(R.string.event_archive)) }, onClick = { menu = false; confirmArchive = true })
                            }
                            if (userId in event.members) {
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.event_leave), color = MaterialTheme.colorScheme.error) },
                                    onClick = { menu = false; confirmLeave = true },
                                )
                            }
                        }
                    }
                },
            )
        },
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding)) {
            when {
                state.loading -> LoadingBox()
                event == null -> Text(
                    stringResource(R.string.event_missing),
                    style = MaterialTheme.typography.bodyLarge,
                    modifier = Modifier.padding(24.dp),
                )
                else -> Column(Modifier.fillMaxSize()) {
                    Text(
                        familyNamesText(event),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                    )
                    if (event.archived) {
                        Text(
                            stringResource(R.string.event_archived_note),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                        )
                    } else if (userId !in event.members) {
                        Card(
                            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.secondaryContainer),
                            modifier = Modifier.fillMaxWidth().padding(16.dp),
                        ) {
                            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Text(stringResource(R.string.event_join_body), style = MaterialTheme.typography.bodyLarge)
                                Button(onClick = vm::join, enabled = !state.busy, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                                    Text(stringResource(R.string.event_join))
                                }
                            }
                        }
                    }
                    TabRow(selectedTabIndex = tab) {
                        EventTab.entries.forEachIndexed { i, t ->
                            Tab(selected = tab == i, onClick = { tab = i }, text = { Text(stringResource(t.label), maxLines = 1) })
                        }
                    }
                    Box(Modifier.weight(1f)) {
                        when (EventTab.entries[tab]) {
                            EventTab.SCHEDULE -> ScheduleTab(vm, event)
                            EventTab.FEED -> {
                                val gid = state.feedGroupId
                                if (userId !in event.members || gid == null) {
                                    JoinFirst()
                                } else {
                                    val feedVm = keyedViewModel("event-feed-$gid-$userId") {
                                        EventFeedViewModel(container.repository, manager, container.appContext, gid, userId)
                                    }
                                    EventFeed(feedVm, readOnly = event.archived, canModerate = vm.canAdmin(event))
                                }
                            }
                            EventTab.CHAT -> {
                                val gid = state.chatGroupId
                                if (userId !in event.members || gid == null) {
                                    JoinFirst()
                                } else {
                                    ChatConversation(rememberChatViewModel(container, userId, memberships, gid, null), readOnly = event.archived)
                                }
                            }
                            EventTab.MEMBERS -> MembersTab(vm, event, state.names) { pendingRemove = it }
                        }
                    }
                }
            }
            SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter))
        }
    }

    state.linkCode?.let { code -> LinkCodeDialog(code, event?.title.orEmpty(), onDismiss = vm::closeLink) }
    if (confirmArchive) {
        ConfirmDialog(
            title = stringResource(R.string.event_archive_title),
            text = stringResource(R.string.event_archive_body),
            confirmLabel = stringResource(R.string.event_archive),
            onConfirm = vm::archive,
            onDismiss = { confirmArchive = false },
        )
    }
    if (confirmLeave) {
        ConfirmDialog(
            title = stringResource(R.string.event_leave_title),
            text = stringResource(R.string.event_leave_body),
            confirmLabel = stringResource(R.string.event_leave),
            onConfirm = vm::leave,
            onDismiss = { confirmLeave = false },
        )
    }
    pendingRemove?.let { member ->
        ConfirmDialog(
            title = stringResource(R.string.event_remove_title),
            text = stringResource(R.string.event_remove_body, state.names[member]?.ifBlank { null } ?: stringResource(R.string.unknown_member)),
            confirmLabel = stringResource(R.string.event_remove),
            onConfirm = { vm.remove(member) },
            onDismiss = { pendingRemove = null },
        )
    }
}

@Composable
private fun JoinFirst() {
    Box(Modifier.fillMaxSize().padding(16.dp)) {
        InfoCard(Icons.Filled.Lock, stringResource(R.string.event_members_only_title), stringResource(R.string.event_members_only_body))
    }
}

@Composable
private fun ScheduleTab(vm: EventViewModel, event: JointEventRow) {
    val state by vm.state.collectAsStateWithLifecycle()
    val locale = appLocale()
    val context = LocalContext.current
    val canEdit = vm.canEditSchedule(event)
    var editing by remember { mutableStateOf<ScheduleItem?>(null) }
    var adding by rememberSaveable { mutableStateOf(false) }
    var pendingDelete by remember { mutableStateOf<ScheduleItem?>(null) }
    val days = remember(state.schedule) { vm.days() }
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (canEdit) {
            item(key = "add") {
                OutlinedButton(onClick = { adding = true }, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                    Icon(Icons.Filled.Add, null, Modifier.size(20.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(stringResource(R.string.schedule_add))
                }
            }
        }
        if (days.isEmpty()) {
            item(key = "empty") {
                Text(
                    stringResource(R.string.schedule_empty),
                    style = MaterialTheme.typography.bodyLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(vertical = 24.dp),
                )
            }
        }
        days.forEach { (day, items) ->
            item(key = "day-$day") {
                Text(
                    stringResource(R.string.calendar_day_header, gregorianDayHeader(day, locale), hebrewDate(day, locale)),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.padding(top = 8.dp),
                )
            }
            items(items, key = { it.id }) { item ->
                val start = remember(item.startsAt) { parseTimestamp(item.startsAt) }
                val end = remember(item.endsAt) { item.endsAt?.let(::parseTimestamp) }
                val endDay = end?.atZone(ZoneId.systemDefault())?.toLocalDate()
                val whenText = when {
                    end == null -> time(context, start, locale)
                    endDay != null && endDay.isAfter(day) ->
                        stringResource(R.string.event_time_range, time(context, start, locale), dateTime(context, end, locale))
                    else -> stringResource(R.string.event_time_range, time(context, start, locale), time(context, end, locale))
                }
                Card(Modifier.fillMaxWidth()) {
                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.Top) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(whenText, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.secondary)
                            Text(item.title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                            if (item.location.isNotBlank()) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Icon(Icons.Filled.LocationOn, stringResource(R.string.event_location), Modifier.size(18.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                                    Text(item.location, style = MaterialTheme.typography.bodyMedium)
                                }
                            }
                            if (item.notes.isNotBlank()) {
                                Text(item.notes, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                        if (canEdit) {
                            IconButton(onClick = { editing = item }) { Icon(Icons.Filled.Edit, stringResource(R.string.schedule_edit)) }
                            IconButton(onClick = { pendingDelete = item }) { Icon(Icons.Filled.Delete, stringResource(R.string.schedule_delete)) }
                        }
                    }
                }
            }
        }
    }
    if (adding || editing != null) {
        ScheduleItemDialog(
            initial = editing,
            saving = state.busy,
            onDismiss = { adding = false; editing = null },
        ) { draft -> vm.saveItem(editing, draft) { adding = false; editing = null } }
    }
    pendingDelete?.let { item ->
        ConfirmDialog(
            title = stringResource(R.string.schedule_delete_title),
            text = stringResource(R.string.event_delete_body, item.title),
            confirmLabel = stringResource(R.string.action_delete),
            onConfirm = { vm.deleteItem(item) },
            onDismiss = { pendingDelete = null },
        )
    }
}

@Composable
private fun MembersTab(vm: EventViewModel, event: JointEventRow, names: Map<String, String>, onRemove: (String) -> Unit) {
    val unknown = stringResource(R.string.unknown_member)
    val canAdmin = vm.canAdmin(event)
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        item(key = "families") {
            Text(stringResource(R.string.event_families), style = MaterialTheme.typography.titleMedium)
            event.families.forEach { f ->
                Text(event.familyNames[f] ?: vm.familyName(f) ?: stringResource(R.string.event_other_family), style = MaterialTheme.typography.bodyLarge)
            }
            Spacer(Modifier.size(12.dp))
            Text(stringResource(R.string.event_tab_members), style = MaterialTheme.typography.titleMedium)
        }
        items(event.members, key = { it }) { id ->
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                val name = names[id]?.ifBlank { null } ?: unknown
                Text(
                    if (id == vm.userId) stringResource(R.string.family_member_you, name) else name,
                    style = MaterialTheme.typography.bodyLarge,
                    modifier = Modifier.weight(1f),
                )
                if (canAdmin && id != vm.userId && !event.archived) {
                    TextButton(onClick = { onRemove(id) }) { Text(stringResource(R.string.event_remove), color = MaterialTheme.colorScheme.error) }
                }
            }
        }
    }
}

@Composable
private fun LinkCodeDialog(code: String, title: String, onDismiss: () -> Unit) {
    val context = LocalContext.current
    var copied by remember { mutableStateOf(false) }
    val shareText = stringResource(R.string.event_invite_share_text, title, code)
    val shareTitle = stringResource(R.string.family_invite_share)
    val clipLabel = stringResource(R.string.events_code_label)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.event_invite_family)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(stringResource(R.string.event_invite_body), style = MaterialTheme.typography.bodyLarge)
                SelectionContainer {
                    Text(
                        code,
                        style = MaterialTheme.typography.headlineLarge.copy(fontFamily = FontFamily.Monospace, letterSpacing = 4.sp),
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.primary,
                    )
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    AssistChip(
                        onClick = {
                            context.getSystemService(ClipboardManager::class.java)
                                ?.setPrimaryClip(ClipData.newPlainText(clipLabel, code))
                            copied = true
                        },
                        label = { Text(stringResource(if (copied) R.string.family_invite_copied else R.string.family_invite_copy)) },
                    )
                    AssistChip(
                        onClick = {
                            val send = Intent(Intent.ACTION_SEND).apply {
                                type = "text/plain"
                                putExtra(Intent.EXTRA_TEXT, shareText)
                            }
                            context.startActivity(Intent.createChooser(send, shareTitle))
                        },
                        label = { Text(shareTitle) },
                        leadingIcon = { Icon(Icons.Filled.Share, contentDescription = null, modifier = Modifier.size(18.dp)) },
                    )
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_done)) } },
    )
}

private enum class SchedulePicker { DATE, START, END_DATE, END }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ScheduleItemDialog(initial: ScheduleItem?, saving: Boolean, onDismiss: () -> Unit, onSave: (ScheduleDraft) -> Int?) {
    val zone = ZoneId.systemDefault()
    val start0 = initial?.let { parseTimestamp(it.startsAt).atZone(zone) }
    val end0 = initial?.endsAt?.let { parseTimestamp(it).atZone(zone) }
    var title by rememberSaveable { mutableStateOf(initial?.title.orEmpty()) }
    var date by rememberSaveable { mutableStateOf(start0?.toLocalDate() ?: LocalDate.now()) }
    var startTime by rememberSaveable { mutableStateOf(start0?.toLocalTime() ?: LocalTime.of(18, 0)) }
    var hasEnd by rememberSaveable { mutableStateOf(end0 != null) }
    var endDate by rememberSaveable { mutableStateOf(end0?.toLocalDate() ?: date) }
    var endTime by rememberSaveable { mutableStateOf(end0?.toLocalTime() ?: startTime.plusHours(1)) }
    var location by rememberSaveable { mutableStateOf(initial?.location.orEmpty()) }
    var notes by rememberSaveable { mutableStateOf(initial?.notes.orEmpty()) }
    var picker by rememberSaveable { mutableStateOf<SchedulePicker?>(null) }
    var errorRes by rememberSaveable { mutableStateOf<Int?>(null) }
    val locale = appLocale()

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(stringResource(if (initial == null) R.string.schedule_add else R.string.schedule_edit)) },
                    navigationIcon = { IconButton(onClick = onDismiss) { Icon(Icons.Filled.Close, stringResource(R.string.action_cancel)) } },
                    actions = {
                        TextButton(enabled = !saving, onClick = {
                            errorRes = onSave(ScheduleDraft(title, date, startTime, hasEnd, endDate, endTime, location, notes))
                        }) {
                            if (saving) SmallProgress() else Text(stringResource(R.string.action_save), style = MaterialTheme.typography.titleMedium)
                        }
                    },
                )
            },
        ) { padding ->
            Column(
                Modifier.fillMaxSize().padding(padding).imePadding().verticalScroll(rememberScrollState()).padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                OutlinedTextField(
                    value = title,
                    onValueChange = { title = it.take(200); errorRes = null },
                    label = { Text(stringResource(R.string.schedule_item_title)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                Text(stringResource(R.string.event_starts), style = MaterialTheme.typography.titleSmall)
                DateTimeRow(date, startTime, false, { picker = SchedulePicker.DATE }, { picker = SchedulePicker.START })
                Text(hebrewDate(date, locale), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                LabeledSwitch(R.string.event_add_end, hasEnd) {
                    hasEnd = it
                    if (it && endDate.isBefore(date)) endDate = date
                }
                if (hasEnd) {
                    Text(stringResource(R.string.event_ends), style = MaterialTheme.typography.titleSmall)
                    DateTimeRow(endDate, endTime, false, { picker = SchedulePicker.END_DATE }, { picker = SchedulePicker.END })
                }
                OutlinedTextField(
                    value = location,
                    onValueChange = { location = it.take(500) },
                    label = { Text(stringResource(R.string.event_location)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = notes,
                    onValueChange = { notes = it.take(5000) },
                    label = { Text(stringResource(R.string.schedule_notes)) },
                    minLines = 3,
                    modifier = Modifier.fillMaxWidth(),
                )
                ErrorText(errorRes)
            }
        }
    }
    when (picker) {
        SchedulePicker.DATE -> DatePick(date, { picker = null }) {
            date = it
            if (endDate.isBefore(it)) endDate = it
        }
        SchedulePicker.END_DATE -> DatePick(endDate, { picker = null }) { endDate = it }
        SchedulePicker.START -> TimePick(startTime, { picker = null }) { startTime = it }
        SchedulePicker.END -> TimePick(endTime, { picker = null }) { endTime = it }
        null -> Unit
    }
}
