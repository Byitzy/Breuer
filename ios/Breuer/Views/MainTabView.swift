import SwiftUI

/// Feed / Chats / Calendar / Events / Family tabs for the selected family,
/// with a family switcher in the toolbar when the user belongs to more than
/// one family. Chats span all families.
struct MainTabView: View {
    @Environment(AppModel.self) private var app

    private enum MainTab: Hashable { case feed, chats, calendar, events, family }
    @State private var selection: MainTab = .feed
    @State private var isAddingFamily = false

    var body: some View {
        Group {
            if let membership = app.currentMembership {
                tabs(for: membership)
                    // New identity per family (and role) so each tab's model is
                    // rebuilt when the family changes.
                    .id("\(membership.family.id.uuidString)-\(membership.role.rawValue)")
            } else {
                ProgressView()
            }
        }
        // Live updates of every encrypted group (chats, events, tracker).
        .task(id: listenerKey) {
            await app.secure?.listenEverywhere(familyIds: app.memberships.map(\.family.id))
        }
        .sheet(isPresented: $isAddingFamily) {
            NavigationStack {
                OnboardingView(isAddingFamily: true)
            }
        }
    }

    /// Changes when encryption becomes ready, restarting the live updates.
    private var listenerKey: String {
        guard let secure = app.secure, secure.phase == .ready else { return "off" }
        return secure.userId.uuidString
    }

    private func tabs(for membership: Membership) -> some View {
        TabView(selection: $selection) {
            NavigationStack {
                Group {
                    if let secure = app.secure {
                        FeedView(model: FeedModel(
                            repository: app.repository,
                            secure: secure,
                            familyId: membership.family.id,
                            currentUserId: app.userId,
                            role: membership.role
                        ))
                    } else {
                        SecureFailedView(message: String(localized: "secure.error.notReady")) {
                            Task { await app.retrySecure() }
                        }
                    }
                }
                .navigationTitle(membership.family.name)
                .toolbar { switcherItem }
            }
            .tabItem { Label("tabs.feed", systemImage: "text.bubble") }
            .tag(MainTab.feed)

            Group {
                if let secure = app.secure, let userId = app.userId {
                    ChatsView(model: ChatsModel(
                        repository: app.repository,
                        events: SupabaseSecureServer(client: app.client),
                        secure: secure,
                        me: userId,
                        familyIds: app.memberships.map(\.family.id)
                    ))
                } else {
                    NavigationStack {
                        SecureFailedView(message: String(localized: "secure.error.notReady")) {
                            Task { await app.retrySecure() }
                        }
                    }
                }
            }
            .tabItem { Label("tabs.chats", systemImage: "bubble.left.and.bubble.right") }
            .tag(MainTab.chats)

            NavigationStack {
                CalendarView(model: CalendarModel(
                    repository: app.repository,
                    familyId: membership.family.id,
                    currentUserId: app.userId,
                    role: membership.role
                ))
                .navigationTitle("tabs.calendar")
                .toolbar { switcherItem }
            }
            .tabItem { Label("tabs.calendar", systemImage: "calendar") }
            .tag(MainTab.calendar)

            NavigationStack {
                EventsView(model: EventsModel(
                    server: SupabaseSecureServer(client: app.client),
                    me: app.userId ?? UUID(),
                    memberships: app.memberships,
                    currentFamilyId: membership.family.id
                ))
                .navigationTitle("tabs.events")
                .toolbar { switcherItem }
            }
            .tabItem { Label("tabs.events", systemImage: "party.popper") }
            .tag(MainTab.events)

            NavigationStack {
                FamilyView(
                    model: FamilyModel(
                        repository: app.repository,
                        familyId: membership.family.id,
                        role: membership.role
                    ),
                    onAddFamily: { isAddingFamily = true }
                )
                .navigationTitle("tabs.family")
                .toolbar { switcherItem }
            }
            .tabItem { Label("tabs.family", systemImage: "person.3") }
            .tag(MainTab.family)
        }
    }

    private var switcherItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if app.memberships.count > 1 {
                FamilySwitcherMenu(onAddFamily: { isAddingFamily = true })
            }
        }
    }
}

/// Menu listing the user's families, plus "Add family".
struct FamilySwitcherMenu: View {
    @Environment(AppModel.self) private var app
    let onAddFamily: () -> Void

    var body: some View {
        Menu {
            Picker("switcher.picker", selection: selection) {
                ForEach(app.memberships) { membership in
                    Text(membership.family.name).tag(Optional(membership.family.id))
                }
            }
            Divider()
            Button(action: onAddFamily) {
                Label("switcher.add", systemImage: "plus")
            }
        } label: {
            Label("switcher.label", systemImage: "person.2.circle")
        }
        .accessibilityHint(Text("switcher.hint"))
    }

    private var selection: Binding<UUID?> {
        Binding(
            get: { app.currentFamily?.id },
            set: { app.selectFamily($0) }
        )
    }
}
