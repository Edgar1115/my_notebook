use chrono::{TimeZone, Utc};
use desktodo_core::*;
use desktodo_storage_json::*;
use serde_json::json;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use uuid::Uuid;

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

fn store_at(path: &Path) -> JournalStore {
    JournalStore::with_clock(path, 0, Arc::new(fixed_time))
}

fn uuid(value: &str) -> Uuid {
    Uuid::parse_str(value).unwrap()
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
            "title": "旧版待办：时区",
            "isDone": false,
            "createdAt": "2026-07-01T04:30:00.000Z"
        }]
    }))
    .unwrap()
}

#[test]
fn not_loaded_store_rejects_every_mutation_and_preserves_existing_file() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = fixture("journal/v1-full.json");
    fs::write(&journal_path, &original).unwrap();

    let mut store = store_at(&journal_path);
    assert_eq!(store.load_state(), &JournalLoadState::NotLoaded);
    assert!(!store.is_writable());
    assert!(store
        .add_entry(
            JournalEntryKind::Task,
            "未加载不可写入",
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 23),
            },
            &[],
            None
        )
        .is_none());
    assert!(store.add_collection("未加载合集", None).is_none());
    assert!(!store.update_entry(
        uuid("33333333-3333-4333-8333-333333333333"),
        Some("不应生效"),
        None
    ));
    assert!(!store.delete_entry(uuid("33333333-3333-4333-8333-333333333333")));
    assert!(!store.delete_collection(uuid("11111111-1111-4111-8111-111111111111")));
    assert!(!store.initialize_empty_journal_if_needed());
    assert!(matches!(
        store.save_daily_reflection(LocalDate::new(2026, 12, 23), "未加载反思"),
        JournalSaveOutcome::Failed(_)
    ));
    assert!(matches!(
        store.save_monthly_reflection(
            JournalMonth::new(2026, 12),
            "未加载月反思",
            "未加载下月重点",
        ),
        JournalSaveOutcome::Failed(_)
    ));

    assert_eq!(store.load_state(), &JournalLoadState::NotLoaded);
    assert!(store.is_empty_journal());
    assert!(store.entries().is_empty());
    assert!(store.collections().is_empty());
    assert!(store.last_save_error().is_some());
    assert_eq!(fs::read(&journal_path).unwrap(), original);
    assert_eq!(directory_names(directory.path()), vec!["journal.json"]);

    store.load();
    assert_eq!(store.load_state(), &JournalLoadState::Loaded);
    assert!(store.add_collection("已加载合集", None).is_some());
    assert_eq!(store.collections().len(), 2);
}

#[test]
fn read_only_store_reads_without_writing_backing_up_or_creating_files() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = fixture("journal/v1-full.json");
    fs::write(&journal_path, &original).unwrap();

    let mut store = store_at(&journal_path).with_read_only(true);
    store.load();
    assert_eq!(store.load_state(), &JournalLoadState::Loaded);
    assert!(store.is_read_only());
    assert!(!store.is_writable());
    assert!(!store.can_run_legacy_migration());
    assert!(store.write_protection().is_none());
    assert_eq!(store.entries().len(), 7);

    let entry_id = uuid("33333333-3333-4333-8333-333333333333");
    let collection_id = uuid("11111111-1111-4111-8111-111111111111");
    assert!(store
        .add_entry(
            JournalEntryKind::Task,
            "只读不可写",
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 23),
            },
            &[],
            None,
        )
        .is_none());
    assert!(store.add_collection("只读合集", None).is_none());
    assert!(!store.update_entry(entry_id, Some("只读修改"), None));
    assert!(!store.update_collection(collection_id, "只读合集改名", None));
    assert!(!store.delete_entry(entry_id));
    assert!(!store.delete_collection(collection_id));
    assert!(!store.initialize_empty_journal_if_needed());
    assert!(matches!(
        store.save_daily_reflection(LocalDate::new(2026, 12, 23), "只读日反思"),
        JournalSaveOutcome::Failed(_)
    ));
    assert!(matches!(
        store.save_monthly_reflection(JournalMonth::new(2026, 12), "只读月反思", "只读重点",),
        JournalSaveOutcome::Failed(_)
    ));

    assert_eq!(store.load_state(), &JournalLoadState::Loaded);
    assert_eq!(store.entries().len(), 7);
    assert_eq!(store.collections().len(), 1);
    assert_eq!(store.data().entry(entry_id).unwrap().text, "准备会议材料");
    assert_eq!(store.data().collection(collection_id).unwrap().name, "项目");
    assert_eq!(store.daily_reflections().len(), 1);
    assert_eq!(store.monthly_reflections().len(), 1);
    assert_eq!(fs::read(&journal_path).unwrap(), original);
    assert_eq!(directory_names(directory.path()), vec!["journal.json"]);
}

