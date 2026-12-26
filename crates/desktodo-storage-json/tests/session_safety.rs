use chrono::{TimeZone, Utc};
use desktodo_core::*;
use desktodo_storage_json::*;
use fs4::FileExt;
use serde_json::{json, Value};
use std::fs::{self, OpenOptions};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Barrier};
use std::thread;

fn fixtures_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../fixtures")
}

fn fixture(path: &str) -> Vec<u8> {
    fs::read(fixtures_dir().join(path)).unwrap()
}

fn fixed_time() -> chrono::DateTime<Utc> {
    Utc.with_ymd_and_hms(2026, 12, 23, 12, 0, 0)
        .single()
        .unwrap()
}

fn new_york() -> LocalTimeZone {
    LocalTimeZone::named("America/New_York").unwrap()
}

fn open_session(path: &Path, read_only: bool) -> Result<JournalSession, SessionError> {
    JournalSession::open(path, new_york(), Arc::new(fixed_time) as Clock, read_only)
}

fn revision_of(session: &JournalSession) -> u64 {
    session.snapshot(|store| store.revision()).unwrap()
}

fn directory_names(directory: &Path) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(directory)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
        .collect();
    names.sort();
    names
}

fn todos_payload() -> Vec<u8> {
    serde_json::to_vec(&json!({
        "version": 1,
        "items": [{
            "id": "aaaaaaaa-0000-4000-8000-000000000001",
            "title": "旧版待办：会话时区",
            "isDone": false,
            "createdAt": "2026-07-01T04:30:00.000Z"
        }]
    }))
    .unwrap()
}

#[test]
fn single_instance_lock_blocks_second_writable_session_until_release() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = fixture("journal/v1-full.json");
    fs::write(&journal_path, &original).unwrap();

    let first = open_session(&journal_path, false).unwrap();
    assert!(first.has_instance_lock());
    assert!(first.data_directory() == directory.path());
    assert!(first.file_path() == journal_path.as_path());
    assert!(directory.path().join("instance.lock").is_file());
    assert!(directory.path().join("journal.lock").is_file());
    first.load().unwrap();

    let second = open_session(&journal_path, false);
    assert!(matches!(second, Err(SessionError::InstanceAlreadyRunning)));

    // Read-only previews never lock or create artifacts, even while a
    // writable instance is running, and cannot modify the file.
    let preview = open_session(&journal_path, true).unwrap();
    assert!(!preview.has_instance_lock());
    assert!(preview.is_read_only());
    let preview_entries = preview.snapshot(|store| store.entries().len()).unwrap();
    assert_eq!(preview_entries, 7);
    assert!(matches!(
        preview.write(0, |_| Ok::<(), SessionError>(())),
        Err(SessionError::ReadOnly)
    ));
    assert!(matches!(preview.migrate(), Err(SessionError::ReadOnly)));
    assert_eq!(fs::read(&journal_path).unwrap(), original);

    // A different directory is an independent instance.
    let other_directory = tempfile::tempdir().unwrap();
    let other_path = other_directory.path().join("journal.json");
    let other = open_session(&other_path, false).unwrap();
    assert!(other.has_instance_lock());
    drop(other);

    drop(preview);
    drop(first);
    let restarted = open_session(&journal_path, false).unwrap();
    assert!(restarted.has_instance_lock());
    restarted.load().unwrap();
    assert_eq!(
        restarted.snapshot(|store| store.entries().len()).unwrap(),
        7
    );
}

