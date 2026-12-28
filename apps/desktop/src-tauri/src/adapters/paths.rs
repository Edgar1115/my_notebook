use desktodo_storage_json::DataMode;
use std::collections::VecDeque;
use std::ffi::{OsStr, OsString};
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

/// Resolves a host path left-to-right like `normalize_path`, but refuses to
/// guess when an existing component cannot be inspected or canonicalized.
/// Missing components are retained lexically so a not-yet-created final
/// directory still receives a deterministic identity.
fn normalize_host_path_checked(path: &Path) -> Result<PathBuf, String> {
    let absolute = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .map_err(|error| format!("无法确定当前目录：{error}"))?
            .join(path)
    };
    let mut steps = VecDeque::new();
    push_steps(&mut steps, &absolute);
    let mut resolved = PathBuf::new();
    let mut rooted = false;
    let mut symlink_hops = 0usize;
    while let Some(step) = steps.pop_front() {
        match step {
            PathStep::Prefix(prefix) => resolved.push(prefix),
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
                    Ok(metadata) if metadata.file_type().is_symlink() => {
                        if symlink_hops >= 40 {
                            return Err(format!("符号链接层级过深：{}", candidate.display()));
                        }
                        symlink_hops += 1;
                        let target = fs::read_link(&candidate)
                            .map_err(|error| format!("无法读取符号链接目标：{error}"))?;
                        if target.is_absolute() {
                            resolved.clear();
                            rooted = false;
                        }
                        push_steps(&mut steps, &target);
                    }
                    Ok(_) => {
                        let canonical = fs::canonicalize(&candidate)
                            .map_err(|error| format!("无法确认路径身份：{error}"))?;
                        resolved = canonical;
                        rooted = resolved.has_root();
                    }
                    Err(error) if error.kind() == io::ErrorKind::NotFound => {
                        resolved.push(part);
                    }
                    Err(error) => {
                        return Err(format!("无法读取路径组件：{error}"));
                    }
                }
            }
        }
    }
    Ok(resolved)
}

fn host_path_key_from_normalized(normalized: &Path) -> String {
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

fn legacy_path_key(path: &Path) -> String {
    let normalized = normalize_path(path);
    #[cfg(target_os = "windows")]
    if let Ok(key) = windows_path_key(&normalized) {
        return key;
    }
    host_path_key_from_normalized(&normalized)
}

/// Production path identity. On Windows both ordinary and extended UNC paths
/// are resolved through the filesystem (for aliases/short names existing on
/// disk) and then normalized by the same lexical Windows identity function
/// used for missing trailing components, volume/share roots and casing. The
/// checked variant rejects paths whose identity cannot be confirmed; callers
/// deciding whether a WebView may write use that variant and fail closed.
fn path_key_checked(path: &Path) -> Result<String, String> {
    #[cfg(target_os = "windows")]
    {
        windows_path_key(path)?;
        let normalized = normalize_host_path_checked(path)?;
        windows_path_key(&normalized)
    }
    #[cfg(not(target_os = "windows"))]
    {
        let normalized = normalize_host_path_checked(path)?;
        Ok(host_path_key_from_normalized(&normalized))
    }
}

pub(crate) fn path_key(path: &Path) -> String {
    path_key_checked(path).unwrap_or_else(|_| legacy_path_key(path))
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
    match (path_key_checked(path), path_key_checked(preview_root)) {
        (Ok(path_key), Ok(preview_key)) => !is_same_or_inside(&path_key, &preview_key),
        _ => false,
    }
}

/// Linux/Windows/macOS WebView storage policy roots, chosen before the main
/// WebView is created. Writable modes keep the platform default unchanged.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum WebViewPlatform {
    Windows,
    Linux,
    MacOs,
}

pub(crate) const CURRENT_WEBVIEW_PLATFORM: WebViewPlatform = if cfg!(target_os = "windows") {
    WebViewPlatform::Windows
} else if cfg!(target_os = "linux") {
    WebViewPlatform::Linux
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
    /// outside the preview tree and run in private/incognito mode. On Windows
    /// this path is the final effective directory after WebView2 environment
    /// variable and registry policy overrides.
    Explicit {
        data_directory: PathBuf,
        incognito: bool,
    },
}

fn preview_scope_hash(preview_key: &str) -> String {
    let hash = fnv1a64(preview_key.as_bytes());
    format!("{hash:016x}")
}

/// A WebView data directory must be disjoint from the preview tree in both
/// directions: the WebView creates nested profile/cache files below its
/// chosen root, so a candidate that contains the preview is just as unsafe
/// as one contained by the preview. The final path is resolved through all
/// existing symlinks and aliases before this check.
fn webview_candidate_is_safe_with_keys(
    candidate: &Path,
    candidate_key: &str,
    preview_key: &str,
) -> bool {
    if is_same_or_inside(candidate_key, preview_key)
        || is_same_or_inside(preview_key, candidate_key)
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

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum WindowsRegistryRoot {
    Hklm,
    Hkcu,
}

impl WindowsRegistryRoot {
    fn label(self) -> &'static str {
        match self {
            Self::Hklm => "HKLM",
            Self::Hkcu => "HKCU",
        }
    }
}

/// Injectable access to the inputs WebView2 uses to replace the
/// `userDataFolder` passed to `CreateCoreWebView2EnvironmentWithOptions`.
/// Production uses the Windows environment and registry; tests inject
/// deterministic configurations without touching the host environment.
pub(crate) trait WindowsWebView2OverrideSource {
    fn env(&self, name: &str) -> Option<OsString>;
    fn registry_user_data_folder(
        &self,
        root: WindowsRegistryRoot,
        app_id: &str,
    ) -> Result<Option<OsString>, String>;
    fn aumid(&self) -> Option<String>;
    fn exe_name(&self) -> Option<String>;
    fn exe_dir(&self) -> Option<PathBuf>;
    fn path_key(&self, path: &Path) -> Result<String, String> {
        path_key_checked(path)
    }
}

