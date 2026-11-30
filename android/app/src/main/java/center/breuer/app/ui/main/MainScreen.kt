package center.breuer.app.ui.main

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.DateRange
import androidx.compose.material.icons.filled.Email
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Star
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.NavDestination.Companion.hasRoute
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import center.breuer.app.AppContainer
import center.breuer.app.R
import center.breuer.app.data.Role
import center.breuer.app.ui.AppViewModel
import center.breuer.app.ui.LoadingBox
import center.breuer.app.ui.calendar.CalendarTab
import center.breuer.app.ui.chats.ChatsTab
import center.breuer.app.ui.events.EventsTab
import center.breuer.app.ui.family.FamilyTab
import center.breuer.app.ui.feed.FeedTab
import kotlinx.serialization.Serializable

@Serializable data object FeedRoute
@Serializable data object CalendarRoute
@Serializable data object EventsRoute
@Serializable data object ChatsRoute
@Serializable data object FamilyRoute

private enum class Tab(val route: Any, val labelRes: Int, val icon: ImageVector) {
    FEED(FeedRoute, R.string.tab_feed, Icons.Filled.Home),
    CALENDAR(CalendarRoute, R.string.tab_calendar, Icons.Filled.DateRange),
    EVENTS(EventsRoute, R.string.tab_events, Icons.Filled.Star),
    CHATS(ChatsRoute, R.string.tab_chats, Icons.Filled.Email),
    FAMILY(FamilyRoute, R.string.tab_family, Icons.Filled.Person),
}

/** Everything a tab needs to know about the current family and user. */
data class FamilyContext(
    val familyId: String,
    val familyName: String,
    val userId: String,
    val role: Role,
) {
    val isAdmin get() = role == Role.ADMIN
    val isChild get() = role == Role.CHILD
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MainScreen(
    container: AppContainer,
    appViewModel: AppViewModel,
    onAddFamily: () -> Unit,
    onOpenDeviceSetup: () -> Unit,
    onOpenDevices: () -> Unit,
    onOpenChat: (groupId: String, chatId: String) -> Unit,
    onOpenEvent: (eventId: String) -> Unit,
    onOpenTerms: (familyId: String, familyName: String) -> Unit,
) {
    val state by appViewModel.state.collectAsStateWithLifecycle()
    val family = state.currentFamily
    val role = state.currentRole
    val userId = state.userId
    if (family == null || role == null || userId == null) {
        LoadingBox()
        return
    }
    val ctx = FamilyContext(family.id, family.name, userId, role)
    val tabNav = rememberNavController()
    val backStack by tabNav.currentBackStackEntryAsState()

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    FamilySwitcher(
                        currentName = family.name,
                        families = state.memberships.mapNotNull { m -> m.families?.let { it.id to it.name } },
                        currentId = family.id,
                        onSelect = appViewModel::selectFamily,
                        onAddFamily = onAddFamily,
                    )
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
            )
        },
        bottomBar = {
            NavigationBar {
                Tab.entries.forEach { tab ->
                    val selected = backStack?.destination?.hasRoute(tab.route::class) == true
                    NavigationBarItem(
                        selected = selected,
                        onClick = {
                            tabNav.navigate(tab.route) {
                                popUpTo(tabNav.graph.findStartDestination().id) { saveState = true }
                                launchSingleTop = true
                                restoreState = true
                            }
                        },
                        icon = { Icon(tab.icon, contentDescription = null) },
                        label = { Text(stringResource(tab.labelRes), style = MaterialTheme.typography.labelLarge) },
                    )
                }
            }
        },
    ) { padding ->
        NavHost(tabNav, startDestination = FeedRoute, modifier = Modifier.padding(padding)) {
            composable<FeedRoute> { FeedTab(container, ctx, onOpenSetup = onOpenDeviceSetup) }
            composable<CalendarRoute> { CalendarTab(container, ctx) }
            composable<EventsRoute> { EventsTab(container, ctx, state.memberships, onOpenEvent) }
            composable<ChatsRoute> { ChatsTab(container, userId, state.memberships, onOpenChat, onOpenSetup = onOpenDeviceSetup) }
            composable<FamilyRoute> {
                FamilyTab(
                    container = container,
                    ctx = ctx,
                    displayName = state.profile?.displayName.orEmpty(),
                    email = container.repository.currentUserEmail(),
                    onNameChanged = appViewModel::onProfileChanged,
                    onSignOut = appViewModel::signOut,
                    onLeave = appViewModel::leaveFamily,
                    onOpenDevices = onOpenDevices,
                    onOpenTerms = { onOpenTerms(ctx.familyId, ctx.familyName) },
                )
            }
        }
    }
}

/** Shows the family name; with more than one family it becomes a dropdown switcher. */
@Composable
private fun FamilySwitcher(
    currentName: String,
    families: List<Pair<String, String>>,
    currentId: String,
    onSelect: (String) -> Unit,
    onAddFamily: () -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    Row(verticalAlignment = Alignment.CenterVertically) {
        TextButton(onClick = { open = true }) {
            Text(
                currentName,
                style = MaterialTheme.typography.titleLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Icon(Icons.Filled.ArrowDropDown, contentDescription = stringResource(R.string.switch_family))
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            if (families.size > 1) {
                families.forEach { (id, name) ->
                    DropdownMenuItem(
                        text = { Text(name, style = MaterialTheme.typography.bodyLarge) },
                        leadingIcon = {
                            if (id == currentId) Icon(Icons.Filled.Check, contentDescription = stringResource(R.string.current_family))
                        },
                        onClick = {
                            open = false
                            onSelect(id)
                        },
                    )
                }
                HorizontalDivider()
            }
            DropdownMenuItem(
                text = { Text(stringResource(R.string.add_family), style = MaterialTheme.typography.bodyLarge) },
                leadingIcon = { Icon(Icons.Filled.Add, contentDescription = null) },
                onClick = {
                    open = false
                    onAddFamily()
                },
            )
        }
    }
}
