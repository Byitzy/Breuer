import SwiftUI

/// Signed in without a family (or "Add family"): set your name, then create a
/// family or join one with an 8-character invite code.
struct OnboardingView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    /// true when opened from the main screen to add another family.
    let isAddingFamily: Bool

    private enum Mode: String, CaseIterable, Identifiable {
        case create
        case join
        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .create: "onboarding.mode.create"
            case .join: "onboarding.mode.join"
            }
        }
    }

    @State private var name = ""
    @State private var mode: Mode = .join
    @State private var familyName = ""
    @State private var code = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var didPrefill = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    (isAddingFamily ? Text("onboarding.add.title") : Text("onboarding.welcome.title"))
                        .font(.largeTitle.bold())
                    (isAddingFamily ? Text("onboarding.add.subtitle") : Text("onboarding.welcome.subtitle"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            Section("onboarding.name.section") {
                TextField("onboarding.name.placeholder", text: $name)
                    .textContentType(.name)
                    .font(.title3)
            }

            Section {
                Picker("onboarding.mode.picker", selection: $mode) {
                    ForEach(Mode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            switch mode {
            case .create:
                Section {
                    TextField("onboarding.create.placeholder", text: $familyName)
                        .font(.title3)
                        .textInputAutocapitalization(.words)
                } header: {
                    Text("onboarding.mode.create")
                } footer: {
                    Text("onboarding.create.footer")
                }
            case .join:
                Section {
                    TextField("onboarding.join.placeholder", text: $code)
                        .font(.system(.title2, design: .monospaced).weight(.semibold))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .onChange(of: code) { _, newValue in
                            let clean = InputRules.sanitizeInviteCode(newValue)
                            if clean != newValue { code = clean }
                        }
                } header: {
                    Text("onboarding.mode.join")
                } footer: {
                    Text("onboarding.join.footer")
                }
            }

            Section {
                Button {
                    Task { await submit() }
                } label: {
                    HStack {
                        Spacer()
                        if isWorking { ProgressView() }
                        (mode == .create ? Text("onboarding.create.button") : Text("onboarding.join.button"))
                            .font(.headline)
                        Spacer()
                    }
                    .padding(.vertical, 6)
                }
                .disabled(!canSubmit)
            }

            if !isAddingFamily {
                Section {
                    Button("common.signOut", role: .destructive) {
                        Task { await app.signOut() }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(isAddingFamily ? Text("onboarding.add.navTitle") : Text(verbatim: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isAddingFamily {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { dismiss() }
                }
            }
        }
        .onAppear {
            guard !didPrefill else { return }
            didPrefill = true
            name = app.displayName
        }
        .errorAlert($errorMessage)
    }

    private var canSubmit: Bool {
        guard !isWorking, !InputRules.trimmed(name).isEmpty else { return false }
        switch mode {
        case .create:
            let trimmed = InputRules.trimmed(familyName)
            return !trimmed.isEmpty && trimmed.count <= 80
        case .join:
            return code.count == InputRules.inviteCodeLength
        }
    }

    private func submit() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await app.updateDisplayName(name)
            switch mode {
            case .create:
                try await app.createFamily(named: familyName)
            case .join:
                try await app.joinFamily(code: code)
            }
            if isAddingFamily { dismiss() }
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }
}
