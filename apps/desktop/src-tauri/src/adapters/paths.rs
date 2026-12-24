use std::io;
use std::path::PathBuf;

/// The standalone Tauri app always uses its own application-data directory
/// (`com.desktodo.tauri`) unless explicitly pointed at a test directory via
/// `DESKTODO_TAURI_DATA_DIR`. It never resolves or writes the Swift app's
/// `DeskTodo` directory.
const SAMPLE_JOURNAL: &str = include_str!("../../../../../fixtures/journal/v1-full.json");

pub fn resolve_data_directory(app_data_dir: PathBuf) -> Result<PathBuf, String> {
    let override_dir =
        std::env::var_os("DESKTODO_TAURI_DATA_DIR").filter(|value| !value.is_empty());
    resolve_data_directory_with_override(app_data_dir, override_dir.map(PathBuf::from))
}

pub fn resolve_data_directory_with_override(
    app_data_dir: PathBuf,
    override_dir: Option<PathBuf>,
) -> Result<PathBuf, String> {
    let (directory, seed_sample) = match override_dir {
        Some(directory) => (directory, false),
        None => (app_data_dir, true),
    };
    std::fs::create_dir_all(&directory).map_err(|error| error.to_string())?;
    let journal = directory.join("journal.json");
    if seed_sample && !journal.exists() {
        // Seed only the Tauri-owned independent test data directory so the
        // read-only preview has a test journal to display on first launch.
        std::fs::write(&journal, SAMPLE_JOURNAL).map_err(|error| error.to_string())?;
    }
    Ok(directory)
}

pub(crate) fn io_error(error: String) -> io::Error {
    io::Error::other(error)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn override_directory_is_used_without_seeding_sample() {
        let root =
            std::env::temp_dir().join(format!("desktodo-paths-override-{}", uuid_like_suffix()));
        let override_dir = root.join("custom");
        let resolved =
            resolve_data_directory_with_override(root.join("default"), Some(override_dir.clone()))
                .unwrap();
        assert_eq!(resolved, override_dir);
        assert!(!resolved.join("journal.json").exists());
        assert!(!root.join("default").exists());
        std::fs::remove_dir_all(root).ok();
    }

    #[test]
    fn default_tauri_directory_is_seeded_once_with_sample_journal() {
        let root =
            std::env::temp_dir().join(format!("desktodo-paths-default-{}", uuid_like_suffix()));
        let app_dir = root.join("com.desktodo.tauri");
        let resolved = resolve_data_directory_with_override(app_dir.clone(), None).unwrap();
        assert_eq!(resolved, app_dir);
        let journal = resolved.join("journal.json");
        assert!(journal.exists());
        let first = std::fs::read(&journal).unwrap();
        let marker = first.clone();
        resolve_data_directory_with_override(app_dir.clone(), None).unwrap();
        assert_eq!(std::fs::read(&journal).unwrap(), marker);
        assert!(!journal
            .to_string_lossy()
            .contains("Application Support/DeskTodo/"));
        std::fs::remove_dir_all(root).ok();
    }

    fn uuid_like_suffix() -> u128 {
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|duration| duration.as_nanos())
            .unwrap_or(0)
    }
}
