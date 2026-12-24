use desktodo_storage_json::DataMode;
use std::ffi::OsStr;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

/// The Tauri app always owns its data directories and never resolves or
/// writes the Swift app's `~/Library/Application Support/DeskTodo` directory.
const SAMPLE_JOURNAL: &str = include_str!("../../../../../fixtures/journal/v1-full.json");
const MODE_ENV: &str = "DESKTODO_TAURI_MODE";
const DATA_DIR_ENV: &str = "DESKTODO_TAURI_DATA_DIR";

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DataPlan {
    pub mode: DataMode,
    pub directory: PathBuf,
    pub journal_path: PathBuf,
    pub read_only: bool,
    pub seed_sample: bool,
    pub use_instance_lock: bool,
}

fn demo_directory(app_data_dir: &Path) -> PathBuf {
    let name = app_data_dir
        .file_name()
        .and_then(OsStr::to_str)
        .filter(|value| !value.is_empty())
        .unwrap_or("com.desktodo.tauri");
    let demo_name = format!("{name}-demo");
    match app_data_dir.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent.join(demo_name),
        _ => PathBuf::from(demo_name),
    }
}

impl DataPlan {
    fn for_directory(
        mode: DataMode,
        directory: PathBuf,
        seed_sample: bool,
        use_instance_lock: bool,
    ) -> Self {
        let journal_path = directory.join("journal.json");
        Self {
            mode,
            directory,
            journal_path,
            read_only: mode.is_read_only(),
            seed_sample,
            use_instance_lock,
        }
    }

    pub fn resolve(
        app_data_dir: PathBuf,
        mode: DataMode,
        explicit_dir: Option<PathBuf>,
    ) -> Result<Self, String> {
        match mode {
            DataMode::Production => {
                if explicit_dir.is_some() {
                    return Err(
                        "正式数据模式不允许通过 DESKTODO_TAURI_DATA_DIR 重定向；请使用 test 或 readonly 模式"
                            .to_string(),
                    );
                }
                Ok(Self::for_directory(mode, app_data_dir, false, true))
            }
            DataMode::Demo => {
                if explicit_dir.is_some() {
                    return Err(
                        "Demo 模式使用独立的 -demo 数据目录，不允许指定 DESKTODO_TAURI_DATA_DIR"
                            .to_string(),
                    );
                }
                Ok(Self::for_directory(
                    mode,
                    demo_directory(&app_data_dir),
                    true,
                    true,
                ))
            }
            DataMode::Test => {
                let directory = explicit_dir.ok_or_else(|| {
                    "test 模式需要设置 DESKTODO_TAURI_DATA_DIR 指向独立测试目录".to_string()
                })?;
                Ok(Self::for_directory(mode, directory, false, true))
            }
            DataMode::ReadOnlyPreview => {
                let directory = explicit_dir.ok_or_else(|| {
                    "readonly 预览模式需要设置 DESKTODO_TAURI_DATA_DIR 指向只读日志目录".to_string()
                })?;
                Ok(Self::for_directory(mode, directory, false, false))
            }
        }
    }

    /// Pure environment-to-plan resolution, split out for deterministic tests.
    pub fn resolve_from_values(
        app_data_dir: PathBuf,
        mode_value: Option<&str>,
        explicit_dir: Option<PathBuf>,
    ) -> Result<Self, String> {
        let mode = match mode_value.map(str::trim).filter(|value| !value.is_empty()) {
            Some(raw) => DataMode::parse(raw)?,
            None if explicit_dir.is_some() => DataMode::Test,
            None => DataMode::Production,
        };
        Self::resolve(app_data_dir, mode, explicit_dir)
    }

    pub fn from_environment(app_data_dir: PathBuf) -> Result<Self, String> {
        let mode_value = std::env::var(MODE_ENV).ok();
        let explicit_dir = std::env::var_os(DATA_DIR_ENV)
            .filter(|value| !value.is_empty())
            .map(PathBuf::from);
        Self::resolve_from_values(app_data_dir, mode_value.as_deref(), explicit_dir)
    }

    /// Prepare writable data directories. Production never imports sample
    /// fixtures; only Demo seeds the sample journal once. Read-only preview
    /// never creates directories, files, locks or backups.
    pub fn prepare(&self) -> Result<(), String> {
        if self.read_only {
            return Ok(());
        }
        fs::create_dir_all(&self.directory).map_err(|error| error.to_string())?;
        if self.seed_sample && !self.journal_path.exists() {
            fs::write(&self.journal_path, SAMPLE_JOURNAL).map_err(|error| error.to_string())?;
        }
        Ok(())
    }
}

