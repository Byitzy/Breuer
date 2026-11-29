package centre.breuer.app.util

import com.ibm.icu.util.GregorianCalendar
import com.ibm.icu.util.HebrewCalendar
import com.ibm.icu.util.TimeZone
import java.time.LocalDate

/**
 * JVM twin of [IcuHebrewDateConverter] (android.icu is a repackaged ICU4J and is not
 * available in local unit tests).
 */
object Icu4jHebrewDateConverter : HebrewDateConverter {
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
