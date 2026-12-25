use chrono::{TimeZone, Utc};
use desktodo_core::*;
use desktodo_storage_json::*;
use serde_json::{json, Value};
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
    JournalStore::with_offset(path, 0)
}

fn store_with_clock(path: &Path, seconds_offset: i64) -> JournalStore {
    let base = fixed_time();
    JournalStore::with_clock(
        path,
        0,
        Arc::new(move || base + chrono::Duration::seconds(seconds_offset)),
    )
}

fn uuid(value: &str) -> Uuid {
    Uuid::parse_str(value).unwrap()
}

#[test]
fn v1_full_fixture_round_trip_preserves_semantics() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = fixture("journal/v1-full.json");
    fs::write(&journal_path, &original).unwrap();
    let mut store = store_at(&journal_path);
    store.load();
    assert_eq!(store.load_state(), &JournalLoadState::Loaded);
    assert!(store.write_protection().is_none());
    assert_eq!(store.entries().len(), 7);
    assert_eq!(store.collections().len(), 1);
    assert_eq!(store.daily_reflections().len(), 1);
    assert_eq!(store.monthly_reflections().len(), 1);

    let event_id = uuid("22222222-2222-4222-8222-222222222222");
    let task_id = uuid("33333333-3333-4333-8333-333333333333");
    let source_id = uuid("55555555-5555-4555-8555-555555555555");
    let target_id = uuid("66666666-6666-4666-8666-666666666666");
    let legacy_id = uuid("88888888-8888-4888-8888-888888888888");
    let note_id = uuid("44444444-4444-4444-8444-444444444444");
    let collection_id = uuid("11111111-1111-4111-8111-111111111111");

    let event_created_at = store.data().entry(event_id).unwrap().created_at;
    let event_updated_at = store.data().entry(event_id).unwrap().updated_at;
    assert_eq!(
        event_created_at,
        Utc.with_ymd_and_hms(2026, 12, 21, 1, 0, 0)
            .single()
            .unwrap()
    );
    assert_eq!(event_updated_at, event_created_at);
    assert_eq!(
        store.data().entry(task_id).unwrap().event_id,
        Some(event_id)
    );
    assert_eq!(
        store.data().entry(source_id).unwrap().state,
        JournalEntryState::Migrated
    );
    assert_eq!(
        store.data().entry(source_id).unwrap().migrated_to_id,
        Some(target_id)
    );
    assert_eq!(
        store.data().entry(target_id).unwrap().migrated_from_id,
        Some(source_id)
    );
    let legacy = store.data().entry(legacy_id).unwrap();
    assert_eq!(legacy.state, JournalEntryState::Completed);
    assert_eq!(
        legacy.location,
        JournalEntryLocation::Collection { collection_id }
    );
    assert!(legacy
        .legacy_detail
        .as_ref()
        .unwrap()
        .raw_json
        .as_ref()
        .unwrap()
        .contains("effectiveSeconds"));
    assert_eq!(
        store
            .data()
            .collection_entries(collection_id)
            .iter()
            .map(|e| e.id)
            .collect::<Vec<_>>(),
        vec![
            event_id,
            uuid("44444444-4444-4444-8444-444444444444"),
            uuid("77777777-7777-4777-8777-777777777777"),
            legacy_id
        ]
    );

    assert_eq!(
        store
            .data()
            .daily_reflection(LocalDate::new(2026, 12, 23))
            .unwrap()
            .text,
        "今天推进顺利"
    );
    assert_eq!(
        store
            .data()
            .monthly_reflection(JournalMonth::new(2026, 12))
            .unwrap()
            .review,
        "本月完成迁移准备"
    );
    assert_eq!(
        store
            .data()
            .monthly_reflection(JournalMonth::new(2026, 12))
            .unwrap()
            .next_focus,
        "继续验证跨平台方案"
    );

    // Updating a note writes a v1 file that reloads with every relationship intact.
    assert!(store.update_entry(note_id, Some("会议纪要要点（已核对）"), None));
    let reloaded = {
        let mut reloaded = store_at(&journal_path);
        reloaded.load();
        reloaded
    };
    assert_eq!(reloaded.load_state(), &JournalLoadState::Loaded);
    assert_eq!(reloaded.entries().len(), 7);
    assert_eq!(
        reloaded.data().entry(note_id).unwrap().text,
        "会议纪要要点（已核对）"
    );
    assert_eq!(
        reloaded.data().entry(event_id).unwrap().created_at,
        event_created_at
    );
    assert_eq!(
        reloaded.data().entry(task_id).unwrap().event_id,
        Some(event_id)
    );
    assert_eq!(
        reloaded.data().entry(source_id).unwrap().migrated_to_id,
        Some(target_id)
    );
    assert_eq!(
        reloaded.data().entry(target_id).unwrap().migrated_from_id,
        Some(source_id)
    );
    assert!(reloaded
        .data()
        .entry(legacy_id)
        .unwrap()
        .legacy_detail
        .as_ref()
        .unwrap()
        .raw_json
        .as_ref()
        .unwrap()
        .contains("effectiveSeconds"));
    let written: Value = serde_json::from_slice(&fs::read(&journal_path).unwrap()).unwrap();
    assert_eq!(written["version"], 1);
    assert_eq!(written["entries"].as_array().unwrap().len(), 7);
    assert!(written["entries"][6]["legacyDetail"]["rawJSON"].is_string());
}

