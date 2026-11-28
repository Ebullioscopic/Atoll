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
import Defaults
import CoreLocation
import Combine

@MainActor
final class LockScreenWeatherManager: ObservableObject {
    static let shared = LockScreenWeatherManager()

    @Published private(set) var snapshot: LockScreenWeatherSnapshot?
    /// What the Home tab shows. Kept apart from `snapshot`, which belongs to
    /// the lock screen widget and carries no weather while that widget is off;
    /// Home shows weather either way.
    @Published private(set) var homeWeather: HomeWeather?
    /// The next hours for Home's third column, from the same
    /// fetch and cache as `homeWeather`. Nil when the provider sent none.
    @Published private(set) var homeForecast: HomeForecast?

    private let provider = LockScreenWeatherProvider()
    private let locationProvider = LockScreenWeatherLocationProvider()
    private var lastFetchDate: Date?
    private var latestWeatherPayload: LockScreenWeatherSnapshot?
    /// The location `latestWeatherPayload` was fetched for, nil when the
    /// provider placed it itself.
    private var latestWeatherLocation: CLLocation?
    private var cancellables = Set<AnyCancellable>()
    /// Set once Home has asked for weather, so settings changes refetch it
    /// even while the lock screen widget, which refetches on its own, is off.
    private var homeWeatherRequested = false
    private var isFetchingHomeWeather = false
    /// Bumped when a unit, provider or location change makes weather already
    /// on its way wrong, so that fetch is dropped instead of cached.
    private var weatherSettingsGeneration = 0
    private var geocodedLocality: (location: CLLocation, name: String)?