#[test]
fn open_with_instance_wait_handoff_waits_for_release_without_dual_writers() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = fixture("journal/v1-full.json");
    fs::write(&journal_path, &original).unwrap();

    let first = open_session(&journal_path, false).unwrap();
    assert!(first.has_instance_lock());
    first.load().unwrap();

    // While the previous session still holds instance.lock, waiting is
    // bounded and never opens a second writable session.
    let started = std::time::Instant::now();
    let timed_out = JournalSession::open_with_instance_wait(
        &journal_path,
        new_york(),
        Arc::new(fixed_time) as Clock,
        false,
        std::time::Duration::from_millis(120),
    );
    assert!(matches!(
        timed_out,
        Err(SessionError::InstanceAlreadyRunning)
    ));
    assert!(started.elapsed() >= std::time::Duration::from_millis(100));
    assert!(started.elapsed() < std::time::Duration::from_secs(1));

    // Releasing the old session during the wait lets the same open request
    // acquire the lock and become the only writable session.
    let drop_thread = thread::spawn(move || {
        thread::sleep(std::time::Duration::from_millis(100));
        drop(first);
    });
    let second = JournalSession::open_with_instance_wait(
        &journal_path,
        new_york(),
        Arc::new(fixed_time) as Clock,
        false,
        std::time::Duration::from_secs(2),
    )
    .unwrap();
    drop_thread.join().unwrap();
    assert!(second.has_instance_lock());
    assert!(matches!(
        open_session(&journal_path, false),
        Err(SessionError::InstanceAlreadyRunning)
    ));
    second.load().unwrap();
    assert_eq!(second.snapshot(|store| store.entries().len()).unwrap(), 7);
    assert_eq!(fs::read(&journal_path).unwrap(), original);
    drop(second);
    let restarted = open_session(&journal_path, false).unwrap();
    assert!(restarted.has_instance_lock());
}

#[test]
fn read_only_session_creates_no_files_or_directories_for_valid_corrupt_or_missing() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = fixture("journal/v1-full.json");
    fs::write(&journal_path, &original).unwrap();

    let preview = open_session(&journal_path, true).unwrap();
    assert!(!preview.has_instance_lock());
    assert!(!preview.data_directory().join("instance.lock").exists());
    assert!(!preview.data_directory().join("journal.lock").exists());
    preview.load().unwrap();
    let summary = preview
        .snapshot(|store| (store.load_state().clone(), store.entries().len()))
        .unwrap();
    assert_eq!(summary.0, JournalLoadState::Loaded);
    assert_eq!(summary.1, 7);
    assert!(matches!(
        preview.write(0, |_| Ok::<(), SessionError>(())),
        Err(SessionError::ReadOnly)
    ));
    assert_eq!(fs::read(&journal_path).unwrap(), original);
    assert_eq!(directory_names(directory.path()), vec!["journal.json"]);

    let corrupt_dir = tempfile::tempdir().unwrap();
    let corrupt_path = corrupt_dir.path().join("journal.json");
    let corrupt = b"{ broken json".to_vec();
    fs::write(&corrupt_path, &corrupt).unwrap();
    let corrupt_preview = open_session(&corrupt_path, true).unwrap();
    let state = corrupt_preview
        .snapshot(|store| {
            (
                store.load_state().clone(),
                store.last_load_issue().map(str::to_string),
            )
        })
        .unwrap();
    assert!(matches!(
        state.0,
        JournalLoadState::RecoveredFromCorruption {
            backup_file_name: None,
            writes_blocked: true
        }
    ));
    assert!(state.1.unwrap().contains("只读预览"));
    assert_eq!(fs::read(&corrupt_path).unwrap(), corrupt);
    assert_eq!(directory_names(corrupt_dir.path()), vec!["journal.json"]);

    let missing_root = tempfile::tempdir().unwrap();
    let missing_path = missing_root.path().join("nested").join("journal.json");
    let missing_preview = open_session(&missing_path, true).unwrap();
    assert!(!missing_path.parent().unwrap().exists());
    let (missing_state, missing_entries) = missing_preview
        .snapshot(|store| (store.load_state().clone(), store.entries().len()))
        .unwrap();
    assert_eq!(missing_state, JournalLoadState::Missing);
    assert_eq!(missing_entries, 0);
    assert!(!missing_path.exists());
    assert!(!missing_path.parent().unwrap().exists());
    assert!(matches!(
        missing_preview.write(0, |_| Ok::<(), SessionError>(())),
        Err(SessionError::ReadOnly)
    ));
    assert!(matches!(
        missing_preview.migrate(),
        Err(SessionError::ReadOnly)
    ));
    assert!(!missing_path.parent().unwrap().exists());
}

#[test]
fn read_only_session_never_imports_legacy_files() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let todos = todos_payload();
    fs::write(directory.path().join("todos.json"), &todos).unwrap();

    let preview = open_session(&journal_path, true).unwrap();
    assert!(matches!(preview.migrate(), Err(SessionError::ReadOnly)));
    assert!(!journal_path.exists());
    assert_eq!(
        fs::read(directory.path().join("todos.json")).unwrap(),
        todos
    );
    assert_eq!(directory_names(directory.path()), vec!["todos.json"]);
}

