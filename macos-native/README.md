# Tracky (native macOS app)

A menu bar app that tracks local usage/quota across AI coding tools — Claude
Code, Antigravity, and Codex — and shows it in a dynamic-island-style popup
toggled with a global hotkey. This is a from-scratch Swift/AppKit/SwiftUI
rewrite living alongside the existing Tauri app (`../src`, `../src-tauri`);
the two are independent and this rewrite does not touch the Tauri codebase.

Zero external dependencies: Foundation, SwiftUI, AppKit, system SQLite3,
Security, UserNotifications, and Carbon (`RegisterEventHotKey`) only.
Deployment target is macOS 26 — no availability fallbacks.

## Build

```sh
just build   # swift build -c release
just run     # swift run — runs the executable directly, no .app bundle
```

## Bundle and run

```sh
just bundle  # builds, then assembles .build/release/Tracky.app and ad-hoc codesigns it
open .build/release/Tracky.app
```

`just bundle` copies the release binary and `Resources/Info.plist` into a
proper `.app` structure, then runs
`codesign --force --deep --sign - --entitlements Resources/Tracky.entitlements`
against the bundle. `LSUIElement` is set in `Info.plist`, so the app runs as
a menu-bar-only accessory process and never shows a Dock icon or app switcher
entry.

Verified (2026-09-12, see `STATUS.md` for full evidence): the bundled app
builds clean, all 48 tests pass, launches detached, stays alive with no
crash for 20+ seconds, `LSUIElement` is set (no Dock icon / app switcher
entry), produces no exceptions or Swift runtime warnings in the log, writes
both `index.json` and `history.json` under
`~/Library/Application Support/Tracky/`, fetches a real Claude quota
percentage from `api.anthropic.com/api/oauth/usage` using the Keychain
`Claude Code-credentials` item, and terminates cleanly on `kill` with no
orphan process and no crash report.

## Hotkey

**⌥⌘U** (Option-Command-U) toggles the island popup. Registered via Carbon's
`RegisterEventHotKey` (`Sources/Tracky/Island/HotKey.swift`), which works
system-wide without an Accessibility permission prompt — unlike an
`NSEvent` global monitor.

## Data sources

| Source | Status | Notes |
|---|---|---|
| **Claude Code** | Live | Parses `~/.claude/projects/**/*.jsonl` transcripts (`Sources/Tracky/Sources/ClaudeCode/`). Tokens, session count, tool calls, active time, per-model breakdown, incrementally cached via `JSONLIndexer`/`IndexCache`. |
| **Antigravity** | Live | Session/step counts read from the local conversations SQLite DB; quota windows fetched over RPC from the Antigravity language server (spawned locally if not already running). Falls back to session-only data with an error string if the quota RPC fails (e.g. missing OAuth creds). |
| **Codex CLI** | Stubbed / unverified | `~/.codex/sessions/**/rollout-*.jsonl` parsing is implemented, but `~/.codex` does not exist on the dev machine this was written on, so the on-disk layout is **unverified against a real Codex install**. `isAvailable()` checks for the directory and reports `.notInstalled` rather than fabricating data when it's absent — see the note at the top of `CodexSource.swift`. |

## Known gaps

- **Codex layout unverified** — needs testing against a machine with a real
  `~/.codex` directory; the parser may need adjusting once real session
  files are seen.
- **Visual appearance not human-verified** — this environment has no screen
  access, in this or the prior verification session. The menu bar item and
  the island popup compile and the process runs without crashing, but
  nobody has actually looked at them. A human needs to eyeball: menu bar
  rendering in all display modes, the island morph animation and detail
  navigation, the Settings window, the usage chart, and an actual
  notification firing.
- **Settings UserDefaults key is not written on a bare launch.** By design
  of `SettingsStore.init` (property-observer semantics), `persist()` only
  runs on the first actual settings *mutation*, not on cold-start load with
  defaults untouched — confirmed on 2026-09-12, see `STATUS.md`.
- **Claude quota refresh gets rate-limited (HTTP 429) on rapid repeated
  calls** — the first call after a fresh launch got a real 200 with a real
  percentage; calls seconds later in the same session were 429'd. Worth
  revisiting the refresh cadence against Anthropic's actual rate limit.
- **Keychain-backed credential storage** (`Sources/Tracky/Core/KeychainStore.swift`)
  has previously shown re-prompting issues across ad-hoc-signed rebuilds
  (ad-hoc signatures aren't stable across builds, so the Keychain treats each
  rebuilt binary as a new app). Expect a Keychain access prompt after each
  fresh `just bundle`.
- No app icon, no Developer ID signing / notarization (ad-hoc signed only —
  Gatekeeper will block it on another machine), and no auto-update
  mechanism (no Sparkle — out of scope per the zero-dependency constraint).
  No per-model USD pricing — no verifiable rate source was available, so it
  was omitted rather than guessed.
