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
import SwiftUI

/// High-contrast adaptive background shared by `ClipboardPanelView` and `ClipboardPreviewView`.
/// Layers a high-opacity tint over `.popover` vibrancy so bright wallpapers or dark video
/// backgrounds never wash out text in either Dark or Light mode.
struct ClipboardPanelSurfaceBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            VisualEffectView(material: .popover, blendingMode: .behindWindow)
            backingFill
        }
    }

    private var backingFill: Color {
        if colorScheme == .dark {
            Color(nsColor: NSColor(calibratedRed: 0.11, green: 0.114, blue: 0.125, alpha: 0.72))
        } else {
            Color(nsColor: NSColor(calibratedRed: 0.955, green: 0.958, blue: 0.968, alpha: 0.76))
        }
    }
}

/// Adaptive hairline stroke for clipboard panels that remains crisp in both Dark and Light modes.
struct ClipboardPanelBorderOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(
                colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.14),
                lineWidth: 1
            )
    }
}

/// Renders the source application icon for a clipboard item, falling back to a tinted
/// type-symbol badge whenever no bundle icon is available (legacy items, uninstalled apps, etc.).
struct ClipboardSourceAppIcon: View {
    let item: ClipboardItem
    var size: CGFloat = 20
    var selected: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var resolvedAppIcon: NSImage? {
        guard let bundleID = item.sourceAppBundleID else { return nil }
        return AppIconAsNSImage(for: bundleID)
    }

    var body: some View {
        if let appIcon = resolvedAppIcon {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: max(5, size * 0.27), style: .continuous)
                    .fill(
                        selected
                            ? Color.white.opacity(0.22)
                            : item.type.adaptiveTint(for: colorScheme).opacity(colorScheme == .dark ? 0.22 : 0.15)
                    )
                Image(systemName: item.type.icon)
                    .font(.system(size: max(10, size * 0.52), weight: .semibold))
                    .foregroundStyle(selected ? Color.white : item.type.adaptiveTint(for: colorScheme))
            }
            .frame(width: size, height: size)
        }
    }
}

/// Observable holder bridging the attached `ClipboardPreviewPanel` with the currently previewed item.
@MainActor
final class ClipboardPreviewPanelState: ObservableObject {
    @Published var item: ClipboardItem?
}

/// Attached floating side panel showing a rich preview and metadata for the hovered or
/// keyboard-selected clipboard item without stealing key focus from `ClipboardPanel`.
final class ClipboardPreviewPanel: NSPanel {
    private let previewState = ClipboardPreviewPanelState()
    private let onHoverChange: (Bool) -> Void

