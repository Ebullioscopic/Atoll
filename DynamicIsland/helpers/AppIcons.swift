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
import AppKit
import Defaults

struct AppIcons {
    
    func getIcon(file path: String) -> NSImage? {
        guard FileManager.default.fileExists(atPath: path)
        else { return nil }
        
        return NSWorkspace.shared.icon(forFile: path)
    }
    
    func getIcon(bundleID: String) -> NSImage? {
        guard let path = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: bundleID
        )?.absoluteString
        else { return nil }
        
        return getIcon(file: path)
    }
    
        /// Easily read Info.plist as a Dictionary from any bundle by accessing .infoDictionary on Bundle
    func bundle(forBundleID: String) -> Bundle? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: forBundleID)
        else { return nil }
        
        return Bundle(url: url)
    }
    
}

/// App icons by bundle identifier. Looking one up is two round trips to
/// launchservicesd, and the music player asks from its SwiftUI body on every
/// render of the open notch. Dropped whenever an app launches, so an updated
/// app's new icon shows up after its relaunch.
private enum AppIconCache {
    static let icons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()
    private static let missLock = NSLock()
    private static var missingBundleIDs: Set<String> = []

    private static let launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didLaunchApplicationNotification,
        object: nil,
        queue: nil
    ) { _ in
        icons.removeAllObjects()
        missLock.lock()
        missingBundleIDs.removeAll()
        missLock.unlock()
    }

    static func icon(for bundleID: String) -> NSImage? {
        _ = launchObserver
        if bundleID == Bundle.main.bundleIdentifier, let appIcon = NSApp?.applicationIconImage {
            return appIcon
        }
        if let cached = icons.object(forKey: bundleID as NSString) { return cached }
        missLock.lock()
        let isKnownMiss = missingBundleIDs.contains(bundleID)
        missLock.unlock()
        if isKnownMiss { return nil }

        let workspace = NSWorkspace.shared
        let resolvedIcon: NSImage?
        if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            resolvedIcon = workspace.icon(forFile: appURL.path)
        } else {
            resolvedIcon = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.icon
        }

        if let resolvedIcon {
            icons.setObject(resolvedIcon, forKey: bundleID as NSString)
            return resolvedIcon
        }

        missLock.lock()
        missingBundleIDs.insert(bundleID)
        missLock.unlock()
        return nil
    }
}

func AppIcon(for bundleID: String) -> Image {
    if let appIcon = AppIconCache.icon(for: bundleID) {
        return Image(nsImage: appIcon)
    }
    
    return Image(nsImage: NSWorkspace.shared.icon(for: .applicationBundle))
}


func AppIconAsNSImage(for bundleID: String) -> NSImage? {
    AppIconCache.icon(for: bundleID)
}

func applySelectedAppIcon() {
    let customIcons = Defaults[.customAppIcons]
    if let selectedID = Defaults[.selectedAppIconID],
       let icon = customIcons.first(where: { $0.id.uuidString == selectedID }),
       let image = NSImage(contentsOf: icon.fileURL) {
        NSApp.applicationIconImage = image
        return
    }

    let fallbackName = Bundle.main.iconFileName ?? "AppIcon"
    if let image = NSImage(named: fallbackName) {
        NSApp.applicationIconImage = image
    }
}

