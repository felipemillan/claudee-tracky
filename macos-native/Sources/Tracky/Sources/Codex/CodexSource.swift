// CodexSource.swift
// UsageSource conformer for the Codex CLI.
//
// REALITY CHECK: Codex CLI 0.153.4 IS installed on this machine (`codex` on
// PATH), but it has never been logged in and ~/.codex/sessions does not
// exist — only a set of SQLite databases used by its app-server daemon
// (never a rollout-*.jsonl directory; see the full notice at the top of
// CodexSessionParser.swift for exactly what was found). The on-disk JSONL
// layout parsed below is therefore still unverified against real content.
// isAvailable() is the safety net: it checks for ~/.codex/sessions and
// returns false whenever that directory is absent, so CodexSource never
// fabricates data. When unavailable, UsageStore/UI should report
// `.notInstalled` and hide the Codex pane rather than show zeros as if they
// were real.

import Foundation

/// Reads Codex CLI usage from `~/.codex/sessions/**/rollout-*.jsonl`.
///
/// Stateless and Sendable: all work happens per-call inside `load()`, off
/// the main actor, using only Foundation file I/O and JSON parsing.
public struct CodexSource: UsageSource {
    public let provider: Provider = .codex

    private let sessionsRoot: URL

    /// - Parameter codexHome: Override for `~/.codex` (used by tests). Defaults
    ///   to the real home directory location.
    public init(codexHome: URL? = nil) {
        let base = codexHome ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex", isDirectory: true)
        self.sessionsRoot = base.appendingPathComponent("sessions", isDirectory: true)
    }

    public func isAvailable() async -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: sessionsRoot.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    public func load() async throws -> ProviderUsage {
        guard await isAvailable() else {
            return ProviderUsage(provider: .codex, availability: .notInstalled)
        }

        let parser = CodexSessionParser()
        let sessions = parser.parseAllSessions(sessionsRoot: sessionsRoot)

        guard !sessions.isEmpty else {
            // Directory exists but nothing parseable found yet — not an error,
            // just an empty-but-ready snapshot.
            return ProviderUsage(
                provider: .codex,
                lastUpdated: Date(),
                availability: .ready
            )
        }

        var totalTokens = TokenCounts.zero
        var totalToolCalls = 0
        var totalActiveSeconds = 0
        var modelBreakdown: [String: TokenCounts] = [:]
        var latestUpdate: Date = .distantPast

        for session in sessions {
            totalTokens += session.tokens
            totalToolCalls += session.toolCallCount

            if let started = session.startedAt, let updated = session.updatedAt, updated > started {
                totalActiveSeconds += Int(updated.timeIntervalSince(started))
            }

            let modelKey = session.model ?? "unknown"
            modelBreakdown[modelKey, default: .zero] += session.tokens

            if let updated = session.updatedAt, updated > latestUpdate {
                latestUpdate = updated
            }
        }

        return ProviderUsage(
            provider: .codex,
            tokens: totalTokens,
            sessionCount: sessions.count,
            toolCallCount: totalToolCalls,
            activeSeconds: totalActiveSeconds,
            modelBreakdown: modelBreakdown,
            quotas: [],
            lastUpdated: latestUpdate == .distantPast ? Date() : latestUpdate,
            availability: .ready
        )
    }
}
