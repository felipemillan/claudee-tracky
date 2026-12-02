// IslandPanel.swift
// The borderless, non-activating floating panel that hosts the Dynamic
// Island-style overlay. Lives above normal windows, floats on every Space,
// and is never a Dock / Cmd-Tab citizen.

import AppKit

@MainActor
public final class IslandPanel: NSPanel {

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        isMovable = false
        isReleasedWhenClosed = false

        // Keep this window out of the Dock, Cmd-Tab switcher, Mission
        // Control's window list, and window-cycling.
        isExcludedFromWindowsMenu = true
        hidesOnDeactivate = false
        animationBehavior = .none

        // Rounded, transparent chrome — the SwiftUI content itself draws the
        // actual Liquid Glass shape.
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
    }

    /// `.borderless` panels return false from `canBecomeKey` by default,
    /// which would silently eat the Escape key. We opt back in so Escape /
    /// keyboard interaction works — but we never call `makeKey` on show,
    /// only when the hotkey explicitly opens the panel with focus intent.
    public override var canBecomeKey: Bool { true }

    /// Never becomes the main window — this is a transient overlay, not app
    /// chrome.
    public override var canBecomeMain: Bool { false }
}
