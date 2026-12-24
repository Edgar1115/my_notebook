use crate::AppState;
use desktodo_contracts::{
    AddRapidEntryRequest, DeleteEntryRequest, JournalSnapshot, LocalDateView, MigrationOutcomeView,
    MigrationReportView, ShiftLocalDateRequest, ToggleTaskCompletionRequest,
};
use desktodo_core::{parse_rapid_log, JournalEntryKind, JournalEntryLocation, LocalDate};
use desktodo_storage_json::{DataMode, JournalSession, JournalStore, SessionError};
use std::path::Path;
use tauri::State;
use uuid::Uuid;

pub(crate) fn snapshot_of(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
) -> Result<JournalSnapshot, String> {
    session
        .snapshot(|store| JournalSnapshot::from_store_with_mode(store, data_directory, mode))
        .map_err(|error| error.to_string())
}

/// Runs a single-write operation and returns its result snapshot from inside
/// the same lock boundary. A committed save can therefore never be reported
/// as a failure because a separate snapshot acquisition contended for locks.
pub(crate) fn write_snapshot_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    expected_revision: u64,
    operation: impl FnOnce(&mut JournalStore) -> Result<(), SessionError>,
) -> Result<JournalSnapshot, String> {
    session
        .write_with_snapshot(expected_revision, operation, |store, ()| {
            JournalSnapshot::from_store_with_mode(store, data_directory, mode)
        })
        .map_err(|error| error.to_string())
}

pub(crate) fn parse_entry_id(raw: &str) -> Result<Uuid, SessionError> {
    Uuid::parse_str(raw).map_err(|_| SessionError::Rejected("条目编号无效".to_string()))
}

pub(crate) fn add_rapid_entry_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: AddRapidEntryRequest,
) -> Result<JournalSnapshot, String> {
    let AddRapidEntryRequest {
        expected_revision,
        page_date,
        kind,
        raw_text,
        record_date,
        collection_ids,
        event_id,
    } = request;
    let collection_ids: Vec<Uuid> = collection_ids
        .iter()
        .map(|raw| {
            Uuid::parse_str(raw)
                .map_err(|_| SessionError::Rejected("合集编号无效".to_string()).to_string())
        })
        .collect::<Result<_, _>>()?;
    let event_id = event_id
        .as_deref()
        .map(parse_entry_id)
        .transpose()
        .map_err(|error| error.to_string())?;
    write_snapshot_with(session, data_directory, mode, expected_revision, |store| {
        let page_date = LocalDate::from_iso(&page_date)
            .filter(LocalDate::is_valid)
            .ok_or_else(|| SessionError::Rejected("日期格式无效".to_string()))?;
        let target_date = if kind != JournalEntryKind::Note {
            match record_date.as_deref() {
                Some(raw) => LocalDate::from_iso(raw)
                    .filter(LocalDate::is_valid)
                    .ok_or_else(|| SessionError::Rejected("记录日期格式无效".to_string()))?,
                None => page_date,
            }
        } else {
            page_date
        };
        let parsed = parse_rapid_log(&raw_text, kind)
            .ok_or_else(|| SessionError::Rejected("请输入有效内容".to_string()))?;
        if let Some(event_id) = event_id {
            if parsed.kind != JournalEntryKind::Task {
                return Err(SessionError::Rejected("只有任务可以归属事件".to_string()));
            }
            let valid_event = store
                .data()
                .entry(event_id)
                .is_some_and(|entry| entry.kind == JournalEntryKind::Event);
            if !valid_event {
                return Err(SessionError::Rejected("归属事件不存在".to_string()));
            }
        }
        for &collection_id in &collection_ids {
            let Some(collection) = store.data().collection(collection_id) else {
                return Err(SessionError::Rejected("合集不存在".to_string()));
            };
            if collection.is_archived {
                return Err(SessionError::Rejected("已归档合集不能新增引用".to_string()));
            }
        }
        let added = store.add_entry(
            parsed.kind,
            &parsed.text,
            JournalEntryLocation::Daily { date: target_date },
            &collection_ids,
            if parsed.kind == JournalEntryKind::Task {
                event_id
            } else {
                None
            },
        );
        if added.is_some() {
            Ok(())
        } else {
            let message = store.last_save_error().unwrap_or("记录失败").to_string();
            Err(SessionError::Rejected(message))
        }
    })
}

