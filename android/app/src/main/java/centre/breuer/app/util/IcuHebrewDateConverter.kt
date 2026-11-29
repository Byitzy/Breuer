package centre.breuer.app.util

import android.icu.util.GregorianCalendar
import android.icu.util.HebrewCalendar
import android.icu.util.TimeZone
import java.time.LocalDate

/** Uses the platform's built-in `android.icu.util.HebrewCalendar`. */
object IcuHebrewDateConverter : HebrewDateConverter {
    override fun convert(date: LocalDate): HebrewDate {
        val utc = TimeZone.getTimeZone("UTC")
        val gregorian = GregorianCalendar(utc).apply {
            clear()
            set(date.year, date.monthValue - 1, date.dayOfMonth, 12, 0, 0)
        }
        val hebrew = HebrewCalendar(utc).apply { timeInMillis = gregorian.timeInMillis }
        return HebrewDate(
            year = hebrew.get(HebrewCalendar.EXTENDED_YEAR),
            month = hebrew.get(HebrewCalendar.MONTH),
            day = hebrew.get(HebrewCalendar.DAY_OF_MONTH),
        )
    }
}