#[test]
fn writable_session_requires_explicit_load_and_rejects_stale_external_writes() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = fixture("journal/v1-full.json");
    fs::write(&journal_path, &original).unwrap();

    let session = open_session(&journal_path, false).unwrap();
    let called = AtomicBool::new(false);
    let result = session.write(0, |store| {
        called.store(true, Ordering::SeqCst);
        store
            .add_collection("未加载写入", None)
            .map(|_| ())
            .ok_or(SessionError::Storage("不应执行".to_string()))
    });
    assert!(matches!(result, Err(SessionError::NotLoaded)));
    assert!(!called.load(Ordering::SeqCst));
    assert_eq!(fs::read(&journal_path).unwrap(), original);

    session.load().unwrap();
    let summary = session
        .snapshot(|store| {
            (
                store.load_state().clone(),
                store.entries().len(),
                store.collections().len(),
            )
        })
        .unwrap();
    assert_eq!(summary, (JournalLoadState::Loaded, 7, 1));
    let loaded_revision = revision_of(&session);

    session
        .write(loaded_revision, |store| {
            store
                .add_collection("本地合集", None)
                .map(|_| ())
                .ok_or(SessionError::Storage("写入失败".to_string()))
        })
        .unwrap();
    let after_write_revision = revision_of(&session);
    assert!(after_write_revision > loaded_revision);
    let local_bytes = fs::read(&journal_path).unwrap();
    assert_ne!(local_bytes, original);

    // Another writer replaces the journal behind this session's back.
    fs::write(&journal_path, &original).unwrap();
    let called = AtomicBool::new(false);
    let conflict = session.write(after_write_revision, |_| {
        called.store(true, Ordering::SeqCst);
        Ok::<(), SessionError>(())
    });
    assert!(matches!(
        conflict,
        Err(SessionError::ExternalModification(_))
    ));
    assert!(!called.load(Ordering::SeqCst));
    assert_eq!(fs::read(&journal_path).unwrap(), original);

    // Reading after the conflict reloads the external data instead of
    // returning stale in-memory state.
    let summary = session
        .snapshot(|store| {
            (
                store.load_state().clone(),
                store.entries().len(),
                store.collections().len(),
            )
        })
        .unwrap();
    assert_eq!(summary, (JournalLoadState::Loaded, 7, 1));
    let refreshed_revision = revision_of(&session);
    assert!(refreshed_revision > after_write_revision);

    let refreshed = session.write(refreshed_revision, |store| {
        store
            .add_collection("重新加载后合集", None)
            .map(|_| ())
            .ok_or(SessionError::Storage("写入失败".to_string()))
    });
    assert!(refreshed.is_ok());
    let saved: Value = serde_json::from_slice(&fs::read(&journal_path).unwrap()).unwrap();
    assert!(saved["collections"]
        .as_array()
        .unwrap()
        .iter()
        .any(|collection| collection["name"] == "重新加载后合集"));
}

#[test]
fn operation_lock_contention_blocks_load_snapshot_write_and_migration() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = fixture("journal/v1-full.json");
    fs::write(&journal_path, &original).unwrap();
    let session = open_session(&journal_path, false).unwrap();
    session.load().unwrap();
    let revision = revision_of(&session);

    let lock_file = OpenOptions::new()
        .read(true)
        .write(true)
        .open(directory.path().join("journal.lock"))
        .unwrap();
    FileExt::try_lock(&lock_file).unwrap();

    assert!(matches!(
        session.snapshot(|store| store.entries().len()),
        Err(SessionError::OperationLocked)
    ));
    assert!(matches!(session.load(), Err(SessionError::OperationLocked)));
    let called = AtomicBool::new(false);
    let blocked_write = session.write(revision, |_| {
        called.store(true, Ordering::SeqCst);
        Ok::<(), SessionError>(())
    });
    assert!(matches!(blocked_write, Err(SessionError::OperationLocked)));
    assert!(!called.load(Ordering::SeqCst));
    assert!(matches!(
        session.migrate(),
        Err(SessionError::OperationLocked)
    ));
    assert_eq!(fs::read(&journal_path).unwrap(), original);

    FileExt::unlock(&lock_file).unwrap();
    drop(lock_file);
    assert_eq!(session.snapshot(|store| store.entries().len()).unwrap(), 7);
    session
        .write(revision, |store| {
            store
                .add_collection("解锁后写入", None)
                .map(|_| ())
                .ok_or(SessionError::Storage("写入失败".to_string()))
        })
        .unwrap();
    let saved: Value = serde_json::from_slice(&fs::read(&journal_path).unwrap()).unwrap();
    assert_eq!(saved["collections"].as_array().unwrap().len(), 2);
}

