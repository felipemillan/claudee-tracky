// SettingsTests.swift
// Coverage for Settings JSON round-trip, migration-safe decoding of missing
// fields, and SettingsStore's crash-proof handling of corrupt persisted data.

import Foundation
import Testing
@testable import Tracky

@Suite("Settings")
struct SettingsTests {

    // MARK: JSON round-trip

    @Test("Settings round-trips every field through JSON")
    func settingsRoundTrip() throws {
        var original = Settings()
        original.refreshInterval = 120
        original.thresholds = [50, 100]
        original.theme = .dark
        original.launchAtLogin = true
        original.minimizeToTray = false
        original.notificationsEnabled = false
        original.customToken = "secret-token-value"
        original.menuBarMode = .compact
        original.keepAwakeEnabled = true

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(Settings.self, from: data)
        #expect(decoded == original)
    }

    @Test("Settings encodes launchAtLogin under the \"autostart\" wire key")
    func settingsWireKeyMatchesRustContract() throws {
        var settings = Settings()
        settings.launchAtLogin = true
        let data = try JSONEncoder().encode(settings)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("\"autostart\":true"))
        #expect(!json.contains("\"launchAtLogin\""))
    }

    // MARK: Missing-field migration safety

    @Test("Settings decodes an entirely empty object to all defaults")
    func settingsDecodesEmptyObjectToDefaults() throws {
        let empty = "{}".data(using: .utf8)!
        let decoded = try JSONDecoder().decode(Settings.self, from: empty)
        #expect(decoded == Settings())
    }

    @Test("Settings decodes with only some fields present, defaulting the rest")
    func settingsDecodesPartialObject() throws {
        let partial = """
        {"theme": "dark", "menu_bar_mode": "compact"}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(Settings.self, from: partial)
        #expect(decoded.theme == .dark)
        #expect(decoded.menuBarMode == .compact)
        // Untouched fields fall back to Settings() defaults.
        #expect(decoded.refreshInterval == 30)
        #expect(decoded.thresholds == [75, 80, 90, 95, 100])
        #expect(decoded.launchAtLogin == false)
        #expect(decoded.minimizeToTray == true)
        #expect(decoded.notificationsEnabled == true)
        #expect(decoded.customToken == nil)
        #expect(decoded.keepAwakeEnabled == false)
    }

    // MARK: SettingsStore + corrupt-data fallback

    @MainActor
    @Test("SettingsStore.load falls back to defaults when nothing is stored")
    func settingsStoreLoadsDefaultsWhenEmpty() {
        let (suite, name) = makeIsolatedDefaults()
        defer { suite.removePersistentDomain(forName: name) }
        let loaded = SettingsStore.load(from: suite)
        #expect(loaded == Settings())
    }

    @MainActor
    @Test("SettingsStore.load falls back to defaults on corrupt JSON without crashing")
    func settingsStoreLoadsDefaultsOnCorruptData() {
        let (suite, name) = makeIsolatedDefaults()
        defer { suite.removePersistentDomain(forName: name) }

        // Not valid JSON at all.
        suite.set(Data([0xFF, 0x00, 0xDE, 0xAD, 0xBE, 0xEF]), forKey: SettingsStore.defaultsKey)
        let loaded = SettingsStore.load(from: suite)
        #expect(loaded == Settings())
    }

    @MainActor
    @Test("SettingsStore.load falls back to defaults on well-formed but wrong-shaped JSON")
    func settingsStoreLoadsDefaultsOnWrongShapeJSON() {
        let (suite, name) = makeIsolatedDefaults()
        defer { suite.removePersistentDomain(forName: name) }

        suite.set("[1, 2, 3]".data(using: .utf8), forKey: SettingsStore.defaultsKey)
        let loaded = SettingsStore.load(from: suite)
        #expect(loaded == Settings())
    }

    @MainActor
    @Test("SettingsStore persists mutations and a fresh store reloads them")
    func settingsStorePersistsAcrossInstances() {
        let (suite, name) = makeIsolatedDefaults()
        defer { suite.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: suite)
        store.settings.refreshInterval = 300
        store.settings.theme = .dark

        let reloaded = SettingsStore(defaults: suite)
        #expect(reloaded.settings.refreshInterval == 300)
        #expect(reloaded.settings.theme == .dark)
    }

    @MainActor
    @Test("SettingsStore.resetToDefaults restores and persists Settings()")
    func settingsStoreResetToDefaults() {
        let (suite, name) = makeIsolatedDefaults()
        defer { suite.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: suite)
        store.settings.refreshInterval = 15
        store.resetToDefaults()
        #expect(store.settings == Settings())

        let reloaded = SettingsStore.load(from: suite)
        #expect(reloaded == Settings())
    }
}

// MARK: - Test helpers

/// A fresh, isolated UserDefaults suite (unique per call) so these tests
/// never read or write the app's real persisted settings, and concurrently
/// running tests never share state.
private func makeIsolatedDefaults() -> (UserDefaults, String) {
    let name = "com.fmillan.tracky.tests.settings.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: name) else {
        fatalError("Could not create isolated UserDefaults suite for testing")
    }
    return (defaults, name)
}
