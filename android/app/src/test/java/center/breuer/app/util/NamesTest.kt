package center.breuer.app.util

import org.junit.Assert.assertEquals
import org.junit.Test

class NamesTest {
    private val en = { first: String, last: String -> "$first and $last" }
    private val yi = { first: String, last: String -> "$first און $last" }

    @Test
    fun joinsFamilyNamesLikeTheWebApp() {
        assertEquals("", joinNames(emptyList(), en))
        assertEquals("Breuer", joinNames(listOf("Breuer"), en))
        assertEquals("Breuer and Klein", joinNames(listOf("Breuer", "Klein"), en))
        assertEquals("Breuer, Klein and Weiss", joinNames(listOf("Breuer", "Klein", "Weiss"), en))
        assertEquals("ברויער און קליין", joinNames(listOf("ברויער", "קליין"), yi))
    }
}
