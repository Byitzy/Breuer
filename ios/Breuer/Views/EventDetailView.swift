import SwiftUI
import UIKit

/// One joint event: schedule (with Hebrew dates), the combined encrypted
/// feed and chat, and the people in it.
struct EventDetailView: View {
    @Environment(AppModel.self) private var app
    @State private var model: EventDetailModel
    @State private var section: Section = .schedule
    @State private var editing: ScheduleEditing?
    @State private var isConfirmingArchive = false
    @State private var isConfirmingLeave = false
    @State private var memberPendingRemoval: String?

    private enum Section: Hashable { case schedule, feed, chat, people }

    private struct ScheduleEditing: Identifiable {
        let item: ScheduleItemRecord?
        var id: String { item?.id ?? "new" }
    }

    init(model: EventDetailModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            header
            Picker("events.section", selection: $section) {
                Text("events.schedule").tag(Section.schedule)
                Text("events.feed").tag(Section.feed)
                Text("events.chat").tag(Section.chat)
                Text("events.people").tag(Section.people)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 8)

            switch section {
            case .schedule: schedule
            case .feed: feed
            case .chat: chat
            case .people: people
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(model.event.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.refresh() }
        .onChange(of: model.secure?.eventsRevision) { _, _ in
            Task { await model.reload() }
        }
        .sheet(item: $editing) { editing in
            NavigationStack {
                ScheduleItemForm(model: model, item: editing.item)
            }
        }
        .confirmationDialog("events.archive.title", isPresented: $isConfirmingArchive, titleVisibility: .visible) {
            Button("events.archive", role: .destructive) { Task { await model.archive() } }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("events.archive.message")
        }
        .confirmationDialog("events.leave.title", isPresented: $isConfirmingLeave, titleVisibility: .visible) {
            Button("events.leave", role: .destructive) { Task { await model.leave() } }
            Button("common.cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "events.remove.title",
            isPresented: Binding(get: { memberPendingRemoval != nil }, set: { if !$0 { memberPendingRemoval = nil } }),
            titleVisibility: .visible,
            presenting: memberPendingRemoval
        ) { member in
            Button("events.remove", role: .destructive) { Task { await model.remove(member) } }
            Button("common.cancel", role: .cancel) {}
        }
        .errorAlert($model.errorMessage)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.familiesText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if model.event.isArchived {
                Label("events.archived.readOnly", systemImage: "archivebox")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if model.access.canJoin {
                Button {
                    Task { await model.join() }
                } label: {
                    Label("events.join", systemImage: "person.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.isWorking)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    // MARK: Schedule

    private var schedule: some View {
        List {
            ForEach(model.days) { day in
                SwiftUI.Section {
                    ForEach(day.items) { item in
                        ScheduleRow(item: item, time: model.timeText(for: item))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if model.access.canEditSchedule { editing = ScheduleEditing(item: item) }
                            }
                            .swipeActions(edge: .trailing) {
                                if model.access.canEditSchedule {
                                    Button("calendar.event.delete", role: .destructive) {
                                        Task { await model.delete(item) }
                                    }
                                }
                            }
                    }
                } header: {
                    Text(model.header(for: day.day))
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            if model.access.canEditSchedule {
                Button {
                    editing = ScheduleEditing(item: nil)
                } label: {
                    Label("events.schedule.add", systemImage: "plus")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .overlay {
            if model.days.isEmpty && model.hasLoadedOnce && !model.access.canEditSchedule {
                ContentUnavailableView("events.schedule.empty", systemImage: "calendar")
            }
        }
        .refreshable { await model.refresh() }
    }

    // MARK: Feed and chat

    @ViewBuilder
    private var feed: some View {
        if let secure = model.secure, let groupId = model.feedGroupId {
            SecureGate(secure: secure) {
                FeedView(model: FeedModel(repository: app.repository, secure: secure, eventFeed: groupId,
                                          canPost: model.access.canPost,
                                          canDeleteOthersPosts: model.access.canDeleteOthersPosts,
                                          currentUserId: app.userId,
                                          names: model.names))
            }
            .id(groupId)
        } else {
            notJoined
        }
    }

    @ViewBuilder
    private var chat: some View {
        if let secure = model.secure, let groupId = model.chatGroupId {
            SecureGate(secure: secure) {
                ChatView(model: ChatModel(repository: app.repository, secure: secure,
                                          kind: .eventChat(groupId: groupId, canWrite: model.access.canChat),
                                          me: app.userId ?? UUID(), names: model.names),
                         embedded: true)
            }
            .id(groupId)
        } else {
            notJoined
        }
    }

    private var notJoined: some View {
        ContentUnavailableView("events.notJoined.title", systemImage: "lock",
                               description: Text("events.notJoined.message"))
    }

    // MARK: People

    private var people: some View {
        List {
            SwiftUI.Section("events.members") {
                ForEach(model.members, id: \.self) { member in
                    HStack(spacing: 12) {
                        InitialsAvatar(name: model.name(of: member))
                        Text(model.name(of: member)).font(.headline)
                        if member == model.me {
                            Text("family.you").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        if model.access.canRemoveMembers && member != model.me {
                            Button("events.remove", role: .destructive) { memberPendingRemoval = member }
                        }
                    }
                }
            }

            if model.access.canInviteFamily {
                SwiftUI.Section {
                    Button {
                        Task { await model.createLink() }
                    } label: {
                        Label("events.invite", systemImage: "link.badge.plus")
                    }
                    if let code = model.linkCode {
                        LinkCodeView(code: code, title: model.event.title)
                    }
                } footer: {
                    Text("events.invite.footer")
                }
            }

            SwiftUI.Section {
                if model.access.canLeave {
                    Button("events.leave", role: .destructive) { isConfirmingLeave = true }
                }
                if model.access.canArchive {
                    Button("events.archive", role: .destructive) { isConfirmingArchive = true }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable { await model.refresh() }
    }
}

private struct ScheduleRow: View {
    let item: ScheduleItemRecord
    let time: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(time)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            Text(item.title).font(.title3.weight(.semibold))
            if !item.location.isEmpty {
                Label(item.location, systemImage: "mappin.and.ellipse")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            if !item.notes.isEmpty {
                Text(item.notes)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct LinkCodeView: View {
    let code: String
    let title: String
    @State private var didCopy = false

    var body: some View {
        VStack(spacing: 12) {
            Text(verbatim: code)
                .font(.system(.largeTitle, design: .monospaced).weight(.bold))
                .kerning(4)
                .textSelection(.enabled)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityLabel(Text(verbatim: code.map(String.init).joined(separator: " ")))
            Text("events.invite.expires")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button {
                    UIPasteboard.general.string = code
                    didCopy = true
                } label: {
                    Label(didCopy ? LocalizedStringKey("family.invite.copied") : LocalizedStringKey("family.invite.copy"),
                          systemImage: didCopy ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                ShareLink(item: String(localized: "events.invite.shareMessage \(title) \(code)")) {
                    Label("family.invite.share", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

/// Add or change one item of the schedule.
private struct ScheduleItemForm: View {
    let model: EventDetailModel
    let item: ScheduleItemRecord?
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var start = Date()
    @State private var hasEnd = false
    @State private var end = Date().addingTimeInterval(3600)
    @State private var location = ""
    @State private var notes = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var didLoad = false

    var body: some View {
        Form {
            SwiftUI.Section {
                TextField("events.schedule.field.title", text: $title)
                    .font(.title3)
            }
            SwiftUI.Section("event.form.section.when") {
                DatePicker("event.form.starts", selection: $start)
                Toggle("event.form.hasEnd", isOn: $hasEnd.animation())
                if hasEnd {
                    DatePicker("event.form.ends", selection: $end, in: start...)
                }
                Text(model.header(for: start))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            SwiftUI.Section("event.form.section.details") {
                TextField("event.form.location", text: $location)
                TextField("events.schedule.field.notes", text: $notes, axis: .vertical)
                    .lineLimit(3...8)
            }
            if item != nil {
                SwiftUI.Section {
                    Button("calendar.event.delete", role: .destructive) {
                        Task {
                            if let item { await model.delete(item) }
                            dismiss()
                        }
                    }
                }
            }
        }
        .navigationTitle(item == nil ? LocalizedStringKey("events.schedule.add") : LocalizedStringKey("events.schedule.edit"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("common.cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("event.form.save") { Task { await save() } }
                        .disabled(InputRules.trimmed(title).isEmpty)
                }
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            if let item {
                title = item.title
                start = item.startsAt
                hasEnd = item.endsAt != nil
                end = item.endsAt ?? item.startsAt.addingTimeInterval(3600)
                location = item.location
                notes = item.notes
            }
        }
        .onChange(of: start) { _, newStart in
            if end < newStart { end = newStart.addingTimeInterval(3600) }
        }
        .interactiveDismissDisabled(isSaving)
        .errorAlert($errorMessage)
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let draft = ScheduleItemDraft(title: title, startsAt: start, endsAt: hasEnd ? end : nil,
                                      location: location, notes: notes)
        if await model.save(draft, replacing: item) {
            dismiss()
        } else {
            errorMessage = model.errorMessage
            model.errorMessage = nil
        }
    }
}
