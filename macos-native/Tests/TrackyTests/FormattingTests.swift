// FormattingTests.swift
// Coverage for Formatting: token abbreviation boundaries, percent rendering,
// reset-time formatting (past/now/negative), duration formatting, USD, and
// menu bar label composition.

import Foundation
import Testing
@testable import Tracky

@Suite("Formatting")
struct FormattingTests {

    // MARK: abbreviatedTokenCount boundaries

    @Test("abbreviatedTokenCount: exact boundaries at 999/1000/1_000_000")
    func abbreviatedTokenCountBoundaries() {
        #expect(Formatting.abbreviatedTokenCount(999) == "999")
        #expect(Formatting.abbreviatedTokenCount(1_000) == "1K")
        #expect(Formatting.abbreviatedTokenCount(1_000_000) == "1M")
        #expect(Formatting.abbreviatedTokenCount(1_000_000_000) == "1B")
    }

    @Test("abbreviatedTokenCount: zero and negative values")
    func abbreviatedTokenCountEdgeValues() {
        #expect(Formatting.abbreviatedTokenCount(0) == "0")
        #expect(Formatting.abbreviatedTokenCount(-500) == "-500")
        #expect(Formatting.abbreviatedTokenCount(-1_000) == "-1K")
    }

    @Test("abbreviatedTokenCount: fractional K/M values keep one decimal")
    func abbreviatedTokenCountFractional() {
        #expect(Formatting.abbreviatedTokenCount(12_400) == "12.4K")
        #expect(Formatting.abbreviatedTokenCount(1_200_000) == "1.2M")
    }

    // MARK: percent

    @Test("percent: fraction (<=1.0) vs already-percent (>1.0)")
    func percentFractionVsWhole() {
        #expect(Formatting.percent(0.42) == "42%")
        #expect(Formatting.percent(42.0) == "42%")
        #expect(Formatting.percent(1.0) == "100%") // boundary: treated as a fraction
        #expect(Formatting.percent(0.0) == "0%")
    }

    // MARK: duration

    @Test("duration: zero and negative collapse to 0s")
    func durationZeroAndNegative() {
        #expect(Formatting.duration(0) == "0s")
        #expect(Formatting.duration(-5) == "0s")
    }

    @Test("duration: seconds-only, minutes-only, hours+minutes")
    func durationBuckets() {
        #expect(Formatting.duration(32) == "32s")
        #expect(Formatting.duration(65) == "1m")
        #expect(Formatting.duration(3661) == "1h 1m")
    }

    @Test("activeDuration wraps duration for whole-second counts")
    func activeDurationWraps() {
        #expect(Formatting.activeDuration(5025) == "1h 23m")
        #expect(Formatting.activeDuration(0) == "0s")
    }

    // MARK: compactResetCountdown — past / now / negative / future

    @Test("compactResetCountdown: nil timestamp yields nil")
    func compactResetCountdownNil() {
        #expect(Formatting.compactResetCountdown(until: nil) == nil)
    }

    @Test("compactResetCountdown: past, exactly-now, and negative all elapse to \"now\"")
    func compactResetCountdownElapsed() {
        let now = Date()
        #expect(Formatting.compactResetCountdown(until: now, from: now) == "now")
        #expect(Formatting.compactResetCountdown(until: now.addingTimeInterval(-1), from: now) == "now")
        #expect(Formatting.compactResetCountdown(until: now.addingTimeInterval(-3600), from: now) == "now")
    }

    @Test("compactResetCountdown: future with and without a full hour")
    func compactResetCountdownFuture() {
        let now = Date()
        #expect(Formatting.compactResetCountdown(until: now.addingTimeInterval(59 * 60), from: now) == "59m")
        #expect(Formatting.compactResetCountdown(until: now.addingTimeInterval(3600), from: now) == "1h 0m")
    }

    // MARK: relativeResetTime

    @Test("relativeResetTime: nil or past date renders em dash")
    func relativeResetTimePastOrNil() {
        let now = Date()
        #expect(Formatting.relativeResetTime(until: nil, from: now) == "—")
        #expect(Formatting.relativeResetTime(until: now.addingTimeInterval(-1), from: now) == "—")
    }

    // MARK: usd

    @Test("usd: nil never fabricates a figure")
    func usdNil() {
        #expect(Formatting.usd(nil) == "—")
    }

    @Test("usd: formats to two decimal places")
    func usdFormatsAmount() {
        #expect(Formatting.usd(1.005) == "$1.00" || Formatting.usd(1.005) == "$1.01") // float rounding, either is honest
        #expect(Formatting.usd(0) == "$0.00")
        #expect(Formatting.usd(12.3) == "$12.30")
    }

    // MARK: menuBarLabel

    @Test("menuBarLabel: iconOnly is always just the glyph")
    func menuBarLabelIconOnly() {
        #expect(Formatting.menuBarLabel(mode: .iconOnly, peakPercent: nil) == "◐")
        #expect(Formatting.menuBarLabel(mode: .iconOnly, peakPercent: 90) == "◐")
    }

    @Test("menuBarLabel: compact shows percent when known, glyph alone otherwise")
    func menuBarLabelCompact() {
        #expect(Formatting.menuBarLabel(mode: .compact, peakPercent: nil) == "◐")
        #expect(Formatting.menuBarLabel(mode: .compact, peakPercent: 0.5) == "◐ 50%")
    }

    @Test("menuBarLabel: full includes provider glyph only when supplied")
    func menuBarLabelFull() {
        #expect(Formatting.menuBarLabel(mode: .full, peakPercent: nil) == "◐")
        #expect(Formatting.menuBarLabel(mode: .full, peakPercent: 0.75) == "◐ 75%")
        #expect(Formatting.menuBarLabel(mode: .full, peakPercent: 0.75, providerGlyph: "CC") == "◐ CC 75%")
    }
}
