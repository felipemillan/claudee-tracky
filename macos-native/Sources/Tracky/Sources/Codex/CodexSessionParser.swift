// CodexSessionParser.swift
//
// UNVERIFIED FORMAT NOTICE — read this before trusting anything below.
// ----------------------------------------------------------------------
// Codex CLI 0.153.4 IS installed on this machine (`codex` on PATH at
// ~/.local/bin/codex, confirmed via `codex --version` / `codex doctor`).
// However:
//   - It has never been logged in (`codex doctor` reports "no Codex
//     credentials were found") and has 0 recorded threads.
//   - There is NO `~/.codex/sessions` directory on this machine, and a
//     filesystem-wide search (`find / -iname 'rollout-*.jsonl'`, plus a
//     targeted search of ~/Library) found zero rollout-*.jsonl files
//     anywhere. `~/.codex/config.toml` also does not exist (default config).
//   - What DOES exist under ~/.codex on this version is a set of SQLite
//     databases (state_5.sqlite, logs_2.sqlite, queue_1.sqlite,
//     goals_1.sqlite, memories_1.sqlite) belonging to a "shared local
//     app-server daemon" (see `codex agents`, `codex app-server` in
//     `codex --help`). state_5.sqlite has a `threads` table with columns
//     including `rollout_path TEXT`, `tokens_used INTEGER`, `model TEXT`,
//     `created_at_ms` / `updated_at_ms`, plus `rollout_migration_state` /
//     `rollout_migration_skipped_rollouts` tables and a `migrate-rollouts`
//     CLI subcommand. This confirms rollout JSONL files still exist as the
//     underlying per-thread transcript format (each thread row points at one
//     via `rollout_path`) and that this SQLite layer is a newer index/cache
//     on top of them, not a replacement data source — but since `threads`
//     has 0 rows here, no real `rollout_path` value, and no real rollout
//     file, was ever observed. The classic documented layout
//     (~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl) is therefore still the
//     best-available assumption for THIS parser's job (reading the JSONL
//     transcript directly), but it is unverified against real content.
//
// Given that, this parser assumes, unverified:
//   - Sessions live at ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl (a
//     `rollout_path` column existing in the newer SQLite index is
//     consistent with this, but the exact path pattern was not observed).
//   - Each line is a standalone JSON object ("record").
//   - Records have a "type" (or "record_type") field distinguishing at least
//     a session-meta record (session id, timestamp, cwd) from event records
//     (message/turn/tool-call entries).
//   - Token usage, if present at all, shows up as an object with fields like
//     input_tokens / output_tokens / cached_input_tokens / reasoning_tokens
//     either at the top level of a record or nested under "usage".
//   - Timestamps are ISO-8601 strings.
// None of this is confirmed against real rollout file content. Every decode
// step below is deliberately lenient: a record that doesn't match is
// skipped, not treated as an error.
//
// TO CORRECT THIS WHEN A REAL INSTALL/SESSION IS AVAILABLE:
//   1. `codex login` then run a real session, OR find a machine with actual
//      Codex usage history.
//   2. Check `~/.codex/sessions` first for JSONL as assumed here.
//   3. If it's absent, query `~/.codex/state_5.sqlite` (`SELECT rollout_path,
//      tokens_used, model, created_at_ms FROM threads`) to find where actual
//      rollout files live now, and read a real one to confirm/replace every
//      assumption above (and consider reading `tokens_used` directly from
//      SQLite instead of re-deriving totals from JSONL, if that number is
//      more authoritative).
//   4. Update the fixtures under Tests/TrackyTests/Fixtures/codex/ to match
//      real shapes and delete this notice once verified.
//
// This file performs NO SQLite access by design — CodexSource.isAvailable()
// gates purely on ~/.codex/sessions existing, and if that directory is
// absent (as it is here) the provider reports .notInstalled rather than
// reading anything else, so no fabricated data is ever shown.

import Foundation

/// One parsed Codex session, derived leniently from a rollout-*.jsonl file.
/// Every field is best-effort; missing data just means zero/empty, never a
/// crash or thrown error.
struct CodexSession: Sendable {
    var sessionId: String
    var startedAt: Date?
    var updatedAt: Date?
    var model: String?
    var tokens: TokenCounts
    var toolCallCount: Int
    var eventCount: Int
}

/// Parses Codex CLI rollout JSONL files into `CodexSession` values.
///
/// Fully lenient by design: unexpected JSON shapes, missing fields, or
/// malformed lines are skipped rather than surfaced as errors. The only
/// thrown error is a file-read failure for a path that was supposed to
/// exist (e.g. permission denied) — a missing directory should be handled
/// by the caller (`CodexSource`) via `isAvailable()` before parsing is ever
/// attempted.
struct CodexSessionParser: Sendable {

