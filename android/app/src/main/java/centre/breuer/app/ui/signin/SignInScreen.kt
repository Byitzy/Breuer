package centre.breuer.app.ui.signin

import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import centre.breuer.app.AppContainer
import centre.breuer.app.R
import centre.breuer.app.data.Repository
import centre.breuer.app.ui.ButtonProgress
import centre.breuer.app.ui.ErrorText
import centre.breuer.app.ui.keyedViewModel
import centre.breuer.app.ui.toMessageRes
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class SignInUiState(
    val email: String = "",
    val code: String = "",
    val codeSent: Boolean = false,
    val busy: Boolean = false,
    @StringRes val errorRes: Int? = null,
    @StringRes val infoRes: Int? = null,
)

class SignInViewModel(private val repo: Repository) : ViewModel() {
    private val _state = MutableStateFlow(SignInUiState())
    val state = _state.asStateFlow()

    fun onEmailChange(value: String) = _state.update { it.copy(email = value.trim(), errorRes = null) }

    fun onCodeChange(value: String) =
        _state.update { it.copy(code = value.filter(Char::isDigit).take(CODE_LENGTH), errorRes = null) }

    fun sendCode() {
        val email = _state.value.email
        if (!EMAIL.matches(email)) {
            _state.update { it.copy(errorRes = R.string.sign_in_error_email) }
            return
        }
        _state.update { it.copy(busy = true, errorRes = null, infoRes = null) }
        viewModelScope.launch {
            runCatching { repo.sendCode(email) }
                .onSuccess { _state.update { it.copy(busy = false, codeSent = true, code = "", infoRes = R.string.sign_in_code_sent) } }
                .onFailure { e -> _state.update { it.copy(busy = false, errorRes = e.toMessageRes(R.string.sign_in_error_send)) } }
        }
    }

    fun verify() {
        val s = _state.value
        if (s.code.length != CODE_LENGTH) {
            _state.update { it.copy(errorRes = R.string.sign_in_error_code_length) }
            return
        }
        _state.update { it.copy(busy = true, errorRes = null, infoRes = null) }
        viewModelScope.launch {
            // On success the session status changes and the app moves on by itself.
            runCatching { repo.verifyCode(s.email, s.code) }
                .onSuccess { _state.update { it.copy(busy = false) } }
                .onFailure { e -> _state.update { it.copy(busy = false, errorRes = e.toMessageRes(R.string.sign_in_error_code)) } }
        }
    }

    fun changeEmail() = _state.update { SignInUiState(email = it.email) }

    companion object {
        const val CODE_LENGTH = 6
        private val EMAIL = Regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$")
    }
}

@Composable
fun SignInScreen(container: AppContainer) {
    val vm = keyedViewModel { SignInViewModel(container.repository) }
    val state by vm.state.collectAsStateWithLifecycle()

    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding()
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 28.dp, vertical = 40.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Spacer(Modifier.height(24.dp))
            Text(
                stringResource(R.string.app_name),
                style = MaterialTheme.typography.headlineLarge.copy(fontSize = 40.sp),
                color = MaterialTheme.colorScheme.primary,
            )
            Text(
                stringResource(R.string.sign_in_tagline),
                style = MaterialTheme.typography.bodyLarge,
                textAlign = TextAlign.Center,
            )
            Spacer(Modifier.height(8.dp))

            if (!state.codeSent) {
                OutlinedTextField(
                    value = state.email,
                    onValueChange = vm::onEmailChange,
                    label = { Text(stringResource(R.string.sign_in_email_label)) },
                    singleLine = true,
                    enabled = !state.busy,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email, imeAction = ImeAction.Send),
                    keyboardActions = KeyboardActions(onSend = { vm.sendCode() }),
                    modifier = Modifier.fillMaxWidth(),
                )
                ErrorText(state.errorRes, Modifier.fillMaxWidth())
                Button(
                    onClick = vm::sendCode,
                    enabled = !state.busy && state.email.isNotBlank(),
                    modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp),
                ) {
                    if (state.busy) ButtonProgress() else Text(stringResource(R.string.sign_in_send_code))
                }
            } else {
                Text(
                    stringResource(R.string.sign_in_code_instructions, state.email),
                    style = MaterialTheme.typography.bodyLarge,
                    textAlign = TextAlign.Center,
                )
                OutlinedTextField(
                    value = state.code,
                    onValueChange = vm::onCodeChange,
                    label = { Text(stringResource(R.string.sign_in_code_label)) },
                    singleLine = true,
                    enabled = !state.busy,
                    textStyle = MaterialTheme.typography.headlineSmall.copy(letterSpacing = 6.sp, textAlign = TextAlign.Center),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword, imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(onDone = { vm.verify() }),
                    modifier = Modifier.fillMaxWidth(),
                )
                ErrorText(state.errorRes, Modifier.fillMaxWidth())
                Button(
                    onClick = vm::verify,
                    enabled = !state.busy && state.code.length == SignInViewModel.CODE_LENGTH,
                    modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp),
                ) {
                    if (state.busy) ButtonProgress() else Text(stringResource(R.string.sign_in_verify))
                }
                TextButton(onClick = vm::sendCode, enabled = !state.busy) {
                    Text(stringResource(R.string.sign_in_resend))
                }
                TextButton(onClick = vm::changeEmail, enabled = !state.busy) {
                    Text(stringResource(R.string.sign_in_change_email))
                }
            }
            state.infoRes?.let {
                Text(stringResource(it), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.secondary)
            }
        }
    }
}
