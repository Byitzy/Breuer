import SwiftUI

/// Upcoming events grouped by day; each day header shows the Gregorian and
/// the Hebrew date.
struct CalendarView: View {
    @State private var model: CalendarModel
    @State private var isCreating = false
    @State private var eventPendingDeletion: FamilyEvent?

    init(model: CalendarModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        @Bindable var model = model

        List {
            ForEach(model.days) { day in
                Section {
                    ForEach(day.events) { event in
                        EventRow(event: event, timeText: model.timeText(for: event))
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if model.canDelete(event) {
                                    Button(role: .destructive) {
                                        eventPendingDeletion = event
                                    } label: {
                                        Label("calendar.event.delete", systemImage: "trash")
                                    }
                                }
                            }
                            .contextMenu {
                                if model.canDelete(event) {
                                    Button(role: .destructive) {
                                        eventPendingDeletion = event
                                    } label: {
                                        Label("calendar.event.delete", systemImage: "trash")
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
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .overlay {
            if model.days.isEmpty && model.hasLoadedOnce && !model.isLoading {
                ContentUnavailableView(
                    "calendar.empty.title",
                    systemImage: "calendar",
                    description: Text("calendar.empty.message")
                )
            } else if model.days.isEmpty && model.isLoading {
                ProgressView()
            }
        }
        .toolbar {
            if model.canCreateEvents {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isCreating = true
                    } label: {
                        Label("calendar.newEvent", systemImage: "plus")
                            .labelStyle(.titleAndIcon)
                    }
                }
            }
        }
        .sheet(isPresented: $isCreating) {
            NavigationStack {
                NewEventView(model: model)
            }
        }
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
        .confirmationDialog(
            "calendar.delete.title",
            isPresented: Binding(
                get: { eventPendingDeletion != nil },
                set: { if !$0 { eventPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: eventPendingDeletion
        ) { event in
            Button("calendar.delete.confirm", role: .destructive) {
                Task { await model.delete(event) }
            }
            Button("common.cancel", role: .cancel) {}
        } message: { _ in
            Text("calendar.delete.message")
        }
        .errorAlert($model.errorMessage)
    }
}

private struct EventRow: View {
    let event: FamilyEvent
    let timeText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(timeText)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            Text(event.title)
                .font(.title3.weight(.semibold))
            if !event.location.isEmpty {
                Label {
                    Text(event.location)
                } icon: {
                    Image(systemName: "mappin.and.ellipse")
                }
                .font(.body)
                .foregroundStyle(.secondary)
            }
            if !event.description.isEmpty {
                Text(event.description)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}
