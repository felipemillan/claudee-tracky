// AppDelegate.swift
// Owns the app's lifecycle, the shared UsageStore, and the periodic refresh
// loop. Runs as an accessory (menu bar only, no Dock icon, no main window).

import AppKit

/// Posted whenever the user asks to show the island panel (menu item or
/// hotkey). The panel itself is owned by another module; this notification
/// decouples AppDelegate from that implementation so both can build
/// independently.
public extension Notification.Name {
    static let trackyShowIsland = Notification.Name("com.fmillan.tracky.showIsland")
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {

    /// Shared accessor so other modules (e.g. the island panel) can reach
    /// the running app delegate and its store without their own singleton.
    public private(set) static var shared: AppDelegate?

    /// Single source of truth for provider usage, shared across the whole app.
    public let store: UsageStore

    /// Canonical app environment: settings + usage stores plus every
    /// feature-owned conformer (history, notifications, keep-awake, login
    /// item), all attached here at launch so every consumer — the Settings
    /// window, the menu bar label, the Island — reads from one instance.
    public let environment: AppEnvironment

    /// Owns the island panel's lifecycle (positioning, show/hide, hotkey).
    private var islandController: IslandController?

    /// Watches `~/.claude/projects` and kicks an incremental reindex once
    /// writes settle.
    private var fileWatcher: FileWatcher?

    /// Fallback refresh interval used only before `environment.settingsStore`
    /// has loaded (never actually observed — SettingsStore loads
    /// synchronously in its initializer).
    public var refreshInterval: Duration = .seconds(30)

    private var refreshTask: Task<Void, Never>?
    private var showIslandObserver: NSObjectProtocol?

    public override init() {
        let usageStore = UsageStore(sources: [
            ClaudeCodeSource(),
            AntigravitySource(),
            CodexSource(),
        ])
        self.store = usageStore
        self.environment = AppEnvironment(
            settingsStore: SettingsStore(),
            usageStore: usageStore,
            historyStore: HistoryStore(),
            thresholdNotifier: ThresholdNotifier(),
            keepAwakeController: KeepAwakeManager(),
            loginItemController: LoginItemController()
        )
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        NSApp.setActivationPolicy(.accessory)

        // Owns the hotkey (⌥⌘U) registration as a side effect of init.
        islandController = IslandController(store: store)

        showIslandObserver = NotificationCenter.default.addObserver(
            forName: .trackyShowIsland,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.islandController?.show()
            }
        }

        // Every successful refresh feeds the history store and the
        // threshold notifier — this is their only wiring point, per the
        // Core spec's `onRefreshCompleted` hook.
        store.onRefreshCompleted = { [weak self] combined in
            guard let self else { return }
            Task { @MainActor in
                if let historyStore = self.environment.historyStore {
                    var usedPercentByProvider: [Provider: Double] = [:]
                    for (provider, usage) in combined.byProvider {
                        usedPercentByProvider[provider] = usage.quotas.map(\.usedPercent).max() ?? 0
                    }
                    let snapshot = HistorySnapshot(
                        usedPercentByProvider: usedPercentByProvider,
                        totalTokens: combined.totalTokens.total
                    )
                    await historyStore.record(snapshot)
                }
                if let thresholdNotifier = self.environment.thresholdNotifier {
                    await thresholdNotifier.evaluate(combined, settings: self.environment.settingsStore.settings)
                }
            }
        }

        // Sync keep-awake / login-item state to whatever was last persisted,
        // so a relaunch honors the user's saved preference immediately
        // rather than waiting for the next Settings toggle.
        environment.keepAwakeController?.setEnabled(environment.settingsStore.settings.keepAwakeEnabled)
        if environment.settingsStore.settings.launchAtLogin,
           let loginItemController = environment.loginItemController,
           loginItemController.isEnabled == false {
            try? loginItemController.setEnabled(true)
        }

        // Load persisted history from disk right away (rather than lazily on
        // first record/query) so a chart opened immediately after launch has
        // data to show.
        if let historyStore = environment.historyStore {
            Task { _ = await historyStore.recentSnapshots(limit: 1) }
        }

        // Watch ~/.claude/projects for changes and trigger an incremental
        // reindex once writes settle. No-ops harmlessly if the directory
        // doesn't exist yet (Claude Code never run on this machine).
        let watcher = FileWatcher(directory: JSONLIndexer.defaultRoot) { [weak self] in
            Task { @MainActor in
                await self?.store.refreshProvider(.claudeCode)
            }
        }
        watcher.start()
        fileWatcher = watcher

        // Kick off an immediate refresh, then keep refreshing on a timer
        // whose interval is re-read from Settings every second, so changing
        // "Polling Interval" in the Settings window retimes the loop without
        // needing an app restart.
        refreshTask = Task { [weak self] in
            guard let self else { return }
            await self.store.refresh()
            while !Task.isCancelled {
                let intervalSeconds = max(self.environment.settingsStore.settings.refreshInterval, 1)
                var waited = 0
                while waited < intervalSeconds {
                    do {
                        try await Task.sleep(for: .seconds(1))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    waited += 1
                    // A shorter interval was set mid-wait — stop waiting now.
                    if self.environment.settingsStore.settings.refreshInterval <= waited {
                        break
                    }
                }
                guard !Task.isCancelled else { break }
                await self.store.refresh()
            }
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        refreshTask?.cancel()
        refreshTask = nil
        fileWatcher?.stop()
        fileWatcher = nil
        if let showIslandObserver {
            NotificationCenter.default.removeObserver(showIslandObserver)
            self.showIslandObserver = nil
        }
        if let keepAwakeManager = environment.keepAwakeController as? KeepAwakeManager {
            Task { await keepAwakeManager.shutdown() }
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // LSUIElement app with no regular windows — never quit just because
        // a window closed.
        false
    }

    /// Requests that the island panel become visible. Posts a notification
    /// rather than calling the panel controller directly so this file has
    /// no compile-time dependency on that (separately owned) module.
    public func showIsland() {
        NotificationCenter.default.post(name: .trackyShowIsland, object: nil)
    }

    /// Triggers an out-of-band refresh (e.g. from the "Refresh" menu item).
    public func requestRefresh() {
        Task { await store.refresh() }
    }

    public func quit() {
        NSApplication.shared.terminate(nil)
    }
}
