package center.breuer.app.ui.family

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import androidx.annotation.StringRes
import androidx.appcompat.app.AppCompatDelegate
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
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
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ExitToApp
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role as SemanticsRole
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.os.LocaleListCompat
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import center.breuer.app.AppContainer
import center.breuer.app.R
import center.breuer.app.data.Invite
import center.breuer.app.data.Member
import center.breuer.app.data.Repository
import center.breuer.app.data.Role
import center.breuer.app.e2ee.E2eeManager
import center.breuer.app.ui.ButtonProgress
import center.breuer.app.ui.ConfirmDialog
import center.breuer.app.ui.ErrorText
import center.breuer.app.ui.LoadingBox
import center.breuer.app.ui.appLocale
import center.breuer.app.ui.dateTime
import center.breuer.app.ui.keyedViewModel
import center.breuer.app.ui.main.FamilyContext
import center.breuer.app.ui.roleLabel
import center.breuer.app.ui.toMessageRes
import center.breuer.app.util.parseTimestamp
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class FamilyUiState(
    val members: List<Member> = emptyList(),
    val loading: Boolean = true,
    val creatingInvite: Boolean = false,
    val invite: Invite? = null,
    val savingName: Boolean = false,
    /** The family's good-terms tracker setting; null until loaded. */
    val trackerEnabled: Boolean? = null,
    val savingTracker: Boolean = false,
    @StringRes val errorRes: Int? = null,
)

class FamilyViewModel(private val repo: Repository, private val manager: E2eeManager, val ctx: FamilyContext) : ViewModel() {
    private val _state = MutableStateFlow(FamilyUiState())
    val state = _state.asStateFlow()

    init {
        load()
    }

    fun load() {
        viewModelScope.launch {
            runCatching { repo.members(ctx.familyId) }
                .onSuccess { members -> _state.update { it.copy(members = members, loading = false) } }
                .onFailure { e -> _state.update { it.copy(loading = false, errorRes = e.toMessageRes()) } }
        }
        viewModelScope.launch {
            runCatching { manager.termsEnabled(ctx.familyId) }
                .onSuccess { on -> _state.update { it.copy(trackerEnabled = on) } }
        }
    }

    /** Admins: turns the good-terms tracker on or off for the family. */
    fun setTracker(enabled: Boolean) {
        _state.update { it.copy(savingTracker = true, errorRes = null) }
        viewModelScope.launch {
            runCatching { manager.setTermsEnabled(ctx.familyId, enabled) }
                .onSuccess { _state.update { it.copy(trackerEnabled = enabled, savingTracker = false) } }
                .onFailure { e -> _state.update { it.copy(savingTracker = false, errorRes = e.toMessageRes()) } }
        }
    }

    fun createInvite(role: Role) {
        _state.update { it.copy(creatingInvite = true, errorRes = null) }
        viewModelScope.launch {
            runCatching { repo.createInvite(ctx.familyId, role) }
                .onSuccess { inv -> _state.update { it.copy(creatingInvite = false, invite = inv) } }
                .onFailure { e -> _state.update { it.copy(creatingInvite = false, errorRes = e.toMessageRes(R.string.family_error_invite)) } }
        }
    }

    fun closeInvite() = _state.update { it.copy(invite = null) }

    fun saveName(name: String, onSaved: (String) -> Unit) {
        val trimmed = name.trim()
        if (trimmed.isEmpty()) return
        _state.update { it.copy(savingName = true) }
        viewModelScope.launch {
            runCatching { repo.updateDisplayName(trimmed) }
                .onSuccess {
                    _state.update { it.copy(savingName = false) }
                    onSaved(trimmed)
                    load()
                }
                .onFailure { e -> _state.update { it.copy(savingName = false, errorRes = e.toMessageRes()) } }
        }
    }

    fun showError(@StringRes res: Int?) = _state.update { it.copy(errorRes = res) }
}

