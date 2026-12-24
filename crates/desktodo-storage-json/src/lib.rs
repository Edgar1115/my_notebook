mod migration;
mod session;

pub use migration::{
    has_legacy_files, migrate_if_needed, JournalMigrationReport, TODOS_FILE_NAME,
    WEEKLY_PLANS_FILE_NAME,
};
pub use session::{DataMode, JournalSession, SessionError};

use chrono::{DateTime, Utc};
use desktodo_core::*;
use serde_json::Value;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use uuid::Uuid;

pub type Clock = Arc<dyn Fn() -> DateTime<Utc> + Send + Sync>;

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum JournalLoadState {
    NotLoaded,
    Missing,
    Loaded,
    RecoveredFromCorruption {
        backup_file_name: Option<String>,
        writes_blocked: bool,
    },
    UnsupportedVersion(i64),
    UnknownField(String),
    UnknownEnumValue(String),
    IncompatibleStructure(String),
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum WriteProtectionKind {
    LegacyMigrationFailed,
    UnsupportedVersion,
    UnknownField,
    UnknownEnumValue,
    IncompatibleStructure,
    CorruptBackupFailed,
    ExternalModification,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct JournalWriteProtection {
    pub kind: WriteProtectionKind,
    pub title: String,
    pub message: String,
    pub can_retry_migration: bool,
}

#[derive(Clone, Debug, Eq, PartialEq)]
enum DiskState {
    Missing,
    Present { len: u64, hash: u64 },
    Unreadable,
}

fn hash_bytes(bytes: &[u8]) -> u64 {
    // FNV-1a is only used to detect external mutations between load/save;
    // no persistence or security property depends on this digest.
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for byte in bytes {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    hash
}

fn disk_state(path: &Path) -> DiskState {
    match fs::read(path) {
        Ok(bytes) => DiskState::Present {
            len: bytes.len() as u64,
            hash: hash_bytes(&bytes),
        },
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => DiskState::Missing,
        Err(_) => DiskState::Unreadable,
    }
}

fn disk_state_from_bytes(bytes: &[u8]) -> DiskState {
    DiskState::Present {
        len: bytes.len() as u64,
        hash: hash_bytes(bytes),
    }
}

const EXTERNAL_CHANGE_MESSAGE: &str =
    "检测到磁盘上的日志已被外部修改，已禁止使用过期内存状态写入；请重新载入日志";

#[derive(Debug)]
enum PersistError {
    ExternalChange,
    Io(String),
}

impl PersistError {
    fn message(&self) -> String {
        match self {
            Self::ExternalChange => EXTERNAL_CHANGE_MESSAGE.to_string(),
            Self::Io(error) => error.clone(),
        }
    }
}

struct StoreSnapshot {
    data: JournalData,
    migration_failure_message: Option<String>,
}

/// JSON-backed journal storage. All mutations are synchronous and atomic;
/// failed writes restore the previous in-memory snapshot. The store also
/// refuses writes before `load()` and whenever the journal on disk changed
/// outside this instance.
pub struct JournalStore {
    pub(crate) file_path: PathBuf,
    pub(crate) local_zone: LocalTimeZone,
    clock: Clock,
    pub(crate) data: JournalData,
    pub(crate) load_state: JournalLoadState,
    pub(crate) last_load_issue: Option<String>,
    pub(crate) last_save_error: Option<String>,
    writes_blocked: bool,
    read_only: bool,
    disk_state: Option<DiskState>,
    external_conflict_message: Option<String>,
    revision: u64,
    pub(crate) migration_failure_message: Option<String>,
}

impl JournalStore {
    /// Default store uses the operating system's local time zone rules,
    /// matching Swift's `Calendar.weeklyPlan()` default timezone behavior.
    pub fn new(file_path: impl Into<PathBuf>) -> Self {
        Self::with_clock_and_zone(file_path, LocalTimeZone::system(), Arc::new(Utc::now))
    }

    pub fn with_offset(file_path: impl Into<PathBuf>, offset_minutes: i32) -> Self {
        Self::with_clock(file_path, offset_minutes, Arc::new(Utc::now))
    }

    pub fn with_clock(file_path: impl Into<PathBuf>, offset_minutes: i32, clock: Clock) -> Self {
        Self::with_clock_and_zone(file_path, LocalTimeZone::fixed(offset_minutes), clock)
    }

    pub fn with_zone(file_path: impl Into<PathBuf>, zone: LocalTimeZone) -> Self {
        Self::with_clock_and_zone(file_path, zone, Arc::new(Utc::now))
    }

    pub fn with_clock_and_zone(
        file_path: impl Into<PathBuf>,
        local_zone: LocalTimeZone,
        clock: Clock,
    ) -> Self {
        Self {
            file_path: file_path.into(),
            local_zone,
            clock,
            data: JournalData::default(),
            load_state: JournalLoadState::NotLoaded,
            last_load_issue: None,
            last_save_error: None,
            writes_blocked: false,
            read_only: false,
            disk_state: None,
            external_conflict_message: None,
            revision: 0,
            migration_failure_message: None,
        }
    }

    /// Read-only preview mode never creates, modifies, locks or backs up any
    /// file on disk (including corruption backups and migration files).
    pub fn with_read_only(mut self, read_only: bool) -> Self {
        self.read_only = read_only;
        self
    }

    pub fn is_read_only(&self) -> bool {
        self.read_only
    }

    pub fn local_zone(&self) -> &LocalTimeZone {
        &self.local_zone
    }

    pub fn file_path(&self) -> &Path {
        &self.file_path
    }

    pub fn file_exists(&self) -> bool {
        self.file_path.exists()
    }

    pub fn now(&self) -> DateTime<Utc> {
        (self.clock)()
    }

    /// Current local calendar date using the store's configured time zone.
    pub fn today(&self) -> LocalDate {
        self.local_zone.local_date(&self.now())
    }

    /// In-process data revision. Incremented on every load/reload and every
    /// successful commit; mutation commands compare expected revisions so a
    /// stale UI snapshot cannot overwrite newer journal state.
    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn data(&self) -> &JournalData {
        &self.data
    }

    pub fn load_state(&self) -> &JournalLoadState {
        &self.load_state
    }

    pub fn last_load_issue(&self) -> Option<&str> {
        self.last_load_issue.as_deref()
    }

    pub fn last_save_error(&self) -> Option<&str> {
        self.last_save_error.as_deref()
    }

    pub fn entries(&self) -> &[JournalEntry] {
        &self.data.entries
    }

    pub fn collections(&self) -> &[JournalCollection] {
        &self.data.collections
    }

    pub fn daily_reflections(&self) -> &[JournalDailyReflection] {
        &self.data.daily_reflections
    }

    pub fn monthly_reflections(&self) -> &[JournalMonthlyReflection] {
        &self.data.monthly_reflections
    }

    pub fn migration_state(&self) -> Option<&JournalMigrationState> {
        self.data.migration_state.as_ref()
    }

    pub fn is_empty_journal(&self) -> bool {
        self.data.is_empty_journal()
    }

    pub fn write_protection(&self) -> Option<JournalWriteProtection> {
        if let Some(message) = &self.external_conflict_message {
            return Some(JournalWriteProtection {
                kind: WriteProtectionKind::ExternalModification,
                title: "日志已在外部修改".to_string(),
                message: message.clone(),
                can_retry_migration: false,
            });
        }
        if let Some(message) = &self.migration_failure_message {
            return Some(JournalWriteProtection {
                kind: WriteProtectionKind::LegacyMigrationFailed,
                title: "旧版数据迁移未完成".to_string(),
                message: message.clone(),
                can_retry_migration: true,
            });
        }
        match &self.load_state {
            JournalLoadState::UnsupportedVersion(version) => Some(JournalWriteProtection {
                kind: WriteProtectionKind::UnsupportedVersion,
                title: "日志数据版本不兼容".to_string(),
                message: self.last_load_issue.clone().unwrap_or_else(|| {
                    format!("当前应用不支持日志版本 v{version}，已保护原文件。")
                }),
                can_retry_migration: false,
            }),
            JournalLoadState::UnknownField(issue) => Some(JournalWriteProtection {
                kind: WriteProtectionKind::UnknownField,
                title: "日志包含未知字段".to_string(),
                message: self
                    .last_load_issue
                    .clone()
                    .unwrap_or_else(|| format!("无法识别字段 {issue}，已保护原文件。")),
                can_retry_migration: false,
            }),
            JournalLoadState::UnknownEnumValue(issue) => Some(JournalWriteProtection {
                kind: WriteProtectionKind::UnknownEnumValue,
                title: "日志包含未知类型".to_string(),
                message: self
                    .last_load_issue
                    .clone()
                    .unwrap_or_else(|| format!("无法识别类型值 {issue}，已保护原文件。")),
                can_retry_migration: false,
            }),
            JournalLoadState::IncompatibleStructure(issue) => Some(JournalWriteProtection {
                kind: WriteProtectionKind::IncompatibleStructure,
                title: "日志数据结构不兼容".to_string(),
                message: self.last_load_issue.clone().unwrap_or_else(|| {
                    format!("数据结构与当前版本不兼容（{issue}），已保护原文件。")
                }),
                can_retry_migration: false,
            }),
            JournalLoadState::RecoveredFromCorruption {
                writes_blocked: true,
                ..
            } => {
                if self.read_only {
                    None
                } else {
                    Some(JournalWriteProtection {
                        kind: WriteProtectionKind::CorruptBackupFailed,
                        title: "日志损坏且备份失败".to_string(),
                        message: self.last_load_issue.clone().unwrap_or_else(|| {
                            "无法备份损坏的日志文件，已禁止写入以保护原文件。".to_string()
                        }),
                        can_retry_migration: false,
                    })
                }
            }
            _ => {
                if self.writes_blocked {
                    Some(JournalWriteProtection {
                        kind: WriteProtectionKind::CorruptBackupFailed,
                        title: "日志受写保护".to_string(),
                        message: self.last_load_issue.clone().unwrap_or_else(|| {
                            "数据文件处于写保护状态，已禁止覆盖原文件。".to_string()
                        }),
                        can_retry_migration: false,
                    })
                } else {
                    None
                }
            }
        }
    }

    pub fn is_writable(&self) -> bool {
        !self.read_only
            && *self.load_state() != JournalLoadState::NotLoaded
            && !self.writes_blocked
            && self.write_protection().is_none()
    }

    pub fn can_run_legacy_migration(&self) -> bool {
        if self.read_only {
            return false;
        }
        match &self.load_state {
            JournalLoadState::NotLoaded | JournalLoadState::Missing | JournalLoadState::Loaded => {
                true
            }
            JournalLoadState::RecoveredFromCorruption { writes_blocked, .. } => !*writes_blocked,
            JournalLoadState::UnsupportedVersion(_)
            | JournalLoadState::UnknownField(_)
            | JournalLoadState::UnknownEnumValue(_)
            | JournalLoadState::IncompatibleStructure(_) => false,
        }
    }

    pub(crate) fn block_writes_for_migration_failure(&mut self, reason: &str) {
        if self.migration_failure_message.as_deref() != Some(reason) {
            self.migration_failure_message = Some(reason.to_string());
        }
    }

    /// Re-reads `journal.json` when it now exists on disk. Used before a
    /// migration retry so stale memory never overwrites a restored file.
    pub fn reload_journal_from_disk_if_present(&mut self) -> bool {
        if !self.file_path.exists() {
            return false;
        }
        self.load();
        true
    }

    /// True when `journal.json` no longer matches the bytes observed by the
    /// latest `load()` or successful save. Used to prevent stale writes.
    pub fn has_external_change(&self) -> bool {
        match &self.disk_state {
            Some(expected) => *expected != disk_state(&self.file_path),
            None => false,
        }
    }

    pub(crate) fn ensure_write_ready(&mut self) -> bool {
        if self.read_only {
            self.last_save_error = Some("只读预览模式禁止修改日志文件".to_string());
            return false;
        }
        if self.load_state == JournalLoadState::NotLoaded {
            self.last_save_error =
                Some("日志尚未加载，禁止直接修改或覆盖已有日志；请先调用 load()".to_string());
            return false;
        }
        let Some(expected) = self.disk_state.as_ref() else {
            self.last_save_error = Some("日志尚未加载，禁止写入".to_string());
            return false;
        };
        let current = disk_state(&self.file_path);
        if *expected == current {
            true
        } else {
            let message = EXTERNAL_CHANGE_MESSAGE.to_string();
            self.external_conflict_message = Some(message.clone());
            self.last_save_error = Some(message);
            false
        }
    }

    pub fn load(&mut self) {
        self.revision = self.revision.saturating_add(1);
        self.last_load_issue = None;
        self.last_save_error = None;
        self.writes_blocked = false;
        self.external_conflict_message = None;
        self.migration_failure_message = None;
        self.disk_state = None;
        self.data = JournalData::default();
        let bytes = match fs::read(&self.file_path) {
            Ok(bytes) => {
                self.disk_state = Some(disk_state_from_bytes(&bytes));
                bytes
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                self.disk_state = Some(DiskState::Missing);
                self.load_state = JournalLoadState::Missing;
                return;
            }
            Err(_) => {
                self.disk_state = Some(disk_state(&self.file_path));
                self.recover_from_corrupt_file("无法读取文件", None);
                return;
            }
        };
        let root: Value = match serde_json::from_slice(&bytes) {
            Ok(value) => value,
            Err(_) => {
                self.recover_from_corrupt_file("格式错误", Some(&bytes));
                return;
            }
        };
        let Some(root) = root.as_object() else {
            self.enter_incompatible_structure("根节点必须是 JSON 对象");
            return;
        };
        let version_value = match root.get("version") {
            Some(value) => value,
            None => {
                self.enter_incompatible_structure("缺少必要字段 $.version");
                return;
            }
        };
        let version = match version_value.as_i64() {
            Some(version) => version,
            None => {
                self.enter_incompatible_structure("字段 $.version 类型不兼容，期望整数");
                return;
            }
        };
        if version != CURRENT_VERSION {
            self.load_state = JournalLoadState::UnsupportedVersion(version);
            self.writes_blocked = true;
            self.last_load_issue = Some(format!(
                "日志数据版本不受支持（v{version}，当前支持 v{CURRENT_VERSION}），已禁止写入以保护原文件"
            ));
            return;
        }
        if let Some(issue) = unknown_key_issue(root) {
            self.load_state = JournalLoadState::UnknownField(issue.clone());
            self.writes_blocked = true;
            self.last_load_issue = Some(format!(
                "日志包含当前版本无法识别的数据字段（{issue}），已禁止写入以保护原文件"
            ));
            return;
        }
        if let Some(issue) = unknown_enum_issue(root) {
            self.load_state = JournalLoadState::UnknownEnumValue(issue.clone());
            self.writes_blocked = true;
            self.last_load_issue = Some(format!(
                "日志包含当前版本无法识别的类型值（{issue}），已禁止写入以保护原文件"
            ));
            return;
        }
        if let Some(issue) = structure_issue(root) {
            self.enter_incompatible_structure(&issue);
            return;
        }
        match serde_json::from_value::<JournalFile>(Value::Object(root.clone())) {
            Ok(file) => {
                if file.version != CURRENT_VERSION {
                    self.load_state = JournalLoadState::UnsupportedVersion(file.version);
                    self.writes_blocked = true;
                    self.last_load_issue = Some(format!(
                        "日志数据版本不受支持（v{}，当前支持 v{}），已禁止写入以保护原文件",
                        file.version, CURRENT_VERSION
                    ));
                    return;
                }
                self.data = JournalData {
                    entries: file.entries,
                    collections: file.collections,
                    daily_reflections: file.daily_reflections,
                    monthly_reflections: file.monthly_reflections,
                    migration_state: file.migration_state,
                };
                self.load_state = JournalLoadState::Loaded;
            }
            Err(error) => {
                let issue = describe_decode_error(&error);
                self.enter_incompatible_structure(&issue);
            }
        }
    }

    fn enter_incompatible_structure(&mut self, issue: &str) {
        self.load_state = JournalLoadState::IncompatibleStructure(issue.to_string());
        self.writes_blocked = true;
        self.last_load_issue = Some(format!(
            "日志数据结构与当前版本不兼容（{issue}），已禁止写入以保护原文件"
        ));
    }

    /// Creates the initial empty journal only for a genuinely fresh directory.
    pub fn initialize_empty_journal_if_needed(&mut self) -> bool {
        if self.read_only
            || self.load_state != JournalLoadState::Missing
            || self.write_protection().is_some()
        {
            return false;
        }
        if !self.ensure_write_ready() {
            return false;
        }
        let Some(expected) = self.disk_state.clone() else {
            return false;
        };
        match self.persist(&expected) {
            Ok(state) => {
                self.load_state = JournalLoadState::Loaded;
                self.disk_state = Some(state);
                self.revision = self.revision.saturating_add(1);
                self.last_load_issue = None;
                self.last_save_error = None;
                true
            }
            Err(PersistError::ExternalChange) => {
                let message = EXTERNAL_CHANGE_MESSAGE.to_string();
                self.external_conflict_message = Some(message.clone());
                self.last_save_error = Some(message);
                false
            }
            Err(error) => {
                self.last_save_error = Some(format!("初始化日志失败：{}", error.message()));
                false
            }
        }
    }

    fn recover_from_corrupt_file(&mut self, reason: &str, observed: Option<&[u8]>) {
        self.data = JournalData::default();
        let expected_state = observed
            .map(disk_state_from_bytes)
            .or_else(|| self.disk_state.clone())
            .unwrap_or(DiskState::Unreadable);
        self.disk_state = Some(expected_state.clone());
        if self.read_only {
            self.write_protection_after_readonly_corruption(reason, expected_state);
            return;
        }
        if disk_state(&self.file_path) != expected_state {
            self.writes_blocked = true;
            self.load_state = JournalLoadState::RecoveredFromCorruption {
                backup_file_name: None,
                writes_blocked: true,
            };
            self.external_conflict_message = Some(
                "检测到损坏的日志在恢复前被外部修改，已禁止写入或创建备份；请重新载入日志"
                    .to_string(),
            );
            self.last_save_error = self.external_conflict_message.clone();
            self.last_load_issue = Some(format!(
                "日志文件损坏（{reason}），且恢复前检测到外部修改，未创建备份或改写原文件"
            ));
            return;
        }
        let stamp = self.now().timestamp();
        let base = self
            .file_path
            .file_stem()
            .and_then(|value| value.to_str())
            .unwrap_or("journal");
        let ext = self
            .file_path
            .extension()
            .and_then(|value| value.to_str())
            .unwrap_or("json");
        let directory = self.file_path.parent().unwrap_or_else(|| Path::new("."));
        let mut backup = directory.join(format!("{base}.corrupt-{stamp}.{ext}"));
        let mut suffix = 2;
        while backup.exists() {
            backup = directory.join(format!("{base}.corrupt-{stamp}-{suffix}.{ext}"));
            suffix += 1;
        }
        let backup_state = match observed {
            Some(bytes) => fs::write(&backup, bytes).map(|_| expected_state.clone()),
            None => fs::copy(&self.file_path, &backup)
                .and_then(|_| fs::read(&backup))
                .map(|copied| disk_state_from_bytes(&copied)),
        };
        match backup_state {
            Ok(state) => {
                let name = backup
                    .file_name()
                    .and_then(|value| value.to_str())
                    .unwrap_or_default()
                    .to_string();
                self.load_state = JournalLoadState::RecoveredFromCorruption {
                    backup_file_name: Some(name.clone()),
                    writes_blocked: false,
                };
                self.last_load_issue = Some(format!(
                    "日志文件损坏（{reason}），已备份为 {name} 并重新开始"
                ));
                self.disk_state = Some(state);
            }
            Err(_) => {
                self.writes_blocked = true;
                self.load_state = JournalLoadState::RecoveredFromCorruption {
                    backup_file_name: None,
                    writes_blocked: true,
                };
                self.last_load_issue = Some(format!(
                    "日志文件损坏（{reason}），且备份失败，已禁止写入以保护原文件"
                ));
            }
        }
    }

    fn write_protection_after_readonly_corruption(
        &mut self,
        reason: &str,
        observed_state: DiskState,
    ) {
        self.writes_blocked = true;
        self.load_state = JournalLoadState::RecoveredFromCorruption {
            backup_file_name: None,
            writes_blocked: true,
        };
        self.last_load_issue = Some(format!(
            "日志文件损坏（{reason}）；只读预览模式不会创建备份、修改或删除原文件"
        ));
        self.disk_state = Some(observed_state);
    }

    fn snapshot(&self) -> StoreSnapshot {
        StoreSnapshot {
            data: self.data.clone(),
            migration_failure_message: self.migration_failure_message.clone(),
        }
    }

    fn restore(&mut self, snapshot: StoreSnapshot) {
        self.data = snapshot.data;
        self.migration_failure_message = snapshot.migration_failure_message;
    }

    /// Writes `bytes` atomically. The fingerprint returned is computed from
    /// the exact bytes handed to `NamedTempFile::persist`; the disk is
    /// compared against the expected state immediately before replacement so
    /// an external edit cannot be overwritten between check and rename.
    fn persist(&self, expected: &DiskState) -> Result<DiskState, PersistError> {
        if self.read_only {
            return Err(PersistError::Io(
                "只读预览模式禁止创建或修改日志文件".to_string(),
            ));
        }
        let file = JournalFile {
            version: CURRENT_VERSION,
            entries: self.data.entries.clone(),
            collections: self.data.collections.clone(),
            daily_reflections: self.data.daily_reflections.clone(),
            monthly_reflections: self.data.monthly_reflections.clone(),
            migration_state: self.data.migration_state.clone(),
        };
        let bytes = serde_json::to_vec_pretty(&file)
            .map_err(|error| PersistError::Io(error.to_string()))?;
        let directory = self.file_path.parent().unwrap_or_else(|| Path::new("."));
        let mut temp = tempfile::NamedTempFile::new_in(directory)
            .map_err(|error| PersistError::Io(error.to_string()))?;
        temp.write_all(&bytes)
            .map_err(|error| PersistError::Io(error.to_string()))?;
        temp.as_file()
            .sync_all()
            .map_err(|error| PersistError::Io(error.to_string()))?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let permissions = fs::Permissions::from_mode(0o600);
            temp.as_file()
                .set_permissions(permissions)
                .map_err(|error| PersistError::Io(error.to_string()))?;
        }
        if disk_state(&self.file_path) != *expected {
            return Err(PersistError::ExternalChange);
        }
        let written_state = disk_state_from_bytes(&bytes);
        temp.persist(&self.file_path)
            .map_err(|error| PersistError::Io(error.error.to_string()))?;
        Ok(written_state)
    }

    fn commit(&mut self, previous: StoreSnapshot, allows_migration_write: bool) -> bool {
        if !self.ensure_write_ready() {
            self.restore(previous);
            return false;
        }
        if !allows_migration_write {
            if let Some(protection) = self.write_protection() {
                self.restore(previous);
                let message = format!("保存失败：{} — {}", protection.title, protection.message);
                self.last_save_error = Some(message);
                return false;
            }
        }
        let Some(expected) = self.disk_state.clone() else {
            self.restore(previous);
            self.last_save_error = Some("日志尚未加载，禁止写入".to_string());
            return false;
        };
        match self.persist(&expected) {
            Ok(state) => {
                if self.load_state == JournalLoadState::Missing {
                    self.load_state = JournalLoadState::Loaded;
                }
                if allows_migration_write {
                    self.migration_failure_message = None;
                }
                self.disk_state = Some(state);
                self.revision = self.revision.saturating_add(1);
                self.last_save_error = None;
                true
            }
            Err(PersistError::ExternalChange) => {
                self.restore(previous);
                let message = EXTERNAL_CHANGE_MESSAGE.to_string();
                self.external_conflict_message = Some(message.clone());
                self.last_save_error = Some(message);
                false
            }
            Err(error) => {
                self.restore(previous);
                self.last_save_error = Some(format!("保存失败：{}", error.message()));
                false
            }
        }
    }

    // MARK: - Entry mutations

    pub fn add_entry(
        &mut self,
        kind: JournalEntryKind,
        text: &str,
        location: JournalEntryLocation,
        collection_ids: &[Uuid],
        event_id: Option<Uuid>,
    ) -> Option<JournalEntry> {
        let before = self.snapshot();
        let now = self.now();
        let entry = self
            .data
            .add_entry(kind, text, location, collection_ids, event_id, now)?;
        if self.commit(before, false) {
            Some(entry)
        } else {
            None
        }
    }

    pub fn update_entry(
        &mut self,
        id: Uuid,
        text: Option<&str>,
        kind: Option<JournalEntryKind>,
    ) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self.data.update_entry(id, text, kind, now) {
            return false;
        }
        self.commit(before, false)
    }

    pub fn set_task_event(&mut self, id: Uuid, event_id: Option<Uuid>) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self.data.set_task_event(id, event_id, now) {
            return false;
        }
        self.commit(before, false)
    }

    pub fn toggle_task_completion(&mut self, id: Uuid) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self.data.toggle_task_completion(id, now) {
            return false;
        }
        self.commit(before, false)
    }

    pub fn set_task_state(&mut self, id: Uuid, state: JournalEntryState) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self.data.set_task_state(id, state, now) {
            return false;
        }
        self.commit(before, false)
    }

    pub fn cancel_entry(&mut self, id: Uuid) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self.data.cancel_entry(id, now) {
            return false;
        }
        self.commit(before, false)
    }

    pub fn reopen_entry(&mut self, id: Uuid) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self.data.reopen_entry(id, now) {
            return false;
        }
        self.commit(before, false)
    }

    pub fn delete_entry(&mut self, id: Uuid) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self.data.delete_entry(id, now) {
            return false;
        }
        self.commit(before, false)
    }

    pub fn migrate_entry(
        &mut self,
        id: Uuid,
        destination: JournalEntryLocation,
    ) -> Option<JournalEntry> {
        let before = self.snapshot();
        let now = self.now();
        let target = self.data.migrate_entry(id, destination, now)?;
        if self.commit(before, false) {
            Some(target)
        } else {
            None
        }
    }

    pub fn move_entry(&mut self, id: Uuid, destination: JournalEntryLocation) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self.data.move_entry(id, destination, now) {
            return false;
        }
        self.commit(before, false)
    }

    pub fn add_entry_to_collection(&mut self, entry_id: Uuid, collection_id: Uuid) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self
            .data
            .add_entry_to_collection(entry_id, collection_id, now)
        {
            return false;
        }
        self.commit(before, false)
    }

    pub fn remove_entry_from_collection(&mut self, entry_id: Uuid, collection_id: Uuid) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self
            .data
            .remove_entry_from_collection(entry_id, collection_id, now)
        {
            return false;
        }
        self.commit(before, false)
    }

    pub fn set_entry_collections(
        &mut self,
        entry_id: Uuid,
        collection_ids: &[Uuid],
    ) -> Result<bool, String> {
        let before = self.snapshot();
        let now = self.now();
        match self
            .data
            .set_entry_collections(entry_id, collection_ids, now)
        {
            Err(message) => Err(message),
            Ok(false) => Ok(false),
            Ok(true) => {
                if self.commit(before, false) {
                    Ok(true)
                } else {
                    Err(self
                        .last_save_error
                        .clone()
                        .unwrap_or_else(|| "保存失败".to_string()))
                }
            }
        }
    }

    // MARK: - Collection mutations

    pub fn add_collection(
        &mut self,
        name: &str,
        color_hex: Option<&str>,
    ) -> Option<JournalCollection> {
        let before = self.snapshot();
        let now = self.now();
        let collection = self.data.add_collection(name, color_hex, now)?;
        if self.commit(before, false) {
            Some(collection)
        } else {
            None
        }
    }

    pub fn update_collection(&mut self, id: Uuid, name: &str, color_hex: Option<&str>) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self.data.update_collection(id, name, color_hex, now) {
            return false;
        }
        self.commit(before, false)
    }

    pub fn archive_collection(&mut self, id: Uuid, archived: bool) -> bool {
        let before = self.snapshot();
        let now = self.now();
        if !self.data.archive_collection(id, archived, now) {
            return false;
        }
        self.commit(before, false)
    }

    pub fn delete_collection(&mut self, id: Uuid) -> bool {
        let before = self.snapshot();
        let now = self.now();
        let zone = self.local_zone.clone();
        if !self.data.delete_collection_in_zone(id, now, &zone) {
            return false;
        }
        self.commit(before, false)
    }

    // MARK: - Reflection mutations

    pub fn save_daily_reflection(&mut self, date: LocalDate, text: &str) -> JournalSaveOutcome {
        let normalized = normalize_multiline(text);
        let existing_text = self
            .data
            .daily_reflection(date)
            .map(|reflection| reflection.text.clone())
            .unwrap_or_default();
        if normalized == existing_text {
            return JournalSaveOutcome::Unchanged;
        }
        let before = self.snapshot();
        let now = self.now();
        let outcome = self.data.save_daily_reflection(date, text, now);
        match outcome {
            JournalSaveOutcome::Saved => {
                if self.commit(before, false) {
                    JournalSaveOutcome::Saved
                } else {
                    JournalSaveOutcome::Failed(
                        self.last_save_error
                            .clone()
                            .unwrap_or_else(|| "保存失败".to_string()),
                    )
                }
            }
            other => other,
        }
    }

    pub fn save_monthly_reflection(
        &mut self,
        month: JournalMonth,
        review: &str,
        next_focus: &str,
    ) -> JournalSaveOutcome {
        let normalized_review = normalize_multiline(review);
        let normalized_next = normalize_multiline(next_focus);
        let existing = self.data.monthly_reflection(month);
        let existing_review = existing
            .map(|reflection| reflection.review.clone())
            .unwrap_or_default();
        let existing_next = existing
            .map(|reflection| reflection.next_focus.clone())
            .unwrap_or_default();
        if normalized_review == existing_review && normalized_next == existing_next {
            return JournalSaveOutcome::Unchanged;
        }
        let before = self.snapshot();
        let now = self.now();
        let outcome = self
            .data
            .save_monthly_reflection(month, review, next_focus, now);
        match outcome {
            JournalSaveOutcome::Saved => {
                if self.commit(before, false) {
                    JournalSaveOutcome::Saved
                } else {
                    JournalSaveOutcome::Failed(
                        self.last_save_error
                            .clone()
                            .unwrap_or_else(|| "保存失败".to_string()),
                    )
                }
            }
            other => other,
        }
    }

    pub(crate) fn install_migration(
        &mut self,
        entries: Vec<JournalEntry>,
        collections: Vec<JournalCollection>,
        daily_reflections: Vec<JournalDailyReflection>,
        monthly_reflections: Vec<JournalMonthlyReflection>,
        migration_state: JournalMigrationState,
    ) -> bool {
        let before = self.snapshot();
        self.data.entries = entries;
        self.data.collections = collections;
        self.data.daily_reflections = daily_reflections;
        self.data.monthly_reflections = monthly_reflections;
        self.data.migration_state = Some(migration_state);
        self.commit(before, true)
    }

    pub fn index_items(&self, query: &str) -> Vec<JournalIndexItem> {
        self.data.index_items_in_zone(query, &self.local_zone)
    }
}

