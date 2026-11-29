package center.breuer.app.util

import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeParseException

/** Parses a Postgres `timestamptz` as returned by PostgREST or Realtime. */
fun parseTimestamp(value: String): Instant {
    val normalized = value.trim().replace(' ', 'T')
    return try {
        OffsetDateTime.parse(normalized).toInstant()
    } catch (_: DateTimeParseException) {
        try {
            Instant.parse(normalized)
        } catch (_: DateTimeParseException) {
            LocalDateTime.parse(normalized).toInstant(ZoneOffset.UTC)
        }
    }
}

/** Start of today in [zone], used as the lower bound for "upcoming" events. */
fun startOfToday(zone: ZoneId, now: Instant = Instant.now()): Instant =
    now.atZone(zone).toLocalDate().atStartOfDay(zone).toInstant()

/**
 * Groups items by the local day of their start instant, days ascending and items within a
 * day ascending by start.
 */
fun <T> groupByDay(items: List<T>, zone: ZoneId, startOf: (T) -> Instant): List<Pair<LocalDate, List<T>>> =
    items.sortedBy(startOf)
        .groupBy { startOf(it).atZone(zone).toLocalDate() }
        .toSortedMap()
        .map { (day, dayItems) -> day to dayItems }

/** A coarse relative time, turned into localized text by the UI. */
sealed interface RelativeTime {
    data object JustNow : RelativeTime
    data class MinutesAgo(val minutes: Int) : RelativeTime
    data class HoursAgo(val hours: Int) : RelativeTime
    data object Yesterday : RelativeTime
    data class DaysAgo(val days: Int) : RelativeTime
    data class OnDate(val date: LocalDate) : RelativeTime
}

fun relativeTime(then: Instant, now: Instant, zone: ZoneId): RelativeTime {
    val seconds = now.epochSecond - then.epochSecond
    val thenDay = then.atZone(zone).toLocalDate()
    val today = now.atZone(zone).toLocalDate()
    return when {
        seconds < 60 -> RelativeTime.JustNow
        seconds < 3_600 -> RelativeTime.MinutesAgo((seconds / 60).toInt())
        thenDay == today -> RelativeTime.HoursAgo((seconds / 3_600).toInt().coerceAtLeast(1))
        thenDay == today.minusDays(1) -> RelativeTime.Yesterday
        thenDay.isAfter(today.minusDays(7)) -> RelativeTime.DaysAgo((today.toEpochDay() - thenDay.toEpochDay()).toInt())
        else -> RelativeTime.OnDate(thenDay)
    }
}
