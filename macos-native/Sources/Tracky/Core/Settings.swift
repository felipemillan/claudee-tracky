// Settings.swift
// User-configurable preferences, persisted as JSON under one UserDefaults
// key. Mirrors the Rust `Settings` contract field-for-field (see the ported
// spec) so a future sync/import path has nothing to translate.

import Foundation
import Observation

// MARK: - Settings

/// Persisted user preferences. Every field has a default matching the Rust
/// app so first-run behavior is identical.
public struct Settings: Codable, Sendable, Equatable {

    /// Menu bar display mode.
    public enum MenuBarMode: String, Codable, Sendable, CaseIterable {
        case full
        case compact
        case iconOnly = "icon_only"
    }

    /// Theme preference.
    public enum Theme: String, Codable, Sendable, CaseIterable {
        case light
        case dark
        case system
    }

    /// Polling interval in seconds. Valid values: 15, 30, 60, 120, 300.
    /// Default: 30.
    public var refreshInterval: Int = 30

    /// Percentage thresholds for usage alerts. Fires when usage percentage
    /// first reaches or exceeds each threshold.
    /// Default: [75, 80, 90, 95, 100].
    public var thresholds: [Int] = [75, 80, 90, 95, 100]

    /// Theme preference. Default: `.system`.
    public var theme: Theme = .system

    /// Launch app on system startup. Default: false.
    public var launchAtLogin: Bool = false

    /// Minimize to tray instead of quitting on window close. Default: true.
    public var minimizeToTray: Bool = true

    /// Enable OS-level usage threshold notifications. Default: true.
    public var notificationsEnabled: Bool = true

    /// Custom API token overrides Keychain lookup entirely. If set, the
    /// Keychain is never touched to fetch OAuth credentials. Default: nil.
    public var customToken: String? = nil

    /// Menu bar display mode. Default: `.full`.
    public var menuBarMode: MenuBarMode = .full

    /// Keep the display/system awake while Tracky is actively tracking.
    /// Default: false.
    public var keepAwakeEnabled: Bool = false

    public init(
        refreshInterval: Int = 30,
        thresholds: [Int] = [75, 80, 90, 95, 100],
        theme: Theme = .system,
        launchAtLogin: Bool = false,
        minimizeToTray: Bool = true,
        notificationsEnabled: Bool = true,
        customToken: String? = nil,
        menuBarMode: MenuBarMode = .full,
        keepAwakeEnabled: Bool = false
    ) {
        self.refreshInterval = refreshInterval
        self.thresholds = thresholds
        self.theme = theme
        self.launchAtLogin = launchAtLogin
        self.minimizeToTray = minimizeToTray
        self.notificationsEnabled = notificationsEnabled
        self.customToken = customToken
        self.menuBarMode = menuBarMode
        self.keepAwakeEnabled = keepAwakeEnabled
    }

    enum CodingKeys: String, CodingKey {
        case refreshInterval = "refresh_interval"
        case thresholds
        case theme
        case launchAtLogin = "autostart"
        case minimizeToTray = "minimize_to_tray"
        case notificationsEnabled = "notifications_enabled"
        case customToken = "custom_token"
        case menuBarMode = "menu_bar_mode"
        case keepAwakeEnabled = "keep_awake_enabled"
    }

    /// Migration-safe decoding: any field missing from persisted JSON (e.g.
    /// an older version of Settings) falls back to its default instead of
    /// throwing, so a partially-stale settings.json never crashes the app.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Settings()
        self.refreshInterval = try container.decodeIfPresent(Int.self, forKey: .refreshInterval) ?? defaults.refreshInterval
        self.thresholds = try container.decodeIfPresent([Int].self, forKey: .thresholds) ?? defaults.thresholds
        self.theme = try container.decodeIfPresent(Theme.self, forKey: .theme) ?? defaults.theme
        self.launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin
        self.minimizeToTray = try container.decodeIfPresent(Bool.self, forKey: .minimizeToTray) ?? defaults.minimizeToTray
        self.notificationsEnabled = try container.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? defaults.notificationsEnabled
        self.customToken = try container.decodeIfPresent(String.self, forKey: .customToken) ?? defaults.customToken
        self.menuBarMode = try container.decodeIfPresent(MenuBarMode.self, forKey: .menuBarMode) ?? defaults.menuBarMode
        self.keepAwakeEnabled = try container.decodeIfPresent(Bool.self, forKey: .keepAwakeEnabled) ?? defaults.keepAwakeEnabled
    }
}

// MARK: - SettingsStore

/// Observable, @MainActor-isolated owner of `Settings`. Persists to
/// UserDefaults (JSON-encoded under one key) on every mutation.
@MainActor
@Observable
public final class SettingsStore {

    /// UserDefaults key the JSON-encoded `Settings` blob is stored under.
    public static let defaultsKey = "com.fmillan.tracky.settings"

    /// Current settings. Mutating this (directly, or via the convenience
    /// setters below) persists immediately.
    public var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            persist()
        }
    }

    private let defaults: UserDefaults

    /// - Parameter defaults: UserDefaults suite to persist into. Defaults to
    ///   `.standard`; tests should inject an isolated suite.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.settings = Self.load(from: defaults)
    }

    /// Loads persisted settings from `defaults`, or `Settings()` (all
    /// defaults) if nothing is stored or the stored blob fails to decode.
    public static func load(from defaults: UserDefaults) -> Settings {
        guard let data = defaults.data(forKey: defaultsKey) else {
            return Settings()
        }
        do {
            return try JSONDecoder().decode(Settings.self, from: data)
        } catch {
            // Silently fall back to defaults on parse error.
            return Settings()
        }
    }

    /// Resets every field to its default value and persists immediately.
    public func resetToDefaults() {
        settings = Settings()
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(settings)
            defaults.set(data, forKey: Self.defaultsKey)
        } catch {
            // Persisting is best-effort; a failed encode leaves the previous
            // on-disk value in place rather than crashing.
        }
    }
}
