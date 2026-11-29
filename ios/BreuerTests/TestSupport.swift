import Foundation

enum TestDates {
    static let utc = TimeZone(identifier: "UTC")!

    static var gregorianUTC: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }

    /// Noon UTC on the given Gregorian day (far from any day boundary).
    static func noon(_ year: Int, _ month: Int, _ day: Int) -> Date {
        date(year, month, day, hour: 12)
    }

    static func date(_ year: Int, _ month: Int, _ day: Int, hour: Int, minute: Int = 0) -> Date {
        gregorianUTC.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
}
