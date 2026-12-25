use desktodo_contracts::{AppearanceMode, DesktopSettingsView, WindowFrameState};
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use uuid::Uuid;

pub const FONT_SCALE_MIN: f64 = 0.75;
pub const FONT_SCALE_MAX: f64 = 2.0;
pub const FONT_SCALE_STEP: f64 = 0.05;
pub const FONT_SCALE_DEFAULT: f64 = 1.0;

/// Clamp to the 75%–200% range, snap to 5% steps and round to two decimals so
/// repeated writes stay stable instead of accumulating floating point drift.
pub fn normalize_font_scale(value: f64) -> f64 {
    if !value.is_finite() {
        return FONT_SCALE_DEFAULT;
    }
    let bounded = value.clamp(FONT_SCALE_MIN, FONT_SCALE_MAX);
    let stepped = (bounded / FONT_SCALE_STEP).round() * FONT_SCALE_STEP;
    ((stepped * 100.0).round() / 100.0).clamp(FONT_SCALE_MIN, FONT_SCALE_MAX)
}

pub fn font_scale_percent(value: f64) -> i32 {
    (normalize_font_scale(value) * 100.0).round() as i32
}

fn valid_scale_factor(value: f64) -> bool {
    value.is_finite() && (0.25..=8.0).contains(&value)
}

fn sanitize_frame(frame: Option<WindowFrameState>) -> Option<WindowFrameState> {
    frame.filter(|frame| {
        frame.x.is_finite()
            && frame.y.is_finite()
            && frame.width.is_finite()
            && frame.height.is_finite()
            && frame.width > 0.0
            && frame.height > 0.0
            && valid_scale_factor(frame.scale_factor)
    })
}

/// Appearance, window geometry and always-on-top state. Persisted separately
/// from `journal.json`, so appearance failures never block journal writes
/// and a protected journal never blocks window or appearance controls.
#[derive(Clone, Debug, PartialEq)]
pub struct AppSettings {
    pub frame: Option<WindowFrameState>,
    pub pinned: bool,
    pub font_scale: f64,
    pub appearance: AppearanceMode,
}

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            frame: None,
            pinned: false,
            font_scale: FONT_SCALE_DEFAULT,
            appearance: AppearanceMode::Paper,
        }
    }
}

impl AppSettings {
    pub fn normalize(&mut self) {
        self.frame = sanitize_frame(self.frame.take());
        self.font_scale = normalize_font_scale(self.font_scale);
    }

    pub fn view(
        &self,
        revision: u64,
        settings_error: Option<String>,
        tray_available: bool,
    ) -> DesktopSettingsView {
        let mut normalized = self.clone();
        normalized.normalize();
        DesktopSettingsView {
            frame: normalized.frame,
            pinned: normalized.pinned,
            font_scale: normalized.font_scale,
            appearance: normalized.appearance,
            tray_available,
            revision,
            settings_error,
        }
    }

    /// Field-level validation: valid fields survive a damaged sibling field,
    /// while corrupt JSON or wrong top-level shapes fall back to defaults.
    fn from_json_bytes(bytes: &[u8]) -> Self {
        let Ok(value) = serde_json::from_slice::<serde_json::Value>(bytes) else {
            return Self::default();
        };
        let Some(object) = value.as_object() else {
            return Self::default();
        };
        let pinned = object
            .get("pinned")
            .and_then(|value| value.as_bool())
            .unwrap_or(false);
        let font_scale = object
            .get("fontScale")
            .and_then(|value| value.as_f64())
            .map(normalize_font_scale)
            .unwrap_or(FONT_SCALE_DEFAULT);
        let appearance = object
            .get("appearance")
            .and_then(|value| value.as_str())
            .and_then(AppearanceMode::parse)
            .unwrap_or_default();
        let frame = object.get("frame").and_then(parse_frame);
        Self {
            frame: sanitize_frame(frame),
            pinned,
            font_scale,
            appearance,
        }
    }

    fn to_json_bytes(&self) -> Result<Vec<u8>, String> {
        let mut normalized = self.clone();
        normalized.normalize();
        let value = serde_json::json!({
            "frame": normalized.frame,
            "pinned": normalized.pinned,
            "fontScale": normalized.font_scale,
            "appearance": normalized.appearance.as_str(),
        });
        let mut bytes = serde_json::to_vec_pretty(&value).map_err(|error| error.to_string())?;
        bytes.push(b'\n');
        Ok(bytes)
    }
}