    private init() {
        observeAccessoryChanges()
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.locationProvider.prepareAuthorization()
            _ = await self.refresh(force: true)
        }
    }

    func prepareLocationAccess() {
        guard !Self.usesCustomLocation else { return }
        locationProvider.prepareAuthorization()
    }

    // MARK: - Custom location (#934)

    struct CustomLocation: Equatable {
        let name: String
        let latitude: Double
        let longitude: Double
    }

    /// A city set in settings, used instead of Location Services (for example on
    /// a Mac with no Wi-Fi, where Core Location can't find a position).
    static var customLocation: CustomLocation? {
        guard Defaults[.lockScreenWeatherUsesCustomLocation],
              let latitude = Defaults[.lockScreenWeatherCustomLatitude],
              let longitude = Defaults[.lockScreenWeatherCustomLongitude]
        else { return nil }
        return CustomLocation(name: Defaults[.lockScreenWeatherCustomLocationName], latitude: latitude, longitude: longitude)
    }

    private static var usesCustomLocation: Bool {
        Defaults[.lockScreenWeatherUsesCustomLocation]
    }

    /// Looks the city up with Open-Meteo's geocoding service and stores the first
    /// match. Only called when the user submits a city in settings.
    func setCustomLocation(named query: String) async -> CustomLocation? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let location = try? await provider.geocode(city: trimmed)
        else { return nil }

        Defaults[.lockScreenWeatherCustomLocationName] = location.name
        Defaults[.lockScreenWeatherCustomLatitude] = location.latitude
        Defaults[.lockScreenWeatherCustomLongitude] = location.longitude
        latestWeatherPayload = nil
        await refreshAfterWeatherSettingChange()
        return location
    }

    private func weatherLocation() async -> CLLocation? {
        if Self.usesCustomLocation {
            guard let custom = Self.customLocation else { return nil }
            return CLLocation(latitude: custom.latitude, longitude: custom.longitude)
        }
        return await locationProvider.currentLocation()
    }

    func showWeatherWidget() {
        guard Defaults[.enableLockScreenWeatherWidget] else {
            if let accessorySnapshot = makeSnapshotWithoutWeather() {
                snapshot = accessorySnapshot
                deliver(accessorySnapshot, forceShow: true)
            } else {
                LockScreenWeatherPanelManager.shared.hide()
            }
            return
        }

        prepareLocationAccess()
        let existingSnapshot = snapshot
        let hadSnapshot = existingSnapshot != nil
        var cachedSnapshot = existingSnapshot

        if cachedSnapshot == nil, let payload = latestWeatherPayload {
            let derivedSnapshot = makeSnapshot(from: payload)
            snapshot = derivedSnapshot
            cachedSnapshot = derivedSnapshot
        }

        if let cachedSnapshot {
            deliver(cachedSnapshot, forceShow: true)
        }

        let needsForceShowOnRefresh = cachedSnapshot == nil
        let shouldForceRefresh = !hadSnapshot

        Task { @MainActor [weak self] in
            guard let self else { return }
            let refreshedSnapshot = await self.refresh(force: shouldForceRefresh)

            guard LockScreenManager.shared.currentLockStatus else { return }

            if let refreshedSnapshot {
                self.deliver(refreshedSnapshot, forceShow: needsForceShowOnRefresh)
            } else if needsForceShowOnRefresh {
                LockScreenWeatherPanelManager.shared.hide()
            }
        }
    }

    func hideWeatherWidget() {
        LockScreenWeatherPanelManager.shared.hide()
    }

    @discardableResult
    func refresh(force: Bool = false) async -> LockScreenWeatherSnapshot? {
        NSLog("LockScreenWeatherManager: refresh requested (force=%@)", force ? "true" : "false")
        guard Defaults[.enableLockScreenWeatherWidget] else {
            // No location or network access while weather is off.
            let accessorySnapshot = makeSnapshotWithoutWeather()
            snapshot = accessorySnapshot
            if let accessorySnapshot {
                deliver(accessorySnapshot, forceShow: false)
            }
            return accessorySnapshot
        }
        let interval = Defaults[.lockScreenWeatherRefreshInterval]
        if !force, let lastFetchDate, Date().timeIntervalSince(lastFetchDate) < interval {
            let remaining = interval - Date().timeIntervalSince(lastFetchDate)
            NSLog("LockScreenWeatherManager: skipping refresh (%.0f s remaining until next fetch)", max(remaining, 0))
            if let payload = latestWeatherPayload {
                if Defaults[.lockScreenBatteryShowsBluetooth] {
                    BluetoothAudioManager.shared.refreshConnectedDeviceBatteries()
                }
                let snapshot = makeSnapshot(from: payload)
                self.snapshot = snapshot
                deliver(snapshot, forceShow: false)
                return snapshot
            } else if let snapshot = snapshot {
                deliver(snapshot, forceShow: false)
                return snapshot
            }
            return snapshot
        }

        do {
            let payload = try await fetchAndStoreWeather()
            if Defaults[.lockScreenBatteryShowsBluetooth] {
                BluetoothAudioManager.shared.refreshConnectedDeviceBatteries()
            }
            let snapshot = makeSnapshot(from: payload)
            self.snapshot = snapshot
            deliver(snapshot, forceShow: false)
            NSLog("LockScreenWeatherManager: weather refresh succeeded")
            return snapshot
        } catch {
            NSLog("LockScreenWeatherManager: failed to fetch weather - \(error.localizedDescription)")

            let providerSource = Defaults[.lockScreenWeatherProviderSource]
            let showsCharging = Defaults[.lockScreenBatteryShowsCharging]
            let chargingInfo = showsCharging ? makeChargingInfo() : nil
            let showsBatteryGauge = Defaults[.lockScreenBatteryShowsBatteryGauge]
            let widgetStyle = Defaults[.lockScreenWeatherWidgetStyle]
            let batteryInfo = showsBatteryGauge ? makeBatteryGaugeInfo(isCharging: chargingInfo != nil, widgetStyle: widgetStyle) : nil
            let showsSunriseSetting = Defaults[.lockScreenWeatherShowsSunrise]
            let sunCycle = snapshot?.sunCycle
            let shouldShowSunrise = showsSunriseSetting && widgetStyle == .inline && sunCycle?.sunrise != nil
            let fallback = LockScreenWeatherSnapshot(
                temperatureText: snapshot?.temperatureText ?? "--",
                symbolName: snapshot?.symbolName ?? "cloud.fill",
                description: snapshot?.description ?? "",
                locationName: snapshot?.locationName,
                charging: chargingInfo,
                bluetooth: Defaults[.lockScreenBatteryShowsBluetooth] ? makeBluetoothInfo() : nil,
                battery: batteryInfo,
                showsLocation: snapshot?.showsLocation ?? false,
                airQuality: (providerSource.supportsAirQuality && Defaults[.lockScreenWeatherShowsAQI]) ? snapshot?.airQuality : nil,
                widgetStyle: widgetStyle,
                showsChargingPercentage: Defaults[.lockScreenBatteryShowsChargingPercentage],
                temperatureInfo: snapshot?.temperatureInfo,
                usesGaugeTint: Defaults[.lockScreenWeatherUsesGaugeTint],
                sunCycle: sunCycle,
                showsSunrise: shouldShowSunrise
            )

            self.snapshot = fallback
            deliver(fallback, forceShow: false)
            return fallback
        }
    }

    /// Fetches weather for the current location, keeps it as the latest
    /// payload for both the lock screen and Home, and refreshes Home's copy.
    private func fetchAndStoreWeather() async throws -> LockScreenWeatherSnapshot {
        let generation = weatherSettingsGeneration
        let location = await weatherLocation()
        let provider = Defaults[.lockScreenWeatherProviderSource]
        NSLog(
            "LockScreenWeatherManager: fetching weather from %@ (location %@)",
            provider.displayName,
            location != nil ? "available" : "missing"
        )
        let payload = try await fetchWeatherPayload(location: location)
        // Asked for under settings that have changed since: keep nothing.
        guard generation == weatherSettingsGeneration else { throw CancellationError() }
        latestWeatherPayload = payload
        latestWeatherLocation = location
        lastFetchDate = Date()
        await publishHomeWeather(from: payload, location: location)
        return payload
    }

    // MARK: - Home tab

    /// Weather for the Home tab, whether or not the lock screen widget is on.
    /// Shares the widget's cache and refresh interval, so opening Home does
    /// not fetch more often than the widget would; the unit, provider and
    /// custom location are the widget's settings.
    @MainActor
    func refreshForHome() async {
        homeWeatherRequested = true
        let interval = Defaults[.lockScreenWeatherRefreshInterval]
        if let payload = latestWeatherPayload,
           let lastFetchDate,
           Date().timeIntervalSince(lastFetchDate) < interval {
            if homeWeather == nil {
                await publishHomeWeather(from: payload, location: latestWeatherLocation)
            }
            return
        }

        guard !isFetchingHomeWeather else { return }
        isFetchingHomeWeather = true
        defer { isFetchingHomeWeather = false }
        prepareLocationAccess()
        var generation: Int
        repeat {
            // A settings change during the fetch drops its result; fetch again
            // under the new settings rather than leave Home empty.
            generation = weatherSettingsGeneration
            do {
                _ = try await fetchAndStoreWeather()
            } catch {
                // Home keeps what it had, or its quiet empty state.
                NSLog("LockScreenWeatherManager: Home weather fetch failed - \(error.localizedDescription)")
            }
        } while generation != weatherSettingsGeneration
    }

    /// A unit, provider or location change made the cached weather wrong
    /// (the caller has dropped `latestWeatherPayload`). The widget refetches
    /// for itself when it is on, and Home's copy comes along; with it off,
    /// Home refetches here, once Home has been opened.
    @MainActor
    private func refreshAfterWeatherSettingChange() async {
        // Made under the old setting: in the old unit, or for the old place.
        weatherSettingsGeneration &+= 1
        homeWeather = nil
        homeForecast = nil
        _ = await refresh(force: true)
        guard homeWeatherRequested, !Defaults[.enableLockScreenWeatherWidget] else { return }
        await refreshForHome()
    }

    @MainActor
    private func publishHomeWeather(from payload: LockScreenWeatherSnapshot, location: CLLocation?) async {
        let locationName = await homeLocationName(for: payload, location: location)
        let temperature = payload.temperatureInfo
        let weather = HomeWeather(
            symbolName: payload.symbolName,
            temperature: payload.temperatureText,
            // The providers report conditions in English; Home looks them up
            // in the string catalog so they follow the date's language.
            condition: Bundle.main.localizedString(forKey: payload.description, value: payload.description, table: nil),
            locationName: locationName,
            high: temperature?.displayMaximum.map { "\($0)°" },
            low: temperature?.displayMinimum.map { "\($0)°" },
            rangePosition: temperature.flatMap {
                HomeWeather.rangePosition(current: $0.current, low: $0.minimum, high: $0.maximum)
            },
            fetchedAt: lastFetchDate ?? Date()
        )
        if homeWeather != weather {
            homeWeather = weather
        }
        if homeForecast != payload.homeForecast {
            homeForecast = payload.homeForecast
        }
    }

    /// The place Home names: the custom location, the one the provider
    /// reported (wttr.in), or the town the location services fix falls in.
    /// Open-Meteo reports no place, so that last one is looked up, once per
    /// couple of kilometres moved.
    @MainActor
    private func homeLocationName(for payload: LockScreenWeatherSnapshot, location: CLLocation?) async -> String? {
        if let custom = Self.customLocation, !custom.name.isEmpty {
            return custom.name
        }
        if let name = payload.locationName, !name.isEmpty {
            return name
        }
        guard let location else { return nil }
        if let geocodedLocality, geocodedLocality.location.distance(from: location) < 2_000 {
            return geocodedLocality.name
        }
        let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first
        guard let name = placemark?.locality ?? placemark?.subAdministrativeArea ?? placemark?.administrativeArea,
              !name.isEmpty
        else { return nil }
        geocodedLocality = (location, name)
        return name
    }

    private func fetchWeatherPayload(location: CLLocation?) async throws -> LockScreenWeatherSnapshot {
        let primarySource = Defaults[.lockScreenWeatherProviderSource]

        do {
            return try await provider.fetchSnapshot(location: location, source: primarySource)
        } catch {
            if primarySource == .openMeteo {
                NSLog("LockScreenWeatherManager: Open Meteo fetch failed - %@. Falling back to wttr.in", error.localizedDescription)
                do {
                    return try await provider.fetchSnapshot(location: location, source: .wttr)
                } catch {
                    NSLog("LockScreenWeatherManager: wttr.in fallback also failed - %@", error.localizedDescription)
                    throw error
                }
            }
            throw error
        }
    }

    private func observeAccessoryChanges() {
        let bluetoothManager = BluetoothAudioManager.shared

        bluetoothManager.$connectedDevices
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleAccessoryUpdate(triggerBluetoothRefresh: false)
            }
            .store(in: &cancellables)

        bluetoothManager.$lastConnectedDevice
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleAccessoryUpdate(triggerBluetoothRefresh: false)
            }
            .store(in: &cancellables)

        let battery = BatteryStatusViewModel.shared
        let batteryPublishers: [AnyPublisher<Void, Never>] = [
            battery.$isCharging.map { _ in () }.eraseToAnyPublisher(),
            battery.$isPluggedIn.map { _ in () }.eraseToAnyPublisher(),
            battery.$timeToFullCharge.map { _ in () }.eraseToAnyPublisher()
        ]

        Publishers.MergeMany(batteryPublishers)
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] in
                self?.handleAccessoryUpdate(triggerBluetoothRefresh: false)
            }
            .store(in: &cancellables)

        let defaultsPublishers: [AnyPublisher<Void, Never>] = [
            Defaults.publisher(.lockScreenWeatherShowsLocation, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenBatteryShowsCharging, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenBatteryShowsChargingPercentage, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenBatteryShowsBluetooth, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenBatteryShowsBatteryGauge, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenBatteryUsesLaptopSymbol, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherShowsSunrise, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherWidgetStyle, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherTemperatureUnit, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherShowsAQI, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherUsesGaugeTint, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherProviderSource, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherAQIScale, options: [])
                .map { _ in () }.eraseToAnyPublisher()
        ]

        Publishers.MergeMany(defaultsPublishers)
            .sink { [weak self] in
                self?.handleAccessoryUpdate(triggerBluetoothRefresh: true)
            }
            .store(in: &cancellables)

        Defaults.publisher(.lockScreenWeatherProviderSource, options: [])
            .sink { [weak self] _ in
                guard let self else { return }
                self.latestWeatherPayload = nil
                Task { @MainActor in
                    NSLog("LockScreenWeatherManager: provider changed, forcing refresh")
                    await self.refreshAfterWeatherSettingChange()
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.lockScreenWeatherTemperatureUnit, options: [])
            .sink { [weak self] _ in
                guard let self else { return }
                self.latestWeatherPayload = nil
                Task { @MainActor in
                    NSLog("LockScreenWeatherManager: temperature unit changed, forcing refresh")
                    await self.refreshAfterWeatherSettingChange()
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.lockScreenWeatherUsesCustomLocation, options: [])
            .sink { [weak self] _ in
                guard let self else { return }
                self.latestWeatherPayload = nil
                Task { @MainActor in
                    self.prepareLocationAccess()
                    await self.refreshAfterWeatherSettingChange()
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.lockScreenWeatherAQIScale, options: [])
            .sink { [weak self] _ in
                guard let self else { return }
                self.latestWeatherPayload = nil
                Task { @MainActor in
                    NSLog("LockScreenWeatherManager: AQI scale changed, forcing refresh")
                    _ = await self.refresh(force: true)
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.enableLockScreenWeatherWidget, options: [])
            .sink { [weak self] change in
                guard let self else { return }
                Task { @MainActor in
                    if change.newValue {
                        NSLog("LockScreenWeatherManager: widget enabled, triggering refresh")
                        self.prepareLocationAccess()
                        _ = await self.refresh(force: true)
                    } else if LockScreenManager.shared.currentLockStatus {
                        self.showWeatherWidget()
                    } else {
                        LockScreenWeatherPanelManager.shared.hide()
                    }
                }
            }
            .store(in: &cancellables)
    }

    private func handleAccessoryUpdate(triggerBluetoothRefresh: Bool) {
        guard Defaults[.enableLockScreenWeatherWidget] else {
            if let accessorySnapshot = makeSnapshotWithoutWeather() {
                snapshot = accessorySnapshot
                deliver(accessorySnapshot, forceShow: false)
            }
            return
        }
        guard let payload = latestWeatherPayload else { return }

        if triggerBluetoothRefresh {
            BluetoothAudioManager.shared.refreshConnectedDeviceBatteries()
        }

        let snapshot = makeSnapshot(from: payload)
        self.snapshot = snapshot
        deliver(snapshot, forceShow: false)
    }

    private func deliver(_ snapshot: LockScreenWeatherSnapshot, forceShow: Bool) {
        guard LockScreenManager.shared.currentLockStatus else { return }

        if forceShow {
            LockScreenWeatherPanelManager.shared.show(with: snapshot)
        } else {
            LockScreenWeatherPanelManager.shared.update(with: snapshot)
        }
    }

    /// The battery, charging, Bluetooth, calendar and Focus parts of the status
    /// widget work without weather, so they stay visible when weather is off (#523).
    static func hasContentWithoutWeather() -> Bool {
        Defaults[.lockScreenBatteryShowsCharging]
            || Defaults[.lockScreenBatteryShowsBatteryGauge]
            || Defaults[.lockScreenBatteryShowsBluetooth]
            || Defaults[.lockScreenShowCalendarEvent]
            || Defaults[.enableLockScreenFocusWidget]
    }

    private func makeSnapshotWithoutWeather() -> LockScreenWeatherSnapshot? {
        guard Self.hasContentWithoutWeather() else { return nil }
        let placeholder = LockScreenWeatherSnapshot(
            temperatureText: "--",
            symbolName: "cloud.fill",
            description: "",
            locationName: nil,
            charging: nil,
            bluetooth: nil,
            battery: nil,
            showsLocation: false,
            airQuality: nil,
            widgetStyle: Defaults[.lockScreenWeatherWidgetStyle],
            showsChargingPercentage: false,
            temperatureInfo: nil,
            usesGaugeTint: false,
            sunCycle: nil,
            showsSunrise: false
        )
        var accessorySnapshot = makeSnapshot(from: placeholder)
        accessorySnapshot.showsWeather = false
        return accessorySnapshot
    }

    private func makeSnapshot(from payload: LockScreenWeatherSnapshot) -> LockScreenWeatherSnapshot {
        let customName = Self.customLocation?.name
        let locationName = (customName?.isEmpty == false) ? customName : payload.locationName
        let chargingInfo = Defaults[.lockScreenBatteryShowsCharging] ? makeChargingInfo() : nil
        let bluetoothInfo = Defaults[.lockScreenBatteryShowsBluetooth] ? makeBluetoothInfo() : nil
        let widgetStyle = Defaults[.lockScreenWeatherWidgetStyle]
        let shouldShowLocation = widgetStyle == .inline && Defaults[.lockScreenWeatherShowsLocation] && !(locationName?.isEmpty ?? true)
        let showsChargingPercentage = Defaults[.lockScreenBatteryShowsChargingPercentage]
        let providerSource = Defaults[.lockScreenWeatherProviderSource]
        let airQualityInfo = (Defaults[.lockScreenWeatherShowsAQI] && providerSource.supportsAirQuality) ? payload.airQuality : nil
        let batteryInfo = Defaults[.lockScreenBatteryShowsBatteryGauge] ? makeBatteryGaugeInfo(isCharging: chargingInfo != nil, widgetStyle: widgetStyle) : nil
        let usesGaugeTint = Defaults[.lockScreenWeatherUsesGaugeTint]
        let showsSunriseSetting = Defaults[.lockScreenWeatherShowsSunrise]
        let shouldShowSunrise = showsSunriseSetting && widgetStyle == .inline && payload.sunCycle?.sunrise != nil

        return LockScreenWeatherSnapshot(
            temperatureText: payload.temperatureText,
            symbolName: payload.symbolName,
            description: payload.description,
            locationName: locationName,
            charging: chargingInfo,
            bluetooth: bluetoothInfo,
            battery: batteryInfo,
            showsLocation: shouldShowLocation,
            airQuality: airQualityInfo,
            widgetStyle: widgetStyle,
            showsChargingPercentage: showsChargingPercentage,
            temperatureInfo: payload.temperatureInfo,
            usesGaugeTint: usesGaugeTint,
            sunCycle: payload.sunCycle,
            showsSunrise: shouldShowSunrise
        )
    }

    private func makeChargingInfo() -> LockScreenWeatherSnapshot.ChargingInfo? {
        let battery = BatteryStatusViewModel.shared
        let macStatus = MacBatteryManager.shared.currentStatus()

        let isPluggedIn = battery.isPluggedIn || battery.isCharging
        let isCharging = macStatus.isCharging || battery.isCharging

        guard isPluggedIn || isCharging else {
            return nil
        }

        let rawMinutes = macStatus.timeRemainingMinutes ?? (battery.timeToFullCharge > 0 ? battery.timeToFullCharge : nil)
        let remaining = (rawMinutes ?? 0) > 0 ? rawMinutes : nil

        let rawLevel = Int(round(Double(battery.levelBattery)))
        let clampedLevel = min(max(rawLevel, 0), 100)

        return LockScreenWeatherSnapshot.ChargingInfo(
            minutesRemaining: remaining,
            isCharging: isCharging,
            isPluggedIn: isPluggedIn,
            batteryLevel: isPluggedIn || isCharging ? clampedLevel : nil
        )
    }

    private func makeBatteryGaugeInfo(isCharging: Bool, widgetStyle: LockScreenWeatherWidgetStyle) -> LockScreenWeatherSnapshot.BatteryInfo? {
        guard !isCharging else { return nil }

        let battery = BatteryStatusViewModel.shared
        let rawLevel = Int(round(Double(battery.levelBattery)))
        let clampedLevel = min(max(rawLevel, 0), 100)

        guard clampedLevel >= 0 else { return nil }

        let usesLaptopSymbol = Defaults[.lockScreenBatteryUsesLaptopSymbol]

        return LockScreenWeatherSnapshot.BatteryInfo(
            batteryLevel: clampedLevel,
            usesLaptopSymbol: usesLaptopSymbol
        )
    }

    private func makeBluetoothInfo() -> LockScreenWeatherSnapshot.BluetoothInfo? {
        let manager = BluetoothAudioManager.shared

        guard manager.isBluetoothAudioConnected else {
            return nil
        }

        let device = manager.connectedDevices.last ?? manager.lastConnectedDevice

        guard let device else {
            return nil
        }

        guard let batteryLevel = device.batteryLevel else {
            return nil
        }

        return LockScreenWeatherSnapshot.BluetoothInfo(
            deviceName: device.name,
            batteryLevel: clampBluetoothBatteryLevel(batteryLevel),
            iconName: device.deviceType.sfSymbol
        )
    }

    private func clampBluetoothBatteryLevel(_ level: Int) -> Int {
        min(max(level, 0), 100)
    }
}

/// The weather the Home tab draws: now, the place, and today's range, in the
/// lock screen widget's temperature unit.
struct HomeWeather: Equatable {
    /// Now between today's low and high, 0 to 1: outside the range clamps to
    /// its end, a flat day sits in the middle, and a missing end gives nil.
    static func rangePosition(current: Double, low: Double?, high: Double?) -> Double? {
        guard let low, let high, high >= low else { return nil }
        guard high > low else { return 0.5 }
        return min(max((current - low) / (high - low), 0), 1)
    }

    let symbolName: String
    /// "22°"
    let temperature: String
    let condition: String
    let locationName: String?
    /// "28°"
    let high: String?
    let low: String?
    /// Where now falls between today's low (0) and high (1), for the dot on
    /// the range bar.
    let rangePosition: Double?
    /// When the provider was asked, so the forecast's "Now" can tell whether
    /// this is still the current slot's weather.
    let fetchedAt: Date
}

struct LockScreenWeatherSnapshot: Equatable {
    struct SunCycleInfo: Equatable {
        let sunrise: Date?
        let sunset: Date?
    }

    struct TemperatureInfo: Equatable {
        let current: Double
        let minimum: Double?
        let maximum: Double?
        let unitSymbol: String

        var displayMinimum: String? {
            guard let minimum else { return nil }
            return Self.formatted(value: minimum)
        }

        var displayMaximum: String? {
            guard let maximum else { return nil }
            return Self.formatted(value: maximum)
        }

        var displayCurrent: String {
            Self.formatted(value: current)
        }

        private static func formatted(value: Double) -> String {
            let rounded = Int(round(value))
            return "\(rounded)"
        }
    }

    struct ChargingInfo: Equatable {
        let minutesRemaining: Int?
        let isCharging: Bool
        let isPluggedIn: Bool
        let batteryLevel: Int?

        var iconName: String {
            if isCharging {
                return "bolt.fill"
            }
            if isPluggedIn {
                return "powerplug.portrait.fill"
            }
            return ""
        }
    }

    struct BluetoothInfo: Equatable {
        let deviceName: String
        let batteryLevel: Int
        let iconName: String
    }

    struct BatteryInfo: Equatable {
        let batteryLevel: Int
        let usesLaptopSymbol: Bool
    }

    struct AirQualityInfo: Equatable {
        enum Category: String, Equatable {
            case good
            case fair
            case moderate
            case unhealthyForSensitive
            case unhealthy
            case poor
            case veryPoor
            case veryUnhealthy
            case extremelyPoor
            case hazardous
            case unknown

            var displayName: String {
                switch self {
                case .good: return String(localized: "Good")
                case .fair: return String(localized: "Fair")
                case .moderate: return String(localized: "Moderate")
                case .unhealthyForSensitive: return String(localized: "Sensitive")
                case .unhealthy: return String(localized: "Unhealthy")
                case .poor: return String(localized: "Poor")
                case .veryPoor: return String(localized: "Very Poor")
                case .veryUnhealthy: return String(localized: "Very Unhealthy")
                case .extremelyPoor: return String(localized: "Extremely Poor")
                case .hazardous: return String(localized: "Hazardous")
                case .unknown: return String(localized: "Unknown")
                }
            }
        }

        let index: Int
        let category: Category
        let scale: LockScreenWeatherAirQualityScale
    }

    let temperatureText: String
    let symbolName: String
    let description: String
    let locationName: String?
    let charging: ChargingInfo?
    let bluetooth: BluetoothInfo?
    let battery: BatteryInfo?
    let showsLocation: Bool
    let airQuality: AirQualityInfo?
    let widgetStyle: LockScreenWeatherWidgetStyle
    let showsChargingPercentage: Bool
    let temperatureInfo: TemperatureInfo?
    let usesGaugeTint: Bool
    let sunCycle: SunCycleInfo?
    let showsSunrise: Bool
    /// False when only the battery/Bluetooth/calendar parts of the widget are
    /// enabled; the panel then hides the weather segments (#523).
    var showsWeather: Bool = true
    /// The next hours, for the Home tab only. Set on what
    /// the providers fetch; the lock screen's own snapshots leave it out.
    var homeForecast: HomeForecast? = nil
}

extension LockScreenWeatherSnapshot.AirQualityInfo.Category {
    init(index: Int, scale: LockScreenWeatherAirQualityScale) {
        switch scale {
        case .us:
            switch index {
            case ..<0:
                self = .unknown
            case 0...50:
                self = .good
            case 51...100:
                self = .moderate
            case 101...150:
                self = .unhealthyForSensitive
            case 151...200:
                self = .unhealthy
            case 201...300:
                self = .veryUnhealthy
            case 301...:
                self = .hazardous
            default:
                self = .unknown
            }
        case .european:
            switch index {
            case ..<0:
                self = .unknown
            case 0...20:
                self = .good
            case 21...40:
                self = .fair
            case 41...60:
                self = .moderate
            case 61...80:
                self = .poor
            case 81...100:
                self = .veryPoor
            case 101...:
                self = .extremelyPoor
            default:
                self = .unknown
            }
        }
    }
}

private actor LockScreenWeatherProvider {
    private let session: URLSession
    private let decoder: JSONDecoder

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        session = URLSession(configuration: configuration)
        decoder = JSONDecoder()
    }

    func fetchSnapshot(location: CLLocation?) async throws -> LockScreenWeatherSnapshot {
        let source = Defaults[.lockScreenWeatherProviderSource]
        return try await fetchSnapshot(location: location, source: source)
    }

    func fetchSnapshot(location: CLLocation?, source: LockScreenWeatherProviderSource) async throws -> LockScreenWeatherSnapshot {
        switch source {
        case .wttr:
            return try await fetchWttrSnapshot(location: location)
        case .openMeteo:
            guard let location else {
                return try await fetchWttrSnapshot(location: nil)
            }
            return try await fetchOpenMeteoSnapshot(location: location)
        }
    }

    func geocode(city: String) async throws -> LockScreenWeatherManager.CustomLocation? {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")
        components?.queryItems = [
            URLQueryItem(name: "name", value: city),
            URLQueryItem(name: "count", value: "1"),
            URLQueryItem(name: "language", value: Locale.current.language.languageCode?.identifier ?? "en"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components?.url else { throw WeatherProviderError.invalidURL }

        let (data, response) = try await session.data(from: url)
        guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
            throw WeatherProviderError.invalidResponse
        }

        guard let match = try decoder.decode(OpenMeteoGeocodingResponse.self, from: data).results?.first else {
            return nil
        }
        return LockScreenWeatherManager.CustomLocation(
            name: match.name,
            latitude: match.latitude,
            longitude: match.longitude
        )
    }

    private func fetchWttrSnapshot(location: CLLocation?) async throws -> LockScreenWeatherSnapshot {
        let locationSuffix: String
        if let coordinate = location?.coordinate {
            let lat = String(format: "%.4f", coordinate.latitude)
            let lon = String(format: "%.4f", coordinate.longitude)
            locationSuffix = "\(lat),\(lon)"
        } else {
            locationSuffix = ""
        }

        let query = "?format=j1&aqi=yes"
        let urlString = locationSuffix.isEmpty ? "https://wttr.in/\(query)" : "https://wttr.in/\(locationSuffix)\(query)"

        guard let url = URL(string: urlString) else {
            throw WeatherProviderError.invalidURL
        }

        let (data, response) = try await session.data(from: url)
        guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
            throw WeatherProviderError.invalidResponse
        }

        let payload = try decoder.decode(WTTRResponse.self, from: data)
        guard let condition = payload.currentCondition.first else {
            throw WeatherProviderError.noData
        }

        let unit = Defaults[.lockScreenWeatherTemperatureUnit]
        let usesMetric = unit.usesMetricSystem
        let rawTemperature = usesMetric ? condition.tempC : condition.tempF
        let temperatureValue = Double(rawTemperature) ?? 0
        let temperatureText = "\(Int(round(temperatureValue)))°"
        let unitSymbol = unit.symbol

        let forecast = payload.dailyWeather.first
        let minTempValue = forecast.flatMap { daily in
            let value = usesMetric ? daily.mintempC : daily.mintempF
            return value.flatMap(Double.init)
        }
        let maxTempValue = forecast.flatMap { daily in
            let value = usesMetric ? daily.maxtempC : daily.maxtempF
            return value.flatMap(Double.init)
        }

        let temperatureInfo = LockScreenWeatherSnapshot.TemperatureInfo(
            current: temperatureValue,
            minimum: minTempValue,
            maximum: maxTempValue,
            unitSymbol: unitSymbol
        )

        let code = Int(condition.weatherCode) ?? 113
        let isDaytime = condition.isDaytime ?? true
        let baseSymbol = WeatherSymbolMapper.symbol(for: code)
        let symbol = symbolAdjustedForDaylight(baseSymbol, isDaytime: isDaytime)
        let description = condition.localizedDescription

        let nearest = payload.nearestArea.first
        let locationName = nearest?.preferredName

        let airQualityInfo: LockScreenWeatherSnapshot.AirQualityInfo?
        if let index = condition.airQuality?.usIndexValue {
            let scale: LockScreenWeatherAirQualityScale = .us
            airQualityInfo = LockScreenWeatherSnapshot.AirQualityInfo(
                index: index,
                category: LockScreenWeatherSnapshot.AirQualityInfo.Category(index: index, scale: scale),
                scale: scale
            )
        } else {
            airQualityInfo = nil
        }

        var snapshot = LockScreenWeatherSnapshot(
            temperatureText: temperatureText,
            symbolName: symbol,
            description: description,
            locationName: locationName,
            charging: nil,
            bluetooth: nil,
            battery: nil,
            showsLocation: true,
            airQuality: airQualityInfo,
            widgetStyle: .inline,
            showsChargingPercentage: true,
            temperatureInfo: temperatureInfo,
            usesGaugeTint: true,
            sunCycle: nil,
            showsSunrise: false
        )
        // Home's three-hour slots, from the same response.
        snapshot.homeForecast = HomeForecastParser.wttr(data, usesMetric: usesMetric)
        return snapshot
    }

    private func fetchOpenMeteoSnapshot(location: CLLocation) async throws -> LockScreenWeatherSnapshot {
        let latitude = String(format: "%.4f", location.coordinate.latitude)
        let longitude = String(format: "%.4f", location.coordinate.longitude)

        let unit = Defaults[.lockScreenWeatherTemperatureUnit]
        let usesMetric = unit.usesMetricSystem
        var weatherComponents = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        var weatherQueryItems: [URLQueryItem] = [
            URLQueryItem(name: "latitude", value: latitude),
            URLQueryItem(name: "longitude", value: longitude),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day,pressure_msl"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,sunrise,sunset"),
            // Home's next hours, in the same call. Two days reach past
            // midnight whenever the fetch runs.
            URLQueryItem(name: "hourly", value: HomeForecastParser.openMeteoHourlyFields),
            URLQueryItem(name: "forecast_days", value: "2"),
            URLQueryItem(name: "timezone", value: "auto")
        ]

        if let temperatureUnitParameter = unit.openMeteoTemperatureParameter {
            weatherQueryItems.append(URLQueryItem(name: "temperature_unit", value: temperatureUnitParameter))
        }

        weatherComponents?.queryItems = weatherQueryItems

        guard let weatherURL = weatherComponents?.url else {
            throw WeatherProviderError.invalidURL
        }

        let (weatherData, weatherResponse) = try await session.data(from: weatherURL)
        guard let weatherHTTP = weatherResponse as? HTTPURLResponse, (200..<300).contains(weatherHTTP.statusCode) else {
            throw WeatherProviderError.invalidResponse
        }

        let weatherDecoder = JSONDecoder()
        weatherDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let weatherPayload = try weatherDecoder.decode(OpenMeteoForecastResponse.self, from: weatherData)
        guard let current = weatherPayload.current else {
            throw WeatherProviderError.noData
        }

        let temperatureValue = current.temperature2M ?? 0
        let temperatureText = "\(Int(round(temperatureValue)))°"
        let code = current.weatherCode ?? 0
        let mapping = OpenMeteoSymbolMapper.mapping(for: code)
        let isDaytime = (current.isDay ?? 1) == 1
        let symbolName = symbolAdjustedForDaylight(mapping.symbol, isDaytime: isDaytime)
        let unitSymbol = unit.symbol
        let minTempValue = weatherPayload.daily?.temperature2MMin?.first
        let maxTempValue = weatherPayload.daily?.temperature2MMax?.first
        let timezoneIdentifier = weatherPayload.timezone
        let utcOffsetSeconds = weatherPayload.utcOffsetSeconds
        let sunriseDate = nextSunEvent(from: weatherPayload.daily?.sunrise, timezoneIdentifier: timezoneIdentifier, offsetSeconds: utcOffsetSeconds)
        let sunsetDate = nextSunEvent(from: weatherPayload.daily?.sunset, timezoneIdentifier: timezoneIdentifier, offsetSeconds: utcOffsetSeconds)
        let sunCycle: LockScreenWeatherSnapshot.SunCycleInfo?
        if sunriseDate != nil || sunsetDate != nil {
            sunCycle = LockScreenWeatherSnapshot.SunCycleInfo(sunrise: sunriseDate, sunset: sunsetDate)
        } else {
            sunCycle = nil
        }

        let temperatureInfo = LockScreenWeatherSnapshot.TemperatureInfo(
            current: temperatureValue,
            minimum: minTempValue,
            maximum: maxTempValue,
            unitSymbol: unitSymbol
        )

        let selectedScale = Defaults[.lockScreenWeatherAQIScale]

        var airQualityInfo: LockScreenWeatherSnapshot.AirQualityInfo?
        if Defaults[.lockScreenWeatherShowsAQI] {
            airQualityInfo = try? await fetchOpenMeteoAirQuality(latitude: latitude, longitude: longitude, scale: selectedScale)
        }

        var snapshot = LockScreenWeatherSnapshot(
            temperatureText: temperatureText,
            symbolName: symbolName,
            description: mapping.description,
            locationName: nil,
            charging: nil,
            bluetooth: nil,
            battery: nil,
            showsLocation: true,
            airQuality: airQualityInfo,
            widgetStyle: .inline,
            showsChargingPercentage: true,
            temperatureInfo: temperatureInfo,
            usesGaugeTint: true,
            sunCycle: sunCycle,
            showsSunrise: false
        )
        snapshot.homeForecast = HomeForecastParser.openMeteo(weatherData)
        return snapshot
    }

    private func fetchOpenMeteoAirQuality(latitude: String, longitude: String, scale: LockScreenWeatherAirQualityScale) async throws -> LockScreenWeatherSnapshot.AirQualityInfo? {
        var airComponents = URLComponents(string: "https://air-quality-api.open-meteo.com/v1/air-quality")
        airComponents?.queryItems = [
            URLQueryItem(name: "latitude", value: latitude),
            URLQueryItem(name: "longitude", value: longitude),
            URLQueryItem(name: "current", value: scale.queryParameter),
            URLQueryItem(name: "timezone", value: "auto")
        ]

        guard let airURL = airComponents?.url else {
            throw WeatherProviderError.invalidURL
        }

        let (airData, airResponse) = try await session.data(from: airURL)
        guard let airHTTP = airResponse as? HTTPURLResponse, (200..<300).contains(airHTTP.statusCode) else {
            throw WeatherProviderError.invalidResponse
        }

        let airDecoder = JSONDecoder()
        airDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let airPayload = try airDecoder.decode(OpenMeteoAirQualityResponse.self, from: airData)
        guard let airCurrent = airPayload.current else {
            return nil
        }

        let rawValue: Double?
        switch scale {
        case .us:
            rawValue = airCurrent.usAqi
        case .european:
            rawValue = airCurrent.europeanAqi
        }

        guard let indexValue = rawValue else {
            return nil
        }

        let index = Int(round(indexValue))
        return LockScreenWeatherSnapshot.AirQualityInfo(
            index: index,
            category: LockScreenWeatherSnapshot.AirQualityInfo.Category(index: index, scale: scale),
            scale: scale
        )
    }

    private func nextSunEvent(from values: [String]?, timezoneIdentifier: String?, offsetSeconds: Int?) -> Date? {
        guard let values else { return nil }
        let now = Date()
        for value in values {
            if let date = parseLocalSunTime(value, timezoneIdentifier: timezoneIdentifier, offsetSeconds: offsetSeconds), date >= now {
                return date
            }
        }
        guard let fallbackValue = values.last else { return nil }
        return parseLocalSunTime(fallbackValue, timezoneIdentifier: timezoneIdentifier, offsetSeconds: offsetSeconds)
    }

    private func parseLocalSunTime(_ value: String, timezoneIdentifier: String?, offsetSeconds: Int?) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        if let identifier = timezoneIdentifier, let timeZone = TimeZone(identifier: identifier) {
            formatter.timeZone = timeZone
        } else if let offset = offsetSeconds, let timeZone = TimeZone(secondsFromGMT: offset) {
            formatter.timeZone = timeZone
        }
        return formatter.date(from: value)
    }
}

