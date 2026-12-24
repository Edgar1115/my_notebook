use crate::AppState;
use desktodo_contracts::JournalSnapshot;
use tauri::State;

/// Read-only command used by the preview shell. Formal mutation commands are
/// deliberately not registered in stage 2.0 until write-safety tests pass and
/// are verified before UI editing features land.
#[tauri::command]
pub fn get_journal_snapshot(state: State<'_, AppState>) -> Result<JournalSnapshot, String> {
    let data_directory = state.data_directory.clone();
    let mode = state.data_mode;
    state
        .session
        .snapshot(|store| JournalSnapshot::from_store_with_mode(store, &data_directory, mode))
        .map_err(|error| error.to_string())
}
