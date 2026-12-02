// HotKey.swift
// A minimal global hotkey using Carbon's RegisterEventHotKey — NOT NSEvent
// global monitors, which require Accessibility permission. RegisterEventHotKey
// works system-wide without any special entitlement or permission prompt.

import Carbon
import Foundation

/// Registers a single global keyboard shortcut and invokes a handler when it
/// fires. Backed by Carbon's Hot Key Manager, which is the only
/// permission-free way to get a truly global shortcut on macOS.
@MainActor
public final class HotKey {

    /// Default shortcut for toggling the Island: ⌥⌘U.
    public static let defaultKeyCode: UInt32 = 32 // kVK_ANSI_U
    public static let defaultModifiers: UInt32 = UInt32(optionKey | cmdKey)

    // These Carbon references are only ever touched from `init` (on the
    // main actor) and `deinit` (nonisolated by language rule, but in
    // practice torn down on the same thread as init for this app's
    // lifecycle). Carbon's opaque refs aren't Sendable, so we opt out of
    // actor isolation checking for just these two teardown-only fields.
    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var eventHandler: EventHandlerRef?
    private let handler: () -> Void
    private let hotKeyID: EventHotKeyID

    /// Monotonically increasing signature/id so multiple HotKey instances
    /// (unlikely, but safe) never collide.
    private static var nextID: UInt32 = 1

    /// Registers a global hotkey and calls `handler` (on the main actor)
    /// each time it's pressed. Returns nil if registration failed.
    public init?(keyCode: UInt32 = HotKey.defaultKeyCode,
                 modifiers: UInt32 = HotKey.defaultModifiers,
                 handler: @escaping () -> Void) {
        self.handler = handler
        let id = HotKey.nextID
        HotKey.nextID += 1
        self.hotKeyID = EventHotKeyID(signature: OSType(0x5452_4B59) /* "TRKY" */, id: id)

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: OSType(kEventHotKeyPressed)
        )

        // Install a process-wide Carbon event handler once; route the actual
        // callback back into this instance via a captured box registered as
        // user data.
        let selfBox = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData in
                guard let eventRef, let userData else { return noErr }
                var receivedID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &receivedID
                )
                guard status == noErr else { return status }
                let instance = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
                if receivedID.id == instance.hotKeyID.id {
                    MainActor.assumeIsolated {
                        instance.handler()
                    }
                }
                return noErr
            },
            1,
            &eventType,
            selfBox,
            &eventHandler
        )

        guard installStatus == noErr else { return nil }

        var ref: EventHotKeyRef?
        let registerStatus = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        guard registerStatus == noErr, let ref else {
            if let eventHandler {
                RemoveEventHandler(eventHandler)
            }
            return nil
        }
        self.hotKeyRef = ref
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
    }
}

/// Convenience free function matching the requested API shape: registers a
/// global hotkey and returns the token that keeps it alive. Callers must
/// retain the returned `HotKey` for as long as the shortcut should work.
@MainActor
@discardableResult
public func registerHotKey(
    keyCode: UInt32 = HotKey.defaultKeyCode,
    modifiers: UInt32 = HotKey.defaultModifiers,
    handler: @escaping () -> Void
) -> HotKey? {
    HotKey(keyCode: keyCode, modifiers: modifiers, handler: handler)
}
