package center.breuer.app

import android.app.Application
import center.breuer.app.data.FamilyPreferences
import center.breuer.app.data.Repository
import center.breuer.app.data.SupabaseConfig
import center.breuer.app.e2ee.E2eeManager

/** Simple manual dependency container, created once per process. */
class AppContainer(application: Application) {
    val appContext = application.applicationContext
    val repository: Repository by lazy { Repository(SupabaseConfig.createClient()) }
    val preferences = FamilyPreferences(appContext)

    private var e2eeManager: E2eeManager? = null

    /** The encryption service of the signed-in person (one per user; replaced on account change). */
    @Synchronized
    fun e2ee(userId: String): E2eeManager {
        e2eeManager?.let { if (it.userId == userId) return it }
        e2eeManager?.stop()
        return E2eeManager(appContext, repository.client, userId).also {
            e2eeManager = it
            it.start()
        }
    }

    /** Sign-out: stop syncing. The device's encrypted state stays on the phone. */
    @Synchronized
    fun stopE2ee() {
        e2eeManager?.stop()
        e2eeManager = null
    }
}

class BreuerApplication : Application() {
    lateinit var container: AppContainer
        private set

    override fun onCreate() {
        super.onCreate()
        container = AppContainer(this)
    }
}
