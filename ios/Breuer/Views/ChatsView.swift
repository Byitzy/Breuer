import SwiftUI

/// Shows `content` once this phone is set up for encryption; until then the
/// setup choices (the same as the Feed tab).
struct SecureGate<Content: View>: View {
    let secure: SecureModel
    @ViewBuilder let content: () -> Content

    var body: some View {
        switch secure.phase {
        case .ready:
            content()
        case .needsLink:
            DeviceSetupView(secure: secure)
        case .starting, .needsRecoveryCode:
            ProgressView("common.loading")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background.ignoresSafeArea())
        case .failed(let message):
            SecureFailedView(message: message) {
                Task { await secure.start() }
            }
        }
    }
}

/// The Chats tab: every chat with its name, last message, time and unread
/// count (kept on this phone), newest first.
struct ChatsView: View {
    @Environment(AppModel.self) private var app
    @State private var model: ChatsModel
    @State private var isStarting = false
    @State private var path: [ChatRecord] = []

    init(model: ChatsModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        @Bindable var model = model

        NavigationStack(path: $path) {
            SecureGate(secure: model.secure) {
                list
            }
            .navigationTitle("tabs.chats")
            .navigationDestination(for: ChatRecord.self) { chat in
                ChatView(model: ChatModel(repository: app.repository, secure: model.secure, kind: .chat(chat),
                                          me: app.userId ?? UUID(), names: model.names))
            }
        }
        .errorAlert($model.errorMessage)
    }

    private var list: some View {
        List {
            ForEach(model.summaries) { summary in
                NavigationLink(value: summary.chat) {
                    ChatRow(summary: summary, name: model.displayName(of: summary), preview: model.preview(of: summary))
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .overlay {
            if model.summaries.isEmpty && model.hasLoadedOnce && !model.isLoading {
                ContentUnavailableView {
                    Label("chats.empty.title", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("chats.empty.message")
                } actions: {
                    Button("chats.new") { isStarting = true }
                        .buttonStyle(.borderedProminent)
                }
            } else if model.summaries.isEmpty && model.isLoading {
                ProgressView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isStarting = true
                } label: {
                    Label("chats.new", systemImage: "square.and.pencil")
                }
            }
        }
        .sheet(isPresented: $isStarting) {
            NavigationStack {
                NewChatView(model: model) { chat in
                    isStarting = false
                    path = [chat]
                }
            }
        }
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
        .onChange(of: model.secure.chatListRevision) { _, _ in
            Task { await model.reload() }
        }
    }
}

private struct ChatRow: View {
    let summary: ChatSummary
    let name: String
    let preview: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            InitialsAvatar(name: name)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(name)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(ChatTime.listString(for: summary.lastActivity, now: context.date))
                            .font(.subheadline)
                            .foregroundStyle(summary.unread > 0 ? Color.accentColor : .secondary)
                    }
                }
                HStack(alignment: .top) {
                    Text(preview)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    if summary.unread > 0 {
                        Text(verbatim: summary.unread > 99 ? "99+" : "\(summary.unread)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor, in: Capsule())
                            .accessibilityLabel(Text("chats.unread \(summary.unread)"))
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

enum ChatTime {
    /// Today: the time; this week: the weekday; older: the date.
    static func listString(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                              to: calendar.startOfDay(for: now)).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

/// Pick people (one for a direct chat, more for a group chat) and start.
struct NewChatView: View {
    let model: ChatsModel
    let onStarted: (ChatRecord) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var selection: Set<String> = []
    @State private var title = ""
    @State private var isStarting = false

    var body: some View {
        Form {
            Section {
                if model.people.isEmpty {
                    ProgressView()
                }
                ForEach(model.people, id: \.self) { person in
                    Button {
                        if selection.contains(person) { selection.remove(person) } else { selection.insert(person) }
                    } label: {
                        HStack(spacing: 12) {
                            InitialsAvatar(name: model.name(of: person))
                            Text(model.name(of: person))
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: selection.contains(person) ? "checkmark.circle.fill" : "circle")
                                .font(.title2)
                                .foregroundStyle(selection.contains(person) ? Color.accentColor : .secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityAddTraits(selection.contains(person) ? .isSelected : [])
                }
            } header: {
                Text("chats.new.people")
            } footer: {
                Text("chats.new.footer")
            }

            if selection.count > 1 {
                Section("chats.new.groupName") {
                    TextField("chats.new.groupName.placeholder", text: $title)
                }
            }
        }
        .navigationTitle("chats.new")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("common.cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                if isStarting {
                    ProgressView()
                } else {
                    Button("chats.new.start") { Task { await start() } }
                        .disabled(selection.isEmpty)
                }
            }
        }
        .task { await model.loadPeople() }
        .interactiveDismissDisabled(isStarting)
    }

    private func start() async {
        isStarting = true
        defer { isStarting = false }
        if let chat = await model.startChat(with: selection, title: title) {
            onStarted(chat)
        }
    }
}
