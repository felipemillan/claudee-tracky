// UsageSource.swift
// Contract every provider-specific usage reader must implement. Feature agents
// add concrete conformers (ClaudeCodeUsageSource, AntigravityUsageSource, ...)
// under Sources/Tracky/Sources/ (or similar) and register them with UsageStore.

import Foundation

/// A source of usage data for one provider. Conformers are expected to be
/// stateless or actor-isolated internally; the protocol itself only requires
/// Sendable so instances can be passed freely across concurrency domains.
public protocol UsageSource: Sendable {
    /// Which provider this source reads data for.
    var provider: Provider { get }

    /// Whether this provider's data can currently be read (e.g. the CLI is
    /// installed and its data directory exists). Should be cheap and fast;
    /// UsageStore may call it frequently.
    func isAvailable() async -> Bool

    /// Loads a fresh usage snapshot for this provider. Throws on any failure
    /// (missing files, parse errors, I/O errors); UsageStore converts a thrown
    /// error into `.error(String)` availability rather than propagating it.
    func load() async throws -> ProviderUsage
}
