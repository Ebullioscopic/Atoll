/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import XCTest
@testable import Atoll

/// The Home tab's month grid, year progress and event days.
final class HomeCalendarTests: XCTestCase {
    private func calendar(_ localeIdentifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: localeIdentifier)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12, in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    // MARK: - Month grid

    func testSundayFirstLocaleStartsTheWeekOnSunday() {
        let calendar = calendar("en_US")
        let grid = HomeMonthGrid(containing: date(2026, 11, 28, in: calendar), calendar: calendar)
        XCTAssertEqual(grid.weekdaySymbols, ["S", "M", "T", "W", "T", "F", "S"])
        XCTAssertEqual(grid.weekendColumns, [0, 6])
        // November 1st, 2026 is a Sunday: no blanks before it, five weeks.
        XCTAssertEqual(grid.weeks.first, [1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(grid.weeks.count, 5)
        XCTAssertEqual(grid.weeks.last, [29, 30, nil, nil, nil, nil, nil])
        XCTAssertEqual(grid.today, 28)
    }

    func testBrazilianPortugueseStartsOnSundayWithItsInitials() {
        let calendar = calendar("pt_BR")
        let grid = HomeMonthGrid(containing: date(2026, 11, 28, in: calendar), calendar: calendar)
        XCTAssertEqual(grid.weekdaySymbols, ["D", "S", "T", "Q", "Q", "S", "S"])
        XCTAssertEqual(grid.weekendColumns, [0, 6])
    }

    func testMondayFirstLocaleMovesTheSundayFirstToTheLastColumn() {
        let calendar = calendar("de_DE")
        XCTAssertEqual(calendar.firstWeekday, 2)
        let grid = HomeMonthGrid(containing: date(2026, 11, 28, in: calendar), calendar: calendar)
        XCTAssertEqual(grid.weekdaySymbols.first, "M")
        XCTAssertEqual(grid.weekendColumns, [5, 6])
        // The same November now needs six weeks: the 1st sits in the last column.
        XCTAssertEqual(grid.weeks.first, [nil, nil, nil, nil, nil, nil, 1])
        XCTAssertEqual(grid.weeks.count, 6)
        XCTAssertEqual(grid.weeks.last, [30, nil, nil, nil, nil, nil, nil])
    }

    func testAMonthStartingOnSaturdayTakesSixWeeks() {
        // August 2026: the 1st is a Saturday and the month has 31 days.
        let calendar = calendar("en_US")
        let grid = HomeMonthGrid(containing: date(2026, 8, 15, in: calendar), calendar: calendar)
        XCTAssertEqual(grid.weeks.count, 6)
        XCTAssertEqual(grid.weeks.first, [nil, nil, nil, nil, nil, nil, 1])
        XCTAssertEqual(grid.weeks.last, [30, 31, nil, nil, nil, nil, nil])
    }

    func testAFebruaryStartingOnTheFirstWeekdayTakesFourWeeks() {
        let calendar = calendar("en_US")
        let grid = HomeMonthGrid(containing: date(2026, 2, 10, in: calendar), calendar: calendar)
        XCTAssertEqual(grid.weeks.count, 4)
        XCTAssertEqual(grid.weeks.last, [22, 23, 24, 25, 26, 27, 28])
    }

    func testEveryWeekHasSevenCellsAndEveryDayAppearsOnce() {
        for localeIdentifier in ["en_US", "de_DE", "pt_BR", "ar_SA"] {
            let calendar = calendar(localeIdentifier)
            for month in 1...12 {
                let grid = HomeMonthGrid(containing: date(2028, month, 1, in: calendar), calendar: calendar)
                XCTAssertTrue(grid.weeks.allSatisfy { $0.count == 7 }, "\(localeIdentifier) \(month)")
                XCTAssertTrue((4...6).contains(grid.weeks.count), "\(localeIdentifier) \(month)")
                let days = grid.weeks.flatMap { $0 }.compactMap { $0 }
                let expected = calendar.range(of: .day, in: .month, for: date(2028, month, 1, in: calendar))!.count
                XCTAssertEqual(days, Array(1...expected), "\(localeIdentifier) \(month)")
            }
        }
    }

    func testTheGridTurnsOverAtTheEndOfTheMonthAndTheYear() {
        let calendar = calendar("en_US")
        let lastDay = HomeMonthGrid(containing: date(2026, 12, 31, hour: 23, in: calendar), calendar: calendar)
        let firstDay = HomeMonthGrid(containing: date(2027, 1, 1, hour: 0, in: calendar), calendar: calendar)

        XCTAssertEqual(lastDay.today, 31)
        XCTAssertEqual(lastDay.monthStart, date(2026, 12, 1, hour: 0, in: calendar))
        XCTAssertEqual(lastDay.monthEnd, date(2027, 1, 1, hour: 0, in: calendar))

        XCTAssertEqual(firstDay.today, 1)
        XCTAssertEqual(firstDay.monthStart, lastDay.monthEnd)
        // January 1st, 2027 is a Friday.
        XCTAssertEqual(firstDay.weeks.first, [nil, nil, nil, nil, nil, 1, 2])
    }

    func testDaysOfMonthKeepOnlyThisMonth() {
        let calendar = calendar("en_US")
        let grid = HomeMonthGrid(containing: date(2026, 11, 28, in: calendar), calendar: calendar)
        let days: Set<Date> = [
            date(2026, 10, 31, hour: 0, in: calendar),
            date(2026, 11, 1, hour: 0, in: calendar),
            date(2026, 11, 30, hour: 0, in: calendar),
            date(2026, 12, 1, hour: 0, in: calendar),
        ]
        XCTAssertEqual(grid.daysOfMonth(in: days, calendar: calendar), [1, 30])
    }

    // MARK: - Year progress

    func testYearProgressOnTheMockupsDay() {
        let calendar = calendar("pt_BR")
        let progress = HomeYearProgress(for: date(2026, 11, 28, in: calendar), calendar: calendar)
        XCTAssertEqual(progress.year, 2026)
        XCTAssertEqual(progress.dayOfYear, 332)
        XCTAssertEqual(progress.daysInYear, 365)
        XCTAssertEqual(progress.percent, 91)
    }

    func testYearProgressAtTheEdgesOfTheYear() {
        let calendar = calendar("en_US")
        let first = HomeYearProgress(for: date(2026, 1, 1, hour: 0, in: calendar), calendar: calendar)
        XCTAssertEqual(first.dayOfYear, 1)
        XCTAssertEqual(first.percent, 0)

        let last = HomeYearProgress(for: date(2026, 12, 31, hour: 23, in: calendar), calendar: calendar)
        XCTAssertEqual(last.dayOfYear, 365)
        XCTAssertEqual(last.fraction, 1)
        XCTAssertEqual(last.percent, 100)
    }

    func testYearProgressInALeapYear() {
        let calendar = calendar("en_US")
        let leapDay = HomeYearProgress(for: date(2028, 2, 29, in: calendar), calendar: calendar)
        XCTAssertEqual(leapDay.daysInYear, 366)
        XCTAssertEqual(leapDay.dayOfYear, 60)

        let march = HomeYearProgress(for: date(2028, 3, 1, in: calendar), calendar: calendar)
        XCTAssertEqual(march.dayOfYear, 61)

        let lastDay = HomeYearProgress(for: date(2028, 12, 31, in: calendar), calendar: calendar)
        XCTAssertEqual(lastDay.dayOfYear, 366)
        XCTAssertEqual(lastDay.percent, 100)

        // 2100 is not a leap year.
        XCTAssertEqual(HomeYearProgress(for: date(2100, 6, 1, in: calendar), calendar: calendar).daysInYear, 365)
    }

    // MARK: - Event days

    func testEventDaysMarkEachDayAnEventCovers() {
        let calendar = calendar("en_US")
        let month = DateInterval(
            start: date(2026, 11, 1, hour: 0, in: calendar),
            end: date(2026, 12, 1, hour: 0, in: calendar)
        )
        let intervals: [(start: Date, end: Date)] = [
            // All-day on the 4th: ends at midnight and does not reach the 5th.
            (date(2026, 11, 4, hour: 0, in: calendar), date(2026, 11, 5, hour: 0, in: calendar)),
            // From the evening of the 10th to the morning of the 12th.
            (date(2026, 11, 10, hour: 20, in: calendar), date(2026, 11, 12, hour: 9, in: calendar)),
            // An instant on the 20th.
            (date(2026, 11, 20, hour: 15, in: calendar), date(2026, 11, 20, hour: 15, in: calendar)),
            // Started in October, ends on the 2nd.
            (date(2026, 10, 30, hour: 9, in: calendar), date(2026, 11, 2, hour: 9, in: calendar)),
            // Starts on the 30th and runs into December.
            (date(2026, 11, 30, hour: 22, in: calendar), date(2026, 12, 2, hour: 9, in: calendar)),
            // Entirely outside: an all-day event on October 31st, ending at
            // November's first midnight, and one in December.
            (date(2026, 10, 31, hour: 0, in: calendar), date(2026, 11, 1, hour: 0, in: calendar)),
            (date(2026, 12, 3, hour: 9, in: calendar), date(2026, 12, 3, hour: 10, in: calendar)),
        ]
        let days = HomeEventDays.days(covering: intervals, within: month, calendar: calendar)
        let grid = HomeMonthGrid(containing: date(2026, 11, 15, in: calendar), calendar: calendar)
        XCTAssertEqual(grid.daysOfMonth(in: days, calendar: calendar), [1, 2, 4, 10, 11, 12, 20, 30])
        XCTAssertEqual(days.count, 8)
    }
}
