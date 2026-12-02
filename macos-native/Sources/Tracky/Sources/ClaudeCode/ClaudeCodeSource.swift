// ClaudeCodeSource.swift
// UsageSource conformer that reads Claude Code's local JSONL transcripts
// (~/.claude/projects/**/*.jsonl) via JSONLIndexer/IndexCache, merged with
// live quota windows (5-hour / 7-day / 7-day-Sonnet) fetched from
// AnthropicQuotaClient using the OAuth token in the Keychain.

import Foundation

/// Reads usage for the Claude Code provider from local transcript files and
/// (best-effort, non-blocking) the live Anthropic OAuth usage endpoint.
///
/// The two data sources are independent by design: local token counts come
/// from JSONL transcripts on disk and are always trustworthy when the
/// directory exists, while quota *percentages* require a live network call
/// and a signed-in Keychain token. A missing token or a failed network call
/// is a normal, expected condition (not installed / not signed in / offline)
/// and must never demote the provider to `.error` — only the quota window
/// list is affected, not `availability`.
public struct ClaudeCodeSource: UsageSource {
    public let provider: Provider = .claudeCode

    private let indexer: JSONLIndexer
    private let quotaClient: AnthropicQuotaClient

    /// Holds the human-readable reason the most recent quota fetch failed
    /// (or `nil` after a success), so the UI can surface "quota unavailable:
    /// <reason>" without touching `ProviderUsage.availability`. Backed by an
    /// actor because `load()` may run concurrently with UI reads of this.
    public let quotaStatus = QuotaFetchStatus()

    /// Upper bound on how long the live quota fetch is allowed to take
    /// before `load()` gives up on it and returns local data with empty
    /// quotas. `AnthropicQuotaClient` already applies its own 10s
    /// `URLRequest.timeoutInterval`; this is a second, slightly longer
    /// backstop so a hang anywhere else in the fetch path (e.g. a slow
    /// Keychain query) still can't delay the JSONL numbers.
    private let quotaTimeout: TimeInterval

    /// - Parameters:
    ///   - indexer: Defaults to indexing `~/.claude/projects` with a fresh
    ///     on-disk cache at the standard Application Support location.
    ///     Inject a differently-configured indexer in tests.
    ///   - quotaClient: Defaults to a live `AnthropicQuotaClient` hitting
    ///     `api.anthropic.com`. Inject a stub in tests.
    ///   - quotaTimeout: Seconds to wait for the quota fetch before giving up
    ///     on it. Defaults to 12s (above the client's own 10s request timeout).
    public init(
        indexer: JSONLIndexer = JSONLIndexer(),
        quotaClient: AnthropicQuotaClient = AnthropicQuotaClient(),
        quotaTimeout: TimeInterval = 12.0
    ) {
        self.indexer = indexer
        self.quotaClient = quotaClient
        self.quotaTimeout = quotaTimeout
    }

    public func isAvailable() async -> Bool {
        await indexer.directoryExists()
    }

    public func load() async throws -> ProviderUsage {
        // Run the JSONL index and the live quota fetch concurrently so a
        // slow (or absent) network call never delays local token counts.
        async let aggregateTask = indexer.indexAll()
        async let quotaOutcomeTask = fetchQuotaWindowsWithTimeout()

        let aggregate = try await aggregateTask
        let (quotas, failureReason) = await quotaOutcomeTask
        await quotaStatus.record(failureReason)

        return ProviderUsage(
            provider: provider,
            tokens: aggregate.tokens,
            sessionCount: aggregate.sessionCount,
            toolCallCount: aggregate.toolCallCount,
            activeSeconds: aggregate.activeSeconds,
            modelBreakdown: aggregate.modelBreakdown,
            quotas: quotas,
            lastUpdated: Date(),
            // Always .ready when we get this far: the JSONL aggregate above
            // either succeeded or this function already threw. A quota
            // failure never downgrades availability — the local log data is
            // genuinely fine even when the network call isn't.
            availability: .ready
        )
    }

    // MARK: - Quota fetch (best-effort, never throws, never blocks `load()`)

    /// Fetches live quota windows, racing the fetch against `quotaTimeout`.
    /// Returns `([], reason)` for any failure — missing/invalid Keychain
    /// token, HTTP error, transport error, bad JSON, or timeout — and
    /// `(windows, nil)` on success. Never throws.
    private func fetchQuotaWindowsWithTimeout() async -> ([QuotaWindow], String?) {
        await withTaskGroup(of: QuotaFetchRaceResult.self) { group in
            group.addTask {
                do {
                    let windows = try await quotaClient.fetchQuotaWindows()
                    return .completed(.success(windows))
                } catch let error as AnthropicQuotaError {
                    return .completed(.failure(error))
                } catch {
                    return .completed(.failure(.networkError))
                }
            }
            group.addTask {
                let nanoseconds = UInt64(max(quotaTimeout, 0) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                return .timedOut
            }

            defer { group.cancelAll() }
            let first = await group.next() ?? .timedOut

            switch first {
            case .completed(.success(let windows)):
                return (windows, nil)
            case .completed(.failure(let error)):
                return ([], Self.describe(error))
            case .timedOut:
                return ([], "quota request timed out after \(Int(quotaTimeout))s")
            }
        }
    }

    private enum QuotaFetchRaceResult: Sendable {
        case completed(Result<[QuotaWindow], AnthropicQuotaError>)
        case timedOut
    }

    /// Maps a typed quota-fetch error to a short, non-sensitive, UI-safe
    /// message. Never includes the token or any Keychain payload contents.
    private static func describe(_ error: AnthropicQuotaError) -> String {
        switch error {
        case .unauthenticated:
            return "not signed in to Claude Code (no Keychain token found)"
        case .authExpired(let status):
            return "Claude Code sign-in expired (HTTP \(status))"
        case .rateLimited:
            return "rate limited by Anthropic (HTTP 429)"
        case .httpError(let status):
            return "quota request failed (HTTP \(status))"
        case .networkError:
            return "network error while fetching quota"
        case .decodeFailed:
            return "quota response was not in the expected format"
        }
    }
}

/// Actor-isolated holder for the most recent quota-fetch failure reason (or
/// `nil` after a success), so a caller can show "quota unavailable: <reason>"
/// without needing a new field on `ProviderUsage`/`Availability`.
public actor QuotaFetchStatus {
    public private(set) var lastFailureReason: String?

    public init() {}

    func record(_ reason: String?) {
        lastFailureReason = reason
    }
}
