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

#if os(macOS)
import AppKit
import QuartzCore
import SkyLightWindow
import SwiftUI

protocol FlyoutWindowMetrics: Equatable {
    var notchHeight: CGFloat { get }
    var notchWidth: CGFloat { get }
    var rightWingWidth: CGFloat { get }
    var cornerRadius: CGFloat { get }
    var spacing: CGFloat { get }
    var contentRevision: AnyHashable { get }
}

/// Drives the drop reveal of a flyout. The window stays put; only this flag
/// changes, so presenting during a retract retargets the same spring.
@MainActor
final class FlyoutPresentationState: ObservableObject {
    @Published var isPresented = false
}

struct FlyoutDropContainer<Content: View>: View {
    @ObservedObject var presentation: FlyoutPresentationState
    let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .modifier(NotchDropReveal(progress: reduceMotion || presentation.isPresented ? 1 : 0))
            .opacity(reduceMotion && !presentation.isPresented ? 0 : 1)
    }
}

@MainActor
final class FlyoutWindowPresenter<Overlay: View, Metrics: FlyoutWindowMetrics> {
    private let initialWindowSize: CGSize
    private let makeOverlay: (Metrics) -> Overlay
    private let presentation = FlyoutPresentationState()

    private var window: NSPanel?
    private var hostingView: NSHostingView<FlyoutDropContainer<Overlay>>?
    private var hasDelegated = false
    private var lastMetrics: Metrics?
    private var measuredContentSize: CGSize?
    private var measuredContentKey: FlyoutContentMeasurementKey?
    private var frameUpdateGeneration: UInt = 0
    private var isHiding = false

    init(initialWindowSize: CGSize, makeOverlay: @escaping (Metrics) -> Overlay) {
        self.initialWindowSize = initialWindowSize
        self.makeOverlay = makeOverlay
    }

    @discardableResult
    func present(using viewModel: DynamicIslandViewModel, metrics: Metrics) -> Bool {
        guard let screen = resolveScreen(from: viewModel) else { return false }
        guard viewModel.effectiveClosedNotchHeight > 0, viewModel.closedNotchSize.width > 0 else {
            hide()
            return false
        }

        let hosting = ensureHostingView(with: makeOverlay(metrics))
        let fittingSize = measuredSize(for: hosting)
        hosting.frame = NSRect(origin: .zero, size: fittingSize)
        measuredContentSize = fittingSize
        measuredContentKey = contentMeasurementKey(for: metrics)

        let window = ensureWindow(on: screen)
        if window.contentView !== hosting {
            window.contentView = hosting
        }

        let targetFrame = frame(for: fittingSize, screen: screen, metrics: metrics)

        if !hasDelegated {
            SkyLightOperator.shared.delegateWindow(window)
            hasDelegated = true
        }

        applyFrame(targetFrame, to: window, metrics: metrics, animated: true)
        return true
    }

    @discardableResult
    func refresh(using viewModel: DynamicIslandViewModel, metrics: Metrics) -> Bool {
        guard let window else {
            return present(using: viewModel, metrics: metrics)
        }

        guard let screen = resolveScreen(from: viewModel),
              viewModel.effectiveClosedNotchHeight > 0,
              viewModel.closedNotchSize.width > 0 else {
            hide(animated: false)
            return false
        }

        if let lastMetrics,
           let measuredContentSize,
           lastMetrics == metrics,
           !isHiding,
           window.alphaValue > 0.01,
           window.isVisible,
           let hostingView,
           window.contentView === hostingView,
           window.frame == frame(for: measuredContentSize, screen: screen, metrics: metrics) {
            return true
        }

        // Hover changes placement metrics, but not the overlay's intrinsic size.
        // Reuse the cached measurement to avoid rebuilding SwiftUI and fittingSize.
        if let measuredContentSize,
           measuredContentKey == contentMeasurementKey(for: metrics),
           let hostingView,
           window.contentView === hostingView,
           let screen = resolveScreen(from: viewModel) {
            let targetFrame = frame(for: measuredContentSize, screen: screen, metrics: metrics)
            applyFrame(targetFrame, to: window, metrics: metrics, animated: !window.isVisible)
            return true
        }

        return present(using: viewModel, metrics: metrics)
    }