#[test]
fn read_only_store_never_backs_up_corruption_or_creates_missing_directories() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let corrupt = b"{ definitely not json".to_vec();
    fs::write(&journal_path, &corrupt).unwrap();

    let mut store = store_at(&journal_path).with_read_only(true);
    store.load();
    assert!(matches!(
        store.load_state(),
        JournalLoadState::RecoveredFromCorruption {
            backup_file_name: None,
            writes_blocked: true
        }
    ));
    let issue = store.last_load_issue().unwrap();
    assert!(issue.contains("只读预览"), "{issue}");
    assert!(store.write_protection().is_none());
    assert!(!store.is_writable());
    assert!(store.add_collection("只读损坏", None).is_none());
    assert_eq!(fs::read(&journal_path).unwrap(), corrupt);
    assert_eq!(directory_names(directory.path()), vec!["journal.json"]);

    let missing_path = directory.path().join("nested").join("journal.json");
    let mut missing = store_at(&missing_path).with_read_only(true);
    missing.load();
    assert_eq!(missing.load_state(), &JournalLoadState::Missing);
    assert!(!missing.initialize_empty_journal_if_needed());
    assert!(missing.add_collection("仍不该创建", None).is_none());
    assert!(!missing_path.exists());
    assert!(!missing_path.parent().unwrap().exists());
}

#[test]
fn read_only_migration_never_imports_backs_up_or_writes() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let todos = todos_payload();
    fs::write(directory.path().join("todos.json"), &todos).unwrap();

    let mut store = store_at(&journal_path).with_read_only(true);
    store.load();
    assert_eq!(store.load_state(), &JournalLoadState::Missing);
    let report = migrate_if_needed(directory.path(), &mut store);
    assert!(report.error.is_some());
    assert!(!report.performed);
    assert!(report.backups.is_empty());
    assert!(report.pending_sources.is_empty());
    assert!(!journal_path.exists());
    assert_eq!(
        fs::read(directory.path().join("todos.json")).unwrap(),
        todos
    );
    assert_eq!(directory_names(directory.path()), vec!["todos.json"]);
    assert_eq!(store.entries().len(), 0);
}

#[test]
fn external_modification_blocks_stale_store_saves_and_keeps_new_bytes() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = fixture("journal/v1-full.json");
    let external = fixture("journal/v1-pending-migration.json");
    assert_ne!(original, external);
    fs::write(&journal_path, &original).unwrap();

    let mut store = store_at(&journal_path);
    store.load();
    assert_eq!(store.load_state(), &JournalLoadState::Loaded);
    assert!(!store.has_external_change());
    let entry_id = uuid("33333333-3333-4333-8333-333333333333");
    let original_text = store.data().entry(entry_id).unwrap().text.clone();
    let entry_count = store.entries().len();
    let collection_count = store.collections().len();

    fs::write(&journal_path, &external).unwrap();
    assert!(store.has_external_change());
    assert!(store.add_collection("过期内存写入", None).is_none());
    assert!(!store.update_entry(entry_id, Some("过期更新"), None));
    assert!(!store.delete_entry(entry_id));
    assert!(matches!(
        store.save_daily_reflection(LocalDate::new(2026, 12, 23), "过期日反思"),
        JournalSaveOutcome::Failed(_)
    ));

    assert_eq!(store.entries().len(), entry_count);
    assert_eq!(store.collections().len(), collection_count);
    assert_eq!(store.data().entry(entry_id).unwrap().text, original_text);
    let protection = store.write_protection().unwrap();
    assert_eq!(protection.kind, WriteProtectionKind::ExternalModification);
    assert!(!protection.can_retry_migration);
    assert!(protection.message.contains("外部修改"));
    assert!(!store.is_writable());
    assert!(store.last_save_error().unwrap().contains("外部修改"));
    assert_eq!(fs::read(&journal_path).unwrap(), external);
    assert_eq!(directory_names(directory.path()), vec!["journal.json"]);

    store.load();
    assert_eq!(store.load_state(), &JournalLoadState::Loaded);
    assert!(!store.has_external_change());
    assert!(store.write_protection().is_none());
    assert!(store.is_writable());
    assert!(store.add_collection("重新加载后写入", None).is_some());
    let reloaded: serde_json::Value =
        serde_json::from_slice(&fs::read(&journal_path).unwrap()).unwrap();
    assert!(reloaded["collections"]
        .as_array()
        .unwrap()
        .iter()
        .any(|collection| collection["name"] == "重新加载后写入"));
}

#[test]
fn external_creation_or_deletion_blocks_stale_missing_and_loaded_stores() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = fixture("journal/v1-full.json");

    let mut missing_store = store_at(&journal_path);
    missing_store.load();
    assert_eq!(missing_store.load_state(), &JournalLoadState::Missing);
    assert!(!missing_store.has_external_change());
    fs::write(&journal_path, &original).unwrap();
    assert!(missing_store.has_external_change());
    assert!(missing_store
        .add_collection("不应覆盖外部新建日志", None)
        .is_none());
    assert_eq!(fs::read(&journal_path).unwrap(), original);
    let protection = missing_store.write_protection().unwrap();
    assert_eq!(protection.kind, WriteProtectionKind::ExternalModification);

    let mut loaded_store = store_at(&journal_path);
    loaded_store.load();
    assert_eq!(loaded_store.load_state(), &JournalLoadState::Loaded);
    fs::remove_file(&journal_path).unwrap();
    assert!(loaded_store.has_external_change());
    assert!(loaded_store
        .add_collection("不应重建被删日志", None)
        .is_none());
    assert!(!journal_path.exists());
    assert!(!loaded_store.is_writable());
    assert_eq!(
        loaded_store.write_protection().unwrap().kind,
        WriteProtectionKind::ExternalModification
    );
}

