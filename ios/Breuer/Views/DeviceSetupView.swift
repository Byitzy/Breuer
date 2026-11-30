import SwiftUI

/// This phone is new and the person already has another device: approve it
/// from that device (QR code) or restore with the recovery code
/// (docs/CLIENT-PROTOCOL.md, section 1.3).
struct DeviceSetupView: View {
    let secure: SecureModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 44))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    Text("setup.title")
                        .font(.title.bold())
                    Text("setup.message")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 8)

                NavigationLink {
                    LinkThisPhoneView(secure: secure)
                } label: {
                    SetupChoice(systemImage: "qrcode", title: "setup.approve.title", message: "setup.approve.message")
                }
                .buttonStyle(.plain)

                NavigationLink {
                    RecoveryEntryView(secure: secure)
                } label: {
                    SetupChoice(systemImage: "key", title: "setup.recovery.title", message: "setup.recovery.message")
                }
                .buttonStyle(.plain)
            }
            .padding()
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background.ignoresSafeArea())
    }
}

private struct SetupChoice: View {
    let systemImage: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: systemImage)
                .font(.title)
                .frame(width: 44)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .card()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Path A, new device: show the QR code, compare the code

struct LinkThisPhoneView: View {
    let secure: SecureModel

    init(secure: SecureModel) {
        self.secure = secure
    }
    @Environment(\.dismiss) private var dismiss

    private enum Step: Equatable {
        case preparing
        case showing(String)
        case compare(String)
        case finishing
    }

    @State private var step: Step = .preparing

    var body: some View {
        @Bindable var secure = secure

        ScrollView {
            VStack(spacing: 20) {
                switch step {
                case .preparing, .finishing:
                    ProgressView("common.loading")
                        .padding(.top, 60)
                case .showing(let qr):
                    Text("link.new.instructions")
                        .font(.body)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    QRCodeImage(text: qr)
                        .frame(maxWidth: 280, maxHeight: 280)
                        .padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityLabel(Text("link.new.qrAccessibility"))
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("link.new.waiting")
                            .foregroundStyle(.secondary)
                    }
                case .compare(let code):
                    Text("link.compare.title")
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    ComparisonCode(code: code)
                    Text("link.compare.message")
                        .font(.body)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        Task { await accept() }
                    } label: {
                        Text("link.compare.match").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    Button(role: .destructive) {
                        Task {
                            await secure.cancelLink()
                            dismiss()
                        }
                    } label: {
                        Text("link.compare.noMatch").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
            .padding()
            .frame(maxWidth: 500)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("setup.approve.title")
        .navigationBarTitleDisplayMode(.inline)
        .task { await begin() }
        .onDisappear {
            // Leaving before the codes were confirmed withdraws the request.
            if case .finishing = step { return }
            Task { await secure.cancelLink() }
        }
        .errorAlert($secure.errorMessage)
    }

    private func begin() async {
        guard step == .preparing, let qr = await secure.beginLink() else { return }
        step = .showing(qr)
        if let code = await secure.waitForApproval() {
            step = .compare(code)
        }
    }

    private func accept() async {
        step = .finishing
        if !(await secure.acceptLink()) {
            dismiss()
        }
    }
}

/// The 6-digit comparison code, always left to right, spaced for reading aloud.
struct ComparisonCode: View {
    let code: String

    var body: some View {
        Text(spaced)
            .font(.system(size: 44, weight: .bold, design: .monospaced))
            .environment(\.layoutDirection, .leftToRight)
            .padding(.vertical, 8)
            .accessibilityLabel(Text(verbatim: code.map(String.init).joined(separator: " ")))
    }

    private var spaced: String {
        let digits = Array(code)
        guard digits.count == 6 else { return code }
        return String(digits[0..<3]) + " " + String(digits[3..<6])
    }
}

// MARK: - Path B: type the recovery code

struct RecoveryEntryView: View {
    let secure: SecureModel

    init(secure: SecureModel) {
        self.secure = secure
    }
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var secure = secure
        let count = RecoveryCodeInput.words(in: text).count

        Form {
            Section {
                TextEditor(text: $text)
                    .frame(minHeight: 180)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .environment(\.layoutDirection, .leftToRight)
                    .focused($focused)
                    .accessibilityLabel(Text("recovery.entry.field"))
            } header: {
                Text("recovery.entry.header")
            } footer: {
                Text("recovery.entry.count \(count)")
            }

            Section {
                Button {
                    focused = false
                    Task { _ = await secure.restore(recoveryCode: text) }
                } label: {
                    HStack {
                        Text("recovery.entry.restore")
                        Spacer()
                        if secure.isWorking { ProgressView() }
                    }
                }
                .disabled(count != RecoveryCodeInput.wordCount || secure.isWorking)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("setup.recovery.title")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .errorAlert($secure.errorMessage)
    }
}

// MARK: - First device: show the recovery code once

/// Full screen, shown once. The words are hidden whenever the app is not
/// active (app switcher snapshots, screen recording prompts).
struct RecoveryCodeView: View {
    let secure: SecureModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var code: String?
    @State private var confirmed = false

    init(secure: SecureModel) {
        self.secure = secure
    }

    var body: some View {
        @Bindable var secure = secure

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    Text("recovery.show.message")
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)

                    if let code {
                        RecoveryWordsGrid(code: code)
                            .card()
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    }

                    NoticeCard(systemImage: "exclamationmark.triangle", title: "recovery.show.warning.title",
                               message: "recovery.show.warning.message", isWarning: true)

                    Toggle(isOn: $confirmed) {
                        Text("recovery.show.confirm")
                            .font(.headline)
                    }
                    .toggleStyle(.switch)
                    .padding(.vertical, 4)

                    Button {
                        Task {
                            if await secure.confirmRecoveryCodeWritten() { code = nil }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if secure.isWorking { ProgressView().tint(.white) }
                            Text("recovery.show.continue").font(.headline)
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!confirmed || code == nil || secure.isWorking)
                }
                .padding()
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("recovery.show.title")
            .navigationBarTitleDisplayMode(.inline)
        }
        .overlay {
            if scenePhase != .active {
                ZStack {
                    Theme.background.ignoresSafeArea()
                    Image(systemName: "lock.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled()
        .task { code = await secure.recoveryCode() }
        .errorAlert($secure.errorMessage)
    }
}

/// The 24 words, numbered, in two columns, left to right (they are English
/// words in every language).
struct RecoveryWordsGrid: View {
    let code: String

    var body: some View {
        let words = RecoveryCodeInput.numbered(code)
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
            ForEach(words, id: \.number) { item in
                HStack(spacing: 6) {
                    Text(verbatim: "\(item.number).")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 28, alignment: .trailing)
                    Text(verbatim: item.word)
                        .font(.body.monospaced().weight(.semibold))
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .combine)
    }
}
