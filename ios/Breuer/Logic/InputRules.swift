import Foundation

/// Small pure helpers for validating and normalising what people type.
enum InputRules {
    static let otpLength = 6
    static let inviteCodeLength = 8

    /// Keeps digits only, capped at the OTP length.
    static func sanitizeOTP(_ raw: String) -> String {
        String(raw.filter(\.isASCIIDigit).prefix(otpLength))
    }

    /// Upper-cases, strips spaces/dashes, caps at 8 characters.
    static func sanitizeInviteCode(_ raw: String) -> String {
        let cleaned = raw.uppercased().filter { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
        return String(cleaned.prefix(inviteCodeLength))
    }

    static func isPlausibleEmail(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = s.firstIndex(of: "@"), at != s.startIndex else { return false }
        let domain = s[s.index(after: at)...]
        return domain.contains(".") && !domain.hasSuffix(".") && !s.contains(" ")
    }

    static func trimmed(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