#[test]
fn unsupported_unknown_and_incompatible_files_keep_original_bytes() {
    let day = LocalDate::new(2026, 12, 23);
    type LoadStateMatcher = Box<dyn Fn(&JournalLoadState) -> bool>;
    let cases: Vec<(&str, LoadStateMatcher, Option<WriteProtectionKind>)> = vec![
        (
            "journal/unsupported-v99.json",
            Box::new(|state| matches!(state, JournalLoadState::UnsupportedVersion(99))),
            Some(WriteProtectionKind::UnsupportedVersion),
        ),
        (
            "journal/v1-unknown-field.json",
            Box::new(
                |state| matches!(state, JournalLoadState::UnknownField(issue) if issue.contains("futureMetadata")),
            ),
            Some(WriteProtectionKind::UnknownField),
        ),
        (
            "journal/v1-unknown-kind.json",
            Box::new(
                |state| matches!(state, JournalLoadState::UnknownEnumValue(issue) if issue.contains("kind = futureTask")),
            ),
            Some(WriteProtectionKind::UnknownEnumValue),
        ),
        (
            "journal/v1-unknown-state.json",
            Box::new(
                |state| matches!(state, JournalLoadState::UnknownEnumValue(issue) if issue.contains("state = paused")),
            ),
            Some(WriteProtectionKind::UnknownEnumValue),
        ),
        (
            "journal/v1-unknown-location.json",
            Box::new(
                |state| matches!(state, JournalLoadState::UnknownEnumValue(issue) if issue.contains("location.kind = weekly")),
            ),
            Some(WriteProtectionKind::UnknownEnumValue),
        ),
        (
            "journal/v1-missing-field.json",
            Box::new(
                |state| matches!(state, JournalLoadState::IncompatibleStructure(issue) if issue.contains("缺少必要字段") && issue.contains("monthlyReflections")),
            ),
            Some(WriteProtectionKind::IncompatibleStructure),
        ),
        (
            "journal/v1-type-mismatch.json",
            Box::new(
                |state| matches!(state, JournalLoadState::IncompatibleStructure(issue) if issue.contains("字段类型不兼容") && issue.contains("entries")),
            ),
            Some(WriteProtectionKind::IncompatibleStructure),
        ),
        (
            "journal/v1-missing-entry-field.json",
            Box::new(
                |state| matches!(state, JournalLoadState::IncompatibleStructure(issue) if issue.contains("缺少必要字段") && issue.contains("text")),
            ),
            Some(WriteProtectionKind::IncompatibleStructure),
        ),
    ];
    for (fixture_path, matches_state, expected_kind) in cases {
        let directory = tempfile::tempdir().unwrap();
        let journal_path = directory.path().join("journal.json");
        let original = fixture(fixture_path);
        fs::write(&journal_path, &original).unwrap();
        let mut store = store_at(&journal_path);
        store.load();
        assert!(
            matches_state(store.load_state()),
            "{fixture_path}: {:?}",
            store.load_state()
        );
        let protection = store.write_protection().expect("write protection expected");
        assert_eq!(Some(protection.kind), expected_kind, "{fixture_path}");
        assert!(!protection.can_retry_migration);
        assert!(!store.is_writable());
        assert!(!store.initialize_empty_journal_if_needed());
        assert!(store
            .add_entry(
                JournalEntryKind::Note,
                "不应写入",
                JournalEntryLocation::Daily { date: day },
                &[],
                None
            )
            .is_none());
        assert!(store.add_collection("不应创建", None).is_none());
        assert!(matches!(
            store.save_daily_reflection(day, "不应保存"),
            JournalSaveOutcome::Failed(_)
        ));
        assert!(matches!(
            store.save_monthly_reflection(JournalMonth::new(2026, 12), "不应保存", ""),
            JournalSaveOutcome::Failed(_)
        ));
        assert_eq!(fs::read(&journal_path).unwrap(), original, "{fixture_path}");
        let extras: Vec<String> = fs::read_dir(directory.path())
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .filter(|name| name.contains("backup") || name.contains("corrupt"))
            .collect();
        assert!(extras.is_empty(), "{fixture_path}: {extras:?}");
    }
}

