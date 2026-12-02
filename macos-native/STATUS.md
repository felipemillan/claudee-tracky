# STATUS — verification run 2026-09-12

Verified on this machine: Xcode 26.6, Swift 6.3, macOS 26.6, Apple Silicon.
Everything below is evidence-based — the command run or the file/log seen —
not a description of intent.

## Build / test

- [x] **Release build compiles clean.** `swift build -c release` → `Build complete! (21.23s)`, zero errors.
      (One pre-existing warning: 6 test-fixture files under `Tests/TrackyTests/Fixtures/` are unhandled resources — cosmetic, does not affect the app target.)
- [x] **`just bundle` produces a signed `.app`.** Ran end-to-end: build → copy binary + `Info.plist` → `codesign --force --deep --sign - --entitlements Resources/Tracky.entitlements` → `Bundled: .build/release/Tracky.app`.
- [x] **Full test suite green.** `swift test` → `Test run with 48 tests in 6 suites passed after 0.026 seconds.`

## Launch / process behavior

- [x] **Process launches and stays alive.** Launched detached (`nohup .../Tracky.app/Contents/MacOS/Tracky &`); `pgrep -fl Tracky` showed the PID immediately and again after a 20s wait (confirmed via a background poll, not a blind sleep).
- [x] **No Dock icon / app switcher entry.** `Info.plist` has `LSUIElement => true` (checked with `plutil -p`). Not eyeballed on screen (no screen access this session) — see "Needs human eyes" below for what that claim does *not* cover.
- [x] **No exceptions or Swift runtime warnings in the log.** `log show --predicate 'process == "Tracky"'` across the full run window shows only benign system noise (`SkyLight`, `FrontBoard`, `CFNetwork` connection bookkeeping) plus two `com.apple.appintents:Connection` errors about `com.apple.linkd.autoShortcut` being unavailable — a standard sandbox/App-Intents registration message every unsigned/non-notarized macOS app on this machine prints, not a Tracky fault. No `fault`, `crash`, `fatal`, `precondition`, or `trap` lines. Captured stdout/stderr (redirected to a log file) was empty — no printed exceptions either.
- [x] **Both persisted JSON files appear.** After clearing `~/Library/Application Support/Tracky/` and relaunching fresh:
  - `index.json` (1,242,619 bytes) — the `JSONLIndexer`/`IndexCache` output over `~/.claude/projects/**/*.jsonl`.
  - `history.json` — 3 entries accumulated over the run, e.g. `{"timestamp":"2026-09-12T07:35:46Z","total_tokens":18912237959,"used_percent_by_provider":["claudeCode",25,"antigravity",0,"codex",0]}`. Its presence with real, growing entries proves the periodic-refresh → `HistoryStore` write path actually fired more than once, not just at cold start.
- [x] **No crash report.** `~/Library/Logs/DiagnosticReports/` has no Tracky entry before, during, or after the run.
- [x] **Terminated cleanly, no orphan.** `kill <pid>`; `pgrep -fl Tracky` immediately empty afterward. Re-checked at the end of the session — still empty.

## Quota wiring — real number confirmed

- [x] **A live, Keychain-authenticated Claude quota percentage was fetched on this machine.** `security dump-keychain` confirms a real `Claude Code-credentials` item exists for the `admin` account. `log show` shows the app's `AnthropicQuotaClient` making `GET` calls to `api.anthropic.com/api/oauth/usage` (via `CFNetwork`); the **first** call at `10:35:46` (local) got **HTTP 200**, and `history.json`'s first entry, timestamped the same second, records `claudeCode: 25` — a real percentage read from Anthropic's server for this account, not a fabricated number.
- Partial/noted, not a fix made in this run: **every subsequent quota call in the same short window returned HTTP 429** (rate-limited) — visible directly in the log (`received response, status 429`). The two later `history.json` entries show `claudeCode: 0`, which reads as the quota client's error/fallback path after being rate-limited, not a second confirmed real reading. This is worth a look at the refresh cadence (it appears to poll faster than Anthropic's usage endpoint tolerates), but diagnosing/fixing the interval was outside this verification pass.

## UserDefaults settings key

- [ ] **Not present after a bare launch — and that is expected behavior, not a failure to fix here.** `defaults read com.fmillan.tracky` → "does not exist"; no `~/Library/Preferences/com.fmillan.tracky.plist` was created. Traced to `SettingsStore.init` (`Sources/Tracky/Core/Settings.swift:137`): it assigns `self.settings = Self.load(from: defaults)` inside `init`, and Swift does not run a stored property's `didSet` (where `persist()` lives) for assignments made during a type's own initializer. So the key is only written on the **first actual settings mutation** after launch, never on cold start with defaults untouched. Confirmed by reading the code, not by exercising the UI (no screen access). If the workflow's intent was "a key must exist after every launch," that would need an explicit `persist()` call added in `AppDelegate` or `SettingsStore.init` — not made in this run since it wasn't asked for and touches app behavior beyond verification.

## Needs a human to eyeball (no screen access this session — nothing below was seen, only inferred from code/process state)

- Menu bar rendering in all three display modes (icon-only / label / combined) — `MenuBarLabel.swift` compiles and the app runs, but no one has looked at the actual bitmap.
- The island popup's morph animation and its detail navigation (`IslandPanel.swift`, `IslandView.swift`, `ProviderDetailView.swift`).
- The Settings window (`SettingsWindowController.swift`, `SettingsView.swift`) — never opened on screen.
- The Swift Charts usage chart (`HistoryChartView.swift`) — never rendered/inspected visually; only its JSON round-trip is unit-tested.
- An actual notification firing from `ThresholdNotifier` — the dedupe/threshold logic is unit-tested, but no real `UNUserNotificationCenter` banner was observed appearing on screen in this session.
- Hotkey (⌥⌘U) responsiveness — `RegisterEventHotKey` wiring compiles; nobody pressed the key.

## Deliberately not built (per hard constraints, not oversights)

- **Per-model USD pricing.** No verifiable, current per-model Anthropic/OpenAI/Google USD rate source was available to hardcode without risking invented numbers — omitted rather than guessed, per the "never invent factual data" constraint. `history.json`/`index.json` carry token counts and percentages only, never a dollar figure.
- **App icon.** No icon asset exists or was generated; `Info.plist` has no `CFBundleIconFile`.
- **Developer ID signing + notarization.** The app is ad-hoc signed only (`codesign --sign -`) — fine for local testing, but Gatekeeper will block distribution to another machine. No Developer ID certificate or notarization step is wired into `just bundle`.
- **Sparkle auto-update.** Explicitly out of scope — Sparkle is a third-party SwiftPM dependency and the project is constrained to zero external dependencies.
