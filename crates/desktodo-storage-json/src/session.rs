use crate::{
    migrate_if_needed, Clock, JournalLoadState, JournalMigrationReport, JournalStore,
    WriteProtectionKind,
};
use chrono::{DateTime, Utc};
use desktodo_core::{JournalData, LocalTimeZone};
use fs4::{FileExt, TryLockError};
use std::fs::{self, File, OpenOptions};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};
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
    #[error("界面数据已过期（当前修订号 {actual}，提交修订号 {expected}），请重新载入后再操作")]
    StaleRevision { expected: u64, actual: u64 },
    #[error("文件系统错误：{0}")]
    Io(#[from] std::io::Error),
    #[error("存储错误：{0}")]
    Storage(String),
    #[error("{0}")]
    Rejected(String),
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

fn ensure_revision(store: &JournalStore, expected: u64) -> Result<(), SessionError> {
    let actual = store.revision();
    if actual == expected {
        Ok(())
    } else {
        Err(SessionError::StaleRevision { expected, actual })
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
        Self::open_with_instance_wait(file_path, zone, clock, read_only, Duration::ZERO)
    }

    /// Opens a journal, optionally waiting up to `instance_wait` for the
    /// previous writable session's `instance.lock` to be released during a
    /// bounded exit handoff. While waiting this process has not acquired the
    /// journal instance lock, so the single-writer guarantee is preserved.
    /// Read-only previews never create or wait on lock files.
    pub fn open_with_instance_wait(
        file_path: impl Into<PathBuf>,
        zone: LocalTimeZone,
        clock: Clock,
        read_only: bool,
        instance_wait: Duration,
    ) -> Result<Self, SessionError> {
        const INSTANCE_LOCK_RETRY_INTERVAL: Duration = Duration::from_millis(20);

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
            let deadline = Instant::now() + instance_wait;
            loop {
                match FileExt::try_lock(&instance_file) {
                    Ok(()) => break,
                    Err(TryLockError::WouldBlock) => {
                        let now = Instant::now();
                        if now >= deadline {
                            return Err(SessionError::InstanceAlreadyRunning);
                        }
                        thread::sleep(
                            INSTANCE_LOCK_RETRY_INTERVAL
                                .min(deadline.saturating_duration_since(now)),
                        );
                    }
                    Err(TryLockError::Error(error)) => return Err(SessionError::Io(error)),
                }
            }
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
        self.load_with_snapshot(|_| ())
    }

    /// Loads from disk and builds the result while still holding both the
    /// in-process and inter-process locks, so a returned snapshot can never
    /// race a later mutation.
    pub fn load_with_snapshot<R>(
        &self,
        inspect: impl FnOnce(&JournalStore) -> R,
    ) -> Result<R, SessionError> {
        let mut store = self.lock_store();
        let _guard = self.acquire_operation_lock()?;
        store.load();
        Ok(inspect(&store))
    }

    /// Creates the initial empty journal for a genuinely fresh directory
    /// under the operation lock. Returns whether a file was created.
    pub fn initialize_empty_journal_if_needed(&self) -> Result<bool, SessionError> {
        if self.read_only {
            return Err(SessionError::ReadOnly);
        }
        let mut store = self.lock_store();
        let _guard = self.acquire_operation_lock()?;
        Ok(store.initialize_empty_journal_if_needed())
    }

    /// Read-only inspection under the same serialization barrier. If the
    /// disk changed externally or the store was never loaded, reload first so
    /// the snapshot never presents stale memory after a detected external edit.
    /// The callback receives an immutable store reference and cannot mutate
    /// journal data.
    pub fn snapshot<T>(&self, inspect: impl FnOnce(&JournalStore) -> T) -> Result<T, SessionError> {
        let mut store = self.lock_store();
        let _guard = self.acquire_operation_lock()?;
        if *store.load_state() == JournalLoadState::NotLoaded || store.has_external_change() {
            store.load();
        }
        Ok(inspect(&store))
    }

    fn prepare_write(
        &self,
        store: &mut JournalStore,
        expected_revision: u64,
    ) -> Result<(), SessionError> {
        if *store.load_state() == JournalLoadState::NotLoaded {
            return Err(SessionError::NotLoaded);
        }
        if !store.ensure_write_ready() {
            return Err(session_write_error(store));
        }
        ensure_revision(store, expected_revision)?;
        if let Some(protection) = store.write_protection() {
            return Err(SessionError::WriteProtected(format!(
                "{}：{}",
                protection.title, protection.message
            )));
        }
        Ok(())
    }

    /// Single-write boundary: the closure must attempt exactly one atomic
    /// store mutation (one `JournalStore::*` mutation call). Each successful
    /// call commits once and increments the data revision once. Multi-step
    /// changes must use `batch` instead so they commit together or roll back.
    pub fn write<T>(
        &self,
        expected_revision: u64,
        operation: impl FnOnce(&mut JournalStore) -> Result<T, SessionError>,
    ) -> Result<T, SessionError> {
        self.write_with_snapshot(expected_revision, operation, |_, value| value)
    }

    /// Runs a single-write operation and builds its result snapshot under the
    /// same in-process and inter-process locks. The snapshot callback only
    /// runs after a successful commit (or no-op), so a save can never be
    /// reported as failed merely because a separate snapshot acquisition
    /// could not get the lock.
    pub fn write_with_snapshot<T, R>(
        &self,
        expected_revision: u64,
        operation: impl FnOnce(&mut JournalStore) -> Result<T, SessionError>,
        inspect: impl FnOnce(&JournalStore, T) -> R,
    ) -> Result<R, SessionError> {
        if self.read_only {
            return Err(SessionError::ReadOnly);
        }
        let mut store = self.lock_store();
        let _guard = self.acquire_operation_lock()?;
        self.prepare_write(&mut store, expected_revision)?;
        let value = operation(&mut store)?;
        Ok(inspect(&store, value))
    }

    /// Batch transaction boundary: the closure edits a working copy of
    /// `JournalData` using core business rules and returns an error to abort.
    /// On success the store performs one atomic commit (one revision bump);
    /// on closure error, protection failure, external change or save failure
    /// every in-memory change is rolled back and the revision is unchanged.
    pub fn batch<T>(
        &self,
        expected_revision: u64,
        operation: impl FnOnce(&mut JournalData, DateTime<Utc>) -> Result<T, SessionError>,
    ) -> Result<T, SessionError> {
        self.batch_with_snapshot(expected_revision, operation, |_, value| value)
    }

    /// Batch transaction plus result snapshot under one lock boundary.
    pub fn batch_with_snapshot<T, R>(
        &self,
        expected_revision: u64,
        operation: impl FnOnce(&mut JournalData, DateTime<Utc>) -> Result<T, SessionError>,
        inspect: impl FnOnce(&JournalStore, T) -> R,
    ) -> Result<R, SessionError> {
        if self.read_only {
            return Err(SessionError::ReadOnly);
        }
        let mut store = self.lock_store();
        let _guard = self.acquire_operation_lock()?;
        self.prepare_write(&mut store, expected_revision)?;
        let before = store.snapshot();
        let before_data = store.data.clone();
        let now = store.now();
        let result = match operation(&mut store.data, now) {
            Ok(result) => result,
            Err(error) => {
                store.restore(before);
                return Err(error);
            }
        };
        if store.data != before_data && !store.commit(before, false) {
            return Err(session_write_error(&store));
        }
        Ok(inspect(&store, result))
    }

    /// Serialized legacy migration transaction. Read-only preview never runs
    /// migration, creates backups or writes journal files.
    pub fn migrate(&self) -> Result<JournalMigrationReport, SessionError> {
        self.migrate_with_snapshot(|_, report| report)
    }

    /// Runs legacy migration and exposes the refreshed store and report under
    /// the same lock boundary, so retry callers never need a second lock.
    pub fn migrate_with_snapshot<R>(
        &self,
        inspect: impl FnOnce(&JournalStore, JournalMigrationReport) -> R,
    ) -> Result<R, SessionError> {
        if self.read_only {
            return Err(SessionError::ReadOnly);
        }
        let mut store = self.lock_store();
        let _guard = self.acquire_operation_lock()?;
        if *store.load_state() == JournalLoadState::NotLoaded || store.has_external_change() {
            store.load();
        }
        let report = migrate_if_needed(&self.data_directory, &mut store);
        Ok(inspect(&store, report))
    }
}
