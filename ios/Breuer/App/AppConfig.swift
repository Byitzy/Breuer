import Foundation

/// Reads the Supabase settings that `Breuer.xcconfig` / `Config.xcconfig`
/// substitute into Info.plist (`SupabaseURL`, `SupabaseAnonKey`).
struct AppConfig: Sendable, Equatable {
    let supabaseURL: URL
    let supabaseAnonKey: String

    /// nil when Config.xcconfig is missing or still holds placeholders.
    static let current: AppConfig? = AppConfig(info: Bundle.main.infoDictionary ?? [:])

    init?(info: [String: Any]) {
        self.init(
            urlString: info["SupabaseURL"] as? String,
            anonKey: info["SupabaseAnonKey"] as? String
        )
    }

    init?(urlString: String?, anonKey: String?) {
        let rawURL = (urlString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let key = (anonKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawURL.isEmpty, !key.isEmpty,
              !rawURL.contains("$("), !key.contains("$("),
              !rawURL.contains("your-project-ref"), key != "your-publishable-anon-key",
              let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty
        else { return nil }
        self.supabaseURL = url
        self.supabaseAnonKey = key
    }
}
