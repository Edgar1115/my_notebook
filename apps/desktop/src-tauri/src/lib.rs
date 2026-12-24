pub mod adapters;
pub mod commands;

use chrono::Utc;
use desktodo_core::LocalTimeZone;
use desktodo_storage_json::{DataMode, JournalSession};
use std::path::PathBuf;
use std::sync::Arc;
use tauri::Manager;

pub struct AppState {
    pub session: Arc<JournalSession>,
    pub data_directory: PathBuf,
    pub data_mode: DataMode,
    pub read_only: bool,
}

pub fn run() {
    tauri::Builder::default()
        .setup(|app| {
            let app_data_dir = app.path().app_data_dir()?;
            let plan = adapters::paths::DataPlan::from_environment(app_data_dir)
                .map_err(adapters::paths::io_error)?;
            plan.prepare().map_err(adapters::paths::io_error)?;
            let session = JournalSession::open(
                &plan.journal_path,
                LocalTimeZone::system(),
                Arc::new(Utc::now),
                plan.read_only,
            )
            .map_err(|error| adapters::paths::io_error(error.to_string()))?;
            plan.seed_sample_if_needed()
                .map_err(adapters::paths::io_error)?;
            session
                .load()
                .map_err(|error| adapters::paths::io_error(error.to_string()))?;
            app.manage(AppState {
                session: Arc::new(session),
                data_directory: plan.directory,
                data_mode: plan.mode,
                read_only: plan.read_only,
            });
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            commands::journal::get_journal_snapshot,
            commands::journal::reload_journal,
            commands::journal::retry_migration,
            commands::journal::add_rapid_entry,
            commands::journal::toggle_task_completion,
            commands::journal::delete_entry,
            commands::journal::shift_local_date
        ])
        .run(tauri::generate_context!())
        .expect("error while running DeskTodo Tauri preview");
}
