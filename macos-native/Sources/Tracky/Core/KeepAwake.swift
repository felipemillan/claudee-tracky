// KeepAwake.swift
// `KeepAwakeControlling` conformer. Prevents macOS sleep via three
// IOKit power assertions (display / idle / system) held for the duration
// of a session, plus a background loop that posts a tiny synthetic mouse
// jiggle every 10-15s to fool idle-detection tools (screen lock timers,
// away-status indicators) the same way the caffeinate-based Rust
// implementation did — without shelling out to a subprocess.
//
// Leak-prevention contract (see spec): a generation counter invalidates
// any previously-running background loop the moment a new session starts
// or the session is stopped, so there is never more than one active loop
// and never a stacked/duplicate set of assertions. `shutdown()` is
// belt-and-suspenders cleanup for app termination; assertions are also
// reclaimed by the OS automatically if the process dies without it.

import Foundation
import IOKit.pwr_mgt
import CoreGraphics

// MARK: - Errors

/// Failures the keep-awake actor can throw. Reason strings are static and
/// never include timer durations, timestamps, or any user/secret data.
public enum KeepAwakeError: LocalizedError {
    case assertionCreationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .assertionCreationFailed(let reason):
            return "Failed to create power assertion: \(reason)"
        }
    }
}

// MARK: - KeepAwakeActor

/// Internal state holder. Serializes every mutation of the assertion set,
/// the generation counter, and the background jiggle loop.
actor KeepAwakeActor {
    private var assertionIDs: [IOPMAssertionID] = []
    private var generation: UInt64 = 0
    private var backgroundTask: Task<Void, Never>?

    /// True while at least one power assertion is currently held.
    var isActive: Bool { !assertionIDs.isEmpty }

    /// Creates the three power assertions and starts the jiggle loop.
    /// Idempotent: calling this while already active first tears down the
    /// prior session's assertions/loop (via `stop()`) so enabling twice in
    /// a row never stacks assertions.
    func start() throws {
        stop()

        generation = generation &+ 1
        let myGeneration = generation

        try createAssertions()

        backgroundTask = Task { [weak self] in
            guard let self else { return }
            await self.runLoop(generation: myGeneration)
        }
    }

    /// Releases every held assertion and cancels the background loop.
    /// Safe to call when already stopped (no-op beyond incrementing the
    /// generation, which is harmless).
    func stop() {
        generation = generation &+ 1
        releaseAllAssertions()
        backgroundTask?.cancel()
        backgroundTask = nil
    }

    /// Idempotent cleanup for app shutdown. Equivalent to `stop()`; kept as
    /// a distinctly-named entry point so call sites read intent clearly.
    func shutdown() {
        stop()
    }

    private func createAssertions() throws {
        let specs: [(CFString, String)] = [
            (kIOPMAssertionTypeNoDisplaySleep as CFString, "Keep Awake: display"),
            (kIOPMAssertionTypeNoIdleSleep as CFString, "Keep Awake: idle"),
            (kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, "Keep Awake: system"),
        ]

        var created: [IOPMAssertionID] = []
        for (type, reason) in specs {
            var id: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(
                type,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason as CFString,
                &id
            )
            guard status == kIOReturnSuccess else {
                for partial in created {
                    IOPMAssertionRelease(partial)
                }
                assertionIDs = []
                throw KeepAwakeError.assertionCreationFailed("IOReturn \(status)")
            }
            created.append(id)
        }
        assertionIDs = created
    }

    private func releaseAllAssertions() {
        for id in assertionIDs {
            IOPMAssertionRelease(id)
        }
        assertionIDs = []
    }

    /// Loops every 10-15s (randomized) posting a mouse jiggle, exiting as
    /// soon as `generation` no longer matches — i.e. a newer session
    /// started, or this one was stopped.
    private func runLoop(generation myGeneration: UInt64) async {
        while !Task.isCancelled {
            guard myGeneration == generation else { return }

            let waitMs = UInt64.random(in: 10_000...15_000)
            try? await Task.sleep(nanoseconds: waitMs * 1_000_000)

            guard myGeneration == generation else { return }
            Self.jiggleMouse()
        }
    }

    /// Posts a synthetic ~1-4px mouse move at the current cursor location.
    /// Runs off the main actor (this is an `actor`-isolated method), which
    /// is fine — `CGEvent` posting has no main-thread requirement.
    private static func jiggleMouse() {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let probe = CGEvent(source: source) else { return }

        let current = probe.location
        var dx = Double.random(in: -4...4)
        var dy = Double.random(in: -4...4)
        if abs(dx) < 1.0 && abs(dy) < 1.0 {
            dx = 1.0
            dy = 1.0
        }

        let target = CGPoint(x: max(0, current.x + dx), y: max(0, current.y + dy))
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: .mouseMoved,
            mouseCursorPosition: target,
            mouseButton: .left
        ) else { return }

        event.post(tap: .cghidEventTap)
    }
}

// MARK: - KeepAwakeManager (Core protocol conformer)

/// `@MainActor` wrapper conforming to Core's `KeepAwakeControlling`. Owns a
/// `KeepAwakeActor` and mirrors its active/inactive state into a
/// synchronously-readable `isActive` for SwiftUI bindings, updated
/// immediately on `setEnabled` rather than waiting for the actor hop.
@MainActor
public final class KeepAwakeManager: KeepAwakeControlling {
    public static let shared = KeepAwakeManager()

    /// Whether a keep-awake assertion is currently held. Updated
    /// synchronously by `setEnabled` so SwiftUI toggles reflect the
    /// requested state immediately; reconciled against the actor's actual
    /// assertion state on any observed mismatch is unnecessary here since
    /// `setEnabled` is the only mutator and always succeeds or throws
    /// before flipping this flag.
    public private(set) var isActive: Bool = false

    private let actor: KeepAwakeActor

    public init() {
        self.actor = KeepAwakeActor()
    }

    /// Enables or disables the keep-awake assertions. Idempotent — enabling
    /// while already enabled tears down and recreates rather than stacking
    /// assertions; disabling while already disabled is a no-op.
    public func setEnabled(_ enabled: Bool) {
        guard enabled != isActive else { return }
        let actor = self.actor
        if enabled {
            isActive = true
            Task {
                do {
                    try await actor.start()
                } catch {
                    // Assertion creation failed — reflect the real (inactive)
                    // state rather than claiming success.
                    await MainActor.run { [weak self] in
                        self?.isActive = false
                    }
                }
            }
        } else {
            isActive = false
            Task {
                await actor.stop()
            }
        }
    }

    /// Idempotent cleanup for app termination — releases every held
    /// assertion and cancels the background loop. Belt-and-suspenders: the
    /// OS reclaims IOKit power assertions automatically when the process
    /// exits, even if this is never called.
    public func shutdown() async {
        isActive = false
        await actor.shutdown()
    }
}