#[test]
fn migration_rejects_stale_external_change_before_creating_backups() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let mut store = store_at(&journal_path);
    store.load();
    assert!(store
        .add_entry(
            JournalEntryKind::Task,
            "原始任务",
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 23),
            },
            &[],
            None,
        )
        .is_some());
    assert_eq!(store.load_state(), &JournalLoadState::Loaded);
    assert!(store.migration_state().is_none());

    let todos = todos_payload();
    let todos_path = directory.path().join("todos.json");
    fs::write(&todos_path, &todos).unwrap();
    let original = fs::read(&journal_path).unwrap();
    let external = String::from_utf8(original)
        .unwrap()
        .replace("原始任务", "外部任务")
        .into_bytes();
    fs::write(&journal_path, &external).unwrap();
    assert!(store.has_external_change());

    let report = migrate_if_needed(directory.path(), &mut store);
    let error = report.error.unwrap();
    assert!(error.contains("外部修改"), "{error}");
    assert!(!report.performed);
    assert!(report.backups.is_empty());
    assert_eq!(report.imported_todos, 0);
    assert_eq!(fs::read(&journal_path).unwrap(), external);
    assert_eq!(fs::read(&todos_path).unwrap(), todos);
    assert_eq!(
        directory_names(directory.path()),
        vec!["journal.json", "todos.json"]
    );
    assert_eq!(
        store.write_protection().unwrap().kind,
        WriteProtectionKind::ExternalModification
    );
    assert!(!store.is_writable());
}

#[test]
fn store_timezone_controls_migration_index_and_collection_deletion_dates() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let todos = todos_payload();
    fs::write(directory.path().join("todos.json"), &todos).unwrap();

    let new_york = LocalTimeZone::named("America/New_York").unwrap();
    let mut store =
        JournalStore::with_clock_and_zone(&journal_path, new_york.clone(), Arc::new(fixed_time));
    store.load();
    let report = migrate_if_needed(directory.path(), &mut store);
    assert!(report.error.is_none(), "{:?}", report.error);
    assert!(report.performed);
    let todo = store
        .entries()
        .iter()
        .find(|entry| entry.text == "旧版待办：时区")
        .unwrap();
    assert_eq!(
        todo.location,
        JournalEntryLocation::Daily {
            date: LocalDate::new(2026, 7, 1)
        }
    );
    let persisted: serde_json::Value =
        serde_json::from_slice(&fs::read(&journal_path).unwrap()).unwrap();
    let persisted_todo = persisted["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|entry| entry["text"] == "旧版待办：时区")
        .unwrap();
    assert_eq!(persisted_todo["location"]["date"], "2026-07-01");
}

#[test]
fn store_timezone_controls_collection_index_month_and_delete_moved_date() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let creator_time = Utc.with_ymd_and_hms(2026, 7, 1, 4, 30, 0).unwrap();
    let new_york = LocalTimeZone::named("America/New_York").unwrap();
    let creator_clock: Clock = Arc::new(move || creator_time);
    let mut zoned =
        JournalStore::with_clock_and_zone(&journal_path, new_york, creator_clock.clone());
    zoned.load();
    let collection = zoned.add_collection("合集", None).unwrap();
    let entry = zoned
        .add_entry(
            JournalEntryKind::Note,
            "合集笔记",
            JournalEntryLocation::Collection {
                collection_id: collection.id,
            },
            &[],
            None,
        )
        .unwrap();
    let initial = fs::read(&journal_path).unwrap();

    let index_item = |store: &JournalStore, id: Uuid| {
        store
            .index_items("")
            .into_iter()
            .find(|item| item.entry_id == Some(id))
            .unwrap()
    };
    assert_eq!(
        index_item(&zoned, entry.id).month,
        JournalMonth::new(2026, 7)
    );
    assert!(zoned.delete_collection(collection.id));
    assert_eq!(
        zoned.data().entry(entry.id).unwrap().location,
        JournalEntryLocation::Daily {
            date: LocalDate::new(2026, 7, 1)
        }
    );

    fs::write(&journal_path, &initial).unwrap();
    let mut fixed = JournalStore::with_clock(&journal_path, -300, creator_clock);
    fixed.load();
    assert_eq!(
        index_item(&fixed, entry.id).month,
        JournalMonth::new(2026, 6)
    );
    assert!(fixed.delete_collection(collection.id));
    assert_eq!(
        fixed.data().entry(entry.id).unwrap().location,
        JournalEntryLocation::Daily {
            date: LocalDate::new(2026, 6, 30)
        }
    );
}
