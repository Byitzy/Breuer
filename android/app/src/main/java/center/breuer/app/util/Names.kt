package center.breuer.app.util

/**
 * "Breuer", "Breuer and Klein", "Breuer, Klein and Weiss": every name but
 * the last joined with commas, then [and] (the language's "and" pattern,
 * for example "%1$s and %2$s" or "%1$s און %2$s") with the last one.
 */
fun joinNames(names: List<String>, and: (first: String, last: String) -> String): String = when (names.size) {
    0 -> ""
    1 -> names[0]
    else -> and(names.dropLast(1).joinToString(", "), names.last())
}