fn parse_frame(value: &serde_json::Value) -> Option<WindowFrameState> {
    let object = value.as_object()?;
    let number = |key: &str| object.get(key).and_then(|value| value.as_f64());
    Some(WindowFrameState {
        x: number("x")?,
        y: number("y")?,
        width: number("width")?,
        height: number("height")?,
        scale_factor: number("scaleFactor")?,
    })
}

struct Inner {
    settings: AppSettings,
    last_error: Option<String>,
    revision: u64,
}

/// Loads settings on startup (missing or invalid files recover to defaults
/// without writing) and writes future changes atomically through a temp file
/// in the same directory. Persistence failures keep the new in-memory value
/// active and are surfaced through `last_error` rather than failing the UI.
pub struct SettingsStore {
    path: Option<PathBuf>,
    preview_scope: Option<PathBuf>,
    inner: Mutex<Inner>,
}

impl SettingsStore {
    /// Loads settings from disk. `None` creates a memory-only store for
    /// read-only preview directories that overlap every persistent location.
    pub fn load(path: Option<PathBuf>) -> Self {
        Self::load_scoped(path, None)
    }

    /// Loads settings and keeps the read-only preview root that must never be
    /// written. If the selected settings path cannot be proven to live outside
    /// that preview scope (including symlinked entries or aliases), the store
    /// degrades to memory-only for the session.
    pub fn load_scoped(path: Option<PathBuf>, preview_scope: Option<PathBuf>) -> Self {
        let path = path.filter(|path| match preview_scope.as_deref() {
            Some(preview) => {
                crate::adapters::paths::settings_path_is_outside_preview(path, preview)
            }
            None => true,
        });
        let settings = path
            .as_ref()
            .and_then(|path| fs::read(path).ok())
            .map(|bytes| AppSettings::from_json_bytes(&bytes))
            .unwrap_or_default();
        Self {
            path,
            preview_scope,
            inner: Mutex::new(Inner {
                settings,
                last_error: None,
                revision: 0,
            }),
        }
    }

