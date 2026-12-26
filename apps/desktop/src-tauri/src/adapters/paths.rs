use desktodo_storage_json::DataMode;
use std::collections::VecDeque;
use std::ffi::OsStr;
use std::fs;
use std::io;
use std::path::{Component, Path, PathBuf};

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
    pub settings_path: Option<PathBuf>,
    pub read_only: bool,
    pub seed_sample: bool,
    pub use_instance_lock: bool,
}

#[derive(Clone, Debug)]
enum PathStep {
    Prefix(std::ffi::OsString),
    Root,
    Parent,
    Normal(std::ffi::OsString),
}

fn push_steps(steps: &mut VecDeque<PathStep>, path: &Path) {
    let mut parsed: Vec<PathStep> = path
        .components()
        .filter_map(|component| match component {
            Component::Prefix(prefix) => Some(PathStep::Prefix(prefix.as_os_str().to_os_string())),
            Component::RootDir => Some(PathStep::Root),
            Component::ParentDir => Some(PathStep::Parent),
            Component::Normal(part) => Some(PathStep::Normal(part.to_os_string())),
            Component::CurDir => None,
        })
        .collect();
    parsed.reverse();
    for step in parsed {
        steps.push_front(step);
    }
}

/// Resolves an absolute path left-to-right, following symlinks at the moment
/// each component is visited, including symlinks that are not dangling and
/// components that do not exist yet. Processing `..` only after resolving
/// earlier components prevents a symlink plus `..` from aliasing another path.
fn normalize_path(path: &Path) -> PathBuf {
    let absolute = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir().unwrap_or_default().join(path)
    };
    let mut steps = VecDeque::new();
    push_steps(&mut steps, &absolute);
    let mut resolved = PathBuf::new();
    let mut rooted = false;
    let mut symlink_hops = 0usize;
    while let Some(step) = steps.pop_front() {
        match step {
            PathStep::Prefix(prefix) => {
                resolved.push(prefix);
            }
            PathStep::Root => {
                resolved.push(Component::RootDir.as_os_str());
                rooted = true;
            }
            PathStep::Parent => {
                if rooted {
                    let _ = resolved.pop();
                } else {
                    resolved.push("..");
                }
            }
            PathStep::Normal(part) => {
                let candidate = resolved.join(&part);
                match fs::symlink_metadata(&candidate) {
                    Ok(metadata) if metadata.file_type().is_symlink() && symlink_hops < 40 => {
                        symlink_hops += 1;
                        match fs::read_link(&candidate) {
                            Ok(target) => {
                                if target.is_absolute() {
                                    resolved.clear();
                                    rooted = false;
                                }
                                push_steps(&mut steps, &target);
                            }
                            Err(_) => {
                                resolved.push(part);
                            }
                        }
                    }
                    Ok(_) => {
                        if let Ok(canonical) = fs::canonicalize(&candidate) {
                            resolved = canonical;
                            rooted = resolved.has_root();
                        } else {
                            resolved.push(part);
                        }
                    }
                    Err(_) => {
                        resolved.push(part);
                    }
                }
            }
        }
    }
    resolved
}

pub(crate) fn path_key(path: &Path) -> String {
    let normalized = normalize_path(path);
    let mut text = normalized.to_string_lossy().replace('\\', "/");
    if let Some(stripped) = text.strip_prefix("//?/") {
        text = stripped.to_string();
    }
    if cfg!(windows) {
        text = text.to_ascii_lowercase();
    }
    while text.len() > 1
        && text.ends_with('/')
        && !(cfg!(windows) && text.len() == 3 && text.ends_with(":/"))
    {
        text.pop();
    }
    text
}

pub(crate) fn is_same_or_inside(candidate: &str, protected: &str) -> bool {
    if candidate == protected {
        return true;
    }
    if protected.ends_with('/') {
        candidate.starts_with(protected)
    } else {
        candidate
            .strip_prefix(protected)
            .is_some_and(|rest| rest.starts_with('/'))
    }
}

pub(crate) fn directory_path_is_outside_preview(path: &Path, preview_root: &Path) -> bool {
    !is_same_or_inside(&path_key(path), &path_key(preview_root))
}

