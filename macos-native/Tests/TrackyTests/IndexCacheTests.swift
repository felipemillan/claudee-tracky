// IndexCacheTests.swift
// Proves the two load-bearing performance properties of the JSONLIndexer /
// IndexCache pair:
//   1. A file whose size and mtime are unchanged since the last pass is not
//      re-parsed — the cached aggregate is served verbatim.
//   2. A file that has grown is read only from its previously-stored byte
//      offset, not from byte 0.
//
// Both tests inject a deliberately-wrong "seed" aggregate into the cache so
// that if JSONLIndexer ever re-parsed the file's real bytes from scratch,
// the assertions below would fail (the real parse would either overwrite
// the seed value, or omit it entirely).

import Foundation
import Testing
@testable import Tracky
#if canImport(Darwin)
import Darwin
#endif

@Suite("IndexCache + JSONLIndexer resume behavior")
struct IndexCacheTests {

    /// Canonicalizes a path via `realpath(3)`. `URL.resolvingSymlinksInPath()`
    /// deliberately leaves `/var` (and `/tmp`) unresolved as a special case,
    /// but `FileManager`'s directory enumerator — which `JSONLIndexer` walks
    /// files with — returns fully `/private/var`-resolved paths. Without
    /// canonicalizing here, a path built by hand
    /// (`root.appendingPathComponent(...)`) never string-matches the path
    /// the indexer's cache keys entries under, breaking every
    /// cache-identity assertion below.
    private static func canonicalPath(_ path: String) -> String {
        var buffer = [Int8](repeating: 0, count: Int(PATH_MAX))
        guard realpath(path, &buffer) != nil else { return path }
        return String(cString: buffer)
    }

    private static func makeScratchEnvironment() throws -> (root: URL, cacheURL: URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrackyIndexCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let canonicalBase = URL(fileURLWithPath: canonicalPath(base.path), isDirectory: true)
        let root = canonicalBase.appendingPathComponent("transcripts", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cacheURL = canonicalBase.appendingPathComponent("index.json")
        return (root, cacheURL)
    }

    @Test("an unchanged file (same size + mtime) is served from cache, not re-parsed")
    func unchangedFileIsNotReparsed() async throws {
        let (root, cacheURL) = try Self.makeScratchEnvironment()
        let fileURL = root.appendingPathComponent("stable.jsonl")
        let realLine = #"{"type":"assistant","sessionId":"s1","message":{"model":"real-model","usage":{"input_tokens":42,"output_tokens":8}}}"#
        try (realLine + "\n").write(to: fileURL, atomically: true, encoding: .utf8)

        let cache = IndexCache(cacheURL: cacheURL)
        let indexer = JSONLIndexer(rootDirectory: root, cache: cache)

        // First pass: real content is genuinely parsed.
        let firstPass = try await indexer.indexAll()
        #expect(firstPass.modelBreakdown["real-model"]?.input == 42)

        // Corrupt the cached aggregate in place, keeping size/mtime exactly
        // as recorded, so the "unchanged" fast path is the only way the
        // corrupted value could survive a second pass.
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let realSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let realMtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

        guard var entry = await cache.entry(for: fileURL.path) else {
            Issue.record("expected a cached entry after the first pass")
            return
        }
        #expect(entry.size == realSize)
        #expect(entry.mtime == realMtime)

        var seededAggregate = FileAggregate.empty
        seededAggregate.tokensByModel["corrupted-seed-model"] = TokenCounts(input: 777)
        entry.aggregate = seededAggregate
        await cache.update(entry)

        // Second pass over the SAME, untouched file: because size/mtime
        // match, the indexer must skip re-parsing and the seeded (corrupt)
        // aggregate must come back unchanged.
        let secondPass = try await indexer.indexAll()
        #expect(secondPass.modelBreakdown["corrupted-seed-model"]?.input == 777)
        #expect(secondPass.modelBreakdown["real-model"] == nil)
    }

    @Test("a grown file is read only from its stored byte offset, not from byte 0")
    func grownFileResumesFromStoredOffset() async throws {
        let (root, cacheURL) = try Self.makeScratchEnvironment()
        let fileURL = root.appendingPathComponent("growing.jsonl")

        // partA is real, valid JSON for "should-not-be-reparsed-model" — if
        // the indexer ever re-parses from byte 0 instead of resuming, this
        // model's tokens would reappear in the result.
        let partA = #"{"type":"assistant","sessionId":"s1","message":{"model":"should-not-be-reparsed-model","usage":{"input_tokens":500,"output_tokens":500}}}"#
            + "\n"
        try partA.write(to: fileURL, atomically: true, encoding: .utf8)
        let partAByteCount = Int64(partA.utf8.count)

        // Seed the cache as if partA had already been consumed, but with a
        // deliberately different aggregate than partA's real content would
        // produce, keyed to a distinguishable "seed-model".
        var seededAggregate = FileAggregate.empty
        seededAggregate.tokensByModel["seed-model"] = TokenCounts(input: 12, output: 34)
        let seededEntry = CachedFileEntry(
            path: fileURL.path,
            size: partAByteCount,
            mtime: 0, // deliberately stale/wrong — size mismatch alone must trigger the grown-file path
            byteOffset: partAByteCount,
            aggregate: seededAggregate
        )
        let cache = IndexCache(cacheURL: cacheURL)
        await cache.update(seededEntry)

        // Grow the file with a second, distinct record.
        let partB = #"{"type":"assistant","sessionId":"s2","message":{"model":"b-model","usage":{"input_tokens":5,"output_tokens":6}}}"#
            + "\n"
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        handle.write(Data(partB.utf8))
        try handle.close()

        let indexer = JSONLIndexer(rootDirectory: root, cache: cache)
        let aggregate = try await indexer.indexAll()

        // The seeded baseline must be preserved verbatim (proves resume, not
        // reparse-from-empty)...
        #expect(aggregate.modelBreakdown["seed-model"]?.input == 12)
        #expect(aggregate.modelBreakdown["seed-model"]?.output == 34)
        // ...only the new tail (partB) is freshly parsed...
        #expect(aggregate.modelBreakdown["b-model"]?.input == 5)
        #expect(aggregate.modelBreakdown["b-model"]?.output == 6)
        // ...and partA's real content was never (re-)parsed.
        #expect(aggregate.modelBreakdown["should-not-be-reparsed-model"] == nil)
    }

    @Test("pruneEntries drops entries for files that no longer exist")
    func pruneEntriesDropsMissingFiles() async throws {
        let (_, cacheURL) = try Self.makeScratchEnvironment()
        let cache = IndexCache(cacheURL: cacheURL)

        let keptEntry = CachedFileEntry(path: "/tmp/kept.jsonl", size: 1, mtime: 0, byteOffset: 1, aggregate: .empty)
        let droppedEntry = CachedFileEntry(path: "/tmp/dropped.jsonl", size: 1, mtime: 0, byteOffset: 1, aggregate: .empty)
        await cache.update(keptEntry)
        await cache.update(droppedEntry)

        await cache.pruneEntries(keeping: ["/tmp/kept.jsonl"])

        let remaining = await cache.allEntries()
        #expect(remaining.count == 1)
        #expect(remaining.first?.path == "/tmp/kept.jsonl")
    }
}
