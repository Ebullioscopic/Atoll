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
import Defaults
import SwiftUI

struct SpotifyAuthSettingsSection: View {
    @ObservedObject private var spotifyAuthManager = SpotifyAuthManager.shared
    @State private var cookieInput: String = ""
    @State private var showingLoginSheet = false

    private var hasCookie: Bool {
        !SpotifyAuthManager.sanitizeCookie(cookieInput).isEmpty
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("Sign in to Spotify to capture the `sp_dc` cookie automatically, or paste it in below.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    showingLoginSheet = true
                } label: {
                    Label("Sign in with Spotify", systemImage: "person.crop.circle.badge.checkmark")
                }
                .buttonStyle(.borderedProminent)

                SecureField("sp_dc cookie", text: $cookieInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
            }

            HStack(spacing: 10) {
                Circle()
                    .fill(spotifyAuthManager.isAuthenticated ? Color.green : (hasCookie ? Color.orange : Color.secondary))
                    .frame(width: 8, height: 8)

                Text(spotifyAuthManager.sessionStatusText)
                    .foregroundStyle(.secondary)
            }

            if let authErrorMessage = spotifyAuthManager.authErrorMessage, !authErrorMessage.isEmpty {
                Text(authErrorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Paste from Clipboard") {
                    pasteCookieFromClipboard()
                }

                Button(spotifyAuthManager.isAuthorizing ? "Validating..." : "Validate Cookie") {
                    let sanitized = SpotifyAuthManager.sanitizeCookie(cookieInput)
                    cookieInput = sanitized
                    Task {
                        await spotifyAuthManager.validateSession(cookie: sanitized)
                    }
                }
                .disabled(!hasCookie || spotifyAuthManager.isAuthorizing)

                Button("Clear") {
                    if spotifyAuthManager.clearSession() {
                        cookieInput = ""
                    }
                }
                .disabled(!hasCookie && !spotifyAuthManager.hasStoredCookie && !spotifyAuthManager.isAuthenticated)
            }

            DisclosureGroup("Get the cookie manually") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Open Spotify in a browser and log in")
                        .font(.caption)
                    Text("2. Developer Tools -> Application/Storage -> Cookies -> https://open.spotify.com")
                        .font(.caption)
                    Text("3. Copy the value of `sp_dc` and paste it here")
                        .font(.caption)

                    HStack(spacing: 12) {
                        Link("Open Spotify Web Player", destination: URL(string: "https://open.spotify.com")!)
                        Link("Method source", destination: URL(string: "https://github.com/Paxsenix0/Spotify-Canvas-API")!)
                    }
                    .font(.caption)
                }
                .padding(.top, 4)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } header: {
            Text("Spotify Canvas Session")
        } footer: {
            Text("Atoll uses the local `sp_dc` cookie only to request Spotify's internal web-player token and fetch the matching Canvas for the current track.")
                .foregroundStyle(.secondary)
                .font(.caption)
        }
        .onAppear {
            cookieInput = spotifyAuthManager.configuredCookie
        }
        .sheet(isPresented: $showingLoginSheet) {
            SpotifyLoginSheet { capturedValue in
                let sanitized = SpotifyAuthManager.sanitizeCookie(capturedValue)
                cookieInput = sanitized
                Task {
                    await spotifyAuthManager.validateSession(cookie: sanitized)
                }
            }
        }
    }

    private func pasteCookieFromClipboard() {
        guard let clipboardText = NSPasteboard.general.string(forType: .string) else { return }
        let sanitized = SpotifyAuthManager.sanitizeCookie(clipboardText)
        cookieInput = sanitized
        _ = spotifyAuthManager.saveCookie(sanitized)
    }
}