private struct OpenMeteoGeocodingResponse: Decodable {
    struct Result: Decodable {
        let name: String
        let latitude: Double
        let longitude: Double
    }

    let results: [Result]?
}

enum WeatherProviderError: Error {
    case invalidURL
    case invalidResponse
    case noData
}

private struct WTTRResponse: Decodable {
    let current_condition: [WTTRCurrentCondition]
    let nearest_area: [WTTRNearestArea]?
    let weather: [WTTRDailyWeather]?

    var currentCondition: [WTTRCurrentCondition] { current_condition }
    var nearestArea: [WTTRNearestArea] { nearest_area ?? [] }
    var dailyWeather: [WTTRDailyWeather] { weather ?? [] }
}

private struct WTTRCurrentCondition: Decodable {
    private enum CodingKeys: String, CodingKey {
        case tempC = "temp_C"
        case tempF = "temp_F"
        case weatherCode
        case weatherDesc
        case langEn = "lang_en"
        case pressure = "pressure"
        case pressureInches = "pressureInches"
        case airQuality = "air_quality"
        case isday = "isday"
    }

    let tempC: String
    let tempF: String
    let weatherCode: String
    let weatherDesc: [WTTRTextValue]?
    let langEn: [WTTRTextValue]?
    let pressure: String?
    let pressureInches: String?
    let airQuality: WTTRAirQuality?
    let isday: String?