#[test]
fn concurrent_writes_are_serialized_without_lost_updates() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let session = Arc::new(open_session(&journal_path, false).unwrap());
    session.load().unwrap();

    let workers = 4;
    let per_worker = 5;
    let barrier = Arc::new(Barrier::new(workers));
    let mut handles = Vec::new();
    for worker in 0..workers {
        let session = Arc::clone(&session);
        let barrier = Arc::clone(&barrier);
        handles.push(thread::spawn(move || -> Result<usize, SessionError> {
            barrier.wait();
            for index in 0..per_worker {
                let name = format!("并发合集-{worker}-{index}");
                loop {
                    let revision = session.snapshot(|store| store.revision())?;
                    match session.write(revision, |store| {
                        store
                            .add_collection(&name, None)
                            .map(|_| ())
                            .ok_or(SessionError::Storage("并发写入失败".to_string()))
                    }) {
                        Ok(()) => break,
                        Err(SessionError::StaleRevision { .. }) => continue,
                        Err(error) => return Err(error),
                    }
                }
            }
            Ok(per_worker)
        }));
    }
    for handle in handles {
        assert_eq!(handle.join().unwrap().unwrap(), per_worker);
    }

    let collections = session
        .snapshot(|store| store.collections().to_vec())
        .unwrap();
    assert_eq!(collections.len(), workers * per_worker);
    let mut names: Vec<&str> = collections
        .iter()
        .map(|collection| collection.name.as_str())
        .collect();
    names.sort_unstable();
    names.dedup();
    assert_eq!(names.len(), workers * per_worker);

    let mut reloaded = JournalStore::with_zone(&journal_path, new_york());
    reloaded.load();
    assert_eq!(reloaded.load_state(), &JournalLoadState::Loaded);
    assert_eq!(reloaded.collections().len(), workers * per_worker);
}

#[test]
fn concurrent_migration_runs_once_under_the_session_lock() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    fs::write(directory.path().join("todos.json"), todos_payload()).unwrap();
    let session = Arc::new(open_session(&journal_path, false).unwrap());
    session.load().unwrap();
    assert_eq!(
        session
            .snapshot(|store| store.load_state().clone())
            .unwrap(),
        JournalLoadState::Missing
    );

    let barrier = Arc::new(Barrier::new(2));
    let mut handles = Vec::new();
    for _ in 0..2 {
        let session = Arc::clone(&session);
        let barrier = Arc::clone(&barrier);
        handles.push(thread::spawn(move || {
            barrier.wait();
            session.migrate()
        }));
    }
    let mut performed = 0;
    for handle in handles {
        let report = handle.join().unwrap().unwrap();
        assert!(report.error.is_none(), "{:?}", report.error);
        if report.performed {
            performed += 1;
            assert_eq!(report.imported_todos, 1);
        }
    }
    assert_eq!(performed, 1);

    let (state, entries) = session
        .snapshot(|store| (store.load_state().clone(), store.entries().to_vec()))
        .unwrap();
    assert_eq!(state, JournalLoadState::Loaded);
    assert_eq!(
        entries
            .iter()
            .filter(|entry| entry.text == "旧版待办：会话时区")
            .count(),
        1
    );
    let todo = entries
        .iter()
        .find(|entry| entry.text == "旧版待办：会话时区")
        .unwrap();
    assert_eq!(
        todo.location,
        JournalEntryLocation::Daily {
            date: LocalDate::new(2026, 7, 1)
        }
    );
    let saved: Value = serde_json::from_slice(&fs::read(&journal_path).unwrap()).unwrap();
    assert_eq!(saved["entries"].as_array().unwrap().len(), 1);
}