pub(crate) fn toggle_task_completion_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: ToggleTaskCompletionRequest,
) -> Result<JournalSnapshot, String> {
    let id = parse_entry_id(&request.entry_id).map_err(|error| error.to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            if store.toggle_task_completion(id) {
                Ok(())
            } else {
                let message = store
                    .last_save_error()
                    .unwrap_or("无法完成任务")
                    .to_string();
                Err(SessionError::Rejected(message))
            }
        },
    )
}

pub(crate) fn delete_entry_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: DeleteEntryRequest,
) -> Result<JournalSnapshot, String> {
    let id = parse_entry_id(&request.entry_id).map_err(|error| error.to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            if store.delete_entry(id) {
                Ok(())
            } else {
                let message = store.last_save_error().unwrap_or("删除失败").to_string();
                Err(SessionError::Rejected(message))
            }
        },
    )
}

pub(crate) fn reload_journal_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
) -> Result<JournalSnapshot, String> {
    session
        .load_with_snapshot(|store| {
            JournalSnapshot::from_store_with_mode(store, data_directory, mode)
        })
        .map_err(|error| error.to_string())
}

pub(crate) fn retry_migration_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
) -> Result<MigrationOutcomeView, String> {
    session
        .migrate_with_snapshot(|store, report| MigrationOutcomeView {
            snapshot: JournalSnapshot::from_store_with_mode(store, data_directory, mode),
            report: report.into(),
        })
        .map_err(|error| error.to_string())
}

#[tauri::command]
pub fn get_startup_migration_report(state: State<'_, AppState>) -> Option<MigrationReportView> {
    state.startup_migration_report.clone()
}

#[tauri::command]
pub fn get_journal_snapshot(state: State<'_, AppState>) -> Result<JournalSnapshot, String> {
    snapshot_of(&state.session, &state.data_directory, state.data_mode)
}

/// Explicitly reload the journal from disk. Also recovers a writable session
/// after the UI was told its revision was stale or the file changed externally.
#[tauri::command]
pub fn reload_journal(state: State<'_, AppState>) -> Result<JournalSnapshot, String> {
    reload_journal_with(&state.session, &state.data_directory, state.data_mode)
}

/// Retry legacy migration from the write-protection banner when the Rust
/// snapshot reports `canRetryMigration`.
#[tauri::command]
pub fn retry_migration(state: State<'_, AppState>) -> Result<MigrationOutcomeView, String> {
    retry_migration_with(&state.session, &state.data_directory, state.data_mode)
}