fn first_unknown_key(
    dictionary: &serde_json::Map<String, Value>,
    allowed: &[&str],
    path: &str,
) -> Option<String> {
    dictionary
        .keys()
        .filter(|key| !allowed.contains(&key.as_str()))
        .min()
        .map(|key| format!("{path}.{key}"))
}

fn unknown_key_issue(root: &serde_json::Map<String, Value>) -> Option<String> {
    if let Some(key) = first_unknown_key(
        root,
        &[
            "version",
            "entries",
            "collections",
            "dailyReflections",
            "monthlyReflections",
            "migrationState",
        ],
        "$",
    ) {
        return Some(key);
    }
    let legacy_keys = ["source", "summary", "rawJSON"];
    let month_keys = ["year", "month"];
    if let Some(entries) = root.get("entries").and_then(Value::as_array) {
        for (index, entry) in entries.iter().enumerate() {
            let Some(entry) = entry.as_object() else {
                continue;
            };
            let path = format!("$.entries[{index}]");
            if let Some(key) = first_unknown_key(
                entry,
                &[
                    "id",
                    "kind",
                    "state",
                    "text",
                    "location",
                    "collectionIds",
                    "eventId",
                    "createdAt",
                    "updatedAt",
                    "migratedFromId",
                    "migratedToId",
                    "legacyDetail",
                ],
                &path,
            ) {
                return Some(key);
            }
            if let Some(location) = entry.get("location").and_then(Value::as_object) {
                if let Some(key) = first_unknown_key(
                    location,
                    &["kind", "date", "month", "collectionId"],
                    &format!("{path}.location"),
                ) {
                    return Some(key);
                }
                if let Some(month) = location.get("month").and_then(Value::as_object) {
                    if let Some(key) =
                        first_unknown_key(month, &month_keys, &format!("{path}.location.month"))
                    {
                        return Some(key);
                    }
                }
            }
            if let Some(legacy) = entry.get("legacyDetail").and_then(Value::as_object) {
                if let Some(key) =
                    first_unknown_key(legacy, &legacy_keys, &format!("{path}.legacyDetail"))
                {
                    return Some(key);
                }
            }
        }
    }
    if let Some(collections) = root.get("collections").and_then(Value::as_array) {
        for (index, collection) in collections.iter().enumerate() {
            let Some(collection) = collection.as_object() else {
                continue;
            };
            if let Some(key) = first_unknown_key(
                collection,
                &[
                    "id",
                    "name",
                    "colorHex",
                    "isArchived",
                    "createdAt",
                    "updatedAt",
                ],
                &format!("$.collections[{index}]"),
            ) {
                return Some(key);
            }
        }
    }
    if let Some(daily) = root.get("dailyReflections").and_then(Value::as_array) {
        for (index, reflection) in daily.iter().enumerate() {
            let Some(reflection) = reflection.as_object() else {
                continue;
            };
            if let Some(key) = first_unknown_key(
                reflection,
                &["date", "text", "updatedAt"],
                &format!("$.dailyReflections[{index}]"),
            ) {
                return Some(key);
            }
        }
    }
    if let Some(monthly) = root.get("monthlyReflections").and_then(Value::as_array) {
        for (index, reflection) in monthly.iter().enumerate() {
            let Some(reflection) = reflection.as_object() else {
                continue;
            };
            let path = format!("$.monthlyReflections[{index}]");
            if let Some(key) = first_unknown_key(
                reflection,
                &["month", "review", "nextFocus", "updatedAt", "legacyDetail"],
                &path,
            ) {
                return Some(key);
            }
            if let Some(month) = reflection.get("month").and_then(Value::as_object) {
                if let Some(key) = first_unknown_key(month, &month_keys, &format!("{path}.month")) {
                    return Some(key);
                }
            }
            if let Some(legacy) = reflection.get("legacyDetail").and_then(Value::as_object) {
                if let Some(key) =
                    first_unknown_key(legacy, &legacy_keys, &format!("{path}.legacyDetail"))
                {
                    return Some(key);
                }
            }
        }
    }
    if let Some(migration) = root.get("migrationState").and_then(Value::as_object) {
        if let Some(key) = first_unknown_key(
            migration,
            &["migratedAt", "sources", "issues", "pendingSources"],
            "$.migrationState",
        ) {
            return Some(key);
        }
        if let Some(sources) = migration.get("sources").and_then(Value::as_array) {
            for (index, source) in sources.iter().enumerate() {
                let Some(source) = source.as_object() else {
                    continue;
                };
                if let Some(key) = first_unknown_key(
                    source,
                    &["fileName", "backupFileName", "itemCount"],
                    &format!("$.migrationState.sources[{index}]"),
                ) {
                    return Some(key);
                }
            }
        }
        if let Some(pending) = migration.get("pendingSources").and_then(Value::as_array) {
            for (index, source) in pending.iter().enumerate() {
                let Some(source) = source.as_object() else {
                    continue;
                };
                if let Some(key) = first_unknown_key(
                    source,
                    &["fileName", "lastError", "lastAttemptAt"],
                    &format!("$.migrationState.pendingSources[{index}]"),
                ) {
                    return Some(key);
                }
            }
        }
    }
    None
}