const WEBVIEW2_OVERRIDE_ENV_VARS: [&str; 5] = [
    "WEBVIEW2_BROWSER_EXECUTABLE_FOLDER",
    "WEBVIEW2_USER_DATA_FOLDER",
    "WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS",
    "WEBVIEW2_CHANNEL_SEARCH_KIND",
    "WEBVIEW2_RELEASE_CHANNELS",
];
const WEBVIEW2_USER_DATA_FOLDER_ENV: &str = "WEBVIEW2_USER_DATA_FOLDER";
const WEBVIEW2_USER_DATA_FOLDER_POLICY: &str =
    r"Software\Policies\Microsoft\Edge\WebView2\UserDataFolder";

#[derive(Clone, Debug, Eq, PartialEq)]
struct WindowsEffectiveOverride {
    path: PathBuf,
    source: String,
}

fn raw_windows_drive_absolute(raw: &str) -> bool {
    let bytes = raw.as_bytes();
    bytes.len() >= 3
        && bytes[0].is_ascii_alphabetic()
        && bytes[1] == b':'
        && (bytes[2] == b'\\' || bytes[2] == b'/')
}

fn raw_windows_drive_relative(raw: &str) -> bool {
    let bytes = raw.as_bytes();
    bytes.len() >= 2
        && bytes[0].is_ascii_alphabetic()
        && bytes[1] == b':'
        && (bytes.len() == 2 || !(bytes[2] == b'\\' || bytes[2] == b'/'))
}

fn raw_windows_unc_absolute(raw: &str) -> bool {
    raw.starts_with(r"\\") || raw.starts_with("//")
}

/// Resolves an override path the same way WebView2 interprets a relative
/// `userDataFolder` (relative to the compiled executable directory). A
/// drive-relative or root-relative Windows path is ambiguous before launch
/// and is rejected as unconfirmed.
fn resolve_windows_override_path(
    raw: &OsStr,
    source: &dyn WindowsWebView2OverrideSource,
    label: &str,
) -> Result<PathBuf, String> {
    let text = raw.to_string_lossy();
    if text.is_empty() {
        return Err(format!("无法确认 WebView2 实际数据目录：{label} 为空"));
    }
    if text.contains('\0') {
        return Err(format!(
            "无法确认 WebView2 实际数据目录：{label} 包含非法空字符"
        ));
    }
    let path = Path::new(raw);
    if path.is_absolute() || raw_windows_drive_absolute(&text) || raw_windows_unc_absolute(&text) {
        return Ok(path.to_path_buf());
    }
    if raw_windows_drive_relative(&text) || text.starts_with('\\') || text.starts_with('/') {
        return Err(format!(
            "无法确认 WebView2 实际数据目录：{label} 不是可确定的绝对路径"
        ));
    }
    let Some(exe_dir) = source.exe_dir().filter(|dir| dir.is_absolute()) else {
        return Err(format!(
            "无法确认 WebView2 实际数据目录：{label} 为相对路径且无法确定程序目录"
        ));
    };
    Ok(exe_dir.join(path))
}

/// Lexical Windows path identity used by production Windows path validation
/// and injected tests: resolves extended `\\?\` aliases, mixed separators,
/// `.`/`..`, volume roots, ordinary/extended UNC roots, trailing separators
/// and case. Existing filesystem aliases (junctions, symlinks, 8.3 names) are
/// resolved first by `normalize_host_path_checked` in production.
#[cfg(any(test, target_os = "windows"))]
pub(crate) fn windows_path_key(path: &Path) -> Result<String, String> {
    let raw = path.to_string_lossy();
    if raw.is_empty() || raw.contains('\0') {
        return Err("Windows 路径为空或包含非法空字符".to_string());
    }
    let mut normalized = raw.replace('/', "\\");
    if let Some(rest) = normalized.strip_prefix(r"\\?\") {
        if rest.len() >= 4 && rest[..4].eq_ignore_ascii_case("UNC\\") {
            normalized = format!(r"\\{}", &rest[4..]);
        } else if rest.len() >= 2 && rest.as_bytes()[1] == b':' {
            normalized = rest.to_string();
        } else {
            return Err("不支持的 Windows 设备路径".to_string());
        }
    } else if normalized.starts_with(r"\\.") {
        return Err("不支持的 Windows 设备路径".to_string());
    }
    let (root, tail): (String, &str) = if let Some(rest) = normalized.strip_prefix(r"\\") {
        let mut parts = rest.splitn(3, '\\');
        let server = parts.next().unwrap_or("");
        let share = parts.next().unwrap_or("");
        if server.is_empty() || share.is_empty() {
            return Err("无法确认 UNC 共享根".to_string());
        }
        (
            format!("//{}/{}", server.to_lowercase(), share.to_lowercase()),
            parts.next().unwrap_or(""),
        )
    } else if normalized.len() >= 3
        && normalized.as_bytes()[0].is_ascii_alphabetic()
        && normalized.as_bytes()[1] == b':'
        && normalized.as_bytes()[2] == b'\\'
    {
        let drive = (normalized.as_bytes()[0] as char).to_ascii_lowercase();
        (format!("{drive}:"), &normalized[3..])
    } else if normalized.len() == 2
        && normalized.as_bytes()[0].is_ascii_alphabetic()
        && normalized.as_bytes()[1] == b':'
    {
        return Err("Windows 驱动器相对路径无法确认".to_string());
    } else {
        return Err("不是绝对的 Windows 路径".to_string());
    };
    let mut components: Vec<String> = Vec::new();
    for part in tail.split('\\') {
        match part {
            "" | "." => {}
            ".." => {
                components.pop();
            }
            other => components.push(other.to_lowercase()),
        }
    }
    let mut key = root;
    key.push('/');
    if !components.is_empty() {
        key.push_str(&components.join("/"));
    }
    Ok(key)
}

