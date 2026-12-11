import XCTest
@testable import Atoll

final class CalendarDayNumberTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private func date(day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day))!
    }

    private func dayString(_ day: Int, locale: String) -> String {
        CalendarDayNumber.string(
            for: date(day: day),
            calendar: calendar,
            locale: Locale(identifier: locale)
        )
    }

    func testChineseAndJapaneseDropTheDaySuffix() {
        for locale in ["zh_Hans_CN", "ja_JP"] {
            XCTAssertEqual(dayString(1, locale: locale), "1", locale)
            XCTAssertEqual(dayString(25, locale: locale), "25", locale)
        }
    }

    func testKoreanDropsTheDaySuffix() {
        XCTAssertEqual(dayString(1, locale: "ko_KR"), "1")
        XCTAssertEqual(dayString(25, locale: "ko_KR"), "25")
    }

    func testLocalesWithoutASuffixAreUnchanged() {
        XCTAssertEqual(dayString(1, locale: "en_US"), "1")
        XCTAssertEqual(dayString(25, locale: "de_DE"), "25")
    }

    func testLocalizedDigitsArePreserved() {
        XCTAssertEqual(dayString(1, locale: "ar_SA"), "١")
        XCTAssertEqual(dayString(25, locale: "ar_SA"), "٢٥")
    }
}
