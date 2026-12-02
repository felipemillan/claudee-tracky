// Formatting.swift
// Small, dependency-free formatting helpers shared across the UI.

import Foundation

public enum Formatting {

    /// Abbreviates a token count: 950 -> "950", 12400 -> "12.4K", 1200000 -> "1.2M".
    public static func abbreviatedTokenCount(_ count: Int) -> String {
        let value = Double(count)
        let sign = count < 0 ? "-" : ""
        let magnitude = abs(value)

        switch magnitude {
        case 1_000_000_000...:
            return sign + trimmed(magnitude / 1_000_000_000) + "B"
        case 1_000_000...:
            return sign + trimmed(magnitude / 1_000_000) + "M"
        case 1_000...:
            return sign + trimmed(magnitude / 1_000) + "K"
        default:
            return "\(count)"
        }
    }

    /// Formats a 0...100 (or 0...1) percent value as "42%". Values <= 1.0 are
    /// treated as a fraction (0.42 -> "42%"); values > 1.0 are treated as
    /// already-percent (42.0 -> "42%").
    public static func percent(_ value: Double) -> String {
        let pct = value <= 1.0 ? value * 100 : value
        return "\(Int(pct.rounded()))%"
    }

    /// Formats the time remaining until `date` from `now` as a compact
    /// relative string, e.g. "2h 14m", "45m", "<1m". Returns "—" for a past
    /// or nil date.
    public static func relativeResetTime(until date: Date?, from now: Date = Date()) -> String {
        guard let date, date > now else { return "—" }
        return duration(date.timeIntervalSince(now))
    }

    /// Formats a duration in seconds as a compact string, e.g. "2h 14m",
    /// "45m", "32s", "<1m" for very short non-zero durations under a minute
    /// when hours/minutes aren't applicable.
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        guard total > 0 else { return "0s" }

        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        } else if minutes > 0 {
            return "\(minutes)m"
        } else {
            return "\(secs)s"
        }
    }

    /// Formats a whole count of active seconds as an hours/minutes duration,
    /// e.g. 5025 -> "1h 23m".
    public static func activeDuration(_ activeSeconds: Int) -> String {
        duration(TimeInterval(activeSeconds))
    }

    /// Formats a USD amount as "$1.23", "$0.00", "$12.30". Returns "—" for
    /// `nil` — callers should never fabricate a cost, so the absence of a
    /// real figure is rendered as an explicit blank, not "$0.00".
    public static func usd(_ amount: Double?) -> String {
        guard let amount else { return "—" }
        return String(format: "$%.2f", amount)
    }

    /// Compact countdown to `resetsAt`, matching the Rust/TS
    /// `format_reset_time` / `formatResetIn` contract exactly:
    /// - `nil` timestamp -> `nil` (nothing to show).
    /// - Elapsed (<= `now`) -> `"now"`.
    /// - Otherwise -> `"Xh Ym"` when there's at least one full hour left,
    ///   else `"Ym"`.
    ///
    /// This is the guard-condition primitive `carryForwardResets` needs:
    /// callers must treat a `"now"` result as "elapsed" and fall back to
    /// showing nothing (N/A), never carry it forward as a live countdown.
    public static func compactResetCountdown(until resetsAt: Date?, from now: Date = Date()) -> String? {
        guard let resetsAt else { return nil }
        let seconds = Int(resetsAt.timeIntervalSince(now).rounded(.down))
        if seconds <= 0 { return "now" }
        let hours = seconds / 3600
        let minutes = (seconds / 60) % 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }

    /// Menu bar display mode, mirroring `Settings.menuBarMode`.
    public enum MenuBarDisplayMode: String, Sendable {
        case full
        case compact
        case iconOnly
    }

    /// Builds the menu bar label string for a given display mode.
    /// - Parameters:
    ///   - mode: Which layout to render.
    ///   - peakPercent: Highest `usedPercent` across every quota window of
    ///     every provider, or `nil` if nothing has reported yet.
    ///   - providerGlyph: SF Symbol-adjacent glyph/name for the tightest
    ///     provider, used only in `.full` mode's longer form. Pass `nil` to
    ///     omit it.
    public static func menuBarLabel(
        mode: MenuBarDisplayMode,
        peakPercent: Double?,
        providerGlyph: String? = nil
    ) -> String {
        switch mode {
        case .iconOnly:
            return "◐"
        case .compact:
            guard let peakPercent else { return "◐" }
            return "◐ \(percent(peakPercent))"
        case .full:
            guard let peakPercent else { return "◐" }
            if let providerGlyph {
                return "◐ \(providerGlyph) \(percent(peakPercent))"
            }
            return "◐ \(percent(peakPercent))"
        }
    }

    private static func trimmed(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return String(format: "%.0f", rounded)
        }
        return String(format: "%.1f", rounded)
    }
}