    var localizedDescription: String {
        if let english = langEn?.first?.value, !english.isEmpty {
            return english
        }
        if let desc = weatherDesc?.first?.value, !desc.isEmpty {
            return desc
        }
        return ""
    }

    var isDaytime: Bool? {
        guard let isday else { return nil }
        let normalized = isday.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "1" || normalized == "yes"
    }
}

private struct WTTRTextValue: Decodable {
    let value: String
}

private struct WTTRAirQuality: Decodable {
    private enum CodingKeys: String, CodingKey {
        case usEpaIndex = "us-epa-index"
        case gbDefraIndex = "gb-defra-index"
    }

    let usEpaIndex: String?
    let gbDefraIndex: String?

    var usIndexValue: Int? {
        guard let value = usEpaIndex else { return nil }
        return Int(value)
    }
}

private struct WTTRDailyWeather: Decodable {
    private enum CodingKeys: String, CodingKey {
        case maxtempC = "maxtempC"
        case maxtempF = "maxtempF"
        case mintempC = "mintempC"
        case mintempF = "mintempF"
    }

    let maxtempC: String?
    let maxtempF: String?
    let mintempC: String?
    let mintempF: String?
}

private struct WTTRNearestArea: Decodable {
    let areaName: [WTTRTextValue]?
    let region: [WTTRTextValue]?
    let country: [WTTRTextValue]?

