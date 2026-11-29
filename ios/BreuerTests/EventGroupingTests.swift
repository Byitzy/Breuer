import XCTest
@testable import Breuer

final class EventGroupingTests: XCTestCase {
    private let familyId = UUID()

    private func event(_ title: String, _ start: Date, allDay: Bool = false) -> FamilyEvent {
        FamilyEvent(
            id: UUID(),
            familyId: familyId,
            title: title,
            description: "",
            location: "",
            startsAt: start,
            endsAt: nil,
            allDay: allDay,
            createdBy: nil,
            createdAt: start
        )
    }

    func testGroupsByLocalDayAscending() {
        let events = [
            event("Dinner", TestDates.date(2026, 12, 6, hour: 18)),
            event("Lunch", TestDates.date(2026, 12, 5, hour: 12)),
            event("Breakfast", TestDates.date(2026, 12, 6, hour: 8)),
        ]
        let days = EventGrouping.groupByDay(events, calendar: TestDates.gregorianUTC)

        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(days[0].day, TestDates.date(2026, 12, 5, hour: 0))
        XCTAssertEqual(days[0].events.map(\.title), ["Lunch"])
        XCTAssertEqual(days[1].day, TestDates.date(2026, 12, 6, hour: 0))
        XCTAssertEqual(days[1].events.map(\.title), ["Breakfast", "Dinner"])
    }

    func testAllDayEventsComeFirstOnTies() {
        let midnight = TestDates.date(2026, 12, 6, hour: 0)
        let days = EventGrouping.groupByDay(
            [event("Timed", midnight), event("Chanukah party", midnight, allDay: true)],
            calendar: TestDates.gregorianUTC
        )
        XCTAssertEqual(days.first?.events.map(\.title), ["Chanukah party", "Timed"])
    }

    func testGroupingRespectsTimeZone() {
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = TimeZone(identifier: "America/New_York")!
        // 02:00 UTC on Dec 6 is still Dec 5 in New York.
        let days = EventGrouping.groupByDay([event("Late", TestDates.date(2026, 12, 6, hour: 2))], calendar: newYork)
        XCTAssertEqual(newYork.component(.day, from: days[0].day), 5)
    }

    func testEmptyInput() {
        XCTAssertTrue(EventGrouping.groupByDay([], calendar: TestDates.gregorianUTC).isEmpty)
    }

    func testStartOfToday() {
        let now = TestDates.date(2026, 11, 29, hour: 15, minute: 42)
        XCTAssertEqual(
            EventGrouping.startOfToday(now: now, calendar: TestDates.gregorianUTC),
            TestDates.date(2026, 11, 29, hour: 0)
        )
    }

    func testAllDayRangeIsNormalisedToMidnight() {
        let range = EventGrouping.normalizedRange(
            start: TestDates.date(2026, 12, 5, hour: 14),
            end: TestDates.date(2026, 12, 7, hour: 9),
            allDay: true,
            calendar: TestDates.gregorianUTC
        )
        XCTAssertEqual(range.start, TestDates.date(2026, 12, 5, hour: 0))
        XCTAssertEqual(range.end, TestDates.date(2026, 12, 7, hour: 0))
    }

    func testTimedRangeIsUnchanged() {
        let start = TestDates.date(2026, 12, 5, hour: 14)
        let range = EventGrouping.normalizedRange(start: start, end: nil, allDay: false, calendar: TestDates.gregorianUTC)
        XCTAssertEqual(range.start, start)
        XCTAssertNil(range.end)
    }
}
