package center.breuer.app.ui.terms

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
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import center.breuer.app.AppContainer
import center.breuer.app.R
import center.breuer.app.data.Member
import center.breuer.app.data.Repository
import center.breuer.app.e2ee.E2eeManager
import center.breuer.app.e2ee.GroupNotReadyException
import center.breuer.app.e2ee.MAX_TERMS_NOTE
import center.breuer.app.e2ee.TermsAudience
import center.breuer.app.e2ee.TermsEntry
import center.breuer.app.e2ee.TermsStatus
import center.breuer.app.ui.ConfirmDialog
import center.breuer.app.ui.ErrorText
import center.breuer.app.ui.LoadingBox
import center.breuer.app.ui.SmallProgress
import center.breuer.app.ui.appLocale
import center.breuer.app.ui.calendar.DatePick
import center.breuer.app.ui.feed.InfoCard
import center.breuer.app.ui.hebrewDate
import center.breuer.app.ui.keyedViewModel
import center.breuer.app.ui.mediumDate
import center.breuer.app.ui.toMessageRes
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.time.LocalDate

data class TermsUiState(
    val loading: Boolean = true,
    val refreshing: Boolean = false,
    val enabled: Boolean = false,
    val mine: List<TermsEntry> = emptyList(),
    val shared: List<TermsEntry> = emptyList(),
    val unreadable: Int = 0,
    val members: List<Member> = emptyList(),
    val saving: Boolean = false,
    @StringRes val errorRes: Int? = null,
)

/** The "good terms" tracker of one family (docs/CLIENT-PROTOCOL.md, section 9). */
class TermsViewModel(
    private val repo: Repository,
    val manager: E2eeManager,
    val familyId: String,
    val userId: String,
) : ViewModel() {
    private val _state = MutableStateFlow(TermsUiState())
    val state = _state.asStateFlow()

    init {
        load()
    }

    fun load(pull: Boolean = false) {
        if (pull) _state.update { it.copy(refreshing = true) }
        viewModelScope.launch {
            runCatching {
                val members = repo.members(familyId)
                val enabled = manager.termsEnabled(familyId)
                val entries = if (enabled) manager.termsEntries(familyId) else null
                _state.update {
                    it.copy(
                        members = members,
                        enabled = enabled,
                        mine = entries?.mine.orEmpty(),
                        shared = entries?.shared.orEmpty(),
                        unreadable = entries?.unreadable ?: 0,
                    )
                }
            }.onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes()) } }
            _state.update { it.copy(loading = false, refreshing = false) }
        }
    }

    fun name(userId: String): String? = _state.value.members.firstOrNull { it.userId == userId }?.displayName?.ifBlank { null }

    fun save(existing: TermsEntry?, subject: String, status: String, note: String, since: LocalDate, audience: String, onSaved: () -> Unit) {
        _state.update { it.copy(saving = true, errorRes = null) }
        viewModelScope.launch {
            runCatching { manager.saveTermsEntry(familyId, existing, subject, status, note, since, audience) }
                .onSuccess {
                    onSaved()
                    load()
                }
                .onFailure { e ->
                    val res = if (e is GroupNotReadyException) R.string.terms_error_not_ready else e.toMessageRes(R.string.terms_error_save)
                    _state.update { it.copy(errorRes = res) }
                }
            _state.update { it.copy(saving = false) }
        }
    }

    fun delete(entry: TermsEntry) {
        viewModelScope.launch {
            runCatching { manager.deleteTermsEntry(familyId, entry) }
                .onSuccess { load() }
                .onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes()) } }
        }
    }

    fun dismissError() = _state.update { it.copy(errorRes = null) }
}

@StringRes
fun statusLabel(status: String): Int = when (status) {
    TermsStatus.GREAT -> R.string.terms_status_great
    TermsStatus.FINE -> R.string.terms_status_fine
    TermsStatus.COOL -> R.string.terms_status_cool
    TermsStatus.NOT_TALKING -> R.string.terms_status_not_talking
    else -> R.string.terms_status_complicated
}

