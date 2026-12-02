// SettingsView.swift
// The native Settings surface — a SwiftUI Form driven entirely by
// `SettingsStore`. Mirrors the Tauri dashboard's Settings tab, minus the
// two toggles/values Core does not have a verified source for (spend
// tracking, plan display, etc. live elsewhere). Every field change persists
// immediately via `SettingsStore.settings`'s didSet.

import SwiftUI

/// Root settings view, hosted in its own `NSWindow` by
/// `SettingsWindowController`. Reads/writes through the app's shared
/// `AppEnvironment` (injected via `.environment(\.trackyEnvironment, ...)`).
struct SettingsView: View {
    @Environment(\.trackyEnvironment) private var environment

    var body: some View {
        Group {
            if let environment {
                SettingsForm(environment: environment)
            } else {
                // No environment injected (e.g. an Xcode preview) — render
                // a disabled placeholder rather than crash.
                ContentUnavailableView(
                    "Settings Unavailable",
                    systemImage: "gearshape",
                    description: Text("No app environment is available.")
                )
            }
        }
        .frame(minWidth: 460, idealWidth: 480, minHeight: 520)
    }
}

/// The actual form, split out so it can bind directly to a non-optional
/// `AppEnvironment` and its stores.
private struct SettingsForm: View {
    let environment: AppEnvironment

    private var settingsStore: SettingsStore { environment.settingsStore }

    private static let refreshIntervals = [15, 30, 60, 120, 300]
    private static let availableThresholds = [75, 80, 90, 95, 100]

    /// Local, non-persisted state for the "reset to defaults" confirmation.
    @State private var showingResetConfirmation = false

    /// Whether the custom token field shows plaintext or dots.
    @State private var showToken = false

    /// Surfaces a login-item error (e.g. user declined, sandbox denial)
    /// without crashing — Core's protocol throws, this view is the one
    /// place that has to handle it.
    @State private var loginItemError: String?

