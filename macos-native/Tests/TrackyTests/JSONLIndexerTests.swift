// JSONLIndexerTests.swift
// Coverage for JSONLIndexer's lenient JSONL parsing: a real assistant record
// with usage, a malformed line, an unknown record type, and a truncated
// final line — asserting token/tool/session aggregation and that garbage is
// skipped rather than fatal.
//
// Each test points JSONLIndexer at an isolated temp directory (never the
// fixture file itself) so mutation tests ("grow the file") never touch the
// checked-in fixture, and each test gets its own on-disk IndexCache so runs
// never interfere with each other.

import Foundation
import Testing
@testable import Tracky

@Suite("JSONLIndexer")
struct JSONLIndexerTests {

    // MARK: - Fixture loading

    /// Path to Tests/TrackyTests/Fixtures/jsonl/, resolved from this source
    /// file's own location so it works regardless of the working directory
    /// `swift test` is invoked from.
    private static var fixturesDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/jsonl", isDirectory: true)
    }

    private static func loadFixture(_ name: String) throws -> String {
        let url = fixturesDir.appendingPathComponent(name)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// A fresh, empty scratch directory + cache file under a unique temp
    /// path, so concurrently-running tests never share state.
    private static func makeScratchEnvironment() throws -> (root: URL, cacheURL: URL) {
        // Resolve symlinks up front: FileManager.temporaryDirectory is under
        // a symlinked prefix on macOS (/var -> /private/var), and
        // FileManager's directory enumerator (which JSONLIndexer uses to
        // walk files) returns fully-resolved paths. Without resolving here,
        // a path built by hand (root.appendingPathComponent(...)) would
        // never string-match the path the indexer's cache keys entries
        // under, breaking every cache-identity assertion below.
        let base = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("TrackyTests-\(UUID().uuidString)", isDirectory: true)
        let root = base.appendingPathComponent("transcripts", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cacheURL = base.appendingPathComponent("index.json")
        return (root, cacheURL)
    }

    // MARK: - Basic aggregation from the fixture

    @Test("indexAll aggregates tokens/tools/sessions and skips malformed + unknown lines")
    func indexAllAggregatesValidSession() async throws {
        let (root, cacheURL) = try Self.makeScratchEnvironment()
        let content = try Self.loadFixture("valid_session.jsonl")
        let fileURL = root.appendingPathComponent("valid_session.jsonl")
        try content.write(to: fileURL, atomically: true, encoding: .utf8)

        let indexer = JSONLIndexer(rootDirectory: root, cache: IndexCache(cacheURL: cacheURL))
        let aggregate = try await indexer.indexAll()

        #expect(aggregate.sessionCount == 1)
        #expect(aggregate.toolCallCount == 1)
        #expect(aggregate.activeSeconds == 300) // 5-minute gap between the two "user" timestamps

        let tokens = aggregate.modelBreakdown["claude-sonnet-5"]
        #expect(tokens?.input == 100)
        #expect(tokens?.output == 50)
        #expect(tokens?.cacheCreation == 10)
        #expect(tokens?.cacheRead == 5)
        #expect(tokens?.thinking == 7)
        #expect(aggregate.tokens.total == 172)
    }

    @Test("directoryExists reflects whether the root path is present")
    func directoryExistsReflectsRoot() async throws {
        let (root, cacheURL) = try Self.makeScratchEnvironment()
        let indexer = JSONLIndexer(rootDirectory: root, cache: IndexCache(cacheURL: cacheURL))
        #expect(await indexer.directoryExists())

        let missingRoot = root.appendingPathComponent("does-not-exist", isDirectory: true)
        let missingIndexer = JSONLIndexer(rootDirectory: missingRoot, cache: IndexCache(cacheURL: cacheURL.appendingPathExtension("2")))
        #expect(await !missingIndexer.directoryExists())
        let emptyAggregate = try await missingIndexer.indexAll()
        #expect(emptyAggregate.tokens.total == 0)
    }

    // MARK: - Truncated final line

    @Test("a truncated final line is not counted until it is completed by a newline")
    func truncatedFinalLineIsSkippedThenPickedUpLater() async throws {
        let (root, cacheURL) = try Self.makeScratchEnvironment()
        let fileURL = root.appendingPathComponent("truncated.jsonl")

        let completeLine = #"{"type":"assistant","sessionId":"s-a","message":{"model":"model-a","usage":{"input_tokens":11,"output_tokens":2}}}"#
        let partialLine = #"{"type":"assistant","sessionId":"s-b","message":{"model":"model-b","usage":{"input_tokens":99,"output_tokens":9}"#

        // First pass: one complete line, plus a second line with NO trailing
        // newline (still being written, as if the process appending it
        // hasn't flushed the final newline yet).
        try (completeLine + "\n" + partialLine).write(to: fileURL, atomically: true, encoding: .utf8)

        let cache = IndexCache(cacheURL: cacheURL)
        let indexer = JSONLIndexer(rootDirectory: root, cache: cache)
        let firstPass = try await indexer.indexAll()

        #expect(firstPass.modelBreakdown["model-a"]?.input == 11)
        #expect(firstPass.modelBreakdown["model-b"] == nil) // truncated line not yet counted
        #expect(firstPass.tokens.input == 11)

        // Complete the second line and touch mtime forward so the indexer
        // notices the file has grown.
        // partialLine above is missing its closing "message" and outer-object
        // braces (its "usage" object is already closed) — complete both here.
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        handle.write(Data("}}\n".utf8))
        try handle.close()
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(2)],
            ofItemAtPath: fileURL.path
        )

        let secondPass = try await indexer.indexAll()
        #expect(secondPass.modelBreakdown["model-a"]?.input == 11)
        #expect(secondPass.modelBreakdown["model-b"]?.input == 99)
        #expect(secondPass.tokens.input == 110)
    }

    // MARK: - Malformed / unknown lines never crash a fresh index

    @Test("a file that is entirely malformed or unknown produces an empty, non-fatal aggregate")
    func entirelyGarbageFileIsHarmless() async throws {
        let (root, cacheURL) = try Self.makeScratchEnvironment()
        let fileURL = root.appendingPathComponent("garbage.jsonl")
        let garbage = "not json\n{\"type\":\"future-record-type\",\"foo\":\"bar\"}\n{ this is broken json\n"
        try garbage.write(to: fileURL, atomically: true, encoding: .utf8)

        let indexer = JSONLIndexer(rootDirectory: root, cache: IndexCache(cacheURL: cacheURL))
        let aggregate = try await indexer.indexAll()

        #expect(aggregate.tokens.total == 0)
        #expect(aggregate.sessionCount == 0)
        #expect(aggregate.toolCallCount == 0)
    }
}
