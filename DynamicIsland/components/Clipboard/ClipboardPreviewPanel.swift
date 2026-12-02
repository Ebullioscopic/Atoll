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

    /// Computes the preview panel's frame beside `mainFrame` inside `visibleFrame`.
    /// Prefers placing the preview to the left of `mainFrame` (Maccy-style), flipping
    /// to the right when left space is insufficient, and clamping inside `visibleFrame`.
    static func frame(
        beside mainFrame: NSRect,
        previewSize: NSSize = ClipboardPanelMetrics.previewSize,
        within visibleFrame: NSRect,
        gap: CGFloat = ClipboardPanelMetrics.previewGap
    ) -> NSRect {
        let leftX = mainFrame.minX - gap - previewSize.width
        let rightX = mainFrame.maxX + gap
        let spaceLeft = mainFrame.minX - visibleFrame.minX
        let spaceRight = visibleFrame.maxX - mainFrame.maxX

        let x: CGFloat
        if leftX >= visibleFrame.minX {
            x = leftX
        } else if rightX + previewSize.width <= visibleFrame.maxX {
            x = rightX
        } else {
            x = spaceLeft >= spaceRight ? leftX : rightX
        }

        let alignedTopY = mainFrame.maxY - previewSize.height
        let clampedOrigin = ClipboardPanel.clampedOrigin(
            NSPoint(x: x, y: alignedTopY),
            size: previewSize,
            within: visibleFrame
        )
        return NSRect(origin: clampedOrigin, size: previewSize)
    }

    /// Single-pass zero-allocation character/word/line counter for preview metadata.
    nonisolated static func textStatsSummary(for text: String) -> String {
        var chars = 0
        var words = 0
        var lines = 1
        var inWord = false

        for scalar in text.unicodeScalars {
            chars += 1
            if scalar == "\n" {
                lines += 1
            }
            if scalar.properties.isWhitespace {
                inWord = false
            } else if !inWord {
                inWord = true
                words += 1
            }
        }

        return lines > 1
            ? "\(chars.formatted()) chars · \(words.formatted()) words · \(lines.formatted()) lines"
            : "\(chars.formatted()) chars · \(words.formatted()) words"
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
        .frame(
            width: ClipboardPanelMetrics.previewSize.width,
            height: ClipboardPanelMetrics.previewSize.height
        )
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
                        clipboardManager.unpinItem(item)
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

    @ViewBuilder
    private func previewBody(for item: ClipboardItem) -> some View {
        switch item.type {
        case .image:
            Group {
                if let image = cachedImage {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.fullPreviewText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(item.type.adaptiveTint(for: colorScheme))
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .padding(14)
            }

        case .text, .rtf, .unknown:
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(item.fullPreviewText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.primary)
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)

                    if item.isFullPreviewTruncated {
                        Text("Showing first \(ClipboardItem.fullPreviewCharacterLimit.formatted()) of \(item.fullCharacterCount.formatted()) characters")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
            }
        }
    }

    @ViewBuilder
    private func metadataFooter(for item: ClipboardItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let appName = resolvedSourceAppName {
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
                if let size = imagePixelSize, size.width > 0, size.height > 0 {
                    metadataRow(label: "Dimensions:", value: "\(Int(size.width)) × \(Int(size.height))")
                }
                if let byteCount = imageByteCount {
                    metadataRow(
                        label: "Size:",
                        value: ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
                    )
                }
            case .file:
                let count = item.fileURLs?.count ?? 0
                metadataRow(label: "Items:", value: count == 1 ? "1 file" : "\(count) files")
            case .text, .rtf, .url, .unknown:
                if let summary = textStatsSummary {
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
        // Resolve source application name once per item instead of hitting LaunchServices inside body.
        if let name = item.sourceAppName, !name.isEmpty {
            resolvedSourceAppName = name
        } else if let bundleID = item.sourceAppBundleID,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            resolvedSourceAppName = url.deletingPathExtension().lastPathComponent
        } else {
            resolvedSourceAppName = nil
        }

        switch item.type {
        case .image:
            textStatsSummary = nil
            // Prime immediately from cache when warm to avoid flicker.
            if let hit = ClipboardImageCache.shared.cachedImage(
                for: item.id,
                maxPixelSize: ClipboardImageCache.previewMaxPixelSize
            ) {
                cachedImage = hit
            }
            let result = await ClipboardImageCache.shared.loadPreview(for: item)
            guard !Task.isCancelled else { return }
            cachedImage = result.image
            imagePixelSize = result.pixelSize
            imageByteCount = result.byteCount

        case .text, .rtf, .url, .unknown:
            cachedImage = nil
            imagePixelSize = nil
            imageByteCount = nil
            let raw = item.stringData ?? item.preview
            if raw.utf8.count > 16_384 {
                let stats = await Task.detached(priority: .userInitiated) {
                    ClipboardPreviewPanel.textStatsSummary(for: raw)
                }.value
                guard !Task.isCancelled else { return }
                textStatsSummary = stats
            } else {
                textStatsSummary = ClipboardPreviewPanel.textStatsSummary(for: raw)
            }

        case .file:
            cachedImage = nil
            imagePixelSize = nil
            imageByteCount = nil
            textStatsSummary = nil
        }
    }
}
