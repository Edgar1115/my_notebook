use std::fs::{self, File, OpenOptions};
use std::io;
use std::path::{Path, PathBuf};

fn fnv1a64(bytes: &[u8]) -> u64 {
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in bytes {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(0x100000001b3);
    }
    hash
}

fn user_fingerprint() -> u64 {
    let mut raw = String::new();
    for key in ["HOME", "USERPROFILE", "USER", "USERNAME"] {
        if let Some(value) = std::env::var_os(key) {
            raw.push_str(&value.to_string_lossy());
            raw.push('\n');
            break;
        }
    }
    fnv1a64(raw.as_bytes())
}

fn env_path(key: &str) -> Option<PathBuf> {
    std::env::var_os(key)
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
}

fn temp_fallback() -> PathBuf {
    std::env::temp_dir().join(format!("desktodo-tauri-{:016x}", user_fingerprint()))
}

pub(crate) fn user_private_temp_root() -> PathBuf {
    temp_fallback()
}

/// Per-user application state root, kept outside both the Swift data
/// directories and any user-selected read-only preview directory. The root
/// itself may be a standard OS cache/state location; every marker subdirectory
/// created under it is tightened to the current user only.
pub(crate) fn user_private_root() -> PathBuf {
    #[cfg(target_os = "windows")]
    {
        if let Some(local) = env_path("LOCALAPPDATA") {
            return local.join("DeskTodoTauri");
        }
        if let Some(profile) = env_path("USERPROFILE") {
            return profile.join("AppData").join("Local").join("DeskTodoTauri");
        }
        temp_fallback()
    }
    #[cfg(target_os = "macos")]
    {
        if let Some(home) = env_path("HOME") {
            return home
                .join("Library")
                .join("Caches")
                .join("com.desktodo.tauri");
        }
        temp_fallback()
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        if let Some(runtime) = env_path("XDG_RUNTIME_DIR") {
            if runtime.is_absolute() {
                return runtime.join("desktodo-tauri");
            }
        }
        if let Some(state) = env_path("XDG_STATE_HOME") {
            if state.is_absolute() {
                return state.join("desktodo-tauri");
            }
        }
        if let Some(home) = env_path("HOME") {
            return home.join(".local").join("state").join("desktodo-tauri");
        }
        temp_fallback()
    }
    #[cfg(not(any(unix, target_os = "windows")))]
    {
        temp_fallback()
    }
}

pub(crate) fn user_private_runtime_dir() -> PathBuf {
    user_private_root().join("runtime")
}

pub(crate) fn user_private_readonly_settings_dir() -> PathBuf {
    user_private_root().join("readonly-settings")
}

pub(crate) fn ensure_private_dir(path: &Path) -> io::Result<()> {
    if let Some(parent) = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
    {
        fs::create_dir_all(parent)?;
    }
    match fs::symlink_metadata(path) {
        Ok(metadata) => validate_private_dir(path, &metadata),
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            match create_private_dir(path) {
                Ok(()) => Ok(()),
                // Multiple processes may race to create the same first-run
                // runtime directory. `AlreadyExists` is only acceptable after
                // re-checking that the winning entry is a real directory with
                // the expected private permissions; ordinary files, symlinks,
                // inaccessible directories and wrong permissions keep an
                // explicit error.
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {
                    let metadata = fs::symlink_metadata(path)?;
                    validate_private_dir(path, &metadata)
                }
                Err(error) => Err(error),
            }
        }
        Err(error) => Err(error),
    }
}

fn validate_private_dir(path: &Path, metadata: &fs::Metadata) -> io::Result<()> {
    if metadata.file_type().is_symlink() || !metadata.file_type().is_dir() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("私有目录路径不是普通目录：{}", path.display()),
        ));
    }
    validate_dir_permissions(path, metadata)
}

#[cfg(unix)]
fn create_private_dir(path: &Path) -> io::Result<()> {
    use std::fs::DirBuilder;
    use std::os::unix::fs::DirBuilderExt;
    DirBuilder::new().mode(0o700).create(path)
}

