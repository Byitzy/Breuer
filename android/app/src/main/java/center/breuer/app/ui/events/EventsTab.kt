package center.breuer.app.ui.events

import androidx.annotation.StringRes
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import center.breuer.app.AppContainer
import center.breuer.app.R
import center.breuer.app.data.Membership
import center.breuer.app.e2ee.E2eeManager
import center.breuer.app.e2ee.JointEventRow
import center.breuer.app.ui.SmallProgress
import center.breuer.app.ui.LoadingBox
import center.breuer.app.ui.keyedViewModel
import center.breuer.app.ui.main.FamilyContext
import center.breuer.app.ui.toMessageRes
import center.breuer.app.util.joinNames
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class EventsUiState(
    val events: List<JointEventRow> = emptyList(),
    val loading: Boolean = true,
    val refreshing: Boolean = false,
    val busy: Boolean = false,
    @StringRes val errorRes: Int? = null,
)

/** Joint events the person can see: those they joined and those of their families (section 8). */
class EventsViewModel(val manager: E2eeManager, val ctx: FamilyContext) : ViewModel() {
    private val _state = MutableStateFlow(EventsUiState())
    val state = _state.asStateFlow()

    init {
        load()
        viewModelScope.launch { manager.changes.collect { load() } }
    }

    fun load(pull: Boolean = false) {
        if (pull) _state.update { it.copy(refreshing = true) }
        viewModelScope.launch {
            runCatching { manager.server.jointEvents() }
                .onSuccess { list ->
                    _state.update {
                        it.copy(
                            events = list.sortedWith(compareBy<JointEventRow> { e -> e.archived }.thenByDescending { e -> e.createdAt.orEmpty() }),
                            loading = false,
                            refreshing = false,
                        )
                    }
                }
                .onFailure { e -> _state.update { it.copy(loading = false, refreshing = false, errorRes = e.toMessageRes()) } }
        }
    }

    /** Admins: a new event of the current family. */
    fun create(title: String, onCreated: (String) -> Unit) {
        if (title.isBlank()) return
        busy {
            val id = manager.server.createJointEvent(ctx.familyId, title.trim().take(200))
            manager.refreshAll()
            load()
            onCreated(id)
        }
    }

