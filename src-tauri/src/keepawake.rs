// "Keep Awake" — prevents the Mac from sleeping and periodically nudges the mouse
// so idle-detection tools (screen lock, status-away timers) see real activity.
//
// Design notes (kept intentionally lightweight — see project brief):
// - Sleep prevention is delegated to the OS's own `caffeinate` utility instead of a
//   custom polling loop. `caffeinate -w <our_pid>` holds its power assertions for as
//   long as our process is alive and self-terminates the moment we exit (crash, force
//   quit, or normal quit), so there is no risk of an orphaned process keeping the Mac
//   awake forever.
// - The mouse jiggle is a single synthetic HID event fired every 10-15s (randomized)
//   by an async task that spends the rest of its time asleep — negligible CPU/battery.

use chrono::{DateTime, Duration as ChronoDuration, Local};
use rand::Rng;
use serde::{Deserialize, Serialize};
use std::process::{Child, Command};
use std::sync::Mutex;
use std::time::Duration as StdDuration;
use tauri::{AppHandle, Emitter, Manager, State};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KeepAwakeStatus {
    pub active: bool,
    pub mode: String, // "unlimited" | "timed"
    pub duration_minutes: Option<u32>,
    pub started_at: Option<String>,
    pub expires_at: Option<String>,
    pub remaining_seconds: Option<i64>,
}

struct Inner {
    child: Option<Child>,
    mode: String,
    duration_minutes: Option<u32>,
    started_at: Option<DateTime<Local>>,
    expires_at: Option<DateTime<Local>>,
    /// Bumped on every start/stop so a stale background loop from a previous
    /// session can recognize it has been superseded and exit quietly.
    generation: u64,
}

impl Inner {
    fn idle() -> Self {
        Self {
            child: None,
            mode: "unlimited".to_string(),
            duration_minutes: None,
            started_at: None,
            expires_at: None,
            generation: 0,
        }
    }

    fn kill_child(&mut self) {
        if let Some(mut child) = self.child.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }

    fn clear(&mut self) {
        self.kill_child();
        self.mode = "unlimited".to_string();
        self.duration_minutes = None;
        self.started_at = None;
        self.expires_at = None;
    }

    fn status(&self) -> KeepAwakeStatus {
        let remaining_seconds = self
            .expires_at
            .map(|exp| (exp - Local::now()).num_seconds().max(0));
        KeepAwakeStatus {
            active: self.child.is_some(),
            mode: self.mode.clone(),
            duration_minutes: self.duration_minutes,
            started_at: self.started_at.map(|t| t.to_rfc3339()),
            expires_at: self.expires_at.map(|t| t.to_rfc3339()),
            remaining_seconds,
        }
    }
}

pub struct KeepAwakeManager {
    inner: Mutex<Inner>,
}

impl KeepAwakeManager {
    pub fn new() -> Self {
        Self {
            inner: Mutex::new(Inner::idle()),
        }
    }

    /// Kills any active `caffeinate` child. Safe to call on app shutdown even though
    /// `-w <pid>` already guarantees self-cleanup — belt and suspenders.
    pub fn shutdown(&self) {
        if let Ok(mut inner) = self.inner.lock() {
            inner.kill_child();
        }
    }
}

fn emit_status(app: &AppHandle) {
    if let Some(state) = app.try_state::<KeepAwakeManager>() {
        if let Ok(inner) = state.inner.lock() {
            let _ = app.emit("keep-awake-changed", inner.status());
        }
    }
}

#[tauri::command]
pub async fn start_keep_awake(
    app: AppHandle,
    state: State<'_, KeepAwakeManager>,
    mode: String,
    duration_minutes: Option<u32>,
) -> Result<KeepAwakeStatus, String> {
    if mode != "unlimited" && mode != "timed" {
        return Err("Invalid mode: expected 'unlimited' or 'timed'.".to_string());
    }
    if mode == "timed" && duration_minutes.unwrap_or(0) == 0 {
        return Err("duration_minutes must be greater than 0 for timed mode.".to_string());
    }

    let started_at = Local::now();
    let expires_at = if mode == "timed" {
        Some(started_at + ChronoDuration::minutes(duration_minutes.unwrap() as i64))
    } else {
        None
    };

    let my_generation;
    let status;
    {
        let mut inner = state
            .inner
            .lock()
            .map_err(|_| "Failed to lock keep-awake state".to_string())?;

        // Replace whatever session (if any) is currently running.
        inner.kill_child();
        inner.generation = inner.generation.wrapping_add(1);
        my_generation = inner.generation;

        let pid = std::process::id().to_string();
        let child = Command::new("caffeinate")
            // -d display, -i idle, -m disk, -s system (AC only); -w ties the assertion
            // to our own process lifetime so it can never outlive the app.
            .args(["-d", "-i", "-m", "-s", "-w", &pid])
            .spawn()
            .map_err(|e| format!("Failed to start caffeinate: {}", e))?;

        inner.child = Some(child);
        inner.mode = mode.clone();
        inner.duration_minutes = duration_minutes;
        inner.started_at = Some(started_at);
        inner.expires_at = expires_at;

        status = inner.status();
    }

    crate::config::log_msg(
        "info",
        &format!(
            "Keep Awake enabled (mode={}, duration_minutes={:?})",
            mode, duration_minutes
        ),
    );

    tauri::async_runtime::spawn(run_keep_awake_loop(app.clone(), my_generation, expires_at));
    emit_status(&app);
    Ok(status)
}