/// Linux/Windows WebView default user-data roots, chosen before the main
/// WebView is created. Writable modes keep the platform default unchanged.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum WebViewPlatform {
    WindowsLinux,
    MacOs,
}

pub(crate) const CURRENT_WEBVIEW_PLATFORM: WebViewPlatform =
    if cfg!(any(target_os = "windows", target_os = "linux")) {
        WebViewPlatform::WindowsLinux
    } else {
        WebViewPlatform::MacOs
    };

#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) enum WebViewStoragePlan {
    /// Leave the platform default in place (all writable modes).
    Default,
    /// macOS WKWebView non-persistent data store: no on-disk WebView profile
    /// or cache is created for a read-only preview.
    IncognitoDefault,
    /// Windows/Linux read-only previews explicitly place the WebView profile
    /// outside the preview tree and run in private/incognito mode.
    Explicit {
        data_directory: PathBuf,
        incognito: bool,
    },
}

fn preview_scope_hash(preview_root: &Path) -> String {
    let hash = fnv1a64(path_key(preview_root).as_bytes());
    format!("{hash:016x}")
}

/// A WebView data directory must be disjoint from the preview tree in both
/// directions: the WebView creates nested profile/cache files below its
/// chosen root, so a candidate that contains the preview is just as unsafe
/// as one contained by the preview. The final path is resolved through all
/// existing symlinks and aliases before this check.
fn webview_candidate_is_safe(candidate: &Path, preview_root: &Path) -> bool {
    let candidate_key = path_key(candidate);
    let preview_key = path_key(preview_root);
    if is_same_or_inside(&candidate_key, &preview_key)
        || is_same_or_inside(&preview_key, &candidate_key)
    {
        return false;
    }
    match fs::symlink_metadata(candidate) {
        Ok(metadata) if metadata.file_type().is_symlink() => {
            fs::metadata(candidate).is_ok_and(|target| target.is_dir())
        }
        Ok(metadata) => metadata.is_dir(),
        Err(error) if error.kind() == io::ErrorKind::NotFound => true,
        Err(_) => false,
    }
}

/// Resolves the WebView storage plan before any window/WebView is created.
/// Pure inspection: it never creates directories or marker files.
pub(crate) fn resolve_webview_storage_plan(
    read_only: bool,
    preview_scope: Option<&Path>,
    platform: WebViewPlatform,
    default_app_local_data_dir: Option<&Path>,
    private_root: &Path,
    temp_root: &Path,
) -> Result<WebViewStoragePlan, String> {
    if !read_only {
        return Ok(WebViewStoragePlan::Default);
    }
    let Some(preview) = preview_scope else {
        return Ok(WebViewStoragePlan::Default);
    };
    match platform {
        WebViewPlatform::MacOs => Ok(WebViewStoragePlan::IncognitoDefault),
        WebViewPlatform::WindowsLinux => {
            let hash = preview_scope_hash(preview);
            let mut candidates: Vec<(&str, PathBuf)> = Vec::new();
            if let Some(default_dir) = default_app_local_data_dir {
                candidates.push(("平台默认目录", default_dir.to_path_buf()));
            }
            candidates.push((
                "用户私有目录",
                private_root
                    .join("webview-readonly")
                    .join(format!("preview-{hash}")),
            ));
            candidates.push((
                "临时目录",
                temp_root
                    .join("webview-readonly")
                    .join(format!("preview-{hash}")),
            ));
            for (_, candidate) in &candidates {
                if webview_candidate_is_safe(candidate, preview) {
                    return Ok(WebViewStoragePlan::Explicit {
                        data_directory: candidate.clone(),
                        incognito: true,
                    });
                }
            }
            let attempted = candidates
                .iter()
                .map(|(label, candidate)| format!("{label} {}", candidate.display()))
                .collect::<Vec<_>>()
                .join("；");
            Err(format!(
                "只读预览无法安全创建 WebView：所有候选 WebView 数据目录都位于预览范围内或不可用（{attempted}）"
            ))
        }
    }
}

