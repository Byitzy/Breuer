import SwiftUI
import UIKit

/// The Events tab: joint events of this person's families (for example a
/// wedding), creating one and linking the current family with a code.
struct EventsView: View {
    @Environment(AppModel.self) private var app
    @State private var model: EventsModel
    @State private var isCreating = false
    @State private var isLinking = false

    init(model: EventsModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        @Bindable var model = model

        List {
            if !model.active.isEmpty {
                Section("events.active") {
                    ForEach(model.active) { event in row(event) }
                }
            }
            if !model.archived.isEmpty {
                Section("events.archived") {
                    ForEach(model.archived) { event in row(event) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .overlay {
            if model.events.isEmpty && model.hasLoadedOnce && !model.isLoading {
                ContentUnavailableView("events.empty.title", systemImage: "party.popper",
                                       description: Text("events.empty.message"))
            } else if model.events.isEmpty && model.isLoading {
                ProgressView()
            }
        }
        .toolbar {
            if model.canCreate || model.canAcceptLink {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if model.canCreate {
                            Button("events.new", systemImage: "plus") { isCreating = true }
                        }
                        if model.canAcceptLink {
                            Button("events.link", systemImage: "link") { isLinking = true }
                        }
                    } label: {
                        Label("events.add", systemImage: "plus")
                    }
                }
            }
        }
        .sheet(isPresented: $isCreating) {
            NavigationStack {
                SingleFieldForm(title: "events.new", field: "events.new.field", footer: "events.new.footer",
                                save: "events.new.create", isCode: false) { text in
                    await model.create(title: text) != nil ? nil : model.takeError()
                }
            }
        }
        .sheet(isPresented: $isLinking) {
            NavigationStack {
                SingleFieldForm(title: "events.link", field: "events.link.field",
                                footer: "events.link.footer \(model.currentFamilyName)",
                                save: "events.link.accept", isCode: true) { text in
                    await model.acceptLink(code: text) != nil ? nil : model.takeError()
                }
            }
        }
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
        .onChange(of: app.secure?.eventsRevision) { _, _ in
            Task { await model.reload() }
        }
        .errorAlert($model.errorMessage)
    }

    private func row(_ event: JointEventRecord) -> some View {
        NavigationLink {
            EventDetailView(model: EventDetailModel(
                event: event, server: model.server, repository: app.repository, secure: app.secure,
                me: app.userId ?? UUID(), myRoles: model.myRoles,
                ownFamilyNames: model.ownFamilyNames
            ))
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(event.title).font(.headline)
                Text(model.familiesText(event))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if model.isMember(event) {
                    Label("events.joined", systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// A sheet with one text field (event title, or a link code).
struct SingleFieldForm: View {
    let title: LocalizedStringKey
    let field: LocalizedStringKey
    let footer: LocalizedStringKey
    let save: LocalizedStringKey
    let isCode: Bool
    /// Returns an error to show, or nil when done.
    let action: @MainActor (String) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                TextField(field, text: $text)
                    .font(isCode ? .system(.title2, design: .monospaced) : .title3)
                    .textInputAutocapitalization(isCode ? .characters : .sentences)
                    .autocorrectionDisabled(isCode)
                    .onChange(of: text) { _, new in
                        if isCode { text = JointEventRules.sanitizeLinkCode(new) }
                    }
            } footer: {
                Text(footer)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("common.cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button(save) {
                        Task {
                            isSaving = true
                            let error = await action(text)
                            isSaving = false
                            if let error { errorMessage = error } else { dismiss() }
                        }
                    }
                    .disabled(isCode ? text.count != InputRules.inviteCodeLength : InputRules.trimmed(text).isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
        .errorAlert($errorMessage)
    }
}