fn unknown_enum_issue(root: &serde_json::Map<String, Value>) -> Option<String> {
    let entries = root.get("entries").and_then(Value::as_array)?;
    let kinds = ["task", "event", "note"];
    let states = ["open", "completed", "cancelled", "migrated", "scheduled"];
    let location_kinds = ["daily", "monthly", "future", "collection"];
    for (index, entry) in entries.iter().enumerate() {
        let Some(entry) = entry.as_object() else {
            continue;
        };
        let path = format!("$.entries[{index}]");
        if let Some(kind) = entry.get("kind").and_then(Value::as_str) {
            if !kinds.contains(&kind) {
                return Some(format!("{path}.kind = {kind}"));
            }
        }
        if let Some(state) = entry.get("state").and_then(Value::as_str) {
            if !states.contains(&state) {
                return Some(format!("{path}.state = {state}"));
            }
        }
        if let Some(location) = entry.get("location").and_then(Value::as_object) {
            if let Some(kind) = location.get("kind").and_then(Value::as_str) {
                if !location_kinds.contains(&kind) {
                    return Some(format!("{path}.location.kind = {kind}"));
                }
            }
        }
    }
    None
}

fn structure_issue(root: &serde_json::Map<String, Value>) -> Option<String> {
    for key in [
        "entries",
        "collections",
        "dailyReflections",
        "monthlyReflections",
    ] {
        match root.get(key) {
            None => return Some(format!("缺少必要字段 $.{key}")),
            Some(value) if !value.is_array() => return Some(format!("字段类型不兼容 $.{key}")),
            _ => {}
        }
    }
    if let Some(migration) = root.get("migrationState") {
        if !migration.is_null() && !migration.is_object() {
            return Some("字段类型不兼容 $.migrationState".to_string());
        }
    }
    for key in [
        "entries",
        "collections",
        "dailyReflections",
        "monthlyReflections",
    ] {
        if let Some(items) = root.get(key).and_then(Value::as_array) {
            for (index, item) in items.iter().enumerate() {
                if !item.is_object() {
                    return Some(format!("字段类型不兼容 $.{key}[{index}]"));
                }
            }
        }
    }
    None
}

