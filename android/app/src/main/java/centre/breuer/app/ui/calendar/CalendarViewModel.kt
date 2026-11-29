package centre.breuer.app.ui.calendar

import androidx.annotation.StringRes
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import centre.breuer.app.R
import centre.breuer.app.data.Event
import centre.breuer.app.data.NewEvent
import centre.breuer.app.data.Repository
import centre.breuer.app.ui.main.FamilyContext
import centre.breuer.app.ui.toMessageRes
import centre.breuer.app.util.groupByDay
import centre.breuer.app.util.parseTimestamp
import centre.breuer.app.util.startOfToday
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId

data class CalendarUiState(
    val days: List<Pair<LocalDate, List<Event>>> = emptyList(),
    val loading: Boolean = true,
    val refreshing: Boolean = false,
    val saving: Boolean = false,
    @StringRes val errorRes: Int? = null,
)

/** What the "New event" form produces. */
data class EventDraft(
    val title: String,
    val allDay: Boolean,
    val startDate: LocalDate,
    val startTime: LocalTime,
    val hasEnd: Boolean,
    val endDate: LocalDate,
    val endTime: LocalTime,
    val location: String,
    val description: String,
)

class CalendarViewModel(private val repo: Repository, val ctx: FamilyContext) : ViewModel() {

    private val zone: ZoneId get() = ZoneId.systemDefault()
    private val _state = MutableStateFlow(CalendarUiState())
    val state = _state.asStateFlow()

    val canCreate get() = !ctx.isChild

    fun canDelete(event: Event) = event.createdBy == ctx.userId || ctx.isAdmin

    init {
        load(initial = true)
    }

    fun load(initial: Boolean = false) {
        _state.update { it.copy(refreshing = !initial, errorRes = null) }
        viewModelScope.launch {
            runCatching { repo.upcomingEvents(ctx.familyId, startOfToday(zone)) }
                .onSuccess { events ->
                    _state.update {
                        it.copy(
                            days = groupByDay(events, zone) { e -> parseTimestamp(e.startsAt) },
                            loading = false,
                            refreshing = false,
                        )
                    }
                }
                .onFailure { e -> _state.update { it.copy(loading = false, refreshing = false, errorRes = e.toMessageRes()) } }
        }
    }

    /** Validates and saves; returns an error message resource or null when saving started. */
    @StringRes
    fun create(draft: EventDraft, onSaved: () -> Unit): Int? {
        if (draft.title.isBlank()) return R.string.event_error_title
        val start = if (draft.allDay) {
            draft.startDate.atStartOfDay(zone)
        } else {
            draft.startDate.atTime(draft.startTime).atZone(zone)
        }
        val end = when {
            !draft.hasEnd -> null
            draft.allDay -> draft.endDate.atStartOfDay(zone)
            else -> draft.endDate.atTime(draft.endTime).atZone(zone)
        }
        if (end != null && end.isBefore(start)) return R.string.event_error_end
        val event = NewEvent(
            familyId = ctx.familyId,
            title = draft.title.trim().take(200),
            description = draft.description.trim(),
            location = draft.location.trim(),
            startsAt = start.toInstant().toString(),
            endsAt = end?.toInstant()?.toString(),
            allDay = draft.allDay,
            createdBy = ctx.userId,
        )
        _state.update { it.copy(saving = true, errorRes = null) }
        viewModelScope.launch {
            runCatching { repo.createEvent(event) }
                .onSuccess {
                    _state.update { it.copy(saving = false) }
                    onSaved()
                    load()
                }
                .onFailure { e -> _state.update { it.copy(saving = false, errorRes = e.toMessageRes(R.string.event_error_save)) } }
        }
        return null
    }

    fun delete(event: Event) {
        viewModelScope.launch {
            runCatching { repo.deleteEvent(event.id) }
                .onSuccess { load() }
                .onFailure { e -> _state.update { it.copy(errorRes = e.toMessageRes(R.string.event_error_delete)) } }
        }
    }

    fun dismissError() = _state.update { it.copy(errorRes = null) }
}
