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

import AppKit
import Defaults
import EventKit
import SwiftUI

/// The day the Home tab shows. Moves on at midnight, after the Mac wakes, and
/// when the clock, time zone or locale changes, whether or not the notch is
/// open at the time, so an open Home turns the page by itself and a closed
/// one opens on the right day.
@MainActor
final class HomeDayClock: ObservableObject {
    static let shared = HomeDayClock()

    @Published private(set) var today = Date()

    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var midnightTimer: Timer?

    private init() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            .NSCalendarDayChanged,
            .NSSystemClockDidChange,
            .NSSystemTimeZoneDidChange,
            NSLocale.currentLocaleDidChangeNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in HomeDayClock.shared.refresh(force: true) }
            }
            observers.append((center, token))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let wake = workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in HomeDayClock.shared.refresh() }
        }
        observers.append((workspace, wake))
        scheduleMidnightTimer()
    }

    /// Picks up a new day. `force` republishes on the same day too, for a
    /// time zone or locale change that moves the grid without changing it.
    func refresh(force: Bool = false) {
        let now = Date()
        if force || !Calendar.current.isDate(now, inSameDayAs: today) {
            today = now
        }
        scheduleMidnightTimer()
    }

    /// Backs up `NSCalendarDayChanged` while the Mac is awake; a sleeping Mac
    /// catches up through the wake notification.
    private func scheduleMidnightTimer() {
        midnightTimer?.invalidate()
        let calendar = Calendar.current
        guard let midnight = calendar.nextDate(
            after: Date(),
            matching: DateComponents(hour: 0, minute: 0, second: 0),
            matchingPolicy: .nextTime
        ) else { return }
        let timer = Timer(fire: midnight.addingTimeInterval(1), interval: 0, repeats: false) { _ in
            Task { @MainActor in HomeDayClock.shared.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        midnightTimer = timer
    }
}

/// Colours of the macOS calendar widget, on the notch's black.
enum HomePalette {
    static let accent = Color(red: 1, green: 69 / 255, blue: 58 / 255)
    static let secondary = Color(red: 142 / 255, green: 142 / 255, blue: 147 / 255)
    static let track = Color.white.opacity(0.16)
    static let eventDot = Color(red: 100 / 255, green: 210 / 255, blue: 1)
    /// The calendar page under the day.
    static let page = Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
    /// Today's temperature range, from the low to the high.
    static let cool = Color(red: 100 / 255, green: 210 / 255, blue: 1)
    static let mild = Color(red: 1, green: 214 / 255, blue: 10 / 255)
    static let warm = Color(red: 1, green: 159 / 255, blue: 10 / 255)
}

private enum HomeDateFormat {
    static func formatter(_ pattern: String, sentenceCase: Bool = true) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.calendar = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = pattern
        if sentenceCase {
            // "sábado" -> "Sábado", "segunda-feira" -> "Segunda-feira".
            formatter.formattingContext = .beginningOfSentence
        }
        return formatter
    }

    static let weekday = formatter("EEEE")
    static let monthYear = formatter("LLLL y")
    static let month = formatter("LLLL", sentenceCase: false)
    private static let shortMonth = formatter("LLL", sentenceCase: false)

    /// "NOV" for the calendar page: the locale's short month, without the
    /// period some locales add ("nov.").
    static func monthAbbreviation(from date: Date) -> String {
        shortMonth.string(from: date)
            .replacingOccurrences(of: ".", with: "")
            .uppercased(with: .autoupdatingCurrent)
    }
}

// MARK: - Date and weather

/// Home's first column, weighted on a diagonal: the day as a calendar page at
/// the top left, and the weather at the foot, flush right, over today's range
/// and the place. The foot is level with the other columns' feet. The year's
/// progress sits at the third column's foot.
struct HomeDayColumn: View {
    let date: Date
    @ObservedObject private var weatherManager = LockScreenWeatherManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            dayHeader

            Spacer(minLength: 4)