fn lookup_windows_webview2_override(
    source: &dyn WindowsWebView2OverrideSource,
) -> Result<Option<WindowsEffectiveOverride>, String> {
    let mut any_env_override = false;
    let mut user_data_env: Option<OsString> = None;
    for name in WEBVIEW2_OVERRIDE_ENV_VARS {
        if let Some(value) = source.env(name).filter(|value| !value.is_empty()) {
            any_env_override = true;
            if name == WEBVIEW2_USER_DATA_FOLDER_ENV {
                user_data_env = Some(value);
            }
        }
    }
    if any_env_override {
        // WebView2 checks the override environment variables first and only
        // examines the registry when none of them exist.
        return match user_data_env {
            Some(value) => {
                let label = format!("环境变量 {WEBVIEW2_USER_DATA_FOLDER_ENV}");
                Ok(Some(WindowsEffectiveOverride {
                    path: resolve_windows_override_path(&value, source, &label)?,
                    source: label,
                }))
            }
            None => Ok(None),
        };
    }

    let mut app_ids: Vec<String> = Vec::new();
    if let Some(aumid) = source.aumid().filter(|value| !value.is_empty()) {
        app_ids.push(aumid);
    }
    let exe_name = source
        .exe_name()
        .filter(|value| !value.is_empty())
        .ok_or_else(|| {
            "无法确认 WebView2 实际数据目录：无法确定当前进程可执行文件名以判定适用策略".to_string()
        })?;
    if !app_ids
        .iter()
        .any(|existing| existing.eq_ignore_ascii_case(&exe_name))
    {
        app_ids.push(exe_name);
    }

    // Root precedence HKLM then HKCU; within each root the explicit
    // Application User Model ID is checked before the executable name. The
    // wildcard "*" value cannot be used for UserDataFolder.
    for root in [WindowsRegistryRoot::Hklm, WindowsRegistryRoot::Hkcu] {
        for app_id in &app_ids {
            let label = format!(
                "策略 {}\\{} [{}]",
                root.label(),
                WEBVIEW2_USER_DATA_FOLDER_POLICY,
                app_id
            );
            match source.registry_user_data_folder(root, app_id) {
                Ok(Some(value)) => {
                    if value.is_empty() {
                        return Err(format!("无法确认 WebView2 实际数据目录：{label} 的值为空"));
                    }
                    return Ok(Some(WindowsEffectiveOverride {
                        path: resolve_windows_override_path(&value, source, &label)?,
                        source: label,
                    }));
                }
                Ok(None) => {}
                Err(error) => {
                    return Err(format!(
                        "无法确认 WebView2 实际数据目录：读取 {label} 失败（{error}）"
                    ));
                }
            }
        }
    }
    Ok(None)
}

fn windows_override_is_safe(
    path: &Path,
    preview_root: &Path,
    source: &dyn WindowsWebView2OverrideSource,
) -> Result<bool, String> {
    let candidate_key = source.path_key(path)?;
    let preview_key = source.path_key(preview_root)?;
    Ok(webview_candidate_is_safe_with_keys(
        path,
        &candidate_key,
        &preview_key,
    ))
}

#[cfg(target_os = "windows")]
struct SystemWindowsWebView2OverrideSource;

#[cfg(target_os = "windows")]
impl WindowsWebView2OverrideSource for SystemWindowsWebView2OverrideSource {
    fn env(&self, name: &str) -> Option<OsString> {
        std::env::var_os(name).filter(|value| !value.is_empty())
    }

    fn registry_user_data_folder(
        &self,
        root: WindowsRegistryRoot,
        app_id: &str,
    ) -> Result<Option<OsString>, String> {
        windows_registry_user_data_folder(root, app_id)
    }

    fn aumid(&self) -> Option<String> {
        windows_current_process_aumid()
    }

    fn exe_name(&self) -> Option<String> {
        std::env::current_exe()
            .ok()?
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
    }

    fn exe_dir(&self) -> Option<PathBuf> {
        std::env::current_exe()
            .ok()?
            .parent()
            .map(Path::to_path_buf)
    }
}

