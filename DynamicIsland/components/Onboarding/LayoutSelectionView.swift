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

/// Standard vs. minimalistic layout, shown as small notch previews.
struct LayoutSelectionView: View {
    @Binding var useMinimalisticUI: Bool

    var body: some View {
        VStack(spacing: 28) {

            OnboardingHeader(
                title: "Choose a Layout",
                subtitle: "You can switch any time in Settings."
            ) {
                OnboardingHeaderSymbol(systemName: "menubar.rectangle")
            }

            HStack(alignment: .top, spacing: 16) {
                LayoutOptionCard(
                    title: "Standard",
                    detail: "Every feature: tabs, shelf, calendar, widgets, and more.",
                    isSelected: !useMinimalisticUI,
                    onSelect: { useMinimalisticUI = false }
                ) {
                    NotchPreview(isMinimalistic: false)
                }
                LayoutOptionCard(
                    title: "Minimalistic",
                    detail: "Just media and HUDs, with simpler animations.",
                    isSelected: useMinimalisticUI,
                    onSelect: { useMinimalisticUI = true }
                ) {
                    NotchPreview(isMinimalistic: true)
                }
            }
            .frame(maxWidth: 480)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 40)
        .padding(.top, 28)
    }
}

private struct LayoutOptionCard<Preview: View>: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let isSelected: Bool
    let onSelect: () -> Void
    @ViewBuilder let preview: Preview

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 12) {
                preview
                    .frame(height: 120)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.accentColor : Color(nsColor: .separatorColor),
                                lineWidth: isSelected ? 3 : 1
                            )
                    }
                    .accessibilityHidden(true)

                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                        Text(title)
                            .font(.headline)
                    }
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A schematic open notch over a desktop; drawn with shapes so it follows the accent color.
private struct NotchPreview: View {
    let isMinimalistic: Bool

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [Color.accentColor.opacity(0.55), Color.accentColor.opacity(0.18)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            notch
                .padding(.horizontal, 14)
                .background(NotchShape(topCornerRadius: 6, bottomCornerRadius: 14).fill(.black))
                .padding(.horizontal, isMinimalistic ? 36 : 10)
        }
        .environment(\.colorScheme, .dark)
    }

    private var notch: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !isMinimalistic {
                HStack(spacing: 5) {
                    ForEach(["house.fill", "tray.fill", "calendar", "chart.bar.fill"], id: \.self) { symbol in
                        Image(systemName: symbol)
                            .font(.system(size: 7, weight: .semibold))
                            .foregroundStyle(symbol == "house.fill" ? .white : .white.opacity(0.45))
                    }
                    Spacer()
                }
            }

            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(LinearGradient(colors: [.pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(.white.opacity(0.85)).frame(width: 40, height: 4)
                    Capsule().fill(.white.opacity(0.4)).frame(width: 28, height: 4)
                    HStack(spacing: 6) {
                        Image(systemName: "backward.fill")
                        Image(systemName: "pause.fill")
                        Image(systemName: "forward.fill")
                    }
                    .font(.system(size: 7))
                    .foregroundStyle(.white)
                }

                if !isMinimalistic {
                    Spacer(minLength: 4)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: "28")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                        Capsule().fill(Color.accentColor).frame(width: 34, height: 4)
                        Capsule().fill(.white.opacity(0.4)).frame(width: 26, height: 4)
                    }
                    .padding(.trailing, 2)
                }
            }
        }
        .padding(.top, isMinimalistic ? 12 : 8)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview {
    LayoutSelectionView(useMinimalisticUI: .constant(false))
        .frame(width: 580, height: 560)
}