    init(onHoverChange: @escaping (Bool) -> Void) {
        self.onHoverChange = onHoverChange
        super.init(
            contentRect: NSRect(origin: .zero, size: ClipboardPanelMetrics.previewSize),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )

        setupWindow()
        setupContentView()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func close() {
        ScreenCaptureVisibilityManager.shared.unregister(self)
        super.close()
    }

    func update(item: ClipboardItem?) {
        previewState.item = item
    }

    static let minimumPreviewWidth: CGFloat = 180

    /// Computes the preview panel's frame beside `mainFrame` inside `visibleFrame`.
    /// Prefers placing the preview to the left of `mainFrame` (Maccy-style), flipping
    /// to the right when left space is insufficient. If neither side fits the full
    /// requested width, narrows the preview to fit cleanly beside `mainFrame` without
    /// covering it whenever at least `minimumPreviewWidth` is available.
    static func frame(
        beside mainFrame: NSRect,
        previewSize: NSSize = ClipboardPanelMetrics.previewSize,
        within visibleFrame: NSRect,
        gap: CGFloat = ClipboardPanelMetrics.previewGap
    ) -> NSRect {
        let fittedHeight = min(previewSize.height, visibleFrame.height)
        let spaceLeft = mainFrame.minX - visibleFrame.minX
        let spaceRight = visibleFrame.maxX - mainFrame.maxX
        let availableLeft = max(0, spaceLeft - gap)
        let availableRight = max(0, spaceRight - gap)

        let fittedWidth: CGFloat
        let x: CGFloat
        if availableLeft >= previewSize.width {
            fittedWidth = previewSize.width
            x = mainFrame.minX - gap - fittedWidth
        } else if availableRight >= previewSize.width {
            fittedWidth = previewSize.width
            x = mainFrame.maxX + gap
        } else {
            let useLeft = availableLeft >= availableRight
            let widerAvailable = useLeft ? availableLeft : availableRight
            if widerAvailable >= minimumPreviewWidth {
                fittedWidth = min(previewSize.width, widerAvailable)
                x = useLeft ? (mainFrame.minX - gap - fittedWidth) : (mainFrame.maxX + gap)
            } else {
                fittedWidth = min(previewSize.width, visibleFrame.width)
                x = useLeft ? (mainFrame.minX - gap - fittedWidth) : (mainFrame.maxX + gap)
            }
        }

        let finalSize = NSSize(width: fittedWidth, height: fittedHeight)
        let alignedTopY = mainFrame.maxY - finalSize.height
        let clampedOrigin = ClipboardPanel.clampedOrigin(
            NSPoint(x: x, y: alignedTopY),
            size: finalSize,
            within: visibleFrame
        )
        return NSRect(origin: clampedOrigin, size: finalSize)
    }

    /// Single-pass character/word/line counter for preview metadata.
    /// Uses Swift `Character` counts (so emoji and combining sequences count as one character)
    /// and treats LF, standalone CR, and CRLF each as a single line break.
    nonisolated static func textStatsSummary(for text: String) -> String {
        var chars = 0
        var words = 0
        var lines = 1
        var inWord = false

        for ch in text {
            chars += 1
            if ch.isNewline {
                lines += 1
                inWord = false
            } else if ch.isWhitespace {
                inWord = false
            } else if !inWord {
                inWord = true
                words += 1
            }
        }

        let charLabel = chars == 1
            ? String(localized: "\(chars.formatted()) char")
            : String(localized: "\(chars.formatted()) chars")
        let wordLabel = words == 1
            ? String(localized: "\(words.formatted()) word")
            : String(localized: "\(words.formatted()) words")
        if lines > 1 {
            let lineLabel = lines == 1
                ? String(localized: "\(lines.formatted()) line")
                : String(localized: "\(lines.formatted()) lines")
            return "\(charLabel) · \(wordLabel) · \(lineLabel)"
        }
        return "\(charLabel) · \(wordLabel)"
    }

    /// Parses CSS hex (`#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`) or `rgb()`/`rgba()` color strings
    /// so the preview panel can display a swatch alongside the selectable text.
    nonisolated static func parsedColor(from rawText: String) -> NSColor? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64, !trimmed.contains(where: \.isNewline) else {
            return nil
        }

        if trimmed.hasPrefix("#") {
            let hex = String(trimmed.dropFirst())
            guard hex.allSatisfy(\.isHexDigit) else { return nil }
            let r, g, b, a: CGFloat
            switch hex.count {
            case 3, 4:
                let chars = Array(hex)
                guard let rv = UInt8(String([chars[0], chars[0]]), radix: 16),
                      let gv = UInt8(String([chars[1], chars[1]]), radix: 16),
                      let bv = UInt8(String([chars[2], chars[2]]), radix: 16) else { return nil }
                r = CGFloat(rv) / 255
                g = CGFloat(gv) / 255
                b = CGFloat(bv) / 255
                if hex.count == 4 {
                    guard let av = UInt8(String([chars[3], chars[3]]), radix: 16) else { return nil }
                    a = CGFloat(av) / 255
                } else {
                    a = 1
                }
            case 6, 8:
                guard let value = UInt64(hex, radix: 16) else { return nil }
                if hex.count == 6 {
                    r = CGFloat((value >> 16) & 0xFF) / 255
                    g = CGFloat((value >> 8) & 0xFF) / 255
                    b = CGFloat(value & 0xFF) / 255
                    a = 1
                } else {
                    r = CGFloat((value >> 24) & 0xFF) / 255
                    g = CGFloat((value >> 16) & 0xFF) / 255
                    b = CGFloat((value >> 8) & 0xFF) / 255
                    a = CGFloat(value & 0xFF) / 255
                }
            default:
                return nil
            }
            return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
        }

        let lowered = trimmed.lowercased()
        let isRGBA = lowered.hasPrefix("rgba(") && lowered.hasSuffix(")")
        let isRGB = !isRGBA && lowered.hasPrefix("rgb(") && lowered.hasSuffix(")")
        guard isRGB || isRGBA else { return nil }

        let prefixLen = isRGBA ? 5 : 4
        let inner = lowered.dropFirst(prefixLen).dropLast()
        let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == (isRGBA ? 4 : 3) else { return nil }

        func parseChannel(_ token: String) -> CGFloat? {
            if token.hasSuffix("%"), let pct = Double(token.dropLast()), (0...100).contains(pct) {
                return CGFloat(pct / 100.0)
            }
            guard let v = Double(token), (0...255).contains(v) else { return nil }
            return CGFloat(v / 255.0)
        }

        guard let r = parseChannel(parts[0]),
              let g = parseChannel(parts[1]),
              let b = parseChannel(parts[2]) else { return nil }

        let a: CGFloat
        if isRGBA {
            let alphaToken = parts[3]
            if alphaToken.hasSuffix("%"), let pct = Double(alphaToken.dropLast()), (0...100).contains(pct) {
                a = CGFloat(pct / 100.0)
            } else if let v = Double(alphaToken), (0...1).contains(v) {
                a = CGFloat(v)
            } else {
                return nil
            }
        } else {
            a = 1
        }
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private func setupWindow() {
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = .floating
        isMovableByWindowBackground = false
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isFloatingPanel = true
        acceptsMouseMovedEvents = true
        collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .fullScreenAuxiliary
        ]

        ScreenCaptureVisibilityManager.shared.register(self, scope: .panelsOnly)
    }

