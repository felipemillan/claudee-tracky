// CoreSmokeTests.swift
// Minimal smoke coverage proving the test target actually links against and
// exercises the app module (importing an @main executable target). Feature
// agents add their own real tests alongside this one.

import Foundation
import Testing
@testable import Tracky

@Suite("Core smoke tests")
struct CoreSmokeTests {

    @Test("TokenCounts sums categories")
    func tokenCountsTotal() {
        let counts = TokenCounts(input: 10, output: 20, cacheCreation: 1, cacheRead: 2, thinking: 3)
        #expect(counts.total == 36)
    }

    @Test("TokenCounts addition is componentwise")
    func tokenCountsAddition() {
        let a = TokenCounts(input: 1, output: 2)
        let b = TokenCounts(input: 3, output: 4)
        let sum = a + b
        #expect(sum.input == 4)
        #expect(sum.output == 6)
    }

    @Test("Formatting.percent treats <=1.0 as a fraction")
    func percentFormatting() {
        #expect(Formatting.percent(0.42) == "42%")
        #expect(Formatting.percent(42.0) == "42%")
    }

    @Test("Formatting.compactResetCountdown matches the TS/Rust contract")
    func compactResetCountdown() {
        let now = Date()
        #expect(Formatting.compactResetCountdown(until: nil, from: now) == nil)
        #expect(Formatting.compactResetCountdown(until: now.addingTimeInterval(-10), from: now) == "now")
        let future = now.addingTimeInterval(3 * 3600 + 15 * 60)
        #expect(Formatting.compactResetCountdown(until: future, from: now) == "3h 15m")
        let soon = now.addingTimeInterval(9 * 60)
        #expect(Formatting.compactResetCountdown(until: soon, from: now) == "9m")
    }

    @Test("QuotaWindow.isStale reflects resetsAt vs now")
    func quotaWindowStaleness() {
        let now = Date()
        let stale = QuotaWindow(label: "5h", usedPercent: 50, resetsAt: now.addingTimeInterval(-1))
        let fresh = QuotaWindow(label: "5h", usedPercent: 50, resetsAt: now.addingTimeInterval(60))
        #expect(stale.isStale(now: now))
        #expect(!fresh.isStale(now: now))
        #expect(stale.identity(for: .claudeCode) == "claudeCode::5h")
    }

    @Test("Settings decodes missing fields to defaults")
    func settingsMigrationSafeDecoding() throws {
        let partialJSON = "{\"refresh_interval\": 60}".data(using: .utf8)!
        let settings = try JSONDecoder().decode(Settings.self, from: partialJSON)
        #expect(settings.refreshInterval == 60)
        #expect(settings.thresholds == [75, 80, 90, 95, 100])
        #expect(settings.menuBarMode == .full)
        #expect(settings.theme == .system)
    }

    @Test("UsageStore.refresh isolates a failing source")
    func usageStoreIsolatesFailures() async {
        struct FailingSource: UsageSource {
            let provider: Provider = .codex
            func isAvailable() async -> Bool { true }
            func load() async throws -> ProviderUsage {
                struct Boom: Error {}
                throw Boom()
            }
        }
        struct OKSource: UsageSource {
            let provider: Provider = .claudeCode
            func isAvailable() async -> Bool { true }
            func load() async throws -> ProviderUsage {
                ProviderUsage(provider: .claudeCode, availability: .ready)
            }
        }

        let store = await UsageStore(sources: [FailingSource(), OKSource()])
        await store.refresh()

        let codexUsage = await store.usage[.codex]
        let claudeUsage = await store.usage[.claudeCode]
        let lastError = await store.lastError

        if case .error = codexUsage?.availability {
            // expected
        } else {
            Issue.record("expected codex to be in an error state")
        }
        #expect(claudeUsage?.availability == .ready)
        #expect(lastError[.codex] != nil)
        #expect(lastError[.claudeCode] == nil)
    }
}
