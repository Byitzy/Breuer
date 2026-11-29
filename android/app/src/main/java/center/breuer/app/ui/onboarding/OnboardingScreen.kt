package center.breuer.app.ui.onboarding

import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import center.breuer.app.AppContainer
import center.breuer.app.R
import center.breuer.app.data.Repository
import center.breuer.app.ui.ButtonProgress
import center.breuer.app.ui.ErrorText
import center.breuer.app.ui.keyedViewModel
import center.breuer.app.ui.toMessageRes
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class OnboardingUiState(
    val name: String = "",
    val familyName: String = "",
    val code: String = "",
    val busy: Boolean = false,
    @StringRes val errorRes: Int? = null,
)

class OnboardingViewModel(private val repo: Repository, initialName: String) : ViewModel() {
    private val savedName = initialName
    private val _state = MutableStateFlow(OnboardingUiState(name = initialName))
    val state = _state.asStateFlow()

    fun onNameChange(v: String) = _state.update { it.copy(name = v.take(80), errorRes = null) }
    fun onFamilyNameChange(v: String) = _state.update { it.copy(familyName = v.take(80), errorRes = null) }
    fun onCodeChange(v: String) = _state.update {
        it.copy(code = v.filter(Char::isLetterOrDigit).uppercase().take(CODE_LENGTH), errorRes = null)
    }

    fun createFamily(onNameSaved: (String) -> Unit, onDone: (String) -> Unit) = run(onNameSaved, onDone, R.string.error_generic) {
        repo.createFamily(_state.value.familyName).id
    }

    fun joinFamily(onNameSaved: (String) -> Unit, onDone: (String) -> Unit) = run(onNameSaved, onDone, R.string.onboarding_error_invite) {
        repo.acceptInvite(_state.value.code)
    }

    private fun run(
        onNameSaved: (String) -> Unit,
        onDone: (String) -> Unit,
        @StringRes fallback: Int,
        action: suspend () -> String,
    ) {
        val name = _state.value.name.trim()
        if (name.isEmpty()) {
            _state.update { it.copy(errorRes = R.string.onboarding_error_name) }
            return
        }
        _state.update { it.copy(busy = true, errorRes = null) }
        viewModelScope.launch {
            runCatching {
                if (name != savedName) {
                    repo.updateDisplayName(name)
                    onNameSaved(name)
                }
                action()
            }.onSuccess { familyId ->
                _state.update { it.copy(busy = false) }
                onDone(familyId)
            }.onFailure { e ->
                _state.update { it.copy(busy = false, errorRes = e.toMessageRes(fallback)) }
            }
        }
    }

    companion object {
        const val CODE_LENGTH = 8
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun OnboardingScreen(
    container: AppContainer,
    initialName: String,
    canGoBack: Boolean,
    onBack: () -> Unit,
    onNameSaved: (String) -> Unit,
    onFamilyJoined: (String) -> Unit,
    onSignOut: () -> Unit,
) {
    val vm = keyedViewModel { OnboardingViewModel(container.repository, initialName) }
    val state by vm.state.collectAsStateWithLifecycle()

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(if (canGoBack) R.string.onboarding_add_family_title else R.string.onboarding_title)) },
                navigationIcon = {
                    if (canGoBack) {
                        IconButton(onClick = onBack) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.action_back))
                        }
                    }
                },
            )
        },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            if (!canGoBack) {
                Text(stringResource(R.string.onboarding_intro), style = MaterialTheme.typography.bodyLarge)
            }
            OutlinedTextField(
                value = state.name,
                onValueChange = vm::onNameChange,
                label = { Text(stringResource(R.string.onboarding_your_name)) },
                singleLine = true,
                enabled = !state.busy,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words),
                modifier = Modifier.fillMaxWidth(),
            )
            ErrorText(state.errorRes)

            SectionCard(
                title = stringResource(R.string.onboarding_create_title),
                body = stringResource(R.string.onboarding_create_body),
            ) {
                OutlinedTextField(
                    value = state.familyName,
                    onValueChange = vm::onFamilyNameChange,
                    label = { Text(stringResource(R.string.onboarding_family_name)) },
                    singleLine = true,
                    enabled = !state.busy,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words),
                    modifier = Modifier.fillMaxWidth(),
                )
                Button(
                    onClick = { vm.createFamily(onNameSaved, onFamilyJoined) },
                    enabled = !state.busy && state.familyName.isNotBlank(),
                    modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                ) {
                    if (state.busy) ButtonProgress() else Text(stringResource(R.string.onboarding_create_action))
                }
            }

            SectionCard(
                title = stringResource(R.string.onboarding_join_title),
                body = stringResource(R.string.onboarding_join_body),
            ) {
                OutlinedTextField(
                    value = state.code,
                    onValueChange = vm::onCodeChange,
                    label = { Text(stringResource(R.string.onboarding_code_label)) },
                    singleLine = true,
                    enabled = !state.busy,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedButton(
                    onClick = { vm.joinFamily(onNameSaved, onFamilyJoined) },
                    enabled = !state.busy && state.code.length == OnboardingViewModel.CODE_LENGTH,
                    modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                ) {
                    Text(stringResource(R.string.onboarding_join_action))
                }
            }

            if (!canGoBack) {
                TextButton(onClick = onSignOut) { Text(stringResource(R.string.action_sign_out)) }
            }
        }
    }
}

@Composable
private fun SectionCard(title: String, body: String, content: @Composable () -> Unit) {
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(title, style = MaterialTheme.typography.titleLarge)
            Text(body, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            content()
        }
    }
}
