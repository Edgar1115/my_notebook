use crate::{
    migrate_if_needed, Clock, JournalLoadState, JournalMigrationReport, JournalStore,
    WriteProtectionKind,
};
use desktodo_core::LocalTimeZone;
use fs4::{FileExt, TryLockError};
use std::fs::{self, File, OpenOptions};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use thiserror::Error;

/// Runtime data modes. The Tauri adapter maps each mode to a distinct
/// directory and seed policy; production never imports sample fixtures.
#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub enum DataMode {
    Production,
    Demo,
    Test,
    ReadOnlyPreview,
}

impl DataMode {
    pub fn parse(raw: &str) -> Result<Self, String> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "production" | "prod" => Ok(Self::Production),
            "demo" => Ok(Self::Demo),
            "test" | "testing" => Ok(Self::Test),
            "readonly" | "read-only" | "preview" | "readonlypreview" => Ok(Self::ReadOnlyPreview),
            other => Err(format!(
                "未知数据模式 `{other}`；可用值：production、demo、test、readonly"
            )),
        }
    }

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Production => "production",
            Self::Demo => "demo",
            Self::Test => "test",
            Self::ReadOnlyPreview => "readOnlyPreview",
        }
    }

    pub const fn is_read_only(self) -> bool {
        matches!(self, Self::ReadOnlyPreview)
    }
}

#[derive(Debug, Error)]
pub enum SessionError {
    #[error("已有另一个应用实例正在使用该数据目录")]
    InstanceAlreadyRunning,
    #[error("日志文件正被其他进程操作锁定，请稍后重试")]
    OperationLocked,
    #[error("日志尚未加载，禁止写入；请先显式加载日志")]
    NotLoaded,
    #[error("只读预览模式禁止写入、迁移、备份或修改日志")]
    ReadOnly,
    #[error("{0}")]
    ExternalModification(String),
    #[error("{0}")]
    WriteProtected(String),
    #[error("文件系统错误：{0}")]
    Io(#[from] std::io::Error),
    #[error("存储错误：{0}")]
    Storage(String),
}

struct OperationGuard<'a> {
    file: &'a File,
}

impl Drop for OperationGuard<'_> {
    fn drop(&mut self) {
        let _ = FileExt::unlock(self.file);
    }
}

/// Application-level unique journal session. A single `JournalStore` lives
/// behind a mutex; every load, mutation, migration and save is serialized in
/// process and (for writable modes) through an exclusive inter-process file
/// lock. Writable sessions also hold an instance lock for their lifetime.
pub struct JournalSession {
    data_directory: PathBuf,
    file_path: PathBuf,
    read_only: bool,
    store: Mutex<JournalStore>,
    instance_lock: Option<File>,
    operation_lock: Option<File>,
}

fn open_lock_file(path: &Path) -> Result<File, SessionError> {
    OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(path)
        .map_err(SessionError::Io)
}

fn try_lock(file: &File, busy_error: SessionError) -> Result<(), SessionError> {
    match FileExt::try_lock(file) {
        Ok(()) => Ok(()),
        Err(TryLockError::WouldBlock) => Err(busy_error),
        Err(TryLockError::Error(error)) => Err(SessionError::Io(error)),
    }
}

fn session_write_error(store: &JournalStore) -> SessionError {
    if let Some(protection) = store.write_protection() {
        if protection.kind == WriteProtectionKind::ExternalModification {
            return SessionError::ExternalModification(protection.message);
        }
        return SessionError::WriteProtected(format!(
            "{}：{}",
            protection.title, protection.message
        ));
    }
    SessionError::Storage(
        store
            .last_save_error()
            .unwrap_or("日志当前不可写入")
            .to_string(),
    )
}