#[test]
fn structurally_invalid_values_are_not_treated_as_syntax_corruption() {
    let cases = [
        ("[1, 2, 3]", "根节点"),
        (
            r#"{"version":"1","entries":[],"collections":[],"dailyReflections":[],"monthlyReflections":[]}"#,
            "$.version",
        ),
        (
            r#"{
              "version": 1,
              "entries": [{
                "id": "99999999-9999-4999-8999-999999999999",
                "kind": 42,
                "state": "open",
                "text": "字段类型错误",
                "location": {"kind": "daily", "date": "2026-12-23"},
                "collectionIds": [],
                "createdAt": "2026-12-23T08:00:00.000Z",
                "updatedAt": "2026-12-23T08:00:00.000Z"
              }],
              "collections": [],
              "dailyReflections": [],
              "monthlyReflections": []
            }"#,
            "字段类型不兼容",
        ),
        (
            r#"{
              "version": 1,
              "entries": [{
                "id": "99999999-9999-4999-8999-999999999999",
                "kind": "task",
                "state": "open",
                "text": "坏日期",
                "location": {"kind": "daily", "date": "2026-12-23"},
                "collectionIds": [],
                "createdAt": "not-a-date",
                "updatedAt": "2026-12-23T08:00:00.000Z"
              }],
              "collections": [],
              "dailyReflections": [],
              "monthlyReflections": []
            }"#,
            "字段值不合法",
        ),
    ];
    for (raw, expected) in cases {
        let directory = tempfile::tempdir().unwrap();
        let journal_path = directory.path().join("journal.json");
        fs::write(&journal_path, raw).unwrap();
        let mut store = store_at(&journal_path);
        store.load();
        match store.load_state() {
            JournalLoadState::IncompatibleStructure(issue) => {
                assert!(issue.contains(expected), "{issue} missing {expected}");
            }
            other => panic!("expected incompatibleStructure, got {other:?}"),
        }
        assert_eq!(
            store.write_protection().map(|p| p.kind),
            Some(WriteProtectionKind::IncompatibleStructure)
        );
        assert_eq!(fs::read_to_string(&journal_path).unwrap(), raw);
        let backups: Vec<_> = fs::read_dir(directory.path())
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .filter(|name| name.contains("corrupt") || name.contains("backup"))
            .collect();
        assert!(backups.is_empty());
    }
}

#[test]
fn corrupt_fixture_uses_unique_backup_without_deleting_older_backup() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    let original = fixture("journal/corrupt.json");
    fs::write(&journal_path, &original).unwrap();
    let stamp = fixed_time().timestamp();
    let older_backup = directory
        .path()
        .join(format!("journal.corrupt-{stamp}.json"));
    let older_data = b"older-backup".to_vec();
    fs::write(&older_backup, &older_data).unwrap();

    let mut store = store_with_clock(&journal_path, 0);
    store.load();
    let backup_name = format!("journal.corrupt-{stamp}-2.json");
    assert_eq!(
        store.load_state(),
        &JournalLoadState::RecoveredFromCorruption {
            backup_file_name: Some(backup_name.clone()),
            writes_blocked: false,
        }
    );
    assert_eq!(fs::read(&older_backup).unwrap(), older_data);
    assert_eq!(
        fs::read(directory.path().join(&backup_name)).unwrap(),
        original
    );
    assert!(store.is_empty_journal());
    let entry = store
        .add_entry(
            JournalEntryKind::Note,
            "备份后新记录",
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 23),
            },
            &[],
            None,
        )
        .unwrap();
    let mut reloaded = store_at(&journal_path);
    reloaded.load();
    assert_eq!(reloaded.load_state(), &JournalLoadState::Loaded);
    assert_eq!(
        reloaded
            .entries()
            .iter()
            .map(|e| e.text.clone())
            .collect::<Vec<_>>(),
        vec!["备份后新记录"]
    );
    assert_eq!(reloaded.entries()[0].id, entry.id);
}

