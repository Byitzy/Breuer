package center.breuer.app.ui.devices

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.StringRes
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import center.breuer.app.R
import center.breuer.app.e2ee.DeviceStatus
import center.breuer.app.e2ee.E2eeManager
import center.breuer.app.e2ee.OwnDevice
import center.breuer.app.ui.ConfirmDialog
import center.breuer.app.ui.ErrorText
import center.breuer.app.ui.keyedViewModel
import center.breuer.app.ui.toMessageRes
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class DevicesUiState(
    val devices: List<OwnDevice> = emptyList(),
    val loading: Boolean = true,
    @StringRes val errorRes: Int? = null,
)

class DevicesViewModel(private val manager: E2eeManager) : ViewModel() {
    private val _state = MutableStateFlow(DevicesUiState())
    val state = _state.asStateFlow()

    init {
        load()
    }

    fun load() {
        viewModelScope.launch {
            runCatching { manager.ownDevices() }
                .onSuccess { list -> _state.update { it.copy(devices = list, loading = false) } }
                .onFailure { e -> _state.update { it.copy(loading = false, errorRes = e.toMessageRes()) } }
        }
    }

    fun remove(device: OwnDevice) {
        viewModelScope.launch {
            runCatching { manager.removeDevice(device.id) }
                .onSuccess { load() }
                .onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes(R.string.devices_error_remove)) } }
        }
    }
}

@StringRes
private fun platformName(platform: String): Int = when (platform) {
    "ios" -> R.string.devices_platform_ios
    "web" -> R.string.devices_platform_web
    else -> R.string.devices_platform_android
}

