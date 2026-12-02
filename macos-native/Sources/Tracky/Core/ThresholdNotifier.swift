// ThresholdNotifier.swift
// Fires OS notifications when a provider's quota usage crosses configured
// percentage thresholds, deduplicating per (provider, quota window, quota
// window instance, threshold) so a poll every few seconds never re-fires a
// notification the user has already seen — even across an app restart.
//
// Conforms to `ThresholdNotifying` (see AppEnvironment.swift). Owns all its
// mutable state inside an `actor` for safe concurrent access from the
// polling loop.

import Foundation
import UserNotifications

// MARK: - Persisted dedupe state

/// Per-quota-window dedupe record: which thresholds have already fired for
/// the *current* window instance, and the raw `resetsAt` that identifies
/// that instance. When a freshly-read `QuotaWindow` reports a different
/// `resetsAt` than what's stored here, the window has rolled over to a new
/// instance and the fired set is cleared so the same thresholds can fire
/// again in the new window.
private struct WindowFireState: Codable, Sendable, Equatable {
    var resetsAt: Date?
    var firedThresholds: Set<Int>
}

// MARK: - ThresholdNotifier

/// Default `ThresholdNotifying` conformer. Persists its dedupe state to
/// `UserDefaults` (JSON-encoded, one key) so a relaunch doesn't re-fire
/// notifications for thresholds the user already saw.
public actor ThresholdNotifier: ThresholdNotifying {

    /// UserDefaults key the JSON-encoded dedupe state is stored under.
    public static let defaultsKey = "com.fmillan.tracky.thresholdNotifier.fireState"

    private let center: UNUserNotificationCenter
    private let defaults: UserDefaults

    /// Keyed by `QuotaWindow.identity(for:)` — unique across providers.
    private var fireState: [String: WindowFireState]

    /// Set once we've made exactly one authorization request this app run.
    /// We only ever *request* once (never at launch, only lazily on the
    /// first `evaluate` call where notifications are enabled); the current
    /// authorization *status* is still re-read every call so a user who
    /// grants access later in System Settings starts working without a
    /// restart.
    private var authorizationRequested = false
    private var authorizationGranted = false

    /// - Parameters:
    ///   - defaults: UserDefaults suite to persist dedupe state into.
    ///     Defaults to `.standard`; tests should inject an isolated suite.
    ///   - center: Notification center to request authorization from and
    ///     post notifications through. Defaults to `.current()`.
    public init(
        defaults: UserDefaults = .standard,
        center: UNUserNotificationCenter = .current()
    ) {
        self.defaults = defaults
        self.center = center
        self.fireState = Self.loadState(from: defaults)
    }

    // MARK: ThresholdNotifying

    public func evaluate(_ usage: CombinedUsage, settings: Settings) async {
        guard settings.notificationsEnabled, !settings.thresholds.isEmpty else { return }

        await ensureAuthorization()
        guard authorizationGranted else { return }

        var stateChanged = false
        for (provider, providerUsage) in usage.byProvider {
            // Never fire for a provider we have no real, current data for.
            guard providerUsage.availability == .ready else { continue }
            for window in providerUsage.quotas {
                stateChanged = await evaluateWindow(window, provider: provider, thresholds: settings.thresholds) || stateChanged
            }
        }
        if stateChanged { persistState() }
    }

    public func resetFiredThresholds() async {
        guard !fireState.isEmpty else { return }
        fireState.removeAll()
        persistState()
    }

    // MARK: Per-window evaluation

    /// Returns `true` if this window's dedupe state changed (so the caller
    /// knows to persist).
    private func evaluateWindow(
        _ window: QuotaWindow,
        provider: Provider,
        thresholds: [Int]
    ) async -> Bool {
        let key = window.identity(for: provider)
        var state = fireState[key] ?? WindowFireState(resetsAt: window.resetsAt, firedThresholds: [])

        // The window rolled over to a new instance (resetsAt moved forward,
        // or went from/to nil) — start a fresh fired set for it.
        if state.resetsAt != window.resetsAt {
            state = WindowFireState(resetsAt: window.resetsAt, firedThresholds: [])
        }

        // carry-forward-resets guard: a window whose resetsAt has already
        // elapsed is reporting stale usedPercent from before the rollover.
        // We have no honest basis to fire (or keep firing) against stale
        // data — clear any carried fired state and wait for a fresh poll.
        guard !window.hasRolledOver() else {
            let changed = state != fireState[key]
            fireState[key] = state
            return changed
        }

        let currentPercent = Int(window.usedPercent.rounded())

        // Usage back at (or below) zero: the window reset. Clear fired
        // thresholds so they can fire again once usage climbs back up.
        guard currentPercent > 0 else {
            let changed = state != fireState[key]
            fireState[key] = state
            return changed
        }

        // If usage dipped below a previously-fired threshold, drop it so it
        // can re-fire on the way back up, mirroring the ported dedupe rule.
        state.firedThresholds = state.firedThresholds.filter { $0 <= currentPercent }

        var newlyFired: [Int] = []
        for threshold in thresholds.sorted() where currentPercent >= threshold && !state.firedThresholds.contains(threshold) {
            state.firedThresholds.insert(threshold)
            newlyFired.append(threshold)
        }

        let changed = state != fireState[key]
        fireState[key] = state

        for threshold in newlyFired {
            await post(provider: provider, window: window, threshold: threshold)
        }

        return changed
    }

    // MARK: Notification content

    private func post(provider: Provider, window: QuotaWindow, threshold: Int) async {
        let content = UNMutableNotificationContent()
        content.title = "\(provider.displayName) — \(window.label) at \(threshold)%"

        let resetSuffix = Formatting.compactResetCountdown(until: window.resetsAt)
            .map { " Resets in \($0)." } ?? ""

        if threshold >= 100 {
            content.body = "You've reached 100% of your \(provider.displayName) \(window.label) usage limit.\(resetSuffix)"
        } else {
            content.body = "Your \(provider.displayName) \(window.label) usage has reached \(threshold)%.\(resetSuffix)"
        }
        content.sound = .default

        // Identifier includes the threshold so distinct thresholds surface
        // as distinct notifications rather than replacing one another.
        let identifier = "\(window.identity(for: provider))::\(threshold)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try? await center.add(request)
    }

    // MARK: Authorization

    /// Requests notification authorization lazily — the first time
    /// `evaluate` runs with notifications enabled, never at app launch.
    /// Re-reads the current status on every call (cheap) so a grant made
    /// later in System Settings takes effect without needing a relaunch;
    /// only ever issues the actual OS *request* once per app run.
    private func ensureAuthorization() async {
        let current = await center.notificationSettings()
        switch current.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            authorizationGranted = true
        case .denied:
            authorizationGranted = false
        case .notDetermined:
            if authorizationRequested {
                authorizationGranted = false
            } else {
                authorizationRequested = true
                authorizationGranted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            }
        @unknown default:
            authorizationGranted = false
        }
    }

    // MARK: Persistence

    private static func loadState(from defaults: UserDefaults) -> [String: WindowFireState] {
        guard let data = defaults.data(forKey: defaultsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: WindowFireState].self, from: data)) ?? [:]
    }

    private func persistState() {
        guard let data = try? JSONEncoder().encode(fireState) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
