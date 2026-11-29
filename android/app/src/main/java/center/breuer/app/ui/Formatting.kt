package center.breuer.app.ui

import android.content.Context
import android.text.format.DateFormat
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import center.breuer.app.R
import center.breuer.app.data.Role
import center.breuer.app.util.HebrewDateFormatter
import center.breuer.app.util.IcuHebrewDateConverter
import center.breuer.app.util.RelativeTime
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** The locale the UI is currently rendered in (follows the per-app language). */
@Composable
@ReadOnlyComposable
fun appLocale(): Locale = LocalConfiguration.current.locales[0]

/** Java historically maps "yi" to "ji"; accept both. */
fun Locale.isYiddish(): Boolean = language == "yi" || language == "ji"

private fun bestPattern(locale: Locale, skeleton: String): DateTimeFormatter =
    DateTimeFormatter.ofPattern(DateFormat.getBestDateTimePattern(locale, skeleton), locale)

fun gregorianDayHeader(date: LocalDate, locale: Locale, today: LocalDate = LocalDate.now()): String {
    val skeleton = if (date.year == today.year) "EEEEMMMMd" else "EEEEMMMMdy"
    return bestPattern(locale, skeleton).format(date)
}

fun hebrewDate(date: LocalDate, locale: Locale): String {
    val style = if (locale.isYiddish()) HebrewDateFormatter.Style.HEBREW else HebrewDateFormatter.Style.LATIN
    return HebrewDateFormatter.format(IcuHebrewDateConverter.convert(date), style)
}

fun mediumDate(date: LocalDate, locale: Locale): String = bestPattern(locale, "MMMdy").format(date)

fun shortDate(date: LocalDate, locale: Locale): String = bestPattern(locale, "MMMd").format(date)

fun time(context: Context, instant: Instant, locale: Locale, zone: ZoneId = ZoneId.systemDefault()): String {
    val skeleton = if (DateFormat.is24HourFormat(context)) "Hm" else "hm"
    return bestPattern(locale, skeleton).format(instant.atZone(zone))
}

fun dateTime(context: Context, instant: Instant, locale: Locale, zone: ZoneId = ZoneId.systemDefault()): String {
    val skeleton = if (DateFormat.is24HourFormat(context)) "MMMdyHm" else "MMMdyhm"
    return bestPattern(locale, skeleton).format(instant.atZone(zone))
}

@Composable
fun relativeTimeText(value: RelativeTime): String = when (value) {
    RelativeTime.JustNow -> stringResource(R.string.time_just_now)
    is RelativeTime.MinutesAgo -> pluralStringResource(R.plurals.time_minutes_ago, value.minutes, value.minutes)
    is RelativeTime.HoursAgo -> pluralStringResource(R.plurals.time_hours_ago, value.hours, value.hours)
    RelativeTime.Yesterday -> stringResource(R.string.time_yesterday)
    is RelativeTime.DaysAgo -> pluralStringResource(R.plurals.time_days_ago, value.days, value.days)
    is RelativeTime.OnDate -> mediumDate(value.date, appLocale())
}

@Composable
fun roleLabel(role: Role): String = stringResource(
    when (role) {
        Role.ADMIN -> R.string.role_admin
        Role.ADULT -> R.string.role_adult
        Role.CHILD -> R.string.role_child
    },
)