    private enum CodingKeys: String, CodingKey {
        case areaName = "areaName"
        case region
        case country
    }

    var preferredName: String? {
        if let name = areaName?.first?.value, !name.isEmpty {
            return name
        }
        if let regionName = region?.first?.value, !regionName.isEmpty {
            return regionName
        }
        if let countryName = country?.first?.value, !countryName.isEmpty {
            return countryName
        }
        return nil
    }
}

private struct OpenMeteoForecastResponse: Decodable {
    struct Current: Decodable {
        let time: String?
        let temperature2M: Double?
        let weatherCode: Int?
        let pressureMsl: Double?
        let isDay: Int?
    }

    let current: Current?
    let daily: Daily?
    let timezone: String?
    let utcOffsetSeconds: Int?

    struct Daily: Decodable {
        let temperature2MMax: [Double]?
        let temperature2MMin: [Double]?
        let sunrise: [String]?
        let sunset: [String]?
    }
}

private struct OpenMeteoAirQualityResponse: Decodable {
    struct Current: Decodable {
        let time: String?
        let usAqi: Double?
        let europeanAqi: Double?
    }

    let current: Current?
}

/// Also maps Home's hourly forecast (``HomeForecastParser``).
enum OpenMeteoSymbolMapper {
    static func mapping(for code: Int) -> (symbol: String, description: String) {
        switch code {
        case 0:
            return ("sun.max.fill", "Clear sky")
        case 1:
            return ("cloud.sun.fill", "Mainly clear")
        case 2:
            return ("cloud.sun.fill", "Partly cloudy")
        case 3:
            return ("cloud.fill", "Overcast")
        case 45, 48:
            return ("cloud.fog.fill", "Fog")
        case 51, 53, 55:
            return ("cloud.drizzle.fill", "Drizzle")
        case 56, 57:
            return ("cloud.sleet.fill", "Freezing drizzle")
        case 61, 63, 65:
            return ("cloud.rain.fill", "Rain")
        case 66, 67:
            return ("cloud.sleet.fill", "Freezing rain")
        case 71, 73, 75, 77:
            return ("cloud.snow.fill", "Snow")
        case 80, 81, 82:
            return ("cloud.heavyrain.fill", "Rain showers")
        case 85, 86:
            return ("cloud.snow.fill", "Snow showers")
        case 95:
            return ("cloud.bolt.rain.fill", "Thunderstorm")
        case 96, 99:
            return ("cloud.bolt.rain.fill", "Thunderstorm with hail")
        default:
            return ("cloud.sun.fill", "Cloudy")
        }
    }
}