/// Settings writes must judge the directory that actually holds the temporary
/// file and the final directory entry being replaced. A symlinked settings
/// path is never overwritten (neither the link nor its target may change),
/// and unresolved paths are treated as unsafe rather than guessed.
pub(crate) fn settings_path_is_outside_preview(path: &Path, preview_root: &Path) -> bool {
    let absolute = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir().unwrap_or_default().join(path)
    };
    let Some(file_name) = absolute.file_name() else {
        return false;
    };
    if file_name == "." || file_name == ".." {
        return false;
    }
    let Some(parent) = absolute.parent() else {
        return false;
    };
    let resolved_parent = normalize_path(parent);
    let parent_key = path_key(&resolved_parent);
    let preview_key = path_key(preview_root);
    if is_same_or_inside(&parent_key, &preview_key) {
        return false;
    }
    let entry = resolved_parent.join(file_name);
    match fs::symlink_metadata(&entry) {
        Ok(metadata) if metadata.file_type().is_symlink() => false,
        Ok(_) => true,
        Err(error) if error.kind() == io::ErrorKind::NotFound => true,
        Err(_) => false,
    }
}

/// Swift's user data directories are never valid test targets. The paths are
/// constructed from the platform's standard data location without reading or
/// creating any real Swift journal data.
fn swift_data_directories() -> Vec<PathBuf> {
    let home = std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from);
    let mut roots: Vec<PathBuf> = Vec::new();
    #[cfg(target_os = "macos")]
    if let Some(home) = &home {
        roots.push(home.join("Library/Application Support"));
    }
    #[cfg(windows)]
    {
        if let Some(appdata) = std::env::var_os("APPDATA") {
            roots.push(PathBuf::from(appdata));
        }
        if let Some(home) = &home {
            roots.push(home.join("AppData/Roaming"));
        }
    }
    #[cfg(not(any(target_os = "macos", windows)))]
    {
        if let Some(xdg) = std::env::var_os("XDG_DATA_HOME") {
            roots.push(PathBuf::from(xdg));
        }
        if let Some(home) = &home {
            roots.push(home.join(".local/share"));
        }
    }
    let mut directories = Vec::new();
    for root in roots {
        directories.push(root.join("DeskTodo"));
        directories.push(root.join("DeskTodo-Demo"));
    }
    directories
}

fn protected_test_directories(app_data_dir: &Path) -> Vec<PathBuf> {
    let mut protected = vec![app_data_dir.to_path_buf(), demo_directory(app_data_dir)];
    protected.extend(swift_data_directories());
    protected
}