            weather
        }
        .frame(width: HomeLayout.dayColumnWidth, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .task {
            await weatherManager.refreshForHome()
        }
    }

    /// A calendar page, after the Calendar app's icon, with the weekday in red
    /// and the month and year beside it.
    private var dayHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(spacing: 0) {
                Text(verbatim: HomeDateFormat.monthAbbreviation(from: date))
                    .font(.system(size: 8.5, weight: .heavy))
                    .tracking(0.5)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
                    .frame(height: 14)
                    .background(HomePalette.accent)
                Text(verbatim: "\(Calendar.current.component(.day, from: date))")
                    .font(.system(size: 24, weight: .bold))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: 46, height: 48)
            .background(HomePalette.page)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: HomeDateFormat.weekday.string(from: date))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HomePalette.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(verbatim: HomeDateFormat.monthYear.string(from: date))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HomePalette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    /// "Nublado" over "☁ 27°", flush right; then today's low and high around
    /// a bar with a dot at the temperature now, and the place. With no data,
    /// "--°" and the same rows, quietly empty, so nothing moves.
    @ViewBuilder
    private var weather: some View {
        let current = weatherManager.homeWeather
        VStack(alignment: .trailing, spacing: 0) {
            Text(verbatim: current?.condition ?? " ")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HomePalette.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: 13)

            HStack(alignment: .center, spacing: 6) {
                Image(systemName: current?.symbolName ?? "cloud")
                    .symbolRenderingMode(current == nil ? .monochrome : .multicolor)
                    .font(.system(size: 17))
                    .foregroundStyle(current == nil ? HomePalette.secondary : .white)
                Text(verbatim: current?.temperature ?? "--°")
                    .font(.system(size: 26, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(current == nil ? HomePalette.secondary : .white)
                    .fixedSize()
            }

            HomeTemperatureRangeView(weather: current)
                .padding(.top, 4)

            Text(verbatim: current?.locationName ?? " ")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(HomePalette.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 13)
                .padding(.top, 3)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// "22° ━━━●━ 27°": today's low and high around a bar, with a dot at the
/// temperature now. Kept at its height, empty, when the range is missing.
private struct HomeTemperatureRangeView: View {
    let weather: HomeWeather?

    var body: some View {
        HStack(spacing: 6) {
            if let weather, let low = weather.low, let high = weather.high, let position = weather.rangePosition {
                Text(verbatim: low)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(LinearGradient(
                                colors: [HomePalette.cool, HomePalette.mild, HomePalette.warm],
                                startPoint: .leading,
                                endPoint: .trailing
                            ))
                            .frame(height: 4)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(Color.black, lineWidth: 2))
                            .offset(x: (geometry.size.width - 8) * position)
                    }
                    .frame(maxHeight: .infinity)
                }
                Text(verbatim: high)
            } else {
                Color.clear
            }
        }
        .font(.system(size: 10, weight: .semibold))
        .monospacedDigit()
        .foregroundStyle(HomePalette.secondary)
        .frame(height: 12)
    }
}

/// "2026" and "91% · day 332", with a thin bar under them, at the foot of
/// Home's third column.
struct HomeYearProgressView: View {
    let progress: HomeYearProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                Text(verbatim: "\(progress.year)")
                Spacer(minLength: 6)
                Text(verbatim: "\(progress.percent)% · ")
                Text("day \(progress.dayOfYear)")
            }
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(HomePalette.secondary)
            .lineLimit(1)
            .monospacedDigit()

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(HomePalette.track)
                    Capsule().fill(Color.white)
                        .frame(width: geometry.size.width * progress.fraction)
                }
            }
            .frame(height: 4)
        }
    }
}

// MARK: - Month

/// Home's month, after the macOS calendar widget: the month's name in red,
/// the weekday initials, the days in a grid starting on the locale's first
/// weekday, today in a red circle and the weekend in grey. Event dots only
/// with "Show event dots" on.
///
/// The rows share the column's height, so a six-week month fits the standard
/// notch without scrolling or growing it.
struct HomeMonthColumn: View {
    let date: Date
    @Default(.showHomeCalendarEventDots) private var showsEventDots
    @Default(.hideAllDayEvents) private var hideAllDayEvents

