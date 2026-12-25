pub mod adapters;
pub mod commands;
pub mod desktop;
mod secure_fs;
pub mod settings;
pub mod single_instance;
pub mod window_layout;

use adapters::paths::DataPlan;
use chrono::Utc;
use desktodo_contracts::MigrationReportView;
use desktodo_core::LocalTimeZone;
use desktodo_storage_json::{has_legacy_files, DataMode, JournalSession};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;
use tauri::Manager;

const MAIN_THREAD_ACTIVATION_TIMEOUT: Duration = Duration::from_millis(320);

pub struct AppState {
    pub session: Arc<JournalSession>,
    pub data_directory: PathBuf,
    pub data_mode: DataMode,
    pub read_only: bool,
    pub startup_migration_report: Option<MigrationReportView>,
}

/// Owns the writable startup sequence so migration is checked before any
/// ordinary UI write can block a pending legacy import. Only the plan's
/// dedicated directory is inspected; Swift user data is never accessed.
pub(crate) fn bootstrap(plan: DataPlan) -> Result<AppState, String> {
    plan.prepare()?;
    let legacy_present = has_legacy_files(&plan.directory);
    let session = JournalSession::open(
        &plan.journal_path,
        LocalTimeZone::system(),
        Arc::new(Utc::now),
        plan.read_only,
    )
    .map_err(|error| error.to_string())?;
    if plan.seed_sample && !legacy_present {
        plan.seed_sample_if_needed()?;
    }
    session.load().map_err(|error| error.to_string())?;
    let mut startup_migration_report = None;
    if !plan.read_only {
        if !legacy_present {
            session
                .initialize_empty_journal_if_needed()
                .map_err(|error| error.to_string())?;
        }
        let report = session
            .migrate_with_snapshot(|_, report| report)
            .map_err(|error| error.to_string())?;
        if report.performed
            || report.error.is_some()
            || !report.issues.is_empty()
            || !report.pending_sources.is_empty()
        {
            startup_migration_report = Some(report.into());
        }
    }
    Ok(AppState {
        session: Arc::new(session),
        data_directory: plan.directory,
        data_mode: plan.mode,
        read_only: plan.read_only,
        startup_migration_report,
    })
}