    pub fn path(&self) -> Option<&Path> {
        self.path.as_deref()
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    pub fn get(&self) -> AppSettings {
        self.lock().settings.clone()
    }

    pub fn view(&self, tray_available: bool) -> DesktopSettingsView {
        let inner = self.lock();
        inner
            .settings
            .view(inner.revision, inner.last_error.clone(), tray_available)
    }

    pub fn last_error(&self) -> Option<String> {
        self.lock().last_error.clone()
    }

    pub fn update<F>(&self, change: F) -> AppSettings
    where
        F: FnOnce(&mut AppSettings),
    {
        let mut inner = self.lock();
        let before = inner.settings.clone();
        let before_error = inner.last_error.clone();
        change(&mut inner.settings);
        inner.settings.normalize();
        let changed = inner.settings != before;
        let mut next_error = before_error.clone();
        // Retry a previously failed write even when the value is unchanged so
        // controls changed while the settings file was temporarily unwritable
        // are persisted once that condition clears.
        if (changed || before_error.is_some()) && self.path.is_some() {
            if let Some(path) = self.path.as_deref() {
                next_error =
                    write_atomic(path, &inner.settings, self.preview_scope.as_deref()).err();
            }
        }
        if changed || next_error != before_error {
            inner.revision = inner.revision.wrapping_add(1);
        }
        inner.last_error = next_error;
        inner.settings.clone()
    }

    pub fn set_frame(&self, frame: Option<WindowFrameState>) -> AppSettings {
        self.update(|settings| settings.frame = frame)
    }
}

fn write_atomic(
    path: &Path,
    settings: &AppSettings,
    preview_scope: Option<&Path>,
) -> Result<(), String> {
    use crate::adapters::paths::{is_same_or_inside, path_key, settings_path_is_outside_preview};

    let bytes = settings.to_json_bytes()?;
    let final_name = path
        .file_name()
        .ok_or_else(|| format!("设置文件路径没有文件名：{}", path.display()))?
        .to_os_string();
    if final_name == std::ffi::OsStr::new(".") || final_name == std::ffi::OsStr::new("..") {
        return Err(format!("设置文件路径无效：{}", path.display()));
    }
    // Refuse a symlink at the settings path before creating or replacing any
    // directory entry. A symlink (and its target) must stay untouched.
    match fs::symlink_metadata(path) {
        Ok(metadata) if metadata.file_type().is_symlink() => {
            return Err(format!("拒绝覆盖符号链接设置文件：{}", path.display()));
        }
        Ok(_) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error.to_string()),
    }
    if let Some(preview) = preview_scope {
        if !settings_path_is_outside_preview(path, preview) {
            return Err(format!(
                "设置路径位于只读预览范围或无法确认安全：{}",
                path.display()
            ));
        }
    }
    let parent = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .map(Path::to_path_buf);
    if let Some(parent) = &parent {
        if parent.starts_with(crate::secure_fs::user_private_root())
            || parent.starts_with(crate::secure_fs::user_private_temp_root())
        {
            crate::secure_fs::ensure_private_dir(parent).map_err(|error| error.to_string())?;
        } else {
            fs::create_dir_all(parent).map_err(|error| error.to_string())?;
        }
    }
    let directory = parent.unwrap_or_else(|| PathBuf::from("."));
    let actual_directory = fs::canonicalize(&directory).map_err(|error| error.to_string())?;
    if !actual_directory.is_dir() {
        return Err(format!(
            "设置目录不是普通目录：{}",
            actual_directory.display()
        ));
    }
    if let Some(preview) = preview_scope {
        if is_same_or_inside(&path_key(&actual_directory), &path_key(preview)) {
            return Err(format!(
                "设置保存目录位于只读预览范围：{}",
                actual_directory.display()
            ));
        }
    }
    let final_path = actual_directory.join(&final_name);
    match fs::symlink_metadata(&final_path) {
        Ok(metadata) if metadata.file_type().is_symlink() => {
            return Err(format!(
                "拒绝覆盖符号链接设置文件：{}",
                final_path.display()
            ));
        }
        Ok(_) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error.to_string()),
    }
    let file_name = final_name.to_string_lossy();
    let temp_path = actual_directory.join(format!(
        ".{file_name}.tmp-{}-{}",
        std::process::id(),
        Uuid::new_v4().simple()
    ));
    let result = (|| -> io::Result<()> {
        let mut file = crate::secure_fs::create_private_new(&temp_path)?;
        file.write_all(&bytes)?;
        file.sync_all()?;
        drop(file);
        // Re-check the actual directory and final directory entry right before
        // replacement so an aliased/swapped directory or injected symlink is
        // never written through, and never replaced.
        let reopened_directory = fs::canonicalize(&directory)?;
        if reopened_directory != actual_directory {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "设置目录在保存期间发生变化",
            ));
        }
        if let Some(preview) = preview_scope {
            if is_same_or_inside(&path_key(&reopened_directory), &path_key(preview)) {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "设置目录在保存期间进入只读预览范围",
                ));
            }
        }
        match fs::symlink_metadata(&final_path) {
            Ok(metadata) if metadata.file_type().is_symlink() => {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "设置文件在保存期间变成符号链接",
                ));
            }
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error),
        }
        fs::rename(&temp_path, &final_path)?;
        #[cfg(unix)]
        if let Ok(directory_handle) = File::open(&actual_directory) {
            // Best effort: make the rename durable on Unix filesystems.
            let _ = directory_handle.sync_all();
        }
        Ok(())
    })();
    if let Err(error) = result {
        let _ = fs::remove_file(&temp_path);
        return Err(error.to_string());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_frame() -> WindowFrameState {
        WindowFrameState {
            x: 1036.0,
            y: 28.0,
            width: 376.0,
            height: 620.0,
            scale_factor: 1.0,
        }
    }

    #[test]
    fn font_scale_normalizes_bounds_and_five_percent_steps() {
        assert_eq!(normalize_font_scale(1.0), 1.0);
        assert_eq!(normalize_font_scale(1.02), 1.0);
        assert_eq!(normalize_font_scale(1.03), 1.05);
        assert_eq!(normalize_font_scale(0.1), FONT_SCALE_MIN);
        assert_eq!(normalize_font_scale(9.0), FONT_SCALE_MAX);
        assert_eq!(normalize_font_scale(f64::NAN), FONT_SCALE_DEFAULT);
        assert_eq!(normalize_font_scale(f64::INFINITY), FONT_SCALE_DEFAULT);
        assert_eq!(font_scale_percent(0.75), 75);
        assert_eq!(font_scale_percent(1.5), 150);
        assert_eq!(font_scale_percent(2.0), 200);
        for step in 15..=40 {
            let raw = step as f64 / 20.0;
            let normalized = normalize_font_scale(raw + 0.001);
            let expected = ((raw + 0.001) / 0.05).round() * 0.05;
            assert!(
                (normalized - expected).abs() < 1e-9,
                "{raw} -> {normalized}"
            );
            let percent = normalized * 100.0;
            assert!(
                (percent - percent.round()).abs() < 1e-9,
                "{raw} -> {percent}"
            );
        }
    }

    #[test]
    fn missing_settings_file_recovers_to_defaults_without_creating_it() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("settings.json");
        let store = SettingsStore::load(Some(path.clone()));
        assert_eq!(store.get(), AppSettings::default());
        assert!(
            !path.exists(),
            "loading defaults must not create settings.json"
        );
        let view = store.view(true);
        assert_eq!(view.frame, None);
        assert!(!view.pinned);
        assert_eq!(view.font_scale, 1.0);
        assert_eq!(view.appearance, AppearanceMode::Paper);
        assert!(view.tray_available);
    }

    #[test]
    fn corrupt_or_invalid_settings_recover_safely_without_touching_journal() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("settings.json");
        let journal = directory.path().join("journal.json");
        let journal_bytes = b"{\"version\":1,\"entries\":[]}";
        fs::write(&journal, journal_bytes).unwrap();

        for broken in [
            "{ not json".as_bytes(),
            b"[]",
            b"\"text\"",
            b"{\"fontScale\":\"large\",\"pinned\":\"yes\",\"appearance\":\"neon\",\"frame\":{\"x\":1}}",
            b"{\"fontScale\":1e999}",
        ] {
            fs::write(&path, broken).unwrap();
            let store = SettingsStore::load(Some(path.clone()));
            let settings = store.get();
            assert_eq!(settings.font_scale, 1.0);
            assert!(!settings.pinned);
            assert_eq!(settings.appearance, AppearanceMode::Paper);
            assert_eq!(settings.frame, None);
            assert_eq!(fs::read(&journal).unwrap(), journal_bytes);
        }
    }

    #[test]
    fn valid_fields_survive_an_invalid_sibling_and_frame_is_sanitized() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("settings.json");
        fs::write(
            &path,
            br#"{"frame":{"x":10,"y":20,"width":-5,"height":620,"scaleFactor":1},"pinned":true,"fontScale":9,"appearance":"dark"}"#,
        )
        .unwrap();
        let store = SettingsStore::load(Some(path));
        let settings = store.get();
        assert_eq!(settings.frame, None, "negative width is not a valid frame");
        assert!(settings.pinned);
        assert_eq!(settings.font_scale, 2.0);
        assert_eq!(settings.appearance, AppearanceMode::Dark);
    }

    #[test]
    fn updates_persist_atomically_and_reload_after_restart() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("settings.json");
        let store = SettingsStore::load(Some(path.clone()));
        store.set_frame(Some(sample_frame()));
        store.update(|settings| {
            settings.pinned = true;
            settings.font_scale = 1.5;
            settings.appearance = AppearanceMode::System;
        });
        assert_eq!(store.last_error(), None);

        let reloaded = SettingsStore::load(Some(path.clone())).get();
        assert_eq!(reloaded.frame, Some(sample_frame()));
        assert!(reloaded.pinned);
        assert_eq!(reloaded.font_scale, 1.5);
        assert_eq!(reloaded.appearance, AppearanceMode::System);

        let entries: Vec<_> = fs::read_dir(directory.path())
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .collect();
        assert_eq!(
            entries,
            vec!["settings.json".to_string()],
            "atomic writes must not leave temp files behind"
        );
        let stored = fs::read_to_string(&path).unwrap();
        assert!(stored.contains("\"fontScale\": 1.5"));
        assert!(!stored.contains("journal"));
    }

    #[test]
    fn write_failure_keeps_in_memory_update_and_never_writes_journal() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("settings.json");
        let journal = directory.path().join("journal.json");
        fs::write(&journal, b"journal-bytes").unwrap();
        let store = SettingsStore::load(Some(path.clone()));
        store.set_frame(Some(sample_frame()));
        assert!(path.exists());

        // Replace the directory with a read-only one after removing the file so
        // the next atomic write cannot create its temp file.
        fs::remove_file(&path).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(directory.path(), fs::Permissions::from_mode(0o555)).unwrap();
        }
        let updated = store.update(|settings| settings.font_scale = 1.5);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(updated.font_scale, 1.5);
            assert_eq!(store.get().font_scale, 1.5);
            assert!(store.last_error().is_some());
            assert!(!path.exists());
            let failed_view = store.view(true);
            assert!(failed_view.settings_error.is_some());
            assert!(failed_view.revision >= 2);
            let failed_revision = failed_view.revision;

            // Once the directory becomes writable again, even an unchanged
            // update retries and persists the in-memory value.
            fs::set_permissions(directory.path(), fs::Permissions::from_mode(0o755)).unwrap();
            store.update(|_| {});
            assert_eq!(store.last_error(), None);
            let recovered_view = store.view(true);
            assert!(recovered_view.settings_error.is_none());
            assert!(recovered_view.revision > failed_revision);
            let reloaded = SettingsStore::load(Some(path.clone())).get();
            assert_eq!(reloaded.font_scale, 1.5);
            assert_eq!(reloaded.frame, Some(sample_frame()));
            assert_eq!(fs::read(&journal).unwrap(), b"journal-bytes");
        }
        assert_eq!(fs::read(&journal).unwrap(), b"journal-bytes");
    }

    #[test]
    fn memory_only_store_keeps_changes_in_memory_and_advances_revision() {
        let store = SettingsStore::load(None);
        assert_eq!(store.get(), AppSettings::default());
        let view = store.view(true);
        assert_eq!(view.revision, 0);
        assert!(view.settings_error.is_none());
        store.update(|settings| {
            settings.font_scale = 1.5;
            settings.pinned = true;
        });
        let updated = store.view(true);
        assert_eq!(updated.font_scale, 1.5);
        assert!(updated.pinned);
        assert!(updated.settings_error.is_none());
        assert!(updated.revision > view.revision);
        store.set_frame(Some(sample_frame()));
        assert_eq!(store.get().frame, Some(sample_frame()));
    }

    #[test]
    fn unchanged_update_does_not_rewrite_file() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("settings.json");
        let store = SettingsStore::load(Some(path.clone()));
        store.update(|settings| settings.font_scale = 2.07);
        let first = fs::read(&path).unwrap();
        let modified = fs::metadata(&path).unwrap().modified().unwrap();
        std::thread::sleep(std::time::Duration::from_millis(20));
        store.update(|settings| settings.font_scale = 2.0);
        assert_eq!(fs::read(&path).unwrap(), first);
        assert_eq!(fs::metadata(&path).unwrap().modified().unwrap(), modified);
    }

    #[test]
    fn scoped_store_persists_safe_path_after_restart_and_stays_memory_only_inside_preview() {
        let root = tempfile::tempdir().unwrap();
        let preview = root.path().join("preview");
        fs::create_dir_all(&preview).unwrap();
        let safe_path = root.path().join("outside-app").join("settings.json");
        let store = SettingsStore::load_scoped(Some(safe_path.clone()), Some(preview.clone()));
        assert_eq!(store.path(), Some(safe_path.as_path()));
        store.update(|settings| {
            settings.font_scale = 1.5;
            settings.appearance = AppearanceMode::Dark;
        });
        assert_eq!(store.last_error(), None);
        assert!(safe_path.exists());
        assert_eq!(fs::read_dir(&preview).unwrap().count(), 0);
        let reloaded = SettingsStore::load_scoped(Some(safe_path.clone()), Some(preview.clone()));
        assert_eq!(reloaded.get().font_scale, 1.5);
        assert_eq!(reloaded.get().appearance, AppearanceMode::Dark);

        let inside = preview.join("settings.json");
        let memory = SettingsStore::load_scoped(Some(inside.clone()), Some(preview.clone()));
        assert!(
            memory.path().is_none(),
            "unprovable or preview-contained settings path must become memory-only"
        );
        let updated = memory.update(|settings| {
            settings.font_scale = 1.75;
            settings.appearance = AppearanceMode::System;
            settings.pinned = true;
        });
        assert_eq!(updated.font_scale, 1.75);
        assert_eq!(memory.get().appearance, AppearanceMode::System);
        assert!(memory.last_error().is_none());
        assert!(!inside.exists());
        let view = memory.view(true);
        assert_eq!(view.font_scale, 1.75);
        assert!(view.settings_error.is_none());
        assert!(view.revision > 0);
        assert_eq!(fs::read_dir(&preview).unwrap().count(), 0);
    }

    #[cfg(unix)]
    #[test]
    fn settings_symlink_path_is_preserved_for_scoped_and_unscoped_stores() {
        use std::os::unix::fs::symlink;

        let root = tempfile::tempdir().unwrap();
        let preview = root.path().join("preview");
        fs::create_dir_all(&preview).unwrap();
        let target = root.path().join("outside-target.json");
        fs::write(&target, b"target-original").unwrap();
        let link = preview.join("settings.json");
        symlink(&target, &link).unwrap();

        let scoped = SettingsStore::load_scoped(Some(link.clone()), Some(preview.clone()));
        assert!(
            scoped.path().is_none(),
            "a symlinked settings entry cannot be proven safe for preview writes"
        );
        scoped.update(|settings| {
            settings.font_scale = 1.5;
            settings.appearance = AppearanceMode::Dark;
        });
        assert_eq!(scoped.get().font_scale, 1.5);
        assert!(scoped.last_error().is_none());
        assert!(fs::symlink_metadata(&link)
            .unwrap()
            .file_type()
            .is_symlink());
        assert_eq!(fs::read(&target).unwrap(), b"target-original");
        let names: Vec<_> = fs::read_dir(&preview)
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .collect();
        assert_eq!(names, vec![std::ffi::OsString::from("settings.json")]);

        let unscoped = SettingsStore::load(Some(link.clone()));
        assert_eq!(unscoped.path(), Some(link.as_path()));
        let updated = unscoped.update(|settings| settings.font_scale = 1.25);
        assert_eq!(updated.font_scale, 1.25);
        assert!(
            unscoped.last_error().is_some(),
            "write_atomic must reject replacing a symlink settings entry"
        );
        assert!(fs::symlink_metadata(&link)
            .unwrap()
            .file_type()
            .is_symlink());
        assert_eq!(fs::read(&target).unwrap(), b"target-original");
        assert_eq!(fs::read_dir(&preview).unwrap().count(), 1);
    }

    #[cfg(unix)]
    #[test]
    fn settings_write_checks_actual_temp_directory_and_final_entry_not_preview() {
        use std::os::unix::fs::symlink;

        let root = tempfile::tempdir().unwrap();
        let preview = root.path().join("preview");
        let safe_parent = root.path().join("safe-parent");
        fs::create_dir_all(&preview).unwrap();
        fs::create_dir_all(&safe_parent).unwrap();
        let path = safe_parent.join("settings.json");
        let store = SettingsStore::load_scoped(Some(path.clone()), Some(preview.clone()));
        assert_eq!(store.path(), Some(path.as_path()));

        // After selection, swap the parent directory for a symlink into the
        // preview. The write-time check of the actual temp directory must
        // refuse without creating anything in the preview.
        fs::remove_dir(&safe_parent).unwrap();
        symlink(&preview, &safe_parent).unwrap();
        let updated = store.update(|settings| settings.font_scale = 1.5);
        assert_eq!(updated.font_scale, 1.5);
        assert!(store.last_error().is_some());
        assert_eq!(
            fs::read_dir(&preview).unwrap().count(),
            0,
            "preview directory must stay untouched after directory alias swap"
        );

        // A symlink injected at the final settings entry after load is also
        // rejected without touching the link or its target.
        let real_parent = root.path().join("real-parent");
        fs::create_dir_all(&real_parent).unwrap();
        let safe_path = real_parent.join("settings.json");
        let outside_target = root.path().join("outside-target.json");
        fs::write(&outside_target, b"keep-target").unwrap();
        let second = SettingsStore::load_scoped(Some(safe_path.clone()), Some(preview.clone()));
        symlink(&outside_target, &safe_path).unwrap();
        let updated = second.update(|settings| settings.font_scale = 1.25);
        assert_eq!(updated.font_scale, 1.25);
        assert!(second.last_error().is_some());
        assert!(fs::symlink_metadata(&safe_path)
            .unwrap()
            .file_type()
            .is_symlink());
        assert_eq!(fs::read(&outside_target).unwrap(), b"keep-target");
        let names: Vec<_> = fs::read_dir(&real_parent)
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .collect();
        assert_eq!(names, vec![std::ffi::OsString::from("settings.json")]);
    }
}
