// ModelsTests.swift
// Coverage for TokenCounts arithmetic, QuotaWindow rollover/staleness helpers,
// and CombinedUsage aggregation across providers.

import Foundation
import Testing
@testable import Tracky

@Suite("Models")
struct ModelsTests {

    // MARK: TokenCounts

    @Test("TokenCounts.total sums every category")
    func tokenCountsTotal() {
        let counts = TokenCounts(input: 10, output: 20, cacheCreation: 1, cacheRead: 2, thinking: 3)
        #expect(counts.total == 36)
        #expect(TokenCounts.zero.total == 0)
    }

    @Test("TokenCounts + is componentwise and += mutates in place")
    func tokenCountsOperators() {
        let a = TokenCounts(input: 1, output: 2, cacheCreation: 3, cacheRead: 4, thinking: 5)
        let b = TokenCounts(input: 10, output: 20, cacheCreation: 30, cacheRead: 40, thinking: 50)
        let sum = a + b
        #expect(sum.input == 11)
        #expect(sum.output == 22)
        #expect(sum.cacheCreation == 33)
        #expect(sum.cacheRead == 44)
        #expect(sum.thinking == 55)

        var mutable = a
        mutable += b
        #expect(mutable == sum)
    }

    // MARK: QuotaWindow rollover / staleness

    @Test("QuotaWindow.isStale/hasRolledOver: nil resetsAt is never stale")
    func quotaWindowNilResetsAt() {
        let window = QuotaWindow(label: "5h", usedPercent: 50, resetsAt: nil)
        #expect(!window.isStale())
        #expect(!window.hasRolledOver())
    }

    @Test("QuotaWindow.isStale/hasRolledOver: past resetsAt is stale, future is not")
    func quotaWindowPastVsFuture() {
        let now = Date()
        let past = QuotaWindow(label: "5h", usedPercent: 50, resetsAt: now.addingTimeInterval(-1))
        let exactlyNow = QuotaWindow(label: "5h", usedPercent: 50, resetsAt: now)
        let future = QuotaWindow(label: "5h", usedPercent: 50, resetsAt: now.addingTimeInterval(1))

        #expect(past.isStale(now: now))
        #expect(past.hasRolledOver(now: now))
        #expect(exactlyNow.isStale(now: now)) // resetsAt <= now counts as stale
        #expect(!future.isStale(now: now))
        #expect(!future.hasRolledOver(now: now))
    }

    @Test("QuotaWindow.identity is unique per provider even with the same label")
    func quotaWindowIdentityIsPerProvider() {
        let window = QuotaWindow(label: "5h", usedPercent: 10)
        #expect(window.identity(for: .claudeCode) == "claudeCode::5h")
        #expect(window.identity(for: .codex) == "codex::5h")
        #expect(window.identity(for: .claudeCode) != window.identity(for: .codex))
    }

    // MARK: CombinedUsage aggregation

    @Test("CombinedUsage sums tokens, sessions, tool calls, and active seconds across providers")
    func combinedUsageAggregatesAcrossProviders() {
        let claude = ProviderUsage(
            provider: .claudeCode,
            tokens: TokenCounts(input: 100, output: 50),
            sessionCount: 3,
            toolCallCount: 7,
            activeSeconds: 600,
            availability: .ready
        )
        let codex = ProviderUsage(
            provider: .codex,
            tokens: TokenCounts(input: 10, output: 5),
            sessionCount: 1,
            toolCallCount: 2,
            activeSeconds: 120,
            availability: .ready
        )
        let combined = CombinedUsage(byProvider: [.claudeCode: claude, .codex: codex])

        #expect(combined.totalTokens.input == 110)
        #expect(combined.totalTokens.output == 55)
        #expect(combined.totalSessionCount == 4)
        #expect(combined.totalToolCallCount == 9)
        #expect(combined.totalActiveSeconds == 720)
    }

    @Test("CombinedUsage with no providers aggregates to all zero")
    func combinedUsageEmpty() {
        let combined = CombinedUsage(byProvider: [:])
        #expect(combined.totalTokens == .zero)
        #expect(combined.totalSessionCount == 0)
        #expect(combined.totalToolCallCount == 0)
        #expect(combined.totalActiveSeconds == 0)
    }

    // MARK: HistorySnapshot

    @Test("HistorySnapshot.id mirrors its timestamp")
    func historySnapshotIdentity() {
        let ts = Date()
        let snapshot = HistorySnapshot(timestamp: ts, usedPercentByProvider: [.claudeCode: 42], totalTokens: 1000)
        #expect(snapshot.id == ts)
        #expect(snapshot.usedPercentByProvider[.claudeCode] == 42)
    }

    @Test("HistorySnapshot round-trips through JSON with snake_case keys")
    func historySnapshotCoding() throws {
        let snapshot = HistorySnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            usedPercentByProvider: [.claudeCode: 55, .codex: 12],
            totalTokens: 4321
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(snapshot)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"total_tokens\""))
        #expect(json.contains("\"used_percent_by_provider\""))

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(HistorySnapshot.self, from: data)
        #expect(decoded.totalTokens == 4321)
        #expect(decoded.usedPercentByProvider[.claudeCode] == 55)
    }
}