#[cfg(target_os = "windows")]
fn windows_registry_user_data_folder(
    root: WindowsRegistryRoot,
    app_id: &str,
) -> Result<Option<OsString>, String> {
    use std::os::windows::ffi::OsStringExt;
    type Hkey = *mut core::ffi::c_void;
    // WinSDK defines predefined HKEYs as `(HKEY)(ULONG_PTR)(LONG)0x8000000x`,
    // which sign-extends the 32-bit constant to 0xFFFF_FFFF_8000_000x on
    // 64-bit Windows. Zero-extension produces an invalid handle there.
    const HKEY_LOCAL_MACHINE: Hkey = 0x8000_0002u32 as i32 as isize as Hkey;
    const HKEY_CURRENT_USER: Hkey = 0x8000_0001u32 as i32 as isize as Hkey;
    const ERROR_SUCCESS: i32 = 0;
    const ERROR_FILE_NOT_FOUND: i32 = 2;
    const KEY_READ: u32 = 0x20019;
    const REG_SZ: u32 = 1;

    #[link(name = "advapi32")]
    extern "system" {
        fn RegOpenKeyExW(
            hkey: Hkey,
            sub_key: *const u16,
            options: u32,
            sam_desired: u32,
            result: *mut Hkey,
        ) -> i32;
        fn RegQueryValueExW(
            hkey: Hkey,
            value_name: *const u16,
            reserved: *mut u32,
            value_type: *mut u32,
            data: *mut u8,
            data_size: *mut u32,
        ) -> i32;
        fn RegCloseKey(hkey: Hkey) -> i32;
    }

    struct KeyGuard(Hkey);
    impl Drop for KeyGuard {
        fn drop(&mut self) {
            unsafe {
                RegCloseKey(self.0);
            }
        }
    }

    fn wide_null(text: &str) -> Vec<u16> {
        text.encode_utf16().chain(std::iter::once(0)).collect()
    }

    let root_hkey = match root {
        WindowsRegistryRoot::Hklm => HKEY_LOCAL_MACHINE,
        WindowsRegistryRoot::Hkcu => HKEY_CURRENT_USER,
    };
    let subkey = wide_null(WEBVIEW2_USER_DATA_FOLDER_POLICY);
    let mut hkey: Hkey = std::ptr::null_mut();
    let status = unsafe { RegOpenKeyExW(root_hkey, subkey.as_ptr(), 0, KEY_READ, &mut hkey) };
    if status == ERROR_FILE_NOT_FOUND {
        return Ok(None);
    }
    if status != ERROR_SUCCESS {
        return Err(format!("RegOpenKeyExW 返回 {status}"));
    }
    let _guard = KeyGuard(hkey);
    let value_name = wide_null(app_id);
    let mut value_type = 0u32;
    let mut data_size = 0u32;
    let status = unsafe {
        RegQueryValueExW(
            hkey,
            value_name.as_ptr(),
            std::ptr::null_mut(),
            &mut value_type,
            std::ptr::null_mut(),
            &mut data_size,
        )
    };
    if status == ERROR_FILE_NOT_FOUND {
        return Ok(None);
    }
    if status != ERROR_SUCCESS {
        return Err(format!("RegQueryValueExW 返回 {status}"));
    }
    if value_type != REG_SZ {
        return Err(format!("策略值类型 {value_type} 不是 REG_SZ"));
    }
    if data_size > 4 * 1024 * 1024 {
        return Err("策略值过大".to_string());
    }
    let mut buffer = vec![0u16; (data_size as usize).div_ceil(2) + 1];
    let mut actual_size = (buffer.len() * 2) as u32;
    let mut actual_type = 0u32;
    let status = unsafe {
        RegQueryValueExW(
            hkey,
            value_name.as_ptr(),
            std::ptr::null_mut(),
            &mut actual_type,
            buffer.as_mut_ptr() as *mut u8,
            &mut actual_size,
        )
    };
    if status != ERROR_SUCCESS {
        return Err(format!("RegQueryValueExW 读取数据返回 {status}"));
    }
    if actual_type != REG_SZ {
        return Err(format!("策略值类型 {actual_type} 不是 REG_SZ"));
    }
    let units = (actual_size as usize / 2).min(buffer.len());
    let slice = &buffer[..units];
    let end = slice.iter().position(|&ch| ch == 0).unwrap_or(slice.len());
    Ok(Some(OsString::from_wide(&slice[..end])))
}

#[cfg(target_os = "windows")]
fn windows_current_process_aumid() -> Option<String> {
    #[link(name = "shell32")]
    extern "system" {
        fn GetCurrentProcessExplicitAppUserModelID(app_id: *mut *mut u16) -> i32;
    }
    #[link(name = "ole32")]
    extern "system" {
        fn CoTaskMemFree(ptr: *mut core::ffi::c_void);
    }
    let mut pointer: *mut u16 = std::ptr::null_mut();
    let hr = unsafe { GetCurrentProcessExplicitAppUserModelID(&mut pointer) };
    if hr < 0 || pointer.is_null() {
        return None;
    }
    let mut len = 0usize;
    unsafe {
        while *pointer.add(len) != 0 {
            len += 1;
        }
        let slice = std::slice::from_raw_parts(pointer, len);
        let result = String::from_utf16_lossy(slice);
        CoTaskMemFree(pointer as *mut core::ffi::c_void);
        Some(result)
    }
}

