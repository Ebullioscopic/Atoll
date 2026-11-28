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

/// The Home tab's next hours: reading them out of Open-Meteo and wttr.in, and
/// picking what is ahead of the clock from the cache.
final class HomeForecastTests: XCTestCase {
    private let saoPaulo = TimeZone(identifier: "America/Sao_Paulo")!

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = saoPaulo
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 11) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func hour(_ start: Date) -> HomeForecastHour {
        HomeForecastHour(start: start, temperature: 20, symbolName: "cloud.fill", precipitationChance: nil)
    }

    // MARK: - Open-Meteo

    private let openMeteoJSON = """
    {
      "timezone": "America/Sao_Paulo",
      "utc_offset_seconds": -10800,
      "current": {"time": "2026-11-28T22:15", "temperature_2m": 19.6, "weather_code": 0, "is_day": 0},
      "hourly": {
        "time": ["2026-11-28T22:00", "2026-11-28T23:00", "2026-11-29T00:00", "2026-11-29T01:00"],
        "temperature_2m": [19.6, null, 18.4, 17.5],
        "precipitation_probability": [80, 10, null, 35],
        "weather_code": [0, 3, 61, 2],
        "is_day": [0, 0, 0, 0]
      },
      "daily": {
        "time": ["2026-11-28", "2026-11-29"],
        "sunrise": ["2026-11-28T05:11", "2026-11-29T05:11"],
        "sunset": ["2026-11-28T18:37", "2026-11-29T18:38"]
      }
    }
    """

    func testOpenMeteoHoursAreReadInThePlacesTimeZone() throws {
        let forecast = try XCTUnwrap(HomeForecastParser.openMeteo(Data(openMeteoJSON.utf8)))
        XCTAssertEqual(forecast.slotLength, 3600)
        // The hour with no temperature is left out.
        XCTAssertEqual(forecast.hours.map(\.start), [date(28, 22), date(29, 0), date(29, 1)])
        XCTAssertEqual(forecast.hours.map(\.temperatureText), ["20°", "18°", "18°"])
        XCTAssertEqual(forecast.hours.map(\.precipitationChance), [80, nil, 35])
        // A clear night is the moon; rain stays rain.
        XCTAssertEqual(forecast.hours.map(\.symbolName), ["moon.stars.fill", "cloud.rain.fill", "cloud.moon.fill"])
    }

    func testOpenMeteoWithoutHourlyGivesNoForecast() {
        let json = #"{"timezone": "America/Sao_Paulo", "current": {"temperature_2m": 20}}"#
        XCTAssertNil(HomeForecastParser.openMeteo(Data(json.utf8)))
        XCTAssertNil(HomeForecastParser.openMeteo(Data("not json".utf8)))
    }

    // MARK: - wttr.in

    private let wttrJSON = """
    {
      "current_condition": [{"temp_C": "19", "temp_F": "66", "weatherCode": "113"}],
      "weather": [
        {
          "date": "2026-11-28",
          "astronomy": [{"sunrise": "05:11 AM", "sunset": "06:37 PM"}],
          "hourly": [
            {"time": "0", "tempC": "18", "tempF": "64", "weatherCode": "113", "chanceofrain": "0", "chanceofsnow": "0"},
            {"time": "1200", "tempC": "24", "tempF": "75", "weatherCode": "113", "chanceofrain": "10", "chanceofsnow": "0"},
            {"time": "2100", "tempC": "20", "tempF": "68", "weatherCode": "176", "chanceofrain": "38", "chanceofsnow": "45"}
          ]
        },
        {
          "date": "2026-11-29",
          "astronomy": [{"sunrise": "No sunrise", "sunset": "06:38 PM"}],
          "hourly": [
            {"time": "0", "tempC": "17", "tempF": "63", "weatherCode": "116", "chanceofrain": "70"}
          ]
        }
      ]
    }
    """

    func testWttrSlotsAreThreeHoursInTheGivenTimeZone() throws {
        let forecast = try XCTUnwrap(HomeForecastParser.wttr(Data(wttrJSON.utf8), usesMetric: true, timeZone: saoPaulo))
        XCTAssertEqual(forecast.slotLength, 3 * 3600)
        XCTAssertEqual(forecast.hours.map(\.start), [date(28, 0), date(28, 12), date(28, 21), date(29, 0)])
        XCTAssertEqual(forecast.hours.map(\.temperatureText), ["18°", "24°", "20°", "17°"])
        // Rain or snow, whichever is likelier.
        XCTAssertEqual(forecast.hours.map(\.precipitationChance), [0, 10, 45, 70])
        // Day or night from the day's sun; a day with no sunrise counts as day.
        XCTAssertEqual(
            forecast.hours.map(\.symbolName),
            ["moon.stars.fill", "sun.max.fill", "cloud.rain.fill", "cloud.sun.fill"]
        )
    }

    func testWttrFollowsTheTemperatureUnit() throws {
        let forecast = try XCTUnwrap(HomeForecastParser.wttr(Data(wttrJSON.utf8), usesMetric: false, timeZone: saoPaulo))
        XCTAssertEqual(forecast.hours.map(\.temperatureText), ["64°", "75°", "68°", "63°"])
    }

    func testWttrWithoutSlotsGivesNoForecast() {
        let json = #"{"current_condition": [], "weather": [{"date": "2026-11-28", "hourly": []}]}"#
        XCTAssertNil(HomeForecastParser.wttr(Data(json.utf8), usesMetric: true, timeZone: saoPaulo))
        XCTAssertNil(HomeForecastParser.wttr(Data(#"{"current_condition": []}"#.utf8), usesMetric: true, timeZone: saoPaulo))
    }

    // MARK: - Next hours

    private var hourlyAcrossMidnight: HomeForecast {
        let starts = [date(28, 20), date(28, 21), date(28, 22), date(28, 23), date(29, 0), date(29, 1), date(29, 2), date(29, 3)]
        return HomeForecast(hours: starts.map(hour), slotLength: 3600)
    }

    func testNextHoursStartWithTheSlotNowIsIn() {
        let starts = hourlyAcrossMidnight.upcomingHours(from: date(28, 20, 40), count: 5).map(\.start)
        XCTAssertEqual(starts, [date(28, 20), date(28, 21), date(28, 22), date(28, 23), date(29, 0)])
        // On the hour, that hour is now.
        XCTAssertEqual(hourlyAcrossMidnight.upcomingHours(from: date(28, 21), count: 1).map(\.start), [date(28, 21)])
    }

    func testNextHoursRunPastMidnight() {
        let starts = hourlyAcrossMidnight.upcomingHours(from: date(28, 22, 30), count: 5).map(\.start)
        XCTAssertEqual(starts, [date(28, 22), date(28, 23), date(29, 0), date(29, 1), date(29, 2)])
    }

    func testNextHoursMoveOnWithTheClockFromTheCache() {
        // The same cache an hour later: one slot on, nothing fetched.
        let later = hourlyAcrossMidnight.upcomingHours(from: date(28, 23, 30), count: 5).map(\.start)
        XCTAssertEqual(later.first, date(28, 23))
        // Near the end of the cache: what is left.
        XCTAssertEqual(hourlyAcrossMidnight.upcomingHours(from: date(29, 2, 10), count: 5).map(\.start), [date(29, 2), date(29, 3)])
    }

    func testNextHoursAreEmptyOutsideTheCache() {
        XCTAssertEqual(hourlyAcrossMidnight.upcomingHours(from: date(28, 19, 59), count: 5), [])
        XCTAssertEqual(hourlyAcrossMidnight.upcomingHours(from: date(29, 4), count: 5), [])
    }

    func testThreeHourSlotsCoverTheirWholeSpan() {
        let forecast = HomeForecast(hours: [date(28, 18), date(28, 21), date(29, 0), date(29, 3)].map(hour), slotLength: 3 * 3600)
        XCTAssertEqual(forecast.upcomingHours(from: date(28, 23, 30), count: 3).map(\.start), [date(28, 21), date(29, 0), date(29, 3)])
        XCTAssertEqual(forecast.upcomingHours(from: date(29, 6), count: 3), [])
    }

    // MARK: - Today's range

    func testRangePositionPlacesNowBetweenTheLowAndHigh() {
        XCTAssertEqual(HomeWeather.rangePosition(current: 24.5, low: 22, high: 27), 0.5)
        // Outside the day's range: the dot stays on the bar.
        XCTAssertEqual(HomeWeather.rangePosition(current: 29, low: 22, high: 27), 1)
        XCTAssertEqual(HomeWeather.rangePosition(current: 20, low: 22, high: 27), 0)
        // A flat day sits in the middle; a missing end hides the bar.
        XCTAssertEqual(HomeWeather.rangePosition(current: 22, low: 22, high: 22), 0.5)
        XCTAssertNil(HomeWeather.rangePosition(current: 22, low: nil, high: 27))
        XCTAssertNil(HomeWeather.rangePosition(current: 22, low: 27, high: 22))
    }
}