    private func setupContentView() {
        let rootView = ClipboardPreviewView(
            state: previewState,
            onHoverChange: onHoverChange
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.masksToBounds = true
        hostingView.layer?.cornerRadius = ClipboardPanelMetrics.cornerRadius
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        if #available(macOS 13.0, *) {
            hostingView.layer?.cornerCurve = .continuous
        }
        hostingView.autoresizingMask = [.width, .height]
        self.contentView = hostingView
        hostingView.setFrameSize(ClipboardPanelMetrics.previewSize)
        setContentSize(ClipboardPanelMetrics.previewSize)
    }
}

private struct ClipboardPreviewView: View {
    @ObservedObject var state: ClipboardPreviewPanelState
    let onHoverChange: (Bool) -> Void

    @ObservedObject var clipboardManager = ClipboardManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var loadedItemID: UUID?
    @State private var cachedImage: NSImage?
    @State private var imagePixelSize: CGSize?
    @State private var imageByteCount: Int?
    @State private var textStatsSummary: String?
    @State private var resolvedSourceAppName: String?

    var body: some View {
        Group {
            if let item = state.item {
                previewContent(for: item)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ClipboardPanelSurfaceBackground() }
        .clipShape(RoundedRectangle(cornerRadius: ClipboardPanelMetrics.cornerRadius, style: .continuous))
        .overlay { ClipboardPanelBorderOverlay(cornerRadius: ClipboardPanelMetrics.cornerRadius) }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.22), radius: 22, x: 0, y: 10)
        .onHover { hovering in
            onHoverChange(hovering)
        }
    }

    @ViewBuilder
    private func previewContent(for item: ClipboardItem) -> some View {
        let isPinned = item.isPinned || clipboardManager.pinnedItems.contains(where: { $0.id == item.id })

        VStack(alignment: .leading, spacing: 0) {
            // Top bar: compact trailing actions (Maccy-style)
            HStack(spacing: 4) {
                Spacer(minLength: 0)

                if item.type == .url,
                   let raw = item.stringData?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let url = URL(string: raw),
                   let scheme = url.scheme?.lowercased(),
                   scheme == "http" || scheme == "https" {
                    ClipboardPanelActionButton(
                        icon: "arrow.up.right.square",
                        help: "Open URL"
                    ) {
                        NSWorkspace.shared.open(url)
                    }
                }

                ClipboardPanelActionButton(
                    icon: isPinned ? "pin.fill" : "pin",
                    tint: isPinned ? Color.accentColor : nil,
                    help: isPinned ? "Unpin" : "Pin"
                ) {
                    clipboardManager.togglePin(for: item)
                }

                ClipboardPanelActionButton(
                    icon: "trash",
                    hoverTint: .red,
                    help: "Delete"
                ) {
                    if isPinned {
                        clipboardManager.deletePinnedItem(item)
                    } else {
                        clipboardManager.deleteItem(item)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)

            // Main preview body
            previewBody(for: item)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider()
                .opacity(colorScheme == .dark ? 0.55 : 0.75)

            // Maccy-style metadata footer
            metadataFooter(for: item)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
        }
        .task(id: item.id) {
            await loadPreviewAssets(for: item)
        }
    }

    private func resolvedImage(for item: ClipboardItem) -> NSImage? {
        if loadedItemID == item.id {
            return cachedImage
        }
        return ClipboardImageCache.shared.cachedImage(
            for: item.id,
            maxPixelSize: ClipboardImageCache.previewMaxPixelSize
        )
    }

    @ViewBuilder
    private func previewBody(for item: ClipboardItem) -> some View {
        switch item.type {
        case .image:
            let displayedImage = resolvedImage(for: item)
            let isLoading = loadedItemID != item.id && displayedImage == nil
            Group {
                if let image = displayedImage {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("Image unavailable")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

        case .file:
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 8) {
                    let urls = (item.fileURLs ?? []).compactMap { URL(string: $0) }
                    if urls.isEmpty {
                        Text(item.preview)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                    } else {
                        ForEach(urls, id: \.absoluteString) { url in
                            HStack(alignment: .top, spacing: 10) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 24, height: 24)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(url.lastPathComponent)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(url.path)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(8)
                            .background {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.04))
                            }
                        }
                    }
                }
                .padding(14)
            }

        case .url:
            let preview = item.fullPreviewContent
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(preview.text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(item.type.adaptiveTint(for: colorScheme))
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)

                    if preview.isTruncated {
                        truncationNotice(totalCharacters: preview.totalCharacterCount)
                    }
                }
                .padding(14)
            }

        case .text, .rtf, .unknown:
            let preview = item.fullPreviewContent
            let swatchColor = preview.isTruncated ? nil : ClipboardPreviewPanel.parsedColor(from: preview.text)
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 10) {
                    if let swatchColor {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(nsColor: swatchColor))
                            .frame(maxWidth: .infinity)
                            .frame(height: 88)
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.14),
                                        lineWidth: 1
                                    )
                            }
                    }

                    Text(preview.text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.primary)
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)

                    if preview.isTruncated {
                        truncationNotice(totalCharacters: preview.totalCharacterCount)
                    }
                }
                .padding(14)
            }
        }
    }

    private func truncationNotice(totalCharacters: Int) -> some View {
        Text("Showing first \(ClipboardItem.fullPreviewCharacterLimit.formatted()) of \(totalCharacters.formatted()) characters")
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func metadataFooter(for item: ClipboardItem) -> some View {
        let isCurrentItemLoaded = loadedItemID == item.id
        VStack(alignment: .leading, spacing: 5) {
            if isCurrentItemLoaded, let appName = resolvedSourceAppName {
                HStack(spacing: 6) {
                    Text("Application:")
                        .foregroundStyle(.secondary)
                    ClipboardSourceAppIcon(item: item, size: 14)
                    Text(appName)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }

            switch item.type {
            case .image:
                if isCurrentItemLoaded, let size = imagePixelSize, size.width > 0, size.height > 0 {
                    metadataRow(label: "Dimensions:", value: "\(Int(size.width)) × \(Int(size.height))")
                }
                if isCurrentItemLoaded, let byteCount = imageByteCount {
                    metadataRow(
                        label: "Size:",
                        value: ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
                    )
                }
            case .file:
                let count = item.fileURLs?.count ?? 0
                metadataRow(label: "Items:", value: count == 1 ? "1 file" : "\(count) files")
            case .text, .rtf, .url, .unknown:
                if isCurrentItemLoaded, let summary = textStatsSummary {
                    metadataRow(label: "Length:", value: summary)
                }
            }

            metadataRow(
                label: "Copied:",
                value: item.timestamp.formatted(date: .abbreviated, time: .shortened)
            )
        }
        .font(.system(size: 11))
    }

    private func metadataRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .foregroundStyle(.secondary)
            Text(value)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func loadPreviewAssets(for item: ClipboardItem) async {
        // Clear previous item's assets immediately so stale images or metadata never show
        // while a new item loads.
        loadedItemID = nil
        cachedImage = nil
        imagePixelSize = nil
        imageByteCount = nil
        textStatsSummary = nil

        // Resolve source application name once per item instead of hitting LaunchServices inside body.
        let appName: String?
        if let name = item.sourceAppName, !name.isEmpty {
            appName = name
        } else if let bundleID = item.sourceAppBundleID,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            appName = url.deletingPathExtension().lastPathComponent
        } else {
            appName = nil
        }

        switch item.type {
        case .image:
            let result = await ClipboardImageCache.shared.loadPreview(for: item)
            guard !Task.isCancelled else { return }
            resolvedSourceAppName = appName
            cachedImage = result.image
            imagePixelSize = result.pixelSize
            imageByteCount = result.byteCount
            loadedItemID = item.id

        case .text, .rtf, .url, .unknown:
            let raw = item.stringData ?? item.preview
            let stats: String
            if raw.utf8.count > 16_384 {
                stats = await Task.detached(priority: .userInitiated) {
                    ClipboardPreviewPanel.textStatsSummary(for: raw)
                }.value
                guard !Task.isCancelled else { return }
            } else {
                stats = ClipboardPreviewPanel.textStatsSummary(for: raw)
            }
            resolvedSourceAppName = appName
            textStatsSummary = stats
            loadedItemID = item.id

        case .file:
            resolvedSourceAppName = appName
            loadedItemID = item.id
        }
    }
}