/** Settings: the person's devices; remove one; add a new one by scanning its QR code. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DevicesScreen(manager: E2eeManager, onBack: () -> Unit, onAddDevice: () -> Unit) {
    val status by manager.status.collectAsStateWithLifecycle()
    val vm = keyedViewModel("devices-${manager.userId}") { DevicesViewModel(manager) }
    val state by vm.state.collectAsStateWithLifecycle()
    var pendingRemove by remember { mutableStateOf<OwnDevice?>(null) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.devices_title)) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.action_back))
                    }
                },
            )
        },
    ) { padding ->
        if (status != DeviceStatus.TRUSTED) {
            Text(
                stringResource(R.string.devices_not_ready),
                style = MaterialTheme.typography.bodyLarge,
                modifier = Modifier.padding(padding).padding(20.dp),
            )
            return@Scaffold
        }
        LazyColumn(
            Modifier.fillMaxSize().padding(padding),
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item(key = "add") {
                Button(onClick = onAddDevice, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                    Icon(Icons.Filled.Add, contentDescription = null, modifier = Modifier.size(20.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(stringResource(R.string.devices_add))
                }
            }
            if (state.loading) {
                item(key = "loading") {
                    Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                }
            }
            items(state.devices, key = { it.id }) { device ->
                DeviceRow(device, onRemove = { pendingRemove = device })
            }
            item(key = "error") { ErrorText(state.errorRes) }
        }
    }

    pendingRemove?.let { device ->
        ConfirmDialog(
            title = stringResource(R.string.devices_remove_title),
            text = stringResource(R.string.devices_remove_body, device.label ?: stringResource(platformName(device.platform))),
            confirmLabel = stringResource(R.string.devices_remove),
            onConfirm = { vm.remove(device) },
            onDismiss = { pendingRemove = null },
        )
    }
}

@Composable
private fun DeviceRow(device: OwnDevice, onRemove: () -> Unit) {
    Card(Modifier.fillMaxWidth()) {
        Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(device.label ?: stringResource(platformName(device.platform)), style = MaterialTheme.typography.titleMedium)
                val parts = buildList {
                    add(stringResource(platformName(device.platform)))
                    if (device.isThisDevice) add(stringResource(R.string.devices_this))
                    add(stringResource(if (device.trusted) R.string.devices_trusted else R.string.devices_untrusted))
                }
                Text(
                    parts.joinToString(" · "),
                    style = MaterialTheme.typography.bodyMedium,
                    color = if (device.trusted) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.error,
                )
            }
            if (!device.isThisDevice) {
                TextButton(onClick = onRemove) {
                    Text(stringResource(R.string.devices_remove), color = MaterialTheme.colorScheme.error)
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Approving a new device (existing device side)
// ---------------------------------------------------------------------------

sealed interface ApproveStep {
    data object Scanning : ApproveStep

    class Compare(val requestId: String, val code: String) : ApproveStep

    data object Done : ApproveStep

    data object Rejected : ApproveStep
}

data class ApproveUiState(
    val step: ApproveStep = ApproveStep.Scanning,
    val working: Boolean = false,
    @StringRes val errorRes: Int? = null,
)

class ApproveViewModel(private val manager: E2eeManager) : ViewModel() {
    private val _state = MutableStateFlow(ApproveUiState())
    val state = _state.asStateFlow()

    fun onScanned(text: String) {
        if (_state.value.working || _state.value.step !is ApproveStep.Scanning) return
        _state.update { it.copy(working = true, errorRes = null) }
        viewModelScope.launch {
            runCatching { manager.approveLink(text) }
                .onSuccess { a -> _state.update { it.copy(working = false, step = ApproveStep.Compare(a.requestId, a.code)) } }
                .onFailure { e ->
                    val msg = if (e is IllegalArgumentException || e is NoSuchElementException) R.string.approve_error_code else e.toMessageRes()
                    _state.update { it.copy(working = false, errorRes = msg, step = ApproveStep.Scanning) }
                }
        }
    }

    /** The scanner reports one code per session; this starts a new one after an error. */
    fun scanAgain() = _state.update { it.copy(step = ApproveStep.Scanning, errorRes = null) }

    fun match() {
        _state.update { it.copy(step = ApproveStep.Done) }
        manager.nudgeReconcile()
    }

    fun differ() {
        val step = _state.value.step as? ApproveStep.Compare ?: return
        _state.update { it.copy(step = ApproveStep.Rejected) }
        viewModelScope.launch { runCatching { manager.rejectLink(step.requestId) } }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ApproveDeviceScreen(manager: E2eeManager, onBack: () -> Unit) {
    val vm = keyedViewModel("approve-${manager.userId}") { ApproveViewModel(manager) }
    val state by vm.state.collectAsStateWithLifecycle()
    val context = LocalContext.current
    var hasCamera by remember {
        mutableStateOf(ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { hasCamera = it }
    var scannerKey by remember { mutableIntStateOf(0) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.approve_title)) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.action_back))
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
                ApproveStep.Scanning -> {
                    Text(stringResource(R.string.approve_body), style = MaterialTheme.typography.bodyLarge)
                    if (!hasCamera) {
                        Text(stringResource(R.string.approve_camera_needed), style = MaterialTheme.typography.bodyLarge)
                        Button(
                            onClick = { permission.launch(Manifest.permission.CAMERA) },
                            modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
                        ) { Text(stringResource(R.string.approve_camera_allow)) }
                    } else if (state.working) {
                        Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                    } else {
                        androidx.compose.runtime.key(scannerKey) {
                            QrScanner(
                                onScanned = vm::onScanned,
                                modifier = Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(16.dp)),
                            )
                        }
                        if (state.errorRes != null) {
                            ErrorText(state.errorRes)
                            TextButton(onClick = {
                                vm.scanAgain()
                                scannerKey++
                            }) { Text(stringResource(R.string.action_try_again)) }
                        }
                    }
                }
                is ApproveStep.Compare -> CompareCodes(step.code, state.working, vm::match, vm::differ)
                ApproveStep.Done -> {
                    Text(stringResource(R.string.approve_done), style = MaterialTheme.typography.bodyLarge)
                    Button(onClick = onBack, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                        Text(stringResource(R.string.action_done))
                    }
                }
                ApproveStep.Rejected -> {
                    Text(stringResource(R.string.approve_rejected), style = MaterialTheme.typography.bodyLarge)
                    Button(onClick = onBack, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                        Text(stringResource(R.string.action_ok))
                    }
                }
            }
        }
    }
}