#[test]
fn legacy_fixtures_migrate_losslessly_and_idempotently() {
    let directory = tempfile::tempdir().unwrap();
    let todos_path = directory.path().join("todos.json");
    let weekly_path = directory.path().join("weekly-plans.json");
    let todos_data = fixture("legacy/todos-v1.json");
    let weekly_data = fixture("legacy/weekly-plans-v1.json");
    fs::write(&todos_path, &todos_data).unwrap();
    fs::write(&weekly_path, &weekly_data).unwrap();
    let journal_path = directory.path().join("journal.json");
    let mut store = store_with_clock(&journal_path, 0);
    let report = migrate_if_needed(directory.path(), &mut store);
    assert!(report.error.is_none(), "{:?}", report.error);
    assert!(report.performed);
    assert_eq!(report.imported_todos, 2);
    assert_eq!(report.imported_occurrences, 1);
    assert_eq!(report.imported_templates, 1);
    assert_eq!(report.imported_reviews, 1);
    assert_eq!(report.backups.len(), 2);
    assert!(report.issues.is_empty(), "{:?}", report.issues);
    for backup in &report.backups {
        assert!(directory.path().join(backup).exists());
    }
    assert_eq!(fs::read(&todos_path).unwrap(), todos_data);
    assert_eq!(fs::read(&weekly_path).unwrap(), weekly_data);

    store.load();
    assert_eq!(store.load_state(), &JournalLoadState::Loaded);
    let category_id = uuid("bbbbbbbb-0000-4000-8000-000000000001");
    let occurrence_id = uuid("dddddddd-0000-4000-8000-000000000001");
    assert_eq!(store.entries().len(), 5);
    let collection = store
        .collections()
        .iter()
        .find(|c| c.name == "阅读")
        .unwrap();
    assert_eq!(collection.id, category_id);
    assert_eq!(collection.color_hex.as_deref(), Some("#B4690E"));
    let todo = store
        .entries()
        .iter()
        .find(|e| e.text == "旧版待办：整理书桌")
        .unwrap();
    assert_eq!(todo.kind, JournalEntryKind::Task);
    assert_eq!(
        todo.location,
        JournalEntryLocation::Daily {
            date: LocalDate::new(2026, 12, 20)
        }
    );
    assert!(todo
        .legacy_detail
        .as_ref()
        .unwrap()
        .raw_json
        .as_ref()
        .unwrap()
        .contains("keep-me"));
    let occurrence = store.data().entry(occurrence_id).unwrap();
    assert_eq!(
        occurrence.location,
        JournalEntryLocation::Daily {
            date: LocalDate::new(2026, 12, 21)
        }
    );
    assert_eq!(occurrence.state, JournalEntryState::Completed);
    assert!(occurrence.collection_ids.contains(&category_id));
    let occurrence_summary = &occurrence.legacy_detail.as_ref().unwrap().summary;
    assert!(
        occurrence_summary.contains("计时执行记录 1 条"),
        "{occurrence_summary}"
    );
    assert!(
        occurrence_summary.contains("手动实际 5 分钟"),
        "{occurrence_summary}"
    );
    assert!(
        occurrence_summary.contains("旧版实际 28 分钟"),
        "{occurrence_summary}"
    );
    let raw_occ = occurrence
        .legacy_detail
        .as_ref()
        .unwrap()
        .raw_json
        .as_ref()
        .unwrap();
    assert!(raw_occ.contains("effectiveSeconds"));
    assert!(raw_occ.contains("timerAudit"));
    assert!(raw_occ.contains("keep-me"));
    let templates_collection = store
        .collections()
        .iter()
        .find(|c| c.name == "旧版周期模板")
        .unwrap();
    assert!(store
        .data()
        .collection_entries(templates_collection.id)
        .iter()
        .any(|e| e.text == "晨间阅读"));
    assert!(store
        .collections()
        .iter()
        .any(|c| c.name == "旧版周计划归档"));
    let month = JournalMonth::new(2026, 12);
    let monthly = store.data().monthly_reflection(month).unwrap();
    assert!(monthly.review.contains("本周不错"));
    assert!(monthly.next_focus.contains("继续阅读"));
    let raw_monthly = monthly
        .legacy_detail
        .as_ref()
        .unwrap()
        .raw_json
        .as_ref()
        .unwrap();
    assert!(raw_monthly.contains("exceptions"));
    assert!(raw_monthly.contains("weekAudit"));
    assert_eq!(store.data().index_items("晨间阅读", 0).len(), 1);

    let count = store.entries().len();
    let again = migrate_if_needed(directory.path(), &mut store);
    assert!(!again.performed);
    store.load();
    assert_eq!(store.entries().len(), count);
}

