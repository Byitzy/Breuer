package center.breuer.app.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.toRoute
import center.breuer.app.AppContainer
import center.breuer.app.R
import center.breuer.app.ui.chats.ChatScreen
import center.breuer.app.ui.devices.ApproveDeviceScreen
import center.breuer.app.ui.events.EventScreen
import center.breuer.app.ui.terms.TermsScreen
import center.breuer.app.ui.devices.DeviceSetupScreen
import center.breuer.app.ui.devices.DevicesScreen
import center.breuer.app.ui.main.MainScreen
import center.breuer.app.ui.onboarding.OnboardingScreen
import center.breuer.app.ui.signin.SignInScreen
import kotlinx.serialization.Serializable

@Serializable data object LoadingRoute
@Serializable data object NotConfiguredRoute
@Serializable data object LoadFailedRoute
@Serializable data object SignInRoute
@Serializable data class OnboardingRoute(val addFamily: Boolean = false)
@Serializable data object MainRoute
@Serializable data object DeviceSetupRoute
@Serializable data object DevicesRoute
@Serializable data object ApproveDeviceRoute
@Serializable data class ChatRoute(val groupId: String, val chatId: String)
@Serializable data class EventRoute(val eventId: String)
@Serializable data class TermsRoute(val familyId: String, val familyName: String)

@Composable
fun BreuerRoot(container: AppContainer) {
    val appViewModel = keyedViewModel { AppViewModel(container) }
    val state by appViewModel.state.collectAsStateWithLifecycle()
    val nav = rememberNavController()

    // The app phase decides the root destination; each change resets the back stack.
    LaunchedEffect(state.phase) {
        val target: Any = when (state.phase) {
            Phase.LOADING -> LoadingRoute
            Phase.NOT_CONFIGURED -> NotConfiguredRoute
            Phase.LOAD_FAILED -> LoadFailedRoute
            Phase.SIGNED_OUT -> SignInRoute
            Phase.NEEDS_FAMILY -> OnboardingRoute(addFamily = false)
            Phase.READY -> MainRoute
        }
        nav.resetTo(target)
    }

    NavHost(navController = nav, startDestination = LoadingRoute) {
        composable<LoadingRoute> { LoadingBox() }
        composable<NotConfiguredRoute> {
            MessageScreen(
                title = stringResource(R.string.not_configured_title),
                body = stringResource(R.string.not_configured_body),
            )
        }
        composable<LoadFailedRoute> {
            MessageScreen(
                title = stringResource(R.string.load_failed_title),
                body = stringResource(state.errorRes ?: R.string.error_network),
                actionLabel = stringResource(R.string.action_try_again),
                onAction = { appViewModel.refresh() },
            )
        }
        composable<SignInRoute> { SignInScreen(container) }
        composable<OnboardingRoute> { entry ->
            val route = entry.toRoute<OnboardingRoute>()
            OnboardingScreen(
                container = container,
                initialName = state.profile?.displayName.orEmpty(),
                canGoBack = route.addFamily,
                onBack = { nav.popBackStack() },
                onNameSaved = appViewModel::onProfileChanged,
                onFamilyJoined = { familyId ->
                    if (route.addFamily) nav.popBackStack()
                    appViewModel.onFamilyJoined(familyId)
                },
                onSignOut = appViewModel::signOut,
            )
        }
        composable<MainRoute> {
            MainScreen(
                container = container,
                appViewModel = appViewModel,
                onAddFamily = { nav.navigate(OnboardingRoute(addFamily = true)) },
                onOpenDeviceSetup = { nav.navigate(DeviceSetupRoute) { launchSingleTop = true } },
                onOpenDevices = { nav.navigate(DevicesRoute) { launchSingleTop = true } },
                onOpenChat = { groupId, chatId -> nav.navigate(ChatRoute(groupId, chatId)) { launchSingleTop = true } },
                onOpenEvent = { eventId -> nav.navigate(EventRoute(eventId)) { launchSingleTop = true } },
                onOpenTerms = { familyId, name -> nav.navigate(TermsRoute(familyId, name)) { launchSingleTop = true } },
            )
        }
        composable<ChatRoute> { entry ->
            val route = entry.toRoute<ChatRoute>()
            val uid = state.userId
            if (uid == null) {
                LoadingBox()
            } else {
                ChatScreen(container, uid, state.memberships, route.groupId, route.chatId, onBack = { nav.popBackStack() })
            }
        }
        composable<EventRoute> { entry ->
            val route = entry.toRoute<EventRoute>()
            val uid = state.userId
            if (uid == null) {
                LoadingBox()
            } else {
                EventScreen(container, uid, state.memberships, route.eventId, onBack = { nav.popBackStack() })
            }
        }
        composable<TermsRoute> { entry ->
            val route = entry.toRoute<TermsRoute>()
            val uid = state.userId
            if (uid == null) {
                LoadingBox()
            } else {
                TermsScreen(container, uid, route.familyId, route.familyName, onBack = { nav.popBackStack() })
            }
        }
        composable<DeviceSetupRoute> {
            val uid = state.userId
            if (uid == null) LoadingBox() else DeviceSetupScreen(container.e2ee(uid), onDone = { nav.popBackStack() })
        }
        composable<DevicesRoute> {
            val uid = state.userId
            if (uid == null) {
                LoadingBox()
            } else {
                DevicesScreen(
                    manager = container.e2ee(uid),
                    onBack = { nav.popBackStack() },
                    onAddDevice = { nav.navigate(ApproveDeviceRoute) { launchSingleTop = true } },
                )
            }
        }
        composable<ApproveDeviceRoute> {
            val uid = state.userId
            if (uid == null) LoadingBox() else ApproveDeviceScreen(container.e2ee(uid), onBack = { nav.popBackStack() })
        }
    }
}

private fun NavHostController.resetTo(route: Any) {
    navigate(route) {
        popUpTo(graph.id) { inclusive = true }
        launchSingleTop = true
    }
}
