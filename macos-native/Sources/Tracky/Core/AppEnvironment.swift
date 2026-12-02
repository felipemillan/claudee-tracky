// AppEnvironment.swift
// Central @MainActor container wiring the app's shared stores together, and
// the protocol boundary between Core and the nine feature areas that build
// against it. Core defines these protocols; each feature owns its own
// concrete conformer and hands an instance to AppEnvironment at startup.
// Core does not implement any of them.

import Foundation
import SwiftUI

// MARK: - HistoryRecording

/// Records `HistorySnapshot`s over time and answers queries about recent
/// history (for charts, sparklines, etc). A conformer owns its own
/// persistence (e.g. history.json, capped at 500 entries) and is
/// responsible for its own thread-safety — mark it an `actor` or
/// `@MainActor` class as fits its implementation, the protocol only
/// requires `Sendable`.
public protocol HistoryRecording: Sendable {
    /// Appends one snapshot. Implementations decide their own retention
    /// policy (the Rust contract caps at 500 entries, oldest evicted first).
    func record(_ snapshot: HistorySnapshot) async

    /// Returns up to `limit` most recent snapshots, oldest-first.
    func recentSnapshots(limit: Int) async -> [HistorySnapshot]
}

// MARK: - ThresholdNotifying

/// Evaluates current combined usage against configured percentage
/// thresholds and fires OS notifications for newly-breached ones,
/// deduplicating within a usage window and resetting when usage drops to
/// 0% (the carry-forward-resets contract). A conformer is expected to be an
/// `actor` internally to track fired-threshold state safely.
public protocol ThresholdNotifying: Sendable {
    /// Evaluates `usage` against `settings.thresholds` and
    /// `settings.notificationsEnabled`, firing notifications for anything
    /// newly breached since the last call.
    func evaluate(_ usage: CombinedUsage, settings: Settings) async

    /// Clears all tracked "already fired" state, so the next call to
    /// `evaluate` can re-fire thresholds from scratch. Called when a usage
    /// window is known to have reset (e.g. usage observed dropping to 0%).
    func resetFiredThresholds() async
}

// MARK: - KeepAwakeControlling

/// Prevents the system from sleeping/display-sleeping while active tracking
/// is desired. Implemented with an IOKit power-assertion (or similar);
/// Core only defines the shape.
@MainActor
public protocol KeepAwakeControlling: AnyObject {
    /// Whether a keep-awake assertion is currently held.
    var isActive: Bool { get }

    /// Enables or disables the keep-awake assertion. Idempotent — calling
    /// with the current state is a no-op.
    func setEnabled(_ enabled: Bool)
}

// MARK: - LoginItemControlling

/// Registers/unregisters Tracky as a login item (launch at login), backed
/// by ServiceManagement.
@MainActor
public protocol LoginItemControlling: AnyObject {
    /// Whether Tracky is currently registered to launch at login.
    var isEnabled: Bool { get }

    /// Registers or unregisters the login item. Throws if the underlying
    /// ServiceManagement call fails (e.g. user declined, sandbox denial).
    func setEnabled(_ enabled: Bool) throws
}

// MARK: - AppEnvironment

/// Owns every shared store and hands them to SwiftUI via `.environment`.
/// Built by `AppDelegate` at launch: the two Core-owned stores
/// (`settingsStore`, `usageStore`) are always present; the four
/// feature-owned conformers are optional until their feature wires them in,
/// so Core alone still builds and runs with every feature absent.
@MainActor
@Observable
public final class AppEnvironment {
    public let settingsStore: SettingsStore
    public let usageStore: UsageStore

    /// Set by the history feature once it constructs its conformer.
    public var historyStore: (any HistoryRecording)?

    /// Set by the notifications feature once it constructs its conformer.
    public var thresholdNotifier: (any ThresholdNotifying)?

    /// Set by the keep-awake feature once it constructs its conformer.
    public var keepAwakeController: (any KeepAwakeControlling)?

    /// Set by the login-item feature once it constructs its conformer.
    public var loginItemController: (any LoginItemControlling)?

    public init(
        settingsStore: SettingsStore = SettingsStore(),
        usageStore: UsageStore,
        historyStore: (any HistoryRecording)? = nil,
        thresholdNotifier: (any ThresholdNotifying)? = nil,
        keepAwakeController: (any KeepAwakeControlling)? = nil,
        loginItemController: (any LoginItemControlling)? = nil
    ) {
        self.settingsStore = settingsStore
        self.usageStore = usageStore
        self.historyStore = historyStore
        self.thresholdNotifier = thresholdNotifier
        self.keepAwakeController = keepAwakeController
        self.loginItemController = loginItemController
    }
}

// MARK: - SwiftUI Environment

private struct AppEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppEnvironment? = nil
}

extension EnvironmentValues {
    /// The shared `AppEnvironment`, injected at the app's root view via
    /// `.environment(\.trackyEnvironment, appEnvironment)`. `nil` in any
    /// SwiftUI preview or context that hasn't wired it in.
    public var trackyEnvironment: AppEnvironment? {
        get { self[AppEnvironmentKey.self] }
        set { self[AppEnvironmentKey.self] = newValue }
    }
}