pub fn run() {
    let app = tauri::Builder::default()
        .setup(|app| {
            let app_data_dir = app.path().app_data_dir()?;
            let plan = adapters::paths::DataPlan::from_environment(app_data_dir)
                .map_err(adapters::paths::io_error)?;
            let settings_path = plan.settings_path.clone();
            let preview_scope = plan.preview_scope();
            let mode_key = plan.mode_key();
            let data_directory = plan.directory.clone();
            let activation_handle = app.handle().clone();
            let claim = single_instance::claim(
                mode_key,
                &data_directory,
                preview_scope.as_deref(),
                move || {
                    let handle = activation_handle.clone();
                    let callback_handle = handle.clone();
                    let (result_tx, result_rx) = std::sync::mpsc::sync_channel(1);
                    handle
                        .run_on_main_thread(move || {
                            let result = desktop::activate_main_window(&callback_handle);
                            let _ = result_tx.send(result);
                        })
                        .map_err(|error| format!("无法将窗口激活排入主线程：{error}"))?;
                    result_rx
                        .recv_timeout(MAIN_THREAD_ACTIVATION_TIMEOUT)
                        .map_err(|_| "主线程未在时限内回传窗口激活结果".to_string())?
                },
            )
            .map_err(adapters::paths::io_error)?;
            let guard = match claim {
                single_instance::Claim::Primary(guard) => Some(guard),
                single_instance::Claim::Secondary { activated } => {
                    // Exit before opening the journal session so a duplicate
                    // launch can never become a second writable instance. If
                    // activation could not be confirmed, surface a non-zero
                    // status instead of pretending the window was shown.
                    if !activated {
                        eprintln!("DeskTodo 已有实例正在运行，但未能确认主窗口已恢复");
                        std::process::exit(1);
                    }
                    std::process::exit(0);
                }
            };
            let state = bootstrap(plan).map_err(adapters::paths::io_error)?;
            app.manage(state);
            desktop::initialize(app, settings_path, preview_scope, guard)
                .map_err(adapters::paths::io_error)?;
            Ok(())
        })
        .on_window_event(desktop::handle_window_event)
        .on_menu_event(|app, event| desktop::handle_menu_event(app, event.id().as_ref()))
        .invoke_handler(tauri::generate_handler![
            commands::journal::get_journal_snapshot,
            commands::journal::reload_journal,
            commands::journal::retry_migration,
            commands::journal::get_startup_migration_report,
            commands::journal::add_rapid_entry,
            commands::journal::toggle_task_completion,
            commands::journal::delete_entry,
            commands::journal::shift_local_date,
            commands::planning::add_monthly_entry,
            commands::planning::add_future_entry,
            commands::planning::cancel_entry,
            commands::planning::reopen_entry,
            commands::planning::migrate_entry,
            commands::planning::move_entry,
            commands::planning::migrate_month_open_tasks,
            commands::planning::get_month_calendar,
            commands::planning::get_future_range,
            commands::planning::get_task_action_options,
            commands::planning::set_task_event,
            commands::reflections::save_daily_reflection,
            commands::reflections::save_monthly_reflection,
            commands::collections::create_collection,
            commands::collections::update_collection,
            commands::collections::archive_collection,
            commands::collections::delete_collection,
            commands::collections::add_collection_entry,
            commands::collections::update_entry,
            commands::collections::update_entry_collections,
            commands::collections::remove_entry_from_collection,
            commands::collections::get_index,
            commands::desktop::get_desktop_settings,
            commands::desktop::update_appearance,
            commands::desktop::set_always_on_top,
            commands::desktop::reset_window_size,
            commands::desktop::reset_window_position,
            commands::desktop::retry_settings_save,
            commands::desktop::hide_main_window,
            commands::desktop::quit_app
        ])
        .build(tauri::generate_context!())
        .expect("error while building DeskTodo Tauri app");
    app.run(|app_handle, event| desktop::handle_run_event(app_handle, &event));
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::path::{Path, PathBuf};

    fn fixtures_dir() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../fixtures")
    }

    fn test_plan(dir: &Path) -> DataPlan {
        DataPlan::resolve(
            dir.join("com.desktodo.tauri"),
            DataMode::Test,
            Some(dir.join("data")),
        )
        .unwrap()
    }

    #[test]
    fn bootstrap_migrates_pending_legacy_files_before_normal_writes() {
        let root = tempfile::tempdir().unwrap();
        let plan = test_plan(root.path());
        plan.prepare().unwrap();
        fs::copy(
            fixtures_dir().join("legacy/todos-v1.json"),
            plan.directory.join("todos.json"),
        )
        .unwrap();
        fs::copy(
            fixtures_dir().join("legacy/weekly-plans-v1.json"),
            plan.directory.join("weekly-plans.json"),
        )
        .unwrap();

        let state = bootstrap(plan).unwrap();
        let report = state
            .startup_migration_report
            .as_ref()
            .expect("startup migration report should be retained");
        assert!(report.performed);
        assert!(report.error.is_none());
        assert!(report.pending_sources.is_empty());
        let snapshot = state
            .session
            .snapshot(|store| {
                desktodo_contracts::JournalSnapshot::from_store_with_mode(
                    store,
                    &state.data_directory,
                    state.data_mode,
                )
            })
            .unwrap();
        assert!(!snapshot.entries.is_empty());
        assert!(snapshot.migration_state.is_some());
        assert!(snapshot.writable);
    }

    #[test]
    fn bootstrap_retains_partial_migration_report_and_next_retry_finishes_pending() {
        let root = tempfile::tempdir().unwrap();
        let plan = test_plan(root.path());
        plan.prepare().unwrap();
        fs::write(
            plan.directory.join("todos.json"),
            fs::read(fixtures_dir().join("legacy/todos-v1.json")).unwrap(),
        )
        .unwrap();
        fs::write(plan.directory.join("weekly-plans.json"), b"{ broken").unwrap();

        let state = bootstrap(plan).unwrap();
        let report = state
            .startup_migration_report
            .as_ref()
            .expect("partial failure must surface report");
        assert!(report.performed);
        assert!(report
            .pending_sources
            .iter()
            .any(|name| name == "weekly-plans.json"));
        assert!(report.error.is_some() || !report.issues.is_empty());
        // Ordinary writes remain possible after partial migration and must not
        // prevent a later retry from importing the pending source.
        let snapshot = state
            .session
            .snapshot(|store| {
                desktodo_contracts::JournalSnapshot::from_store_with_mode(
                    store,
                    &state.data_directory,
                    state.data_mode,
                )
            })
            .unwrap();
        assert!(snapshot.writable);
        assert!(snapshot.write_protection.is_none());
        assert!(
            snapshot.can_retry_migration,
            "pendingSources must expose a retry action for a writable journal"
        );
        let outcome = commands::journal::add_rapid_entry_with(
            &state.session,
            &state.data_directory,
            state.data_mode,
            desktodo_contracts::AddRapidEntryRequest {
                expected_revision: snapshot.revision,
                page_date: snapshot.today.date.clone(),
                kind: desktodo_core::JournalEntryKind::Task,
                raw_text: "普通写入不阻断迁移".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        assert!(outcome
            .entries
            .iter()
            .any(|entry| entry.text == "普通写入不阻断迁移"));

        fs::write(
            state.data_directory.join("weekly-plans.json"),
            fs::read(fixtures_dir().join("legacy/weekly-plans-v1.json")).unwrap(),
        )
        .unwrap();
        let retried = commands::journal::retry_migration_with(
            &state.session,
            &state.data_directory,
            state.data_mode,
        )
        .unwrap();
        assert!(retried.report.performed);
        assert!(retried.report.pending_sources.is_empty());
        assert!(!retried.snapshot.can_retry_migration);
        assert!(retried
            .snapshot
            .entries
            .iter()
            .any(|entry| entry.text == "普通写入不阻断迁移"));
        assert!(retried
            .snapshot
            .entries
            .iter()
            .any(|entry| entry.text != "普通写入不阻断迁移"));
        // Retrying again is idempotent and never drops or duplicates user data.
        let repeated = commands::journal::retry_migration_with(
            &state.session,
            &state.data_directory,
            state.data_mode,
        )
        .unwrap();
        assert!(!repeated.report.performed);
        assert!(repeated.report.pending_sources.is_empty());
        assert_eq!(
            repeated.snapshot.entries.len(),
            retried.snapshot.entries.len()
        );
        assert_eq!(
            repeated
                .snapshot
                .entries
                .iter()
                .filter(|entry| entry.text == "普通写入不阻断迁移")
                .count(),
            1
        );
    }

    #[test]
    fn bootstrap_demo_skips_sample_seed_when_legacy_data_exists() {
        let root = tempfile::tempdir().unwrap();
        let app_dir = root.path().join("com.desktodo.tauri");
        let plan = DataPlan::resolve(app_dir, DataMode::Demo, None).unwrap();
        plan.prepare().unwrap();
        fs::write(
            plan.directory.join("todos.json"),
            fs::read(fixtures_dir().join("legacy/todos-v1.json")).unwrap(),
        )
        .unwrap();
        let state = bootstrap(plan).unwrap();
        assert!(state.startup_migration_report.is_some());
        let snapshot = state
            .session
            .snapshot(|store| {
                desktodo_contracts::JournalSnapshot::from_store_with_mode(
                    store,
                    &state.data_directory,
                    state.data_mode,
                )
            })
            .unwrap();
        assert!(!snapshot
            .entries
            .iter()
            .any(|entry| entry.text.contains("写周报") && entry.legacy_detail.is_none()));
    }
}
