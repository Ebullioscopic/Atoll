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
import AVFoundation
import Defaults

enum OnboardingStep: Int, CaseIterable {
    case welcome
    case permissions
    case musicSource
    case profileSelection
    case layout
    case finished
}

private let calendarService = CalendarService()

struct OnboardingView: View {
    static let windowSize = CGSize(width: 580, height: 640)

    @State private var step: OnboardingStep = .welcome
    @State private var isMovingForward = true
    @State private var selectedMediaController: MediaControllerType = Defaults[.mediaController]
    @State private var selectedProfiles: Set<String> = []
    @State private var useMinimalisticUI = Defaults[.enableMinimalisticUI]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let onFinish: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                stepContent
                    .id(step)
                    .transition(stepTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            footer
        }
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .background {
            VisualEffectView(material: .underWindowBackground, blendingMode: .behindWindow)
                .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .welcome:
            WelcomeView()
        case .permissions:
            OnboardingPermissionsView(
                requestCamera: requestCameraPermission,
                requestCalendar: requestCalendarPermission
            )
        case .musicSource:
            MusicControllerSelectionView(selection: $selectedMediaController)
        case .profileSelection:
            ProfileSelectionView(selectedProfiles: $selectedProfiles)
        case .layout:
            LayoutSelectionView(useMinimalisticUI: $useMinimalisticUI)
        case .finished:
            OnboardingFinishView(onOpenSettings: onOpenSettings)
        }
    }

    private var stepTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        let distance: CGFloat = 36
        return .asymmetric(
            insertion: .offset(x: isMovingForward ? distance : -distance).combined(with: .opacity),
            removal: .offset(x: isMovingForward ? -distance : distance).combined(with: .opacity)
        )
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Button("Back", action: goBack)
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
                .opacity(step == .welcome ? 0 : 1)
                .disabled(step == .welcome)
                .accessibilityHidden(step == .welcome)

            Spacer(minLength: 16)

            Button(action: goForward) {
                Text(primaryButtonTitle)
                    .frame(minWidth: 76)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!canContinue)
        }
        .overlay {
            OnboardingProgressDots(
                current: step.rawValue,
                count: OnboardingStep.allCases.count
            )
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .padding(.top, 12)
    }

    private var primaryButtonTitle: LocalizedStringKey {
        switch step {
        case .welcome: "Get started"
        case .finished: "Finish"
        default: "Continue"
        }
    }

    private var canContinue: Bool {
        step != .profileSelection || !selectedProfiles.isEmpty
    }

    // MARK: - Navigation

    private func goForward() {
        guard canContinue else { return }
        switch step {
        case .musicSource:
            Defaults[.mediaController] = selectedMediaController
            NotificationCenter.default.post(name: Notification.Name.mediaControllerChanged, object: nil)
        case .profileSelection:
            applyProfileSettings(selectedProfiles)
            useMinimalisticUI = Defaults[.enableMinimalisticUI]
        case .layout:
            applyLayoutChoice()
        case .finished:
            onFinish()
            return
        default:
            break
        }
        move(to: OnboardingStep(rawValue: step.rawValue + 1))
    }

    private func goBack() {
        move(to: OnboardingStep(rawValue: step.rawValue - 1))
    }

    private func move(to newStep: OnboardingStep?) {
        guard let newStep else { return }
        isMovingForward = newStep.rawValue > step.rawValue
        // Let the outgoing step pick up the new direction before it is removed.
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.35)) {
                step = newStep
            }
        }
    }

    /// Light Use picks the minimalistic layout; this step lets people change it.
    private func applyLayoutChoice() {
        let wasMinimalistic = Defaults[.enableMinimalisticUI]
        guard wasMinimalistic != useMinimalisticUI else { return }
        Defaults[.enableMinimalisticUI] = useMinimalisticUI
        // Turning Minimalistic UI on also switches to the simpler close animation,
        // as the Settings toggle does.
        if useMinimalisticUI {
            Defaults[.useModernCloseAnimation] = true
        }
    }

    // MARK: - Permission Request Logic

    func requestCameraPermission() async {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    func requestCalendarPermission() async {
        _ = await calendarService.requestAccess()
    }
}

#Preview {
    OnboardingView(onFinish: {}, onOpenSettings: {})
}
