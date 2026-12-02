// IndexCache.swift
// Persisted, actor-isolated metadata cache for the Claude Code JSONL indexer.
//
// Stores one entry per transcript file: its last-seen size/mtime, the byte
// offset up to which it has been parsed, and the aggregated metrics parsed
// so far. On refresh, JSONLIndexer consults this cache to decide whether a
// file is unchanged (skip entirely), appended-to (read only the new tail),
// or truncated/unseen (re-parse from the start). This is what keeps a
// refresh over ~1.5 GB / 6000 files from re-reading everything every time.

import Foundation

// MARK: - FileAggregate

/// Metrics accumulated from a single transcript file. Two of these merge by
/// simple field-wise addition (tokensByModel keyed sum, counts summed,
/// sessionIds unioned) — see `FileAggregate.merged(into:)`.
public struct FileAggregate: Sendable, Codable, Equatable {
    /// Every distinct sessionId/session_id seen in this file (normally one).
    public var sessionIds: [String]
    /// Token totals keyed by model id (e.g. "claude-sonnet-5").
    public var tokensByModel: [String: TokenCounts]
    /// Count of `tool_use` content blocks across assistant records.
    public var toolCallCount: Int
    /// Count of assistant records seen (informational).
    public var assistantCount: Int
    /// Gap-based active seconds accumulated from consecutive "user" record
    /// timestamps (see JSONLIndexer's active-time algorithm).
    public var activeSeconds: Int
    /// Timestamp of the last "user" record seen — carried across incremental
    /// reads so a gap that spans two refreshes is still computed correctly.
    public var lastUserTimestamp: Date?

    public init(
        sessionIds: [String] = [],
        tokensByModel: [String: TokenCounts] = [:],
        toolCallCount: Int = 0,
        assistantCount: Int = 0,
        activeSeconds: Int = 0,
        lastUserTimestamp: Date? = nil
    ) {
        self.sessionIds = sessionIds
        self.tokensByModel = tokensByModel
        self.toolCallCount = toolCallCount
        self.assistantCount = assistantCount
        self.activeSeconds = activeSeconds
        self.lastUserTimestamp = lastUserTimestamp
    }

    public static let empty = FileAggregate()
}

// MARK: - CachedFileEntry

/// Everything IndexCache knows about one transcript file.
public struct CachedFileEntry: Sendable, Codable, Equatable {
    /// Absolute path to the `.jsonl` file.
    public var path: String
    /// File size in bytes as of the last successful parse.
    public var size: Int64
    /// File modification time (seconds since 1970) as of the last successful parse.
    public var mtime: Double
    /// Byte offset up to which the file has been consumed. The next read
    /// starts here via `FileHandle.seek(toOffset:)`.
    public var byteOffset: Int64
    /// Aggregated metrics for everything parsed so far (0..<byteOffset).
    public var aggregate: FileAggregate

    public init(path: String, size: Int64, mtime: Double, byteOffset: Int64, aggregate: FileAggregate) {
        self.path = path
        self.size = size
        self.mtime = mtime
        self.byteOffset = byteOffset
        self.aggregate = aggregate
    }
}

// MARK: - IndexCache

/// Thread-safe (actor-isolated) store for `CachedFileEntry` values, persisted
/// as a single JSON document under Application Support.
public actor IndexCache {

    /// Default on-disk location: `~/Library/Application Support/Tracky/index.json`.
    public static var defaultCacheURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Tracky", isDirectory: true).appendingPathComponent("index.json")
    }

    private let cacheURL: URL
    private var entries: [String: CachedFileEntry] = [:]
    private var loaded = false

    public init(cacheURL: URL = IndexCache.defaultCacheURL) {
        self.cacheURL = cacheURL
    }

    /// Loads the on-disk cache into memory, once. Safe to call repeatedly.
    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: cacheURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let decoded = try? decoder.decode([CachedFileEntry].self, from: data) {
            for entry in decoded {
                entries[entry.path] = entry
            }
        }
    }

    /// Looks up the cached entry for a file path, loading from disk first if needed.
    public func entry(for path: String) -> CachedFileEntry? {
        ensureLoaded()
        return entries[path]
    }

    /// Inserts or replaces the cached entry for a file.
    public func update(_ entry: CachedFileEntry) {
        ensureLoaded()
        entries[entry.path] = entry
    }

    /// All cached entries currently held (used to build the combined aggregate).
    public func allEntries() -> [CachedFileEntry] {
        ensureLoaded()
        return Array(entries.values)
    }

    /// Drops entries for files that no longer exist on disk, so a deleted
    /// transcript doesn't keep contributing stale counts forever.
    public func pruneEntries(keeping validPaths: Set<String>) {
        ensureLoaded()
        entries = entries.filter { validPaths.contains($0.key) }
    }

    /// Persists the current in-memory cache to disk (atomic write).
    public func save() {
        ensureLoaded()
        let dir = cacheURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            let data = try encoder.encode(Array(entries.values))
            try data.write(to: cacheURL, options: .atomic)
        } catch {
            // Best-effort persistence — a failed write just means the next
            // refresh re-derives from a cold (or stale) cache; never fatal.
        }
    }
}
