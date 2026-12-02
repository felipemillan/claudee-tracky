// HistoryStore.swift
// Persists HistorySnapshot values over time so the UI can chart usage trends.
// Conforms to Core's HistoryRecording protocol (see AppEnvironment.swift).
// Storage: a single JSON array under Application Support, capped at 500
// entries (matching the Rust `history.json` contract — oldest evicted first).

import Foundation

// MARK: - HistoryStore

/// Actor-isolated store recording `HistorySnapshot`s to
/// `~/Library/Application Support/Tracky/history.json`.
///
/// Thread-safety: as an `actor`, every mutation is serialized automatically,
/// which satisfies `HistoryRecording`'s `Sendable` requirement without any
/// additional locking.
public actor HistoryStore: HistoryRecording {

    /// Maximum number of snapshots retained. Matches the Rust/TS
    /// `history.json` cap exactly so exported CSVs and chart ranges stay in
    /// parity across the Tauri and native apps.
    public static let capacity = 500

    /// Default on-disk location: `~/Library/Application Support/Tracky/history.json`.
    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Tracky", isDirectory: true).appendingPathComponent("history.json")
    }

    private let fileURL: URL
    private var snapshots: [HistorySnapshot] = []
    private var loaded = false

    /// - Parameter fileURL: Where to persist history. Defaults to the
    ///   standard Application Support location; overridable for tests.
    public init(fileURL: URL = HistoryStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    // MARK: - Loading

    /// Loads the on-disk history into memory, once. Corrupt or missing files
    /// are tolerated — they simply yield an empty history rather than
    /// throwing, mirroring the Rust `HistoryEntry.loadAll` contract.
    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([HistorySnapshot].self, from: data) {
            snapshots = decoded
        }
        // A decode failure (corrupt file) silently leaves `snapshots` empty —
        // never throws, never crashes the app over a bad history.json.
    }

    // MARK: - HistoryRecording

    /// Appends `snapshot`, evicting the oldest entry once the store exceeds
    /// `capacity`, then persists to disk.
    public func record(_ snapshot: HistorySnapshot) async {
        ensureLoaded()
        snapshots.append(snapshot)
        if snapshots.count > Self.capacity {
            snapshots.removeFirst(snapshots.count - Self.capacity)
        }
        save()
    }

    /// Returns up to `limit` most recent snapshots, oldest-first (suitable
    /// for direct use as chart data without an extra sort/reverse step).
    public func recentSnapshots(limit: Int) async -> [HistorySnapshot] {
        ensureLoaded()
        guard limit > 0, limit < snapshots.count else { return snapshots }
        return Array(snapshots.suffix(limit))
    }

    // MARK: - Persistence

    /// Atomically writes the current in-memory history to disk. Best-effort:
    /// a failed write is swallowed (matching the Rust `saveAll` behavior of
    /// propagating failures only to the caller, none of which we have here
    /// beyond `record`) rather than crashing the app over a full disk or a
    /// sandbox denial.
    private func save() {
        let dir = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(snapshots)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Best-effort persistence only — see doc comment above.
        }
    }
}
