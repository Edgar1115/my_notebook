pub mod adapters;
pub mod commands;

use std::path::PathBuf;
use tauri::Manager;

pub struct AppState {
    pub data_directory: PathBuf,
}

pub fn run() {
    tauri::Builder::default()
        .setup(|app| {
            let app_data_dir = app.path().app_data_dir()?;
            let data_directory = adapters::paths::resolve_data_directory(app_data_dir)
                .map_err(adapters::paths::io_error)?;
            app.manage(AppState { data_directory });
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            commands::journal::get_journal_snapshot
        ])
        .run(tauri::generate_context!())
        .expect("error while running DeskTodo Tauri preview");
}
