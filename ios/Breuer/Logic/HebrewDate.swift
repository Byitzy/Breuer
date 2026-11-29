import Foundation

/// How Hebrew-calendar dates are written.
enum HebrewDateStyle: Sendable, Equatable {
    /// "25 Kislev 5787" (transliterated month names, Arabic numerals).
    case transliterated
    /// "כ״ה כסלו תשפ״ז" (Hebrew script, Hebrew numerals, year without thousands).
    case hebrewScript

    /// Yiddish (and Hebrew) localizations use Hebrew script; everything else is transliterated.
    static func forLocalization(_ identifier: String?) -> HebrewDateStyle {
        guard let identifier = identifier?.lowercased() else { return .transliterated }
        if identifier == "yi" || identifier.hasPrefix("yi-") || identifier.hasPrefix("yi_") {
            return .hebrewScript
        }
        return .transliterated
    }

    /// Follows the language the app is currently running in.
    static var current: HebrewDateStyle {
        forLocalization(Bundle.main.preferredLocalizations.first)
    }
}

/// Hebrew numerals (gematria) as used for Hebrew dates.
enum HebrewNumerals {
    static let geresh: Character = "\u{05F3}"     // ׳
    static let gershayim: Character = "\u{05F4}"  // ״

    private static let hundreds: [(Int, Character)] = [(300, "ש"), (200, "ר"), (100, "ק")]
    private static let tens: [Character] = ["י", "כ", "ל", "מ", "נ", "ס", "ע", "פ", "צ"]
    private static let units: [Character] = ["א", "ב", "ג", "ד", "ה", "ו", "ז", "ח", "ט"]

    /// Letters only, no punctuation. 15 and 16 are written ט״ו / ט״ז (not י״ה / י״ו).
    static func letters(for number: Int) -> [Character] {
        guard number > 0 else { return [] }
        var n = number
        var result: [Character] = []
        while n >= 400 {
            result.append("ת")
            n -= 400
        }
        for (value, letter) in hundreds where n >= value {
            result.append(letter)
            n -= value
        }
        if n == 15 || n == 16 {
            result.append("ט")
            result.append(n == 15 ? "ו" : "ז")
            return result
        }
        if n >= 10 {
            result.append(tens[n / 10 - 1])
            n %= 10
        }
        if n > 0 {
            result.append(units[n - 1])
        }
        return result
    }

    /// Adds a geresh after a single letter (א׳) or gershayim before the last
    /// letter of a longer number (כ״ה, תשפ״ז).
    static func string(for number: Int) -> String {
        var chars = letters(for: number)
        switch chars.count {
        case 0:
            return ""
        case 1:
            chars.append(geresh)
        default:
            chars.insert(gershayim, at: chars.count - 1)
        }
        return String(chars)
    }

    /// Year without the thousands: 5787 → תשפ״ז.
    static func yearString(for year: Int) -> String {
        let withinMillennium = year % 1000
        return string(for: withinMillennium == 0 ? year / 1000 : withinMillennium)
    }
}

enum HebrewMonthNames {
    /// Leap years (13 months) in the 19-year Metonic cycle.
    static func isLeapYear(_ year: Int) -> Bool {
        ((7 * year) + 1) % 19 < 7
    }

    /// Hebrew-script month name for Foundation's Hebrew calendar month number
    /// (1 = Tishri … 6 = Adar I (leap years only), 7 = Adar / Adar II … 13 = Elul).
    static func hebrewScript(month: Int, year: Int) -> String {
        switch month {
        case 1: "תשרי"
        case 2: "חשון"
        case 3: "כסלו"
        case 4: "טבת"
        case 5: "שבט"
        case 6: "אדר א\u{05F3}"
        case 7: isLeapYear(year) ? "אדר ב\u{05F3}" : "אדר"
        case 8: "ניסן"
        case 9: "אייר"
        case 10: "סיון"
        case 11: "תמוז"
        case 12: "אב"
        case 13: "אלול"
        default: ""
        }
    }
}

/// Formats a date in the Hebrew calendar, using Foundation's built-in
/// `Calendar(identifier: .hebrew)` for the conversion.
///
/// Not `Sendable` (wraps a `DateFormatter`); create one per owner.
final class HebrewDateFormatter {
    let style: HebrewDateStyle
    private var hebrewCalendar: Calendar
    private let transliterated: DateFormatter

    init(style: HebrewDateStyle = .current, timeZone: TimeZone = .current) {
        self.style = style
        var calendar = Calendar(identifier: .hebrew)
        calendar.timeZone = timeZone
        self.hebrewCalendar = calendar

        let formatter = DateFormatter()
        formatter.calendar = calendar
        // Transliterated month names come from ICU/CLDR in English
        // ("Tishri", "Heshvan", "Kislev", "Adar I", "Adar II", …).
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = timeZone
        formatter.dateFormat = "d MMMM y"
        self.transliterated = formatter
    }

    func string(from date: Date) -> String {
        switch style {
        case .transliterated:
            return transliterated.string(from: date)
        case .hebrewScript:
            let parts = hebrewCalendar.dateComponents([.year, .month, .day], from: date)
            guard let year = parts.year, let month = parts.month, let day = parts.day else {
                return transliterated.string(from: date)
            }
            return [
                HebrewNumerals.string(for: day),
                HebrewMonthNames.hebrewScript(month: month, year: year),
                HebrewNumerals.yearString(for: year),
            ].joined(separator: " ")
        }
    }
}

/// Calendar day headers: "Sunday, December 6 · 26 Kislev 5787".
/// The Gregorian part follows the given (by default current) locale; the
/// Hebrew part follows the app language (Hebrew script when running in Yiddish).
final class DayHeaderFormatter {
    private let gregorian: DateFormatter
    private let hebrew: HebrewDateFormatter

    init(
        locale: Locale = .current,
        timeZone: TimeZone = .current,
        hebrewStyle: HebrewDateStyle = .current
    ) {
        let gregorian = DateFormatter()
        gregorian.calendar = Calendar(identifier: .gregorian)
        gregorian.locale = locale
        gregorian.timeZone = timeZone
        gregorian.setLocalizedDateFormatFromTemplate("EEEEMMMMd")
        self.gregorian = gregorian
        self.hebrew = HebrewDateFormatter(style: hebrewStyle, timeZone: timeZone)
    }

    func gregorianString(for date: Date) -> String {
        gregorian.string(from: date)
    }

    func hebrewString(for date: Date) -> String {
        hebrew.string(from: date)
    }

    func header(for date: Date) -> String {
        "\(gregorianString(for: date)) · \(hebrewString(for: date))"
    }
}