    @State private var eventDays: Set<Int> = []
    @State private var eventDaysMonth: Date?
    /// Bumped when the calendar store, its access or the selected calendars
    /// change, to load the dots again.
    @State private var eventReloadToken = 0

    /// Rows stop growing past this, so a five-week month keeps the widget's
    /// spacing instead of stretching to the bottom of the notch.
    private let maximumRowHeight: CGFloat = 19

    var body: some View {
        let calendar = Calendar.current
        let grid = HomeMonthGrid(containing: date, calendar: calendar)

        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: HomeDateFormat.month.string(from: date).uppercased(with: .autoupdatingCurrent))
                .font(.system(size: 10, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(HomePalette.accent)
                .lineLimit(1)

            GeometryReader { geometry in
                let rowHeight = min(maximumRowHeight, geometry.size.height / CGFloat(grid.weeks.count + 1))
                let cellWidth = geometry.size.width / 7
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { column in
                            Text(verbatim: grid.weekdaySymbols[column])
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(HomePalette.secondary)
                                .frame(width: cellWidth, height: rowHeight)
                        }
                    }
                    ForEach(grid.weeks.indices, id: \.self) { week in
                        HStack(spacing: 0) {
                            ForEach(0..<7, id: \.self) { column in
                                dayCell(
                                    grid.weeks[week][column],
                                    isWeekend: grid.weekendColumns.contains(column),
                                    today: grid.today,
                                    width: cellWidth,
                                    height: rowHeight
                                )
                            }
                        }
                    }
                }
            }
        }
        .frame(width: HomeLayout.monthColumnWidth, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .task(id: EventDotsKey(
            month: grid.monthStart,
            enabled: showsEventDots,
            hidesAllDay: hideAllDayEvents,
            token: eventReloadToken
        )) {
            await loadEventDays(for: grid)
        }
        // The calendar store, its access and the calendars chosen in settings.
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            reloadEventDays()
        }
        .onReceive(CalendarManager.shared.$calendarAuthorizationStatus.dropFirst()) { _ in
            reloadEventDays()
        }
        .onReceive(CalendarManager.shared.$selectedCalendarIDs.dropFirst()) { _ in
            reloadEventDays()
        }
    }

    private func reloadEventDays() {
        if showsEventDots { eventReloadToken &+= 1 }
    }

    private struct EventDotsKey: Equatable {
        let month: Date
        let enabled: Bool
        let hidesAllDay: Bool
        let token: Int
    }

    private func loadEventDays(for grid: HomeMonthGrid) async {
        guard showsEventDots else {
            eventDays = []
            eventDaysMonth = nil
            return
        }
        let range = DateInterval(start: grid.monthStart, end: grid.monthEnd)
        let days = await CalendarManager.shared.eventDays(in: range)
        guard !Task.isCancelled else { return }
        eventDays = grid.daysOfMonth(in: days, calendar: .current)
        eventDaysMonth = grid.monthStart
    }

    @ViewBuilder
    private func dayCell(_ day: Int?, isWeekend: Bool, today: Int, width: CGFloat, height: CGFloat) -> some View {
        if let day {
            let isToday = day == today
            let hasEvent = showsEventDots && eventDaysMonth != nil && eventDays.contains(day)
            let diameter = max(0, min(width, height) - 1)
            Text(verbatim: "\(day)")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isToday ? Color.white : (isWeekend ? HomePalette.secondary : Color.white))
                .frame(width: diameter, height: diameter)
                .background {
                    if isToday {
                        Circle().fill(HomePalette.accent)
                    }
                }
                .overlay(alignment: .bottom) {
                    if hasEvent {
                        Circle()
                            .fill(isToday ? Color.white : HomePalette.eventDot)
                            .frame(width: 3, height: 3)
                            .offset(y: isToday ? -1.5 : 0.5)
                    }
                }
                .frame(width: width, height: height)
        } else {
            Color.clear
                .frame(width: width, height: height)
        }
    }
}
