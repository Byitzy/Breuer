package center.breuer.app.ui.calendar

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material3.Card
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import center.breuer.app.AppContainer
import center.breuer.app.R
import center.breuer.app.data.Event
import center.breuer.app.ui.ConfirmDialog
import center.breuer.app.ui.LoadingBox
import center.breuer.app.ui.appLocale
import center.breuer.app.ui.dateTime
import center.breuer.app.ui.gregorianDayHeader
import center.breuer.app.ui.hebrewDate
import center.breuer.app.ui.keyedViewModel
import center.breuer.app.ui.main.FamilyContext
import center.breuer.app.ui.shortDate
import center.breuer.app.ui.time
import center.breuer.app.util.parseTimestamp
import java.time.LocalDate
import java.time.ZoneId

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CalendarTab(container: AppContainer, ctx: FamilyContext) {
    val vm = keyedViewModel("calendar-${ctx.familyId}-${ctx.userId}-${ctx.role}") {
        CalendarViewModel(container.repository, ctx)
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
    var showNewEvent by rememberSaveable { mutableStateOf(false) }
    var pendingDelete by remember { mutableStateOf<Event?>(null) }
    val locale = appLocale()

    Box(Modifier.fillMaxSize()) {
        if (state.loading) {
            LoadingBox()
        } else {
            PullToRefreshBox(isRefreshing = state.refreshing, onRefresh = { vm.load() }, modifier = Modifier.fillMaxSize()) {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 16.dp, bottom = 96.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    if (state.days.isEmpty()) {
                        item(key = "empty") {
                            Text(
                                stringResource(R.string.calendar_empty),
                                style = MaterialTheme.typography.bodyLarge,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(vertical = 32.dp, horizontal = 8.dp),
                            )
                        }
                    }
                    state.days.forEach { (day, events) ->
                        item(key = "day-$day") {
                            Text(
                                stringResource(R.string.calendar_day_header, gregorianDayHeader(day, locale), hebrewDate(day, locale)),
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.padding(top = 12.dp, bottom = 2.dp),
                            )
                        }
                        items(events, key = { it.id }) { event ->
                            EventCard(
                                event = event,
                                day = day,
                                canDelete = vm.canDelete(event),
                                onDelete = { pendingDelete = event },
                            )
                        }
                    }
                }
            }
        }
        if (vm.canCreate) {
            ExtendedFloatingActionButton(
                onClick = { showNewEvent = true },
                icon = { Icon(Icons.Filled.Add, contentDescription = null) },
                text = { Text(stringResource(R.string.calendar_new_event)) },
                modifier = Modifier.align(Alignment.BottomEnd).padding(16.dp),
            )
        }
        SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter))
    }

    if (showNewEvent && vm.canCreate) {
        NewEventDialog(
            saving = state.saving,
            onDismiss = { showNewEvent = false },
            onSave = { draft -> vm.create(draft) { showNewEvent = false } },
        )
    }
    pendingDelete?.let { event ->
        ConfirmDialog(
            title = stringResource(R.string.event_delete_title),
            text = stringResource(R.string.event_delete_body, event.title),
            confirmLabel = stringResource(R.string.action_delete),
            onConfirm = { vm.delete(event) },
            onDismiss = { pendingDelete = null },
        )
    }
}

@Composable
private fun EventCard(event: Event, day: LocalDate, canDelete: Boolean, onDelete: () -> Unit) {
    val context = LocalContext.current
    val locale = appLocale()
    val zone = ZoneId.systemDefault()
    val start = remember(event.startsAt) { parseTimestamp(event.startsAt) }
    val end = remember(event.endsAt) { event.endsAt?.let(::parseTimestamp) }
    val endDay = end?.atZone(zone)?.toLocalDate()

    val whenText = when {
        event.allDay && endDay != null && endDay.isAfter(day) ->
            stringResource(R.string.event_all_day_until, shortDate(endDay, locale))
        event.allDay -> stringResource(R.string.event_all_day)
        end == null -> time(context, start, locale)
        endDay != null && endDay.isAfter(day) ->
            stringResource(R.string.event_time_range, time(context, start, locale), dateTime(context, end, locale))
        else -> stringResource(R.string.event_time_range, time(context, start, locale), time(context, end, locale))
    }

    Card(Modifier.fillMaxWidth()) {
        Row(Modifier.padding(16.dp), verticalAlignment = Alignment.Top) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(whenText, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.secondary)
                Text(event.title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                if (event.location.isNotBlank()) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Icon(
                            Icons.Filled.LocationOn,
                            contentDescription = stringResource(R.string.event_location),
                            modifier = Modifier.size(18.dp),
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(event.location, style = MaterialTheme.typography.bodyMedium)
                    }
                }
                if (event.description.isNotBlank()) {
                    Text(
                        event.description,
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            if (canDelete) {
                IconButton(onClick = onDelete) {
                    Icon(Icons.Filled.Delete, contentDescription = stringResource(R.string.event_delete))
                }
            }
        }
    }
}
