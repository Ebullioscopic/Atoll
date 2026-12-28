/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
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

private struct ShelfBackgroundClickCatcher: NSViewRepresentable {
    let onClick: () -> Void
    let onPasteCommand: () -> Void

    func makeNSView(context: Context) -> BackgroundClickView {
        let view = BackgroundClickView()
        view.onClick = onClick
        view.onPasteCommand = onPasteCommand
        return view
    }

    func updateNSView(_ nsView: BackgroundClickView, context: Context) {
        nsView.onClick = onClick
        nsView.onPasteCommand = onPasteCommand
    }

    final class BackgroundClickView: NSView {
        var onClick: (() -> Void)?
        var onPasteCommand: (() -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func mouseUp(with event: NSEvent) {
            onClick?()
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "v" else {
                return false
            }
            guard window != nil else { return false }
            onPasteCommand?()
            return true
        }
    }
}

private struct ShelfViewportSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

struct ShelfView: View {
    @EnvironmentObject var vm: DynamicIslandViewModel
    @StateObject var tvm = ShelfStateViewModel.shared
    @StateObject var selection = ShelfSelectionModel.shared
    @StateObject private var quickLookService = QuickLookService()
    @State private var autoCloseToken = UUID()
    @State private var viewportSize: CGSize = .zero
    @State private var isPasteHover = false
    private let spacing: CGFloat = 8

    var body: some View {
        HStack(spacing: 12) {
            FileShareView()
                .aspectRatio(1, contentMode: .fit)
                .environmentObject(vm)
            panel
        }
        // Bind Quick Look to shelf selection. Skipped mid-marquee so a sweep
        // doesn't spawn a resolve Task per intermediate selection.
        .onChange(of: selection.selectedIDs) {
            guard !selection.isMarqueeSelecting else { return }
            updateQuickLookSelection()
        }
        .onChange(of: selection.isMarqueeSelecting) { _, active in
            if !active { updateQuickLookSelection() }
        }
        .onDisappear {
            vm.setAutoCloseSuppression(false, token: autoCloseToken)
        }
        .quickLookPresenter(using: quickLookService)
    }

    private func updateQuickLookSelection() {
        guard quickLookService.isQuickLookOpen && !selection.selectedIDs.isEmpty else { return }

        let selectedItems = selection.selectedItems(in: tvm.items)
        let capturedIDs = selection.selectedIDs

        Task {
            var urls: [URL] = []
            for item in selectedItems {
                if let fileURL = await ShelfStateViewModel.shared.resolveFileURLAsync(for: item) {
                    urls.append(fileURL)
                } else if case .link(let url) = item.kind {
                    urls.append(url)
                }
            }

            if !urls.isEmpty {
                await MainActor.run {
                    // Only update if selection hasn't changed since we started resolving
                    if selection.selectedIDs == capturedIDs {
                        quickLookService.updateSelection(urls: urls)
                    }
                }
            }
        }
    }

    var panel: some View {
        RoundedRectangle(cornerRadius: 16)
            .stroke(
                vm.dragDetectorTargeting
                    ? Color.accentColor.opacity(0.9)
                    : Color.white.opacity(0.1),
                style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [10])
            )
            .overlay {
                ZStack {
                    // Covers the ring between the padded content and the panel
                    // edge, plus the whole panel when the shelf is empty. The
                    // marquee overlay only spans the ScrollView's content.
                    ShelfBackgroundClickCatcher(
                        onClick: {
                            guard !selection.isDragging, !selection.isMarqueeSelecting else { return }
                            selection.clear()
                        },
                        onPasteCommand: {
                            _ = ShelfStateViewModel.shared.pasteFromClipboard()
                        }
                    )

                    content
                        .padding()

                    VStack {
                        HStack {
                            Spacer()
                            Button {
                                _ = ShelfStateViewModel.shared.pasteFromClipboard()
                            } label: {
                                Image(systemName: "doc.on.clipboard")
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 13, height: 13)
                                    .padding(7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(isPasteHover ? Color(.windowBackgroundColor).opacity(0.14) : Color.clear)
                                    )
                                    .foregroundColor(isPasteHover ? .accentColor : .gray)
                            }
                            .buttonStyle(PlainButtonStyle())
                            .onHover { hovering in
                                isPasteHover = hovering
                            }
                            .help(String(localized: "Paste from Clipboard (⌘V)"))
                            .padding(.trailing, 8)
                            .padding(.top, 8)
                        }
                        Spacer()
                    }
                }
            }
            .transaction { transaction in
                transaction.animation = vm.animation
            }
            .contentShape(Rectangle())
    }

    var content: some View {
        Group {
            if tvm.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray.and.arrow.down")
                        .symbolVariant(.fill)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.white, .gray)
                        .imageScale(.large)
                    
                    Text("Drop files here")
                        .foregroundStyle(.gray)
                        .font(.system(.title3, design: .rounded))
                        .fontWeight(.medium)
                }
            } else {
                ScrollView(.horizontal) {
                    // The shelf can retain many items. An eager HStack creates
                    // every cell at once, which starts bookmark resolution,
                    // icon/thumbnail loading and drag-preview work for items
                    // that are still off-screen. Keep that work scoped to the
                    // visible cells as the user scrolls.
                    LazyHStack(spacing: spacing) {
                        ForEach(tvm.items) { item in
                            ShelfItemView(item: item)
                                .environmentObject(quickLookService)
                        }
                    }
                    // Stretch the content to at least the viewport so the
                    // marquee overlay also covers the gap right of the last item
                    // — that gap is where a rubber-band selection usually starts.
                    .frame(
                        minWidth: viewportSize.width,
                        minHeight: viewportSize.height,
                        alignment: .leading
                    )
                    .overlay {
                        ShelfMarqueeSelectionView(
                            onBackgroundClick: {
                                guard !selection.isDragging else { return }
                                selection.clear()
                            },
                            onActiveChange: { active in
                                vm.setAutoCloseSuppression(active, token: autoCloseToken)
                            }
                        )
                    }
                }
                .padding(-spacing)
                .scrollIndicators(.never)
                // Measures the ScrollView itself (the viewport), not its
                // content, so this only fires when the panel resizes.
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: ShelfViewportSizeKey.self, value: proxy.size)
                    }
                )
                .onPreferenceChange(ShelfViewportSizeKey.self) { viewportSize = $0 }
            }
        }
        .onAppear {
            ShelfStateViewModel.shared.cleanupInvalidItems()
        }
    }
}
