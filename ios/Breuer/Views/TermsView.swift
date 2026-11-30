import SwiftUI

/// The good-terms tracker: this person's private notes on how they get along
/// with relatives, and the entries others chose to share with them. Nobody is
/// notified about entries.
struct TermsView: View {
    @State private var model: TermsModel
    @State private var editing: Editing?
    @State private var pendingDeletion: TermsEntry?

    private struct Editing: Identifiable {
        let entry: TermsEntry?
        var id: String { entry?.id ?? "new" }
    }

    init(model: TermsModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        @Bindable var model = model

        List {
            Section {
                Text("terms.intro")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.isEnabled {
                Section {
                    if model.mine.isEmpty && model.hasLoadedOnce {
                        Text("terms.mine.empty").foregroundStyle(.secondary)
                    }
                    ForEach(model.mine) { entry in
                        Button {
                            if entry.isReadable { editing = Editing(entry: entry) }
                        } label: {
                            TermsRow(entry: entry, subjectName: entry.payload.map { model.name(of: $0.subjectUser) },
                                     authorName: nil, showsAudience: true)
                        }
                        .foregroundStyle(.primary)
                        .swipeActions(edge: .trailing) {
                            Button("terms.delete", role: .destructive) { pendingDeletion = entry }
                        }
                    }
                    Button {
                        editing = Editing(entry: nil)
                    } label: {
                        Label("terms.add", systemImage: "plus")
                    }
                } header: {
                    Text("terms.mine")
                }

                Section {
                    if model.sharedWithMe.isEmpty && model.hasLoadedOnce {
                        Text("terms.shared.empty").foregroundStyle(.secondary)
                    }
                    ForEach(model.sharedWithMe) { entry in
                        TermsRow(entry: entry, subjectName: entry.payload.map { model.name(of: $0.subjectUser) },
                                 authorName: model.name(of: entry.record.authorId), showsAudience: true)
                    }
                } header: {
                    Text("terms.shared")
                } footer: {
                    Text("terms.shared.footer")
                }
            } else if model.hasLoadedOnce {
                Section {
                    Text("terms.off").foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("terms.title")
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
        .onChange(of: model.secure.termsRevision) { _, _ in
            Task { await model.refresh() }
        }
        .sheet(item: $editing) { editing in
            NavigationStack {
                TermsEntryForm(model: model, entry: editing.entry)
            }
        }
        .confirmationDialog(
            "terms.delete.title",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { entry in
            Button("terms.delete", role: .destructive) { Task { await model.delete(entry) } }
            Button("common.cancel", role: .cancel) {}
        }
        .errorAlert($model.errorMessage)
    }
}

private struct TermsRow: View {
    let entry: TermsEntry
    let subjectName: String?
    /// Shown for entries others shared.
    let authorName: String?
    let showsAudience: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let payload = entry.payload {
                if let authorName {
                    Text("terms.row.about \(authorName) \(subjectName ?? "")")
                        .font(.headline)
                } else {
                    Text(subjectName ?? "").font(.headline)
                }
                HStack(spacing: 8) {
                    StatusBadge(status: payload.status)
                    if let since = TermsDay.date(from: payload.since) {
                        Text("terms.row.since \(since.formatted(date: .abbreviated, time: .omitted))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                if !payload.note.isEmpty {
                    Text(payload.note)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showsAudience {
                    Label(TermsText.audience(entry.record.audience), systemImage: TermsText.icon(entry.record.audience))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Label("terms.row.unreadable", systemImage: "lock")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct StatusBadge: View {
    let status: TermsStatus

    var body: some View {
        Text(TermsText.status(status))
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }

    private var color: Color {
        switch status {
        case .great: .green
        case .fine: .teal
        case .cool: .blue
        case .notTalking: .red
        case .complicated: .orange
        }
    }
}

/// Labels for statuses and audiences.
enum TermsText {
    static func status(_ status: TermsStatus) -> String {
        switch status {
        case .great: String(localized: "terms.status.great")
        case .fine: String(localized: "terms.status.fine")
        case .cool: String(localized: "terms.status.cool")
        case .notTalking: String(localized: "terms.status.notTalking")
        case .complicated: String(localized: "terms.status.complicated")
        }
    }

    static func audience(_ audience: TermsAudience) -> String {
        switch audience {
        case .onlyMe: String(localized: "terms.audience.self")
        case .pair: String(localized: "terms.audience.pair")
        case .family: String(localized: "terms.audience.family")
        case .circle: String(localized: "terms.audience.circle")
        }
    }

    static func audienceHelp(_ audience: TermsAudience) -> String {
        switch audience {
        case .onlyMe: String(localized: "terms.audience.self.help")
        case .pair: String(localized: "terms.audience.pair.help")
        case .family: String(localized: "terms.audience.family.help")
        case .circle: String(localized: "terms.audience.circle.help")
        }
    }

    static func icon(_ audience: TermsAudience) -> String {
        switch audience {
        case .onlyMe: "lock"
        case .pair: "person.2"
        case .family: "person.3"
        case .circle: "heart.circle"
        }
    }
}

/// Add or change an entry: the person, status, note, since when, and who
/// may read it.
private struct TermsEntryForm: View {
    let model: TermsModel
    let entry: TermsEntry?
    @Environment(\.dismiss) private var dismiss

    @State private var subject: String = ""
    @State private var status: TermsStatus = .fine
    @State private var note = ""
    @State private var hasSince = false
    @State private var since = Date()
    @State private var audience: TermsAudience = .onlyMe
    @State private var errorMessage: String?
    @State private var didLoad = false

    var body: some View {
        Form {
            Section("terms.form.person") {
                Picker("terms.form.person", selection: $subject) {
                    Text("terms.form.person.choose").tag("")
                    ForEach(model.otherMembers) { member in
                        Text(member.displayName.isEmpty ? String(localized: "family.unnamed") : member.displayName)
                            .tag(member.userId.lowercasedString)
                    }
                }
                .disabled(entry != nil)
            }

            Section("terms.form.status") {
                Picker("terms.form.status", selection: $status) {
                    ForEach(TermsStatus.allCases) { status in
                        Text(TermsText.status(status)).tag(status)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            Section("terms.form.note") {
                TextField("terms.form.note.placeholder", text: $note, axis: .vertical)
                    .lineLimit(2...8)
                Toggle("terms.form.hasSince", isOn: $hasSince.animation())
                if hasSince {
                    DatePicker("terms.form.since", selection: $since, in: ...Date(), displayedComponents: .date)
                }
            }

            Section {
                Picker("terms.form.audience", selection: $audience) {
                    ForEach(TermsAudience.allCases) { audience in
                        Label(TermsText.audience(audience), systemImage: TermsText.icon(audience)).tag(audience)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Text(TermsText.audienceHelp(audience))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if audience == .circle {
                    Label {
                        Text("terms.circle.warning")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.subheadline)
                }
            } header: {
                Text("terms.form.audience")
            } footer: {
                Text("terms.form.footer")
            }
        }
        .navigationTitle(entry == nil ? LocalizedStringKey("terms.add") : LocalizedStringKey("terms.edit"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("common.cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                if model.isSaving {
                    ProgressView()
                } else {
                    Button("terms.form.save") { Task { await save() } }
                        .disabled(subject.isEmpty)
                }
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            if let entry, let payload = entry.payload {
                subject = payload.subjectUser
                status = payload.status
                note = payload.note
                audience = entry.record.audience
                if let date = TermsDay.date(from: payload.since) {
                    hasSince = true
                    since = date
                }
            }
        }
        .interactiveDismissDisabled(model.isSaving)
        .errorAlert($errorMessage)
    }

    private func save() async {
        let draft = TermsDraft(subject: subject, status: status, note: note,
                               since: hasSince ? TermsDay.string(from: since) : "", audience: audience)
        if await model.save(draft, replacing: entry) {
            dismiss()
        } else {
            errorMessage = model.errorMessage
            model.errorMessage = nil
        }
    }
}