#[test]
fn session_migration_reloads_external_journal_instead_of_using_stale_state() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let todos = todos_payload();
    fs::write(directory.path().join("todos.json"), &todos).unwrap();
    let session = open_session(&journal_path, false).unwrap();
    session.load().unwrap();
    assert_eq!(
        session
            .snapshot(|store| store.load_state().clone())
            .unwrap(),
        JournalLoadState::Missing
    );

    let external = fixture("journal/v1-full.json");
    fs::write(&journal_path, &external).unwrap();
    let report = session.migrate().unwrap();
    assert!(report.error.is_none(), "{:?}", report.error);
    assert!(!report.performed);
    assert!(report.backups.is_empty());
    assert_eq!(fs::read(&journal_path).unwrap(), external);
    assert_eq!(
        fs::read(directory.path().join("todos.json")).unwrap(),
        todos
    );
    assert_eq!(session.snapshot(|store| store.entries().len()).unwrap(), 7);
    let names = directory_names(directory.path());
    assert!(
        !names.iter().any(|name| name.contains("backup")),
        "{names:?}"
    );
}

#[test]
fn write_protected_loaded_journal_rejects_session_writes() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = br#"{"version":99}"#.to_vec();
    fs::write(&journal_path, &original).unwrap();
    let session = open_session(&journal_path, false).unwrap();
    session.load().unwrap();
    let revision = revision_of(&session);

    let called = AtomicBool::new(false);
    let result = session.write(revision, |_| {
        called.store(true, Ordering::SeqCst);
        Ok::<(), SessionError>(())
    });
    assert!(matches!(result, Err(SessionError::WriteProtected(_))));
    assert!(!called.load(Ordering::SeqCst));
    assert_eq!(fs::read(&journal_path).unwrap(), original);
    let state = session
        .snapshot(|store| {
            (
                store.load_state().clone(),
                store.write_protection().is_some(),
            )
        })
        .unwrap();
    assert_eq!(state, (JournalLoadState::UnsupportedVersion(99), true));
}

#[test]
fn revisions_reject_stale_submissions_and_advance_on_load_and_commit() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let session = open_session(&journal_path, false).unwrap();
    session.load().unwrap();
    let first_revision = revision_of(&session);
    assert!(first_revision >= 1);

    session
        .write(first_revision, |store| {
            store
                .add_collection("修订号合集", None)
                .map(|_| ())
                .ok_or(SessionError::Storage("写入失败".to_string()))
        })
        .unwrap();
    let second_revision = revision_of(&session);
    assert_eq!(second_revision, first_revision + 1);
    let saved_after_commit = fs::read(&journal_path).unwrap();

    let called = AtomicBool::new(false);
    let stale = session.write(first_revision, |_| {
        called.store(true, Ordering::SeqCst);
        Ok::<(), SessionError>(())
    });
    assert!(matches!(
        stale,
        Err(SessionError::StaleRevision {
            expected,
            actual
        }) if expected == first_revision && actual == second_revision
    ));
    assert!(!called.load(Ordering::SeqCst));
    assert_eq!(fs::read(&journal_path).unwrap(), saved_after_commit);
    assert_eq!(
        session.snapshot(|store| store.collections().len()).unwrap(),
        1
    );

    session.load().unwrap();
    let reloaded_revision = revision_of(&session);
    assert!(reloaded_revision > second_revision);
    assert!(matches!(
        session.write(second_revision, |_| Ok::<(), SessionError>(())),
        Err(SessionError::StaleRevision { .. })
    ));
}

