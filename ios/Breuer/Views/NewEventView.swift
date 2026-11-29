import SwiftUI

/// "New event": title, all-day toggle, start, optional end, location, description.
struct NewEventView: View {
    let model: CalendarModel
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var allDay = false
    @State private var start = NewEventView.defaultStart()
    @State private var hasEnd = false
    @State private var end = NewEventView.defaultStart().addingTimeInterval(3600)
    @State private var location = ""
    @State private var details = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                TextField("event.form.titleField", text: $title)
                    .font(.title3)
                    .textInputAutocapitalization(.sentences)
            }

            Section("event.form.section.when") {
                Toggle("event.form.allDay", isOn: $allDay)
                DatePicker(
                    "event.form.starts",
                    selection: $start,
                    displayedComponents: allDay ? [.date] : [.date, .hourAndMinute]
                )
                Toggle("event.form.hasEnd", isOn: $hasEnd.animation())
                if hasEnd {
                    DatePicker(
                        "event.form.ends",
                        selection: $end,
                        in: start...,
                        displayedComponents: allDay ? [.date] : [.date, .hourAndMinute]
                    )
                }
            }

            Section("event.form.section.details") {
                TextField("event.form.location", text: $location)
                TextField("event.form.description", text: $details, axis: .vertical)
                    .lineLimit(3...8)
            }
        }
        .navigationTitle("event.form.title")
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
                        .disabled(!canSave)
                }
            }
        }
        .onChange(of: start) { _, newStart in
            if end < newStart { end = newStart.addingTimeInterval(allDay ? 0 : 3600) }
        }
        .interactiveDismissDisabled(isSaving)
        .errorAlert($errorMessage)
    }

    private var canSave: Bool {
        let trimmed = InputRules.trimmed(title)
        return !trimmed.isEmpty && trimmed.count <= 200
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let saved = await model.create(
            title: title,
            allDay: allDay,
            start: start,
            end: hasEnd ? end : nil,
            location: location,
            description: details
        )
        if saved {
            dismiss()
        } else {
            // Show the error on this sheet, not behind it.
            errorMessage = model.errorMessage
            model.errorMessage = nil
        }
    }

    /// The next full hour.
    private static func defaultStart(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let nextHour = calendar.date(byAdding: .hour, value: 1, to: now) ?? now
        return calendar.dateInterval(of: .hour, for: nextHour)?.start ?? nextHour
    }
}
