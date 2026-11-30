package center.breuer.app.ui

import androidx.annotation.StringRes
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import center.breuer.app.AppContainer
import center.breuer.app.data.Family
import center.breuer.app.data.Membership
import center.breuer.app.data.Profile
import center.breuer.app.data.Role
import center.breuer.app.data.SupabaseConfig
import io.github.jan.supabase.auth.status.SessionStatus
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

enum class Phase { LOADING, NOT_CONFIGURED, SIGNED_OUT, NEEDS_FAMILY, READY, LOAD_FAILED }

data class AppUiState(
    val phase: Phase = Phase.LOADING,
    val userId: String? = null,
    val profile: Profile? = null,
    val memberships: List<Membership> = emptyList(),
    val selectedFamilyId: String? = null,
    @StringRes val errorRes: Int? = null,
) {
    val current: Membership? get() = memberships.firstOrNull { it.familyId == selectedFamilyId }
    val currentFamily: Family? get() = current?.families
    val currentRole: Role? get() = current?.role
}

/**
 * App-wide state: the signed-in user, their families and the selected family.
 * Shared by all screens (scoped to the activity).
 */
class AppViewModel(private val container: AppContainer) : ViewModel() {

    private val repo get() = container.repository
    private val _state = MutableStateFlow(AppUiState())
    val state: StateFlow<AppUiState> = _state.asStateFlow()

    init {
        if (!SupabaseConfig.isConfigured) {
            _state.value = AppUiState(phase = Phase.NOT_CONFIGURED)
        } else {
            viewModelScope.launch {
                repo.sessionStatus.collect { status ->
                    when (status) {
                        is SessionStatus.Authenticated -> {
                            val uid = status.session.user?.id ?: repo.currentUserId()
                            if (uid != _state.value.userId || _state.value.phase !in setOf(Phase.READY, Phase.NEEDS_FAMILY)) {
                                refresh()
                            }
                        }
                        is SessionStatus.NotAuthenticated -> {
                            container.stopE2ee()
                            _state.value = AppUiState(phase = Phase.SIGNED_OUT)
                        }
                        is SessionStatus.Initializing -> _state.update { it.copy(phase = Phase.LOADING) }
                        is SessionStatus.RefreshFailure -> {
                            // Offline or server unreachable: keep what we have, otherwise offer a retry.
                            if (_state.value.phase == Phase.LOADING) {
                                _state.update { it.copy(phase = Phase.LOAD_FAILED) }
                            }
                        }
                    }
                }
            }
        }
    }

    /** Reloads profile and memberships and picks the selected family. */
    fun refresh(preferFamilyId: String? = null) {
        viewModelScope.launch {
            val uid = repo.currentUserId() ?: run {
                _state.value = AppUiState(phase = Phase.SIGNED_OUT)
                return@launch
            }
            if (_state.value.userId != uid) _state.value = AppUiState(phase = Phase.LOADING, userId = uid)
            runCatching {
                // Registers this phone as a device (or loads it) as soon as someone is signed in.
                container.e2ee(uid)
                val profile = repo.myProfile()
                val memberships = repo.myMemberships().filter { it.families != null }
                val stored = preferFamilyId ?: container.preferences.currentSelectedFamilyId()
                val selected = memberships.firstOrNull { it.familyId == stored }?.familyId
                    ?: memberships.firstOrNull()?.familyId
                if (selected != stored) container.preferences.setSelectedFamilyId(selected)
                _state.update {
                    it.copy(
                        phase = if (memberships.isEmpty()) Phase.NEEDS_FAMILY else Phase.READY,
                        userId = uid,
                        profile = profile,
                        memberships = memberships,
                        selectedFamilyId = selected,
                        errorRes = null,
                    )
                }
            }.onFailure { e ->
                _state.update { it.copy(phase = Phase.LOAD_FAILED, errorRes = e.toMessageRes()) }
            }
        }
    }

    fun selectFamily(familyId: String) {
        if (_state.value.memberships.none { it.familyId == familyId }) return
        _state.update { it.copy(selectedFamilyId = familyId) }
        viewModelScope.launch { container.preferences.setSelectedFamilyId(familyId) }
    }

    /** Called after creating or joining a family. */
    fun onFamilyJoined(familyId: String) {
        viewModelScope.launch {
            container.preferences.setSelectedFamilyId(familyId)
            refresh(preferFamilyId = familyId)
        }
    }

    fun onProfileChanged(displayName: String) {
        _state.update { s -> s.copy(profile = s.profile?.copy(displayName = displayName)) }
    }

    fun signOut() {
        viewModelScope.launch {
            container.stopE2ee()
            runCatching { repo.signOut() }
            container.preferences.setSelectedFamilyId(null)
            _state.value = AppUiState(phase = Phase.SIGNED_OUT)
        }
    }

    /** Removes the current user from [familyId]; [onDone] receives an error message or null. */
    fun leaveFamily(familyId: String, onDone: (Int?) -> Unit) {
        viewModelScope.launch {
            runCatching { repo.leaveFamily(familyId) }
                .onSuccess {
                    container.preferences.setSelectedFamilyId(null)
                    refresh()
                    onDone(null)
                }
                .onFailure { onDone(it.toMessageRes()) }
        }
    }
}
