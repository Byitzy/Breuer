package center.breuer.app.ui.calendar

import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import android.text.format.DateFormat
import center.breuer.app.R
import center.breuer.app.ui.ButtonProgress
import center.breuer.app.ui.ErrorText
import center.breuer.app.ui.appLocale
import center.breuer.app.ui.mediumDate
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

private enum class Picker { START_DATE, START_TIME, END_DATE, END_TIME }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NewEventDialog(saving: Boolean, onDismiss: () -> Unit, onSave: (EventDraft) -> Int?) {
    val today = LocalDate.now()
    var title by rememberSaveable { mutableStateOf("") }
    var allDay by rememberSaveable { mutableStateOf(false) }
    var startDate by rememberSaveable { mutableStateOf(today) }
    var startTime by rememberSaveable { mutableStateOf(LocalTime.of(LocalTime.now().hour, 0).plusHours(1)) }
    var hasEnd by rememberSaveable { mutableStateOf(false) }
    var endDate by rememberSaveable { mutableStateOf(today) }
    var endTime by rememberSaveable { mutableStateOf(startTime.plusHours(1)) }
    var location by rememberSaveable { mutableStateOf("") }
    var description by rememberSaveable { mutableStateOf("") }
    var picker by rememberSaveable { mutableStateOf<Picker?>(null) }
    var errorRes by rememberSaveable { mutableStateOf<Int?>(null) }

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(stringResource(R.string.calendar_new_event)) },
                    navigationIcon = {
                        IconButton(onClick = onDismiss) {
                            Icon(Icons.Filled.Close, contentDescription = stringResource(R.string.action_cancel))
                        }
                    },
                    actions = {
                        TextButton(
                            enabled = !saving,
                            onClick = {
                                errorRes = onSave(
                                    EventDraft(title, allDay, startDate, startTime, hasEnd, endDate, endTime, location, description),
                                )
                            },
                        ) {
                            if (saving) ButtonProgress() else Text(stringResource(R.string.action_save), style = MaterialTheme.typography.titleMedium)
                        }
                    },
                )
            },
        ) { padding ->
            Column(
                Modifier
                    .fillMaxSize()
                    .padding(padding)
                    .imePadding()
                    .verticalScroll(rememberScrollState())
                    .padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                OutlinedTextField(
                    value = title,
                    onValueChange = { title = it.take(200); errorRes = null },
                    label = { Text(stringResource(R.string.event_title)) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                    modifier = Modifier.fillMaxWidth(),
                )
                LabeledSwitch(R.string.event_all_day, allDay) { allDay = it }

                Text(stringResource(R.string.event_starts), style = MaterialTheme.typography.titleSmall)
                DateTimeRow(startDate, startTime, allDay, { picker = Picker.START_DATE }, { picker = Picker.START_TIME })

                LabeledSwitch(R.string.event_add_end, hasEnd) {
                    hasEnd = it
                    if (it && endDate.isBefore(startDate)) endDate = startDate
                }
                if (hasEnd) {
                    Text(stringResource(R.string.event_ends), style = MaterialTheme.typography.titleSmall)
                    DateTimeRow(endDate, endTime, allDay, { picker = Picker.END_DATE }, { picker = Picker.END_TIME })
                }

                OutlinedTextField(
                    value = location,
                    onValueChange = { location = it },
                    label = { Text(stringResource(R.string.event_location)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = description,
                    onValueChange = { description = it },
                    label = { Text(stringResource(R.string.event_description)) },
                    minLines = 3,
                    modifier = Modifier.fillMaxWidth(),
                )
                ErrorText(errorRes)
            }
        }
    }

    when (picker) {
        Picker.START_DATE -> DatePick(startDate, { picker = null }) {
            startDate = it
            if (endDate.isBefore(it)) endDate = it
        }
        Picker.END_DATE -> DatePick(endDate, { picker = null }) { endDate = it }
        Picker.START_TIME -> TimePick(startTime, { picker = null }) { startTime = it }
        Picker.END_TIME -> TimePick(endTime, { picker = null }) { endTime = it }
        null -> Unit
    }
}

@Composable
internal fun LabeledSwitch(@StringRes label: Int, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(stringResource(label), style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = onChange)
    }
}

@Composable
internal fun DateTimeRow(date: LocalDate, time: LocalTime, allDay: Boolean, onDate: () -> Unit, onTime: () -> Unit) {
    val locale = appLocale()
    val context = LocalContext.current
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        OutlinedButton(onClick = onDate, modifier = Modifier.weight(1f).heightIn(min = 52.dp)) {
            Text(mediumDate(date, locale))
        }
        if (!allDay) {
            val skeleton = if (DateFormat.is24HourFormat(context)) "Hm" else "hm"
            val formatter = DateTimeFormatter.ofPattern(DateFormat.getBestDateTimePattern(locale, skeleton), locale)
            OutlinedButton(onClick = onTime, modifier = Modifier.weight(1f).heightIn(min = 52.dp)) {
                Text(formatter.format(time))
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DatePick(initial: LocalDate, onDismiss: () -> Unit, onPicked: (LocalDate) -> Unit) {
    // The Material date picker works in UTC milliseconds.
    val state = rememberDatePickerState(initialSelectedDateMillis = initial.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli())
    DatePickerDialog(
        onDismissRequest = onDismiss,
        confirmButton = {
            TextButton(onClick = {
                state.selectedDateMillis?.let { onPicked(Instant.ofEpochMilli(it).atZone(ZoneOffset.UTC).toLocalDate()) }
                onDismiss()
            }) { Text(stringResource(R.string.action_ok)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    ) {
        DatePicker(state = state)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun TimePick(initial: LocalTime, onDismiss: () -> Unit, onPicked: (LocalTime) -> Unit) {
    val context = LocalContext.current
    val state = rememberTimePickerState(initial.hour, initial.minute, DateFormat.is24HourFormat(context))
    AlertDialog(
        onDismissRequest = onDismiss,
        text = { TimePicker(state = state) },
        confirmButton = {
            TextButton(onClick = {
                onPicked(LocalTime.of(state.hour, state.minute))
                onDismiss()
            }) { Text(stringResource(R.string.action_ok)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}
