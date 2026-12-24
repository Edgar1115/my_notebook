use chrono::{DateTime, Utc};
use desktodo_core::*;
use desktodo_storage_json::*;
use serde::Deserialize;
use std::fs;
use std::path::{Path, PathBuf};

fn fixtures_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../fixtures")
}

fn fixture(path: &str) -> Vec<u8> {
    fs::read(fixtures_dir().join(path)).unwrap()
}

fn uuid(value: &str) -> uuid::Uuid {
    value.parse().unwrap()
}

fn timestamp(value: &str) -> DateTime<Utc> {
    DateTime::parse_from_rfc3339(value)
        .unwrap()
        .with_timezone(&Utc)
}

fn date(value: &str) -> LocalDate {
    LocalDate::from_iso(value).unwrap()
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Manifest {
    manifest_version: u32,
    full_journal: FullJournal,
    legacy_migration: LegacyMigration,
    failure_cases: Vec<FailureCase>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct FullJournal {
    file: String,
    load_state: String,
    entry_count: usize,
    collection_count: usize,
    daily_reflection_count: usize,
    monthly_reflection_count: usize,
    event_id: String,
    event_created_at: String,
    event_updated_at: String,
    task_event_assignment: TaskEventAssignment,
    migrated_pair: MigratedPair,
    legacy_entry: LegacyEntry,
    collection_ids: Vec<String>,
    daily_reflection: DailyReflection,
    monthly_reflection: MonthlyReflection,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TaskEventAssignment {
    entry_id: String,
    event_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MigratedPair {
    source_id: String,
    target_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LegacyEntry {
    id: String,
    state: String,
    collection_id: String,
    raw_contains: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct DailyReflection {
    date: String,
    text: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MonthlyReflection {
    year: i32,
    month: u32,
    review: String,
    next_focus: String,
    legacy_source: String,
    raw_contains: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LegacyMigration {
    todos_file: String,
    weekly_file: String,
    imported_todos: i64,
    imported_occurrences: i64,
    imported_templates: i64,
    imported_reviews: i64,
    entry_count: usize,
    collection_names_contain: Vec<String>,
    todo_texts: Vec<String>,
    todo_raw_contains: Vec<String>,
    occurrence: Occurrence,
    monthly_reflection: LegacyMonthlyReflection,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Occurrence {
    id: String,
    text: String,
    state: String,
    date: String,
    collection_id: String,
    summary_contains: Vec<String>,
    raw_contains: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LegacyMonthlyReflection {
    year: i32,
    month: u32,
    review_contains: Vec<String>,
    next_focus_contains: Vec<String>,
    legacy_source: String,
    raw_contains: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct FailureCase {
    file: String,
    state: String,
    protection: Option<String>,
    issue_contains: Vec<String>,
    bytes_unchanged: bool,
    backup_created: bool,
}

fn load_manifest() -> Manifest {
    serde_json::from_slice(&fixture("compat/cross-language-v1.json")).unwrap()
}

fn load_state_name(state: &JournalLoadState) -> &'static str {
    match state {
        JournalLoadState::NotLoaded => "notLoaded",
        JournalLoadState::Missing => "missing",
        JournalLoadState::Loaded => "loaded",
        JournalLoadState::RecoveredFromCorruption { .. } => "recoveredFromCorruption",
        JournalLoadState::UnsupportedVersion(_) => "unsupportedVersion",
        JournalLoadState::UnknownField(_) => "unknownField",
        JournalLoadState::UnknownEnumValue(_) => "unknownEnumValue",
        JournalLoadState::IncompatibleStructure(_) => "incompatibleStructure",
    }
}

fn protection_name(kind: WriteProtectionKind) -> &'static str {
    match kind {
        WriteProtectionKind::LegacyMigrationFailed => "legacyMigrationFailed",
        WriteProtectionKind::UnsupportedVersion => "unsupportedVersion",
        WriteProtectionKind::UnknownField => "unknownField",
        WriteProtectionKind::UnknownEnumValue => "unknownEnumValue",
        WriteProtectionKind::IncompatibleStructure => "incompatibleStructure",
        WriteProtectionKind::CorruptBackupFailed => "corruptBackupFailed",
        WriteProtectionKind::ExternalModification => "externalModification",
    }
}

fn state_name(state: JournalEntryState) -> &'static str {
    match state {
        JournalEntryState::Open => "open",
        JournalEntryState::Completed => "completed",
        JournalEntryState::Cancelled => "cancelled",
        JournalEntryState::Migrated => "migrated",
        JournalEntryState::Scheduled => "scheduled",
    }
}

fn assert_contains_all(haystack: &str, fragments: &[String], context: &str) {
    for fragment in fragments {
        assert!(
            haystack.contains(fragment),
            "{context}: {haystack:?} does not contain {fragment:?}"
        );
    }
}

fn read_journal_store(path: &Path) -> JournalStore {
    let mut store = JournalStore::with_offset(path, 0);
    store.load();
    store
}

#[test]
fn shared_manifest_full_journal_summary_matches_rust_semantics() {
    let manifest = load_manifest();
    assert_eq!(manifest.manifest_version, 1);
    let expected = manifest.full_journal;
    let directory = tempfile::tempdir().unwrap();
    let journal_path = directory.path().join("journal.json");
    fs::write(&journal_path, fixture(&expected.file)).unwrap();
    let store = read_journal_store(&journal_path);

    assert_eq!(load_state_name(store.load_state()), expected.load_state);
    assert!(store.write_protection().is_none());
    assert_eq!(store.entries().len(), expected.entry_count);
    assert_eq!(store.collections().len(), expected.collection_count);
    assert_eq!(
        store.daily_reflections().len(),
        expected.daily_reflection_count
    );
    assert_eq!(
        store.monthly_reflections().len(),
        expected.monthly_reflection_count
    );
    assert_eq!(
        store.collections().iter().map(|c| c.id).collect::<Vec<_>>(),
        expected
            .collection_ids
            .iter()
            .map(|id| uuid(id))
            .collect::<Vec<_>>()
    );

    let event_id = uuid(&expected.event_id);
    let event = store.data().entry(event_id).unwrap();
    assert_eq!(event.created_at, timestamp(&expected.event_created_at));
    assert_eq!(event.updated_at, timestamp(&expected.event_updated_at));
    let assignment = expected.task_event_assignment;
    assert_eq!(uuid(&assignment.event_id), event_id);
    assert_eq!(
        store
            .data()
            .entry(uuid(&assignment.entry_id))
            .unwrap()
            .event_id,
        Some(event_id)
    );

    let migrated = expected.migrated_pair;
    let source = store.data().entry(uuid(&migrated.source_id)).unwrap();
    let target = store.data().entry(uuid(&migrated.target_id)).unwrap();
    assert_eq!(source.state, JournalEntryState::Migrated);
    assert_eq!(source.migrated_to_id, Some(uuid(&migrated.target_id)));
    assert_eq!(target.migrated_from_id, Some(uuid(&migrated.source_id)));

    let legacy = store.data().entry(uuid(&expected.legacy_entry.id)).unwrap();
    assert_eq!(state_name(legacy.state), expected.legacy_entry.state);
    assert_eq!(
        legacy.location,
        JournalEntryLocation::Collection {
            collection_id: uuid(&expected.legacy_entry.collection_id)
        }
    );
    assert_contains_all(
        legacy
            .legacy_detail
            .as_ref()
            .unwrap()
            .raw_json
            .as_ref()
            .unwrap(),
        &expected.legacy_entry.raw_contains,
        "legacy entry raw JSON",
    );

    let daily = expected.daily_reflection;
    let reflection = store.data().daily_reflection(date(&daily.date)).unwrap();
    assert_eq!(reflection.text, daily.text);
    let monthly = expected.monthly_reflection;
    let month = JournalMonth::new(monthly.year, monthly.month);
    let reflection = store.data().monthly_reflection(month).unwrap();
    assert_eq!(reflection.review, monthly.review);
    assert_eq!(reflection.next_focus, monthly.next_focus);
    let detail = reflection.legacy_detail.as_ref().unwrap();
    assert_eq!(detail.source, monthly.legacy_source);
    assert_contains_all(
        detail.raw_json.as_ref().unwrap(),
        &monthly.raw_contains,
        "monthly raw JSON",
    );
}

#[test]
fn shared_manifest_legacy_migration_summary_matches_rust_semantics() {
    let manifest = load_manifest();
    let expected = manifest.legacy_migration;
    let directory = tempfile::tempdir().unwrap();
    fs::write(
        directory.path().join("todos.json"),
        fixture(&expected.todos_file),
    )
    .unwrap();
    fs::write(
        directory.path().join("weekly-plans.json"),
        fixture(&expected.weekly_file),
    )
    .unwrap();
    let journal_path = directory.path().join("journal.json");
    let mut store = JournalStore::with_offset(&journal_path, 0);
    let report = migrate_if_needed(directory.path(), &mut store);
    assert!(report.error.is_none(), "{:?}", report.error);
    assert!(report.performed);
    assert_eq!(report.imported_todos, expected.imported_todos);
    assert_eq!(report.imported_occurrences, expected.imported_occurrences);
    assert_eq!(report.imported_templates, expected.imported_templates);
    assert_eq!(report.imported_reviews, expected.imported_reviews);
    assert!(report.pending_sources.is_empty());

    store.load();
    assert_eq!(store.load_state(), &JournalLoadState::Loaded);
    assert_eq!(store.entries().len(), expected.entry_count);
    let collection_names: Vec<_> = store
        .collections()
        .iter()
        .map(|c| c.name.as_str())
        .collect();
    for name in &expected.collection_names_contain {
        assert!(
            collection_names.contains(&name.as_str()),
            "missing collection {name}"
        );
    }

    let todo_texts: Vec<_> = store
        .entries()
        .iter()
        .filter(|entry| entry.text.starts_with("旧版待办"))
        .map(|entry| entry.text.as_str())
        .collect();
    assert_eq!(
        todo_texts,
        expected
            .todo_texts
            .iter()
            .map(String::as_str)
            .collect::<Vec<_>>()
    );
    let first_todo = expected.todo_texts.first().unwrap();
    let first_todo_entry = store
        .entries()
        .iter()
        .find(|entry| &entry.text == first_todo)
        .unwrap();
    assert_contains_all(
        first_todo_entry
            .legacy_detail
            .as_ref()
            .unwrap()
            .raw_json
            .as_ref()
            .unwrap(),
        &expected.todo_raw_contains,
        "todo raw JSON",
    );

    let occurrence = expected.occurrence;
    let entry = store.data().entry(uuid(&occurrence.id)).unwrap();
    assert_eq!(entry.text, occurrence.text);
    assert_eq!(state_name(entry.state), occurrence.state);
    assert_eq!(
        entry.location,
        JournalEntryLocation::Daily {
            date: date(&occurrence.date)
        }
    );
    assert!(entry
        .collection_ids
        .contains(&uuid(&occurrence.collection_id)));
    let detail = entry.legacy_detail.as_ref().unwrap();
    assert_contains_all(
        &detail.summary,
        &occurrence.summary_contains,
        "occurrence summary",
    );
    assert_contains_all(
        detail.raw_json.as_ref().unwrap(),
        &occurrence.raw_contains,
        "occurrence raw JSON",
    );

    let monthly = expected.monthly_reflection;
    let month = JournalMonth::new(monthly.year, monthly.month);
    let reflection = store.data().monthly_reflection(month).unwrap();
    assert_contains_all(
        &reflection.review,
        &monthly.review_contains,
        "monthly review",
    );
    assert_contains_all(
        &reflection.next_focus,
        &monthly.next_focus_contains,
        "monthly focus",
    );
    let detail = reflection.legacy_detail.as_ref().unwrap();
    assert_eq!(detail.source, monthly.legacy_source);
    assert_contains_all(
        detail.raw_json.as_ref().unwrap(),
        &monthly.raw_contains,
        "monthly legacy raw JSON",
    );
}

#[test]
fn shared_manifest_failure_paths_match_rust_classification() {
    let manifest = load_manifest();
    for case in manifest.failure_cases {
        let directory = tempfile::tempdir().unwrap();
        let journal_path = directory.path().join("journal.json");
        let original = fixture(&case.file);
        fs::write(&journal_path, &original).unwrap();
        let mut store = read_journal_store(&journal_path);

        assert_eq!(
            load_state_name(store.load_state()),
            case.state,
            "{}",
            case.file
        );
        let issue = store.last_load_issue().unwrap_or_default();
        assert_contains_all(issue, &case.issue_contains, &case.file);

        match case.protection {
            Some(expected_kind) => {
                let protection = store.write_protection().expect("write protection");
                assert_eq!(
                    protection_name(protection.kind),
                    expected_kind,
                    "{}",
                    case.file
                );
                assert!(!protection.can_retry_migration, "{}", case.file);
                assert!(!store.is_writable(), "{}", case.file);
                assert!(store
                    .add_entry(
                        JournalEntryKind::Note,
                        "不应写入",
                        JournalEntryLocation::Daily {
                            date: LocalDate::new(2026, 12, 23)
                        },
                        &[],
                        None,
                    )
                    .is_none());
            }
            None => assert!(store.write_protection().is_none(), "{}", case.file),
        }

        if case.bytes_unchanged {
            assert_eq!(fs::read(&journal_path).unwrap(), original, "{}", case.file);
        }
        let backups: Vec<_> = fs::read_dir(directory.path())
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .filter(|path| {
                path.file_name()
                    .unwrap()
                    .to_string_lossy()
                    .contains("corrupt")
            })
            .collect();
        if case.backup_created {
            assert_eq!(backups.len(), 1, "{}", case.file);
            assert_eq!(fs::read(&backups[0]).unwrap(), original, "{}", case.file);
        } else {
            assert!(backups.is_empty(), "{}: {backups:?}", case.file);
            assert_eq!(fs::read(&journal_path).unwrap(), original, "{}", case.file);
        }
    }
}