fn describe_decode_error(error: &serde_json::Error) -> String {
    let message = error.to_string();
    if let Some(position) = message.find("missing field `") {
        let rest = &message[position + "missing field `".len()..];
        if let Some(end) = rest.find('`') {
            return format!("缺少必要字段 {}", &rest[..end]);
        }
    }
    if message.contains("invalid type") {
        return format!("字段类型不兼容：{message}");
    }
    if message.contains("Invalid ") || message.contains("invalid value") {
        return format!("字段值不合法：{message}");
    }
    format!("数据结构无法解码：{message}")
}

#[cfg(test)]
mod write_safety_followup_tests {
    use super::*;
    use chrono::{TimeZone, Utc};
    use desktodo_core::{JournalData, LocalTimeZone};

    fn clock() -> Clock {
        Arc::new(|| {
            Utc.with_ymd_and_hms(2026, 12, 23, 12, 0, 0)
                .single()
                .unwrap()
        })
    }

    fn store(path: &Path, read_only: bool) -> JournalStore {
        JournalStore::with_clock_and_zone(path, LocalTimeZone::fixed(480), clock())
            .with_read_only(read_only)
    }

    #[test]
    fn persist_fingerprint_comes_from_written_bytes_and_rechecks_before_rename() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        let mut journal = store(&path, false);
        journal.load();
        let expected = journal.disk_state.clone().unwrap();
        assert_eq!(expected, DiskState::Missing);

