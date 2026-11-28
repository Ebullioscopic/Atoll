/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import Foundation

/// The month the Home tab draws, laid out the way the macOS calendar widget
/// lays it out: weeks as rows starting on the locale's first weekday, with
/// blanks before the 1st and after the last day.
///
/// Pure data, so the layout -- first weekday, five or six rows, the turn of a
/// month or a year -- is tested without a view.
struct HomeMonthGrid: Equatable {
    /// One row per week, seven cells each; nil cells are the blanks.
    let weeks: [[Int?]]
    /// Very short weekday symbols ("S", "M", ...) in column order.
    let weekdaySymbols: [String]
    /// Columns that fall on the locale's weekend.
    let weekendColumns: Set<Int>
    /// Today's day of the month.
    let today: Int
    /// Start of the 1st of the month.
    let monthStart: Date
    /// Start of the 1st of the next month.
    let monthEnd: Date

    init(containing date: Date, calendar: Calendar) {
        let monthStart = calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
        let dayCount = calendar.range(of: .day, in: .month, for: monthStart)?.count ?? 30
        let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) ?? monthStart

        // Column of the 1st: how many weekdays it sits after the first one.
        let firstWeekday = calendar.firstWeekday
        let weekdayOfFirst = calendar.component(.weekday, from: monthStart)
        let leadingBlanks = (weekdayOfFirst - firstWeekday + 7) % 7

        var cells: [Int?] = Array(repeating: nil, count: leadingBlanks)
        cells.append(contentsOf: (1...dayCount).map { Optional($0) })
        let trailingBlanks = (7 - cells.count % 7) % 7
        cells.append(contentsOf: Array(repeating: nil, count: trailingBlanks))

        self.weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<($0 + 7)]) }

        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        self.weekdaySymbols = (0..<7).map { symbols[(firstWeekday - 1 + $0) % 7] }

        // The first seven days of the month cover every weekday once; their
        // columns say which columns are the weekend in this locale.
        var weekend = Set<Int>()
        for offset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: monthStart),
                  calendar.isDateInWeekend(day) else { continue }
            weekend.insert((leadingBlanks + offset) % 7)
        }
        self.weekendColumns = weekend

        self.today = calendar.component(.day, from: date)
        self.monthStart = monthStart
        self.monthEnd = monthEnd
    }

    /// The day-of-month numbers among `days` that fall inside this month.
    func daysOfMonth(in days: Set<Date>, calendar: Calendar) -> Set<Int> {
        Set(days.compactMap { day in
            guard day >= monthStart, day < monthEnd else { return nil }
            return calendar.component(.day, from: day)
        })
    }
}

/// How far through its year a day is, for the bar under the date on Home.
struct HomeYearProgress: Equatable {
    let year: Int
    /// 1 on January 1st.
    let dayOfYear: Int
    /// 365, or 366 in a leap year.
    let daysInYear: Int

    init(for date: Date, calendar: Calendar) {
        year = calendar.component(.year, from: date)
        dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        daysInYear = calendar.range(of: .day, in: .year, for: date)?.count ?? 365
    }

    /// Share of the year done by the end of today: 1 on December 31st.
    var fraction: Double {
        guard daysInYear > 0 else { return 0 }
        return min(max(Double(dayOfYear) / Double(daysInYear), 0), 1)
    }

    /// Whole percent, rounded the way the label shows it.
    var percent: Int { Int((fraction * 100).rounded()) }
}

/// Days touched by events, for the dots in the Home month.
enum HomeEventDays {
    /// Start of every day in `range` that one of `intervals` covers. An event
    /// that ends exactly at midnight, as an all-day event does, does not reach
    /// the next day; one that starts and ends at the same moment marks its day.
    static func days(
        covering intervals: [(start: Date, end: Date)],
        within range: DateInterval,
        calendar: Calendar
    ) -> Set<Date> {
        var days = Set<Date>()
        for interval in intervals {
            let isInstant = interval.end <= interval.start
            guard interval.start < range.end,
                  isInstant ? interval.start >= range.start : interval.end > range.start
            else { continue }
            let start = max(interval.start, range.start)
            let end = isInstant ? start : min(interval.end, range.end)

            var day = calendar.startOfDay(for: start)
            days.insert(day)
            while let next = calendar.date(byAdding: .day, value: 1, to: day), next < end {
                days.insert(next)
                day = next
            }
        }
        return days
    }
}