    var body: some View {
        Form {
            generalSection
            notificationsSection
            authenticationSection
            menuBarSection
            appearanceSection
            keepAwakeSection
            footerSection
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .alert(
            "Couldn't Update Login Item",
            isPresented: Binding(
                get: { loginItemError != nil },
                set: { if !$0 { loginItemError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(loginItemError ?? "")
        }
        .confirmationDialog(
            "Reset all settings to their defaults?",
            isPresented: $showingResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset to Defaults", role: .destructive) {
                settingsStore.resetToDefaults()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: General

    private var generalSection: some View {
        Section("General") {
            Picker("Polling Interval", selection: refreshIntervalBinding) {
                ForEach(Self.refreshIntervals, id: \.self) { seconds in
                    Text(intervalLabel(seconds)).tag(seconds)
                }
            }
            .help("How often Tracky polls Claude usage from Anthropic.")

            Toggle("Start at Login", isOn: launchAtLoginBinding)
                .help("Launch Tracky automatically when you sign in.")

            Toggle("Launch Minimized", isOn: minimizeToTrayBinding)
                .help("Start hidden in the menu bar with no window displayed.")
        }
    }

    // MARK: Notifications

    private var notificationsSection: some View {
        Section("Notifications") {
            Toggle("Desktop Alerts", isOn: notificationsEnabledBinding)
                .help("Enable native alerts when threshold limits are breached.")

            if settingsStore.settings.notificationsEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Notify at Thresholds")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 16) {
                        ForEach(Self.availableThresholds, id: \.self) { threshold in
                            Toggle(
                                "\(threshold)%",
                                isOn: thresholdBinding(threshold)
                            )
                            .toggleStyle(.checkbox)
                        }
                    }
                }
            }
        }
    }

    // MARK: Authentication

    private var authenticationSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label("Custom Anthropic Token / API Key", systemImage: "lock")
                    .font(.subheadline.weight(.semibold))

                Text("By default, Tracky reads the OAuth access token from your system Keychain (configured by Claude Code CLI). If you want to override it, paste your custom token here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Group {
                        if showToken {
                            TextField("OAuth AccessToken (sk-ant-oat...) or API Key (sk-ant-api...)", text: customTokenBinding)
                        } else {
                            SecureField("OAuth AccessToken (sk-ant-oat...) or API Key (sk-ant-api...)", text: customTokenBinding)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))

                    Button {
                        showToken.toggle()
                    } label: {
                        Image(systemName: showToken ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(showToken ? "Hide token" : "Show token")
                }
            }
        } header: {
            Text("Authentication")
        }
    }

    // MARK: Menu Bar Display

    private var menuBarSection: some View {
        Section("Menu Bar Display") {
            Picker("Display Mode", selection: menuBarModeBinding) {
                Text("Full").tag(Settings.MenuBarMode.full)
                Text("Compact").tag(Settings.MenuBarMode.compact)
                Text("Icon Only").tag(Settings.MenuBarMode.iconOnly)
            }
            .pickerStyle(.segmented)

            Text(menuBarPreview)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private var menuBarPreview: String {
        switch settingsStore.settings.menuBarMode {
        case .full:
            return Formatting.menuBarLabel(mode: .full, peakPercent: 42, providerGlyph: "C")
        case .compact:
            return Formatting.menuBarLabel(mode: .compact, peakPercent: 42)
        case .iconOnly:
            return Formatting.menuBarLabel(mode: .iconOnly, peakPercent: nil)
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        Section("Appearance") {
            Picker("Theme", selection: themeBinding) {
                Label("Light", systemImage: "sun.max").tag(Settings.Theme.light)
                Label("Dark", systemImage: "moon").tag(Settings.Theme.dark)
                Label("System", systemImage: "laptopcomputer").tag(Settings.Theme.system)
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: Keep Awake

    private var keepAwakeSection: some View {
        Section {
            Toggle("Keep Awake", isOn: keepAwakeBinding)
                .help("Prevents display/system/disk sleep while enabled.")

            Text("Prevents display/system/disk sleep and nudges the mouse every 10–15s. If the mouse doesn't visibly move, grant Accessibility access in System Settings → Privacy & Security → Accessibility.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Keep Awake")
        }
    }

    // MARK: Footer

    private var footerSection: some View {
        Section {
            HStack {
                Button("Reset to Defaults") {
                    showingResetConfirmation = true
                }
                Spacer()
            }
        }
    }

    // MARK: - Bindings

    private var refreshIntervalBinding: Binding<Int> {
        Binding(
            get: { settingsStore.settings.refreshInterval },
            set: { settingsStore.settings.refreshInterval = $0 }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.launchAtLogin },
            set: { newValue in
                guard let controller = environment.loginItemController else {
                    // No conformer wired in yet — persist the preference so
                    // it takes effect once the feature is available, but
                    // don't pretend the OS-level registration happened.
                    settingsStore.settings.launchAtLogin = newValue
                    return
                }
                do {
                    try controller.setEnabled(newValue)
                    settingsStore.settings.launchAtLogin = newValue
                } catch {
                    loginItemError = error.localizedDescription
                }
            }
        )
    }

    private var minimizeToTrayBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.minimizeToTray },
            set: { settingsStore.settings.minimizeToTray = $0 }
        )
    }

    private var notificationsEnabledBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.notificationsEnabled },
            set: { settingsStore.settings.notificationsEnabled = $0 }
        )
    }

    private func thresholdBinding(_ threshold: Int) -> Binding<Bool> {
        Binding(
            get: { settingsStore.settings.thresholds.contains(threshold) },
            set: { isOn in
                var thresholds = Set(settingsStore.settings.thresholds)
                if isOn {
                    thresholds.insert(threshold)
                } else {
                    thresholds.remove(threshold)
                }
                settingsStore.settings.thresholds = thresholds.sorted()
            }
        )
    }

    private var customTokenBinding: Binding<String> {
        Binding(
            get: { settingsStore.settings.customToken ?? "" },
            set: { settingsStore.settings.customToken = $0.isEmpty ? nil : $0 }
        )
    }

    private var menuBarModeBinding: Binding<Settings.MenuBarMode> {
        Binding(
            get: { settingsStore.settings.menuBarMode },
            set: { settingsStore.settings.menuBarMode = $0 }
        )
    }

    private var themeBinding: Binding<Settings.Theme> {
        Binding(
            get: { settingsStore.settings.theme },
            set: { settingsStore.settings.theme = $0 }
        )
    }

    private var keepAwakeBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.keepAwakeEnabled },
            set: { newValue in
                settingsStore.settings.keepAwakeEnabled = newValue
                environment.keepAwakeController?.setEnabled(newValue)
            }
        )
    }

    private func intervalLabel(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m"
    }
}
