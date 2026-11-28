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

import SwiftUI

/// Home's third column: the next hours, and the year's progress at its foot.
///
/// The hours come with the first column's weather (``LockScreenWeatherManager``'s
/// `homeForecast`), which that column fetches, and follow the clock from what
/// is cached, a minute at a time.
struct HomeForecastColumn: View {
    /// The day Home shows, for the year's progress.
    let date: Date
    @ObservedObject private var weatherManager = LockScreenWeatherManager.shared

    /// "Now" and the four slots after it.
    private let slotCount = 5
    private let hoursHeight: CGFloat = 62

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            content(at: timeline.date)
        }
    }

    private func content(at now: Date) -> some View {
        let forecast = weatherManager.homeForecast
        let hours = forecast?.upcomingHours(from: now, count: slotCount) ?? []

        return VStack(alignment: .leading, spacing: 0) {
            Text("Next hours")
                .textCase(.uppercase)
                .font(.system(size: 9.5, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(HomePalette.secondary)
                .lineLimit(1)
                .padding(.bottom, 6)

            Group {
                if hours.isEmpty {
                    // No location, no network, or a provider with no hourly
                    // forecast: a quiet line in the same room.
                    Text("No forecast")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HomePalette.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    hoursRow(hours)
                }
            }
            .frame(height: hoursHeight)

            Spacer(minLength: 4)

            HomeYearProgressView(progress: HomeYearProgress(for: date, calendar: .current))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Next hours

    private func hoursRow(_ hours: [HomeForecastHour]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<slotCount, id: \.self) { index in
                Group {
                    if index < hours.count {
                        slot(hours[index], isNow: index == 0)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func slot(_ hour: HomeForecastHour, isNow: Bool) -> some View {
        // "Now" is the weather the first column shows, so the two agree, as
        // long as it was fetched in the current slot; once the clock moves
        // past that slot without a new fetch, the slot's forecast is fresher.
        // The rain chance is always the slot's.
        let current = isNow
            ? weatherManager.homeWeather.flatMap { $0.fetchedAt >= hour.start ? $0 : nil }
            : nil
        let symbolName = current?.symbolName ?? hour.symbolName
        let temperature = current?.temperature ?? hour.temperatureText

        return VStack(spacing: 3) {
            Group {
                if isNow {
                    Text("Now")
                } else {
                    Text(hour.start, format: .dateTime.hour())
                }
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(HomePalette.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            Image(systemName: symbolName)
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 15))
                .frame(height: 18)

            Text(verbatim: temperature)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)

            Group {
                if let chance = hour.precipitationChance, chance > HomeForecast.precipitationChanceThreshold {
                    Text(verbatim: "\(chance)%")
                } else {
                    Text(verbatim: " ")
                }
            }
            .font(.system(size: 9.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(HomePalette.eventDot)
            .lineLimit(1)
        }
    }
}
