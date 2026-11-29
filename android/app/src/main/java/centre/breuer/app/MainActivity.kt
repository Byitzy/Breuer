package centre.breuer.app

import android.os.Bundle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.appcompat.app.AppCompatActivity
import centre.breuer.app.ui.BreuerRoot
import centre.breuer.app.ui.theme.BreuerTheme

/**
 * Single activity. Extends AppCompatActivity so the per-app language chosen with
 * AppCompatDelegate.setApplicationLocales also applies on Android 12 and older.
 */
class MainActivity : AppCompatActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val container = (application as BreuerApplication).container
        setContent {
            BreuerTheme {
                BreuerRoot(container)
            }
        }
    }
}
