# Codex fixtures — hand-authored, unverified against a real install

These files exist because Codex CLI produced no real, inspectable rollout
JSONL anywhere on the machine they were written on (see the notice at the
top of `Sources/Tracky/Sources/Codex/CodexSessionParser.swift` for exactly
what was checked). They are a best-effort approximation of the documented
`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` layout, laid out under
`sessions/` here to mirror that structure so a test can point
`CodexSource(codexHome:)` / `CodexSessionParser.parseAllSessions(sessionsRoot:)`
at `Fixtures/codex/sessions` directly.

- `sessions/2026/09/12/rollout-2026-09-12T09-00-00-abc123.jsonl` — a
  "well-formed" session: session-meta record, turn/tool-call events, two
  `agent_message` records carrying a nested `usage` object (ISO-8601
  timestamps).
- `sessions/2026/09/11/rollout-2026-09-11T22-15-00-def456.jsonl` — an
  adversarial file: a non-JSON line, an unrecognized JSON shape, a blank
  line, epoch-seconds and epoch-millis-style numeric timestamps, a
  non-numeric token field, and flat (non-`usage`-nested) `record_type`
  records using alternate key spellings (`prompt_tokens`/`completion_tokens`,
  `thread_id`, `record_type`). Exercises every lenient fallback path.
- `sessions/2026/09/11/rollout-empty-000000.jsonl` — a zero-byte file; must
  parse to no session (or an empty one), never a crash.
- `sessions/2026/09/12/notes.txt` — deliberately does NOT match the
  `rollout-*.jsonl` name pattern; must be skipped entirely by
  `parseAllSessions`.

None of this is real Codex output — do not treat it as a format spec. When a
real ~/.codex/sessions directory is found, replace these with actual
(anonymized) samples and update the notice in CodexSessionParser.swift.
