import AppKit
import SwiftUI

/// First-run flow: welcome → Spotify sign-in sheet → all set.
struct OnboardingView: View {
    @ObservedObject var model: AppModel
    var close: () -> Void
    @State private var showOwnKey = false

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch model.onboarding {
                case .welcome, .signingIn: welcome
                case .blocked: blocked
                case .done: done
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 44)
            .padding(.top, 28)
            .padding(.bottom, 28)
        }
        .frame(width: 440, height: 540)
        .animation(.smooth(duration: 0.25), value: model.onboarding)
        .sheet(isPresented: $showOwnKey) {
            OwnKeySheet(model: model) { showOwnKey = false }
        }
    }

    // MARK: Welcome

    private var welcome: some View {
        VStack(spacing: 0) {
            appIcon(112)
            Text("Tunepie")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .padding(.top, 14)
            Text("Tuck the song that's playing into a playlist without leaving what you're doing.")
                .font(.system(size: 15))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            VStack(spacing: 10) {
                Button {
                    Task { await model.connect() }
                } label: {
                    HStack(spacing: 8) {
                        if model.onboarding == .signingIn {
                            ProgressView().controlSize(.small).tint(.white)
                            Text("Waiting for Spotify…")
                        } else {
                            Text("Continue with Spotify")
                        }
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Brand.blue)
                .disabled(model.onboarding == .signingIn || model.activeClientID.isEmpty)
                .keyboardShortcut(.defaultAction)

                if model.onboarding == .signingIn {
                    Button("Cancel") { model.cancelConnect() }
                        .buttonStyle(.link)
                        .font(.system(size: 13))
                }
            }
            .padding(.top, 28)

            if let error = model.settingsError {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            } else if !model.hasBuiltInApp && model.ownClientID.isEmpty {
                Text("This build has no Spotify app configured yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .padding(.top, 10)
            }

            Text("Tunepie only sees what's playing and adds songs to your playlists. It never posts, follows or deletes anything.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)

            Button("Use my own Spotify key") { showOwnKey = true }
                .buttonStyle(.link)
                .font(.system(size: 12))
                .padding(.top, 22)
        }
    }

    // MARK: Blocked (Spotify development-mode allowlist)

    private var blocked: some View {
        VStack(spacing: 0) {
            appIcon(88)
            Text("Tunepie is in early access")
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
                .padding(.top, 16)
            Text("Spotify lets new apps connect only a few accounts at first, and yours isn't on the list yet. Ask for a spot and we'll let you know when you're in.")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)

            VStack(spacing: 10) {
                Button {
                    NSWorkspace.shared.open(AppConfig.earlyAccessURL)
                } label: {
                    Text("Ask for early access")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Brand.blue)

                Button {
                    Task { await model.connect() }
                } label: {
                    Text("Try again")
                        .font(.system(size: 14))
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                }
                .controlSize(.large)
            }
            .padding(.top, 26)

            Button("Use my own Spotify key instead") { showOwnKey = true }
                .buttonStyle(.link)
                .font(.system(size: 12))
                .padding(.top, 20)
        }
    }

    // MARK: Done

    private var done: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(Brand.blue.opacity(0.14)).frame(width: 76, height: 76)
                Image(systemName: "checkmark")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Brand.blue)
            }
            Text(model.userName.map { "You're all set, \($0.split(separator: " ").first.map(String.init) ?? $0)" } ?? "You're all set")
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
                .padding(.top, 18)
            Text("Play a song in Spotify, then press")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .padding(.top, 8)

            ShortcutKeys(preset: model.hotKeyPreset)
                .padding(.top, 16)

            Text("Pick a playlist and press Return. Tunepie learns which playlists you use most.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)

            Toggle("Open Tunepie when I log in", isOn: $model.launchAtLogin)
                .toggleStyle(.checkbox)
                .font(.system(size: 13))
                .padding(.top, 22)

            Button {
                model.finishOnboarding()
                close()
            } label: {
                Text("Done")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(Brand.blue)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 22)
        }
    }

    private func appIcon(_ size: CGFloat) -> some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

/// Big keycaps for the current shortcut.
struct ShortcutKeys: View {
    let preset: HotKeyPreset

    var body: some View {
        HStack(spacing: 8) {
            ForEach(preset.keyLabels, id: \.self) { key in
                Text(key)
                    .font(.system(size: key.count > 1 ? 17 : 22, weight: .medium, design: .rounded))
                    .frame(minWidth: key.count > 1 ? 120 : 52, minHeight: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(.background)
                            .shadow(color: .black.opacity(0.18), radius: 0, y: 2)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.primary.opacity(0.15))
                    )
            }
        }
    }
}

/// Advanced path for people who'd rather use their own Spotify developer app.
private struct OwnKeySheet: View {
    @ObservedObject var model: AppModel
    var dismiss: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Use your own Spotify key")
                .font(.system(size: 18, weight: .bold))
            Text("Make a free app in Spotify's developer dashboard (your account needs Premium), tick Web API, and add this Redirect URI:")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(AppConfig.redirectURI)
                    .font(.system(size: 13, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary))
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AppConfig.redirectURI, forType: .string)
                    copied = true
                }
                Spacer()
                Button("Open dashboard") {
                    NSWorkspace.shared.open(URL(string: "https://developer.spotify.com/dashboard")!)
                }
                .buttonStyle(.link)
            }
            TextField("Client ID", text: $model.ownClientID)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
            HStack {
                if model.hasBuiltInApp {
                    Button("Use Tunepie's sign-in") {
                        model.useOwnKey = false
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel", action: dismiss)
                Button("Continue") {
                    model.useOwnKey = true
                    dismiss()
                    Task { await model.connect() }
                }
                .buttonStyle(.borderedProminent)
                .tint(Brand.blue)
                .disabled(model.ownClientID.trimmingCharacters(in: .whitespaces).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}
