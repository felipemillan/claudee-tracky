// UsageStore.swift
// The app's single source of truth for provider usage. Owns the registered
// UsageSource list and fans out refreshes concurrently, isolating failures
// per-provider so one broken source never blocks the others.

import Foundation
import Observation

@MainActor
@Observable
public final class UsageStore {
    /// Latest known usage per provider, keyed by Provider.
    public private(set) var usage: [Provider: ProviderUsage]

    /// True while a refresh() call is in flight.
    public private(set) var isRefreshing: Bool = false

    /// Timestamp of the most recently completed refresh (nil if none yet).
    public private(set) var lastRefreshCompletedAt: Date?

    /// Most recent error message per provider, cleared the moment that
    /// provider's next load succeeds. Populated in addition to (not instead
    /// of) `usage[provider].availability`, so the UI can show a persistent
    /// "last error" string even after `availability` has moved on.
    public private(set) var lastError: [Provider: String] = [:]

    /// Progress of a cold (from-scratch) index build, 0.0...1.0, or `nil`
    /// when no source is currently reporting incremental progress. Sources
    /// that support it (e.g. ClaudeCodeSource's JSONL indexer) should update
    /// this via a future hook; until wired, it stays `nil` and the UI should
    /// treat `nil` as "no progress to show" rather than "0%".
    public internal(set) var indexProgress: Double?

    /// Called on the main actor after every `refresh()` completes (whether
    /// or not every provider succeeded). Subscribers — the threshold
    /// notifier, the history store — read `combined` from here rather than
    /// polling.
    public var onRefreshCompleted: ((CombinedUsage) -> Void)?

    private let sources: [any UsageSource]

    /// - Parameter sources: Registered usage sources, one per provider.
    ///   Feature agents append their conformers here at app startup.
    public init(sources: [any UsageSource] = []) {
        self.sources = sources
        var initial: [Provider: ProviderUsage] = [:]
        for source in sources {
            initial[source.provider] = .empty(source.provider)
        }
        self.usage = initial
    }

    /// Combined/aggregate view over the current usage snapshot.
    public var combined: CombinedUsage {
        CombinedUsage(byProvider: usage)
    }

    /// Refreshes every registered source concurrently. Each source's result
    /// (or failure) is applied independently — a thrown error from one
    /// source becomes `.error(String)` availability for that provider only
    /// and does not affect the others or fail the overall refresh.
    public func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        await withTaskGroup(of: (Provider, Result<ProviderUsage, Error>).self) { group in
            for source in sources {
                group.addTask {
                    do {
                        let available = await source.isAvailable()
                        guard available else {
                            return (source.provider, .success(
                                ProviderUsage(provider: source.provider, availability: .notInstalled)
                            ))
                        }
                        let result = try await source.load()
                        return (source.provider, .success(result))
                    } catch {
                        return (source.provider, .failure(error))
                    }
                }
            }

            for await (provider, result) in group {
                switch result {
                case .success(let providerUsage):
                    self.usage[provider] = providerUsage
                    self.lastError.removeValue(forKey: provider)
                case .failure(let error):
                    let message = String(describing: error)
                    var errored = self.usage[provider] ?? .empty(provider)
                    errored.availability = .error(message)
                    errored.lastUpdated = Date()
                    self.usage[provider] = errored
                    self.lastError[provider] = message
                }
            }
        }

        lastRefreshCompletedAt = Date()
        onRefreshCompleted?(combined)
    }

    /// Refreshes a single registered source, isolating its failure the same
    /// way `refresh()` does. No-op if `provider` has no registered source.
    /// Does not touch `isRefreshing`, `lastRefreshCompletedAt`, or invoke
    /// `onRefreshCompleted` — it's meant for a targeted, out-of-band update
    /// (e.g. a manual "retry this provider" action) rather than a full cycle.
    public func refreshProvider(_ provider: Provider) async {
        guard let source = sources.first(where: { $0.provider == provider }) else { return }
        do {
            let available = await source.isAvailable()
            guard available else {
                usage[provider] = ProviderUsage(provider: provider, availability: .notInstalled)
                lastError.removeValue(forKey: provider)
                return
            }
            let result = try await source.load()
            usage[provider] = result
            lastError.removeValue(forKey: provider)
        } catch {
            let message = String(describing: error)
            var errored = usage[provider] ?? .empty(provider)
            errored.availability = .error(message)
            errored.lastUpdated = Date()
            usage[provider] = errored
            lastError[provider] = message
        }
    }
}