    /** Admins: links the current family to another family's event. */
    fun accept(code: String, onLinked: (String) -> Unit) {
        if (code.isBlank()) return
        busy(R.string.events_error_code) {
            val id = manager.server.acceptJointEventLink(code.trim().uppercase(), ctx.familyId)
            load()
            onLinked(id)
        }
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

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EventsTab(container: AppContainer, ctx: FamilyContext, memberships: List<Membership>, onOpenEvent: (String) -> Unit) {
    val manager = container.e2ee(ctx.userId)
    val vm = keyedViewModel("events-${ctx.familyId}-${ctx.userId}-${ctx.role}") { EventsViewModel(manager, ctx) }
    val state by vm.state.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    val errorText = state.errorRes?.let { stringResource(it) }
    LaunchedEffect(errorText) {
        if (errorText != null) {
            snackbar.showSnackbar(errorText)
            vm.dismissError()
        }
    }
    var showCreate by rememberSaveable { mutableStateOf(false) }
    var showCode by rememberSaveable { mutableStateOf(false) }
    val myFamilies = memberships.associate { it.familyId to (it.families?.name ?: "") }

    Box(Modifier.fillMaxSize()) {
        if (state.loading) {
            LoadingBox()
        } else {
            PullToRefreshBox(isRefreshing = state.refreshing, onRefresh = { vm.load(pull = true) }, modifier = Modifier.fillMaxSize()) {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 16.dp, bottom = 96.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    item(key = "intro") {
                        Text(
                            stringResource(R.string.events_intro),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    if (ctx.isAdmin) {
                        item(key = "code") {
                            OutlinedButton(onClick = { showCode = true }, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                                Text(stringResource(R.string.events_enter_code, ctx.familyName))
                            }
                        }
                    }
                    if (state.events.isEmpty()) {
                        item(key = "empty") {
                            Text(
                                stringResource(R.string.events_empty),
                                style = MaterialTheme.typography.bodyLarge,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(vertical = 24.dp),
                            )
                        }
                    }
                    items(state.events, key = { it.id }) { event ->
                        EventCard(event, ctx.userId, myFamilies) { onOpenEvent(event.id) }
                    }
                }
            }
        }
        if (ctx.isAdmin) {
            ExtendedFloatingActionButton(
                onClick = { showCreate = true },
                icon = { Icon(Icons.Filled.Add, contentDescription = null) },
                text = { Text(stringResource(R.string.events_new)) },
                modifier = Modifier.align(Alignment.BottomEnd).padding(16.dp),
            )
        }
        SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter))
    }

    if (showCreate) {
        TextInputDialog(
            title = stringResource(R.string.events_new),
            label = stringResource(R.string.events_title_label),
            body = stringResource(R.string.events_new_body, ctx.familyName),
            confirm = stringResource(R.string.events_create),
            busy = state.busy,
            maxLength = 200,
            onDismiss = { showCreate = false },
        ) { title ->
            vm.create(title) { id ->
                showCreate = false
                onOpenEvent(id)
            }
        }
    }
    if (showCode) {
        TextInputDialog(
            title = stringResource(R.string.events_code_title),
            label = stringResource(R.string.events_code_label),
            body = stringResource(R.string.events_code_body, ctx.familyName),
            confirm = stringResource(R.string.events_link),
            busy = state.busy,
            maxLength = 8,
            capitalization = KeyboardCapitalization.Characters,
            onDismiss = { showCode = false },
        ) { code ->
            vm.accept(code) { id ->
                showCode = false
                onOpenEvent(id)
            }
        }
    }
}

@Composable
private fun EventCard(event: JointEventRow, userId: String, myFamilies: Map<String, String>, onClick: () -> Unit) {
    Card(Modifier.fillMaxWidth().clickable(onClick = onClick)) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(event.title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                if (event.archived) {
                    Text(stringResource(R.string.events_archived), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            val mine = event.families.mapNotNull { myFamilies[it] }.filter { it.isNotBlank() }
            if (mine.isNotEmpty()) {
                Text(stringResource(R.string.events_with_family, mine.joinToString(", ")), style = MaterialTheme.typography.bodyMedium)
            }
            Text(
                familyNamesText(event) + "  " +
                    pluralStringResource(R.plurals.events_members, event.members.size, event.members.size),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Text(
                stringResource(if (userId in event.members) R.string.events_joined else R.string.events_not_joined),
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.primary,
            )
        }
    }
}

/** The linked families by name ("Breuer and Klein"); the count while some name cannot be read. */
@Composable
fun familyNamesText(event: JointEventRow): String {
    val names = event.familyNamesInOrder()
        ?: return pluralStringResource(R.plurals.events_families, event.families.size, event.families.size)
    val pattern = stringResource(R.string.names_and)
    return joinNames(names) { first, last -> String.format(pattern, first, last) }
}

@Composable
fun TextInputDialog(
    title: String,
    label: String,
    body: String?,
    confirm: String,
    busy: Boolean,
    maxLength: Int,
    onDismiss: () -> Unit,
    capitalization: KeyboardCapitalization = KeyboardCapitalization.Sentences,
    initial: String = "",
    onConfirm: (String) -> Unit,
) {
    var text by rememberSaveable { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (body != null) Text(body, style = MaterialTheme.typography.bodyMedium)
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it.take(maxLength) },
                    label = { Text(label) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(capitalization = capitalization),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        },
        confirmButton = {
            TextButton(onClick = { onConfirm(text) }, enabled = text.isNotBlank() && !busy) {
                if (busy) SmallProgress() else Text(confirm)
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}
