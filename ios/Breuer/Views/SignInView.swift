import Supabase
import SwiftUI

/// Email → 6-digit code → verify. No passwords, no deep links.
struct SignInView: View {
    @State private var model: SignInModel
    @FocusState private var focusedField: Field?

    private enum Field { case email, code }

    init(client: SupabaseClient) {
        _model = State(initialValue: SignInModel(client: client))
    }

    var body: some View {
        @Bindable var model = model

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header

                    switch model.step {
                    case .enterEmail:
                        emailStep(model: model)
                    case .enterCode:
                        codeStep(model: model)
                    }
                }
                .padding(24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background.ignoresSafeArea())
            .errorAlert($model.errorMessage)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "house.and.flag.fill")
                .font(.system(size: 48))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text("app.name")
                .font(.largeTitle.bold())
            Text("app.tagline")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 32)
    }

    @ViewBuilder
    private func emailStep(model: SignInModel) -> some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 16) {
            Text("signin.email.title")
                .font(.title2.bold())
            Text("signin.email.subtitle")
                .font(.body)
                .foregroundStyle(.secondary)

            TextField("signin.email.placeholder", text: $model.email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.send)
                .focused($focusedField, equals: .email)
                .onSubmit { Task { await model.sendCode() } }
                .font(.title3)
                .padding()
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel(Text("signin.email.accessibility"))

            Button {
                Task { await model.sendCode() }
            } label: {
                HStack {
                    if model.isWorking { ProgressView().tint(.white) }
                    Text("signin.sendCode")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.canSendCode)
        }
        .onAppear { focusedField = .email }
    }

    @ViewBuilder
    private func codeStep(model: SignInModel) -> some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 16) {
            Text("signin.code.title")
                .font(.title2.bold())
            if let info = model.infoMessage {
                Text(info)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }

            TextField("signin.code.placeholder", text: $model.code)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                .multilineTextAlignment(.center)
                .focused($focusedField, equals: .code)
                .padding()
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel(Text("signin.code.accessibility"))
                .onChange(of: model.code) { _, newValue in
                    let clean = InputRules.sanitizeOTP(newValue)
                    if clean != newValue { model.code = clean }
                    if clean.count == InputRules.otpLength {
                        Task { await model.verify() }
                    }
                }

            Button {
                Task { await model.verify() }
            } label: {
                HStack {
                    if model.isWorking { ProgressView().tint(.white) }
                    Text("signin.verify")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.canVerify)

            HStack {
                Button("signin.differentEmail") { model.startOver() }
                Spacer()
                Button("signin.resend") { Task { await model.sendCode() } }
                    .disabled(model.isWorking)
            }
            .font(.callout)
        }
        .onAppear { focusedField = .code }
    }
}