/** "Only me", "Me and [name]", "Whole family", "People I'm on good terms with". */
@Composable
private fun audienceLabel(audience: String, subjectName: String): String = when (audience) {
    TermsAudience.SELF -> stringResource(R.string.terms_audience_self)
    TermsAudience.PAIR -> stringResource(R.string.terms_audience_pair, subjectName)
    TermsAudience.FAMILY -> stringResource(R.string.terms_audience_family)
    else -> stringResource(R.string.terms_audience_circle)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TermsScreen(container: AppContainer, userId: String, familyId: String, familyName: String, onBack: () -> Unit) {
    val manager = container.e2ee(userId)
    val vm = keyedViewModel("terms-$familyId-$userId") { TermsViewModel(container.repository, manager, familyId, userId) }
    val state by vm.state.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    val errorText = state.errorRes?.let { stringResource(it) }
    LaunchedEffect(errorText) {
        if (errorText != null) {
            snackbar.showSnackbar(errorText)
            vm.dismissError()
        }
    }
    var editing by remember { mutableStateOf<TermsEntry?>(null) }
    var adding by rememberSaveable { mutableStateOf(false) }
    var pendingDelete by remember { mutableStateOf<TermsEntry?>(null) }
    val unknown = stringResource(R.string.unknown_member)

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.terms_title)) },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.action_back)) }
                },
            )
        },
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding)) {
            when {
                state.loading -> LoadingBox()
                !state.enabled -> Box(Modifier.padding(16.dp)) {
                    InfoCard(Icons.Filled.Lock, stringResource(R.string.terms_off_title), stringResource(R.string.terms_off_body, familyName))
                }
                else -> PullToRefreshBox(isRefreshing = state.refreshing, onRefresh = { vm.load(pull = true) }, modifier = Modifier.fillMaxSize()) {
                    LazyColumn(
                        modifier = Modifier.fillMaxSize(),
                        contentPadding = PaddingValues(16.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        item(key = "intro") {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Icon(Icons.Filled.Lock, null, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                                Spacer(Modifier.width(6.dp))
                                Text(
                                    stringResource(R.string.terms_intro),
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        item(key = "add") {
                            OutlinedButton(onClick = { adding = true }, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                                Icon(Icons.Filled.Add, null, Modifier.size(20.dp))
                                Spacer(Modifier.width(8.dp))
                                Text(stringResource(R.string.terms_add))
                            }
                        }
                        item(key = "mine-title") {
                            Text(stringResource(R.string.terms_mine), style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(top = 8.dp))
                        }
                        if (state.mine.isEmpty()) {
                            item(key = "mine-empty") {
                                Text(stringResource(R.string.terms_mine_empty), style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                        items(state.mine, key = { "m-" + it.id }) { entry ->
                            EntryCard(
                                entry = entry,
                                title = entry.payload?.let { vm.name(it.subjectUser) ?: unknown } ?: stringResource(R.string.terms_unreadable),
                                subtitle = audienceLabel(entry.row.audience, entry.payload?.let { vm.name(it.subjectUser) } ?: unknown),
                                onEdit = if (entry.payload != null) ({ editing = entry }) else null,
                                onDelete = { pendingDelete = entry },
                            )
                        }
                        item(key = "shared-title") {
                            Text(stringResource(R.string.terms_shared), style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(top = 16.dp))
                        }
                        if (state.shared.isEmpty()) {
                            item(key = "shared-empty") {
                                Text(stringResource(R.string.terms_shared_empty), style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                        items(state.shared, key = { "s-" + it.id }) { entry ->
                            val p = entry.payload!!
                            EntryCard(
                                entry = entry,
                                title = stringResource(
                                    R.string.terms_about,
                                    vm.name(entry.row.authorId) ?: unknown,
                                    if (p.subjectUser == userId) stringResource(R.string.terms_you) else vm.name(p.subjectUser) ?: unknown,
                                ),
                                subtitle = null,
                                onEdit = null,
                                onDelete = null,
                            )
                        }
                        if (state.unreadable > 0) {
                            item(key = "unreadable") {
                                Text(
                                    stringResource(R.string.terms_waiting_keys),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
            }
            SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter))
        }
    }

    if (adding || editing != null) {
        EntryDialog(
            existing = editing,
            members = state.members.filter { it.userId != userId },
            saving = state.saving,
            onDismiss = { adding = false; editing = null },
        ) { subject, status, note, since, audience ->
            vm.save(editing, subject, status, note, since, audience) { adding = false; editing = null }
        }
    }
    pendingDelete?.let { entry ->
        ConfirmDialog(
            title = stringResource(R.string.terms_delete_title),
            text = stringResource(R.string.terms_delete_body),
            confirmLabel = stringResource(R.string.action_delete),
            onConfirm = { vm.delete(entry) },
            onDismiss = { pendingDelete = null },
        )
    }
}

@Composable
private fun EntryCard(entry: TermsEntry, title: String, subtitle: String?, onEdit: (() -> Unit)?, onDelete: (() -> Unit)?) {
    val p = entry.payload
    val locale = appLocale()
    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(16.dp), verticalAlignment = Alignment.Top) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                if (p != null) {
                    Surface(color = MaterialTheme.colorScheme.secondaryContainer, shape = MaterialTheme.shapes.small) {
                        Text(
                            stringResource(statusLabel(p.status)),
                            style = MaterialTheme.typography.labelLarge,
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                        )
                    }
                    if (p.note.isNotBlank()) Text(p.note, style = MaterialTheme.typography.bodyLarge)
                    runCatching { LocalDate.parse(p.since) }.getOrNull()?.let { d ->
                        Text(
                            stringResource(R.string.terms_since, mediumDate(d, locale), hebrewDate(d, locale)),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                if (subtitle != null) {
                    Text(subtitle, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
                }
            }
            if (onEdit != null) IconButton(onClick = onEdit) { Icon(Icons.Filled.Edit, stringResource(R.string.action_edit)) }
            if (onDelete != null) IconButton(onClick = onDelete) { Icon(Icons.Filled.Delete, stringResource(R.string.action_delete)) }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun EntryDialog(
    existing: TermsEntry?,
    members: List<Member>,
    saving: Boolean,
    onDismiss: () -> Unit,
    onSave: (subject: String, status: String, note: String, since: LocalDate, audience: String) -> Unit,
) {
    val p = existing?.payload
    var subject by rememberSaveable { mutableStateOf(p?.subjectUser) }
    var status by rememberSaveable { mutableStateOf(p?.status ?: TermsStatus.GREAT) }
    var note by rememberSaveable { mutableStateOf(p?.note.orEmpty()) }
    var since by rememberSaveable { mutableStateOf(p?.since?.let { runCatching { LocalDate.parse(it) }.getOrNull() } ?: LocalDate.now()) }
    var audience by rememberSaveable { mutableStateOf(existing?.row?.audience ?: TermsAudience.SELF) }
    var pickDate by rememberSaveable { mutableStateOf(false) }
    var errorRes by rememberSaveable { mutableStateOf<Int?>(null) }
    val locale = appLocale()
    val unknown = stringResource(R.string.unknown_member)
    val subjectName = members.firstOrNull { it.userId == subject }?.displayName?.ifBlank { null } ?: unknown

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(stringResource(if (existing == null) R.string.terms_add else R.string.terms_edit)) },
                    navigationIcon = { IconButton(onClick = onDismiss) { Icon(Icons.Filled.Close, stringResource(R.string.action_cancel)) } },
                    actions = {
                        TextButton(enabled = !saving, onClick = {
                            val s = subject
                            if (s == null) errorRes = R.string.terms_error_person else onSave(s, status, note, since, audience)
                        }) {
                            if (saving) SmallProgress() else Text(stringResource(R.string.action_save), style = MaterialTheme.typography.titleMedium)
                        }
                    },
                )
            },
        ) { padding ->
            Column(
                Modifier.fillMaxSize().padding(padding).imePadding().verticalScroll(rememberScrollState()).padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(stringResource(R.string.terms_person), style = MaterialTheme.typography.titleSmall)
                if (members.isEmpty()) Text(stringResource(R.string.chats_no_people), style = MaterialTheme.typography.bodyMedium)
                members.forEach { m ->
                    RadioRow(selected = subject == m.userId, enabled = existing == null, label = m.displayName.ifBlank { unknown }) {
                        subject = m.userId
                        errorRes = null
                    }
                }
                Text(stringResource(R.string.terms_status), style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(top = 8.dp))
                TermsStatus.ALL.forEach { st ->
                    RadioRow(selected = status == st, label = stringResource(statusLabel(st))) { status = st }
                }
                OutlinedTextField(
                    value = note,
                    onValueChange = { note = it.take(MAX_TERMS_NOTE) },
                    label = { Text(stringResource(R.string.terms_note)) },
                    minLines = 2,
                    modifier = Modifier.fillMaxWidth(),
                )
                Text(stringResource(R.string.terms_since_label), style = MaterialTheme.typography.titleSmall)
                OutlinedButton(onClick = { pickDate = true }, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                    Text(stringResource(R.string.calendar_day_header, mediumDate(since, locale), hebrewDate(since, locale)))
                }
                Text(stringResource(R.string.terms_who_sees), style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(top = 8.dp))
                TermsAudience.ALL.forEach { a ->
                    RadioRow(
                        selected = audience == a,
                        label = audienceLabel(a, subjectName),
                        hint = stringResource(
                            when (a) {
                                TermsAudience.SELF -> R.string.terms_audience_self_hint
                                TermsAudience.PAIR -> R.string.terms_audience_pair_hint
                                TermsAudience.FAMILY -> R.string.terms_audience_family_hint
                                else -> R.string.terms_audience_circle_hint
                            },
                        ),
                    ) { audience = a }
                }
                if (audience == TermsAudience.CIRCLE) {
                    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer)) {
                        Row(Modifier.padding(16.dp), verticalAlignment = Alignment.Top) {
                            Icon(Icons.Filled.Warning, null, tint = MaterialTheme.colorScheme.onErrorContainer)
                            Spacer(Modifier.width(10.dp))
                            Text(
                                stringResource(R.string.terms_circle_warning),
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onErrorContainer,
                            )
                        }
                    }
                }
                Text(
                    stringResource(R.string.terms_private_note),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                ErrorText(errorRes)
            }
        }
    }
    if (pickDate) DatePick(since, { pickDate = false }) { since = it }
}

@Composable
private fun RadioRow(selected: Boolean, label: String, hint: String? = null, enabled: Boolean = true, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .selectable(selected = selected, enabled = enabled, role = Role.RadioButton, onClick = onClick)
            .padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RadioButton(selected = selected, onClick = null, enabled = enabled)
        Spacer(Modifier.width(10.dp))
        Column {
            Text(label, style = MaterialTheme.typography.bodyLarge)
            if (hint != null) Text(hint, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
