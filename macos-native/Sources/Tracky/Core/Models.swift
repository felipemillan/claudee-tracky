// Models.swift
// Shared domain model for Tracky. Every type here is Sendable so it can cross
// actor/task boundaries freely under Swift 6 strict concurrency.

import Foundation

// MARK: - Provider

/// The AI coding tools Tracky can read usage from.
public enum Provider: String, CaseIterable, Sendable, Codable, Identifiable, Hashable {
    case claudeCode
    case antigravity
    case codex

    public var id: String { rawValue }

    /// Human-readable name for UI display.
    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .codex: return "Codex"
        }
    }

    /// SF Symbol name representing this provider in the UI.
    public var sfSymbol: String {
        switch self {
        case .claudeCode: return "terminal"
        case .antigravity: return "sparkles"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

// MARK: - TokenCounts

/// Token usage broken down by category. All fields are raw token counts.
public struct TokenCounts: Sendable, Codable, Hashable {
    public var input: Int
    public var output: Int
    public var cacheCreation: Int
    public var cacheRead: Int
    public var thinking: Int

    public init(
        input: Int = 0,
        output: Int = 0,
        cacheCreation: Int = 0,
        cacheRead: Int = 0,
        thinking: Int = 0
    ) {
        self.input = input
        self.output = output
        self.cacheCreation = cacheCreation
        self.cacheRead = cacheRead
        self.thinking = thinking
    }

    /// The zero value — no tokens counted.
    public static let zero = TokenCounts()

    /// Sum of every category.
    public var total: Int {
        input + output + cacheCreation + cacheRead + thinking
    }

    public static func + (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        TokenCounts(
            input: lhs.input + rhs.input,
            output: lhs.output + rhs.output,
            cacheCreation: lhs.cacheCreation + rhs.cacheCreation,
            cacheRead: lhs.cacheRead + rhs.cacheRead,
            thinking: lhs.thinking + rhs.thinking
        )
    }

    public static func += (lhs: inout TokenCounts, rhs: TokenCounts) {
        lhs = lhs + rhs
    }
}

// MARK: - QuotaWindow

/// A single rate-limit / quota window reported by a provider (e.g. "5h window", "weekly").
public struct QuotaWindow: Sendable, Codable, Hashable, Identifiable {
    public var label: String
    public var usedPercent: Double
    public var resetsAt: Date?

    public init(label: String, usedPercent: Double, resetsAt: Date? = nil) {
        self.label = label
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }

    public var id: String { label }

    /// Stable identity for a quota window that is unique across providers,
    /// suitable as a dedupe key for threshold notifications (e.g. two
    /// providers both reporting a window labeled "5h" must not collide).
    /// - Parameter provider: The provider this window belongs to.
    public func identity(for provider: Provider) -> String {
        "\(provider.rawValue)::\(label)"
    }

    /// True when `resetsAt` is known and is at or before `now` — i.e. the
    /// window has already rolled over and the reported `usedPercent` is
    /// stale until the next successful poll refreshes it.
    /// - Parameter now: The reference time to compare against (defaults to `Date()`).
    public func isStale(now: Date = Date()) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt <= now
    }

    /// Alias for `isStale(now:)` — reads more naturally at call sites that
    /// are specifically checking "has this window rolled over".
    /// - Parameter now: The reference time to compare against (defaults to `Date()`).
    public func hasRolledOver(now: Date = Date()) -> Bool {
        isStale(now: now)
    }
}

// MARK: - Availability

/// Whether a provider's data can currently be read.
public enum Availability: Sendable, Equatable {
    case ready
    case notInstalled
    case error(String)
}

// MARK: - ProviderUsage

/// A snapshot of usage for a single provider.
public struct ProviderUsage: Sendable {
    public var provider: Provider
    public var tokens: TokenCounts
    public var sessionCount: Int
    public var toolCallCount: Int
    public var activeSeconds: Int
    public var modelBreakdown: [String: TokenCounts]
    public var quotas: [QuotaWindow]
    public var lastUpdated: Date
    public var availability: Availability

    /// Actual USD cost for this provider's usage, when the underlying source
    /// can report a real, verified figure (e.g. a vendor API that returns
    /// spend directly). Stays `nil` whenever no honest number is available —
    /// never populate this from an invented or estimated per-model price
    /// table.
    public var costUSD: Double?

    public init(
        provider: Provider,
        tokens: TokenCounts = .zero,
        sessionCount: Int = 0,
        toolCallCount: Int = 0,
        activeSeconds: Int = 0,
        modelBreakdown: [String: TokenCounts] = [:],
        quotas: [QuotaWindow] = [],
        lastUpdated: Date = .distantPast,
        availability: Availability = .notInstalled,
        costUSD: Double? = nil
    ) {
        self.provider = provider
        self.tokens = tokens
        self.sessionCount = sessionCount
        self.toolCallCount = toolCallCount
        self.activeSeconds = activeSeconds
        self.modelBreakdown = modelBreakdown
        self.quotas = quotas
        self.lastUpdated = lastUpdated
        self.availability = availability
        self.costUSD = costUSD
    }

    /// A placeholder usage record for a provider that hasn't loaded yet.
    public static func empty(_ provider: Provider) -> ProviderUsage {
        ProviderUsage(provider: provider)
    }
}

// MARK: - CombinedUsage

/// Aggregate view across every provider Tracky knows about.
public struct CombinedUsage: Sendable {
    public var byProvider: [Provider: ProviderUsage]

    public init(byProvider: [Provider: ProviderUsage]) {
        self.byProvider = byProvider
    }

    /// Sum of token counts across all providers.
    public var totalTokens: TokenCounts {
        byProvider.values.reduce(TokenCounts.zero) { $0 + $1.tokens }
    }

    /// Sum of session counts across all providers.
    public var totalSessionCount: Int {
        byProvider.values.reduce(0) { $0 + $1.sessionCount }
    }

    /// Sum of tool call counts across all providers.
    public var totalToolCallCount: Int {
        byProvider.values.reduce(0) { $0 + $1.toolCallCount }
    }

    /// Sum of active seconds across all providers.
    public var totalActiveSeconds: Int {
        byProvider.values.reduce(0) { $0 + $1.activeSeconds }
    }
}

// MARK: - HistorySnapshot

/// One point-in-time sample persisted to `history.json`, matching the Rust
/// `HistoryEntry` contract (timestamp + five/seven-day utilization) with an
/// added per-provider breakdown so the native app can chart more than the
/// two headline windows.
public struct HistorySnapshot: Sendable, Codable, Hashable, Identifiable {
    /// ISO 8601 timestamp of when this snapshot was captured.
    public var timestamp: Date

    /// Highest `usedPercent` per provider at capture time (empty entry if a
    /// provider reported no quota windows).
    public var usedPercentByProvider: [Provider: Double]

    /// Total tokens (summed across providers) at capture time.
    public var totalTokens: Int

    public init(
        timestamp: Date = Date(),
        usedPercentByProvider: [Provider: Double] = [:],
        totalTokens: Int = 0
    ) {
        self.timestamp = timestamp
        self.usedPercentByProvider = usedPercentByProvider
        self.totalTokens = totalTokens
    }

    public var id: Date { timestamp }

    enum CodingKeys: String, CodingKey {
        case timestamp
        case usedPercentByProvider = "used_percent_by_provider"
        case totalTokens = "total_tokens"
    }
}
