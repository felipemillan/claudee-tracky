mod keychain;
mod network;
mod config;
mod polling;
mod notifications;
mod commands;
mod tray;
mod keepawake;
pub mod antigravity;

use tokio::sync::mpsc;
use tauri::{Manager, RunEvent, Listener};
use tauri_plugin_autostart::MacosLauncher;

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    config::log_msg("info", "Initializing Claudee Tracky...");

    // Channel for manual refresh triggering
    let (refresh_tx, refresh_rx) = mpsc::channel::<()>(10);
    
    // Create shared PollingManager state
    let polling_manager = polling::PollingManager::new(refresh_tx, None);

    // Create shared KeepAwakeManager state
    let keep_awake_manager = keepawake::KeepAwakeManager::new();

    tauri::Builder::default()
        // Register plugins
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_store::Builder::default().build())
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_autostart::init(MacosLauncher::LaunchAgent, Some(vec!["--asstart"])))
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_fs::init())
        .plugin(tauri_plugin_log::Builder::default().build())
        .plugin(tauri_plugin_process::init())
        // Manage shared state
        .manage(polling_manager)
        .manage(keep_awake_manager)
        // Set invoke handlers
        .invoke_handler(tauri::generate_handler![
            commands::get_app_settings,
            commands::save_app_settings,
            commands::get_usage_history,
            commands::clear_usage_history,
            commands::get_app_logs,
            commands::force_refresh_usage,
            commands::get_current_snapshot_state,
            commands::export_history_to_csv,
            commands::open_dashboard_window,
            commands::hide_popup,
            commands::get_claude_cli_analytics,
            keepawake::start_keep_awake,
            keepawake::stop_keep_awake,
            keepawake::get_keep_awake_status,
        ])
        .setup(|app| {
            #[cfg(target_os = "macos")]
            app.set_activation_policy(tauri::ActivationPolicy::Accessory);

            let app_handle = app.app_handle().clone();

            // Create system tray
            let _ = tray::create_tray(&app_handle);

            // Load persisted settings
            let settings = config::load_settings(&app_handle);

            // Retrieve popup window from configuration
            let popup_window = app_handle.get_webview_window("popup")
                .expect("Popup window must be defined in tauri.conf.json");

            // Programmatically set window background to transparent and disable shadow (clears macOS white background leak)
            let _ = popup_window.set_background_color(None);
            let _ = popup_window.set_shadow(false);

            // NOTE: Auto-hide is handled from the frontend via debounced window.blur listener
            // The Rust-side Focused(false) event fires too eagerly on macOS tray clicks

            // If launch minimized is false, open the main dashboard immediately
            if !settings.minimize_to_tray {
                let _ = tauri::WebviewWindowBuilder::new(
                    &app_handle,
                    "main",
                    tauri::WebviewUrl::App("index.html".into())
                )
                .title("Claudee Tracky Dashboard")
                .inner_size(850.0, 600.0)
                .resizable(true)
                .min_inner_size(700.0, 500.0)
                .build();
            }

            // Sync dynamic tray menu text updates on usage updates
            let app_handle_for_events = app_handle.clone();
            app_handle.listen("usage-updated", move |event| {
                if let Ok(snapshot) = serde_json::from_str::<network::UsageSnapshot>(event.payload()) {
                    let mode = config::load_settings(&app_handle_for_events).menu_bar_mode;
                    tray::update_tray_menu_text(&app_handle_for_events, &snapshot, &mode);
                }
            });

            // Spawn background polling task
            let manager = app_handle.state::<polling::PollingManager>();

            // Load last snapshot state from history to prevent showing 0% on startup
            let history = config::load_history(&app_handle);
            if let Some(last_entry) = history.last() {
                if let Ok(mut state) = manager.state.lock() {
                    let snapshot = network::UsageSnapshot {
                        five_hour_utilization: last_entry.five_hour_utilization as u32,
                        seven_day_utilization: last_entry.seven_day_utilization as u32,
                        seven_day_sonnet_utilization: None,
                        five_hour_reset_in: None,
                        seven_day_reset_in: None,
                        five_hour_resets_at: None,
                        seven_day_resets_at: None,
                        plan: "pro".to_string(), // will be updated on first successful poll
                        last_updated: last_entry.timestamp.clone(),
                        status: "active".to_string(),
                        error_message: None,
                        spend_used: 0.0,
                        spend_limit: 100.0,
                        spend_percent: 0,
                        antigravity_quota: None,
                    };
                    state.current_snapshot = Some(snapshot.clone());
                    // Sync initial tray status bar text
                    tray::update_tray_menu_text(&app_handle, &snapshot, &settings.menu_bar_mode);
                }
            }

            let polling_state = manager.state.clone();
            
            tauri::async_runtime::spawn(async move {
                polling::start_polling_loop(app_handle, polling_state, refresh_rx).await;
            });

            config::log_msg("info", "Tauri initialization completed.");
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while building tauri application")
        .run(|app_handle, event| {
            match event {
                // Keep the application running in the system tray when windows are closed.
                // A window-driven exit carries no code; an explicit app.exit(n) — which is what
                // the popup's Quit button triggers — carries Some(n). Vetoing that too made Quit
                // a silent no-op: prevent_exit() cancels without erroring, so the frontend saw
                // a resolved promise and had nothing to report.
                RunEvent::ExitRequested { api, code, .. } if code.is_none() => {
                    api.prevent_exit();
                }
                // Belt-and-suspenders: make sure no `caffeinate` child survives us.
                // (It already self-terminates via `-w <our_pid>`, but kill it explicitly too.)
                RunEvent::Exit => {
                    if let Some(state) = app_handle.try_state::<keepawake::KeepAwakeManager>() {
                        state.shutdown();
                    }
                }
                _ => {}
            }
        });
}
