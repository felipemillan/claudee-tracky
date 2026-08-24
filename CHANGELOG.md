# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- **Keep Awake**: prevents the Mac from sleeping (display, system, disk) via `caffeinate`, with a randomized mouse nudge every 10-15s so idle/away detectors register real activity. Runs unlimited or for a set duration (30m-8h), auto-stops on expiry, and self-terminates with the app so no background process is ever left behind. Quick toggle in the tray popup; full control (with duration picker and live countdown) in the Dashboard Overview tab.
- Menu bar display modes: **Full** (`4h 44m (1%) | Weekly (6%)`), **Compact** (`4:44(1%)|W 6%`), and **Icon Only** — selectable from Settings, applied to the tray immediately on save.

### Fixed
- Repeated macOS Keychain password prompts during usage polling: the poll loop was querying the Keychain twice per tick (once for the token, again for the plan) and re-querying every tick indefinitely, even with a custom API token set. Credentials are now resolved once per tick, cached in memory for 5 minutes, and the Keychain is skipped entirely when a custom token is configured. Cache is invalidated on auth-expiry so re-login is picked up.

## [0.1.0] - 2026-07-07

### Added
- Scaffolding of modern **Tauri v2 + Rust + React + TypeScript** architecture.
- Background polling daemon in Rust using Tokio async loop for real-time Claude Code usage tracking.
- Secure token resolution automatically reading credentials from macOS Keychain (`Claude Code-credentials` service) with fallback and custom API token overrides.
- Dual-window layout:
  - Floating borderless system tray popup centered beneath the tray icon with dynamic SVG utilization dials.
  - Resizable primary dashboard window containing detailed usage stats, Recharts area charts, settings, and live logging.
- Gated notification system firing alerts when usage breaches custom thresholds (e.g. 75%, 80%, 90%, 95%, 100%) with duplicate alert suppression.
- CSV export utility to download recorded usage history.
- Dynamic theme selection supporting Light, Dark, and System appearance.
- Native login items autostart support via `tauri-plugin-autostart`.
