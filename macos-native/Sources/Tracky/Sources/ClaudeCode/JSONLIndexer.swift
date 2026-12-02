// JSONLIndexer.swift
// Incremental, concurrent indexer for Claude Code's local transcript files
// under ~/.claude/projects/**/*.jsonl (~6000+ files, ~1.5 GB combined).
//
// Strategy:
//  - IndexCache (a separate actor) remembers, per file, {size, mtime,
//    byteOffset, aggregate}. Unchanged files are served entirely from cache.
//    Grown files are read from byteOffset to EOF only (FileHandle seek).
//    Shrunk (truncated) or unseen files are parsed from byte 0.
//  - The actual file read + JSON-line parsing is done by free functions and
//    a `nonisolated` actor method so the work runs in parallel across a
//    TaskGroup instead of serializing on JSONLIndexer's own executor — only
//    the tiny cache reads/writes hop through the (fast, actor-isolated)
//    IndexCache.
//  - Progress is reported through an optional callback so a cold index of
//    6000 files can run off the main actor without the UI stalling.

import Foundation

// MARK: - Public result types

/// Combined result of an index pass, in the shape ClaudeCodeSource needs to
/// build a `ProviderUsage`.
public struct ClaudeCodeAggregate: Sendable {
    public var tokens: TokenCounts
    public var modelBreakdown: [String: TokenCounts]
    public var sessionCount: Int
    public var toolCallCount: Int
    public var activeSeconds: Int

    public static let empty = ClaudeCodeAggregate(
        tokens: .zero, modelBreakdown: [:], sessionCount: 0, toolCallCount: 0, activeSeconds: 0
    )
}

/// Progress notifications emitted while `indexAll` runs, so a cold index of
/// thousands of files can drive a progress indicator instead of appearing hung.
public enum IndexProgress: Sendable, Equatable {
    case scanning
    case indexing(filesDone: Int, filesTotal: Int)
    case finished(filesTotal: Int)
}

// MARK: - JSONLIndexer

