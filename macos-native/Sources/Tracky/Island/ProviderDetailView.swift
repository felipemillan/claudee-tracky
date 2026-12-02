// ProviderDetailView.swift
// Full per-provider detail panel: every metric a source returns — token
// breakdown, model-by-model table, tool-call/session counts, active time,
// quota windows with reset countdowns, and the per-source error if one
// exists. costUSD is rendered only when the source reported a real,
// verified figure; never a fabricated cost.
//
// Deliberately has no fixed `.frame(width:)` of its own — the host (e.g.
// IslandView) decides sizing so the panel's own intrinsic content size
// stays honest for whatever positions it.

import SwiftUI

public struct ProviderDetailView: View {
    let usage: ProviderUsage

    public init(usage: ProviderUsage) {
        self.usage = usage
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if case .error(let message) = usage.availability {
                errorBanner(message)
            }

            tokenBreakdownSection

            if !usage.modelBreakdown.isEmpty {
                modelBreakdownSection
            }

            countersSection

            if !usage.quotas.isEmpty {
                quotaSection
            }
        }
        .padding(16)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: usage.provider.sfSymbol)
                .font(.system(size: 15, weight: .medium))
            Text(usage.provider.displayName)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
            Spacer()
            if let costUSD = usage.costUSD {
                Text(Formatting.usd(costUSD))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Token breakdown

    private var tokenBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Tokens")
            VStack(spacing: 6) {
                tokenRow("Input", usage.tokens.input)
                tokenRow("Output", usage.tokens.output)
                tokenRow("Cache create", usage.tokens.cacheCreation)
                tokenRow("Cache read", usage.tokens.cacheRead)
                tokenRow("Thinking", usage.tokens.thinking)
            }
            Divider().opacity(0.4)
            HStack {
                Text("Total")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(Formatting.abbreviatedTokenCount(usage.tokens.total))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
            }
        }
    }

    private func tokenRow(_ label: String, _ count: Int) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Text(Formatting.abbreviatedTokenCount(count))
                .font(.system(size: 11))
                .monospacedDigit()
        }
    }

    // MARK: - Model breakdown

    private var modelBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("By model")
            VStack(spacing: 6) {
                ForEach(sortedModels, id: \.key) { name, counts in
                    HStack {
                        Text(name)
                            .font(.system(size: 11))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(Formatting.abbreviatedTokenCount(counts.total))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var sortedModels: [(key: String, value: TokenCounts)] {
        usage.modelBreakdown.sorted { $0.value.total > $1.value.total }
    }

    // MARK: - Counters

    private var countersSection: some View {
        HStack(spacing: 16) {
            counter("Sessions", "\(usage.sessionCount)")
            counter("Tool calls", "\(usage.toolCallCount)")
            counter("Active", Formatting.activeDuration(usage.activeSeconds))
            Spacer()
        }
    }

    private func counter(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Quota windows

    private var quotaSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Quota windows")
            VStack(spacing: 8) {
                ForEach(usage.quotas) { quota in
                    quotaRow(quota)
                }
            }
        }
    }

    private func quotaRow(_ quota: QuotaWindow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(quota.label)
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Text(Formatting.percent(quota.usedPercent))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(quotaColor(quota))
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(quotaColor(quota))
                        .frame(width: proxy.size.width * quotaFraction(quota))
                }
            }
            .frame(height: 4)
            if let countdown = Formatting.compactResetCountdown(until: quota.resetsAt) {
                Text(countdown == "now" ? "Resetting now" : "Resets in \(countdown)")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func quotaFraction(_ quota: QuotaWindow) -> Double {
        min(max(quota.usedPercent <= 1.0 ? quota.usedPercent : quota.usedPercent / 100, 0), 1)
    }

    private func quotaColor(_ quota: QuotaWindow) -> Color {
        switch quotaFraction(quota) {
        case ..<0.6: return .green
        case ..<0.85: return .yellow
        default: return .red
        }
    }

    // MARK: - Section title

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.tertiary)
            .textCase(.uppercase)
    }
}
