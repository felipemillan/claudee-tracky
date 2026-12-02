// TrackyApp.swift
// App entry point. The menu bar item is a small dropdown menu (Show Island,
// Refresh, Settings…, Quit) — the actual usage display is a custom NSPanel
// ("island") owned by another module, not a MenuBarExtra popover.

import SwiftUI

@main
@MainActor
struct TrackyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            Button("Show Island") {
                appDelegate.showIsland()
            }
            Button("Refresh") {
                appDelegate.requestRefresh()
            }
            .disabled(appDelegate.store.isRefreshing)

            Divider()

            Button("Settings…") {
                SettingsWindowController.show(environment: appDelegate.environment)
            }

            Divider()

            Button("Quit") {
                appDelegate.quit()
            }
            .keyboardShortcut("q")
        } label: {
            MenuBarLabel(store: appDelegate.store, mode: appDelegate.environment.settingsStore.settings.menuBarMode)
        }
        .menuBarExtraStyle(.menu)
    }
}