#[test]
fn pending_migration_fixture_resumes_only_failed_source() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    fs::write(&journal_path, fixture("journal/v1-pending-migration.json")).unwrap();
    let weekly_data = fixture("legacy/weekly-plans-v1.json");
    fs::write(directory.path().join("weekly-plans.json"), &weekly_data).unwrap();
    let mut store = store_with_clock(&journal_path, 0);
    store.load();
    assert_eq!(store.load_state(), &JournalLoadState::Loaded);
    assert_eq!(store.entries().len(), 1);
    assert_eq!(
        store
            .migration_state()
            .unwrap()
            .pending_sources
            .as_ref()
            .unwrap()[0]
            .file_name,
        "weekly-plans.json"
    );
    let report = migrate_if_needed(directory.path(), &mut store);
    assert!(report.error.is_none());
    assert!(report.performed);
    assert_eq!(report.imported_todos, 0);
    assert_eq!(report.imported_occurrences, 1);
    assert_eq!(report.imported_templates, 1);
    assert_eq!(report.imported_reviews, 1);
    assert!(report.pending_sources.is_empty());
    assert_eq!(store.entries().len(), 4);
    let state = store.migration_state().unwrap();
    assert_eq!(
        state
            .sources
            .iter()
            .map(|s| s.file_name.as_str())
            .collect::<Vec<_>>(),
        vec!["todos.json", "weekly-plans.json"]
    );
    assert!(state.pending_sources.is_none());
    assert_eq!(
        store
            .entries()
            .iter()
            .filter(|e| e
                .legacy_detail
                .as_ref()
                .is_some_and(|d| d.source == "旧版待办"))
            .count(),
        1
    );
    assert_eq!(
        fs::read(directory.path().join("weekly-plans.json")).unwrap(),
        weekly_data
    );
}

#[test]
fn first_migration_failure_blocks_writes_and_retry_unlocks() {
    let directory = tempfile::tempdir().unwrap();
    // A directory named todos.json exists so backup copy fails deterministically
    // on every platform without relying on permission bits.
    fs::create_dir(directory.path().join("todos.json")).unwrap();
    let journal_path = directory.path().join("journal.json");
    let mut store = store_with_clock(&journal_path, 0);
    let report = migrate_if_needed(directory.path(), &mut store);
    assert!(report.error.is_some());
    assert!(!report.performed);
    assert!(!journal_path.exists());
    let protection = store.write_protection().expect("protection");
    assert_eq!(protection.kind, WriteProtectionKind::LegacyMigrationFailed);
    assert!(protection.can_retry_migration);
    assert!(!store.is_writable());

    let day = LocalDate::new(2026, 12, 23);
    assert!(store
        .add_entry(
            JournalEntryKind::Task,
            "迁移失败后不应写入",
            JournalEntryLocation::Daily { date: day },
            &[],
            None
        )
        .is_none());
    assert!(store.add_collection("不应创建", None).is_none());
    assert!(matches!(
        store.save_daily_reflection(day, "不应保存"),
        JournalSaveOutcome::Failed(_)
    ));
    assert!(matches!(
        store.save_monthly_reflection(JournalMonth::new(2026, 12), "不应保存", ""),
        JournalSaveOutcome::Failed(_)
    ));
    assert!(!store.initialize_empty_journal_if_needed());
    assert!(!journal_path.exists());

    // Relaunch while still failing keeps write protection active.
    let mut relaunched = store_with_clock(&journal_path, 10);
    relaunched.load();
    let failed_again = migrate_if_needed(directory.path(), &mut relaunched);
    assert!(failed_again.error.is_some());
    assert_eq!(
        relaunched.write_protection().map(|p| p.kind),
        Some(WriteProtectionKind::LegacyMigrationFailed)
    );
    assert!(relaunched
        .add_entry(
            JournalEntryKind::Note,
            "重启后仍不应写入",
            JournalEntryLocation::Daily { date: day },
            &[],
            None
        )
        .is_none());
    assert!(!journal_path.exists());

    // Fix the legacy file; explicit retry imports and clears the protection.
    fs::remove_dir(directory.path().join("todos.json")).unwrap();
    let todos_data = fixture("legacy/todos-v1.json");
    fs::write(directory.path().join("todos.json"), &todos_data).unwrap();
    let retry = migrate_if_needed(directory.path(), &mut relaunched);
    assert!(retry.error.is_none(), "{:?}", retry.error);
    assert!(retry.performed);
    assert_eq!(retry.imported_todos, 2);
    assert!(relaunched.is_writable());
    assert!(relaunched.write_protection().is_none());
    assert_eq!(relaunched.load_state(), &JournalLoadState::Loaded);
    assert_eq!(relaunched.entries().len(), 2);
    assert_eq!(
        fs::read(directory.path().join("todos.json")).unwrap(),
        todos_data
    );

    let mut restarted = store_at(&journal_path);
    restarted.load();
    assert_eq!(restarted.load_state(), &JournalLoadState::Loaded);
    assert!(restarted.is_writable());
    assert_eq!(restarted.entries().len(), 2);
    assert!(relaunched
        .add_entry(
            JournalEntryKind::Note,
            "迁移完成后可写入",
            JournalEntryLocation::Daily { date: day },
            &[],
            None
        )
        .is_some());
}