@Composable
fun FamilyTab(
    container: AppContainer,
    ctx: FamilyContext,
    displayName: String,
    email: String?,
    onNameChanged: (String) -> Unit,
    onSignOut: () -> Unit,
    onLeave: (String, (Int?) -> Unit) -> Unit,
    onOpenDevices: () -> Unit,
    onOpenTerms: () -> Unit,
) {
    val manager = container.e2ee(ctx.userId)
    val vm = keyedViewModel("family-${ctx.familyId}-${ctx.userId}-${ctx.role}") { FamilyViewModel(container.repository, manager, ctx) }
    val state by vm.state.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    val errorText = state.errorRes?.let { stringResource(it) }
    LaunchedEffect(errorText) {
        if (errorText != null) {
            snackbar.showSnackbar(errorText)
            vm.showError(null)
        }
    }

    var showRolePicker by remember { mutableStateOf(false) }
    var showNameEditor by remember { mutableStateOf(false) }
    var confirmLeave by remember { mutableStateOf(false) }
    var confirmSignOut by remember { mutableStateOf(false) }

    Box(Modifier.fillMaxSize()) {
        if (state.loading) {
            LoadingBox()
        } else {
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                item(key = "header") {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(ctx.familyName, style = MaterialTheme.typography.headlineMedium)
                        Text(
                            pluralStringResource(R.plurals.family_member_count, state.members.size, state.members.size),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                if (ctx.isAdmin) {
                    item(key = "invite") {
                        Button(
                            onClick = { showRolePicker = true },
                            enabled = !state.creatingInvite,
                            modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                        ) {
                            if (state.creatingInvite) {
                                ButtonProgress()
                            } else {
                                Icon(Icons.Filled.Share, contentDescription = null, modifier = Modifier.size(20.dp))
                                Spacer(Modifier.width(8.dp))
                                Text(stringResource(R.string.family_invite))
                            }
                        }
                    }
                }
                item(key = "members-title") {
                    Text(stringResource(R.string.family_members), style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(top = 8.dp))
                }
                items(state.members, key = { it.userId }) { member ->
                    MemberRow(member, isMe = member.userId == ctx.userId)
                }
                if (state.trackerEnabled == true || ctx.isAdmin) {
                    item(key = "terms") {
                        SectionTitle(R.string.terms_title)
                        TermsCard(
                            enabled = state.trackerEnabled == true,
                            isAdmin = ctx.isAdmin,
                            saving = state.savingTracker,
                            onToggle = vm::setTracker,
                            onOpen = onOpenTerms,
                        )
                    }
                }
                item(key = "me") {
                    SectionTitle(R.string.family_about_me)
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(stringResource(R.string.family_my_name), style = MaterialTheme.typography.labelLarge)
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    displayName.ifBlank { stringResource(R.string.unknown_member) },
                                    style = MaterialTheme.typography.titleMedium,
                                    modifier = Modifier.weight(1f),
                                )
                                TextButton(onClick = { showNameEditor = true }) {
                                    Icon(Icons.Filled.Edit, contentDescription = null, modifier = Modifier.size(18.dp))
                                    Spacer(Modifier.width(6.dp))
                                    Text(stringResource(R.string.action_edit))
                                }
                            }
                            if (email != null) {
                                Text(
                                    stringResource(R.string.family_signed_in_as, email),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
                item(key = "devices") {
                    OutlinedButton(
                        onClick = onOpenDevices,
                        modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                    ) {
                        Icon(Icons.Filled.Lock, contentDescription = null, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(8.dp))
                        Column(Modifier.weight(1f)) {
                            Text(stringResource(R.string.devices_open))
                            Text(
                                stringResource(R.string.devices_open_hint),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
                item(key = "language") {
                    SectionTitle(R.string.language_title)
                    LanguagePicker()
                }
                item(key = "actions") {
                    Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(top = 16.dp)) {
                        HorizontalDivider()
                        OutlinedButton(
                            onClick = { confirmSignOut = true },
                            modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                        ) {
                            Icon(Icons.AutoMirrored.Filled.ExitToApp, contentDescription = null, modifier = Modifier.size(20.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(stringResource(R.string.action_sign_out))
                        }
                        TextButton(onClick = { confirmLeave = true }, modifier = Modifier.fillMaxWidth()) {
                            Text(
                                stringResource(R.string.family_leave, ctx.familyName),
                                color = MaterialTheme.colorScheme.error,
                            )
                        }
                    }
                }
            }
        }
        SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter))
    }

    if (showRolePicker) {
        RolePickerDialog(
            onDismiss = { showRolePicker = false },
            onPick = { role ->
                showRolePicker = false
                vm.createInvite(role)
            },
        )
    }
    state.invite?.let { invite -> InviteDialog(invite, ctx.familyName, onDismiss = vm::closeInvite) }
    if (showNameEditor) {
        NameEditorDialog(
            initial = displayName,
            saving = state.savingName,
            onDismiss = { showNameEditor = false },
            onSave = { name -> vm.saveName(name) { onNameChanged(it); showNameEditor = false } },
        )
    }
    if (confirmLeave) {
        ConfirmDialog(
            title = stringResource(R.string.family_leave_title),
            text = stringResource(R.string.family_leave_body, ctx.familyName),
            confirmLabel = stringResource(R.string.family_leave_confirm),
            onConfirm = { onLeave(ctx.familyId) { err -> vm.showError(err) } },
            onDismiss = { confirmLeave = false },
        )
    }
    if (confirmSignOut) {
        ConfirmDialog(
            title = stringResource(R.string.sign_out_title),
            text = stringResource(R.string.sign_out_body),
            confirmLabel = stringResource(R.string.action_sign_out),
            onConfirm = onSignOut,
            onDismiss = { confirmSignOut = false },
        )
    }
}

@Composable
private fun TermsCard(enabled: Boolean, isAdmin: Boolean, saving: Boolean, onToggle: (Boolean) -> Unit, onOpen: () -> Unit) {
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(stringResource(R.string.terms_family_hint), style = MaterialTheme.typography.bodyMedium)
            if (isAdmin) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(R.string.terms_switch), style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
                    Switch(checked = enabled, onCheckedChange = onToggle, enabled = !saving)
                }
            }
            if (enabled) {
                OutlinedButton(onClick = onOpen, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                    Text(stringResource(R.string.terms_open))
                }
            }
        }
    }
}

@Composable
private fun SectionTitle(@StringRes res: Int) {
    Text(
        stringResource(res),
        style = MaterialTheme.typography.titleLarge,
        modifier = Modifier.padding(top = 16.dp, bottom = 8.dp),
    )
}

@Composable
private fun MemberRow(member: Member, isMe: Boolean) {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val name = member.displayName.ifBlank { stringResource(R.string.unknown_member) }
        Text(
            if (isMe) stringResource(R.string.family_member_you, name) else name,
            style = MaterialTheme.typography.bodyLarge,
            modifier = Modifier.weight(1f),
        )
        RoleBadge(member.role)
    }
}