/// wttr.in's codes. Also maps Home's hourly forecast (``HomeForecastParser``).
enum WeatherSymbolMapper {
    static func symbol(for code: Int) -> String {
        switch code {
        case 113:
            return "sun.max.fill"
        case 116:
            return "cloud.sun.fill"
        case 119, 122:
            return "cloud.fill"
        case 143, 248, 260:
            return "cloud.fog.fill"
        case 176, 263, 266, 293, 296, 299, 302, 353, 356, 359:
            return "cloud.rain.fill"
        case 179, 182, 185, 311, 314, 317, 320, 362, 365:
            return "cloud.sleet.fill"
        case 227, 230, 281, 284, 323, 326, 329, 332, 335, 338, 368, 371, 374, 377:
            return "cloud.snow.fill"
        case 200, 386, 389, 392, 395:
            return "cloud.bolt.rain.fill"
        default:
            return "cloud.sun.fill"
        }
    }
}

func symbolAdjustedForDaylight(_ symbol: String, isDaytime: Bool) -> String {
    guard !isDaytime else { return symbol }
    switch symbol {
    case "sun.max.fill":
        return "moon.stars.fill"
    case "cloud.sun.fill":
        return "cloud.moon.fill"
    case "cloud.sun.rain.fill":
        return "cloud.moon.rain.fill"
    case "cloud.sun.bolt.fill":
        return "cloud.moon.bolt.fill"
    default:
        return symbol
    }
}

@MainActor
private final class LockScreenWeatherLocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager: CLLocationManager
    private var pendingContinuations: [CheckedContinuation<CLLocation?, Never>] = []
    private var lastLocation: CLLocation?

    override init() {
        manager = CLLocationManager()
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func prepareAuthorization() {
        let status = CLLocationManager.authorizationStatus()
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    func currentLocation() async -> CLLocation? {
        let status = CLLocationManager.authorizationStatus()
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            if let lastLocation, abs(lastLocation.timestamp.timeIntervalSinceNow) < 1800 {
                return lastLocation
            }
            manager.requestLocation()
            return await withCheckedContinuation { continuation in
                self.pendingContinuations.append(continuation)
            }
        default:
            return nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            self.lastLocation = locations.last
            self.flushContinuations(with: self.lastLocation)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.flushContinuations(with: nil)
        }
    }

    private func flushContinuations(with location: CLLocation?) {
        guard !pendingContinuations.isEmpty else { return }
        let continuations = pendingContinuations
        pendingContinuations.removeAll()
        continuations.forEach { $0.resume(returning: location) }
    }
}
