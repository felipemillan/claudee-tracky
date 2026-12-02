// IslandView.swift
// SwiftUI content for the floating Island overlay. Collapsed = a small pill
// showing the tightest (closest-to-exhausted) quota across all providers.
// Expanded = one row per provider plus a combined summary, or (after
// selecting a provider) that provider's full detail panel.
//
// Uses real macOS 26 Liquid Glass (GlassEffectContainer + .glassEffect +
// glassEffectID). The glass id is applied once, outside the state switch,
// so the same glass shape morphs its size/content between collapsed,
// combined, and detail states rather than cross-fading two separate shapes.

import SwiftUI

public struct IslandView: View {
    private let store: UsageStore
    @Binding private var isExpanded: Bool
    @Namespace private var glassNamespace
    @State private var route: Route = .combined
    @FocusState private var isFocused: Bool

    private enum Route: Equatable {
        case combined
        case detail(Provider)
    }

    public init(store: UsageStore, isExpanded: Binding<Bool>) {
        self.store = store
        self._isExpanded = isExpanded
    }

    public var body: some View {
        GlassEffectContainer {
            content
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
                .glassEffectID("island", in: glassNamespace)
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.78), value: isExpanded)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: route)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress { press in
            handleKeyPress(press)
        }
        .onChange(of: isExpanded) { _, expanded in
            if expanded {
                isFocused = true
            } else {
                route = .combined
                isFocused = false
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !isExpanded {
            collapsedPill
                .onTapGesture { isExpanded = true }
        } else {
            switch route {
            case .combined:
                expandedCard
            case .detail(let provider):
                if let usage = store.usage[provider] {
                    detailCard(for: usage)
                } else {
                    // Provider disappeared (e.g. went .notInstalled) — fall back.
                    expandedCard
                        .onAppear { route = .combined }
                }
            }
        }
    }

    // MARK: - Collapsed

    private var collapsedPill: some View {
        HStack(spacing: 8) {
            Image(systemName: tightestQuotaProvider?.sfSymbol ?? "gauge.with.dots.needle.50percent")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)

            if let quota = tightestQuota {
                Text(Formatting.percent(quota.usedPercent))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)

                Text(quota.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                Text("Tracky")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minWidth: 120)
    }

    // MARK: - Expanded (combined)

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Tracky")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                Spacer()
                if store.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { isExpanded = false }

            VStack(spacing: 10) {
                ForEach(visibleProviders) { provider in
                    if let usage = store.usage[provider] {
                        ProviderRow(usage: usage) {
                            route = .detail(provider)
                        }
                    }
                }
            }

            Divider()
                .opacity(0.4)

            combinedSummary
        }
        .padding(16)
        .frame(width: 340)
    }

    private var combinedSummary: some View {
        let combined = store.combined
        return HStack(spacing: 16) {
            SummaryStat(label: "Tokens", value: Formatting.abbreviatedTokenCount(combined.totalTokens.total))
            SummaryStat(label: "Sessions", value: "\(combined.totalSessionCount)")
            SummaryStat(label: "Active", value: Formatting.activeDuration(combined.totalActiveSeconds))
            Spacer()
        }
    }

    // MARK: - Expanded (detail)

    private func detailCard(for usage: ProviderUsage) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            detailHeader(for: usage.provider)
            Divider().opacity(0.4).padding(.horizontal, 16)
            ProviderDetailView(usage: usage)
        }
        .frame(width: 340)
    }

    private func detailHeader(for provider: Provider) -> some View {
        HStack(spacing: 10) {
            Button {
                route = .combined
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.plain)

            Spacer()

            if visibleProviders.count > 1, let index = visibleProviders.firstIndex(of: provider) {
                Text("\(index + 1) of \(visibleProviders.count)")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)

                HStack(spacing: 6) {
                    Button { step(-1) } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)

                    Button { step(1) } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    // MARK: - Provider navigation

    /// Providers worth showing at all — a `.notInstalled` provider is hidden
    /// entirely rather than rendered with zeroed-out metrics.
    private var visibleProviders: [Provider] {
        Provider.allCases.filter { provider in
            guard let usage = store.usage[provider] else { return false }
            if case .notInstalled = usage.availability { return false }
            return true
        }
    }

    private func step(_ offset: Int) {
        guard case .detail(let current) = route else { return }
        let providers = visibleProviders
        guard !providers.isEmpty, let idx = providers.firstIndex(of: current) else { return }
        let next = (idx + offset + providers.count) % providers.count
        route = .detail(providers[next])
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .escape:
            switch route {
            case .detail:
                route = .combined
            case .combined:
                isExpanded = false
            }
            return .handled
        case .leftArrow:
            guard case .detail = route else { return .ignored }
            step(-1)
            return .handled
        case .rightArrow:
            guard case .detail = route else { return .ignored }
            step(1)
            return .handled
        case .tab:
            guard case .detail = route else { return .ignored }
            step(press.modifiers.contains(.shift) ? -1 : 1)
            return .handled
        default:
            return .ignored
        }
    }

    // MARK: - Tightest quota

    /// The quota window across every provider that is closest to being used
    /// up — the one worth surfacing in the collapsed pill.
    private var tightestQuota: QuotaWindow? {
        store.usage.values
            .flatMap(\.quotas)
            .max { $0.usedPercent < $1.usedPercent }
    }

    private var tightestQuotaProvider: Provider? {
        guard let tightestQuota else { return nil }
        return store.usage.first { _, usage in
            usage.quotas.contains(tightestQuota)
        }?.key
    }
}

// MARK: - Provider row

private struct ProviderRow: View {
    let usage: ProviderUsage
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: usage.provider.sfSymbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 18)
                .foregroundStyle(iconColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(usage.provider.displayName)
                    .font(.system(size: 12, weight: .medium))

                HStack(spacing: 6) {
                    Text(Formatting.abbreviatedTokenCount(usage.tokens.total))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Text("·")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Text("\(usage.sessionCount) sessions")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if let quota = usage.quotas.max(by: { $0.usedPercent < $1.usedPercent }) {
                QuotaBar(quota: quota)
            } else {
                statusBadge
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    private var iconColor: Color {
        switch usage.availability {
        case .ready: return .primary
        case .notInstalled: return .secondary
        case .error: return .red
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch usage.availability {
        case .ready:
            EmptyView()
        case .notInstalled:
            Text("—")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
        }
    }
}

// MARK: - Quota bar

private struct QuotaBar: View {
    let quota: QuotaWindow

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(Formatting.percent(quota.usedPercent))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(color)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.quaternary)
                    Capsule()
                        .fill(color)
                        .frame(width: proxy.size.width * fraction)
                }
            }
            .frame(width: 60, height: 4)
        }
    }

    private var fraction: Double {
        min(max(quota.usedPercent <= 1.0 ? quota.usedPercent : quota.usedPercent / 100, 0), 1)
    }

    private var color: Color {
        switch fraction {
        case ..<0.6: return .green
        case ..<0.85: return .yellow
        default: return .red
        }
    }
}

// MARK: - Summary stat

private struct SummaryStat: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }
}
