import Foundation
import Observation
import Supabase

/// Email one-time-code sign-in: send a 6-digit code, then verify it.
@MainActor
@Observable
final class SignInModel {
    enum Step: Equatable {
        case enterEmail
        case enterCode
    }

    var email = ""
    var code = ""
    private(set) var step: Step = .enterEmail
    private(set) var isWorking = false
    var errorMessage: String?
    private(set) var infoMessage: String?

    @ObservationIgnored private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    var normalizedEmail: String {
        InputRules.trimmed(email).lowercased()
    }

    var canSendCode: Bool { !isWorking && InputRules.isPlausibleEmail(email) }
    var canVerify: Bool { !isWorking && code.count == InputRules.otpLength }

    func sendCode() async {
        guard canSendCode else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await client.auth.signInWithOTP(email: normalizedEmail, shouldCreateUser: true)
            code = ""
            infoMessage = String(localized: "signin.code.sent \(normalizedEmail)")
            step = .enterCode
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    func verify() async {
        guard canVerify else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            // On success the auth client emits `.signedIn`; AppModel takes over.
            _ = try await client.auth.verifyOTP(email: normalizedEmail, token: code, type: .email)
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    func startOver() {
        step = .enterEmail
        code = ""
        infoMessage = nil
    }
}