public actor JSONLIndexer {

    /// Root directory to walk for `.jsonl` transcripts. Immutable and
    /// Sendable, so nonisolated code (running concurrently, off this actor's
    /// executor) can read it without hopping back to the actor.
    nonisolated let rootDirectory: URL

    /// Metadata cache. Its own actor serializes access to itself; reads/
    /// writes against it are cheap, so funneling every file's cache lookup
    /// through it does not become the concurrency bottleneck.
    nonisolated let cache: IndexCache

    /// Gaps between consecutive "user" record timestamps longer than this
    /// are treated as idle time and excluded from active-time accounting.
    private let activeGapThreshold: TimeInterval

    public init(
        rootDirectory: URL = JSONLIndexer.defaultRoot,
        cache: IndexCache = IndexCache(),
        activeGapThreshold: TimeInterval = 3600
    ) {
        self.rootDirectory = rootDirectory
        self.cache = cache
        self.activeGapThreshold = activeGapThreshold
    }

    /// `~/.claude/projects`
    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
    }

    /// Whether the transcripts directory exists at all.
    public func directoryExists() -> Bool {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: rootDirectory.path, isDirectory: &isDir)
        return exists && isDir.boolValue
    }

    /// Runs (or resumes) an incremental index pass over every `.jsonl` file
    /// under `rootDirectory`, and returns the combined aggregate. Safe to
    /// call repeatedly — subsequent calls only read newly-appended bytes.
    ///
    /// - Parameter progress: Optional callback invoked as files are scanned.
    ///   May be called from a background context; keep it cheap and hop to
    ///   `@MainActor` yourself if you need to touch UI state from it.
    public func indexAll(progress: (@Sendable (IndexProgress) -> Void)? = nil) async throws -> ClaudeCodeAggregate {
        progress?(.scanning)

        guard directoryExists() else {
            return .empty
        }

        let files = Self.walkJSONLFiles(under: rootDirectory)
        let total = files.count
        let currentPaths = Set(files.map(\.path))

        var processed = 0
        let gapThreshold = activeGapThreshold
        let indexCache = cache

        await withTaskGroup(of: Void.self) { group in
            for fileURL in files {
                group.addTask {
                    await Self.indexSingleFile(fileURL, cache: indexCache, activeGapThreshold: gapThreshold)
                }
            }
            for await _ in group {
                processed += 1
                progress?(.indexing(filesDone: processed, filesTotal: total))
            }
        }

        await cache.pruneEntries(keeping: currentPaths)
        await cache.save()

        let combined = await Self.combineAggregate(from: cache)
        progress?(.finished(filesTotal: total))
        return combined
    }

    // MARK: - File walking

    private static func walkJSONLFiles(under root: URL) -> [URL] {
        var results: [URL] = []
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in true } // keep walking past unreadable entries
        ) else {
            return results
        }
        for case let url as URL in enumerator {
            if url.pathExtension == "jsonl" {
                results.append(url)
            }
        }
        return results
    }

    // MARK: - Per-file indexing (nonisolated: runs concurrently, not on this actor's executor)

    /// Indexes a single file: decides whether to skip, resume-from-offset,
    /// or re-parse from scratch based on the cache, then reads/parses only
    /// the necessary bytes and writes the updated entry back to the cache.
    nonisolated private static func indexSingleFile(
        _ fileURL: URL,
        cache: IndexCache,
        activeGapThreshold: TimeInterval
    ) async {
        let path = fileURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

        let cached = await cache.entry(for: path)

        var startOffset: UInt64 = 0
        var aggregate = FileAggregate.empty

        if let cached {
            if cached.mtime == mtime && cached.size == size {
                // Unchanged since last index — nothing to do.
                return
            }
            if size < cached.size {
                // Truncated (or replaced with a smaller file) — re-parse from 0.
                startOffset = 0
                aggregate = .empty
            } else {
                // Grown (the common case: an ongoing session being appended
                // to). Resume from the cached byte offset — DO NOT re-read
                // the whole file, that is exactly the O(n)-per-refresh
                // failure mode this cache exists to avoid.
                startOffset = UInt64(cached.byteOffset)
                aggregate = cached.aggregate
            }
        }
        // else: never seen before — start from 0 with an empty aggregate.

        guard let (newLines, newOffset) = try? readNewLines(fileURL: fileURL, from: startOffset) else {
            return
        }

        for line in newLines {
            parseLine(line, into: &aggregate, activeGapThreshold: activeGapThreshold)
        }

        let updated = CachedFileEntry(path: path, size: size, mtime: mtime, byteOffset: Int64(newOffset), aggregate: aggregate)
        await cache.update(updated)
    }

    // MARK: - Combining

    private static func combineAggregate(from cache: IndexCache) async -> ClaudeCodeAggregate {
        let entries = await cache.allEntries()

        var tokensByModel: [String: TokenCounts] = [:]
        var toolCallCount = 0
        var activeSeconds = 0
        var sessionIds = Set<String>()

        for entry in entries {
            for (model, tc) in entry.aggregate.tokensByModel {
                tokensByModel[model, default: .zero] += tc
            }
            toolCallCount += entry.aggregate.toolCallCount
            activeSeconds += entry.aggregate.activeSeconds
            sessionIds.formUnion(entry.aggregate.sessionIds)
        }

        let totalTokens = tokensByModel.values.reduce(TokenCounts.zero, +)

        return ClaudeCodeAggregate(
            tokens: totalTokens,
            modelBreakdown: tokensByModel,
            sessionCount: sessionIds.count,
            toolCallCount: toolCallCount,
            activeSeconds: activeSeconds
        )
    }
}

// MARK: - Tail-read (free function: no actor isolation, safe to call from any concurrent context)

