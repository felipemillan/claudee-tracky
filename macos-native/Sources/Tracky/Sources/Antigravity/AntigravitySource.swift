// AntigravitySource.swift
// UsageSource conformer for the Antigravity IDE (Gemini). Combines quota data
// from the language server RPC (LanguageServerClient) with session/step
// counts read from the local conversations SQLite store (ConversationsDB).

import Foundation

/// Reads Antigravity usage: quota windows via the local language server RPC,
/// and session/step counts via the read-only conversations database.
public struct AntigravitySource: UsageSource {
    public let provider: Provider = .antigravity

    private let client = LanguageServerClient()
    private let conversationsDB = ConversationsDB()

    public init() {}

    /// Cheap presence check: the Antigravity IDE (and its bundled language
    /// server binary) must be installed. Nothing is spawned here.
    public func isAvailable() async -> Bool {
        await client.isInstalled()
    }

    public func load() async throws -> ProviderUsage {
        guard await isAvailable() else {
            return ProviderUsage(provider: provider, availability: .notInstalled)
        }

        // Session/step counts from the local conversations store. This is
        // read-only and safe to attempt regardless of quota fetch outcome.
        let conversations = await conversationsDB.readAllConversations()
        let sessionCount = conversations.count
        let toolCallCount = conversations.reduce(0) { $0 + $1.stepCount }

        // Quota windows from the language server (discovery-first, spawns a
        // fallback server only if nothing running responds).
        do {
            let snapshot = try await client.fetchQuotaSnapshot()
            let quotas = snapshot.models.map { model in
                QuotaWindow(
                    label: model.label,
                    usedPercent: Double(model.usedPercent),
                    resetsAt: nil // language server reports a relative duration, not an absolute reset date
                )
            }

            return ProviderUsage(
                provider: provider,
                sessionCount: sessionCount,
                toolCallCount: toolCallCount,
                quotas: quotas,
                lastUpdated: Date(),
                availability: .ready
            )
        } catch {
            // Quota fetch failed (e.g. no OAuth creds, language server
            // unreachable) — still surface whatever local session data we
            // have rather than failing the whole provider.
            return ProviderUsage(
                provider: provider,
                sessionCount: sessionCount,
                toolCallCount: toolCallCount,
                lastUpdated: Date(),
                availability: .error(describeError(error))
            )
        }
    }

    private func describeError(_ error: Error) -> String {
        if let lsError = error as? LanguageServerError {
            switch lsError {
            case .homeDirectoryUnavailable: return "Home directory unavailable"
            case .credentialsNotFound: return "Antigravity OAuth credentials not found"
            case .credentialsUnreadable(let detail): return "Could not read OAuth credentials: \(detail)"
            case .binaryNotFound: return "Antigravity language server binary not found"
            case .noFreePort: return "No free local port available"
            case .spawnFailed(let detail): return "Failed to spawn language server: \(detail)"
            case .statusNeverReady: return "Language server did not become ready"
            case .saveOAuthFailed(let detail): return "Failed to save OAuth token: \(detail)"
            case .userStatusFailed(let detail): return "Failed to fetch user status: \(detail)"
            case .missingQuotaConfig: return "No quota configuration in response"
            }
        }
        return error.localizedDescription
    }
}