#[cfg(not(unix))]
fn create_private_dir(path: &Path) -> io::Result<()> {
    fs::create_dir(path)
}

#[cfg(unix)]
fn validate_dir_permissions(path: &Path, metadata: &fs::Metadata) -> io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    let mode = metadata.permissions().mode() & 0o7777;
    if mode & 0o700 != 0o700 {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            format!(
                "私有目录权限不安全（所有者需要可访问权限，实际 {mode:04o}）：{}",
                path.display()
            ),
        ));
    }
    if mode != 0o700 {
        fs::set_permissions(path, fs::Permissions::from_mode(0o700)).map_err(|error| {
            io::Error::new(
                io::ErrorKind::PermissionDenied,
                format!("无法收紧私有目录权限：{}：{error}", path.display()),
            )
        })?;
        let tightened = fs::symlink_metadata(path)?.permissions().mode() & 0o7777;
        if tightened != 0o700 {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                format!(
                    "私有目录权限不安全（需要 0700，实际 {tightened:04o}）：{}",
                    path.display()
                ),
            ));
        }
    }
    Ok(())
}

#[cfg(not(unix))]
fn validate_dir_permissions(_path: &Path, _metadata: &fs::Metadata) -> io::Result<()> {
    Ok(())
}

pub(crate) fn reject_symlink(path: &Path) -> io::Result<()> {
    match fs::symlink_metadata(path) {
        Ok(metadata) if metadata.file_type().is_symlink() => Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("拒绝使用符号链接标记文件：{}", path.display()),
        )),
        Ok(_) => Ok(()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error),
    }
}

#[cfg(unix)]
fn tighten_private_file(file: &File) -> io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    if file.metadata()?.permissions().mode() & 0o077 != 0 {
        file.set_permissions(fs::Permissions::from_mode(0o600))?;
    }
    Ok(())
}

#[cfg(not(unix))]
fn tighten_private_file(_file: &File) -> io::Result<()> {
    Ok(())
}

/// Opens an existing or fresh marker file for read/write, rejecting symlinks
/// and tightening Unix permissions to 0600.
pub(crate) fn open_private_rw(path: &Path) -> io::Result<File> {
    reject_symlink(path)?;
    let mut options = OpenOptions::new();
    options.read(true).write(true).create(true).truncate(false);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let file = options.open(path)?;
    tighten_private_file(&file)?;
    Ok(file)
}

/// Creates a brand-new private file (0600 on Unix). Used for atomic temp files
/// so partially written data is never exposed with broader permissions.
pub(crate) fn create_private_new(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let file = options.open(path)?;
    tighten_private_file(&file)?;
    Ok(file)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn private_directory_is_created_and_isolated_on_unix() {
        let root = tempfile::tempdir().unwrap();
        let directory = root.path().join("nested").join("private");
        ensure_private_dir(&directory).unwrap();
        assert!(directory.is_dir());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = fs::metadata(&directory).unwrap().permissions().mode() & 0o777;
            assert_eq!(
                mode & 0o077,
                0,
                "private directory leaked group/other bits: {mode:o}"
            );
        }
        let file = directory.join("marker");
        {
            let mut handle = create_private_new(&file).unwrap();
            use std::io::Write;
            handle.write_all(b"secret").unwrap();
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = fs::metadata(&file).unwrap().permissions().mode() & 0o777;
            assert_eq!(
                mode & 0o077,
                0,
                "private file leaked group/other bits: {mode:o}"
            );
        }
    }

    #[cfg(unix)]
    #[test]
    fn symlink_markers_are_rejected() {
        use std::os::unix::fs::symlink;
        let root = tempfile::tempdir().unwrap();
        let target = root.path().join("target");
        fs::write(&target, b"x").unwrap();
        let link = root.path().join("link");
        symlink(&target, &link).unwrap();
        assert!(open_private_rw(&link).is_err());
        assert!(create_private_new(&link).is_err());
    }
}