/// Reads every *complete* line (terminated by `\n`) from `offset` to EOF.
/// An in-progress, not-yet-newline-terminated trailing line (the file is
/// actively being appended to) is left unread — `newOffset` stops right
/// before it, so the next pass picks it up once it's complete.
private func readNewLines(fileURL: URL, from offset: UInt64) throws -> (lines: [String], newOffset: UInt64) {
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }

    try handle.seek(toOffset: offset)
    guard let data = try handle.readToEnd(), !data.isEmpty else {
        return ([], offset)
    }

    guard let lastNewline = data.lastIndex(of: 0x0A) else {
        // No complete line yet in the new bytes.
        return ([], offset)
    }

    let completeRange = data.startIndex...lastNewline
    let consumed = UInt64(data.distance(from: data.startIndex, to: lastNewline)) + 1
    let text = String(decoding: data[completeRange], as: UTF8.self)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    return (lines, offset + consumed)
}

// MARK: - Lenient JSONL line parsing (free functions: no actor isolation)

/// Parses one JSONL line and folds it into `aggregate`. Any malformed or
/// unrecognized line is silently skipped — never fatal, per the "lenient
/// decoding" requirement (unknown record types, missing fields, schema
/// drift are all expected in ~3-5M records).
private func parseLine(_ line: String, into aggregate: inout FileAggregate, activeGapThreshold: TimeInterval) {
    guard !line.isEmpty, let data = line.data(using: .utf8) else { return }
    guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
    guard let type = obj["type"] as? String else { return }

    if let sessionId = (obj["sessionId"] as? String) ?? (obj["session_id"] as? String) {
        if !aggregate.sessionIds.contains(sessionId) {
            aggregate.sessionIds.append(sessionId)
        }
    }

    switch type {
    case "assistant":
        parseAssistantRecord(obj, into: &aggregate)
    case "user":
        parseUserRecord(obj, into: &aggregate, activeGapThreshold: activeGapThreshold)
    default:
        // system / last-prompt / attachment / mode / permission-mode /
        // ai-title / file-history-snapshot / atis-latch / queue-operation /
        // cost-state / anything future: not part of the counted metrics.
        break
    }
}

private func parseAssistantRecord(_ obj: [String: Any], into aggregate: inout FileAggregate) {
    guard let message = obj["message"] as? [String: Any] else { return }
    let model = (message["model"] as? String) ?? "unknown"

    if let usage = message["usage"] as? [String: Any] {
        var tokens = TokenCounts()
        tokens.input = intValue(usage["input_tokens"])
        tokens.cacheCreation = intValue(usage["cache_creation_input_tokens"])
        tokens.cacheRead = intValue(usage["cache_read_input_tokens"])
        tokens.output = intValue(usage["output_tokens"])
        if let details = usage["output_tokens_details"] as? [String: Any] {
            tokens.thinking = intValue(details["thinking_tokens"])
        }
        aggregate.tokensByModel[model, default: .zero] += tokens
    }
    aggregate.assistantCount += 1

    if let content = message["content"] as? [[String: Any]] {
        for block in content where (block["type"] as? String) == "tool_use" {
            aggregate.toolCallCount += 1
        }
    }
}

private func parseUserRecord(_ obj: [String: Any], into aggregate: inout FileAggregate, activeGapThreshold: TimeInterval) {
    guard let timestampString = obj["timestamp"] as? String,
          let timestamp = parseISO8601(timestampString) else { return }

    if let last = aggregate.lastUserTimestamp {
        let gap = timestamp.timeIntervalSince(last)
        if gap > 0 && gap <= activeGapThreshold {
            aggregate.activeSeconds += Int(gap.rounded())
        }
    }
    // Only move the watermark forward — out-of-order lines never rewind it.
    if aggregate.lastUserTimestamp == nil || timestamp > aggregate.lastUserTimestamp! {
        aggregate.lastUserTimestamp = timestamp
    }
}

private func intValue(_ any: Any?) -> Int {
    if let n = any as? NSNumber { return n.intValue }
    if let i = any as? Int { return i }
    return 0
}

/// Parses "2026-08-24T16:50:28.252Z"-style timestamps (with or without
/// fractional seconds). A tiny thread-local-free helper — safe to call
/// concurrently since each call constructs its own formatter.
private func parseISO8601(_ string: String) -> Date? {
    let withFractional = ISO8601DateFormatter()
    withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = withFractional.date(from: string) {
        return date
    }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: string)
}
