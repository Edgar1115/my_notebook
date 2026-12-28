pub mod adapters;
pub mod commands;
pub mod desktop;
#[cfg(target_os = "macos")]
mod macos_geometry_gesture;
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
const ACTIVATION_RECOVERY_RESULT_TIMEOUT: Duration = Duration::from_millis(900);
const STARTUP_JOURNAL_LOCK_WAIT: Duration = Duration::from_secs(3);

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
#[cfg(test)]
pub(crate) fn bootstrap(plan: DataPlan) -> Result<AppState, String> {
    bootstrap_with_instance_wait(plan, Duration::ZERO)
}

fn bootstrap_with_instance_wait(
    plan: DataPlan,
    instance_wait: Duration,
) -> Result<AppState, String> {
    plan.prepare()?;
    let legacy_present = has_legacy_files(&plan.directory);
    let session = JournalSession::open_with_instance_wait(
        &plan.journal_path,
        LocalTimeZone::system(),
        Arc::new(Utc::now),
        plan.read_only,
        instance_wait,
    )
    .map_err(|error| match (&error, instance_wait) {
        (desktodo_storage_json::SessionError::InstanceAlreadyRunning, wait) if !wait.is_zero() => {
            format!(
                "等待旧实例释放日记锁超时（{}ms）：{error}",
                wait.as_millis()
            )
        }
        _ => error.to_string(),
    })?;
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

pub(crate) enum Startup {
    Run {
        guard: Option<single_instance::InstanceGuard>,
        state: Box<AppState>,
    },
    Secondary {
        activated: bool,
    },
}

fn startup_with<F>(
    plan: DataPlan,
    runtime_candidates: &[PathBuf],
    on_activate: F,
) -> Result<Startup, String>
where
    F: Fn() -> single_instance::ActivationResult + Send + Sync + 'static,
{
    let preview_scope = plan.preview_scope();
    let claim = single_instance::claim_from_candidates(
        plan.mode_key(),
        &plan.directory,
        runtime_candidates,
        preview_scope.as_deref(),
        on_activate,
    )?;
    match claim {
        single_instance::Claim::Primary(guard) => {
            let state = bootstrap_with_instance_wait(plan, STARTUP_JOURNAL_LOCK_WAIT)?;
            Ok(Startup::Run {
                guard: Some(guard),
                state: Box::new(state),
            })
        }
        single_instance::Claim::SkippedPreview => {
            let state = bootstrap_with_instance_wait(plan, Duration::ZERO)?;
            Ok(Startup::Run {
                guard: None,
                state: Box::new(state),
            })
        }
        single_instance::Claim::Secondary { activated } => Ok(Startup::Secondary { activated }),
    }
}

fn secondary_exit_status(activated: bool) -> i32 {
    if activated {
        0
    } else {
        1
    }
}

pub fn run() {
    let app = tauri::Builder::default()
        .setup(|app| {
            let app_data_dir = app.path().app_data_dir()?;
            let app_local_data_dir = app.path().app_local_data_dir().ok();
            let plan = adapters::paths::DataPlan::from_environment(app_data_dir)
                .map_err(adapters::paths::io_error)?;
            let settings_path = plan.settings_path.clone();
            let preview_scope = plan.preview_scope();
            // Resolve read-only WebView storage policy before any WebView is
            // created. The main window is declaratively configured with
            // `create: false`, so Tauri cannot touch the platform default
            // app-local-data directory behind this check.
            let webview_storage = adapters::paths::resolve_webview_storage_plan(
                plan.read_only,
                preview_scope.as_deref(),
                adapters::paths::CURRENT_WEBVIEW_PLATFORM,
                app_local_data_dir.as_deref(),
                &secure_fs::user_private_root(),
                &secure_fs::user_private_temp_root(),
            )
            .map_err(adapters::paths::io_error)?;
            match &webview_storage {
                adapters::paths::WebViewStoragePlan::Default => {}
                adapters::paths::WebViewStoragePlan::IncognitoDefault => {
                    eprintln!("只读预览 WebView 使用非持久化存储");
                }
                adapters::paths::WebViewStoragePlan::Explicit { data_directory, .. } => {
                    eprintln!("只读预览 WebView 存储目录：{}", data_directory.display());
                }
            }
            desktop::create_main_window(app, &webview_storage)
                .map_err(adapters::paths::io_error)?;
            let activation_handle = app.handle().clone();
            let startup = startup_with(
                plan,
                &single_instance::runtime_dir_candidates(),
                move || {
                    let handle = activation_handle.clone();
                    let callback_handle = handle.clone();
                    let (dispatch_tx, dispatch_rx) = std::sync::mpsc::sync_channel(1);
                    handle
                        .run_on_main_thread(move || {
                            let start = desktop::begin_main_window_activation(&callback_handle);
                            let _ = dispatch_tx.send(start);
                        })
                        .map_err(|error| format!("无法将窗口激活排入主线程：{error}"))?;
                    let start = dispatch_rx
                        .recv_timeout(MAIN_THREAD_ACTIVATION_TIMEOUT)
                        .map_err(|_| "主线程未在时限内回传窗口激活结果".to_string())?;
                    match start {
                        desktop::ActivationStart::Ready(result) => result,
                        desktop::ActivationStart::Pending(result_rx) => result_rx
                            .recv_timeout(ACTIVATION_RECOVERY_RESULT_TIMEOUT)
                            .map_err(|_| "主窗口恢复确认未在时限内返回结果".to_string())?,
                    }
                },
            )
            .map_err(adapters::paths::io_error)?;
            let (guard, state) = match startup {
                Startup::Run { guard, state } => (guard, state),
                Startup::Secondary { activated } => {
                    // Exit before opening the journal session so a duplicate
                    // launch can never become a second writable instance. If
                    // activation could not be confirmed, surface a non-zero
                    // status instead of pretending the window was shown.
                    if !activated {
                        eprintln!("DeskTodo 已有实例正在运行，但未能确认主窗口已恢复");
                    }
                    std::process::exit(secondary_exit_status(activated));
                }
            };
            app.manage(*state);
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
    use desktodo_contracts::{AppearanceMode, UpdateAppearanceRequest};
    use std::collections::BTreeMap;
    use std::process::{Child, Command, Stdio};
    use std::thread;
    use std::time::{Duration, Instant};

    fn ready_activation() -> single_instance::ActivationResult {
        Ok(single_instance::ActivationReport { focused: true })
    }

    fn hex_bytes(bytes: &[u8]) -> String {
        let mut out = String::with_capacity(bytes.len() * 2);
        for byte in bytes {
            out.push_str(&format!("{byte:02x}"));
        }
        out
    }

    fn tree_snapshot(root: &Path) -> BTreeMap<String, String> {
        fn walk(root: &Path, current: &Path, out: &mut BTreeMap<String, String>) {
            let mut entries: Vec<_> = fs::read_dir(current)
                .unwrap()
                .map(|entry| entry.unwrap().path())
                .collect();
            entries.sort();
            for path in entries {
                let rel = path
                    .strip_prefix(root)
                    .unwrap()
                    .to_string_lossy()
                    .replace('\\', "/");
                let metadata = fs::symlink_metadata(&path).unwrap();
                let kind = metadata.file_type();
                #[cfg(unix)]
                let mode = {
                    use std::os::unix::fs::PermissionsExt;
                    format!("{:o}", metadata.permissions().mode() & 0o7777)
                };
                #[cfg(not(unix))]
                let mode = format!("{:?}", metadata.permissions().readonly());
                if kind.is_symlink() {
                    let target = fs::read_link(&path).unwrap();
                    out.insert(rel, format!("symlink|{mode}|{}", target.to_string_lossy()));
                } else if kind.is_dir() {
                    out.insert(rel, format!("dir|{mode}"));
                    walk(root, &path, out);
                } else if kind.is_file() {
                    let bytes = fs::read(&path).unwrap();
                    out.insert(
                        rel,
                        format!("file|{mode}|{}|{}", bytes.len(), hex_bytes(&bytes)),
                    );
                }
            }
        }
        let mut out = BTreeMap::new();
        walk(root, root, &mut out);
        out
    }

    fn preview_tree(root: &Path) -> (PathBuf, PathBuf, Vec<PathBuf>) {
        let preview = root.join("preview");
        let runtime_a = preview
            .join("home")
            .join("Library")
            .join("Caches")
            .join("com.desktodo.tauri")
            .join("runtime");
        let runtime_b = preview.join("tmp").join("runtime-candidate");
        fs::create_dir_all(&runtime_a).unwrap();
        fs::create_dir_all(&runtime_b).unwrap();
        fs::copy(
            fixtures_dir().join("journal/v1-full.json"),
            preview.join("journal.json"),
        )
        .unwrap();
        fs::write(preview.join("marker.txt"), b"preview-marker").unwrap();
        let outside_target = root.join("outside-target.txt");
        fs::write(&outside_target, b"outside target original").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::symlink;
            symlink(&outside_target, preview.join("outside-link")).unwrap();
        }
        (preview, outside_target, vec![runtime_a, runtime_b])
    }

    fn readonly_plan(preview: &Path, settings_path: Option<PathBuf>) -> DataPlan {
        DataPlan {
            mode: DataMode::ReadOnlyPreview,
            directory: preview.to_path_buf(),
            journal_path: preview.join("journal.json"),
            settings_path,
            read_only: true,
            seed_sample: false,
            use_instance_lock: false,
        }
    }

    fn assert_safe_webview_plan(root: &Path, preview: &Path) -> PathBuf {
        let default_webview = preview
            .join("home")
            .join("AppData")
            .join("Local")
            .join("com.desktodo.tauri");
        let webview = adapters::paths::resolve_webview_storage_plan(
            true,
            Some(preview),
            adapters::paths::WebViewPlatform::Linux,
            Some(&default_webview),
            &root.join("private-webview"),
            &root.join("temp-webview"),
        )
        .unwrap();
        let adapters::paths::WebViewStoragePlan::Explicit {
            data_directory,
            incognito,
        } = webview
        else {
            panic!("Windows/Linux read-only preview must select explicit WebView storage");
        };
        assert!(incognito);
        assert!(
            !adapters::paths::is_same_or_inside(
                &adapters::paths::path_key(&data_directory),
                &adapters::paths::path_key(preview)
            ) && !adapters::paths::is_same_or_inside(
                &adapters::paths::path_key(preview),
                &adapters::paths::path_key(&data_directory)
            ),
            "WebView storage must stay disjoint from preview"
        );
        assert!(
            !default_webview.exists(),
            "default WebView directory inside preview must never be created"
        );
        assert!(
            !data_directory.exists(),
            "resolving WebView storage must not create any directory"
        );
        data_directory
    }

    #[test]
    fn startup_preview_skips_disk_runtime_when_scope_covers_all_candidates_and_keeps_tree_untouched(
    ) {
        let root = tempfile::tempdir().unwrap();
        let (preview, outside_target, candidates) = preview_tree(root.path());
        let before = tree_snapshot(&preview);
        let webview_dir = assert_safe_webview_plan(root.path(), &preview);
        assert_eq!(tree_snapshot(&preview), before);

        let plan = readonly_plan(&preview, None);
        let startup = startup_with(plan, &candidates, ready_activation).unwrap();
        let Startup::Run { guard, state } = startup else {
            panic!("read-only preview must open even when all runtime candidates overlap");
        };
        assert!(
            guard.is_none(),
            "skipped disk registration must not keep a runtime guard"
        );
        assert!(state.read_only);
        assert_eq!(
            state
                .session
                .snapshot(|store| store.entries().len())
                .unwrap(),
            7,
            "journal must load through the startup entry"
        );

        let desktop_state = desktop::DesktopState::new(None, Some(preview.clone()), guard);
        assert!(
            desktop_state.settings.path().is_none(),
            "settings stay memory-only when their candidates are covered by preview"
        );
        let view = desktop::update_appearance_with(
            &desktop_state.settings,
            UpdateAppearanceRequest {
                font_scale: Some(1.5),
                appearance: Some(AppearanceMode::Dark),
            },
            desktop_state.tray_available(),
        );
        assert_eq!(view.font_scale, 1.5);
        assert_eq!(view.appearance, AppearanceMode::Dark);
        desktop_state.queue_geometry_frame_and_flush(desktodo_contracts::WindowFrameState {
            x: 140.0,
            y: 180.0,
            width: 500.0,
            height: 700.0,
            scale_factor: 2.0,
        });
        assert_eq!(
            desktop_state.settings.get().frame.map(|frame| frame.x),
            Some(140.0)
        );
        drop(desktop_state);
        drop(state);
        // Simulate the Windows/Linux WebView writing its profile/cache below
        // the selected safe storage directory; the preview tree stays intact.
        fs::create_dir_all(webview_dir.join("EBWebView").join("Default")).unwrap();
        fs::write(
            webview_dir.join("EBWebView").join("Default").join("Cache"),
            b"webview-data",
        )
        .unwrap();

        assert_eq!(
            tree_snapshot(&preview),
            before,
            "preview tree, file bytes, modes and symlink targets must stay unchanged"
        );
        assert_eq!(
            fs::read(&outside_target).unwrap(),
            b"outside target original"
        );
        for candidate in candidates {
            assert_eq!(
                fs::read_dir(&candidate).unwrap().count(),
                0,
                "skipped runtime candidate must not receive marker files"
            );
        }
    }

    #[test]
    fn startup_preview_with_covered_runtime_candidates_persists_outside_safe_settings() {
        let root = tempfile::tempdir().unwrap();
        let (preview, _outside_target, candidates) = preview_tree(root.path());
        let before = tree_snapshot(&preview);
        let webview_dir = assert_safe_webview_plan(root.path(), &preview);
        let safe_settings = root.path().join("outside-settings").join("settings.json");

        let plan = readonly_plan(&preview, Some(safe_settings.clone()));
        let startup = startup_with(plan, &candidates, ready_activation).unwrap();
        let Startup::Run { guard, state } = startup else {
            panic!("read-only preview must open while runtime registration is skipped");
        };
        assert!(guard.is_none());
        assert_eq!(
            state
                .session
                .snapshot(|store| store.entries().len())
                .unwrap(),
            7
        );

        let desktop_state =
            desktop::DesktopState::new(Some(safe_settings.clone()), Some(preview.clone()), guard);
        assert_eq!(
            desktop_state.settings.path(),
            Some(safe_settings.as_path()),
            "safe settings path outside the preview remains usable"
        );
        let view = desktop::update_appearance_with(
            &desktop_state.settings,
            UpdateAppearanceRequest {
                font_scale: Some(1.25),
                appearance: Some(AppearanceMode::Dark),
            },
            desktop_state.tray_available(),
        );
        assert_eq!(view.font_scale, 1.25);
        assert_eq!(view.appearance, AppearanceMode::Dark);
        drop(desktop_state);
        drop(state);

        assert!(safe_settings.is_file());
        assert_eq!(tree_snapshot(&preview), before);
        fs::create_dir_all(&webview_dir).unwrap();
        fs::write(webview_dir.join("Local State"), b"{}").unwrap();
        assert_eq!(tree_snapshot(&preview), before);

        // A restart with the same covered runtime candidates still restores
        // the persisted appearance settings from outside the preview tree.
        let restart_plan = readonly_plan(&preview, Some(safe_settings.clone()));
        let restart = startup_with(restart_plan, &candidates, ready_activation).unwrap();
        let Startup::Run { guard, state } = restart else {
            panic!("restart preview must open without runtime registration");
        };
        assert!(guard.is_none());
        let reopened =
            desktop::DesktopState::new(Some(safe_settings.clone()), Some(preview.clone()), guard);
        let settings = reopened.settings.get();
        assert_eq!(settings.font_scale, 1.25);
        assert_eq!(settings.appearance, AppearanceMode::Dark);
        drop(reopened);
        drop(state);
        assert_eq!(tree_snapshot(&preview), before);
    }

    #[test]
    fn continuous_secondary_failure_maps_to_nonzero_exit_status() {
        assert_eq!(secondary_exit_status(true), 0);
        assert_eq!(secondary_exit_status(false), 1);
    }

    #[test]
    fn readonly_preview_without_safe_webview_storage_fails_before_preview_writes() {
        let root = tempfile::tempdir().unwrap();
        let (preview, outside_target, _candidates) = preview_tree(root.path());
        let before = tree_snapshot(&preview);
        let default_webview = preview.join("data").join("com.desktodo.tauri");
        let error = adapters::paths::resolve_webview_storage_plan(
            true,
            Some(&preview),
            adapters::paths::WebViewPlatform::Linux,
            Some(&default_webview),
            &preview.join("private-webview"),
            &preview.join("temp-webview"),
        )
        .unwrap_err();
        assert!(error.contains("无法安全创建 WebView"), "{error}");
        assert_eq!(
            tree_snapshot(&preview),
            before,
            "pre-window validation failure must leave the preview tree untouched"
        );
        assert!(!default_webview.exists());
        assert_eq!(
            fs::read(&outside_target).unwrap(),
            b"outside target original"
        );
    }

    fn handoff_plan(work: &Path, data: &Path) -> DataPlan {
        let _ = work;
        DataPlan {
            mode: DataMode::Test,
            directory: data.to_path_buf(),
            journal_path: data.join("journal.json"),
            settings_path: Some(data.join("settings.json")),
            read_only: false,
            seed_sample: false,
            use_instance_lock: true,
        }
    }

    fn touch(path: &Path) {
        fs::write(path, b"1").unwrap();
    }

    fn wait_for_file(path: &Path, timeout: Duration) {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            if path.exists() {
                return;
            }
            thread::sleep(Duration::from_millis(10));
        }
        panic!("timed out waiting for {}", path.display());
    }

    fn wait_for_runtime_info(runtime: &Path, timeout: Duration) -> PathBuf {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            if let Some(path) = fs::read_dir(runtime)
                .ok()
                .into_iter()
                .flatten()
                .filter_map(|entry| entry.ok().map(|entry| entry.path()))
                .find(|path| path.extension().is_some_and(|ext| ext == "json"))
            {
                return path;
            }
            thread::sleep(Duration::from_millis(10));
        }
        panic!("timed out waiting for runtime info marker");
    }

    fn wait_for_no_runtime_info(runtime: &Path, timeout: Duration) {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            let has_json = fs::read_dir(runtime)
                .ok()
                .into_iter()
                .flatten()
                .filter_map(|entry| entry.ok())
                .any(|entry| entry.path().extension().is_some_and(|ext| ext == "json"));
            if !has_json {
                return;
            }
            thread::sleep(Duration::from_millis(10));
        }
        panic!("timed out waiting for runtime info cleanup");
    }

    fn spawn_handoff_helper(role: &str, work: &Path, data: &Path, runtime: &Path) -> Child {
        Command::new(std::env::current_exe().unwrap())
            .arg("--exact")
            .arg("tests::exit_handoff_process_helper")
            .arg("--nocapture")
            .env("DESKTODO_HANDOFF_ROLE", role)
            .env("DESKTODO_HANDOFF_WORK", work)
            .env("DESKTODO_HANDOFF_DATA", data)
            .env("DESKTODO_HANDOFF_RUNTIME", runtime)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap()
    }

    fn wait_child(mut child: Child, label: &str) -> std::process::Output {
        let deadline = Instant::now() + Duration::from_secs(8);
        loop {
            if child.try_wait().unwrap().is_some() {
                return child.wait_with_output().unwrap();
            }
            if Instant::now() >= deadline {
                let _ = child.kill();
                let output = child.wait_with_output().unwrap();
                panic!(
                    "{label} timed out: stdout={} stderr={}",
                    String::from_utf8_lossy(&output.stdout),
                    String::from_utf8_lossy(&output.stderr)
                );
            }
            thread::sleep(Duration::from_millis(20));
        }
    }

    fn assert_helper_success(output: &std::process::Output, label: &str) {
        assert!(
            output.status.success(),
            "{label} failed: status={:?} stdout={} stderr={}",
            output.status,
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        );
    }

    #[test]
    fn exit_handoff_process_helper() {
        let Ok(role) = std::env::var("DESKTODO_HANDOFF_ROLE") else {
            return;
        };
        let work = PathBuf::from(std::env::var("DESKTODO_HANDOFF_WORK").unwrap());
        let data = PathBuf::from(std::env::var("DESKTODO_HANDOFF_DATA").unwrap());
        let runtime = PathBuf::from(std::env::var("DESKTODO_HANDOFF_RUNTIME").unwrap());
        let _ = handoff_plan(&work, &data);
        match role.as_str() {
            "old" => {
                let plan = handoff_plan(&work, &data);
                let startup = startup_with(plan, &[runtime], ready_activation).unwrap();
                let Startup::Run { guard, state } = startup else {
                    panic!("old helper must claim primary");
                };
                assert!(guard.is_some(), "old helper must hold runtime guard");
                assert!(state.session.has_instance_lock());
                touch(&work.join("old-ready"));
                wait_for_file(&work.join("release-runtime"), Duration::from_secs(5));
                drop(guard);
                assert!(
                    state.session.has_instance_lock(),
                    "old journal session must still hold instance.lock after runtime release"
                );
                touch(&work.join("runtime-released"));
                wait_for_file(&work.join("allow-journal-release"), Duration::from_secs(5));
                drop(state);
                touch(&work.join("old-finished"));
            }
            "new" => {
                let plan = handoff_plan(&work, &data);
                touch(&work.join("new-started"));
                let startup = startup_with(plan, &[runtime], ready_activation).unwrap();
                let Startup::Run { guard, state } = startup else {
                    panic!("new helper must claim the released runtime lock");
                };
                assert!(guard.is_some(), "new helper must hold runtime guard");
                assert!(state.session.has_instance_lock());
                touch(&work.join("new-ready"));
                wait_for_file(&work.join("new-finish"), Duration::from_secs(5));
                drop(state);
                drop(guard);
                touch(&work.join("new-finished"));
            }
            other => panic!("unknown helper role {other}"),
        }
    }

    #[test]
    fn exit_handoff_processes_coordinate_runtime_lock_journal_lock_and_ack_cleanup() {
        let root = tempfile::tempdir().unwrap();
        let work = root.path().join("work");
        let data = root.path().join("data");
        let runtime = root.path().join("runtime");
        fs::create_dir_all(&work).unwrap();
        fs::create_dir_all(&data).unwrap();
        fs::create_dir_all(&runtime).unwrap();
        fs::copy(
            fixtures_dir().join("journal/v1-full.json"),
            data.join("journal.json"),
        )
        .unwrap();
        let journal_bytes = fs::read(data.join("journal.json")).unwrap();

        let old = spawn_handoff_helper("old", &work, &data, &runtime);
        wait_for_file(&work.join("old-ready"), Duration::from_secs(5));
        let probe = JournalSession::open(
            data.join("journal.json"),
            LocalTimeZone::system(),
            Arc::new(Utc::now),
            false,
        );
        assert!(
            matches!(
                probe,
                Err(desktodo_storage_json::SessionError::InstanceAlreadyRunning)
            ),
            "old process must actually hold the journal instance lock"
        );

        touch(&work.join("release-runtime"));
        wait_for_file(&work.join("runtime-released"), Duration::from_secs(5));
        wait_for_no_runtime_info(&runtime, Duration::from_secs(2));

        let new = spawn_handoff_helper("new", &work, &data, &runtime);
        wait_for_file(&work.join("new-started"), Duration::from_secs(5));
        wait_for_runtime_info(&runtime, Duration::from_secs(2));
        thread::sleep(Duration::from_millis(150));
        assert!(
            !work.join("new-ready").exists(),
            "new instance must wait while the old JournalSession still holds instance.lock"
        );
        let during_handoff = JournalSession::open(
            data.join("journal.json"),
            LocalTimeZone::system(),
            Arc::new(Utc::now),
            false,
        );
        assert!(matches!(
            during_handoff,
            Err(desktodo_storage_json::SessionError::InstanceAlreadyRunning)
        ));

        let release_at = Instant::now();
        touch(&work.join("allow-journal-release"));
        wait_for_file(&work.join("new-ready"), Duration::from_secs(3));
        assert!(
            release_at.elapsed() < Duration::from_secs(3),
            "new instance must finish takeover within the bounded handoff deadline"
        );
        let probe_new = JournalSession::open(
            data.join("journal.json"),
            LocalTimeZone::system(),
            Arc::new(Utc::now),
            false,
        );
        assert!(
            matches!(
                probe_new,
                Err(desktodo_storage_json::SessionError::InstanceAlreadyRunning)
            ),
            "only one writable session may exist after takeover"
        );

        touch(&work.join("new-finish"));
        wait_for_file(&work.join("new-finished"), Duration::from_secs(5));
        let old_output = wait_child(old, "old helper");
        assert_helper_success(&old_output, "old helper");
        let new_output = wait_child(new, "new helper");
        assert_helper_success(&new_output, "new helper");

        let runtime_entries: Vec<PathBuf> = fs::read_dir(&runtime)
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .collect();
        assert!(
            runtime_entries
                .iter()
                .all(|path| path.extension().is_none_or(|ext| ext != "json")),
            "instance info marker must be cleaned up after exit"
        );
        let lock_path = runtime_entries
            .iter()
            .find(|path| path.extension().is_some_and(|ext| ext == "lock"))
            .expect("runtime lock file remains on disk");
        let lock_file = fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(lock_path)
            .unwrap();
        assert!(
            fs4::FileExt::try_lock(&lock_file).is_ok(),
            "runtime lock must be acquirable by later instances"
        );
        drop(lock_file);

        let reopened = JournalSession::open(
            data.join("journal.json"),
            LocalTimeZone::system(),
            Arc::new(Utc::now),
            false,
        )
        .unwrap();
        assert!(reopened.has_instance_lock());
        assert_eq!(fs::read(data.join("journal.json")).unwrap(), journal_bytes);
        drop(reopened);
    }
}