/// Single-write rapid-log command. Parsing prefixes, normalization, date
/// targeting and persistence all happen in Rust core; React sends raw text.
#[tauri::command]
pub fn add_rapid_entry(
    state: State<'_, AppState>,
    request: AddRapidEntryRequest,
) -> Result<JournalSnapshot, String> {
    add_rapid_entry_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn toggle_task_completion(
    state: State<'_, AppState>,
    request: ToggleTaskCompletionRequest,
) -> Result<JournalSnapshot, String> {
    toggle_task_completion_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn delete_entry(
    state: State<'_, AppState>,
    request: DeleteEntryRequest,
) -> Result<JournalSnapshot, String> {
    delete_entry_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

/// Local-date arithmetic for daily navigation; validates and normalizes ISO
/// dates in Rust and returns the Swift-compatible weekday/long date labels.
#[tauri::command]
pub fn shift_local_date(request: ShiftLocalDateRequest) -> Result<LocalDateView, String> {
    let date = LocalDate::from_iso(&request.date)
        .filter(LocalDate::is_valid)
        .ok_or_else(|| "日期格式无效".to_string())?;
    let shifted = date
        .checked_adding_days(i64::from(request.offset_days))
        .filter(LocalDate::is_valid)
        .ok_or_else(|| "日期超出有效范围".to_string())?;
    Ok(LocalDateView::from_date(shifted))
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::{TimeZone, Utc};
    use desktodo_core::LocalTimeZone;
    use std::fs;
    use std::path::PathBuf;
    use std::sync::Arc;

    fn fixtures_dir() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../fixtures")
    }

    fn fixed_time() -> chrono::DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 12, 23, 12, 0, 0)
            .single()
            .unwrap()
    }

    fn open_at(path: &Path, read_only: bool) -> JournalSession {
        JournalSession::open(
            path,
            LocalTimeZone::fixed(480),
            Arc::new(fixed_time) as desktodo_storage_json::Clock,
            read_only,
        )
        .unwrap()
    }

    fn setup(journal: Option<&str>) -> (tempfile::TempDir, JournalSession, PathBuf, DataMode) {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        if let Some(name) = journal {
            fs::copy(fixtures_dir().join(name), &path).unwrap();
        }
        let session = open_at(&path, false);
        session.load().unwrap();
        (directory, session, path, DataMode::Test)
    }

    fn snapshot(session: &JournalSession, directory: &Path, mode: DataMode) -> JournalSnapshot {
        snapshot_of(session, directory, mode).unwrap()
    }

    #[test]
    fn rapid_log_command_parses_symbols_normalizes_and_targets_dates() {
        let (directory, session, path, mode) = setup(None);
        let first = snapshot(&session, directory.path(), mode);
        assert!(first.writable);
        assert_eq!(first.revision, 1);
        assert_eq!(first.today.date, "2026-12-23");
        assert_eq!(first.today.weekday, "星期三");
        assert_eq!(first.today.long_date, "2026年12月23日 · 星期三");

        let after_task = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: first.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Task,
                raw_text: "  写   周报  ".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        assert_eq!(after_task.revision, first.revision + 1);
        let task = after_task
            .entries
            .iter()
            .find(|entry| entry.text == "写 周报")
            .expect("normalized task");
        assert_eq!(task.kind, JournalEntryKind::Task);
        assert_eq!(task.state, desktodo_core::JournalEntryState::Open);
        assert_eq!(
            task.location,
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 23)
            }
        );

        let after_event = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: after_task.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Event,
                raw_text: "○ 产品评审".into(),
                record_date: Some("2026-12-25".into()),
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        assert_eq!(after_event.revision, after_task.revision + 1);
        let event = after_event
            .entries
            .iter()
            .find(|entry| entry.text == "产品评审")
            .expect("event symbol stripped");
        assert_eq!(event.kind, JournalEntryKind::Event);
        assert_eq!(
            event.location,
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 25)
            }
        );

        let after_note = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: after_event.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Note,
                raw_text: "– 一个想法".into(),
                record_date: Some("2026-12-30".into()),
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        let note = after_note
            .entries
            .iter()
            .find(|entry| entry.text == "一个想法")
            .expect("note");
        assert_eq!(note.kind, JournalEntryKind::Note);
        assert_eq!(
            note.location,
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 23)
            },
            "notes ignore the optional record date"
        );

        let after_override = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: after_note.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Note,
                raw_text: "• 前缀覆盖为任务".into(),
                record_date: Some("2026-12-26".into()),
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        let overridden = after_override
            .entries
            .iter()
            .find(|entry| entry.text == "前缀覆盖为任务")
            .expect("prefix override");
        assert_eq!(overridden.kind, JournalEntryKind::Task);
        assert_eq!(
            overridden.location,
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 23)
            }
        );
        assert_eq!(after_override.entries.len(), 4);
        assert_eq!(after_override.revision, after_note.revision + 1);

        let before_error = after_override.revision;
        let empty_error = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: before_error,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Task,
                raw_text: "   ".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(empty_error.contains("请输入有效内容"));
        let invalid_date = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: before_error,
                page_date: "2026-02-30".into(),
                kind: JournalEntryKind::Task,
                raw_text: "日期无效".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(invalid_date.contains("日期格式无效"));
        let unchanged = snapshot(&session, directory.path(), mode);
        assert_eq!(unchanged.revision, before_error);
        assert_eq!(unchanged.entries.len(), 4);

        let disk: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert_eq!(disk["entries"].as_array().unwrap().len(), 4);
    }

    #[test]
    fn toggle_and_delete_commands_validate_revision_and_persist_across_restart() {
        let (directory, session, path, mode) = setup(None);
        let loaded = snapshot(&session, directory.path(), mode);
        let after_first = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: loaded.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Task,
                raw_text: "任务一".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        let task_one = after_first
            .entries
            .iter()
            .find(|entry| entry.text == "任务一")
            .unwrap()
            .id
            .to_string();
        let bytes_before_stale = fs::read(&path).unwrap();

        let stale_toggle = toggle_task_completion_with(
            &session,
            directory.path(),
            mode,
            ToggleTaskCompletionRequest {
                expected_revision: loaded.revision,
                entry_id: task_one.clone(),
            },
        )
        .unwrap_err();
        assert!(stale_toggle.contains("界面数据已过期"));
        assert_eq!(fs::read(&path).unwrap(), bytes_before_stale);
        let unchanged = snapshot(&session, directory.path(), mode);
        assert_eq!(unchanged.revision, after_first.revision);

        let completed = toggle_task_completion_with(
            &session,
            directory.path(),
            mode,
            ToggleTaskCompletionRequest {
                expected_revision: unchanged.revision,
                entry_id: task_one.clone(),
            },
        )
        .unwrap();
        assert_eq!(completed.revision, unchanged.revision + 1);
        assert_eq!(
            completed
                .entries
                .iter()
                .find(|entry| entry.id.to_string() == task_one)
                .unwrap()
                .state,
            desktodo_core::JournalEntryState::Completed
        );

        let after_second = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: completed.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Note,
                raw_text: "待删除笔记".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        let note_id = after_second
            .entries
            .iter()
            .find(|entry| entry.text == "待删除笔记")
            .unwrap()
            .id
            .to_string();

        let stale_delete = delete_entry_with(
            &session,
            directory.path(),
            mode,
            DeleteEntryRequest {
                expected_revision: after_second.revision - 1,
                entry_id: note_id.clone(),
            },
        )
        .unwrap_err();
        assert!(stale_delete.contains("界面数据已过期"));
        let invalid_id = delete_entry_with(
            &session,
            directory.path(),
            mode,
            DeleteEntryRequest {
                expected_revision: after_second.revision,
                entry_id: "not-a-uuid".into(),
            },
        )
        .unwrap_err();
        assert!(invalid_id.contains("条目编号无效"));

        let deleted = delete_entry_with(
            &session,
            directory.path(),
            mode,
            DeleteEntryRequest {
                expected_revision: after_second.revision,
                entry_id: note_id.clone(),
            },
        )
        .unwrap();
        assert_eq!(deleted.revision, after_second.revision + 1);
        assert!(!deleted
            .entries
            .iter()
            .any(|entry| entry.id.to_string() == note_id));

        let missing_toggle = toggle_task_completion_with(
            &session,
            directory.path(),
            mode,
            ToggleTaskCompletionRequest {
                expected_revision: deleted.revision,
                entry_id: note_id,
            },
        )
        .unwrap_err();
        assert!(missing_toggle.contains("无法完成任务"));

        drop(session);
        let reopened = open_at(&path, false);
        reopened.load().unwrap();
        let restored = snapshot(&reopened, directory.path(), mode);
        assert_eq!(restored.entries.len(), 1);
        let persisted = &restored.entries[0];
        assert_eq!(persisted.text, "任务一");
        assert_eq!(persisted.id.to_string(), task_one);
        assert_eq!(persisted.state, desktodo_core::JournalEntryState::Completed);
        assert!(restored.writable);
        assert_eq!(restored.revision, 1);
    }

    #[test]
    fn mutations_respect_write_protection_and_external_changes() {
        let (protected_dir, protected_session, protected_path, mode) =
            setup(Some("journal/v1-unknown-kind.json"));
        let protected = snapshot(&protected_session, protected_dir.path(), mode);
        assert!(!protected.writable);
        assert_eq!(
            protected.write_protection.as_ref().unwrap().kind,
            "unknownEnumValue"
        );
        let protected_bytes = fs::read(&protected_path).unwrap();
        let error = add_rapid_entry_with(
            &protected_session,
            protected_dir.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: protected.revision,
                page_date: protected.today.date.clone(),
                kind: JournalEntryKind::Task,
                raw_text: "不应写入".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(error.contains("已禁止写入") || error.contains("写保护") || error.contains("未知"));
        let protected_entry_id = "33333333-3333-4333-8333-333333333333".to_string();
        let toggle_error = toggle_task_completion_with(
            &protected_session,
            protected_dir.path(),
            mode,
            ToggleTaskCompletionRequest {
                expected_revision: protected.revision,
                entry_id: protected_entry_id.clone(),
            },
        )
        .unwrap_err();
        assert!(
            toggle_error.contains("已禁止写入")
                || toggle_error.contains("写保护")
                || toggle_error.contains("未知")
                || toggle_error.contains("无法完成任务")
        );
        let delete_error = delete_entry_with(
            &protected_session,
            protected_dir.path(),
            mode,
            DeleteEntryRequest {
                expected_revision: protected.revision,
                entry_id: protected_entry_id,
            },
        )
        .unwrap_err();
        assert!(
            delete_error.contains("已禁止写入")
                || delete_error.contains("写保护")
                || delete_error.contains("未知")
                || delete_error.contains("删除失败")
        );
        assert_eq!(fs::read(&protected_path).unwrap(), protected_bytes);
        assert_eq!(
            snapshot(&protected_session, protected_dir.path(), mode).revision,
            protected.revision
        );

        let (directory, session, path, mode) = setup(Some("journal/v1-full.json"));
        let initial = snapshot(&session, directory.path(), mode);
        let initial_count = initial.entries.len();
        let open_task_id = initial
            .entries
            .iter()
            .find(|entry| {
                entry.kind == JournalEntryKind::Task
                    && entry.state == desktodo_core::JournalEntryState::Open
            })
            .or_else(|| {
                initial
                    .entries
                    .iter()
                    .find(|entry| entry.kind == JournalEntryKind::Task)
            })
            .expect("fixture task")
            .id
            .to_string();
        let external_bytes =
            fs::read(fixtures_dir().join("journal/v1-pending-migration.json")).unwrap();
        fs::write(&path, &external_bytes).unwrap();

        let stale_error = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: initial.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Task,
                raw_text: "覆盖外部内容".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(stale_error.contains("外部修改"));
        assert_eq!(fs::read(&path).unwrap(), external_bytes);

        let toggle_error = toggle_task_completion_with(
            &session,
            directory.path(),
            mode,
            ToggleTaskCompletionRequest {
                expected_revision: initial.revision,
                entry_id: open_task_id,
            },
        )
        .unwrap_err();
        assert!(toggle_error.contains("外部修改"));
        assert_eq!(fs::read(&path).unwrap(), external_bytes);

        let reloaded = reload_journal_with(&session, directory.path(), mode).unwrap();
        assert!(reloaded.writable);
        assert!(reloaded.revision > initial.revision);
        assert!(!reloaded.entries.is_empty());
        let after_add = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: reloaded.revision,
                page_date: reloaded.today.date.clone(),
                kind: JournalEntryKind::Task,
                raw_text: "重载后新增".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        assert_eq!(after_add.entries.len(), reloaded.entries.len() + 1);
        assert_ne!(after_add.entries.len(), initial_count - 1);
    }

    #[test]
    fn read_only_mode_rejects_mutation_commands_and_preserves_file() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        let original = fs::read(fixtures_dir().join("journal/v1-full.json")).unwrap();
        fs::write(&path, &original).unwrap();
        let session = open_at(&path, true);
        session.load().unwrap();
        let initial = snapshot(&session, directory.path(), DataMode::ReadOnlyPreview);
        assert!(initial.read_only);
        assert!(!initial.writable);
        let entry_id = initial.entries[0].id.to_string();

        let add_error = add_rapid_entry_with(
            &session,
            directory.path(),
            DataMode::ReadOnlyPreview,
            AddRapidEntryRequest {
                expected_revision: initial.revision,
                page_date: initial.today.date.clone(),
                kind: JournalEntryKind::Task,
                raw_text: "只读拒绝".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(add_error.contains("只读预览模式"));
        let toggle_error = toggle_task_completion_with(
            &session,
            directory.path(),
            DataMode::ReadOnlyPreview,
            ToggleTaskCompletionRequest {
                expected_revision: initial.revision,
                entry_id: entry_id.clone(),
            },
        )
        .unwrap_err();
        assert!(toggle_error.contains("只读预览模式"));
        let delete_error = delete_entry_with(
            &session,
            directory.path(),
            DataMode::ReadOnlyPreview,
            DeleteEntryRequest {
                expected_revision: initial.revision,
                entry_id,
            },
        )
        .unwrap_err();
        assert!(delete_error.contains("只读预览模式"));
        assert_eq!(fs::read(&path).unwrap(), original);

        let reloaded =
            reload_journal_with(&session, directory.path(), DataMode::ReadOnlyPreview).unwrap();
        assert!(reloaded.read_only);
        assert_eq!(reloaded.entries.len(), initial.entries.len());
        let names: Vec<String> = fs::read_dir(directory.path())
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .collect();
        assert_eq!(names, vec!["journal.json".to_string()]);
    }

    #[test]
    fn retry_migration_command_imports_legacy_files_and_is_idempotent() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        fs::copy(
            fixtures_dir().join("legacy/todos-v1.json"),
            directory.path().join("todos.json"),
        )
        .unwrap();
        fs::copy(
            fixtures_dir().join("legacy/weekly-plans-v1.json"),
            directory.path().join("weekly-plans.json"),
        )
        .unwrap();
        let session = open_at(&path, false);
        session.load().unwrap();
        let missing = snapshot(&session, directory.path(), DataMode::Test);
        assert!(missing.writable);
        assert!(!missing.file_exists);

        let migrated = retry_migration_with(&session, directory.path(), DataMode::Test).unwrap();
        assert!(migrated.report.performed);
        assert!(migrated.report.error.is_none());
        assert!(migrated.snapshot.file_exists);
        assert!(!migrated.snapshot.entries.is_empty());
        assert!(migrated.snapshot.migration_state.is_some());
        assert!(migrated.snapshot.revision > missing.revision);

        let repeated = retry_migration_with(&session, directory.path(), DataMode::Test).unwrap();
        assert!(!repeated.report.performed);
        assert_eq!(
            repeated.snapshot.entries.len(),
            migrated.snapshot.entries.len()
        );
        let state = repeated.snapshot.migration_state.as_ref().unwrap();
        assert!(state
            .pending_sources
            .as_ref()
            .map(|sources| sources.is_empty())
            .unwrap_or(true));
    }

    #[test]
    fn retry_migration_rejects_readonly_preview_without_writing_or_backups() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        fs::copy(
            fixtures_dir().join("journal/v1-pending-migration.json"),
            &path,
        )
        .unwrap();
        fs::copy(
            fixtures_dir().join("legacy/weekly-plans-v1.json"),
            directory.path().join("weekly-plans.json"),
        )
        .unwrap();
        let journal_before = fs::read(&path).unwrap();
        let legacy_before = fs::read(directory.path().join("weekly-plans.json")).unwrap();
        let files_before: Vec<String> = fs::read_dir(directory.path())
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .collect();
        let session = open_at(&path, true);
        session.load().unwrap();
        let error = retry_migration_with(&session, directory.path(), DataMode::ReadOnlyPreview)
            .unwrap_err();
        assert!(error.contains("只读预览模式禁止"), "unexpected: {error}");
        let snapshot = snapshot(&session, directory.path(), DataMode::ReadOnlyPreview);
        assert!(snapshot.read_only);
        assert!(!snapshot.writable);
        assert_eq!(snapshot.revision, 1);
        assert!(!snapshot.can_retry_migration);
        assert_eq!(fs::read(&path).unwrap(), journal_before);
        assert_eq!(
            fs::read(directory.path().join("weekly-plans.json")).unwrap(),
            legacy_before
        );
        let files_after: Vec<String> = fs::read_dir(directory.path())
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().to_string())
            .collect();
        assert_eq!(files_after, files_before);
    }

    #[test]
    fn shift_local_date_validates_and_crosses_month_year_boundaries() {
        let next = shift_local_date(ShiftLocalDateRequest {
            date: "2026-12-31".into(),
            offset_days: 1,
        })
        .unwrap();
        assert_eq!(next.date, "2027-01-01");
        assert_eq!(next.weekday, "星期五");
        assert_eq!(next.long_date, "2027年1月1日 · 星期五");

        let leap = shift_local_date(ShiftLocalDateRequest {
            date: "2024-02-28".into(),
            offset_days: 1,
        })
        .unwrap();
        assert_eq!(leap.date, "2024-02-29");
        assert_eq!(leap.weekday, "星期四");

        let previous = shift_local_date(ShiftLocalDateRequest {
            date: "2026-01-01".into(),
            offset_days: -1,
        })
        .unwrap();
        assert_eq!(previous.date, "2025-12-31");
        assert_eq!(previous.weekday, "星期三");

        assert!(shift_local_date(ShiftLocalDateRequest {
            date: "2026-02-30".into(),
            offset_days: 0,
        })
        .is_err());
        assert!(shift_local_date(ShiftLocalDateRequest {
            date: "2026-12-23".into(),
            offset_days: i32::MAX,
        })
        .is_err());
    }
    #[cfg(unix)]
    #[test]
    fn failed_save_reports_command_error_and_rolls_back_memory_and_revision() {
        use std::os::unix::fs::PermissionsExt;
        let (directory, session, path, mode) = setup(Some("journal/v1-full.json"));
        let before = snapshot(&session, directory.path(), mode);
        let original_bytes = fs::read(&path).unwrap();
        fs::set_permissions(directory.path(), fs::Permissions::from_mode(0o555)).unwrap();

        let error = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: before.revision,
                page_date: before.today.date.clone(),
                kind: JournalEntryKind::Task,
                raw_text: "写入失败的草稿".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(error.contains("保存失败"), "unexpected error: {error}");
        assert_eq!(fs::read(&path).unwrap(), original_bytes);
        fs::set_permissions(directory.path(), fs::Permissions::from_mode(0o755)).unwrap();
        let after = snapshot(&session, directory.path(), mode);
        assert_eq!(after.revision, before.revision);
        assert_eq!(after.entries.len(), before.entries.len());
        assert!(!after
            .entries
            .iter()
            .any(|entry| entry.text == "写入失败的草稿"));

        // The memory state was rolled back cleanly; a retry with the same
        // revision now succeeds once the directory is writable again.
        let accepted = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: before.revision,
                page_date: before.today.date.clone(),
                kind: JournalEntryKind::Task,
                raw_text: "恢复后写入".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        assert_eq!(accepted.revision, before.revision + 1);
        assert!(accepted
            .entries
            .iter()
            .any(|entry| entry.text == "恢复后写入"));
    }

    #[test]
    fn rapid_entry_accepts_collection_and_event_assignment_with_validation() {
        use crate::commands::collections::create_collection_with;
        use desktodo_contracts::CreateCollectionRequest;
        let (directory, session, _path, mode) = setup(None);
        let first = snapshot(&session, directory.path(), mode);
        let created = create_collection_with(
            &session,
            directory.path(),
            mode,
            CreateCollectionRequest {
                expected_revision: first.revision,
                name: "项目".into(),
                color_hex: None,
            },
        )
        .unwrap();
        let collection_id = created.collections[0].id;
        let event_snapshot = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: created.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Event,
                raw_text: "启动会".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        let event_id = event_snapshot
            .entries
            .iter()
            .find(|entry| entry.kind == JournalEntryKind::Event)
            .unwrap()
            .id;
        let added = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: event_snapshot.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Task,
                raw_text: "准备材料".into(),
                record_date: None,
                collection_ids: vec![collection_id.to_string()],
                event_id: Some(event_id.to_string()),
            },
        )
        .unwrap();
        let task = added
            .entries
            .iter()
            .find(|entry| entry.text == "准备材料")
            .unwrap();
        assert_eq!(task.collection_ids, vec![collection_id]);
        assert_eq!(task.event_id, Some(event_id));

        let error = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: added.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Note,
                raw_text: "笔记不能归属".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: Some(event_id.to_string()),
            },
        )
        .unwrap_err();
        assert!(error.contains("只有任务可以归属事件"), "{error}");

        let error = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: added.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Task,
                raw_text: "不存在的合集".into(),
                record_date: None,
                collection_ids: vec!["00000000-0000-0000-0000-000000000000".to_string()],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(
            error.contains("合集不存在") || error.contains("无效"),
            "{error}"
        );
    }
}
