// HistoryChartView.swift
// SwiftUI + Swift Charts view of per-provider usage history, backed by a
// `HistoryRecording` conformer (typically `HistoryStore`). No third-party
// charting — Charts is the system framework.

import SwiftUI
import Charts

// MARK: - HistoryChartView

/// Renders per-provider `usedPercentByProvider` over time as a line chart,
/// with a range selector (last hour / 24h / 7d) that only offers ranges the
/// loaded data actually spans, and client-side downsampling so a dense
/// history never overwhelms the chart or the menu-bar island's width.
public struct HistoryChartView: View {

    /// Selectable time windows. Cases are ordered narrowest-first so
    /// `availableRanges` and the segmented picker read left-to-right as
    /// "zoom out".
    public enum Range: String, CaseIterable, Identifiable, Sendable {
        case hour
        case day
        case week

        public var id: String { rawValue }

        var label: String {
            switch self {
            case .hour: return "1h"
            case .day: return "24h"
            case .week: return "7d"
            }
        }

        var interval: TimeInterval {
            switch self {
            case .hour: return 3600
            case .day: return 86400
            case .week: return 7 * 86400
            }
        }
    }

    /// Above this many points in the selected window, snapshots are bucketed
    /// and averaged rather than plotted one-for-one — keeps the chart smooth
    /// at the menu bar island's width even with a full 500-entry history.
    private static let maxPlottedPoints = 180

    private let historyStore: (any HistoryRecording)?
    private let now: () -> Date

    @State private var snapshots: [HistorySnapshot] = []
    @State private var selectedRange: Range = .hour
    @State private var hasLoadedOnce = false

    /// - Parameters:
    ///   - historyStore: Source of truth for persisted snapshots. `nil`
    ///     renders the empty state (matches `AppEnvironment.historyStore`
    ///     being optional until the history feature wires one in).
    ///   - now: Injectable clock, for previews/tests. Defaults to `Date()`.
    public init(historyStore: (any HistoryRecording)?, now: @escaping () -> Date = Date.init) {
        self.historyStore = historyStore
        self.now = now
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if snapshots.isEmpty {
                emptyState
            } else {
                chart
                legend
            }
        }
        .padding(12)
        .task {
            await load()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Text("Usage History")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .tracking(0.5)
            Spacer()
            if !availableRanges.isEmpty {
                Picker("Range", selection: $selectedRange) {
                    ForEach(availableRanges) { range in
                        Text(range.label).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: segmentedWidth)
                .labelsHidden()
            }
        }
        .onChange(of: availableRanges) { _, ranges in
            if !ranges.contains(selectedRange), let widest = ranges.last {
                selectedRange = widest
            }
        }
    }

