// LoginItem.swift
// `LoginItemControlling` conformer backed by ServiceManagement's
// `SMAppService.mainApp`. Reports the real registration status from the
// system rather than an optimistic assumption, and treats
// `.requiresApproval` honestly — as "not yet enabled from the user's
// perspective" rather than silently claiming success.

import Foundation
import ServiceManagement

/// Registers/unregisters Tracky as a login item using
/// `SMAppService.mainApp`, and exposes the system's own notion of current
/// status.
@MainActor
public final class LoginItemController: LoginItemControlling {

    public init() {}

    /// Whether Tracky is currently registered to launch at login.
    ///
    /// `SMAppService.mainApp.status` is authoritative and can differ from
    /// whatever was last requested (e.g. the user removed it in System
    /// Settings > Login Items, or macOS is holding it in
    /// `.requiresApproval`). Only `.enabled` counts as "on" — a status of
    /// `.requiresApproval` means macOS has not actually started launching
    /// the app at login yet, so it reads as `false` here, and callers
    /// should surface `requiresApproval` (below) to explain why.
    public var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// True when the last-known status is `.requiresApproval` — macOS has
    /// deferred the registration to System Settings > General > Login
    /// Items and the user must approve it there before it takes effect.
    /// Surfacing this lets the UI show "Enabled — needs approval in System
    /// Settings" instead of claiming the toggle fully succeeded.
    public var requiresApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    /// Registers or unregisters the login item.
    ///
    /// - `enabled == true` calls `register()`. If the resulting status is
    ///   `.requiresApproval`, this method still returns normally (the call
    ///   itself succeeded) — callers must read `isEnabled` /
    ///   `requiresApproval` afterward to know the real state; this method
    ///   never claims `isEnabled == true` on its own.
    /// - `enabled == false` calls `unregister()`.
    /// - Throws whatever `SMAppService` throws (e.g. the user declined, or
    ///   a sandbox/entitlement denial) — never swallowed into a false
    ///   "succeeded".
    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            guard SMAppService.mainApp.status != .enabled else { return }
            try SMAppService.mainApp.register()
        } else {
            guard SMAppService.mainApp.status != .notRegistered else { return }
            try SMAppService.mainApp.unregister()
        }
    }
}
