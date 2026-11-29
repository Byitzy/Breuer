package centre.breuer.app.util

import centre.breuer.app.util.HebrewDateFormatter.Style
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

class HebrewDateFormatterTest {

    private fun latin(date: LocalDate) = HebrewDateFormatter.format(Icu4jHebrewDateConverter.convert(date), Style.LATIN)
    private fun hebrew(date: LocalDate) = HebrewDateFormatter.format(Icu4jHebrewDateConverter.convert(date), Style.HEBREW)

    @Test fun roshHashanah5787() {
        assertEquals(HebrewDate(5787, 0, 1), Icu4jHebrewDateConverter.convert(LocalDate.of(2026, 9, 12)))
        assertEquals("1 Tishri 5787", latin(LocalDate.of(2026, 9, 12)))
        assertEquals("א׳ תשרי תשפ״ז", hebrew(LocalDate.of(2026, 9, 12)))
    }

    @Test fun kislev25is5December2026() {
        assertEquals("25 Kislev 5787", latin(LocalDate.of(2026, 12, 5)))
        assertEquals("כ״ה כסלו תשפ״ז", hebrew(LocalDate.of(2026, 12, 5)))
        assertEquals("24 Kislev 5787", latin(LocalDate.of(2026, 12, 4)))
        assertEquals("26 Kislev 5787", latin(LocalDate.of(2026, 12, 6)))
    }

    @Test fun adarIIinLeapYear() {
        assertTrue(HebrewDateFormatter.isLeapYear(5784))
        assertEquals("14 Adar II 5784", latin(LocalDate.of(2024, 3, 24)))
        assertEquals("י״ד אדר ב׳ תשפ״ד", hebrew(LocalDate.of(2024, 3, 24)))
        // Purim Katan, 14 Adar I 5784.
        assertEquals("14 Adar I 5784", latin(LocalDate.of(2024, 2, 23)))
        assertEquals("י״ד אדר א׳ תשפ״ד", hebrew(LocalDate.of(2024, 2, 23)))
    }

    @Test fun plainAdarInNonLeapYear() {
        assertFalse(HebrewDateFormatter.isLeapYear(5785))
        // Purim 5785: 14 Adar = 14 March 2025.
        assertEquals("14 Adar 5785", latin(LocalDate.of(2025, 3, 14)))
        assertEquals("י״ד אדר תשפ״ה", hebrew(LocalDate.of(2025, 3, 14)))
    }

    @Test fun fifteenAndSixteenAvoidDivineName() {
        assertEquals("ט״ו", HebrewDateFormatter.hebrewNumeral(15))
        assertEquals("ט״ז", HebrewDateFormatter.hebrewNumeral(16))
        assertEquals("תשט״ו", HebrewDateFormatter.hebrewNumeral(715))
        assertEquals("תשט״ז", HebrewDateFormatter.hebrewNumeral(716))
        // Tu BiShvat 5786 = 2 February 2026.
        assertEquals("ט״ו שבט תשפ״ו", hebrew(LocalDate.of(2026, 2, 2)))
    }

    @Test fun numerals() {
        assertEquals("א׳", HebrewDateFormatter.hebrewNumeral(1))
        assertEquals("י׳", HebrewDateFormatter.hebrewNumeral(10))
        assertEquals("י״א", HebrewDateFormatter.hebrewNumeral(11))
        assertEquals("כ״ה", HebrewDateFormatter.hebrewNumeral(25))
        assertEquals("ל׳", HebrewDateFormatter.hebrewNumeral(30))
        assertEquals("תשפ״ז", HebrewDateFormatter.hebrewNumeral(787))
        assertEquals("ת״ש", HebrewDateFormatter.hebrewNumeral(700))
        assertEquals("תתק״ס", HebrewDateFormatter.hebrewNumeral(960))
    }

    @Test fun leapCycle() {
        val leapYearsInCycle = (5777..5795).filter(HebrewDateFormatter::isLeapYear)
        assertEquals(listOf(5779, 5782, 5784, 5787, 5790, 5793, 5795), leapYearsInCycle)
    }
}
