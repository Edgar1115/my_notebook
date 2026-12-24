use crate::AppState;
use desktodo_contracts::JournalSnapshot;
use desktodo_storage_json::JournalStore;
use tauri::State;

/// Read-only command used by the minimal stage 1 preview. There are deliberately
/// no mutation commands in the Tauri shell yet.
#[tauri::command]
pub fn get_journal_snapshot(state: State<'_, AppState>) -> Result<JournalSnapshot, String> {
    let journal_path = state.data_directory.join("journal.json");
    let mut store = JournalStore::new(journal_path);
    store.load();
    Ok(JournalSnapshot::from_store(&store, &state.data_directory))
}
