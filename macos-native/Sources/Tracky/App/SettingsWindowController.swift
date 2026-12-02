// SettingsWindowController.swift
// Hosts `SettingsView` in a plain AppKit `NSWindow` rather than a SwiftUI
// `Scene`. A `MenuBarExtra`-based, `.accessory`-policy app has no Dock icon
// and no regular window scene to hang a `Settings` scene off of, so the
// window is opened imperatively from the menu bar's "Settings…" item.
//
// Single-instance: repeated calls to `show()` bring the same window forward
// instead of creating duplicates. The window's frame is remembered across
// launches via `setFrameAutosaveName`, and it centers only the first time
// it's ever shown (before any autosaved frame exists).

import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController {

    /// Shared instance so every "Settings…" invocation reuses one window.
    static let shared = SettingsWindowController()

    private static let frameAutosaveName = "com.fmillan.tracky.settingsWindow"

    /// Designated entry point. Creates the window lazily on first call,
    /// then reuses it. Activates the app so text fields (token entry, etc.)
    /// accept keyboard input immediately — required because the app runs
    /// as an `.accessory` with no other path to becoming key.
    static func show(environment: AppEnvironment) {
        shared.configureIfNeeded(environment: environment)
        NSApp.activate(ignoringOtherApps: true)
        shared.window?.makeKeyAndOrderFront(nil)
    }

    /// Private, parameterless init so `shared` can exist before an
    /// `AppEnvironment` is available; the real environment is attached in
    /// `configureIfNeeded(environment:)` on first `show`.
    private init() {
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var configured = false

    private func configureIfNeeded(environment: AppEnvironment) {
        guard !configured else { return }
        configured = true

        let hostingController = NSHostingController(
            rootView: SettingsView()
                .environment(\.trackyEnvironment, environment)
        )

        let window = NSWindow(contentViewController: hostingController)
        window.title = "Tracky Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName(Self.frameAutosaveName)

        // Only center if no autosaved frame exists yet (first-ever open).
        if !window.setFrameUsingName(Self.frameAutosaveName) {
            window.center()
        }

        self.window = window
    }
}