    /// Parses a single rollout JSONL file into one `CodexSession`, or nil if
    /// the file contains no recognizable session data at all.
    func parseSession(at fileURL: URL) -> CodexSession? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        guard let text = String(data: data, encoding: .utf8) else { return nil }

        var sessionId: String?
        var startedAt: Date?
        var updatedAt: Date?
        var model: String?
        var tokens = TokenCounts.zero
        var toolCallCount = 0
        var eventCount = 0

        text.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            guard let lineData = trimmed.data(using: .utf8) else { return }
            guard let obj = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                return
            }

            eventCount += 1

            // Session/thread id: accept several plausible key spellings.
            if sessionId == nil {
                sessionId = Self.firstString(in: obj, keys: ["session_id", "id", "thread_id", "conversation_id"])
            }

            // Model name, wherever it shows up.
            if model == nil {
                model = Self.firstString(in: obj, keys: ["model", "model_name"])
            }

            // Timestamp bookkeeping — track earliest as start, latest as update.
            if let ts = Self.firstDate(in: obj, keys: ["timestamp", "ts", "created_at", "time"]) {
                if startedAt == nil || ts < startedAt! { startedAt = ts }
                if updatedAt == nil || ts > updatedAt! { updatedAt = ts }
            }

            // Token usage, possibly nested under "usage".
            let usageContainer = (obj["usage"] as? [String: Any]) ?? obj
            tokens += Self.tokenCounts(from: usageContainer)

            // Tool call detection: a "type" field mentioning a tool/function call.
            if let type = Self.firstString(in: obj, keys: ["type", "record_type"]),
               type.localizedCaseInsensitiveContains("tool") || type.localizedCaseInsensitiveContains("function_call") {
                toolCallCount += 1
            }
        }

        guard let resolvedId = sessionId ?? Self.sessionId(fromFileName: fileURL) else {
            // No usable identity at all — treat the file as unparseable.
            guard eventCount > 0 else { return nil }
            return CodexSession(
                sessionId: fileURL.deletingPathExtension().lastPathComponent,
                startedAt: startedAt,
                updatedAt: updatedAt,
                model: model,
                tokens: tokens,
                toolCallCount: toolCallCount,
                eventCount: eventCount
            )
        }

        return CodexSession(
            sessionId: resolvedId,
            startedAt: startedAt,
            updatedAt: updatedAt,
            model: model,
            tokens: tokens,
            toolCallCount: toolCallCount,
            eventCount: eventCount
        )
    }

    /// Parses every rollout-*.jsonl file found (recursively) under `sessionsRoot`.
    /// Returns an empty array if the directory doesn't exist or contains nothing
    /// parseable — never throws.
    func parseAllSessions(sessionsRoot: URL) -> [CodexSession] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: sessionsRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var sessions: [CodexSession] = []
        for case let url as URL in enumerator {
            guard url.lastPathComponent.hasPrefix("rollout-"),
                  url.pathExtension.lowercased() == "jsonl" else { continue }
            if let session = parseSession(at: url) {
                sessions.append(session)
            }
        }
        return sessions
    }

    // MARK: - Lenient extraction helpers

    private static func firstString(in obj: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = obj[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func firstDate(in obj: [String: Any], keys: [String]) -> Date? {
        let iso = ISO8601DateFormatter()
        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        for key in keys {
            guard let raw = obj[key] else { continue }
            if let s = raw as? String {
                if let d = isoFractional.date(from: s) { return d }
                if let d = iso.date(from: s) { return d }
            } else if let ms = raw as? Double {
                // Ambiguous unit; treat very large numbers as milliseconds.
                return Date(timeIntervalSince1970: ms > 10_000_000_000 ? ms / 1000 : ms)
            } else if let ms = raw as? Int {
                let d = Double(ms)
                return Date(timeIntervalSince1970: d > 10_000_000_000 ? d / 1000 : d)
            }
        }
        return nil
    }

    private static func intValue(_ obj: [String: Any], _ keys: [String]) -> Int {
        for key in keys {
            if let n = obj[key] as? Int { return n }
            if let n = obj[key] as? Double { return Int(n) }
        }
        return 0
    }

    private static func tokenCounts(from obj: [String: Any]) -> TokenCounts {
        TokenCounts(
            input: intValue(obj, ["input_tokens", "prompt_tokens"]),
            output: intValue(obj, ["output_tokens", "completion_tokens"]),
            cacheCreation: intValue(obj, ["cache_creation_input_tokens", "cached_write_tokens"]),
            cacheRead: intValue(obj, ["cached_input_tokens", "cache_read_input_tokens", "cached_tokens"]),
            thinking: intValue(obj, ["reasoning_tokens", "thinking_tokens"])
        )
    }

    private static func sessionId(fromFileName url: URL) -> String? {
        let name = url.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("rollout-") else { return nil }
        return String(name.dropFirst("rollout-".count))
    }
}