pub(crate) fn io_error(error: String) -> io::Error {
    io::Error::other(error)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_root(label: &str) -> PathBuf {
        let suffix = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|duration| duration.as_nanos())
            .unwrap_or(0);
        std::env::temp_dir().join(format!("desktodo-paths-{label}-{suffix}"))
    }

    #[test]
    fn production_uses_dedicated_directory_without_sample_import() {
        let root = temp_root("production");
        let app_dir = root.join("com.desktodo.tauri");
        let plan = DataPlan::resolve(app_dir.clone(), DataMode::Production, None).unwrap();
        assert_eq!(plan.mode, DataMode::Production);
        assert_eq!(plan.directory, app_dir);
        assert_eq!(plan.journal_path, app_dir.join("journal.json"));
        assert!(!plan.read_only);
        assert!(!plan.seed_sample);
        assert!(plan.use_instance_lock);
        plan.prepare().unwrap();
        assert!(plan.directory.is_dir());
        assert!(
            !plan.journal_path.exists(),
            "production must not auto-import sample journal"
        );
        assert!(!plan
            .directory
            .to_string_lossy()
            .contains("Application Support/DeskTodo/"));
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn demo_uses_separate_directory_and_seeds_sample_once() {
        let root = temp_root("demo");
        let app_dir = root.join("com.desktodo.tauri");
        let production = DataPlan::resolve(app_dir.clone(), DataMode::Production, None).unwrap();
        let demo = DataPlan::resolve(app_dir.clone(), DataMode::Demo, None).unwrap();
        assert_eq!(demo.mode, DataMode::Demo);
        assert_eq!(demo.directory, root.join("com.desktodo.tauri-demo"));
        assert_ne!(demo.directory, production.directory);
        assert!(demo.seed_sample);
        assert!(!demo.read_only);
        assert!(demo.use_instance_lock);
        demo.prepare().unwrap();
        assert_eq!(
            fs::read_to_string(&demo.journal_path).unwrap(),
            SAMPLE_JOURNAL
        );
        assert!(!production.journal_path.exists());

        fs::write(&demo.journal_path, "{\"custom\":true}").unwrap();
        demo.prepare().unwrap();
        assert_eq!(
            fs::read_to_string(&demo.journal_path).unwrap(),
            "{\"custom\":true}"
        );
        assert!(!production.journal_path.exists());
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn test_mode_requires_explicit_directory_and_does_not_seed() {
        let root = temp_root("test");
        let app_dir = root.join("com.desktodo.tauri");
        assert!(DataPlan::resolve(app_dir.clone(), DataMode::Test, None).is_err());
        let explicit = root.join("custom-test");
        let plan =
            DataPlan::resolve(app_dir.clone(), DataMode::Test, Some(explicit.clone())).unwrap();
        assert_eq!(plan.directory, explicit);
        assert!(!plan.read_only);
        assert!(!plan.seed_sample);
        assert!(plan.use_instance_lock);
        plan.prepare().unwrap();
        assert!(!plan.journal_path.exists());
        assert!(!app_dir.exists());
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn readonly_preview_never_creates_or_modifies_files() {
        let root = temp_root("readonly");
        let missing = root.join("preview-missing");
        let plan = DataPlan::resolve(
            root.join("default"),
            DataMode::ReadOnlyPreview,
            Some(missing.clone()),
        )
        .unwrap();
        assert_eq!(plan.mode, DataMode::ReadOnlyPreview);
        assert!(plan.read_only);
        assert!(!plan.seed_sample);
        assert!(!plan.use_instance_lock);
        plan.prepare().unwrap();
        assert!(
            !missing.exists(),
            "readonly preview must not create its directory"
        );
        assert!(!plan.journal_path.exists());

        let preview_dir = root.join("preview-existing");
        fs::create_dir_all(&preview_dir).unwrap();
        let journal = preview_dir.join("journal.json");
        let original = b"{\"version\":99}";
        fs::write(&journal, original).unwrap();
        let plan = DataPlan::resolve(
            root.join("default"),
            DataMode::ReadOnlyPreview,
            Some(preview_dir.clone()),
        )
        .unwrap();
        plan.prepare().unwrap();
        assert_eq!(fs::read(&journal).unwrap(), original);
        let files: Vec<_> = fs::read_dir(&preview_dir)
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .collect();
        assert_eq!(files, vec!["journal.json".to_string()]);
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn environment_mapping_keeps_modes_separated_and_rejects_mixed_settings() {
        let root = temp_root("env");
        let app_dir = root.join("com.desktodo.tauri");
        let explicit = root.join("explicit-test");

        let production = DataPlan::resolve_from_values(app_dir.clone(), None, None).unwrap();
        assert_eq!(production.mode, DataMode::Production);
        assert_eq!(production.directory, app_dir);

        let test =
            DataPlan::resolve_from_values(app_dir.clone(), None, Some(explicit.clone())).unwrap();
        assert_eq!(test.mode, DataMode::Test);
        assert_eq!(test.directory, explicit);

        let readonly = DataPlan::resolve_from_values(
            app_dir.clone(),
            Some("readonly"),
            Some(explicit.clone()),
        )
        .unwrap();
        assert_eq!(readonly.mode, DataMode::ReadOnlyPreview);
        assert!(readonly.read_only);

        let demo = DataPlan::resolve_from_values(app_dir.clone(), Some("demo"), None).unwrap();
        assert_eq!(demo.mode, DataMode::Demo);

        assert!(DataPlan::resolve_from_values(
            app_dir.clone(),
            Some("production"),
            Some(explicit.clone())
        )
        .is_err());
        assert!(DataPlan::resolve_from_values(
            app_dir.clone(),
            Some("demo"),
            Some(explicit.clone())
        )
        .is_err());
        assert!(DataPlan::resolve_from_values(app_dir.clone(), Some("test"), None).is_err());
        assert!(DataPlan::resolve_from_values(app_dir.clone(), Some("readonly"), None).is_err());
        assert!(DataPlan::resolve_from_values(app_dir, Some("unknown-mode"), None).is_err());
    }
}