impl JournalSession {
    pub fn open(
        file_path: impl Into<PathBuf>,
        zone: LocalTimeZone,
        clock: Clock,
        read_only: bool,
    ) -> Result<Self, SessionError> {
        let file_path = file_path.into();
        let data_directory = match file_path.parent() {
            Some(parent) if !parent.as_os_str().is_empty() => parent.to_path_buf(),
            _ => PathBuf::from("."),
        };

        let (instance_lock, operation_lock) = if read_only {
            // Preview mode must not create directories, lock files or any
            // other artifact beside the journal being inspected.
            (None, None)
        } else {
            fs::create_dir_all(&data_directory)?;
            let instance_file = open_lock_file(&data_directory.join("instance.lock"))?;
            try_lock(&instance_file, SessionError::InstanceAlreadyRunning)?;
            let operation_file = open_lock_file(&data_directory.join("journal.lock"))?;
            (Some(instance_file), Some(operation_file))
        };

        let store =
            JournalStore::with_clock_and_zone(&file_path, zone, clock).with_read_only(read_only);
        Ok(Self {
            data_directory,
            file_path,
            read_only,
            store: Mutex::new(store),
            instance_lock,
            operation_lock,
        })
    }

    pub fn data_directory(&self) -> &Path {
        &self.data_directory
    }

    pub fn file_path(&self) -> &Path {
        &self.file_path
    }

    pub fn is_read_only(&self) -> bool {
        self.read_only
    }

    pub fn has_instance_lock(&self) -> bool {
        self.instance_lock.is_some()
    }

    fn lock_store(&self) -> MutexGuard<'_, JournalStore> {
        self.store
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn acquire_operation_lock(&self) -> Result<Option<OperationGuard<'_>>, SessionError> {
        if self.read_only {
            return Ok(None);
        }
        let file = self
            .operation_lock
            .as_ref()
            .ok_or_else(|| SessionError::Storage("缺少进程间日志锁".to_string()))?;
        try_lock(file, SessionError::OperationLocked)?;
        Ok(Some(OperationGuard { file }))
    }

    /// Explicitly load (or reload) the journal from disk. Never writes.
    pub fn load(&self) -> Result<(), SessionError> {
        let mut store = self.lock_store();
        let _guard = self.acquire_operation_lock()?;
        store.load();
        Ok(())
    }

    /// Read-only inspection under the same serialization barrier. If the
    /// disk changed externally or the store was never loaded, reload first so
    /// the snapshot never presents stale memory after a detected external edit.
    pub fn snapshot<T>(
        &self,
        inspect: impl FnOnce(&mut JournalStore) -> T,
    ) -> Result<T, SessionError> {
        let mut store = self.lock_store();
        let _guard = self.acquire_operation_lock()?;
        if *store.load_state() == JournalLoadState::NotLoaded || store.has_external_change() {
            store.load();
        }
        Ok(inspect(&mut store))
    }

    /// Serialized write transaction. The store must have been loaded first;
    /// external disk changes and compatibility write protection are rejected
    /// before the closure can modify anything.
    pub fn write<T>(
        &self,
        operation: impl FnOnce(&mut JournalStore) -> Result<T, SessionError>,
    ) -> Result<T, SessionError> {
        if self.read_only {
            return Err(SessionError::ReadOnly);
        }
        let mut store = self.lock_store();
        let _guard = self.acquire_operation_lock()?;
        if *store.load_state() == JournalLoadState::NotLoaded {
            return Err(SessionError::NotLoaded);
        }
        if !store.ensure_write_ready() {
            return Err(session_write_error(&store));
        }
        if let Some(protection) = store.write_protection() {
            return Err(SessionError::WriteProtected(format!(
                "{}：{}",
                protection.title, protection.message
            )));
        }
        operation(&mut store)
    }

    /// Serialized legacy migration transaction. Read-only preview never runs
    /// migration, creates backups or writes journal files.
    pub fn migrate(&self) -> Result<JournalMigrationReport, SessionError> {
        if self.read_only {
            return Err(SessionError::ReadOnly);
        }
        let mut store = self.lock_store();
        let _guard = self.acquire_operation_lock()?;
        if *store.load_state() == JournalLoadState::NotLoaded || store.has_external_change() {
            store.load();
        }
        Ok(migrate_if_needed(&self.data_directory, &mut store))
    }
}
