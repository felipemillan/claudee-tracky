// MenuBarLabel.swift
// Compact text rendered in the menu bar itself. Menu bar real estate is
// tight, so this surfaces exactly one number: the highest-pressure quota
// percentage across every provider, or a quiet fallback when there's
// nothing to show yet. Renders the three `Settings.MenuBarMode` layouts
// (full / compact / iconOnly) using the shared `Formatting.menuBarLabel`
// builder so the string contract stays in one place.

import SwiftUI

public struct MenuBarLabel: View {
    private let store: UsageStore
    private let mode: Settings.MenuBarMode

    /// - Parameters:
    ///   - store: The usage store to read the current peak-pressure
    ///     percentage and tightest provider from.
    ///   - mode: Which of the three display modes to render. Defaults to
    ///     `.full` so existing call sites without a `Settings` in hand keep
    ///     working unchanged.
    public init(store: UsageStore, mode: Settings.MenuBarMode = .full) {
        self.store = store
        self.mode = mode
    }

    public var body: some View {
        Text(labelText)
            // Monospaced digits keep the percentage from reflowing the menu
            // bar as it ticks (e.g. "9%" -> "10%"); a fixed-width leading
            // alignment keeps the glyph anchored so the whole label doesn't
            // jitter left/right as the digit count changes.
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
    }

    /// The rendered label for the current mode, built from the peak
    /// pressure percentage across every provider and (in `.full` mode) the
    /// SF Symbol glyph of the provider carrying that peak.
    var labelText: String {
        Formatting.menuBarLabel(
            mode: formattingMode,
            peakPercent: highestPressure,
            providerGlyph: mode == .full ? tightestProviderGlyph : nil
        )
    }

    private var formattingMode: Formatting.MenuBarDisplayMode {
        switch mode {
        case .full: return .full
        case .compact: return .compact
        case .iconOnly: return .iconOnly
        }
    }

    /// The highest `usedPercent` across every quota window of every
    /// provider. `nil` when no provider has reported any quota data yet
    /// (e.g. right after launch).
    private var highestPressure: Double? {
        store.usage.values
            .flatMap(\.quotas)
            .map(\.usedPercent)
            .max()
    }

    /// The SF Symbol name of the provider whose own peak quota percentage
    /// matches the overall peak — i.e. whichever provider is under the
    /// most pressure right now. `nil` if nothing has reported yet.
    private var tightestProviderGlyph: String? {
        store.usage.values
            .compactMap { usage -> (String, Double)? in
                guard let peak = usage.quotas.map(\.usedPercent).max() else { return nil }
                return (usage.provider.sfSymbol, peak)
            }
            .max { $0.1 < $1.1 }?
            .0
    }
}