#[tauri::command]
pub async fn stop_keep_awake(
    app: AppHandle,
    state: State<'_, KeepAwakeManager>,
) -> Result<KeepAwakeStatus, String> {
    let status = {
        let mut inner = state
            .inner
            .lock()
            .map_err(|_| "Failed to lock keep-awake state".to_string())?;
        inner.clear();
        inner.generation = inner.generation.wrapping_add(1);
        inner.status()
    };
    crate::config::log_msg("info", "Keep Awake disabled");
    emit_status(&app);
    Ok(status)
}

#[tauri::command]
pub async fn get_keep_awake_status(
    state: State<'_, KeepAwakeManager>,
) -> Result<KeepAwakeStatus, String> {
    let inner = state
        .inner
        .lock()
        .map_err(|_| "Failed to lock keep-awake state".to_string())?;
    Ok(inner.status())
}

/// Background supervisor for one keep-awake session: jiggles the mouse every 10-15s
/// (randomized) and auto-stops the session once its timed duration elapses.
/// Exits immediately once `generation` no longer matches — i.e. the session was
/// stopped or replaced by a newer one.
async fn run_keep_awake_loop(app: AppHandle, my_generation: u64, expires_at: Option<DateTime<Local>>) {
    loop {
        if !is_current_generation(&app, my_generation) {
            return;
        }

        if let Some(exp) = expires_at {
            if Local::now() >= exp {
                auto_expire(&app, my_generation);
                return;
            }
        }

        let wait_ms: u64 = rand::thread_rng().gen_range(10_000..=15_000);
        tokio::time::sleep(StdDuration::from_millis(wait_ms)).await;

        if !is_current_generation(&app, my_generation) {
            return;
        }
        if let Some(exp) = expires_at {
            if Local::now() >= exp {
                auto_expire(&app, my_generation);
                return;
            }
        }

        jiggle_mouse();
    }
}

fn is_current_generation(app: &AppHandle, my_generation: u64) -> bool {
    match app.try_state::<KeepAwakeManager>() {
        Some(state) => match state.inner.lock() {
            Ok(inner) => inner.generation == my_generation,
            Err(_) => false,
        },
        None => false,
    }
}

fn auto_expire(app: &AppHandle, my_generation: u64) {
    if let Some(state) = app.try_state::<KeepAwakeManager>() {
        if let Ok(mut inner) = state.inner.lock() {
            if inner.generation == my_generation {
                inner.clear();
                inner.generation = inner.generation.wrapping_add(1);
            }
        }
    }
    crate::config::log_msg("info", "Keep Awake timer elapsed — auto-disabled");
    emit_status(app);
}

#[cfg(target_os = "macos")]
fn jiggle_mouse() {
    use core_graphics::event::{CGEvent, CGEventTapLocation, CGEventType, CGMouseButton};
    use core_graphics::event_source::{CGEventSource, CGEventSourceStateID};
    use core_graphics::geometry::CGPoint;

    let Ok(source) = CGEventSource::new(CGEventSourceStateID::HIDSystemState) else {
        return;
    };
    // A "null" event carries the current cursor location.
    let Ok(probe) = CGEvent::new(source.clone()) else {
        return;
    };
    let current = probe.location();

    let mut rng = rand::thread_rng();
    let mut dx: f64 = rng.gen_range(-4.0..=4.0);
    let mut dy: f64 = rng.gen_range(-4.0..=4.0);
    if dx.abs() < 1.0 && dy.abs() < 1.0 {
        dx = 1.0;
        dy = 1.0;
    }

    let target = CGPoint::new((current.x + dx).max(0.0), (current.y + dy).max(0.0));

    if let Ok(event) = CGEvent::new_mouse_event(source, CGEventType::MouseMoved, target, CGMouseButton::Left) {
        event.post(CGEventTapLocation::HID);
    }
}

#[cfg(not(target_os = "macos"))]
fn jiggle_mouse() {
    // Keep Awake targets macOS only, matching the rest of the app (tray/menu-bar,
    // Keychain, Dock hiding). No-op elsewhere.
}