        let written = journal.persist(&expected).unwrap();
        let actual_bytes = fs::read(&path).unwrap();
        assert_eq!(written, disk_state_from_bytes(&actual_bytes));
        assert_eq!(journal.disk_state, Some(DiskState::Missing));

        // An external replacement between the store's snapshot and the rename
        // must abort without overwriting the external bytes.
        let external = br#"{"external":true}"#.to_vec();
        fs::write(&path, &external).unwrap();
        let stale_expected = disk_state_from_bytes(&actual_bytes);
        assert!(matches!(
            journal.persist(&stale_expected),
            Err(PersistError::ExternalChange)
        ));
        assert_eq!(fs::read(&path).unwrap(), external);
        let names: Vec<_> = fs::read_dir(directory.path())
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .collect();
        assert_eq!(names, vec!["journal.json".to_string()]);
    }

    #[test]
    fn corrupt_recovery_blocks_when_external_modification_precedes_backup() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        let observed = b"{broken".to_vec();
        let external = b"{\"external\":true}".to_vec();
        fs::write(&path, &external).unwrap();
        let mut journal = store(&path, false);
        journal.revision = 1;
        journal.recover_from_corrupt_file("格式错误", Some(&observed));

        assert!(journal.writes_blocked);
        assert!(matches!(
            journal.load_state,
            JournalLoadState::RecoveredFromCorruption {
                backup_file_name: None,
                writes_blocked: true
            }
        ));
        assert!(journal.external_conflict_message.is_some());
        assert!(journal.write_protection().is_some());
        assert_eq!(fs::read(&path).unwrap(), external);
        let names: Vec<_> = fs::read_dir(directory.path())
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .collect();
        assert_eq!(names, vec!["journal.json".to_string()]);

        let previous = journal.snapshot();
        let revision = journal.revision;
        journal.data = JournalData::default();
        assert!(!journal.commit(previous, false));
        assert_eq!(journal.revision, revision);
        assert_eq!(fs::read(&path).unwrap(), external);
    }

    #[test]
    fn readonly_corruption_keeps_observed_fingerprint_without_writing() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        let broken = b"{broken".to_vec();
        fs::write(&path, &broken).unwrap();
        let mut journal = store(&path, true);
        journal.load();
        assert_eq!(journal.disk_state, Some(disk_state_from_bytes(&broken)));
        assert!(journal.writes_blocked);
        assert!(journal.write_protection().is_none());
        assert_eq!(fs::read(&path).unwrap(), broken);
        let names: Vec<_> = fs::read_dir(directory.path())
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .collect();
        assert_eq!(names, vec!["journal.json".to_string()]);
    }
}
