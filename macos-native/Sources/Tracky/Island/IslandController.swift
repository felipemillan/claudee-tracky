// IslandController.swift
// Owns the IslandPanel's lifecycle: positioning under the notch/menu bar,
// show/hide animation, Escape-to-dismiss, click-outside-to-dismiss, and
// toggling from the global hotkey.

import AppKit
import SwiftUI

@MainActor
public final class IslandController {

    private let panel: IslandPanel
    private let store: UsageStore
    private var isExpandedBinding: Binding<Bool>!
    private var hostingController: NSHostingController<IslandView>!

    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var hotKey: HotKey?

    private(set) var isVisible = false
    private var isExpanded = false {
        didSet {
            guard oldValue != isExpanded else { return }
            reposition(animated: true)
        }
    }

    private static let collapsedSize = NSSize(width: 160, height: 36)
    private static let expandedSize = NSSize(width: 372, height: 320)
    private static let topInset: CGFloat = 6

    public init(store: UsageStore) {
        self.store = store
        self.panel = IslandPanel(contentRect: NSRect(origin: .zero, size: IslandController.collapsedSize))

        let binding = Binding<Bool>(
            get: { [weak self] in self?.isExpanded ?? false },
            set: { [weak self] newValue in self?.isExpanded = newValue }
        )
        self.isExpandedBinding = binding

        let view = IslandView(store: store, isExpanded: binding)
        let hosting = NSHostingController(rootView: view)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = .clear
        self.hostingController = hosting

        panel.contentViewController = hosting

        registerHotKeyIfNeeded()
    }

    // MARK: - Hotkey

    private func registerHotKeyIfNeeded() {
        hotKey = registerHotKey { [weak self] in
            self?.toggle()
        }
    }

    // MARK: - Public controls

    public func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    /// Shows the panel without stealing focus from whatever app the user is
    /// in. Used for passive/automatic reveals.
    public func showPassively() {
        show(activating: false)
    }

    /// Shows the panel and gives it key status — used when the user
    /// explicitly summoned it via the hotkey, so Escape and clicks work
    /// immediately.
    public func show(activating: Bool = true) {
        reposition(animated: false)

        if activating {
            panel.orderFrontRegardless()
            panel.makeKey()
        } else {
            panel.orderFrontRegardless()
        }

        isVisible = true
        installDismissMonitors()
    }

    public func hide() {
        guard isVisible else { return }
        isVisible = false
        isExpanded = false
        removeDismissMonitors()

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                self?.panel.orderOut(nil)
                self?.panel.alphaValue = 1
            }
        })
    }

    // MARK: - Positioning

    /// Centers the panel horizontally on the screen that carries the menu
    /// bar (`NSScreen.screens.first` in AppKit — the screen whose origin
    /// anchors global coordinates), top-aligned just under the menu bar /
    /// notch.
    private func reposition(animated: Bool) {
        guard let screen = NSScreen.screens.first else { return }

        let targetSize = isExpanded ? IslandController.expandedSize : IslandController.collapsedSize
        let screenFrame = screen.frame
        let menuBarHeight = screenFrame.maxY - screen.visibleFrame.maxY

        let originX = screenFrame.midX - targetSize.width / 2
        let originY = screenFrame.maxY - menuBarHeight - IslandController.topInset - targetSize.height

        let targetFrame = NSRect(
            x: originX.rounded(),
            y: originY.rounded(),
            width: targetSize.width,
            height: targetSize.height
        )

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.32
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true)
        }
    }

    // MARK: - Dismissal

    private func installDismissMonitors() {
        removeDismissMonitors()

        // Local monitor: Escape key while the panel is key, and clicks
        // outside the panel's own content that still land inside our app.
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown, event.keyCode == 53 { // Escape
                self.hide()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if event.window !== self.panel {
                    self.hide()
                }
            }
            return event
        }

        // Global monitor: clicks in other applications should also dismiss
        // the Island since it floats above everything.
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hide()
        }
    }

    private func removeDismissMonitors() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
    }
}