#[test]
fn migration_retry_reloads_restored_journal_before_writing() {
    let directory = tempfile::tempdir().unwrap();
    fs::create_dir(directory.path().join("todos.json")).unwrap();
    let journal_path = directory.path().join("journal.json");
    let mut stale = store_with_clock(&journal_path, 0);
    let failed = migrate_if_needed(directory.path(), &mut stale);
    assert!(failed.error.is_some());
    assert_eq!(
        stale.write_protection().map(|p| p.kind),
        Some(WriteProtectionKind::LegacyMigrationFailed)
    );

    // User restores a valid journal while the stale protected store is alive.
    let restored = fixture("journal/v1-full.json");
    fs::write(&journal_path, &restored).unwrap();
    let retry = migrate_if_needed(directory.path(), &mut stale);
    assert!(retry.error.is_none());
    assert!(!retry.performed);
    assert!(retry.backups.is_empty());
    assert_eq!(stale.load_state(), &JournalLoadState::Loaded);
    assert!(stale.is_writable());
    assert!(stale.write_protection().is_none());
    assert_eq!(stale.entries().len(), 7);
    assert!(!stale
        .entries()
        .iter()
        .any(|e| e.text == "旧版待办：整理书桌"));
    assert_eq!(fs::read(&journal_path).unwrap(), restored);
    let backups: Vec<_> = fs::read_dir(directory.path())
        .unwrap()
        .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
        .filter(|name| name.contains("backup"))
        .collect();
    assert!(backups.is_empty(), "{backups:?}");
}