    private var segmentedWidth: CGFloat {
        CGFloat(max(1, availableRanges.count)) * 44
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text(hasLoadedOnce ? "No history yet" : "Loading history…")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            if hasLoadedOnce {
                Text("Snapshots accumulate as usage is polled.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 110)
    }

    // MARK: - Chart

    private var windowedSnapshots: [HistorySnapshot] {
        let cutoff = now().addingTimeInterval(-selectedRange.interval)
        return snapshots.filter { $0.timestamp >= cutoff }
    }

    private var plottedSnapshots: [HistorySnapshot] {
        Self.downsample(windowedSnapshots, to: Self.maxPlottedPoints)
    }

    private var chartPoints: [ChartPoint] {
        plottedSnapshots.flatMap { snapshot in
            snapshot.usedPercentByProvider.map { provider, value in
                ChartPoint(timestamp: snapshot.timestamp, provider: provider, value: value)
            }
        }
    }

    private var providersPresent: [Provider] {
        var seen = Set<Provider>()
        var ordered: [Provider] = []
        for snapshot in plottedSnapshots {
            for provider in snapshot.usedPercentByProvider.keys where !seen.contains(provider) {
                seen.insert(provider)
                ordered.append(provider)
            }
        }
        return ordered
    }

    private var chart: some View {
        Chart(chartPoints) { point in
            LineMark(
                x: .value("Time", point.timestamp),
                y: .value("Used %", point.value)
            )
            .foregroundStyle(by: .value("Provider", point.provider.displayName))
            .interpolationMethod(.monotone)
            .lineStyle(StrokeStyle(lineWidth: 1.75))

            AreaMark(
                x: .value("Time", point.timestamp),
                y: .value("Used %", point.value)
            )
            .foregroundStyle(by: .value("Provider", point.provider.displayName))
            .interpolationMethod(.monotone)
            .opacity(0.08)
        }
        .chartForegroundStyleScale(providerColorScale)
        .chartLegend(.hidden)
        .chartYScale(domain: 0...100)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let percent = value.as(Double.self) {
                        Text("\(Int(percent))%")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisValueLabel(format: xAxisFormat, centered: true)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 120, idealHeight: 140, maxHeight: 180)
    }

    private var xAxisFormat: Date.FormatStyle {
        switch selectedRange {
        case .hour:
            return .dateTime.hour().minute()
        case .day:
            return .dateTime.hour()
        case .week:
            return .dateTime.weekday(.abbreviated)
        }
    }

    /// Stable color per provider, chosen to stay legible on both a light and
    /// a dark menu-bar background without relying on any theme-specific
    /// asset — these are fixed system colors, not semantic/adaptive ones,
    /// which is exactly what keeps a 3-series legend distinguishable in
    /// both appearances.
    private var providerColorScale: KeyValuePairs<String, Color> {
        // KeyValuePairs must be a literal, so build it from the fixed
        // Provider case list rather than `providersPresent` (which varies
        // at runtime) — unused entries are simply never referenced by the
        // chart's data.
        [
            Provider.claudeCode.displayName: Color(red: 0.83, green: 0.46, blue: 0.31), // warm coral
            Provider.antigravity.displayName: Color(red: 0.35, green: 0.55, blue: 0.85), // steel blue
            Provider.codex.displayName: Color(red: 0.55, green: 0.45, blue: 0.75)        // muted violet
        ]
    }

    // MARK: - Legend

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach(providersPresent) { provider in
                HStack(spacing: 4) {
                    Circle()
                        .fill(providerColorScale.first { $0.key == provider.displayName }?.value ?? .secondary)
                        .frame(width: 6, height: 6)
                    Text(provider.displayName)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    // MARK: - Loading

    private func load() async {
        guard let historyStore else {
            hasLoadedOnce = true
            return
        }
        let loaded = await historyStore.recentSnapshots(limit: HistoryStore.capacity)
        snapshots = loaded
        hasLoadedOnce = true
    }

    // MARK: - Range availability

    /// Ranges worth offering, based on how far back the loaded data actually
    /// reaches. `.hour` is always offered (even with zero/one point, so the
    /// picker isn't empty); wider ranges only appear once there's a snapshot
    /// old enough to make them meaningful.
    private var availableRanges: [Range] {
        guard let oldest = snapshots.map(\.timestamp).min() else { return [.hour] }
        let age = now().timeIntervalSince(oldest)
        var ranges: [Range] = [.hour]
        if age > Range.hour.interval { ranges.append(.day) }
        if age > Range.day.interval { ranges.append(.week) }
        return ranges
    }

    // MARK: - Downsampling

    /// Averages `input` down to at most `maxPoints` buckets, preserving
    /// per-provider breakdown (each bucket's value per provider is the mean
    /// of that provider's values across the bucket, so a provider absent
    /// from some snapshots in the bucket doesn't skew toward zero). Bucket
    /// timestamp is the timestamp of its middle sample. A no-op when `input`
    /// already fits within `maxPoints`.
    static func downsample(_ input: [HistorySnapshot], to maxPoints: Int) -> [HistorySnapshot] {
        guard maxPoints > 0, input.count > maxPoints else { return input }
        let chunkSize = Int((Double(input.count) / Double(maxPoints)).rounded(.up))
        var result: [HistorySnapshot] = []
        result.reserveCapacity(maxPoints)

        var index = 0
        while index < input.count {
            let end = min(index + chunkSize, input.count)
            let chunk = input[index..<end]

            var sums: [Provider: Double] = [:]
            var counts: [Provider: Int] = [:]
            var tokenSum = 0
            for snapshot in chunk {
                for (provider, value) in snapshot.usedPercentByProvider {
                    sums[provider, default: 0] += value
                    counts[provider, default: 0] += 1
                }
                tokenSum += snapshot.totalTokens
            }

            var averaged: [Provider: Double] = [:]
            for (provider, sum) in sums {
                averaged[provider] = sum / Double(counts[provider] ?? 1)
            }

            let midOffset = chunk.count / 2
            let midTimestamp = chunk[chunk.index(chunk.startIndex, offsetBy: midOffset)].timestamp

            result.append(HistorySnapshot(
                timestamp: midTimestamp,
                usedPercentByProvider: averaged,
                totalTokens: chunk.isEmpty ? 0 : tokenSum / chunk.count
            ))
            index = end
        }
        return result
    }
}

// MARK: - ChartPoint

private struct ChartPoint: Identifiable {
    let id = UUID()
    let timestamp: Date
    let provider: Provider
    let value: Double
}
