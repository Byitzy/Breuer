package center.breuer.app.data

import android.content.Context
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

private val Context.dataStore by preferencesDataStore(name = "breuer_prefs")

/** Remembers the currently selected family on this device. */
class FamilyPreferences(private val context: Context) {
    private val selectedFamilyKey = stringPreferencesKey("selected_family_id")

    val selectedFamilyId: Flow<String?> = context.dataStore.data.map { it[selectedFamilyKey] }

    suspend fun currentSelectedFamilyId(): String? = selectedFamilyId.first()

    suspend fun setSelectedFamilyId(id: String?) {
        context.dataStore.edit { prefs ->
            if (id == null) prefs.remove(selectedFamilyKey) else prefs[selectedFamilyKey] = id
        }
    }
}
