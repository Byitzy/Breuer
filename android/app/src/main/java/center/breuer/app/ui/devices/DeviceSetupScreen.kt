package center.breuer.app.ui.devices

import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import center.breuer.app.R
import center.breuer.app.e2ee.DeviceStatus
import center.breuer.app.e2ee.E2eeManager
import center.breuer.app.e2ee.LinkSession
import center.breuer.app.e2ee.NoBackupException
import center.breuer.app.e2ee.VersionRollbackException
import center.breuer.app.e2ee.WrongAccountException
import center.breuer.app.ui.ButtonProgress
import center.breuer.app.ui.ErrorText
import center.breuer.app.ui.keyedViewModel
import center.breuer.app.ui.toMessageRes
import center.breuer.crypto.CryptoException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** Where the person is in setting up this phone. */
sealed interface SetupStep {
    data object Choose : SetupStep

    /** The recovery code, shown once (never stored on the phone). */
    class ShowCode(val words: List<String>) : SetupStep

    data object EnterCode : SetupStep

    /** QR code shown; [code] is the number to compare once the other device answered. */
    class Link(val qrText: String, val code: String?) : SetupStep

    data object Done : SetupStep
}

data class SetupUiState(
    val step: SetupStep = SetupStep.Choose,
    val working: Boolean = false,
    @StringRes val errorRes: Int? = null,
)

class DeviceSetupViewModel(private val manager: E2eeManager) : ViewModel() {
    private val _state = MutableStateFlow(SetupUiState())
    val state = _state.asStateFlow()
    private var session: LinkSession? = null
    private var pollJob: Job? = null

    fun createIdentity() = work {
        val code = manager.createIdentity()
        _state.update { it.copy(step = SetupStep.ShowCode(code.trim().split(Regex("\\s+")))) }
    }

    fun confirmWrittenDown() {
        manager.finishFirstDevice()
        _state.update { it.copy(step = SetupStep.Done) }
    }

    fun showRecovery() = _state.update { it.copy(step = SetupStep.EnterCode, errorRes = null) }

    fun back() {
        cancelLink()
        _state.update { it.copy(step = SetupStep.Choose, errorRes = null) }
    }

    fun restore(code: String) = work {
        manager.restore(code)
        _state.update { it.copy(step = SetupStep.Done) }
    }

    fun startLink() = work {
        cancelLink()
        val s = manager.startLink()
        session = s
        _state.update { it.copy(step = SetupStep.Link(s.qrText, null)) }
        pollJob = viewModelScope.launch {
            // Link requests expire after 10 minutes on the server.
            repeat(LINK_POLLS) {
                val code = runCatching { manager.pollLink(s) }.getOrNull()
                if (code != null) {
                    _state.update { it.copy(step = SetupStep.Link(s.qrText, code)) }
                    return@launch
                }
                delay(LINK_POLL_MS)
            }
            cancelLink()
            _state.update { it.copy(step = SetupStep.Choose, errorRes = R.string.approve_error_code) }
        }
    }

    fun codesMatch() = work {
        val s = session ?: return@work
        manager.confirmLink(s)
        session = null
        _state.update { it.copy(step = SetupStep.Done) }
    }

    fun codesDiffer() {
        cancelLink()
        _state.update { it.copy(step = SetupStep.Choose, errorRes = R.string.setup_link_mismatch) }
    }

    private fun cancelLink() {
        pollJob?.cancel()
        pollJob = null
        val s = session ?: return
        session = null
        CoroutineScope(Dispatchers.IO).launch { runCatching { manager.cancelLink(s) } }
    }

    private fun work(block: suspend () -> Unit) {
        if (_state.value.working) return
        _state.update { it.copy(working = true, errorRes = null) }
        viewModelScope.launch {
            runCatching { block() }.onFailure { e ->
                _state.update { it.copy(errorRes = e.toSetupMessage()) }
            }
            _state.update { it.copy(working = false) }
        }
    }

    override fun onCleared() {
        if (_state.value.step !is SetupStep.Done) cancelLink()
    }

    private companion object {
        const val LINK_POLL_MS = 2_000L
        const val LINK_POLLS = 300
    }
}

@StringRes
private fun Throwable.toSetupMessage(): Int = when (this) {
    is CryptoException.InvalidRecoveryCode, is CryptoException.DecryptionFailed, is WrongAccountException -> R.string.setup_error_recovery
    is NoBackupException -> R.string.setup_error_no_backup
    is VersionRollbackException -> R.string.setup_error_taken
    else -> toMessageRes()
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DeviceSetupScreen(manager: E2eeManager, onDone: () -> Unit) {
    val vm = keyedViewModel("setup-${manager.userId}") { DeviceSetupViewModel(manager) }
    val state by vm.state.collectAsStateWithLifecycle()
    val status by manager.status.collectAsStateWithLifecycle()

    LaunchedEffect(state.step, status) {
        if (state.step is SetupStep.Done || (status == DeviceStatus.TRUSTED && state.step !is SetupStep.ShowCode)) onDone()
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.setup_title)) },
                navigationIcon = {
                    if (state.step !is SetupStep.ShowCode) {
                        IconButton(onClick = { if (state.step is SetupStep.Choose) onDone() else vm.back() }) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.action_back))
                        }
                    }
                },
            )
        },
    ) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            when (val step = state.step) {
                SetupStep.Choose -> when (status) {
                    DeviceStatus.NEEDS_FIRST_DEVICE -> FirstDevice(state.working, vm::createIdentity)
                    DeviceStatus.NEEDS_APPROVAL -> OtherDevice(state.working, vm::startLink, vm::showRecovery)
                    else -> Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) { CircularProgressIndicator() }
                }
                is SetupStep.ShowCode -> ShowRecoveryCode(step.words, vm::confirmWrittenDown)
                SetupStep.EnterCode -> EnterRecoveryCode(state.working, vm::restore)
                is SetupStep.Link -> LinkStep(step, state.working, vm::codesMatch, vm::codesDiffer)
                SetupStep.Done -> Text(stringResource(R.string.setup_done), style = MaterialTheme.typography.bodyLarge)
            }
            ErrorText(state.errorRes)
        }
    }
}

