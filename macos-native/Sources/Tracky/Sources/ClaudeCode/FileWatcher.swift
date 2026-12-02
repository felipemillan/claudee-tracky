// FileWatcher.swift
// Watches ~/.claude/projects for changes and triggers an incremental
// JSONLIndexer pass once a burst of writes has settled.
//
// Choice: FSEvents (FSEventStreamCreate) over DispatchSource(onDirectory:).
// ~/.claude/projects holds one subdirectory per Claude Code project, and new
// project subdirectories appear over time as new projects are opened.
// FSEvents watches an entire directory tree recursively from a single
// stream/file descriptor, including subdirectories created after the watch
// starts. DispatchSource's file-descriptor-based directory monitoring is
// NOT recursive — it only reports changes to the one directory whose fd it
// holds, never a write to a file one or two levels below it — so covering
// this tree with DispatchSource would mean opening (and continually
// re-opening, as project directories are created and removed) one file
// descriptor per project subdirectory. For a tree that already holds
// thousands of files across many project folders, that is both more
// fragile (a missed subdirectory is silently un-watched) and far heavier
// than a single FSEventStream. FSEvents is the correct tool here.
//
// Debounce: a live Claude Code session appends a line to its transcript
// roughly once per turn, which would mean a full reindex per line if we
// reacted to every raw FSEvents callback. Instead, every callback restarts
// an idle timer; the actual `onSettledChange` handler only fires once
// `debounceInterval` seconds have passed with no further events. That
// handler is expected to trigger an *incremental* index pass (JSONLIndexer
// resumes from each file's cached byte offset), never a full rescan.

import Foundation
import CoreServices

@MainActor
public final class FileWatcher {
    public typealias ChangeHandler = @Sendable () -> Void

    private let directory: URL
    private let debounceInterval: TimeInterval
    private let onSettledChange: ChangeHandler

    // nonisolated(unsafe): read/written only from @MainActor-isolated methods
    // (start/stop/isRunning) during normal operation, plus once more from
    // deinit — which cannot be @MainActor-isolated — to guarantee the
    // stream is torn down even if an owner forgets to call `stop()`. deinit
    // runs at most once and races nothing else touching this instance.
    private nonisolated(unsafe) var stream: FSEventStreamRef?
    private var debounceTask: Task<Void, Never>?

    /// - Parameters:
    ///   - directory: Root to watch. Defaults to `~/.claude/projects`
    ///     (`JSONLIndexer.defaultRoot`) so callers don't have to repeat it.
    ///   - debounceInterval: Seconds of quiet required after the last
    ///     filesystem event before `onSettledChange` fires. 2s by default —
    ///     long enough to collapse a burst of appended lines from an active
    ///     session into a single trigger, short enough that the UI still
    ///     feels responsive to a session that just ended.
    ///   - onSettledChange: Invoked on the main actor once changes have
    ///     settled. Expected to kick off an incremental `JSONLIndexer.indexAll`
    ///     pass (e.g. via `ClaudeCodeSource`/`UsageStore.refreshProvider`);
    ///     this type only detects *that* something changed, never re-reads
    ///     any file itself.
    public init(
        directory: URL = JSONLIndexer.defaultRoot,
        debounceInterval: TimeInterval = 2.0,
        onSettledChange: @escaping ChangeHandler
    ) {
        self.directory = directory
        self.debounceInterval = debounceInterval
        self.onSettledChange = onSettledChange
    }

    /// True while an FSEventStream is created and running.
    public var isRunning: Bool { stream != nil }

    /// Starts watching. No-op if already running. No-op (returns without
    /// starting) if `directory` does not exist yet — e.g. Claude Code has
    /// never been run on this machine — in which case call `start()` again
    /// later (a subsequent call costs nothing if the directory still isn't
    /// there, and picks the watch up once it is).
    public func start() {
        guard stream == nil else { return }
        guard FileManager.default.fileExists(atPath: directory.path) else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let pathsToWatch = [directory.path] as CFArray

        guard let newStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            fileWatcherFSEventsCallback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            2.0, // OS-level latency: FSEvents itself coalesces bursts within this window
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(newStream, DispatchQueue.main)
        FSEventStreamStart(newStream)
        stream = newStream
    }

    /// Stops the stream, invalidates it, and releases it. Safe to call
    /// multiple times (a second call, or a call when never started, is a
    /// no-op) and safe to call before deinit.
    public func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit {
        // deinit cannot hop to the main actor, but tearing down an
        // FSEventStream is a handful of plain C calls against a Core
        // Foundation handle (no actor-isolated Swift state involved), so
        // doing it directly here — mirroring stop() — is safe and prevents
        // a leaked stream if an owner is deallocated without calling stop().
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    /// Called for every batch of events FSEvents delivers (already on the
    /// main queue, since the stream is bound to `DispatchQueue.main`).
    /// Restarts the debounce timer so a burst of events collapses into a
    /// single `onSettledChange` call once things go quiet.
    fileprivate func handleRawEvent() {
        debounceTask?.cancel()
        let interval = max(debounceInterval, 0)
        let handler = onSettledChange
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.debounceTask = nil
            handler()
        }
    }
}

/// C callback trampoline for `FSEventStreamCreate`. `clientCallBackInfo` is
/// the unretained `FileWatcher` pointer set up in `start()`. We only care
/// that *something* changed under the watched tree — not which paths or
/// what kind of change — so `eventPaths`/`eventFlags`/`eventIds` are unused.
private func fileWatcherFSEventsCallback(
    streamRef: ConstFSEventStreamRef,
    clientCallBackInfo: UnsafeMutableRawPointer?,
    numEvents: Int,
    eventPaths: UnsafeMutableRawPointer,
    eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    eventIds: UnsafePointer<FSEventStreamEventId>
) {
    guard let info = clientCallBackInfo else { return }
    let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
    // The stream is bound to DispatchQueue.main, so this already runs on
    // the main queue; hop through a Task to satisfy the compiler that we're
    // calling FileWatcher's @MainActor-isolated method correctly rather than
    // assuming the C callback context itself is actor-isolated.
    Task { @MainActor in
        watcher.handleRawEvent()
    }
}
