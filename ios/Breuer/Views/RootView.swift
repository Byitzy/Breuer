import SwiftUI

/// Switches between launch, sign-in, onboarding and the main tabs.
struct RootView: View {
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init(model: AppModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        Group {
            switch model.phase {
            case .launching:
                LaunchView()
            case .signedOut:
                SignInView(client: model.client)
            case .onboarding:
                NavigationStack {
                    OnboardingView(isAddingFamily: false)
                }
            case .ready:
                MainTabView()
            case .failed(let message):
                LoadFailedView(message: message)
            }
        }
        .fullScreenCover(isPresented: needsRecoveryCode) {
            if let secure = model.secure {
                RecoveryCodeView(secure: secure)
            }
        }
        .environment(model)
        .task {
            await model.observeAuthChanges()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                Task { await model.secure?.flushBackup() }
            }
        }
    }

    /// The first device shows its recovery code once, full screen, right
    /// after sign-in (also during onboarding).
    private var needsRecoveryCode: Binding<Bool> {
        Binding(
            get: {
                (model.phase == .ready || model.phase == .onboarding)
                    && model.secure?.phase == .needsRecoveryCode
            },
            set: { _ in }
        )
    }
}

private struct LaunchView: View {
    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "house.and.flag.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                ProgressView("common.loading")
            }
        }
    }
}

private struct LoadFailedView: View {
    @Environment(AppModel.self) private var app
    let message: String
    @State private var isRetrying = false

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            ContentUnavailableView {
                Label("load.failed.title", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button {
                    Task {
                        isRetrying = true
                        await app.reload()
                        isRetrying = false
                    }
                } label: {
                    isRetrying ? Text("common.trying") : Text("common.tryAgain")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isRetrying)

                Button("common.signOut", role: .destructive) {
                    Task { await app.signOut() }
                }
            }
        }
    }
}

/// Shown when Config.xcconfig is missing or still has placeholder values.
struct MissingConfigView: View {
    var body: some View {
        ContentUnavailableView {
            Label("config.missing.title", systemImage: "gearshape.2")
        } description: {
            Text("config.missing.message")
        }
    }
}
