import SwiftUI

/// Shared look: warm cream background, soft cards, generous spacing.
/// All text uses Dynamic Type text styles; colours adapt to dark mode.
enum Theme {
    static let background = Color("AppBackground")
    static let card = Color("CardBackground")
    static let cornerRadius: CGFloat = 16
    static let spacing: CGFloat = 16
}

struct CardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(Theme.spacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
            .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
    }
}

extension View {
    func card() -> some View { modifier(CardModifier()) }

    /// Presents `message` in an alert and clears it on dismiss.
    func errorAlert(_ message: Binding<String?>) -> some View {
        alert(
            "common.error.title",
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { if !$0 { message.wrappedValue = nil } }
            ),
            actions: { Button("common.ok", role: .cancel) {} },
            message: { Text(message.wrappedValue ?? "") }
        )
    }
}

/// Small coloured capsule showing a member's role.
struct RoleBadge: View {
    let role: MemberRole

    var body: some View {
        Text(role.label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
            .accessibilityLabel(Text("role.accessibility \(role.label)"))
    }

    private var color: Color {
        switch role {
        case .admin: .orange
        case .adult: .teal
        case .child: .purple
        }
    }
}

/// Round initials avatar.
struct InitialsAvatar: View {
    let name: String
    @ScaledMetric(relativeTo: .headline) private var size: CGFloat = 40

    var body: some View {
        Text(initials)
            .font(.headline)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color.accentColor.gradient, in: Circle())
            .accessibilityHidden(true)
    }

    private var initials: String {
        let parts = name.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first.map(String.init) }.joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }
}

enum RelativeTime {
    /// "Just now", "5 minutes ago", "2 days ago".
    static func string(for date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 60 { return String(localized: "time.justNow") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
