use desktodo_core::{
    JournalCollection, JournalDailyReflection, JournalEntry, JournalEntryKind,
    JournalMigrationState, JournalMonthlyReflection, LocalDate,
};
use desktodo_storage_json::{
    DataMode, JournalLoadState, JournalMigrationReport, JournalStore, WriteProtectionKind,
};
use serde::{Deserialize, Serialize};
use std::path::Path;

pub const COMMAND_GET_JOURNAL_SNAPSHOT: &str = "get_journal_snapshot";
pub const COMMAND_RELOAD_JOURNAL: &str = "reload_journal";
pub const COMMAND_RETRY_MIGRATION: &str = "retry_migration";
pub const COMMAND_ADD_RAPID_ENTRY: &str = "add_rapid_entry";
pub const COMMAND_TOGGLE_TASK_COMPLETION: &str = "toggle_task_completion";
pub const COMMAND_DELETE_ENTRY: &str = "delete_entry";
pub const COMMAND_SHIFT_LOCAL_DATE: &str = "shift_local_date";
pub const COMMAND_GET_STARTUP_MIGRATION_REPORT: &str = "get_startup_migration_report";

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WriteProtectionView {
    pub kind: String,
    pub title: String,
    pub message: String,
    pub can_retry_migration: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum JournalDataMode {
    Production,
    Demo,
    Test,
    ReadOnlyPreview,
}

impl From<DataMode> for JournalDataMode {
    fn from(mode: DataMode) -> Self {
        match mode {
            DataMode::Production => Self::Production,
            DataMode::Demo => Self::Demo,
            DataMode::Test => Self::Test,
            DataMode::ReadOnlyPreview => Self::ReadOnlyPreview,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalDateView {
    pub date: String,
    pub weekday: String,
    pub long_date: String,
}

impl LocalDateView {
    pub fn from_date(date: LocalDate) -> Self {
        Self {
            date: date.iso(),
            weekday: date.weekday_name(),
            long_date: date.long_title(),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AddRapidEntryRequest {
    pub expected_revision: u64,
    pub page_date: String,
    pub kind: JournalEntryKind,
    pub raw_text: String,
    pub record_date: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ToggleTaskCompletionRequest {
    pub expected_revision: u64,
    pub entry_id: String,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeleteEntryRequest {
    pub expected_revision: u64,
    pub entry_id: String,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ShiftLocalDateRequest {
    pub date: String,
    pub offset_days: i32,
}

#[derive(Clone, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MigrationReportView {
    pub performed: bool,
    pub imported_todos: i64,
    pub imported_occurrences: i64,
    pub imported_templates: i64,
    pub imported_reviews: i64,
    pub backups: Vec<String>,
    pub issues: Vec<String>,
    pub error: Option<String>,
    pub pending_sources: Vec<String>,
}

impl From<JournalMigrationReport> for MigrationReportView {
    fn from(report: JournalMigrationReport) -> Self {
        Self {
            performed: report.performed,
            imported_todos: report.imported_todos,
            imported_occurrences: report.imported_occurrences,
            imported_templates: report.imported_templates,
            imported_reviews: report.imported_reviews,
            backups: report.backups,
            issues: report.issues,
            error: report.error,
            pending_sources: report.pending_sources,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MigrationOutcomeView {
    pub snapshot: JournalSnapshot,
    pub report: MigrationReportView,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JournalSnapshot {
    pub data_directory: String,
    pub file_exists: bool,
    pub load_state: String,
    pub load_issue: Option<String>,
    pub corrupt_backup_file_name: Option<String>,
    pub write_protection: Option<WriteProtectionView>,
    pub read_only: bool,
    pub writable: bool,
    pub revision: u64,
    pub today: LocalDateView,
    pub data_mode: JournalDataMode,
    pub entries: Vec<JournalEntry>,
    pub collections: Vec<JournalCollection>,
    pub daily_reflections: Vec<JournalDailyReflection>,
    pub monthly_reflections: Vec<JournalMonthlyReflection>,
    pub migration_state: Option<JournalMigrationState>,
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

fn protection_kind_name(kind: WriteProtectionKind) -> &'static str {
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

impl JournalSnapshot {
    pub fn from_store(store: &JournalStore, data_directory: &Path) -> Self {
        Self::from_store_with_mode(store, data_directory, DataMode::Production)
    }

    pub fn from_store_with_mode(
        store: &JournalStore,
        data_directory: &Path,
        mode: DataMode,
    ) -> Self {
        let corrupt_backup_file_name = match store.load_state() {
            JournalLoadState::RecoveredFromCorruption {
                backup_file_name, ..
            } => backup_file_name.clone(),
            _ => None,
        };
        Self {
            data_directory: data_directory.to_string_lossy().to_string(),
            file_exists: store.file_exists(),
            load_state: load_state_name(store.load_state()).to_string(),
            load_issue: store.last_load_issue().map(ToString::to_string),
            corrupt_backup_file_name,
            write_protection: store
                .write_protection()
                .map(|protection| WriteProtectionView {
                    kind: protection_kind_name(protection.kind).to_string(),
                    title: protection.title,
                    message: protection.message,
                    can_retry_migration: protection.can_retry_migration,
                }),
            read_only: store.is_read_only(),
            writable: store.is_writable(),
            revision: store.revision(),
            today: LocalDateView::from_date(store.today()),
            data_mode: mode.into(),
            entries: store.entries().to_vec(),
            collections: store.collections().to_vec(),
            daily_reflections: store.daily_reflections().to_vec(),
            monthly_reflections: store.monthly_reflections().to_vec(),
            migration_state: store.migration_state().cloned(),
        }
    }
}

/// Generates the TypeScript contract. `packages/contracts/src/index.ts` is
/// checked against this output by a Rust test so Rust and TypeScript never
/// drift silently.
pub fn generate_typescript_contract() -> String {
    [
        "// This file is generated by `cargo run -p desktodo-contracts --bin generate_ts`.",
        "// Do not edit by hand; update the Rust contract and regenerate.",
        "",
        "export type JournalEntryKind = \"task\" | \"event\" | \"note\";",
        "export type JournalEntryState =",
        "  | \"open\"",
        "  | \"completed\"",
        "  | \"cancelled\"",
        "  | \"migrated\"",
        "  | \"scheduled\";",
        "export interface JournalMonth { year: number; month: number; }",
        "export type JournalEntryLocation =",
        "  | { kind: \"daily\"; date: string }",
        "  | { kind: \"monthly\"; month: JournalMonth }",
        "  | { kind: \"future\"; month: JournalMonth }",
        "  | { kind: \"collection\"; collectionId: string };",
        "export interface JournalLegacyDetail {",
        "  source: string;",
        "  summary: string;",
        "  rawJSON?: string;",
        "}",
        "export interface JournalEntry {",
        "  id: string;",
        "  kind: JournalEntryKind;",
        "  state: JournalEntryState;",
        "  text: string;",
        "  location: JournalEntryLocation;",
        "  collectionIds: string[];",
        "  eventId?: string;",
        "  createdAt: string;",
        "  updatedAt: string;",
        "  migratedFromId?: string;",
        "  migratedToId?: string;",
        "  legacyDetail?: JournalLegacyDetail;",
        "}",
        "export interface JournalCollection {",
        "  id: string;",
        "  name: string;",
        "  colorHex?: string;",
        "  isArchived: boolean;",
        "  createdAt: string;",
        "  updatedAt: string;",
        "}",
        "export interface JournalDailyReflection {",
        "  date: string;",
        "  text: string;",
        "  updatedAt: string;",
        "}",
        "export interface JournalMonthlyReflection {",
        "  month: JournalMonth;",
        "  review: string;",
        "  nextFocus: string;",
        "  updatedAt: string;",
        "  legacyDetail?: JournalLegacyDetail;",
        "}",
        "export interface JournalMigrationSource {",
        "  fileName: string;",
        "  backupFileName: string;",
        "  itemCount: number;",
        "}",
        "export interface JournalMigrationPendingSource {",
        "  fileName: string;",
        "  lastError: string;",
        "  lastAttemptAt: string;",
        "}",
        "export interface JournalMigrationState {",
        "  migratedAt: string;",
        "  sources: JournalMigrationSource[];",
        "  issues: string[];",
        "  pendingSources?: JournalMigrationPendingSource[];",
        "}",
        "export type JournalLoadState =",
        "  | \"notLoaded\"",
        "  | \"missing\"",
        "  | \"loaded\"",
        "  | \"recoveredFromCorruption\"",
        "  | \"unsupportedVersion\"",
        "  | \"unknownField\"",
        "  | \"unknownEnumValue\"",
        "  | \"incompatibleStructure\";",
        "export type WriteProtectionKind =",
        "  | \"legacyMigrationFailed\"",
        "  | \"unsupportedVersion\"",
        "  | \"unknownField\"",
        "  | \"unknownEnumValue\"",
        "  | \"incompatibleStructure\"",
        "  | \"corruptBackupFailed\"",
        "  | \"externalModification\";",
        "export type JournalDataMode =",
        "  | \"production\"",
        "  | \"demo\"",
        "  | \"test\"",
        "  | \"readOnlyPreview\";",
        "export interface WriteProtectionView {",
        "  kind: WriteProtectionKind;",
        "  title: string;",
        "  message: string;",
        "  canRetryMigration: boolean;",
        "}",
        "export interface LocalDateView {",
        "  date: string;",
        "  weekday: string;",
        "  longDate: string;",
        "}",
        "export interface AddRapidEntryRequest {",
        "  expectedRevision: number;",
        "  pageDate: string;",
        "  kind: JournalEntryKind;",
        "  rawText: string;",
        "  recordDate: string | null;",
        "}",
        "export interface ToggleTaskCompletionRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "}",
        "export interface DeleteEntryRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "}",
        "export interface ShiftLocalDateRequest {",
        "  date: string;",
        "  offsetDays: number;",
        "}",
        "export interface MigrationReportView {",
        "  performed: boolean;",
        "  importedTodos: number;",
        "  importedOccurrences: number;",
        "  importedTemplates: number;",
        "  importedReviews: number;",
        "  backups: string[];",
        "  issues: string[];",
        "  error: string | null;",
        "  pendingSources: string[];",
        "}",
        "export interface MigrationOutcomeView {",
        "  snapshot: JournalSnapshot;",
        "  report: MigrationReportView;",
        "}",
        "export interface JournalSnapshot {",
        "  dataDirectory: string;",
        "  fileExists: boolean;",
        "  loadState: JournalLoadState;",
        "  loadIssue: string | null;",
        "  corruptBackupFileName: string | null;",
        "  writeProtection: WriteProtectionView | null;",
        "  readOnly: boolean;",
        "  writable: boolean;",
        "  revision: number;",
        "  today: LocalDateView;",
        "  dataMode: JournalDataMode;",
        "  entries: JournalEntry[];",
        "  collections: JournalCollection[];",
        "  dailyReflections: JournalDailyReflection[];",
        "  monthlyReflections: JournalMonthlyReflection[];",
        "  migrationState: JournalMigrationState | null;",
        "}",
        "export const COMMANDS = {",
        "  getJournalSnapshot: \"get_journal_snapshot\",",
        "  reloadJournal: \"reload_journal\",",
        "  retryMigration: \"retry_migration\",",
        "  addRapidEntry: \"add_rapid_entry\",",
        "  toggleTaskCompletion: \"toggle_task_completion\",",
        "  deleteEntry: \"delete_entry\",",
        "  shiftLocalDate: \"shift_local_date\",",
        "  getStartupMigrationReport: \"get_startup_migration_report\",",
        "} as const;",
        "",
    ]
    .join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;
    use desktodo_core::{JournalEntryKind, JournalEntryState};
    use std::collections::BTreeSet;
    use std::fs;
    use std::path::PathBuf;

    fn fixture(path: &str) -> Vec<u8> {
        fs::read(
            PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures")
                .join(path),
        )
        .unwrap()
    }

    fn temp_directory(label: &str) -> PathBuf {
        let directory = std::env::temp_dir().join(format!(
            "desktodo-contract-{label}-{}",
            uuid::Uuid::new_v4()
        ));
        fs::create_dir_all(&directory).unwrap();
        directory
    }

    fn object_keys(value: &serde_json::Value) -> BTreeSet<String> {
        value
            .as_object()
            .unwrap()
            .keys()
            .cloned()
            .collect::<BTreeSet<_>>()
    }

    fn strings(items: &[&str]) -> BTreeSet<String> {
        items.iter().map(|item| (*item).to_string()).collect()
    }

    #[test]
    fn typescript_contract_matches_generated_output() {
        // Git for Windows may check text files out with CRLF even though the
        // generated contract always uses LF; normalize before comparing.
        let committed = include_str!("index.ts").replace("\r\n", "\n");
        assert_eq!(
            committed,
            generate_typescript_contract(),
            "packages/contracts/src/index.ts is out of date; run cargo run -p desktodo-contracts --bin generate_ts"
        );
    }

    #[test]
    fn snapshot_serializes_camel_case_and_protection_fields() {
        let directory = temp_directory("protected");
        let stored = directory.join("journal.json");
        fs::write(&stored, b"{\"version\":1}").unwrap();
        let mut store = JournalStore::with_offset(&stored, 0);
        store.load();
        let snapshot = JournalSnapshot::from_store(&store, &directory);
        let value = serde_json::to_value(snapshot).unwrap();
        assert_eq!(value["loadState"], "incompatibleStructure");
        assert_eq!(value["writeProtection"]["kind"], "incompatibleStructure");
        assert_eq!(value["writeProtection"]["canRetryMigration"], false);
        assert_eq!(value["readOnly"], false);
        assert_eq!(value["dataMode"], "production");
        assert!(value["entries"].is_array());
        fs::remove_dir_all(directory).ok();
    }

    #[test]
    fn fixture_snapshot_matches_generated_typescript_surface() {
        let directory = temp_directory("fixture");
        let stored = directory.join("journal.json");
        fs::write(&stored, fixture("journal/v1-full.json")).unwrap();
        let mut store = JournalStore::with_offset(&stored, 0);
        store.load();
        let snapshot = JournalSnapshot::from_store_with_mode(&store, &directory, DataMode::Test);
        let value = serde_json::to_value(&snapshot).unwrap();

        assert_eq!(
            object_keys(&value),
            strings(&[
                "collections",
                "corruptBackupFileName",
                "dailyReflections",
                "dataDirectory",
                "dataMode",
                "entries",
                "fileExists",
                "loadIssue",
                "loadState",
                "migrationState",
                "monthlyReflections",
                "readOnly",
                "revision",
                "today",
                "writable",
                "writeProtection",
            ])
        );
        assert_eq!(value["loadState"], "loaded");
        assert_eq!(value["fileExists"], true);
        assert_eq!(value["readOnly"], false);
        assert_eq!(value["writable"], true);
        assert!(value["revision"].as_u64().unwrap() >= 1);
        assert_eq!(
            object_keys(&value["today"]),
            strings(&["date", "longDate", "weekday"])
        );
        assert_eq!(value["today"]["date"].as_str().unwrap().len(), 10);
        assert_eq!(value["dataMode"], "test");
        assert!(value["writeProtection"].is_null());
        assert_eq!(value["entries"].as_array().unwrap().len(), 7);

        let mut location_kinds = BTreeSet::new();
        for entry in value["entries"].as_array().unwrap() {
            let location = &entry["location"];
            let kind = location["kind"].as_str().unwrap();
            location_kinds.insert(kind.to_string());
            match kind {
                "daily" => assert_eq!(object_keys(location), strings(&["date", "kind"])),
                "monthly" | "future" => {
                    assert_eq!(object_keys(location), strings(&["kind", "month"]));
                    assert_eq!(object_keys(&location["month"]), strings(&["month", "year"]));
                }
                "collection" => {
                    assert_eq!(object_keys(location), strings(&["collectionId", "kind"]))
                }
                other => panic!("unexpected location kind {other}"),
            }
        }
        assert_eq!(
            location_kinds,
            strings(&["collection", "daily", "future", "monthly"])
        );

        let entries = value["entries"].as_array().unwrap();
        let note = entries
            .iter()
            .find(|entry| entry["id"] == "44444444-4444-4444-8444-444444444444")
            .unwrap();
        assert_eq!(
            object_keys(note),
            strings(&[
                "collectionIds",
                "createdAt",
                "id",
                "kind",
                "location",
                "state",
                "text",
                "updatedAt",
            ]),
            "empty optional entry fields must be omitted"
        );
        let assigned_task = entries
            .iter()
            .find(|entry| entry["id"] == "33333333-3333-4333-8333-333333333333")
            .unwrap();
        assert_eq!(
            assigned_task["eventId"],
            "22222222-2222-4222-8222-222222222222"
        );
        let migrated_source = entries
            .iter()
            .find(|entry| entry["id"] == "55555555-5555-4555-8555-555555555555")
            .unwrap();
        assert_eq!(migrated_source["state"], "migrated");
        assert_eq!(
            migrated_source["migratedToId"],
            "66666666-6666-4666-8666-666666666666"
        );
        let migrated_target = entries
            .iter()
            .find(|entry| entry["id"] == "66666666-6666-4666-8666-666666666666")
            .unwrap();
        assert_eq!(
            migrated_target["migratedFromId"],
            "55555555-5555-4555-8555-555555555555"
        );
        let legacy = entries
            .iter()
            .find(|entry| entry["id"] == "88888888-8888-4888-8888-888888888888")
            .unwrap();
        assert_eq!(
            object_keys(&legacy["legacyDetail"]),
            strings(&["rawJSON", "source", "summary"])
        );
        assert!(legacy["legacyDetail"]["rawJSON"]
            .as_str()
            .unwrap()
            .contains("\"effectiveSeconds\":1680"));
        let monthly = &value["monthlyReflections"][0];
        assert_eq!(
            object_keys(monthly),
            strings(&["legacyDetail", "month", "nextFocus", "review", "updatedAt"])
        );
        assert_eq!(
            object_keys(&monthly["legacyDetail"]),
            strings(&["rawJSON", "source", "summary"])
        );
        assert_eq!(
            monthly["month"],
            serde_json::json!({"month": 12, "year": 2026})
        );

        let ts = generate_typescript_contract();
        for key in object_keys(&value) {
            assert!(
                ts.contains(&format!("  {key}:")) || ts.contains(&format!("  {key}?:")),
                "TypeScript contract missing JournalSnapshot field {key}"
            );
        }
        for mode in [
            DataMode::Production,
            DataMode::Demo,
            DataMode::Test,
            DataMode::ReadOnlyPreview,
        ] {
            let dto: JournalDataMode = mode.into();
            let raw = serde_json::to_value(dto).unwrap();
            assert!(
                ts.contains(&format!("\"{}\"", raw.as_str().unwrap())),
                "TypeScript contract missing data mode {raw}"
            );
        }
        let load_states = [
            JournalLoadState::NotLoaded,
            JournalLoadState::Missing,
            JournalLoadState::Loaded,
            JournalLoadState::RecoveredFromCorruption {
                backup_file_name: None,
                writes_blocked: false,
            },
            JournalLoadState::UnsupportedVersion(99),
            JournalLoadState::UnknownField("x".into()),
            JournalLoadState::UnknownEnumValue("x".into()),
            JournalLoadState::IncompatibleStructure("x".into()),
        ];
        for state in &load_states {
            assert!(ts.contains(&format!("\"{}\"", load_state_name(state))));
        }
        let protection_kinds = [
            WriteProtectionKind::LegacyMigrationFailed,
            WriteProtectionKind::UnsupportedVersion,
            WriteProtectionKind::UnknownField,
            WriteProtectionKind::UnknownEnumValue,
            WriteProtectionKind::IncompatibleStructure,
            WriteProtectionKind::CorruptBackupFailed,
            WriteProtectionKind::ExternalModification,
        ];
        for kind in protection_kinds {
            assert!(ts.contains(&format!("\"{}\"", protection_kind_name(kind))));
        }
        for kind in [
            JournalEntryKind::Task,
            JournalEntryKind::Event,
            JournalEntryKind::Note,
        ] {
            assert!(ts.contains(&format!(
                "\"{}\"",
                serde_json::to_value(kind).unwrap().as_str().unwrap()
            )));
        }
        for state in [
            JournalEntryState::Open,
            JournalEntryState::Completed,
            JournalEntryState::Cancelled,
            JournalEntryState::Migrated,
            JournalEntryState::Scheduled,
        ] {
            assert!(ts.contains(&format!(
                "\"{}\"",
                serde_json::to_value(state).unwrap().as_str().unwrap()
            )));
        }
        assert_eq!(ts.matches("export interface JournalSnapshot").count(), 1);
        fs::remove_dir_all(directory).ok();
    }

    #[test]
    fn readonly_and_external_modification_contracts_are_serialized() {
        let directory = temp_directory("readonly");
        let stored = directory.join("journal.json");
        fs::write(&stored, fixture("journal/v1-full.json")).unwrap();
        let mut readonly = JournalStore::with_offset(&stored, 0).with_read_only(true);
        readonly.load();
        let value = serde_json::to_value(JournalSnapshot::from_store_with_mode(
            &readonly,
            &directory,
            DataMode::ReadOnlyPreview,
        ))
        .unwrap();
        assert_eq!(value["readOnly"], true);
        assert_eq!(value["dataMode"], "readOnlyPreview");
        assert!(value["writeProtection"].is_null());

        let mut writable = JournalStore::with_offset(&stored, 0);
        writable.load();
        let external = fixture("journal/v1-pending-migration.json");
        fs::write(&stored, &external).unwrap();
        let day = desktodo_core::LocalDate::new(2026, 12, 23);
        assert!(writable
            .add_entry(
                JournalEntryKind::Note,
                "过期内存不得覆盖",
                desktodo_core::JournalEntryLocation::Daily { date: day },
                &[],
                None,
            )
            .is_none());
        assert_eq!(fs::read(&stored).unwrap(), external);
        let value =
            serde_json::to_value(JournalSnapshot::from_store(&writable, &directory)).unwrap();
        assert_eq!(value["writeProtection"]["kind"], "externalModification");
        assert!(generate_typescript_contract().contains("\"externalModification\""));
        fs::remove_dir_all(directory).ok();
    }
    #[test]
    fn stage_2_1_followup_migration_contracts_are_serialized_and_listed() {
        let ts = generate_typescript_contract();
        assert!(ts.contains(&format!("\"{COMMAND_GET_STARTUP_MIGRATION_REPORT}\"")));
        let report: MigrationReportView = JournalMigrationReport {
            performed: true,
            imported_todos: 2,
            imported_occurrences: 3,
            imported_templates: 1,
            imported_reviews: 4,
            backups: vec!["todos.backup-1.json".into()],
            issues: vec!["weekly-plans.json 迁移失败：格式错误".into()],
            error: Some("部分失败".into()),
            pending_sources: vec!["weekly-plans.json".into()],
        }
        .into();
        let report_value = serde_json::to_value(&report).unwrap();
        assert_eq!(
            object_keys(&report_value),
            strings(&[
                "backups",
                "error",
                "importedOccurrences",
                "importedReviews",
                "importedTemplates",
                "importedTodos",
                "issues",
                "pendingSources",
                "performed",
            ])
        );
        assert_eq!(report_value["pendingSources"][0], "weekly-plans.json");
        for key in [
            "corruptBackupFileName",
            "importedOccurrences",
            "pendingSources",
        ] {
            assert!(ts.contains(key), "TypeScript contract missing key {key}");
        }
    }

    #[test]
    fn stage_2_1_request_contracts_serialize_camel_case_and_commands_are_listed() {
        let ts = generate_typescript_contract();
        for constant in [
            COMMAND_GET_JOURNAL_SNAPSHOT,
            COMMAND_RELOAD_JOURNAL,
            COMMAND_RETRY_MIGRATION,
            COMMAND_ADD_RAPID_ENTRY,
            COMMAND_TOGGLE_TASK_COMPLETION,
            COMMAND_DELETE_ENTRY,
            COMMAND_SHIFT_LOCAL_DATE,
        ] {
            assert!(ts.contains(&format!("\"{constant}\"")));
        }
        let add = serde_json::to_value(AddRapidEntryRequest {
            expected_revision: 3,
            page_date: "2026-12-23".into(),
            kind: JournalEntryKind::Task,
            raw_text: "• 写周报".into(),
            record_date: Some("2026-12-24".into()),
        })
        .unwrap();
        assert_eq!(add["expectedRevision"], 3);
        assert_eq!(add["pageDate"], "2026-12-23");
        assert_eq!(add["kind"], "task");
        assert_eq!(add["rawText"], "• 写周报");
        assert_eq!(add["recordDate"], "2026-12-24");

        let toggle = serde_json::to_value(ToggleTaskCompletionRequest {
            expected_revision: 4,
            entry_id: "entry-1".into(),
        })
        .unwrap();
        assert_eq!(
            object_keys(&toggle),
            strings(&["entryId", "expectedRevision"])
        );
        let delete = serde_json::to_value(DeleteEntryRequest {
            expected_revision: 5,
            entry_id: "entry-2".into(),
        })
        .unwrap();
        assert_eq!(
            object_keys(&delete),
            strings(&["entryId", "expectedRevision"])
        );
        let shift = serde_json::to_value(ShiftLocalDateRequest {
            date: "2026-12-23".into(),
            offset_days: -1,
        })
        .unwrap();
        assert_eq!(object_keys(&shift), strings(&["date", "offsetDays"]));
        let view =
            serde_json::to_value(LocalDateView::from_date(LocalDate::new(2026, 12, 24))).unwrap();
        assert_eq!(view["date"], "2026-12-24");
        assert_eq!(view["weekday"], "星期四");
        assert_eq!(view["longDate"], "2026年12月24日 · 星期四");
    }
}
