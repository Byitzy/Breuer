package centre.breuer.app.util

import java.time.LocalDate

/**
 * A date in the Hebrew calendar.
 *
 * [month] uses the same numbering as ICU's `HebrewCalendar`:
 * 0 Tishri, 1 Heshvan, 2 Kislev, 3 Tevet, 4 Shevat, 5 Adar I (leap years only),
 * 6 Adar (Adar II in leap years), 7 Nisan, 8 Iyar, 9 Sivan, 10 Tamuz, 11 Av, 12 Elul.
 */
data class HebrewDate(val year: Int, val month: Int, val day: Int)

/** Converts a civil (Gregorian) date to a [HebrewDate]. */
fun interface HebrewDateConverter {
    fun convert(date: LocalDate): HebrewDate
}

/**
 * Pure formatting of Hebrew dates. No Android dependencies, so it is unit-tested on the JVM.
 *
 * - [Style.LATIN]: "25 Kislev 5787" (Adar I / Adar II in leap years).
 * - [Style.HEBREW]: "כ״ה כסלו תשפ״ז" (Hebrew numerals, year without the thousands).
 */
object HebrewDateFormatter {

    enum class Style { LATIN, HEBREW }

    const val TISHRI = 0
    const val ADAR_1 = 5
    const val ADAR = 6
    const val ELUL = 12

    private const val GERESH = '׳'
    private const val GERSHAYIM = '״'

    private val latinMonths = arrayOf(
        "Tishri", "Heshvan", "Kislev", "Tevet", "Shevat", "Adar I", "Adar",
        "Nisan", "Iyar", "Sivan", "Tamuz", "Av", "Elul",
    )

    private val hebrewMonths = arrayOf(
        "תשרי", "חשון", "כסלו", "טבת", "שבט", "אדר א׳", "אדר",
        "ניסן", "אייר", "סיון", "תמוז", "אב", "אלול",
    )

    /** A Hebrew year is a leap year (13 months, Adar I + Adar II) 7 times in a 19-year cycle. */
    fun isLeapYear(year: Int): Boolean = Math.floorMod(7 * year + 1, 19) < 7

    fun monthName(month: Int, year: Int, style: Style): String {
        require(month in TISHRI..ELUL) { "month out of range: $month" }
        val leap = isLeapYear(year)
        return when (style) {
            Style.LATIN -> if (month == ADAR && leap) "Adar II" else latinMonths[month]
            Style.HEBREW -> if (month == ADAR && leap) "אדר ב׳" else hebrewMonths[month]
        }
    }

    fun format(date: HebrewDate, style: Style): String = when (style) {
        Style.LATIN -> "${date.day} ${monthName(date.month, date.year, style)} ${date.year}"
        Style.HEBREW ->
            "${hebrewNumeral(date.day)} ${monthName(date.month, date.year, style)} ${hebrewNumeral(date.year % 1000)}"
    }

    /**
     * Writes 1..999 in Hebrew numerals (gematria) with a geresh after a single letter
     * and gershayim before the last letter otherwise. 15 and 16 are written ט״ו and ט״ז.
     */
    fun hebrewNumeral(number: Int): String {
        require(number in 1..999) { "number out of range: $number" }
        val letters = StringBuilder()
        var n = number
        while (n >= 400) { letters.append('ת'); n -= 400 }
        when {
            n >= 300 -> { letters.append('ש'); n -= 300 }
            n >= 200 -> { letters.append('ר'); n -= 200 }
            n >= 100 -> { letters.append('ק'); n -= 100 }
        }
        when (n) {
            15 -> { letters.append("טו"); n = 0 }
            16 -> { letters.append("טז"); n = 0 }
        }
        if (n >= 10) { letters.append(TENS[n / 10 - 1]); n %= 10 }
        if (n > 0) letters.append(UNITS[n - 1])
        return if (letters.length == 1) {
            "$letters$GERESH"
        } else {
            letters.insert(letters.length - 1, GERSHAYIM).toString()
        }
    }

    private const val UNITS = "אבגדהוזחט"
    private const val TENS = "יכלמנסעפצ"
}