#[test]
fn partial_migration_merges_monthly_reflection_and_retry_is_idempotent() {
    let directory = tempfile::tempdir().unwrap();
    let todos_data = fixture("legacy/todos-v1.json");
    let todos_path = directory.path().join("todos.json");
    let weekly_path = directory.path().join("weekly-plans.json");
    fs::write(&todos_path, &todos_data).unwrap();
    fs::write(&weekly_path, fixture("journal/corrupt.json")).unwrap();
    let journal_path = directory.path().join("journal.json");
    let mut initial = store_with_clock(&journal_path, 0);
    let first = migrate_if_needed(directory.path(), &mut initial);
    assert!(first.error.is_none());
    assert!(first.performed);
    assert_eq!(first.imported_todos, 2);
    assert_eq!(first.pending_sources, vec!["weekly-plans.json"]);

    let month = JournalMonth::new(2026, 12);
    assert_eq!(
        initial.save_monthly_reflection(month, "我自己的月度反思", "我的下月重点"),
        JournalSaveOutcome::Saved
    );

    let weekly_data = fixture("legacy/weekly-plans-v1.json");
    fs::write(&weekly_path, &weekly_data).unwrap();
    let mut store = store_with_clock(&journal_path, 60);
    store.load();
    assert_eq!(store.load_state(), &JournalLoadState::Loaded);
    assert_eq!(
        store
            .migration_state()
            .unwrap()
            .pending_sources
            .as_ref()
            .unwrap()[0]
            .file_name,
        "weekly-plans.json"
    );
    let retry = migrate_if_needed(directory.path(), &mut store);
    assert!(retry.error.is_none(), "{:?}", retry.error);
    assert!(retry.performed);
    assert_eq!(retry.imported_todos, 0);
    assert_eq!(retry.imported_occurrences, 1);
    assert_eq!(retry.imported_templates, 1);
    assert_eq!(retry.imported_reviews, 1);
    assert!(retry.pending_sources.is_empty());
    assert_eq!(
        store
            .migration_state()
            .unwrap()
            .sources
            .iter()
            .map(|s| s.file_name.as_str())
            .collect::<Vec<_>>(),
        vec!["todos.json", "weekly-plans.json"]
    );
    assert!(store.migration_state().unwrap().pending_sources.is_none());
    assert_eq!(
        store
            .monthly_reflections()
            .iter()
            .filter(|r| r.month == month)
            .count(),
        1
    );
    let merged = store.data().monthly_reflection(month).unwrap().clone();
    assert!(merged.review.starts_with("我自己的月度反思"));
    assert!(merged.review.contains("【旧版周复盘·迁移合并】"));
    assert!(merged.review.contains("2026-12-21 周复盘：\n本周不错"));
    assert!(merged.next_focus.starts_with("我的下月重点"));
    assert!(merged.next_focus.contains("【旧版周目标·迁移合并】"));
    assert!(merged
        .next_focus
        .contains("2026-12-21 下周目标：\n继续阅读"));
    let detail = merged.legacy_detail.as_ref().unwrap();
    assert_eq!(detail.source, "旧版周复盘");
    assert!(detail.summary.contains("已保留用户当前月度反思"));
    let raw = detail.raw_json.as_ref().unwrap();
    assert!(raw.contains("weekAudit"));
    assert!(raw.contains("timerAudit"));
    assert_eq!(merged.review.matches("【旧版周复盘·迁移合并】").count(), 1);
    assert_eq!(merged.review.matches("本周不错").count(), 1);
    assert_eq!(
        merged.next_focus.matches("【旧版周目标·迁移合并】").count(),
        1
    );
    assert_eq!(merged.next_focus.matches("继续阅读").count(), 1);
    assert_eq!(fs::read(&weekly_path).unwrap(), weekly_data);

    let repeat = migrate_if_needed(directory.path(), &mut store);
    assert!(!repeat.performed);
    assert_eq!(store.monthly_reflections().len(), 1);
    assert_eq!(
        store.data().monthly_reflection(month).unwrap().review,
        merged.review
    );
    assert_eq!(
        store.data().monthly_reflection(month).unwrap().next_focus,
        merged.next_focus
    );

    // Force weekly to be considered pending again against already-merged text
    // with legacyDetail stripped, exercising content-level dedup on retries.
    let mut root: Value = serde_json::from_slice(&fs::read(&journal_path).unwrap()).unwrap();
    if let Some(reflections) = root["monthlyReflections"].as_array_mut() {
        for reflection in reflections {
            if let Some(object) = reflection.as_object_mut() {
                object.remove("legacyDetail");
            }
        }
    }
    if let Some(entries) = root["entries"].as_array_mut() {
        entries.retain(|entry| {
            let source = entry["legacyDetail"]["source"].as_str().unwrap_or("");
            source != "旧版周计划" && source != "旧版周期模板"
        });
    }
    if let Some(collections) = root["collections"].as_array_mut() {
        collections.retain(|collection| {
            let name = collection["name"].as_str().unwrap_or("");
            !name.starts_with("旧版周期模板")
                && !name.starts_with("旧版周计划归档")
                && name != "阅读"
        });
    }
    if let Some(state) = root["migrationState"].as_object_mut() {
        if let Some(sources) = state.get_mut("sources").and_then(Value::as_array_mut) {
            sources.retain(|source| source["fileName"] != "weekly-plans.json");
        }
        state.insert(
            "pendingSources".to_string(),
            json!([{
                "fileName": "weekly-plans.json",
                "lastError": "格式错误",
                "lastAttemptAt": "2026-12-23T12:00:00.000Z"
            }]),
        );
    }
    fs::write(&journal_path, serde_json::to_vec_pretty(&root).unwrap()).unwrap();
    let mut retry_store = store_with_clock(&journal_path, 180);
    retry_store.load();
    assert_eq!(retry_store.monthly_reflections().len(), 1);
    let forced = migrate_if_needed(directory.path(), &mut retry_store);
    assert!(forced.error.is_none());
    assert!(forced.performed);
    assert!(forced.pending_sources.is_empty());
    assert_eq!(retry_store.monthly_reflections().len(), 1);
    let after = retry_store.data().monthly_reflection(month).unwrap();
    assert_eq!(after.review, merged.review);
    assert_eq!(after.next_focus, merged.next_focus);
    assert_eq!(after.review.matches("【旧版周复盘·迁移合并】").count(), 1);
    assert_eq!(after.review.matches("本周不错").count(), 1);
    assert_eq!(
        after.next_focus.matches("【旧版周目标·迁移合并】").count(),
        1
    );
    assert_eq!(after.next_focus.matches("继续阅读").count(), 1);
}

