package centre.breuer.app

import android.app.Application
import centre.breuer.app.data.FamilyPreferences
import centre.breuer.app.data.Repository
import centre.breuer.app.data.SupabaseConfig

/** Simple manual dependency container, created once per process. */
class AppContainer(application: Application) {
    val appContext = application.applicationContext
    val repository: Repository by lazy { Repository(SupabaseConfig.createClient()) }
    val preferences = FamilyPreferences(appContext)
}

class BreuerApplication : Application() {
    lateinit var container: AppContainer
        private set

    override fun onCreate() {
        super.onCreate()
        container = AppContainer(this)
    }
}