@Composable
private fun FirstDevice(working: Boolean, onCreate: () -> Unit) {
    Text(stringResource(R.string.setup_first_title), style = MaterialTheme.typography.headlineSmall)
    Text(stringResource(R.string.setup_first_body), style = MaterialTheme.typography.bodyLarge)
    Button(onClick = onCreate, enabled = !working, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
        if (working) ButtonProgress() else Text(stringResource(R.string.setup_first_action))
    }
}

@Composable
private fun OtherDevice(working: Boolean, onApprove: () -> Unit, onRecovery: () -> Unit) {
    Text(stringResource(R.string.setup_other_title), style = MaterialTheme.typography.headlineSmall)
    Text(stringResource(R.string.setup_other_body), style = MaterialTheme.typography.bodyLarge)
    Button(onClick = onApprove, enabled = !working, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
        if (working) ButtonProgress() else Text(stringResource(R.string.setup_approve_action))
    }
    OutlinedButton(onClick = onRecovery, enabled = !working, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
        Text(stringResource(R.string.setup_recovery_action))
    }
}

@Composable
private fun ShowRecoveryCode(words: List<String>, onConfirm: () -> Unit) {
    SecureWindow()
    var checked by remember { mutableStateOf(false) }
    Text(stringResource(R.string.setup_code_title), style = MaterialTheme.typography.headlineSmall)
    Text(stringResource(R.string.setup_code_body), style = MaterialTheme.typography.bodyLarge)
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        modifier = Modifier.fillMaxWidth(),
    ) {
        // The words are English (BIP39) and keep their order left to right in every language.
        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                words.chunked(2).forEachIndexed { row, pair ->
                    Row(Modifier.fillMaxWidth()) {
                        pair.forEachIndexed { col, word ->
                            val n = row * 2 + col + 1
                            Text(
                                "$n. $word",
                                fontFamily = FontFamily.Monospace,
                                style = MaterialTheme.typography.titleMedium,
                                modifier = Modifier.weight(1f),
                            )
                        }
                    }
                }
            }
        }
    }
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
        Checkbox(checked = checked, onCheckedChange = { checked = it })
        Spacer(Modifier.width(4.dp))
        Text(stringResource(R.string.setup_code_confirm), style = MaterialTheme.typography.bodyLarge)
    }
    Button(onClick = onConfirm, enabled = checked, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
        Text(stringResource(R.string.action_done))
    }
}

@Composable
private fun EnterRecoveryCode(working: Boolean, onRestore: (String) -> Unit) {
    SecureWindow()
    var text by remember { mutableStateOf("") }
    Text(stringResource(R.string.setup_recovery_title), style = MaterialTheme.typography.headlineSmall)
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
        OutlinedTextField(
            value = text,
            onValueChange = { text = it.take(400) },
            label = { Text(stringResource(R.string.setup_recovery_label)) },
            minLines = 4,
            enabled = !working,
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.None,
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Password,
            ),
            modifier = Modifier.fillMaxWidth(),
        )
    }
    val wordCount = text.trim().split(Regex("\\s+")).count { it.isNotEmpty() }
    Button(
        onClick = { onRestore(text) },
        enabled = !working && wordCount == 24,
        modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
    ) {
        if (working) ButtonProgress() else Text(stringResource(R.string.setup_recovery_restore))
    }
}

@Composable
private fun LinkStep(step: SetupStep.Link, working: Boolean, onMatch: () -> Unit, onDiffer: () -> Unit) {
    Text(stringResource(R.string.setup_link_title), style = MaterialTheme.typography.headlineSmall)
    if (step.code == null) {
        Text(stringResource(R.string.setup_link_body), style = MaterialTheme.typography.bodyLarge)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
            QrCodeImage(step.qrText, stringResource(R.string.setup_link_qr))
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            CircularProgressIndicator(Modifier.padding(end = 12.dp))
            Text(stringResource(R.string.setup_link_waiting), style = MaterialTheme.typography.bodyLarge)
        }
    } else {
        CompareCodes(step.code, working, onMatch, onDiffer)
    }
}

/** Both devices show the number; the person confirms they match. */
@Composable
fun CompareCodes(code: String, working: Boolean, onMatch: () -> Unit, onDiffer: () -> Unit) {
    Text(stringResource(R.string.setup_compare), style = MaterialTheme.typography.bodyLarge)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) { ComparisonCode(code) }
    Button(onClick = onMatch, enabled = !working, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
        if (working) ButtonProgress() else Text(stringResource(R.string.setup_codes_match))
    }
    OutlinedButton(onClick = onDiffer, enabled = !working, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
        Text(stringResource(R.string.setup_codes_differ))
    }
}