    func hide(animated: Bool = true, tearDown: Bool = true) {
        guard let window else { return }

        frameUpdateGeneration &+= 1
        let generation = frameUpdateGeneration

        guard animated, window.isVisible, window.alphaValue > 0.01, presentation.isPresented else {
            isHiding = false
            presentation.isPresented = false
            window.orderOut(nil)
            window.alphaValue = 0
            if tearDown {
                tearDownWindowResources(using: window)
            }
            return
        }

        isHiding = true
        withAnimation(Self.dismissAnimation, completionCriteria: .removed) {
            presentation.isPresented = false
        } completion: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.frameUpdateGeneration == generation else { return }
                window.orderOut(nil)
                window.alphaValue = 0
                self.isHiding = false
                if tearDown {
                    self.tearDownWindowResources(using: window)
                }
            }
        }
    }

    // The drop stretches out of the top edge with a viscous, barely
    // overshooting spring and retracts without overshoot.
    private static var revealAnimation: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeOut(duration: 0.2)
            : .spring(response: 0.52, dampingFraction: 0.8)
    }

    private static var dismissAnimation: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeIn(duration: 0.15)
            : .spring(response: 0.4, dampingFraction: 0.95)
    }

    private func reveal(on window: NSPanel, generation: UInt) {
        guard !presentation.isPresented else { return }
        // A freshly ordered-in window must render the collapsed drop once,
        // otherwise SwiftUI has no start value to animate from.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.frameUpdateGeneration == generation, self.window === window else { return }
            withAnimation(Self.revealAnimation) {
                self.presentation.isPresented = true
            }
        }
    }

    private func applyFrame(
        _ targetFrame: NSRect,
        to window: NSPanel,
        metrics: Metrics,
        animated: Bool
    ) {
        frameUpdateGeneration &+= 1
        let generation = frameUpdateGeneration
        isHiding = false
        lastMetrics = metrics

        let wasShown = window.isVisible && window.alphaValue > 0.01
        if !wasShown || !animated {
            updateFrameWithoutLayout(targetFrame, on: window)
        } else if window.frame != targetFrame {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(targetFrame, display: true)
            } completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard self?.frameUpdateGeneration == generation else { return }
                    window.setFrame(targetFrame, display: false)
                }
            }
        }

        if !wasShown {
            presentation.isPresented = false
        }
        window.orderFrontRegardless()
        window.alphaValue = 1
        reveal(on: window, generation: generation)
    }

    /// Hover updates only move the panel. Updating the origin avoids asking
    /// AppKit to reconfigure the content size and its backing surface.
    private func updateFrameWithoutLayout(_ targetFrame: NSRect, on window: NSPanel) {
        guard window.frame != targetFrame else { return }
        if window.frame.size == targetFrame.size {
            window.setFrameOrigin(targetFrame.origin)
        } else {
            window.setFrame(targetFrame, display: true)
        }
    }

    private func tearDownWindowResources(using window: NSPanel? = nil) {
        frameUpdateGeneration &+= 1
        let targetWindow = window ?? self.window
        targetWindow?.contentView = nil
        targetWindow?.orderOut(nil)
        hostingView = nil
        lastMetrics = nil
        measuredContentSize = nil
        measuredContentKey = nil
        isHiding = false
        self.window = nil
        hasDelegated = false
    }

    private func ensureHostingView(with overlay: Overlay) -> NSHostingView<FlyoutDropContainer<Overlay>> {
        let rootView = FlyoutDropContainer(presentation: presentation, content: overlay)
        if let hostingView {
            hostingView.rootView = rootView
            return hostingView
        }
        let view = NSHostingView(rootView: rootView)
        hostingView = view
        return view
    }

    private func ensureWindow(on screen: NSScreen) -> NSPanel {
        if let window {
            return window
        }

        let window = NSPanel(
            contentRect: NSRect(
                x: screen.frame.midX,
                y: screen.frame.midY,
                width: initialWindowSize.width,
                height: initialWindowSize.height
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.ignoresMouseEvents = false
        window.isMovable = false
        window.alphaValue = 0

        ScreenCaptureVisibilityManager.shared.register(window, scope: .entireInterface)

        self.window = window
        self.hasDelegated = false
        return window
    }

    private func measuredSize(for hosting: NSHostingView<FlyoutDropContainer<Overlay>>) -> CGSize {
        let size = hosting.fittingSize
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    private func contentMeasurementKey(for metrics: Metrics) -> FlyoutContentMeasurementKey {
        FlyoutContentMeasurementKey(
            notchHeight: metrics.notchHeight,
            cornerRadius: metrics.cornerRadius,
            contentRevision: metrics.contentRevision
        )
    }

    private func resolveScreen(from viewModel: DynamicIslandViewModel) -> NSScreen? {
        if let screenName = viewModel.screen,
           let targetScreen = NSScreen.screen(named: screenName) {
            return targetScreen
        }
        return NSScreen.main
    }

    private func frame(for size: CGSize, screen: NSScreen, metrics: Metrics) -> NSRect {
        FlyoutFrameCalculator.frame(
            for: size,
            screenFrame: screen.frame,
            notchWidth: metrics.notchWidth,
            rightWingWidth: metrics.rightWingWidth,
            spacing: metrics.spacing
        )
    }
}

private struct FlyoutContentMeasurementKey: Equatable {
    let notchHeight: CGFloat
    let cornerRadius: CGFloat
    let contentRevision: AnyHashable
}

#endif