fn resolve_webview_storage_plan_impl(
    read_only: bool,
    preview_scope: Option<&Path>,
    platform: WebViewPlatform,
    default_app_local_data_dir: Option<&Path>,
    private_root: &Path,
    temp_root: &Path,
    windows_overrides: Option<&dyn WindowsWebView2OverrideSource>,
) -> Result<WebViewStoragePlan, String> {
    if !read_only {
        return Ok(WebViewStoragePlan::Default);
    }
    let Some(preview) = preview_scope else {
        return Ok(WebViewStoragePlan::Default);
    };
    match platform {
        WebViewPlatform::MacOs => Ok(WebViewStoragePlan::IncognitoDefault),
        WebViewPlatform::Linux | WebViewPlatform::Windows => {
            let preview_key = match windows_overrides {
                Some(source) => source.path_key(preview),
                None => path_key_checked(preview),
            }
            .map_err(|error| {
                format!("只读预览无法安全创建 WebView：无法确认预览目录路径身份（{error}）")
            })?;
            let hash = preview_scope_hash(&preview_key);
            let candidate_is_safe = |candidate: &Path| -> Result<bool, String> {
                let candidate_key = match windows_overrides {
                    Some(source) => source.path_key(candidate)?,
                    None => path_key_checked(candidate)?,
                };
                Ok(webview_candidate_is_safe_with_keys(
                    candidate,
                    &candidate_key,
                    &preview_key,
                ))
            };
            if platform == WebViewPlatform::Windows {
                if let Some(source) = windows_overrides {
                    if let Some(effective) = lookup_windows_webview2_override(source)? {
                        let safe = windows_override_is_safe(&effective.path, preview, source)
                            .map_err(|error| {
                                format!(
                                    "只读预览无法安全创建 WebView：无法确认 WebView2 实际生效的数据目录路径身份（{}：{}；{error}）",
                                    effective.source,
                                    effective.path.display()
                                )
                            })?;
                        if !safe {
                            return Err(format!(
                                "只读预览无法安全创建 WebView：WebView2 实际生效的数据目录位于预览范围内或不可用（{}：{}）",
                                effective.source,
                                effective.path.display()
                            ));
                        }
                        return Ok(WebViewStoragePlan::Explicit {
                            data_directory: effective.path,
                            incognito: true,
                        });
                    }
                }
            }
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
                let safe = candidate_is_safe(candidate).map_err(|error| {
                    format!(
                        "只读预览无法安全创建 WebView：无法确认 WebView 数据目录路径身份（{}；{error}）",
                        candidate.display()
                    )
                })?;
                if safe {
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
    #[cfg(target_os = "windows")]
    let system_source =
        (platform == WebViewPlatform::Windows).then_some(SystemWindowsWebView2OverrideSource);
    #[cfg(target_os = "windows")]
    let source: Option<&dyn WindowsWebView2OverrideSource> = system_source
        .as_ref()
        .map(|source| source as &dyn WindowsWebView2OverrideSource);
    #[cfg(not(target_os = "windows"))]
    let source: Option<&dyn WindowsWebView2OverrideSource> = None;
    resolve_webview_storage_plan_impl(
        read_only,
        preview_scope,
        platform,
        default_app_local_data_dir,
        private_root,
        temp_root,
        source,
    )
}

#[cfg(test)]
pub(crate) fn resolve_webview_storage_plan_with_overrides(
    read_only: bool,
    preview_scope: Option<&Path>,
    platform: WebViewPlatform,
    default_app_local_data_dir: Option<&Path>,
    private_root: &Path,
    temp_root: &Path,
    windows_overrides: Option<&dyn WindowsWebView2OverrideSource>,
) -> Result<WebViewStoragePlan, String> {
    resolve_webview_storage_plan_impl(
        read_only,
        preview_scope,
        platform,
        default_app_local_data_dir,
        private_root,
        temp_root,
        windows_overrides,
    )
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
    let resolved_parent = match normalize_host_path_checked(parent) {
        Ok(parent) => parent,
        Err(_) => return false,
    };
    let (Ok(parent_key), Ok(preview_key)) = (
        path_key_checked(&resolved_parent),
        path_key_checked(preview_root),
    ) else {
        return false;
    };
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
    let candidate = path_key_checked(directory)
        .map_err(|error| format!("无法确认 test 数据目录路径身份：{error}"))?;
    for protected in protected_test_directories(app_data_dir) {
        let protected_key = path_key_checked(&protected)
            .map_err(|error| format!("无法确认受保护数据目录路径身份：{error}"))?;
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
    let preview_key = path_key_checked(preview_dir).ok()?;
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
            WebViewPlatform::Linux,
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
            WebViewPlatform::Linux,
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
                WebViewPlatform::Linux,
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
                WebViewPlatform::Linux,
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
                    WebViewPlatform::Linux,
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
            WebViewPlatform::Linux,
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
            WebViewPlatform::Linux,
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
    fn snapshot_tree(root: &Path) -> Vec<(String, String)> {
        fn walk(root: &Path, current: &Path, out: &mut Vec<(String, String)>) {
            let mut entries: Vec<_> = fs::read_dir(current)
                .unwrap()
                .map(|entry| entry.unwrap())
                .collect();
            entries.sort_by_key(|entry| entry.file_name());
            for entry in entries {
                let path = entry.path();
                let rel = path
                    .strip_prefix(root)
                    .unwrap()
                    .to_string_lossy()
                    .replace('\\', "/");
                let metadata = fs::symlink_metadata(&path).unwrap();
                if metadata.file_type().is_symlink() {
                    out.push((rel, format!("link:{:?}", fs::read_link(&path).unwrap())));
                } else if metadata.is_dir() {
                    out.push((rel, "dir".to_string()));
                    walk(root, &path, out);
                } else {
                    out.push((rel, format!("file:{:?}", fs::read(&path).unwrap())));
                }
            }
        }
        let mut out = Vec::new();
        walk(root, root, &mut out);
        out
    }

    #[derive(Default)]
    struct MockWindowsOverrides {
        env: Vec<(String, OsString)>,
        registry: Vec<(
            WindowsRegistryRoot,
            String,
            Result<Option<OsString>, String>,
        )>,
        aumid: Option<String>,
        exe_name: Option<String>,
        exe_dir: Option<PathBuf>,
        aliases: Vec<(PathBuf, PathBuf)>,
    }

    impl MockWindowsOverrides {
        fn new(root: &Path) -> Self {
            Self {
                exe_name: Some("desktodo-desktop.exe".to_string()),
                exe_dir: Some(root.to_path_buf()),
                ..Self::default()
            }
        }

        fn env(mut self, name: &str, value: impl Into<OsString>) -> Self {
            self.env.push((name.to_string(), value.into()));
            self
        }

        fn registry(
            mut self,
            root: WindowsRegistryRoot,
            app_id: &str,
            value: Result<Option<OsString>, String>,
        ) -> Self {
            self.registry.push((root, app_id.to_string(), value));
            self
        }

        fn alias(mut self, from: &Path, to: &Path) -> Self {
            self.aliases.push((from.to_path_buf(), to.to_path_buf()));
            self
        }
    }

    impl WindowsWebView2OverrideSource for MockWindowsOverrides {
        fn env(&self, name: &str) -> Option<OsString> {
            self.env
                .iter()
                .find(|(key, _)| key.eq_ignore_ascii_case(name))
                .map(|(_, value)| value.clone())
        }

        fn registry_user_data_folder(
            &self,
            root: WindowsRegistryRoot,
            app_id: &str,
        ) -> Result<Option<OsString>, String> {
            self.registry
                .iter()
                .find(|(entry_root, entry_app_id, _)| {
                    *entry_root == root && entry_app_id.eq_ignore_ascii_case(app_id)
                })
                .map(|(_, _, value)| value.clone())
                .unwrap_or(Ok(None))
        }

        fn aumid(&self) -> Option<String> {
            self.aumid.clone()
        }

        fn exe_name(&self) -> Option<String> {
            self.exe_name.clone()
        }

        fn exe_dir(&self) -> Option<PathBuf> {
            self.exe_dir.clone()
        }

        fn path_key(&self, path: &Path) -> Result<String, String> {
            if let Some((_, target)) = self.aliases.iter().find(|(from, _)| from == path) {
                return self.path_key(target);
            }
            let raw = path.to_string_lossy();
            if raw.contains('\\') || raw.as_bytes().get(1) == Some(&b':') {
                return windows_path_key(path);
            }
            path_key_checked(path)
        }
    }

    #[test]
    fn windows_readonly_webview2_accepts_safe_env_override_and_keeps_preview_untouched() {
        let root = temp_root("win-webview-env-safe");
        let preview = root.join("preview");
        fs::create_dir_all(&preview).unwrap();
        fs::write(preview.join("marker.txt"), b"marker").unwrap();
        let default_dir = preview
            .join("home")
            .join("AppData")
            .join("Local")
            .join("com.desktodo.tauri");
        let private_root = root.join("private");
        let temp_root = root.join("temp");
        let before = snapshot_tree(&preview);

        let source = MockWindowsOverrides::new(&root);
        let plan = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap();
        let WebViewStoragePlan::Explicit {
            data_directory,
            incognito,
        } = plan
        else {
            panic!("expected explicit Windows WebView storage");
        };
        assert!(incognito);
        assert!(!default_dir.exists());
        assert!(!data_directory.exists());
        assert_ne!(data_directory, default_dir);
        assert_eq!(snapshot_tree(&preview), before);

        let safe_override = root.join("override-safe");
        let source = MockWindowsOverrides::new(&root)
            .env("WEBVIEW2_USER_DATA_FOLDER", safe_override.as_os_str());
        let plan = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap();
        assert_eq!(
            plan,
            WebViewStoragePlan::Explicit {
                data_directory: safe_override.clone(),
                incognito: true
            }
        );
        assert!(
            !safe_override.exists(),
            "resolving must not create the override directory"
        );
        assert_eq!(snapshot_tree(&preview), before);
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn windows_readonly_webview2_rejects_unsafe_direct_and_aliased_overrides_before_writes() {
        let root = temp_root("win-webview-override-unsafe");
        let preview = root.join("preview");
        fs::create_dir_all(&preview).unwrap();
        fs::write(preview.join("marker.txt"), b"marker").unwrap();
        let default_dir = preview
            .join("home")
            .join("AppData")
            .join("Local")
            .join("com.desktodo.tauri");
        let private_root = root.join("private");
        let temp_root = root.join("temp");
        let before = snapshot_tree(&preview);

        let direct = preview.join("cache").join("webview2");
        let source =
            MockWindowsOverrides::new(&root).env("WEBVIEW2_USER_DATA_FOLDER", direct.as_os_str());
        let error = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap_err();
        assert!(error.contains("只读预览无法安全创建 WebView"), "{error}");
        assert!(error.contains("实际生效的数据目录"), "{error}");
        assert!(!direct.exists());
        assert!(!default_dir.exists());
        assert_eq!(snapshot_tree(&preview), before);

        let alias = root.join("safe-looking-alias");
        let source = MockWindowsOverrides::new(&root)
            .alias(&alias, &direct)
            .env("WEBVIEW2_USER_DATA_FOLDER", alias.as_os_str());
        let error = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap_err();
        assert!(error.contains("只读预览无法安全创建 WebView"), "{error}");
        assert!(!alias.exists());
        assert_eq!(snapshot_tree(&preview), before);

        let source =
            MockWindowsOverrides::new(&root).env("WEBVIEW2_USER_DATA_FOLDER", root.as_os_str());
        let error = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap_err();
        assert!(error.contains("只读预览无法安全创建 WebView"), "{error}");
        assert_eq!(snapshot_tree(&preview), before);
        assert!(!default_dir.exists());
        assert!(!root.join("webview-readonly").exists());
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn windows_readonly_webview2_applies_policy_priority_and_unconfirmed_failure() {
        let root = temp_root("win-webview-policy");
        let preview = root.join("preview");
        fs::create_dir_all(&preview).unwrap();
        fs::write(preview.join("marker.txt"), b"marker").unwrap();
        let default_dir = preview
            .join("home")
            .join("AppData")
            .join("Local")
            .join("com.desktodo.tauri");
        let private_root = root.join("private");
        let temp_root = root.join("temp");
        let before = snapshot_tree(&preview);
        let safe_env = root.join("env-safe");
        let unsafe_policy = preview.join("policy-unsafe");
        let safe_policy = root.join("policy-safe");
        let alias_unsafe = root.join("policy-alias-unsafe");

        let source = MockWindowsOverrides::new(&root)
            .env("WEBVIEW2_USER_DATA_FOLDER", safe_env.as_os_str())
            .registry(
                WindowsRegistryRoot::Hklm,
                "desktodo-desktop.exe",
                Ok(Some(unsafe_policy.as_os_str().to_os_string())),
            );
        let plan = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap();
        assert_eq!(
            plan,
            WebViewStoragePlan::Explicit {
                data_directory: safe_env.clone(),
                incognito: true
            }
        );
        assert_eq!(snapshot_tree(&preview), before);

        let unsafe_env = preview.join("env-unsafe");
        let source = MockWindowsOverrides::new(&root)
            .env("WEBVIEW2_USER_DATA_FOLDER", unsafe_env.as_os_str())
            .registry(
                WindowsRegistryRoot::Hklm,
                "desktodo-desktop.exe",
                Ok(Some(safe_policy.as_os_str().to_os_string())),
            );
        let error = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap_err();
        assert!(error.contains("只读预览无法安全创建 WebView"), "{error}");
        assert!(!unsafe_env.exists());
        assert_eq!(snapshot_tree(&preview), before);

        let mut source = MockWindowsOverrides::new(&root);
        source.aumid = Some("DeskTodo.Test.AppId".to_string());
        source.registry.push((
            WindowsRegistryRoot::Hklm,
            "DeskTodo.Test.AppId".to_string(),
            Ok(Some(safe_policy.as_os_str().to_os_string())),
        ));
        source.registry.push((
            WindowsRegistryRoot::Hklm,
            "desktodo-desktop.exe".to_string(),
            Ok(Some(unsafe_policy.as_os_str().to_os_string())),
        ));
        let plan = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap();
        assert_eq!(
            plan,
            WebViewStoragePlan::Explicit {
                data_directory: safe_policy.clone(),
                incognito: true
            }
        );

        let mut source = MockWindowsOverrides::new(&root);
        source.aumid = Some("DeskTodo.Test.AppId".to_string());
        source.registry.push((
            WindowsRegistryRoot::Hklm,
            "desktodo-desktop.exe".to_string(),
            Ok(Some(unsafe_policy.as_os_str().to_os_string())),
        ));
        source.registry.push((
            WindowsRegistryRoot::Hkcu,
            "DeskTodo.Test.AppId".to_string(),
            Ok(Some(safe_policy.as_os_str().to_os_string())),
        ));
        let error = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap_err();
        assert!(error.contains("只读预览无法安全创建 WebView"), "{error}");
        assert_eq!(snapshot_tree(&preview), before);

        let source = MockWindowsOverrides::new(&root)
            .alias(&alias_unsafe, &unsafe_policy)
            .registry(
                WindowsRegistryRoot::Hklm,
                "desktodo-desktop.exe",
                Ok(Some(alias_unsafe.as_os_str().to_os_string())),
            );
        let error = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap_err();
        assert!(error.contains("只读预览无法安全创建 WebView"), "{error}");
        assert_eq!(snapshot_tree(&preview), before);

        let source = MockWindowsOverrides::new(&root).registry(
            WindowsRegistryRoot::Hklm,
            "*",
            Ok(Some(unsafe_policy.as_os_str().to_os_string())),
        );
        let plan = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap();
        let WebViewStoragePlan::Explicit { data_directory, .. } = plan else {
            panic!("expected explicit candidate when wildcard-only policy is ignored");
        };
        assert_ne!(data_directory, unsafe_policy);
        assert_eq!(snapshot_tree(&preview), before);

        let source = MockWindowsOverrides::new(&root).registry(
            WindowsRegistryRoot::Hklm,
            "desktodo-desktop.exe",
            Err("Access is denied".to_string()),
        );
        let error = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap_err();
        assert!(error.contains("无法确认 WebView2 实际数据目录"), "{error}");
        assert_eq!(snapshot_tree(&preview), before);
        assert!(!unsafe_policy.exists());
        assert!(!safe_policy.exists());
        assert!(!default_dir.exists());

        let source = MockWindowsOverrides::new(&root)
            .env("WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", "--disable-gpu")
            .registry(
                WindowsRegistryRoot::Hklm,
                "desktodo-desktop.exe",
                Ok(Some(unsafe_policy.as_os_str().to_os_string())),
            );
        let plan = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &temp_root,
            Some(&source),
        )
        .unwrap();
        let WebViewStoragePlan::Explicit { data_directory, .. } = plan else {
            panic!("expected explicit candidate when registry is skipped");
        };
        assert_ne!(data_directory, unsafe_policy);
        assert!(!default_dir.exists());
        assert_eq!(snapshot_tree(&preview), before);
        fs::remove_dir_all(root).ok();
    }

    #[test]
    fn windows_readonly_webview2_unifies_unc_and_extended_unc_aliases_before_writes() {
        let preview = PathBuf::from(r"\\Server\Share");
        let default_dir = PathBuf::from(r"\\Server\Share\AppData\Local\com.desktodo.tauri");
        let private_root = PathBuf::from(r"C:\SafePrivate");
        let fallback_temp_root = PathBuf::from(r"C:\SafeTemp");

        let reject = |source: MockWindowsOverrides, preview: &Path| {
            let error = resolve_webview_storage_plan_with_overrides(
                true,
                Some(preview),
                WebViewPlatform::Windows,
                Some(&default_dir),
                &private_root,
                &fallback_temp_root,
                Some(&source),
            )
            .unwrap_err();
            assert!(error.contains("只读预览无法安全创建 WebView"), "{error}");
            assert!(error.contains("实际生效的数据目录"), "{error}");
        };

        // Ordinary UNC and extended UNC spelling of the same share root.
        reject(
            MockWindowsOverrides::new(Path::new(r"C:\Program"))
                .env("WEBVIEW2_USER_DATA_FOLDER", r"\\?\UNC\server\share"),
            &preview,
        );
        // Missing trailing components under the shared preview root.
        reject(
            MockWindowsOverrides::new(Path::new(r"C:\Program")).env(
                "WEBVIEW2_USER_DATA_FOLDER",
                r"\\?\UNC\SERVER\SHARE\Preview\missing\cache",
            ),
            &preview,
        );
        // Existing-looking deeper path whose alias resolves into the preview.
        let alias = PathBuf::from(r"\\?\UNC\looks-safe\share\data");
        let aliased_target = PathBuf::from(r"\\Server\Share\Existing\cache");
        reject(
            MockWindowsOverrides::new(Path::new(r"C:\Program"))
                .alias(&alias, &aliased_target)
                .env("WEBVIEW2_USER_DATA_FOLDER", alias.as_os_str()),
            &preview,
        );
        // The preview is inside the effective override: bidirectional
        // containment must reject the parent cover as well.
        reject(
            MockWindowsOverrides::new(Path::new(r"C:\Program"))
                .env("WEBVIEW2_USER_DATA_FOLDER", r"\\?\UNC\SERVER\SHARE"),
            Path::new(r"\\server\share\preview\child"),
        );
        // Policy values use the same UNC identity logic.
        reject(
            MockWindowsOverrides::new(Path::new(r"C:\Program")).registry(
                WindowsRegistryRoot::Hkcu,
                "desktodo-desktop.exe",
                Ok(Some(OsString::from(r"\\?\UNC\server\SHARE\Preview\cache"))),
            ),
            &preview,
        );
        // Device paths cannot be identified and fail before window creation.
        let error = resolve_webview_storage_plan_with_overrides(
            true,
            Some(Path::new(r"\\.\pipe\desktodo-preview")),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &fallback_temp_root,
            Some(&MockWindowsOverrides::new(Path::new(r"C:\Program"))),
        )
        .unwrap_err();
        assert!(error.contains("无法确认预览目录路径身份"), "{error}");

        // An independent UNC location is disjoint in both directions.
        let safe_unc =
            windows_path_key(Path::new(r"\\?\UNC\OtherServer\OtherShare\WebViewData")).unwrap();
        let preview_key = windows_path_key(&preview).unwrap();
        assert!(!is_same_or_inside(&safe_unc, &preview_key));
        assert!(!is_same_or_inside(&preview_key, &safe_unc));

        // A safe override outside the preview remains accepted. Use a real
        // local temporary path here so filesystem metadata checks do not
        // touch a network share while running on Windows CI.
        let local_root = temp_root("win-webview-unc-safe");
        let safe = local_root.join("webview-data");
        let plan = resolve_webview_storage_plan_with_overrides(
            true,
            Some(&preview),
            WebViewPlatform::Windows,
            Some(&default_dir),
            &private_root,
            &fallback_temp_root,
            Some(
                &MockWindowsOverrides::new(&local_root)
                    .env("WEBVIEW2_USER_DATA_FOLDER", safe.as_os_str()),
            ),
        )
        .unwrap();
        assert_eq!(
            plan,
            WebViewStoragePlan::Explicit {
                data_directory: safe,
                incognito: true,
            }
        );
        fs::remove_dir_all(local_root).ok();
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn windows_registry_ffi_reads_both_predefined_roots_and_distinguishes_missing() {
        let missing_app = "DeskTodo.Validation.NonExistent.7C3F5A1E";
        assert_eq!(
            windows_registry_user_data_folder(WindowsRegistryRoot::Hklm, missing_app),
            Ok::<Option<OsString>, String>(None)
        );
        assert_eq!(
            windows_registry_user_data_folder(WindowsRegistryRoot::Hkcu, missing_app),
            Ok::<Option<OsString>, String>(None)
        );
    }

    #[test]
    fn windows_webview2_path_key_handles_volume_roots_case_and_aliases() {
        assert_eq!(windows_path_key(Path::new(r"C:\")).unwrap(), "c:/");
        assert_eq!(
            windows_path_key(Path::new(r"C:\Preview\Sub")).unwrap(),
            "c:/preview/sub"
        );
        assert_eq!(
            windows_path_key(Path::new(r"c:/PREVIEW/./Sub/..")).unwrap(),
            "c:/preview"
        );
        assert_eq!(
            windows_path_key(Path::new(r"\\?\C:\Preview\Sub")).unwrap(),
            "c:/preview/sub"
        );
        assert_eq!(
            windows_path_key(Path::new(r"\\?\UNC\Server\Share\Preview")).unwrap(),
            "//server/share/preview"
        );
        assert_eq!(
            windows_path_key(Path::new(r"\\Server\Share\Preview\Sub")).unwrap(),
            "//server/share/preview/sub"
        );
        assert_eq!(
            windows_path_key(Path::new(r"\\Server\Share")).unwrap(),
            "//server/share/"
        );
        assert_eq!(
            windows_path_key(Path::new(r"\\?\UNC\server\share")).unwrap(),
            "//server/share/"
        );
        assert_eq!(
            windows_path_key(Path::new(r"\\?\UNC\SERVER\SHARE\Preview\Missing\Tail")).unwrap(),
            "//server/share/preview/missing/tail"
        );
        assert_eq!(
            windows_path_key(Path::new(r"\\server\share\..\..\Preview")).unwrap(),
            "//server/share/preview"
        );
        assert!(is_same_or_inside(
            &windows_path_key(Path::new(r"\\?\UNC\server\SHARE\Preview\Missing")).unwrap(),
            &windows_path_key(Path::new(r"\\Server\Share")).unwrap()
        ));
        assert!(is_same_or_inside(
            &windows_path_key(Path::new(r"\\?\UNC\server\share\Preview\Child")).unwrap(),
            &windows_path_key(Path::new(r"\\Server\Share\Preview")).unwrap()
        ));
        assert!(!is_same_or_inside(
            &windows_path_key(Path::new(r"\\Server\Share\Preview")).unwrap(),
            &windows_path_key(Path::new(r"\\?\UNC\server\share\Preview\Child")).unwrap()
        ));
        assert_eq!(
            windows_path_key(Path::new(r"C:\..\..\Preview")).unwrap(),
            "c:/preview"
        );
        assert!(is_same_or_inside(
            &windows_path_key(Path::new(r"c:\preview\cache")).unwrap(),
            &windows_path_key(Path::new(r"C:\")).unwrap()
        ));
        assert!(is_same_or_inside(
            &windows_path_key(Path::new(r"C:\Preview")).unwrap(),
            &windows_path_key(Path::new(r"\\?\C:\")).unwrap()
        ));
        assert!(windows_path_key(Path::new("C:relative")).is_err());
        assert!(windows_path_key(Path::new(r"\root-relative")).is_err());
        assert!(windows_path_key(Path::new(r"\\.\pipe\desktodo")).is_err());
        assert!(windows_path_key(Path::new(r"\\?\PIPE\desktodo")).is_err());
        assert!(windows_path_key(Path::new(r"\\server")).is_err());
        assert!(windows_path_key(Path::new(r"\\?\UNC\server")).is_err());
    }
}
