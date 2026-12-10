import AppKit
import SwiftUI

/// Shown once onboarding is finished.
struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tunepie")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                    Text("Version \(AppConfig.version)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)

            Form {
                if model.needsReauth {
                    Section {
                        LabeledContent("Tunepie needs one more permission for Liked Songs.") {
                            Button("Sign In Again") { Task { await model.connect() } }
                        }
                    }
                }

                Section {
                    LabeledContent("Spotify") {
                        HStack(spacing: 10) {
                            Text(model.userName ?? "Connected")
                                .foregroundStyle(.secondary)
                            Button("Log Out") { model.disconnect() }
                        }
                    }
                }

                Section {
                    Picker("Shortcut", selection: $model.hotKeyPreset) {
                        ForEach(HotKeyPreset.allCases) { Text($0.title).tag($0) }
                    }
                    if model.hotKeyFailed {
                        Text("Another app already uses this shortcut. Pick a different one.")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                    }
                    Toggle("Open at login", isOn: $model.launchAtLogin)
                }

                if let error = model.settingsError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
        }
        .frame(width: 440, height: model.needsReauth ? 380 : 300)
    }
}

/// Picks onboarding or settings, and swaps when onboarding finishes.
struct RootView: View {
    @ObservedObject var model: AppModel
    var close: () -> Void

    var body: some View {
        if model.showsOnboarding {
            OnboardingView(model: model, close: close)
        } else {
            SettingsView(model: model)
        }
    }
}
