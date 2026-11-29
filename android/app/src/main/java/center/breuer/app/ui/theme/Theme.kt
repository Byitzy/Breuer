package center.breuer.app.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.sp

// Warm, high-contrast palette: terracotta, olive and cream.
private val Terracotta = Color(0xFF9A4526)
private val TerracottaLight = Color(0xFFFFB59A)
private val Olive = Color(0xFF5B6236)
private val OliveLight = Color(0xFFC4CC93)
private val Cream = Color(0xFFFFF8F2)
private val Sand = Color(0xFFF6E7DA)
private val Ink = Color(0xFF2B211C)

private val LightColors = lightColorScheme(
    primary = Terracotta,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFFFDBCF),
    onPrimaryContainer = Color(0xFF3A0B00),
    secondary = Olive,
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFE1E8B0),
    onSecondaryContainer = Color(0xFF1A1E00),
    background = Cream,
    onBackground = Ink,
    surface = Cream,
    onSurface = Ink,
    surfaceVariant = Sand,
    onSurfaceVariant = Color(0xFF53433C),
    surfaceContainer = Color(0xFFFBEDE3),
    surfaceContainerHigh = Color(0xFFF5E6DB),
    error = Color(0xFFB3261E),
)

private val DarkColors = darkColorScheme(
    primary = TerracottaLight,
    onPrimary = Color(0xFF5E1700),
    primaryContainer = Color(0xFF7C2E12),
    onPrimaryContainer = Color(0xFFFFDBCF),
    secondary = OliveLight,
    onSecondary = Color(0xFF2E3300),
    secondaryContainer = Color(0xFF444A21),
    onSecondaryContainer = Color(0xFFE1E8B0),
    background = Color(0xFF1C1512),
    onBackground = Color(0xFFF1DFD7),
    surface = Color(0xFF1C1512),
    onSurface = Color(0xFFF1DFD7),
    surfaceVariant = Color(0xFF53433C),
    onSurfaceVariant = Color(0xFFD8C2B9),
)

// Comfortable, slightly larger type for older readers.
private val BaseTypography = Typography()
private val BreuerTypography = Typography(
    headlineLarge = BaseTypography.headlineLarge.copy(fontSize = 34.sp, lineHeight = 42.sp),
    headlineMedium = BaseTypography.headlineMedium.copy(fontSize = 30.sp, lineHeight = 38.sp),
    headlineSmall = BaseTypography.headlineSmall.copy(fontSize = 26.sp, lineHeight = 34.sp),
    titleLarge = BaseTypography.titleLarge.copy(fontSize = 24.sp, lineHeight = 32.sp),
    titleMedium = BaseTypography.titleMedium.copy(fontSize = 19.sp, lineHeight = 26.sp),
    titleSmall = BaseTypography.titleSmall.copy(fontSize = 17.sp, lineHeight = 24.sp),
    bodyLarge = BaseTypography.bodyLarge.copy(fontSize = 18.sp, lineHeight = 27.sp),
    bodyMedium = BaseTypography.bodyMedium.copy(fontSize = 17.sp, lineHeight = 25.sp),
    bodySmall = BaseTypography.bodySmall.copy(fontSize = 15.sp, lineHeight = 21.sp),
    labelLarge = BaseTypography.labelLarge.copy(fontSize = 17.sp, lineHeight = 24.sp),
    labelMedium = BaseTypography.labelMedium.copy(fontSize = 15.sp, lineHeight = 20.sp),
    labelSmall = BaseTypography.labelSmall.copy(fontSize = 13.sp, lineHeight = 18.sp),
)

@Composable
fun BreuerTheme(darkTheme: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = if (darkTheme) DarkColors else LightColors,
        typography = BreuerTypography,
        content = content,
    )
}
