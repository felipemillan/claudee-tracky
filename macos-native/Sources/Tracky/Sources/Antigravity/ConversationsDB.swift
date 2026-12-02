// ConversationsDB.swift
// Read-only access to Antigravity's per-conversation SQLite databases at
// ~/.gemini/antigravity-cli/conversations/*.db. Opens each database with the
// SQLite3 C API using an immutable, read-only URI so the IDE's own WAL is
// never touched. Only scalar columns are read — protobuf blob columns
// (metadata, step_payload, etc.) are never decoded, only counted.

import Foundation
import SQLite3

// MARK: - Models

/// Per-conversation summary extracted from one `.db` file's scalar columns.
struct AntigravityConversationMetrics: Sendable {
    let trajectoryId: String
    let sessionId: String
    let stepCount: Int
}

enum ConversationsDBError: Error, Sendable {
    case databaseOpenFailed(String)
    case queryPrepareFailed(String)
}

// MARK: - ConversationsDB

/// Reads every conversation database under the Antigravity CLI's
/// conversations directory. Isolated as an actor since SQLite3 handles are
/// not safe to share across concurrent callers.
actor ConversationsDB {

    private var conversationsDirectory: String {
        NSHomeDirectory() + "/.gemini/antigravity-cli/conversations"
    }

    /// True if the conversations directory exists at all (cheap presence check).
    func isAvailable() -> Bool {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: conversationsDirectory, isDirectory: &isDir)
        return exists && isDir.boolValue
    }

    /// Reads scalar session metrics from every `.db` file in the conversations
    /// directory. A single malformed database is skipped rather than failing
    /// the whole read.
    func readAllConversations() -> [AntigravityConversationMetrics] {
        guard isAvailable() else { return [] }

        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: conversationsDirectory) else {
            return []
        }

        var results: [AntigravityConversationMetrics] = []
        for entry in entries where entry.hasSuffix(".db") {
            let fullPath = conversationsDirectory + "/" + entry
            if let metrics = try? readConversation(atPath: fullPath) {
                results.append(contentsOf: metrics)
            }
        }
        return results
    }

    /// Opens one conversation database read-only/immutable and extracts
    /// trajectory metadata + step counts. Never decodes blob columns.
    private func readConversation(atPath path: String) throws -> [AntigravityConversationMetrics] {
        let db = try openReadOnlyDatabase(at: path)
        defer { sqlite3_close(db) }

        let sql = """
            SELECT
                t.trajectory_id,
                t.cascade_id,
                (SELECT COUNT(*) FROM steps) AS step_count
            FROM trajectory_meta t
            """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(db))
            throw ConversationsDBError.queryPrepareFailed(message)
        }
        defer { sqlite3_finalize(statement) }

        var results: [AntigravityConversationMetrics] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let trajectoryId = columnText(statement, 0) ?? ""
            let sessionId = columnText(statement, 1) ?? ""
            let stepCount = Int(sqlite3_column_int(statement, 2))

            results.append(AntigravityConversationMetrics(
                trajectoryId: trajectoryId,
                sessionId: sessionId,
                stepCount: stepCount
            ))
        }
        return results
    }

    private func columnText(_ statement: OpaquePointer?, _ index: Int32) -> String? {
        guard let cString = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: cString)
    }

    /// Opens `path` read-only via the immutable URI form so the IDE's WAL
    /// files are never checkpointed or written to by this process.
    private func openReadOnlyDatabase(at path: String) throws -> OpaquePointer {
        var db: OpaquePointer?

        // Percent-encode the path for use inside a file: URI.
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        let uri = "file:\(encodedPath)?mode=ro&immutable=1"

        let openResult = sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)

        guard openResult == SQLITE_OK, let database = db else {
            let message = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown SQLite error"
            if let db { sqlite3_close(db) }
            throw ConversationsDBError.databaseOpenFailed(message)
        }

        return database
    }
}