#[test]
fn failed_save_rolls_back_memory_state() {
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("missing-parent").join("journal.json");
    let mut store = store_at(&journal_path);
    store.load();
    assert_eq!(store.load_state(), &JournalLoadState::Missing);
    let day = LocalDate::new(2026, 12, 23);
    assert!(store
        .add_entry(
            JournalEntryKind::Task,
            "写入应失败",
            JournalEntryLocation::Daily { date: day },
            &[],
            None
        )
        .is_none());
    assert!(store.entries().is_empty());
    assert!(store.last_save_error().is_some());
    match store.save_daily_reflection(day, "保存应失败") {
        JournalSaveOutcome::Failed(message) => assert!(message.contains("保存失败")),
        other => panic!("expected failed outcome, got {other:?}"),
    }
    assert!(store.daily_reflections().is_empty());
}

#[test]
fn clearing_legacy_reflection_keeps_detail_across_reload_and_remigration() {
    let directory = tempfile::tempdir().unwrap();
    let weekly_path = directory.path().join("weekly-plans.json");
    let weekly_data = fixture("legacy/weekly-plans-v1.json");
    fs::write(&weekly_path, &weekly_data).unwrap();
    let journal_path = directory.path().join("journal.json");

    let mut store = store_with_clock(&journal_path, 0);
    let report = migrate_if_needed(directory.path(), &mut store);
    assert!(report.error.is_none(), "{:?}", report.error);
    assert!(report.performed);
    let month = JournalMonth::new(2026, 12);
    let imported = store.data().monthly_reflection(month).unwrap().clone();
    let legacy = imported
        .legacy_detail
        .clone()
        .expect("imported legacy detail");
    assert!(imported.review.contains("本周不错"));
    assert!(imported.next_focus.contains("继续阅读"));

    // Clearing both visible fields must keep the record and raw legacy data.
    assert_eq!(
        store.save_monthly_reflection(month, "", ""),
        JournalSaveOutcome::Saved
    );
    let cleared = store.data().monthly_reflection(month).unwrap().clone();
    assert_eq!(cleared.review, "");
    assert_eq!(cleared.next_focus, "");
    assert_eq!(cleared.legacy_detail, Some(legacy.clone()));
    drop(store);

    // Reopening from disk keeps the cleared fields and legacy detail.
    let mut reloaded = store_with_clock(&journal_path, 30);
    reloaded.load();
    assert_eq!(reloaded.load_state(), &JournalLoadState::Loaded);
    let after_reload = reloaded.data().monthly_reflection(month).unwrap().clone();
    assert_eq!(after_reload.review, "");
    assert_eq!(after_reload.next_focus, "");
    assert_eq!(after_reload.legacy_detail, Some(legacy.clone()));

    // Force the same legacy source to be considered pending again. The
    // already-preserved legacy detail prevents the cleared reflection from
    // being re-merged or duplicated, and the legacy file stays untouched.
    let mut root: Value = serde_json::from_slice(&fs::read(&journal_path).unwrap()).unwrap();
    root["migrationState"]["pendingSources"] = json!([{
        "fileName": "weekly-plans.json",
        "lastError": "上次迁移中断",
        "lastAttemptAt": "2026-12-23T12:00:00.000Z"
    }]);
    fs::write(&journal_path, serde_json::to_vec_pretty(&root).unwrap()).unwrap();

    let mut retried = store_with_clock(&journal_path, 60);
    let second = migrate_if_needed(directory.path(), &mut retried);
    assert!(second.error.is_none(), "{:?}", second.error);
    assert_eq!(retried.monthly_reflections().len(), 1);
    let after_remigration = retried.data().monthly_reflection(month).unwrap().clone();
    assert_eq!(after_remigration.review, "");
    assert_eq!(after_remigration.next_focus, "");
    assert_eq!(after_remigration.legacy_detail, Some(legacy));
    assert_eq!(fs::read(&weekly_path).unwrap(), weekly_data);
}
