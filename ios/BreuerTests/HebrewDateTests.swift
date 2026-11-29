import XCTest
@testable import Breuer

final class HebrewDateTests: XCTestCase {
    private func english(_ date: Date) -> String {
        HebrewDateFormatter(style: .transliterated, timeZone: TestDates.utc).string(from: date)
    }

    private func hebrewScript(_ date: Date) -> String {
        HebrewDateFormatter(style: .hebrewScript, timeZone: TestDates.utc).string(from: date)
    }

    // MARK: Transliterated (English UI)

    func testRoshHashanah5787() {
        XCTAssertEqual(english(TestDates.noon(2026, 9, 12)), "1 Tishri 5787")
    }

    func testTwentyFifthKislev5787IsDecemberFifth() {
        XCTAssertEqual(english(TestDates.noon(2026, 12, 5)), "25 Kislev 5787")
        XCTAssertEqual(english(TestDates.noon(2026, 12, 4)), "24 Kislev 5787")
        XCTAssertEqual(english(TestDates.noon(2026, 12, 6)), "26 Kislev 5787")
    }

    func testAdarIIInLeapYear() {
        XCTAssertEqual(english(TestDates.noon(2024, 3, 24)), "14 Adar II 5784")
    }

    // MARK: Hebrew script (Yiddish UI)

    func testHebrewScriptTishri() {
        XCTAssertEqual(hebrewScript(TestDates.noon(2026, 9, 12)), "א׳ תשרי תשפ״ז")
    }

    func testHebrewScriptKislev() {
        XCTAssertEqual(hebrewScript(TestDates.noon(2026, 12, 5)), "כ״ה כסלו תשפ״ז")
    }

    func testHebrewScriptAdarII() {
        XCTAssertEqual(hebrewScript(TestDates.noon(2024, 3, 24)), "י״ד אדר ב׳ תשפ״ד")
    }

    func testHebrewScriptAdarIAndFifteen() {
        // 15 Adar I 5784
        XCTAssertEqual(hebrewScript(TestDates.noon(2024, 2, 24)), "ט״ו אדר א׳ תשפ״ד")
    }

    func testHebrewScriptSixteenNisan() {
        // 16 Nisan 5784
        XCTAssertEqual(hebrewScript(TestDates.noon(2024, 4, 24)), "ט״ז ניסן תשפ״ד")
    }

    func testHebrewScriptPlainAdarInNonLeapYear() {
        // 12 Adar 5786 (not a leap year)
        XCTAssertEqual(hebrewScript(TestDates.noon(2026, 3, 1)), "י״ב אדר תשפ״ו")
    }

    // MARK: Numerals

    func testNumerals() {
        XCTAssertEqual(HebrewNumerals.string(for: 1), "א׳")
        XCTAssertEqual(HebrewNumerals.string(for: 10), "י׳")
        XCTAssertEqual(HebrewNumerals.string(for: 11), "י״א")
        XCTAssertEqual(HebrewNumerals.string(for: 15), "ט״ו")
        XCTAssertEqual(HebrewNumerals.string(for: 16), "ט״ז")
        XCTAssertEqual(HebrewNumerals.string(for: 17), "י״ז")
        XCTAssertEqual(HebrewNumerals.string(for: 20), "כ׳")
        XCTAssertEqual(HebrewNumerals.string(for: 25), "כ״ה")
        XCTAssertEqual(HebrewNumerals.string(for: 30), "ל׳")
        XCTAssertEqual(HebrewNumerals.string(for: 115), "קט״ו")
    }

    func testYearWithoutThousands() {
        XCTAssertEqual(HebrewNumerals.yearString(for: 5787), "תשפ״ז")
        XCTAssertEqual(HebrewNumerals.yearString(for: 5784), "תשפ״ד")
        XCTAssertEqual(HebrewNumerals.yearString(for: 5800), "ת״ת")
    }

    func testLeapYears() {
        XCTAssertTrue(HebrewMonthNames.isLeapYear(5784))
        XCTAssertFalse(HebrewMonthNames.isLeapYear(5786))
        XCTAssertTrue(HebrewMonthNames.isLeapYear(5787))
    }

    // MARK: Style selection & headers

    func testStyleFollowsLocalization() {
        XCTAssertEqual(HebrewDateStyle.forLocalization("yi"), .hebrewScript)
        XCTAssertEqual(HebrewDateStyle.forLocalization("en"), .transliterated)
        XCTAssertEqual(HebrewDateStyle.forLocalization(nil), .transliterated)
    }

    func testDayHeaderInEnglish() {
        let formatter = DayHeaderFormatter(
            locale: Locale(identifier: "en_US"),
            timeZone: TestDates.utc,
            hebrewStyle: .transliterated
        )
        XCTAssertEqual(formatter.header(for: TestDates.noon(2026, 12, 6)), "Sunday, December 6 · 26 Kislev 5787")
    }
}
