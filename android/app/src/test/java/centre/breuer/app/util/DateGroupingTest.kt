package centre.breuer.app.util

import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

class DateGroupingTest {

    private val newYork = ZoneId.of("America/New_York")

    private data class Ev(val title: String, val start: Instant)

    @Test fun groupsByLocalDayAscending() {
        val events = listOf(
            Ev("late", parseTimestamp("2026-12-06T03:30:00+00:00")), // 22:30 on Dec 5 in New York
            Ev("b", parseTimestamp("2026-12-07T15:00:00+00:00")),
            Ev("a", parseTimestamp("2026-12-05T14:00:00Z")),
            Ev("c", parseTimestamp("2026-12-07T13:00:00.123456+00:00")),
        )
        val grouped = groupByDay(events, newYork) { it.start }
        assertEquals(listOf(LocalDate.of(2026, 12, 5), LocalDate.of(2026, 12, 7)), grouped.map { it.first })
        assertEquals(listOf("a", "late"), grouped[0].second.map { it.title })
        assertEquals(listOf("c", "b"), grouped[1].second.map { it.title })
    }

    @Test fun startOfTodayUsesLocalMidnight() {
        val now = Instant.parse("2026-11-30T02:00:00Z") // 21:00 on Nov 29 in New York
        assertEquals(Instant.parse("2026-11-29T05:00:00Z"), startOfToday(newYork, now))
    }

    @Test fun parsesPostgresFormats() {
        val expected = Instant.parse("2026-11-29T22:39:00Z")
        assertEquals(expected, parseTimestamp("2026-11-29T22:39:00+00:00"))
        assertEquals(expected, parseTimestamp("2026-11-29 22:39:00+00"))
        assertEquals(expected, parseTimestamp("2026-11-29T22:39:00"))
        assertEquals(expected, parseTimestamp("2026-11-29T23:39:00+01:00"))
    }

    @Test fun relativeTimes() {
        val now = Instant.parse("2026-11-29T18:00:00Z")
        val utc = ZoneId.of("UTC")
        assertEquals(RelativeTime.JustNow, relativeTime(now.minusSeconds(20), now, utc))
        assertEquals(RelativeTime.MinutesAgo(5), relativeTime(now.minusSeconds(300), now, utc))
        assertEquals(RelativeTime.HoursAgo(3), relativeTime(now.minusSeconds(3 * 3600), now, utc))
        assertEquals(RelativeTime.Yesterday, relativeTime(Instant.parse("2026-11-28T23:00:00Z"), now, utc))
        assertEquals(RelativeTime.DaysAgo(3), relativeTime(Instant.parse("2026-11-26T10:00:00Z"), now, utc))
        assertEquals(
            RelativeTime.OnDate(LocalDate.of(2026, 11, 1)),
            relativeTime(Instant.parse("2026-11-01T10:00:00Z"), now, utc),
        )
    }
}
