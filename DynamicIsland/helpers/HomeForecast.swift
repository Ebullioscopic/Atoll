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

/// One slot of the Home tab's hourly forecast.
struct HomeForecastHour: Equatable {
    /// When the slot starts. It lasts the forecast's `slotLength`.
    let start: Date
    /// In the weather widget's temperature unit.
    let temperature: Double
    let symbolName: String
    /// 0-100, nil when the provider gives none for the slot.
    let precipitationChance: Int?

    /// "22°"
    var temperatureText: String { "\(Int(temperature.rounded()))°" }
}

/// The hourly forecast that came with Home's weather, in the same fetch and
/// the same cache. The slots are absolute dates, so the view picks what is
/// still ahead from the cache as the clock moves, without fetching again.
struct HomeForecast: Equatable {
    /// Sorted by start.
    let hours: [HomeForecastHour]
    /// How long each slot lasts: an hour on Open-Meteo, three on wttr.in.
    let slotLength: TimeInterval

    /// Rain chance at or under this is left out, as it is on the mockup.
    static let precipitationChanceThreshold = 20

    /// The slot `now` falls in, then the ones after it, `count` at most.
    /// Empty when the cache has run out or holds no slot for `now`.
    func upcomingHours(from now: Date, count: Int) -> [HomeForecastHour] {
        guard count > 0,
              let index = hours.lastIndex(where: { $0.start <= now }),
              now < hours[index].start.addingTimeInterval(slotLength)
        else { return [] }
        return Array(hours[index...].prefix(count))
    }
}

// MARK: - Parsing

/// Reads Home's forecast out of the responses the weather widget already
/// fetches.
enum HomeForecastParser {
    /// What Home asks Open-Meteo for, beside the current weather.
    static let openMeteoHourlyFields = "temperature_2m,precipitation_probability,weather_code,is_day"

    /// Open-Meteo's `hourly` block. Its times are local to the place
    /// (`timezone=auto`), and the response names that zone. Nil when it
    /// carries no hourly block.
    static func openMeteo(_ data: Data) -> HomeForecast? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let response = try? decoder.decode(OpenMeteoForecastBlocks.self, from: data),
              let hourly = response.hourly
        else { return nil }

        let timeZone = response.timezone.flatMap(TimeZone.init(identifier:))
            ?? response.utcOffsetSeconds.flatMap(TimeZone.init(secondsFromGMT:))
            ?? .current
        let parse = localTimeParser(format: "yyyy-MM-dd'T'HH:mm", timeZone: timeZone)

        var hours: [HomeForecastHour] = []
        for (index, time) in hourly.time.enumerated() {
            guard let start = parse(time),
                  let temperature = hourly.temperature2M?[safe: index] ?? nil
            else { continue }
            let code = (hourly.weatherCode?[safe: index] ?? nil) ?? 0
            let isDay = ((hourly.isDay?[safe: index] ?? nil) ?? 1) == 1
            let chance = (hourly.precipitationProbability?[safe: index] ?? nil).map { Int($0.rounded()) }
            hours.append(HomeForecastHour(
                start: start,
                temperature: temperature,
                symbolName: symbolAdjustedForDaylight(OpenMeteoSymbolMapper.mapping(for: code).symbol, isDaytime: isDay),
                precipitationChance: chance
            ))
        }

        return HomeForecast(hours: hours.sorted { $0.start < $1.start }, slotLength: 60 * 60)
    }

    /// wttr.in's `weather` days: eight three-hour slots each, with the day's
    /// sunrise and sunset to tell day icons from night ones. Its times are
    /// local to the place but the response names no zone, so they are read in `timeZone` (the Mac's, which is the
    /// place's unless a custom location sits in another zone). Nil when no
    /// day has slots.
    static func wttr(_ data: Data, usesMetric: Bool, timeZone: TimeZone = .current) -> HomeForecast? {
        guard let response = try? JSONDecoder().decode(WTTRForecastBlocks.self, from: data) else { return nil }
        let parseDay = localTimeParser(format: "yyyy-MM-dd", timeZone: timeZone)
        let parseSunTime = localTimeParser(format: "yyyy-MM-dd hh:mm a", timeZone: timeZone)

        var hours: [HomeForecastHour] = []
        for day in response.weather ?? [] {
            guard let midnight = parseDay(day.date) else { continue }
            // "No sunrise" and "No sunset" near the poles fail to parse; the
            // slots then keep their day icons.
            let sunrise = day.astronomy?.first?.sunrise.flatMap { parseSunTime("\(day.date) \($0)") }
            let sunset = day.astronomy?.first?.sunset.flatMap { parseSunTime("\(day.date) \($0)") }

            for slot in day.hourly ?? [] {
                // "0", "300" ... "2100": hours and minutes, as HMM.
                guard let hhmm = Int(slot.time),
                      let temperature = Double((usesMetric ? slot.tempC : slot.tempF) ?? "")
                else { continue }
                let start = midnight.addingTimeInterval(TimeInterval((hhmm / 100) * 3600 + (hhmm % 100) * 60))
                let middle = start.addingTimeInterval(90 * 60)
                let isDay: Bool = {
                    guard let sunrise, let sunset else { return true }
                    return sunrise <= middle && middle < sunset
                }()
                let chances = [slot.chanceofrain, slot.chanceofsnow].compactMap { value in value.flatMap { Int($0) } }
                hours.append(HomeForecastHour(
                    start: start,
                    temperature: temperature,
                    symbolName: symbolAdjustedForDaylight(
                        WeatherSymbolMapper.symbol(for: Int(slot.weatherCode ?? "") ?? 113),
                        isDaytime: isDay
                    ),
                    precipitationChance: chances.max()
                ))
            }
        }
        guard !hours.isEmpty else { return nil }

        return HomeForecast(hours: hours.sorted { $0.start < $1.start }, slotLength: 3 * 60 * 60)
    }

    private static func localTimeParser(format: String, timeZone: TimeZone) -> (String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return { formatter.date(from: $0) }
    }
}

private struct OpenMeteoForecastBlocks: Decodable {
    struct Hourly: Decodable {
        let time: [String]
        let temperature2M: [Double?]?
        let precipitationProbability: [Double?]?
        let weatherCode: [Int?]?
        let isDay: [Int?]?
    }

    let hourly: Hourly?
    let timezone: String?
    let utcOffsetSeconds: Int?
}

private struct WTTRForecastBlocks: Decodable {
    struct Day: Decodable {
        struct Astronomy: Decodable {
            let sunrise: String?
            let sunset: String?
        }

        struct Slot: Decodable {
            let time: String
            let tempC: String?
            let tempF: String?
            let weatherCode: String?
            let chanceofrain: String?
            let chanceofsnow: String?
        }

        let date: String
        let astronomy: [Astronomy]?
        let hourly: [Slot]?
    }

    let weather: [Day]?
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