@Composable
private fun RoleBadge(role: Role) {
    val (container, content) = when (role) {
        Role.ADMIN -> MaterialTheme.colorScheme.primaryContainer to MaterialTheme.colorScheme.onPrimaryContainer
        Role.ADULT -> MaterialTheme.colorScheme.secondaryContainer to MaterialTheme.colorScheme.onSecondaryContainer
        Role.CHILD -> MaterialTheme.colorScheme.surfaceVariant to MaterialTheme.colorScheme.onSurfaceVariant
    }
    Surface(color = container, contentColor = content, shape = MaterialTheme.shapes.small) {
        Text(roleLabel(role), style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp))
    }
}

@Composable
private fun RolePickerDialog(onDismiss: () -> Unit, onPick: (Role) -> Unit) {
    var role by remember { mutableStateOf(Role.ADULT) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.family_invite_title)) },
        text = {
            Column {
                Text(stringResource(R.string.family_invite_role_prompt), style = MaterialTheme.typography.bodyLarge)
                listOf(Role.ADULT to R.string.family_invite_role_adult_hint, Role.CHILD to R.string.family_invite_role_child_hint)
                    .forEach { (option, hint) ->
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .selectable(selected = role == option, onClick = { role = option }, role = SemanticsRole.RadioButton)
                                .padding(vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(selected = role == option, onClick = null)
                            Spacer(Modifier.width(8.dp))
                            Column {
                                Text(roleLabel(option), style = MaterialTheme.typography.titleMedium)
                                Text(stringResource(hint), style = MaterialTheme.typography.bodySmall)
                            }
                        }
                    }
            }
        },
        confirmButton = { TextButton(onClick = { onPick(role) }) { Text(stringResource(R.string.family_invite_create)) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}

@Composable
private fun InviteDialog(invite: Invite, familyName: String, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val locale = appLocale()
    var copied by remember { mutableStateOf(false) }
    val expiry = remember(invite.expiresAt, locale) {
        runCatching { dateTime(context, parseTimestamp(invite.expiresAt), locale) }.getOrDefault(invite.expiresAt)
    }
    val shareText = stringResource(R.string.family_invite_share_text, familyName, invite.code)
    val shareTitle = stringResource(R.string.family_invite_share)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.family_invite_ready)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(stringResource(R.string.family_invite_for_role, roleLabel(invite.role)), style = MaterialTheme.typography.bodyLarge)
                SelectionContainer {
                    Text(
                        invite.code,
                        style = MaterialTheme.typography.headlineLarge.copy(fontFamily = FontFamily.Monospace, letterSpacing = 4.sp),
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.primary,
                    )
                }
                Text(stringResource(R.string.family_invite_expires, expiry), style = MaterialTheme.typography.bodyMedium)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    AssistChip(
                        onClick = {
                            copyToClipboard(context, invite.code)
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

private fun copyToClipboard(context: Context, text: String) {
    val clipboard = context.getSystemService(ClipboardManager::class.java)
    clipboard?.setPrimaryClip(ClipData.newPlainText(context.getString(R.string.family_invite_code_label), text))
}

@Composable
private fun NameEditorDialog(initial: String, saving: Boolean, onDismiss: () -> Unit, onSave: (String) -> Unit) {
    var name by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.family_edit_name)) },
        text = {
            Column {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it.take(80) },
                    label = { Text(stringResource(R.string.onboarding_your_name)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (name.isBlank()) ErrorText(R.string.onboarding_error_name)
            }
        },
        confirmButton = {
            TextButton(onClick = { onSave(name) }, enabled = !saving && name.isNotBlank()) { Text(stringResource(R.string.action_save)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}

/** System / English / Yiddish, using the per-app language API. */
@Composable
private fun LanguagePicker() {
    val current = remember { AppCompatDelegate.getApplicationLocales().toLanguageTags() }
    val options = listOf(
        "" to stringResource(R.string.language_system),
        "en" to stringResource(R.string.language_english),
        "yi" to stringResource(R.string.language_yiddish),
    )
    val selected = options.firstOrNull { (tag, _) -> tag.isNotEmpty() && current.startsWith(tag) }?.first ?: ""
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(vertical = 8.dp)) {
            options.forEach { (tag, label) ->
                Row(
                    Modifier
                        .fillMaxWidth()
                        .selectable(
                            selected = tag == selected,
                            role = SemanticsRole.RadioButton,
                            onClick = {
                                AppCompatDelegate.setApplicationLocales(
                                    if (tag.isEmpty()) LocaleListCompat.getEmptyLocaleList() else LocaleListCompat.forLanguageTags(tag),
                                )
                            },
                        )
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    RadioButton(selected = tag == selected, onClick = null)
                    Spacer(Modifier.width(12.dp))
                    Text(label, style = MaterialTheme.typography.bodyLarge)
                }
            }
        }
    }
}
