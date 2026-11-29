import Foundation
import Supabase

/// The one shared Supabase client for the app.
enum Backend {
    static let client: SupabaseClient? = {
        guard let config = AppConfig.current else { return nil }
        return SupabaseClient(
            supabaseURL: config.supabaseURL,
            supabaseKey: config.supabaseAnonKey,
            options: SupabaseClientOptions(
                auth: SupabaseClientOptions.AuthOptions(
                    // Emit the stored session immediately on launch (no network
                    // round-trip); the SDK refreshes it in the background if expired.
                    emitLocalSessionAsInitialSession: true
                )
            )
        )
    }()
}

/// Turns any SDK / network error into a sentence a grandparent can read.
enum ErrorText {
    static func message(for error: Error) -> String {
        if error is CancellationError { return String(localized: "error.cancelled") }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost:
                return String(localized: "error.offline")
            case .timedOut:
                return String(localized: "error.timeout")
            default:
                break
            }
        }
        if let postgrest = error as? PostgrestError {
            // Messages raised by the RPCs in the init migration.
            let message = postgrest.message.lowercased()
            if message.contains("invite code is invalid or expired") {
                return String(localized: "error.inviteInvalid")
            }
            if message.contains("only family admins") {
                return String(localized: "error.adminsOnly")
            }
            if message.contains("row-level security") {
                return String(localized: "error.notAllowed")
            }
        }
        let text = error.localizedDescription
        return text.isEmpty ? String(localized: "error.generic") : text
    }
}