#[test]
fn batch_commits_multiple_changes_once_and_rolls_back_whole_batch() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let session = open_session(&journal_path, false).unwrap();
    session.load().unwrap();
    let initial_revision = revision_of(&session);
    let date = LocalDate::new(2026, 12, 23);

    let (collection, entry) = session
        .batch(initial_revision, |data, now| {
            let collection = data
                .add_collection("批量合集", None, now)
                .ok_or_else(|| SessionError::Storage("合集创建失败".to_string()))?;
            let entry = data
                .add_entry(
                    JournalEntryKind::Task,
                    "批量任务",
                    JournalEntryLocation::Daily { date },
                    &[collection.id],
                    None,
                    now,
                )
                .ok_or_else(|| SessionError::Storage("条目创建失败".to_string()))?;
            Ok((collection, entry))
        })
        .unwrap();
    let after_commit_revision = revision_of(&session);
    assert_eq!(
        after_commit_revision,
        initial_revision + 1,
        "batch must perform one commit and one revision bump"
    );
    let snapshot = session
        .snapshot(|store| (store.collections().to_vec(), store.entries().to_vec()))
        .unwrap();
    assert_eq!(snapshot.0.len(), 1);
    assert_eq!(snapshot.0[0].id, collection.id);
    assert_eq!(snapshot.1.len(), 1);
    assert_eq!(snapshot.1[0].id, entry.id);
    assert_eq!(snapshot.1[0].collection_ids, vec![collection.id]);
    let saved = fs::read(&journal_path).unwrap();
    let parsed: Value = serde_json::from_slice(&saved).unwrap();
    assert_eq!(parsed["collections"].as_array().unwrap().len(), 1);
    assert_eq!(parsed["entries"].as_array().unwrap().len(), 1);

    let aborted = session.batch(after_commit_revision, |data, now| {
        data.add_collection("应整体回滚", None, now)
            .ok_or_else(|| SessionError::Storage("合集创建失败".to_string()))?;
        Err::<(), SessionError>(SessionError::Storage("批量中止".to_string()))
    });
    assert!(matches!(aborted, Err(SessionError::Storage(_))));
    assert_eq!(revision_of(&session), after_commit_revision);
    assert_eq!(fs::read(&journal_path).unwrap(), saved);
    let snapshot = session
        .snapshot(|store| (store.collections().to_vec(), store.entries().to_vec()))
        .unwrap();
    assert_eq!(snapshot.0.len(), 1);
    assert_eq!(snapshot.1.len(), 1);

    let called = AtomicBool::new(false);
    let stale = session.batch(after_commit_revision + 1, |_, _| {
        called.store(true, Ordering::SeqCst);
        Ok::<(), SessionError>(())
    });
    assert!(matches!(stale, Err(SessionError::StaleRevision { .. })));
    assert!(!called.load(Ordering::SeqCst));

    session
        .batch(after_commit_revision, |_, _| Ok::<(), SessionError>(()))
        .unwrap();
    assert_eq!(revision_of(&session), after_commit_revision);
    assert_eq!(fs::read(&journal_path).unwrap(), saved);
}

#[test]
fn write_and_batch_with_snapshot_keep_operation_lock_through_inspection() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    fs::write(&journal_path, fixture("journal/v1-full.json")).unwrap();
    let session = open_session(&journal_path, false).unwrap();
    session.load().unwrap();
    let revision = revision_of(&session);
    let operation_lock_path = directory.path().join("journal.lock");

    let inspected = session
        .write_with_snapshot(
            revision,
            |store| {
                store
                    .add_collection("同锁快照", None)
                    .map(|_| ())
                    .ok_or(SessionError::Storage("写入失败".to_string()))
            },
            |store, ()| {
                let probe = OpenOptions::new()
                    .read(true)
                    .write(true)
                    .open(&operation_lock_path)
                    .unwrap();
                assert!(
                    FileExt::try_lock(&probe).is_err(),
                    "operation lock must remain held while building the snapshot"
                );
                (store.revision(), store.collections().len())
            },
        )
        .unwrap();
    assert_eq!(inspected, (revision + 1, 2));

    let batch_revision = revision_of(&session);
    let batch_inspected = session
        .batch_with_snapshot(
            batch_revision,
            |data, now| {
                data.add_entry(
                    JournalEntryKind::Note,
                    "批量同锁快照",
                    JournalEntryLocation::Daily {
                        date: LocalDate::new(2026, 12, 23),
                    },
                    &[],
                    None,
                    now,
                )
                .map(|_| ())
                .ok_or(SessionError::Rejected("批量写入失败".to_string()))
            },
            |store, ()| {
                let probe = OpenOptions::new()
                    .read(true)
                    .write(true)
                    .open(&operation_lock_path)
                    .unwrap();
                assert!(
                    FileExt::try_lock(&probe).is_err(),
                    "operation lock must remain held while inspecting a batch"
                );
                (
                    store.revision(),
                    store
                        .entries()
                        .iter()
                        .filter(|entry| entry.text == "批量同锁快照")
                        .count(),
                )
            },
        )
        .unwrap();
    assert_eq!(batch_inspected, (batch_revision + 1, 1));

    let before_error = revision_of(&session);
    let rejected = session.write_with_snapshot(
        before_error,
        |_| Err::<(), _>(SessionError::Rejected("不写入".to_string())),
        |_, _| panic!("snapshot callback must not run after error"),
    );
    assert!(matches!(rejected, Err(SessionError::Rejected(_))));
    assert_eq!(revision_of(&session), before_error);
}