fn ensure_safe_test_directory(directory: &Path, app_data_dir: &Path) -> Result<(), String> {
    let candidate = path_key(directory);
    for protected in protected_test_directories(app_data_dir) {
        let protected_key = path_key(&protected);
        if is_same_or_inside(&candidate, &protected_key) {
            return Err(format!(
                "test 模式数据目录不得指向 Swift 或 Tauri 数据目录：{}",
                directory.display()
            ));
        }
    }
    Ok(())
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

fn fnv1a64(bytes: &[u8]) -> u64 {
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in bytes {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(0x100000001b3);
    }
    hash
}

/// Chooses a per-preview settings filename outside the preview directory.
/// The hash of the canonical preview path keeps different read-only preview
/// instances from overwriting each other, including when directory aliases
/// point at the same target. Returns `None` when the preview directory covers
/// every candidate root, in which case settings stay memory-only.
fn choose_readonly_settings_path(
    app_data_dir: &Path,
    preview_dir: &Path,
    fallback_roots: &[PathBuf],
) -> Option<PathBuf> {
    let preview_key = path_key(preview_dir);
    let hash = fnv1a64(preview_key.as_bytes());
    let file_name = format!("readonly-preview-settings-{hash:016x}.json");
    let mut candidates = vec![app_data_dir.join(&file_name)];
    candidates.extend(fallback_roots.iter().map(|root| root.join(&file_name)));
    candidates
        .into_iter()
        .find(|candidate| settings_path_is_outside_preview(candidate, preview_dir))
}

impl DataPlan {
    fn for_directory(
        mode: DataMode,
        directory: PathBuf,
        seed_sample: bool,
        use_instance_lock: bool,
    ) -> Self {
        let journal_path = directory.join("journal.json");
        let settings_path = Some(directory.join("settings.json"));
        Self {
            mode,
            directory,
            journal_path,
            settings_path,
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
                ensure_safe_test_directory(&directory, &app_data_dir)?;
                Ok(Self::for_directory(mode, directory, false, true))
            }
            DataMode::ReadOnlyPreview => {
                let directory = explicit_dir.ok_or_else(|| {
                    "readonly 预览模式需要设置 DESKTODO_TAURI_DATA_DIR 指向只读日志目录".to_string()
                })?;
                let mut plan = Self::for_directory(mode, directory.clone(), false, false);
                // Preview windows may point at an arbitrary read-only folder,
                // including a path that aliases or contains the app data
                // directory. Pick a per-preview file outside that folder (or
                // become memory-only if every candidate is covered).
                plan.settings_path = choose_readonly_settings_path(
                    &app_data_dir,
                    &directory,
                    &[
                        crate::secure_fs::user_private_readonly_settings_dir(),
                        crate::secure_fs::user_private_temp_root().join("readonly-settings"),
                    ],
                );
                Ok(plan)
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

    /// Prepare writable data directories without importing any sample data.
    /// Demo sample seeding is separate and must run only after the writable
    /// `JournalSession` has acquired its instance lock. Read-only preview
    /// never creates directories, files, locks or backups.
    /// Stable mode name used to isolate single-instance keys per data mode.
    /// Stable mode name used to isolate single-instance keys per data mode.
    pub fn mode_key(&self) -> &'static str {
        match self.mode {
            DataMode::Production => "production",
            DataMode::Demo => "demo",
            DataMode::Test => "test",
            DataMode::ReadOnlyPreview => "readonly",
        }
    }

    pub fn preview_scope(&self) -> Option<PathBuf> {
        self.read_only.then(|| self.directory.clone())
    }

    pub fn prepare(&self) -> Result<(), String> {
        if self.read_only {
            return Ok(());
        }
        fs::create_dir_all(&self.directory).map_err(|error| error.to_string())?;
        Ok(())
    }

    /// Seeds the demo journal once the session holds its instance lock.
    pub fn seed_sample_if_needed(&self) -> Result<(), String> {
        if self.read_only || !self.seed_sample || self.journal_path.exists() {
            return Ok(());
        }
        fs::write(&self.journal_path, SAMPLE_JOURNAL).map_err(|error| error.to_string())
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
        assert_eq!(
            plan.settings_path.as_deref(),
            Some(app_dir.join("settings.json").as_path())
        );
        assert_ne!(
            plan.settings_path.as_deref(),
            Some(plan.journal_path.as_path())
        );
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
        assert!(
            !demo.journal_path.exists(),
            "prepare must not seed before the instance lock is held"
        );
        let session = desktodo_storage_json::JournalSession::open(
            &demo.journal_path,
            desktodo_core::LocalTimeZone::system(),
            std::sync::Arc::new(chrono::Utc::now),
            false,
        )
        .unwrap();
        assert!(matches!(
            desktodo_storage_json::JournalSession::open(
                &demo.journal_path,
                desktodo_core::LocalTimeZone::system(),
                std::sync::Arc::new(chrono::Utc::now),
                false,
            ),
            Err(desktodo_storage_json::SessionError::InstanceAlreadyRunning)
        ));
        demo.seed_sample_if_needed().unwrap();
        assert_eq!(
            fs::read_to_string(&demo.journal_path).unwrap(),
            SAMPLE_JOURNAL
        );
        assert!(!production.journal_path.exists());
        drop(session);

        fs::write(&demo.journal_path, "{\"custom\":true}").unwrap();
        let session = desktodo_storage_json::JournalSession::open(
            &demo.journal_path,
            desktodo_core::LocalTimeZone::system(),
            std::sync::Arc::new(chrono::Utc::now),
            false,
        )
        .unwrap();
        demo.prepare().unwrap();
        demo.seed_sample_if_needed().unwrap();
        assert_eq!(
            fs::read_to_string(&demo.journal_path).unwrap(),
            "{\"custom\":true}"
        );
        assert!(!production.journal_path.exists());
        drop(session);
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
        assert!(!plan
            .settings_path
            .as_ref()
            .is_some_and(|path| path.exists()));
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

    #[test]
    fn test_mode_rejects_swift_and_tauri_data_directories() {
        let root = temp_root("protected-test");
        let app_dir = root.join("com.desktodo.tauri");
        let demo_dir = demo_directory(&app_dir);
        let swift_dirs = swift_data_directories();

        for blocked in [
            app_dir.clone(),
            app_dir.join("nested"),
            demo_dir.clone(),
            demo_dir.join("nested"),
        ] {
            let result = DataPlan::resolve(app_dir.clone(), DataMode::Test, Some(blocked.clone()));
            assert!(result.is_err(), "test mode must reject {blocked:?}");
        }
        for swift_dir in &swift_dirs {
            for blocked in [swift_dir.clone(), swift_dir.join("nested")] {
                let result = DataPlan::resolve(app_dir.clone(), DataMode::Test, Some(blocked));
                assert!(
                    result.is_err(),
                    "test mode must reject Swift path {swift_dir:?}"
                );
            }
        }
        let via_parent = root
            .join("looks-safe")
            .join("..")
            .join("com.desktodo.tauri");
        assert!(
            DataPlan::resolve(app_dir.clone(), DataMode::Test, Some(via_parent)).is_err(),
            "lexical parent traversal must not bypass protection"
        );
        let sibling = root.join("custom-test");
        assert!(DataPlan::resolve(app_dir.clone(), DataMode::Test, Some(sibling)).is_ok());
        fs::remove_dir_all(root).ok();
    }

    #[cfg(unix)]
    #[test]
    fn test_mode_rejects_symlink_with_parent_traversal_aliasing_protected_directory() {
        use std::os::unix::fs::symlink;

        let root = temp_root("symlink-parent");
        let app_dir = root.join("app");
        let nested = app_dir.join("nested");
        let sibling = app_dir.join("sibling");
        fs::create_dir_all(&nested).unwrap();
        fs::create_dir_all(&sibling).unwrap();
        let link = root.join("link");
        symlink(&nested, &link).unwrap();

        let aliased = link.join("..").join("sibling");
        assert_eq!(
            normalize_path(&aliased),
            fs::canonicalize(&sibling).unwrap(),
            "symlink must resolve before the following `..` is applied"
        );
        assert!(
            DataPlan::resolve(app_dir.clone(), DataMode::Test, Some(aliased)).is_err(),
            "symlink followed by `..` must not bypass protected directory checks"
        );
        let parent_alias = link.join("..");
        assert!(
            DataPlan::resolve(app_dir.clone(), DataMode::Test, Some(parent_alias)).is_err(),
            "symlink followed by `..` must stay inside the protected tree"
        );
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn settings_file_is_separate_from_journal_and_not_created_on_prepare() {
        let root = temp_root("settings-separate");
        let app_dir = root.join("com.desktodo.tauri");
        let test_dir = root.join("isolated");
        let plan =
            DataPlan::resolve(app_dir.clone(), DataMode::Test, Some(test_dir.clone())).unwrap();
        assert_eq!(plan.journal_path, test_dir.join("journal.json"));
        assert_eq!(
            plan.settings_path.as_deref(),
            Some(test_dir.join("settings.json").as_path())
        );
        plan.prepare().unwrap();
        assert!(test_dir.is_dir());
        assert!(!plan.journal_path.exists());
        assert!(!plan
            .settings_path
            .as_ref()
            .is_some_and(|path| path.exists()));

        let preview_dir = root.join("preview");
        fs::create_dir_all(&preview_dir).unwrap();
        let readonly = DataPlan::resolve(
            app_dir.clone(),
            DataMode::ReadOnlyPreview,
            Some(preview_dir.clone()),
        )
        .unwrap();
        readonly.prepare().unwrap();
        let settings_path = readonly.settings_path.expect("safe readonly settings path");
        assert!(!settings_path.exists());
        assert!(!readonly.journal_path.exists());
        assert!(
            !settings_path.starts_with(&preview_dir),
            "readonly preview settings must never write into the preview folder"
        );
        assert!(settings_path.starts_with(&app_dir));
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn readonly_settings_avoid_overlapping_aliased_and_ancestor_preview_paths() {
        let root = temp_root("readonly-overlap");
        let app_dir = root.join("com.desktodo.tauri");
        fs::create_dir_all(&app_dir).unwrap();
        let fallback = root.join("fallback-outside");

        // Preview directory is exactly the app data directory.
        let same = DataPlan::resolve(
            app_dir.clone(),
            DataMode::ReadOnlyPreview,
            Some(app_dir.clone()),
        )
        .unwrap();
        let same_path = same.settings_path.expect("fallback settings path");
        assert!(!is_same_or_inside(
            &path_key(&same_path),
            &path_key(&app_dir)
        ));

        // App data directory is a child of the preview directory.
        let parent_preview = root.clone();
        let inside = DataPlan::resolve(
            app_dir.clone(),
            DataMode::ReadOnlyPreview,
            Some(parent_preview.clone()),
        )
        .unwrap();
        let inside_path = inside.settings_path.expect("fallback settings path");
        assert!(!is_same_or_inside(
            &path_key(&inside_path),
            &path_key(&parent_preview)
        ));

        // Preview directory is a child of the app data directory: settings
        // must stay outside that child folder but can use app data root.
        let child_preview = app_dir.join("preview");
        fs::create_dir_all(&child_preview).unwrap();
        let child = DataPlan::resolve(
            app_dir.clone(),
            DataMode::ReadOnlyPreview,
            Some(child_preview.clone()),
        )
        .unwrap();
        let child_path = child.settings_path.clone().expect("app data settings path");
        assert!(!is_same_or_inside(
            &path_key(&child_path),
            &path_key(&child_preview)
        ));
        assert!(child_path.starts_with(&app_dir));

        #[cfg(unix)]
        {
            use std::os::unix::fs::symlink;
            let alias = root.join("preview-alias");
            symlink(&child_preview, &alias).unwrap();
            let aliased =
                DataPlan::resolve(app_dir.clone(), DataMode::ReadOnlyPreview, Some(alias)).unwrap();
            assert_eq!(
                aliased.settings_path, child.settings_path,
                "aliases of one preview directory must share one canonical settings path"
            );
            let other_dir = root.join("preview-other");
            fs::create_dir_all(&other_dir).unwrap();
            let other =
                DataPlan::resolve(app_dir.clone(), DataMode::ReadOnlyPreview, Some(other_dir))
                    .unwrap();
            assert_ne!(
                other.settings_path, child.settings_path,
                "different readonly previews must not overwrite one another's settings"
            );
        }

        // Pure candidate selection falls back in order and degrades to
        // memory-only when the preview directory covers every location.
        let candidate =
            choose_readonly_settings_path(&app_dir, &app_dir, std::slice::from_ref(&fallback))
                .unwrap();
        assert!(candidate.starts_with(&fallback));
        assert_eq!(
            choose_readonly_settings_path(&app_dir, &root, std::slice::from_ref(&fallback)),
            None
        );
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn readonly_settings_path_selection_handles_roots_same_dir_all_covered_aliases_and_missing_paths(
    ) {
        let root = temp_root("readonly-path-matrix");
        let app_dir = root.join("app-missing");
        let fallback = root.join("fallback-missing");

        #[cfg(unix)]
        {
            assert_eq!(
                choose_readonly_settings_path(
                    &app_dir,
                    Path::new("/"),
                    std::slice::from_ref(&fallback)
                ),
                None,
                "a volume-root preview covers every absolute candidate path"
            );
            assert!(
                is_same_or_inside(
                    &path_key(&app_dir.join("settings.json")),
                    &path_key(Path::new("/"))
                ),
                "volume root must contain descendants in path judgments"
            );
        }

        // Final candidate path is missing as well as its parent; the preview
        // is a missing sibling outside that parent, so the settings path is
        // still provably outside the preview scope.
        let missing_preview = root.join("preview-missing");
        let selected = choose_readonly_settings_path(
            &app_dir,
            &missing_preview,
            std::slice::from_ref(&fallback),
        )
        .expect("missing final path outside missing preview must be selectable");
        assert!(selected.starts_with(&app_dir));
        assert!(!selected.exists());
        assert_eq!(
            choose_readonly_settings_path(&app_dir, &root, &[app_dir.clone(), fallback.clone()]),
            None,
            "preview containing all candidate roots degrades to memory-only"
        );

        fs::create_dir_all(&app_dir).unwrap();
        fs::create_dir_all(&fallback).unwrap();
        let same_dir =
            choose_readonly_settings_path(&app_dir, &app_dir, std::slice::from_ref(&fallback))
                .expect("fallback outside preview");
        assert!(same_dir.starts_with(&fallback));
        assert!(!settings_path_is_outside_preview(
            &app_dir.join("settings.json"),
            &app_dir
        ));

        #[cfg(unix)]
        {
            use std::os::unix::fs::symlink;
            let alias = root.join("preview-alias");
            symlink(&app_dir, &alias).unwrap();
            let aliased =
                choose_readonly_settings_path(&app_dir, &alias, std::slice::from_ref(&fallback))
                    .expect("alias must behave like the preview directory");
            assert_eq!(aliased, same_dir);
            let target = root.join("outside-target.json");
            fs::write(&target, b"keep").unwrap();
            let hash = fnv1a64(path_key(&missing_preview).as_bytes());
            let linked_settings =
                app_dir.join(format!("readonly-preview-settings-{hash:016x}.json"));
            symlink(&target, &linked_settings).unwrap();
            let after_link = choose_readonly_settings_path(
                &app_dir,
                &missing_preview,
                std::slice::from_ref(&fallback),
            )
            .expect("symlinked final settings path must be skipped");
            assert!(
                after_link.starts_with(&fallback),
                "a symlinked settings entry must not be selected for replacement"
            );
            assert!(!settings_path_is_outside_preview(
                &linked_settings,
                &missing_preview
            ));
        }

        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn readonly_webview_storage_selects_safe_directory_when_default_is_inside_preview() {
        let root = temp_root("webview-default-inside");
        let preview = root.join("preview");
        fs::create_dir_all(&preview).unwrap();
        fs::write(preview.join("marker.txt"), b"preview-marker").unwrap();
        // The default WebView data directory is inside preview and missing.
        let default_dir = preview.join("data").join("com.desktodo.tauri");
        let private_root = root.join("private");
        let temp_root = root.join("temp");
        let before = fs::read_dir(&preview).unwrap().count();

        let plan = resolve_webview_storage_plan(
            true,
            Some(&preview),
            WebViewPlatform::WindowsLinux,
            Some(&default_dir),
            &private_root,
            &temp_root,
        )
        .unwrap();
        let WebViewStoragePlan::Explicit {
            data_directory,
            incognito,
        } = plan
        else {
            panic!("Windows/Linux read-only preview requires an explicit safe data directory");
        };
        assert!(incognito);
        assert!(
            !is_same_or_inside(&path_key(&data_directory), &path_key(&preview))
                && !is_same_or_inside(&path_key(&preview), &path_key(&data_directory)),
            "selected WebView directory must be disjoint from preview"
        );
        assert!(
            !default_dir.exists(),
            "resolving the plan must not create the default WebView directory"
        );
        assert!(
            !data_directory.exists(),
            "resolving the plan must not create any WebView directory"
        );
        assert_eq!(fs::read_dir(&preview).unwrap().count(), before);
        assert_eq!(
            fs::read(preview.join("marker.txt")).unwrap(),
            b"preview-marker"
        );
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn readonly_webview_storage_rejects_existing_and_aliased_paths_inside_preview() {
        #[cfg(unix)]
        use std::os::unix::fs::symlink;
        let root = temp_root("webview-alias");
        let preview = root.join("preview");
        fs::create_dir_all(preview.join("data/default-webview")).unwrap();
        fs::write(
            preview.join("data/default-webview/Local State"),
            b"existing",
        )
        .unwrap();
        let default_dir = preview.join("data/default-webview");
        let private_root = root.join("private");
        let temp_root = root.join("temp");

        // Existing default directory inside preview is rejected.
        let plan = resolve_webview_storage_plan(
            true,
            Some(&preview),
            WebViewPlatform::WindowsLinux,
            Some(&default_dir),
            &private_root,
            &temp_root,
        )
        .unwrap();
        let WebViewStoragePlan::Explicit { data_directory, .. } = plan else {
            panic!("expected safe explicit WebView storage");
        };
        assert!(!is_same_or_inside(
            &path_key(&data_directory),
            &path_key(&preview)
        ));

        // A path outside preview whose final symlink resolves into preview
        // must be rejected as well (and a preview alias must behave the same).
        let linked_default = root.join("linked-default");
        #[cfg(unix)]
        {
            symlink(&default_dir, &linked_default).unwrap();
            let linked = resolve_webview_storage_plan(
                true,
                Some(&preview),
                WebViewPlatform::WindowsLinux,
                Some(&linked_default),
                &private_root,
                &temp_root,
            )
            .unwrap();
            let WebViewStoragePlan::Explicit {
                data_directory: linked_dir,
                ..
            } = linked
            else {
                panic!("expected safe explicit WebView storage");
            };
            assert_ne!(linked_dir, linked_default);
            assert!(!is_same_or_inside(
                &path_key(&linked_dir),
                &path_key(&preview)
            ));

            let preview_alias = root.join("preview-alias");
            symlink(&preview, &preview_alias).unwrap();
            let aliased = resolve_webview_storage_plan(
                true,
                Some(&preview_alias),
                WebViewPlatform::WindowsLinux,
                Some(&default_dir),
                &private_root,
                &temp_root,
            )
            .unwrap();
            assert_eq!(
                aliased,
                resolve_webview_storage_plan(
                    true,
                    Some(&preview),
                    WebViewPlatform::WindowsLinux,
                    Some(&default_dir),
                    &private_root,
                    &temp_root,
                )
                .unwrap(),
                "preview aliases must select the same isolated WebView storage"
            );
        }
        assert_eq!(
            fs::read(preview.join("data/default-webview/Local State")).unwrap(),
            b"existing"
        );
        assert!(
            !linked_default.exists() || fs::symlink_metadata(&linked_default).is_ok(),
            "planning must not replace the alias or write through it"
        );
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn readonly_webview_storage_fails_before_creating_when_every_candidate_is_covered() {
        let root = temp_root("webview-all-covered");
        fs::create_dir_all(&root).unwrap();
        fs::write(root.join("marker.txt"), b"keep").unwrap();
        let before = fs::read_dir(&root).unwrap().count();
        let default_dir = root.join("data/default-webview");
        let private_root = root.join("private");
        let temp_root = root.join("temp");
        let error = resolve_webview_storage_plan(
            true,
            Some(&root),
            WebViewPlatform::WindowsLinux,
            Some(&default_dir),
            &private_root,
            &temp_root,
        )
        .unwrap_err();
        assert!(error.contains("无法安全创建 WebView"), "{error}");
        assert!(!default_dir.exists());
        assert!(!private_root.exists());
        assert!(!temp_root.exists());
        assert_eq!(fs::read_dir(&root).unwrap().count(), before);
        assert_eq!(fs::read(root.join("marker.txt")).unwrap(), b"keep");
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn readonly_webview_storage_uses_verified_platform_policy_and_writable_keeps_default() {
        let root = temp_root("webview-policies");
        fs::create_dir_all(&root).unwrap();
        let writable = resolve_webview_storage_plan(
            false,
            None,
            WebViewPlatform::WindowsLinux,
            Some(&root),
            &root,
            &root,
        )
        .unwrap();
        assert_eq!(writable, WebViewStoragePlan::Default);
        let mac_preview = root.join("preview");
        fs::create_dir_all(&mac_preview).unwrap();
        let mac = resolve_webview_storage_plan(
            true,
            Some(&mac_preview),
            WebViewPlatform::MacOs,
            Some(&mac_preview),
            &mac_preview,
            &mac_preview,
        )
        .unwrap();
        assert_eq!(mac, WebViewStoragePlan::IncognitoDefault);
        fs::remove_dir_all(root).ok();
    }
}
