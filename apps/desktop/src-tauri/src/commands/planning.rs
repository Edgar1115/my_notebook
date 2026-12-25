use super::journal::{parse_entry_id, write_snapshot_with};
use crate::AppState;
use desktodo_contracts::{
    AddFutureEntryRequest, AddMonthlyEntryRequest, CancelEntryRequest, FutureRangeRequest,
    FutureRangeView, JournalSnapshot, MigrateEntryRequest, MigrateMonthOpenTasksRequest,
    MonthCalendarRequest, MonthCalendarView, MoveEntryRequest, ReopenEntryRequest,
    SetTaskEventRequest, TaskActionOptionsRequest, TaskActionOptionsView,
};
use desktodo_core::{parse_rapid_log, JournalEntryKind, JournalEntryLocation, JournalMonth};
use desktodo_storage_json::{DataMode, JournalSession, SessionError};
use std::path::Path;
use tauri::State;
use uuid::Uuid;

fn validate_month(month: JournalMonth) -> Result<JournalMonth, String> {
    if month.is_valid() {
        Ok(month)
    } else {
        Err("月份格式无效".to_string())
    }
}

struct CalendarEntryInput<'a> {
    month: JournalMonth,
    kind: JournalEntryKind,
    raw_text: &'a str,
    collection_ids: &'a [String],
    event_id: Option<&'a str>,
}

fn add_calendar_entry_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    expected_revision: u64,
    input: CalendarEntryInput<'_>,
    make_location: impl FnOnce(JournalMonth) -> JournalEntryLocation,
) -> Result<JournalSnapshot, String> {
    let month = validate_month(input.month)?;
    let parsed =
        parse_rapid_log(input.raw_text, input.kind).ok_or_else(|| "请输入有效内容".to_string())?;
    let collection_ids: Vec<Uuid> = input
        .collection_ids
        .iter()
        .map(|raw| Uuid::parse_str(raw).map_err(|_| "合集编号无效".to_string()))
        .collect::<Result<_, _>>()?;
    let event_id = input
        .event_id
        .map(parse_entry_id)
        .transpose()
        .map_err(|error| error.to_string())?;
    if let Some(event_id) = event_id {
        if parsed.kind != JournalEntryKind::Task {
            return Err("只有任务可以归属事件".to_string());
        }
        let valid_event = session
            .snapshot(|store| {
                store
                    .data()
                    .entry(event_id)
                    .is_some_and(|entry| entry.kind == JournalEntryKind::Event)
            })
            .map_err(|error| error.to_string())?;
        if !valid_event {
            return Err("归属事件不存在".to_string());
        }
    }
    write_snapshot_with(session, data_directory, mode, expected_revision, |store| {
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
            make_location(month),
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

pub(crate) fn add_monthly_entry_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: AddMonthlyEntryRequest,
) -> Result<JournalSnapshot, String> {
    add_calendar_entry_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        CalendarEntryInput {
            month: request.month,
            kind: request.kind,
            raw_text: &request.raw_text,
            collection_ids: &request.collection_ids,
            event_id: request.event_id.as_deref(),
        },
        |month| JournalEntryLocation::Monthly { month },
    )
}

pub(crate) fn add_future_entry_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: AddFutureEntryRequest,
) -> Result<JournalSnapshot, String> {
    add_calendar_entry_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        CalendarEntryInput {
            month: request.month,
            kind: request.kind,
            raw_text: &request.raw_text,
            collection_ids: &request.collection_ids,
            event_id: request.event_id.as_deref(),
        },
        |month| JournalEntryLocation::Future { month },
    )
}

pub(crate) fn cancel_entry_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: CancelEntryRequest,
) -> Result<JournalSnapshot, String> {
    let id = parse_entry_id(&request.entry_id).map_err(|error| error.to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            if store.cancel_entry(id) {
                Ok(())
            } else {
                let message = store
                    .last_save_error()
                    .unwrap_or("无法取消任务")
                    .to_string();
                Err(SessionError::Rejected(message))
            }
        },
    )
}

pub(crate) fn reopen_entry_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: ReopenEntryRequest,
) -> Result<JournalSnapshot, String> {
    let id = parse_entry_id(&request.entry_id).map_err(|error| error.to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            if store.reopen_entry(id) {
                Ok(())
            } else {
                let message = store
                    .last_save_error()
                    .unwrap_or("无法重开任务")
                    .to_string();
                Err(SessionError::Rejected(message))
            }
        },
    )
}

pub(crate) fn migrate_entry_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: MigrateEntryRequest,
) -> Result<JournalSnapshot, String> {
    let id = parse_entry_id(&request.entry_id).map_err(|error| error.to_string())?;
    let destination = request
        .destination
        .into_location()
        .map_err(|message| SessionError::Rejected(message).to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            if store.migrate_entry(id, destination.clone()).is_some() {
                Ok(())
            } else {
                let message = store
                    .last_save_error()
                    .unwrap_or("无法迁移任务")
                    .to_string();
                Err(SessionError::Rejected(message))
            }
        },
    )
}

pub(crate) fn move_entry_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: MoveEntryRequest,
) -> Result<JournalSnapshot, String> {
    let id = parse_entry_id(&request.entry_id).map_err(|error| error.to_string())?;
    let destination = request
        .destination
        .into_location()
        .map_err(|message| SessionError::Rejected(message).to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            if store.move_entry(id, destination.clone()) {
                Ok(())
            } else {
                let message = store
                    .last_save_error()
                    .unwrap_or("无法移动记录")
                    .to_string();
                Err(SessionError::Rejected(message))
            }
        },
    )
}

/// Rust batch transaction: every open daily task in the selected month is
pub(crate) fn set_task_event_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: SetTaskEventRequest,
) -> Result<JournalSnapshot, String> {
    let entry_id = parse_entry_id(&request.entry_id).map_err(|error| error.to_string())?;
    let event_id = request
        .event_id
        .as_deref()
        .map(parse_entry_id)
        .transpose()
        .map_err(|error| error.to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            let Some(entry) = store.data().entry(entry_id) else {
                return Err(SessionError::Rejected("条目不存在".to_string()));
            };
            if entry.kind != JournalEntryKind::Task {
                return Err(SessionError::Rejected("只有任务可以归属事件".to_string()));
            }
            // Migration targets (`migrated_from_id`) and ordinary future
            // tasks (`scheduled` without a migration link) are effective
            // tasks. Only a migration history source with a live/completed
            // migration target link is rejected.
            if entry.is_migration_history() {
                return Err(SessionError::Rejected(
                    "迁移历史记录不能修改事件归属".to_string(),
                ));
            }
            if let Some(event_id) = event_id {
                let valid_event = store
                    .data()
                    .entry(event_id)
                    .is_some_and(|event| event.kind == JournalEntryKind::Event);
                if !valid_event {
                    return Err(SessionError::Rejected("归属事件不存在".to_string()));
                }
            }
            if entry.event_id == event_id {
                return Err(SessionError::Rejected("内容未更改".to_string()));
            }
            if !store.set_task_event(entry_id, event_id) {
                return Err(SessionError::Rejected(
                    store
                        .last_save_error()
                        .unwrap_or("无法更新事件归属")
                        .to_string(),
                ));
            }
            Ok(())
        },
    )
}

/// migrated into the next month's monthly log, or the whole batch rolls back.
pub(crate) fn migrate_month_open_tasks_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: MigrateMonthOpenTasksRequest,
) -> Result<JournalSnapshot, String> {
    let month = validate_month(request.month)?;
    let next_month = month
        .checked_adding_months(1)
        .ok_or_else(|| "月份超出有效范围".to_string())?;
    session
        .batch_with_snapshot(
            request.expected_revision,
            |data, now| {
                let ids: Vec<_> = data
                    .open_tasks_in_month(month)
                    .into_iter()
                    .map(|entry| entry.id)
                    .collect();
                if ids.is_empty() {
                    return Err(SessionError::Rejected("本月日记没有未完成任务".to_string()));
                }
                let destination = JournalEntryLocation::Monthly { month: next_month };
                let mut migrated = 0usize;
                for id in ids {
                    if data.migrate_entry(id, destination.clone(), now).is_none() {
                        return Err(SessionError::Rejected(format!(
                            "批量迁移中断（已处理 {migrated} 项），已全部回滚"
                        )));
                    }
                    migrated += 1;
                }
                Ok(migrated)
            },
            |store, _| JournalSnapshot::from_store_with_mode(store, data_directory, mode),
        )
        .map_err(|error| error.to_string())
}

pub(crate) fn get_month_calendar_with(
    session: &JournalSession,
    request: MonthCalendarRequest,
) -> Result<MonthCalendarView, String> {
    validate_month(request.month)?;
    let month = request
        .month
        .checked_adding_months(request.offset_months)
        .filter(JournalMonth::is_valid)
        .ok_or_else(|| "月份超出有效范围".to_string())?;
    session
        .snapshot(|store| MonthCalendarView::from_data(store.data(), store.today(), month))
        .map_err(|error| error.to_string())?
        .ok_or_else(|| "月份格式无效".to_string())
}

#[tauri::command]
pub fn add_monthly_entry(
    state: State<'_, AppState>,
    request: AddMonthlyEntryRequest,
) -> Result<JournalSnapshot, String> {
    add_monthly_entry_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn add_future_entry(
    state: State<'_, AppState>,
    request: AddFutureEntryRequest,
) -> Result<JournalSnapshot, String> {
    add_future_entry_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn cancel_entry(
    state: State<'_, AppState>,
    request: CancelEntryRequest,
) -> Result<JournalSnapshot, String> {
    cancel_entry_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn reopen_entry(
    state: State<'_, AppState>,
    request: ReopenEntryRequest,
) -> Result<JournalSnapshot, String> {
    reopen_entry_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn migrate_entry(
    state: State<'_, AppState>,
    request: MigrateEntryRequest,
) -> Result<JournalSnapshot, String> {
    migrate_entry_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn move_entry(
    state: State<'_, AppState>,
    request: MoveEntryRequest,
) -> Result<JournalSnapshot, String> {
    move_entry_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn migrate_month_open_tasks(
    state: State<'_, AppState>,
    request: MigrateMonthOpenTasksRequest,
) -> Result<JournalSnapshot, String> {
    migrate_month_open_tasks_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn set_task_event(
    state: State<'_, AppState>,
    request: SetTaskEventRequest,
) -> Result<JournalSnapshot, String> {
    set_task_event_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn get_month_calendar(
    state: State<'_, AppState>,
    request: MonthCalendarRequest,
) -> Result<MonthCalendarView, String> {
    get_month_calendar_with(&state.session, request)
}

#[tauri::command]
pub fn get_future_range(request: FutureRangeRequest) -> Result<FutureRangeView, String> {
    FutureRangeView::new(request.anchor, request.offset_ranges)
}

#[tauri::command]
pub fn get_task_action_options(
    request: TaskActionOptionsRequest,
) -> Result<TaskActionOptionsView, String> {
    TaskActionOptionsView::new(&request)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::commands::journal::{add_rapid_entry_with, toggle_task_completion_with};
    use chrono::{TimeZone, Utc};
    use desktodo_contracts::{
        AddRapidEntryRequest, EntryDestination, JournalSnapshot, TaskActionPage,
        ToggleTaskCompletionRequest,
    };
    use desktodo_core::{JournalEntryState, LocalTimeZone};
    use desktodo_storage_json::DataMode;
    use std::fs;
    use std::path::{Path, PathBuf};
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

    fn setup(journal: Option<&str>) -> (tempfile::TempDir, JournalSession, PathBuf) {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        if let Some(name) = journal {
            fs::copy(fixtures_dir().join(name), &path).unwrap();
        }
        let session = open_at(&path, false);
        session.load().unwrap();
        (directory, session, path)
    }

    fn snapshot(session: &JournalSession, directory: &Path) -> JournalSnapshot {
        session
            .snapshot(|store| {
                JournalSnapshot::from_store_with_mode(store, directory, DataMode::Test)
            })
            .unwrap()
    }

    fn add_daily(
        session: &JournalSession,
        directory: &Path,
        revision: u64,
        date: &str,
        text: &str,
    ) -> JournalSnapshot {
        add_rapid_entry_with(
            session,
            directory,
            DataMode::Test,
            AddRapidEntryRequest {
                expected_revision: revision,
                page_date: date.to_string(),
                kind: JournalEntryKind::Task,
                raw_text: text.to_string(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap()
    }

    #[test]
    fn monthly_and_future_commands_parse_entries_and_validate_input() {
        let (directory, session, _) = setup(None);
        let initial = snapshot(&session, directory.path());

        let monthly = add_monthly_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            AddMonthlyEntryRequest {
                expected_revision: initial.revision,
                month: JournalMonth::new(2026, 12),
                kind: JournalEntryKind::Task,
                raw_text: "月志目标".into(),
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        assert_eq!(monthly.revision, initial.revision + 1);
        let monthly_entry = monthly
            .entries
            .iter()
            .find(|entry| entry.text == "月志目标")
            .unwrap();
        assert_eq!(monthly_entry.kind, JournalEntryKind::Task);
        assert_eq!(monthly_entry.state, JournalEntryState::Open);
        assert_eq!(
            monthly_entry.location,
            JournalEntryLocation::Monthly {
                month: JournalMonth::new(2026, 12)
            }
        );

        let future = add_future_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            AddFutureEntryRequest {
                expected_revision: monthly.revision,
                month: JournalMonth::new(2027, 1),
                kind: JournalEntryKind::Task,
                raw_text: "○ 产品发布".into(),
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        let future_entry = future
            .entries
            .iter()
            .find(|entry| entry.text == "产品发布")
            .unwrap();
        assert_eq!(future_entry.kind, JournalEntryKind::Event);
        assert_eq!(
            future_entry.location,
            JournalEntryLocation::Future {
                month: JournalMonth::new(2027, 1)
            }
        );

        let before_error = future.revision;
        let invalid_month = add_monthly_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            AddMonthlyEntryRequest {
                expected_revision: before_error,
                month: JournalMonth::new(2026, 13),
                kind: JournalEntryKind::Task,
                raw_text: "无效月份".into(),
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(invalid_month.contains("月份格式无效"));
        let invalid_text = add_future_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            AddFutureEntryRequest {
                expected_revision: before_error,
                month: JournalMonth::new(2027, 1),
                kind: JournalEntryKind::Task,
                raw_text: "   ".into(),
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(invalid_text.contains("请输入有效内容"));
        let stale = add_future_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            AddFutureEntryRequest {
                expected_revision: initial.revision,
                month: JournalMonth::new(2027, 1),
                kind: JournalEntryKind::Task,
                raw_text: "旧修订".into(),
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(stale.contains("界面数据已过期"));
        let unchanged = snapshot(&session, directory.path());
        assert_eq!(unchanged.revision, before_error);
        assert_eq!(unchanged.entries.len(), 2);
    }

    #[test]
    fn cancel_reopen_migrate_move_transitions_and_bidirectional_links() {
        let (directory, session, _) = setup(None);
        let loaded = snapshot(&session, directory.path());
        let after_add = add_daily(
            &session,
            directory.path(),
            loaded.revision,
            "2026-12-23",
            "任务A",
        );
        let source_id = after_add
            .entries
            .iter()
            .find(|entry| entry.text == "任务A")
            .unwrap()
            .id
            .to_string();

        // Migrate/open task into the Future Log: source becomes scheduled and
        // the new target is an open task linked back to the source.
        let migrated = migrate_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            MigrateEntryRequest {
                expected_revision: after_add.revision,
                entry_id: source_id.clone(),
                destination: EntryDestination::Future {
                    month: JournalMonth::new(2027, 1),
                },
            },
        )
        .unwrap();
        let source = migrated
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == source_id)
            .unwrap();
        assert_eq!(source.state, JournalEntryState::Scheduled);
        let target_id = source
            .migrated_to_id
            .expect("source must link to target")
            .to_string();
        let target = migrated
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == target_id)
            .unwrap();
        assert_eq!(target.state, JournalEntryState::Open);
        assert_eq!(target.text, "任务A");
        assert_eq!(
            target.migrated_from_id,
            source.migrated_from_id.or(Some(source.id))
        );
        assert_eq!(
            target.location,
            JournalEntryLocation::Future {
                month: JournalMonth::new(2027, 1)
            }
        );

        // Moving the scheduled future task keeps the same id and restores open
        // state when moved to a non-future monthly log.
        let moved = move_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            MoveEntryRequest {
                expected_revision: migrated.revision,
                entry_id: target_id.clone(),
                destination: EntryDestination::Monthly {
                    month: JournalMonth::new(2027, 2),
                },
            },
        )
        .unwrap();
        assert_eq!(moved.entries.len(), migrated.entries.len());
        let moved_target = moved
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == target_id)
            .unwrap();
        assert_eq!(moved_target.state, JournalEntryState::Open);
        assert_eq!(
            moved_target.location,
            JournalEntryLocation::Monthly {
                month: JournalMonth::new(2027, 2)
            }
        );
        assert_eq!(
            moved_target.migrated_from_id.map(|id| id.to_string()),
            Some(source_id.clone())
        );

        // Move an open daily task into the future: same id becomes scheduled.
        let after_second = add_daily(
            &session,
            directory.path(),
            moved.revision,
            "2026-12-23",
            "任务B",
        );
        let second_id = after_second
            .entries
            .iter()
            .find(|entry| entry.text == "任务B")
            .unwrap()
            .id
            .to_string();
        let moved_future = move_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            MoveEntryRequest {
                expected_revision: after_second.revision,
                entry_id: second_id.clone(),
                destination: EntryDestination::Future {
                    month: JournalMonth::new(2027, 1),
                },
            },
        )
        .unwrap();
        let second = moved_future
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == second_id)
            .unwrap();
        assert_eq!(second.state, JournalEntryState::Scheduled);
        assert_eq!(moved_future.entries.len(), after_second.entries.len());

        // Cancel and reopen an open task.
        let after_third = add_daily(
            &session,
            directory.path(),
            moved_future.revision,
            "2026-12-23",
            "任务C",
        );
        let third_id = after_third
            .entries
            .iter()
            .find(|entry| entry.text == "任务C")
            .unwrap()
            .id
            .to_string();
        let cancelled = cancel_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            CancelEntryRequest {
                expected_revision: after_third.revision,
                entry_id: third_id.clone(),
            },
        )
        .unwrap();
        assert_eq!(
            cancelled
                .entries
                .iter()
                .find(|entry| entry.id.to_string() == third_id)
                .unwrap()
                .state,
            JournalEntryState::Cancelled
        );
        let reopened = reopen_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            ReopenEntryRequest {
                expected_revision: cancelled.revision,
                entry_id: third_id.clone(),
            },
        )
        .unwrap();
        assert_eq!(
            reopened
                .entries
                .iter()
                .find(|entry| entry.id.to_string() == third_id)
                .unwrap()
                .state,
            JournalEntryState::Open
        );

        // Completed task can be reopened; migrating into a monthly log marks
        // the source migrated while the new target is open.
        let completed = toggle_task_completion_with(
            &session,
            directory.path(),
            DataMode::Test,
            ToggleTaskCompletionRequest {
                expected_revision: reopened.revision,
                entry_id: third_id.clone(),
            },
        )
        .unwrap();
        let reopened_completed = reopen_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            ReopenEntryRequest {
                expected_revision: completed.revision,
                entry_id: third_id.clone(),
            },
        )
        .unwrap();
        assert_eq!(
            reopened_completed
                .entries
                .iter()
                .find(|entry| entry.id.to_string() == third_id)
                .unwrap()
                .state,
            JournalEntryState::Open
        );
        let monthly_migration = migrate_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            MigrateEntryRequest {
                expected_revision: reopened_completed.revision,
                entry_id: third_id.clone(),
                destination: EntryDestination::Monthly {
                    month: JournalMonth::new(2027, 3),
                },
            },
        )
        .unwrap();
        let source_third = monthly_migration
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == third_id)
            .unwrap();
        assert_eq!(source_third.state, JournalEntryState::Migrated);
        let monthly_target = monthly_migration
            .entries
            .iter()
            .find(|entry| entry.id == source_third.migrated_to_id.unwrap())
            .unwrap();
        assert_eq!(monthly_target.state, JournalEntryState::Open);
        assert_eq!(
            monthly_target.location,
            JournalEntryLocation::Monthly {
                month: JournalMonth::new(2027, 3)
            }
        );
        assert_eq!(
            monthly_target.migrated_from_id.map(|id| id.to_string()),
            Some(third_id.clone())
        );

        // Invalid transitions are rejected; moving/migrating to the same
        // location or repeating migration leaves revision untouched.
        let before_invalid = monthly_migration.revision;
        let duplicate_migrate = migrate_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            MigrateEntryRequest {
                expected_revision: before_invalid,
                entry_id: third_id.clone(),
                destination: EntryDestination::Monthly {
                    month: JournalMonth::new(2027, 4),
                },
            },
        )
        .unwrap_err();
        assert!(duplicate_migrate.contains("无法迁移任务"));
        let same_move = move_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            MoveEntryRequest {
                expected_revision: before_invalid,
                entry_id: second_id.clone(),
                destination: EntryDestination::Future {
                    month: JournalMonth::new(2027, 1),
                },
            },
        )
        .unwrap_err();
        assert!(same_move.contains("无法移动记录"));
        assert_eq!(
            snapshot(&session, directory.path()).revision,
            before_invalid
        );
    }

    #[test]
    fn migration_history_restrictions_persist_across_restart_and_preserve_chains() {
        let (directory, session, path) = setup(None);
        let loaded = snapshot(&session, directory.path());
        let after_add = add_daily(
            &session,
            directory.path(),
            loaded.revision,
            "2026-12-23",
            "连续迁移任务",
        );
        let source = after_add
            .entries
            .iter()
            .find(|entry| entry.text == "连续迁移任务")
            .unwrap();
        let source_id = source.id.to_string();

        let first = migrate_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            MigrateEntryRequest {
                expected_revision: after_add.revision,
                entry_id: source_id.clone(),
                destination: EntryDestination::Future {
                    month: JournalMonth::new(2027, 1),
                },
            },
        )
        .unwrap();
        let first_target = first
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == source_id)
            .unwrap()
            .migrated_to_id
            .unwrap()
            .to_string();

        // Consecutive migration from the open future target is legal and keeps
        // both directions of the chain intact.
        let second = migrate_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            MigrateEntryRequest {
                expected_revision: first.revision,
                entry_id: first_target.clone(),
                destination: EntryDestination::Monthly {
                    month: JournalMonth::new(2027, 2),
                },
            },
        )
        .unwrap();
        let second_target = second
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == first_target)
            .unwrap()
            .migrated_to_id
            .unwrap()
            .to_string();

        drop(session);
        let reopened = open_at(&path, false);
        reopened.load().unwrap();
        let persisted = snapshot(&reopened, directory.path());
        let by_id = |id: &str| {
            persisted
                .entries
                .iter()
                .find(|entry| entry.id.to_string() == id)
                .unwrap()
        };
        assert_eq!(by_id(&source_id).state, JournalEntryState::Scheduled);
        assert_eq!(
            by_id(&source_id).migrated_to_id.map(|id| id.to_string()),
            Some(first_target.clone())
        );
        assert_eq!(by_id(&first_target).state, JournalEntryState::Migrated);
        assert_eq!(
            by_id(&first_target)
                .migrated_from_id
                .map(|id| id.to_string()),
            Some(source_id.clone())
        );
        assert_eq!(
            by_id(&first_target).migrated_to_id.map(|id| id.to_string()),
            Some(second_target.clone())
        );
        assert_eq!(
            by_id(&second_target)
                .migrated_from_id
                .map(|id| id.to_string()),
            Some(first_target.clone())
        );
        assert_eq!(by_id(&second_target).state, JournalEntryState::Open);

        let before_invalid = persisted.revision;
        for history in [&source_id, &first_target] {
            let move_error = move_entry_with(
                &reopened,
                directory.path(),
                DataMode::Test,
                MoveEntryRequest {
                    expected_revision: before_invalid,
                    entry_id: history.clone(),
                    destination: EntryDestination::Daily {
                        date: "2026-12-25".into(),
                    },
                },
            )
            .unwrap_err();
            assert!(
                move_error.contains("无法移动记录"),
                "unexpected: {move_error}"
            );
            let reopen_error = reopen_entry_with(
                &reopened,
                directory.path(),
                DataMode::Test,
                ReopenEntryRequest {
                    expected_revision: before_invalid,
                    entry_id: history.clone(),
                },
            )
            .unwrap_err();
            assert!(
                reopen_error.contains("无法重开任务"),
                "unexpected: {reopen_error}"
            );
            let migrate_error = migrate_entry_with(
                &reopened,
                directory.path(),
                DataMode::Test,
                MigrateEntryRequest {
                    expected_revision: before_invalid,
                    entry_id: history.clone(),
                    destination: EntryDestination::Monthly {
                        month: JournalMonth::new(2027, 3),
                    },
                },
            )
            .unwrap_err();
            assert!(
                migrate_error.contains("无法迁移任务"),
                "unexpected: {migrate_error}"
            );
        }
        let unchanged = snapshot(&reopened, directory.path());
        assert_eq!(unchanged.revision, before_invalid);
        assert_eq!(unchanged.entries.len(), persisted.entries.len());
        assert_eq!(
            unchanged
                .entries
                .iter()
                .find(|entry| entry.id.to_string() == second_target)
                .unwrap()
                .migrated_from_id
                .map(|id| id.to_string()),
            Some(first_target.clone())
        );

        // The final open target still has legal future move/restore behavior
        // while preserving its migratedFrom link.
        let moved_future = move_entry_with(
            &reopened,
            directory.path(),
            DataMode::Test,
            MoveEntryRequest {
                expected_revision: unchanged.revision,
                entry_id: second_target.clone(),
                destination: EntryDestination::Future {
                    month: JournalMonth::new(2027, 1),
                },
            },
        )
        .unwrap();
        let scheduled = moved_future
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == second_target)
            .unwrap();
        assert_eq!(scheduled.state, JournalEntryState::Scheduled);
        let restored = move_entry_with(
            &reopened,
            directory.path(),
            DataMode::Test,
            MoveEntryRequest {
                expected_revision: moved_future.revision,
                entry_id: second_target.clone(),
                destination: EntryDestination::Monthly {
                    month: JournalMonth::new(2027, 2),
                },
            },
        )
        .unwrap();
        let restored_entry = restored
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == second_target)
            .unwrap();
        assert_eq!(restored_entry.state, JournalEntryState::Open);
        assert_eq!(
            restored_entry.migrated_from_id.map(|id| id.to_string()),
            Some(first_target)
        );
        drop(reopened);

        // A historical file containing an `open` task that already points at a
        // migrated target is left byte-for-byte untouched on load, and every
        // reactivation path is rejected without rewriting the file.
        let historical_dir = tempfile::tempdir().unwrap();
        let historical_path = historical_dir.path().join("journal.json");
        let raw = serde_json::json!({
            "version": 1,
            "entries": [
                {
                    "id": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                    "kind": "task",
                    "state": "open",
                    "text": "历史开放迁移记录",
                    "location": { "kind": "daily", "date": "2026-12-23" },
                    "collectionIds": [],
                    "createdAt": "2026-12-23T01:00:00.000Z",
                    "updatedAt": "2026-12-23T01:00:00.000Z",
                    "migratedToId": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
                },
                {
                    "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
                    "kind": "task",
                    "state": "open",
                    "text": "历史迁移目标",
                    "location": { "kind": "future", "month": { "year": 2027, "month": 1 } },
                    "collectionIds": [],
                    "createdAt": "2026-12-23T01:00:00.000Z",
                    "updatedAt": "2026-12-23T01:00:00.000Z",
                    "migratedFromId": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
                }
            ],
            "collections": [],
            "dailyReflections": [],
            "monthlyReflections": []
        });
        fs::write(&historical_path, raw.to_string()).unwrap();
        let bytes_before = fs::read(&historical_path).unwrap();
        let historical = open_at(&historical_path, false);
        historical.load().unwrap();
        let loaded = snapshot(&historical, historical_dir.path());
        assert_eq!(loaded.revision, 1);
        assert_eq!(fs::read(&historical_path).unwrap(), bytes_before);
        let history_id = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa".to_string();
        for result in [
            move_entry_with(
                &historical,
                historical_dir.path(),
                DataMode::Test,
                MoveEntryRequest {
                    expected_revision: loaded.revision,
                    entry_id: history_id.clone(),
                    destination: EntryDestination::Monthly {
                        month: JournalMonth::new(2027, 2),
                    },
                },
            )
            .map(|_| ()),
            reopen_entry_with(
                &historical,
                historical_dir.path(),
                DataMode::Test,
                ReopenEntryRequest {
                    expected_revision: loaded.revision,
                    entry_id: history_id.clone(),
                },
            )
            .map(|_| ()),
            migrate_entry_with(
                &historical,
                historical_dir.path(),
                DataMode::Test,
                MigrateEntryRequest {
                    expected_revision: loaded.revision,
                    entry_id: history_id,
                    destination: EntryDestination::Monthly {
                        month: JournalMonth::new(2027, 3),
                    },
                },
            )
            .map(|_| ()),
        ] {
            assert!(result.is_err());
        }
        assert_eq!(
            snapshot(&historical, historical_dir.path()).revision,
            loaded.revision
        );
        assert_eq!(fs::read(&historical_path).unwrap(), bytes_before);
    }

    #[test]
    fn batch_migrates_month_open_tasks_once_and_rolls_back_on_failure() {
        let (directory, session, path) = setup(Some("journal/v1-full.json"));
        let initial = snapshot(&session, directory.path());
        assert_eq!(initial.entries.len(), 7);

        let batch = migrate_month_open_tasks_with(
            &session,
            directory.path(),
            DataMode::Test,
            MigrateMonthOpenTasksRequest {
                expected_revision: initial.revision,
                month: JournalMonth::new(2026, 12),
            },
        )
        .unwrap();
        assert_eq!(batch.revision, initial.revision + 1);
        assert_eq!(batch.entries.len(), 9);
        let migrated_sources: Vec<_> = batch
            .entries
            .iter()
            .filter(|entry| {
                entry.kind == JournalEntryKind::Task
                    && entry.state == JournalEntryState::Migrated
                    && entry.id.to_string() != "55555555-5555-4555-8555-555555555555"
                    && matches!(entry.location, JournalEntryLocation::Daily { date } if JournalMonth::from_date(date) == JournalMonth::new(2026, 12))
            })
            .collect();
        assert_eq!(migrated_sources.len(), 2);
        for source in &migrated_sources {
            let target_id = source.migrated_to_id.expect("source migrated link");
            let target = batch
                .entries
                .iter()
                .find(|entry| entry.id == target_id)
                .expect("migrated target");
            assert_eq!(target.state, JournalEntryState::Open);
            assert_eq!(target.text, source.text);
            assert_eq!(target.migrated_from_id, Some(source.id));
            assert_eq!(
                target.location,
                JournalEntryLocation::Monthly {
                    month: JournalMonth::new(2027, 1)
                }
            );
        }
        // Other entries in the month that are not open daily tasks stay put.
        assert!(batch.entries.iter().any(|entry| entry.id.to_string()
            == "22222222-2222-4222-8222-222222222222"
            && entry.state == JournalEntryState::Open));
        assert!(batch.entries.iter().any(|entry| entry.id.to_string()
            == "88888888-8888-4888-8888-888888888888"
            && entry.state == JournalEntryState::Completed));
        assert!(batch.entries.iter().any(|entry| entry.id.to_string()
            == "77777777-7777-4777-8777-777777777777"
            && entry.state == JournalEntryState::Scheduled));

        let stale = migrate_month_open_tasks_with(
            &session,
            directory.path(),
            DataMode::Test,
            MigrateMonthOpenTasksRequest {
                expected_revision: initial.revision,
                month: JournalMonth::new(2026, 12),
            },
        )
        .unwrap_err();
        assert!(stale.contains("界面数据已过期"));
        let empty = migrate_month_open_tasks_with(
            &session,
            directory.path(),
            DataMode::Test,
            MigrateMonthOpenTasksRequest {
                expected_revision: batch.revision,
                month: JournalMonth::new(2026, 12),
            },
        )
        .unwrap_err();
        assert!(empty.contains("本月日记没有未完成任务"));
        assert_eq!(
            snapshot(&session, directory.path()).revision,
            batch.revision
        );

        // Persisted batch survives a fresh session (one atomic commit).
        drop(session);
        let reopened = open_at(&path, false);
        reopened.load().unwrap();
        let persisted = snapshot(&reopened, directory.path());
        assert_eq!(persisted.entries.len(), 9);
        drop(reopened);

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let (failure_dir, failure_session, _) = setup(Some("journal/v1-full.json"));
            let before = snapshot(&failure_session, failure_dir.path());
            let bytes_before = fs::read(failure_dir.path().join("journal.json")).unwrap();
            fs::set_permissions(failure_dir.path(), fs::Permissions::from_mode(0o555)).unwrap();
            let error = migrate_month_open_tasks_with(
                &failure_session,
                failure_dir.path(),
                DataMode::Test,
                MigrateMonthOpenTasksRequest {
                    expected_revision: before.revision,
                    month: JournalMonth::new(2026, 12),
                },
            )
            .unwrap_err();
            assert!(error.contains("保存失败"), "unexpected error: {error}");
            fs::set_permissions(failure_dir.path(), fs::Permissions::from_mode(0o755)).unwrap();
            let after = snapshot(&failure_session, failure_dir.path());
            assert_eq!(after.revision, before.revision);
            assert_eq!(after.entries.len(), 7);
            assert!(!after.entries.iter().any(|entry| entry
                .migrated_from_id
                .is_some_and(|id| id.to_string() == "33333333-3333-4333-8333-333333333333")));
            assert_eq!(
                fs::read(failure_dir.path().join("journal.json")).unwrap(),
                bytes_before
            );
        }
    }

    #[test]
    fn calendar_future_range_and_action_options_use_rust_date_rules() {
        let (directory, session, _) = setup(Some("journal/v1-full.json"));
        let calendar = get_month_calendar_with(
            &session,
            MonthCalendarRequest {
                month: JournalMonth::new(2026, 12),
                offset_months: 0,
            },
        )
        .unwrap();
        assert_eq!(calendar.title, "2026年12月");
        assert_eq!(calendar.iso, "2026-12");
        assert_eq!(calendar.leading_empty_count, 1);
        assert_eq!(calendar.days.len(), 31);
        let by_day = |day: u32| calendar.days.iter().find(|entry| entry.day == day).unwrap();
        assert!(by_day(23).is_today);
        assert!(!by_day(23).has_entries);
        assert!(by_day(23).has_activity, "daily reflection marks activity");
        assert!(by_day(21).has_entries && by_day(21).has_activity);
        assert!(by_day(24).has_entries);
        assert!(!by_day(1).has_entries && !by_day(1).has_activity);
        assert_eq!(by_day(24).date.date, "2026-12-24");

        let previous = get_month_calendar_with(
            &session,
            MonthCalendarRequest {
                month: JournalMonth::new(2026, 1),
                offset_months: -1,
            },
        )
        .unwrap();
        assert_eq!(previous.iso, "2025-12");
        let invalid = get_month_calendar_with(
            &session,
            MonthCalendarRequest {
                month: JournalMonth::new(2026, 12),
                offset_months: i32::MAX,
            },
        )
        .unwrap_err();
        assert!(invalid.contains("月份超出有效范围") || invalid.contains("月份格式无效"));

        let range = FutureRangeView::new(JournalMonth::new(2026, 12), 0).unwrap();
        assert_eq!(range.anchor, JournalMonth::new(2026, 12));
        assert_eq!(range.range_title, "2026年12月 – 2027年5月");
        assert_eq!(range.months.len(), 6);
        assert_eq!(range.months[0].first_day.date, "2026-12-01");
        assert_eq!(range.months[5].iso, "2027-05");
        let next_range = FutureRangeView::new(JournalMonth::new(2026, 12), 1).unwrap();
        assert_eq!(next_range.anchor, JournalMonth::new(2027, 6));
        assert_eq!(next_range.range_title, "2027年6月 – 2027年11月");
        assert!(FutureRangeView::new(JournalMonth::new(2026, 13), 0).is_err());
        assert!(FutureRangeView::new(JournalMonth::new(2026, 12), i32::MAX).is_err());

        let daily_options = TaskActionOptionsView::new(&TaskActionOptionsRequest {
            reference_month: JournalMonth::new(2026, 12),
            view_month: JournalMonth::new(2026, 12),
            view_date: Some("2026-12-31".into()),
            page: TaskActionPage::Daily,
        })
        .unwrap();
        assert_eq!(daily_options.months.len(), 6);
        assert_eq!(daily_options.months[0].iso, "2026-12");
        assert_eq!(daily_options.months[5].iso, "2027-05");
        assert_eq!(daily_options.default_date.date, "2027-01-01");
        assert_eq!(daily_options.default_date.weekday, "星期五");
        let monthly_options = TaskActionOptionsView::new(&TaskActionOptionsRequest {
            reference_month: JournalMonth::new(2026, 12),
            view_month: JournalMonth::new(2026, 12),
            view_date: None,
            page: TaskActionPage::Monthly,
        })
        .unwrap();
        assert_eq!(monthly_options.default_date.date, "2027-01-01");
        let future_options = TaskActionOptionsView::new(&TaskActionOptionsRequest {
            reference_month: JournalMonth::new(2027, 1),
            view_month: JournalMonth::new(2027, 2),
            view_date: None,
            page: TaskActionPage::Future,
        })
        .unwrap();
        assert_eq!(future_options.months[0].iso, "2027-01");
        assert_eq!(future_options.default_date.date, "2027-02-01");
        assert!(TaskActionOptionsView::new(&TaskActionOptionsRequest {
            reference_month: JournalMonth::new(2026, 12),
            view_month: JournalMonth::new(2026, 12),
            view_date: None,
            page: TaskActionPage::Daily,
        })
        .is_err());
        assert!(TaskActionOptionsView::new(&TaskActionOptionsRequest {
            reference_month: JournalMonth::new(2026, 12),
            view_month: JournalMonth::new(2027, 13),
            view_date: Some("2026-12-31".into()),
            page: TaskActionPage::Daily,
        })
        .is_err());
        drop(directory);
    }

    #[test]
    fn set_task_event_assigns_unassigns_and_rejects_history_entries() {
        let (directory, session, _path) = setup(None);
        let base = snapshot(&session, directory.path());
        let event_snapshot = add_rapid_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            AddRapidEntryRequest {
                expected_revision: base.revision,
                page_date: base.today.date.clone(),
                kind: JournalEntryKind::Event,
                raw_text: "评审会".into(),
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
        let task_snapshot = add_rapid_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            AddRapidEntryRequest {
                expected_revision: event_snapshot.revision,
                page_date: base.today.date.clone(),
                kind: JournalEntryKind::Task,
                raw_text: "整理材料".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        let task_id = task_snapshot
            .entries
            .iter()
            .find(|entry| entry.text == "整理材料")
            .unwrap()
            .id;
        let assigned = set_task_event_with(
            &session,
            directory.path(),
            DataMode::Test,
            SetTaskEventRequest {
                expected_revision: task_snapshot.revision,
                entry_id: task_id.to_string(),
                event_id: Some(event_id.to_string()),
            },
        )
        .unwrap();
        let task = assigned
            .entries
            .iter()
            .find(|entry| entry.id == task_id)
            .unwrap();
        assert_eq!(task.event_id, Some(event_id));

        // Reassigning the same event is a no-op error, keeping revision.
        let error = set_task_event_with(
            &session,
            directory.path(),
            DataMode::Test,
            SetTaskEventRequest {
                expected_revision: assigned.revision,
                entry_id: task_id.to_string(),
                event_id: Some(event_id.to_string()),
            },
        )
        .unwrap_err();
        assert!(error.contains("内容未更改"), "{error}");

        // Unassigning clears only the task's event link.
        let cleared = set_task_event_with(
            &session,
            directory.path(),
            DataMode::Test,
            SetTaskEventRequest {
                expected_revision: assigned.revision,
                entry_id: task_id.to_string(),
                event_id: None,
            },
        )
        .unwrap();
        let task = cleared
            .entries
            .iter()
            .find(|entry| entry.id == task_id)
            .unwrap();
        assert_eq!(task.event_id, None);

        // Assigning a nonexistent event is rejected.
        let error = set_task_event_with(
            &session,
            directory.path(),
            DataMode::Test,
            SetTaskEventRequest {
                expected_revision: cleared.revision,
                entry_id: task_id.to_string(),
                event_id: Some("00000000-0000-0000-0000-000000000000".into()),
            },
        )
        .unwrap_err();
        assert!(error.contains("归属事件不存在"), "{error}");
    }

    #[test]
    fn set_task_event_allows_migration_targets_and_scheduled_tasks_but_blocks_history() {
        let (directory, session, _) = setup(None);
        let base = snapshot(&session, directory.path());
        let event_snapshot = add_rapid_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            AddRapidEntryRequest {
                expected_revision: base.revision,
                page_date: base.today.date.clone(),
                kind: JournalEntryKind::Event,
                raw_text: "年度评审".into(),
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

        // A migrated target carries migratedFromId but is still an active task.
        let task_snapshot = add_rapid_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            AddRapidEntryRequest {
                expected_revision: event_snapshot.revision,
                page_date: base.today.date.clone(),
                kind: JournalEntryKind::Task,
                raw_text: "迁移目标任务".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        let source_id = task_snapshot
            .entries
            .iter()
            .find(|entry| entry.text == "迁移目标任务")
            .unwrap()
            .id;
        let migrated = migrate_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            MigrateEntryRequest {
                expected_revision: task_snapshot.revision,
                entry_id: source_id.to_string(),
                destination: EntryDestination::Future {
                    month: JournalMonth::new(2027, 1),
                },
            },
        )
        .unwrap();
        let target = migrated
            .entries
            .iter()
            .find(|entry| entry.migrated_from_id == Some(source_id))
            .unwrap()
            .clone();
        assert_eq!(target.state, JournalEntryState::Open);
        let source = migrated
            .entries
            .iter()
            .find(|entry| entry.id == source_id)
            .unwrap()
            .clone();

        let assigned = set_task_event_with(
            &session,
            directory.path(),
            DataMode::Test,
            SetTaskEventRequest {
                expected_revision: migrated.revision,
                entry_id: target.id.to_string(),
                event_id: Some(event_id.to_string()),
            },
        )
        .unwrap();
        let updated_target = assigned
            .entries
            .iter()
            .find(|entry| entry.id == target.id)
            .unwrap();
        assert_eq!(updated_target.event_id, Some(event_id));
        assert_eq!(updated_target.migrated_from_id, Some(source_id));
        assert_eq!(updated_target.state, JournalEntryState::Open);
        assert_eq!(updated_target.location, target.location);
        assert_eq!(updated_target.text, target.text);
        let stored_source = assigned
            .entries
            .iter()
            .find(|entry| entry.id == source_id)
            .unwrap();
        assert_eq!(stored_source.migrated_to_id, Some(target.id));
        assert_eq!(stored_source.event_id, None);

        // The history source cannot change its event assignment.
        let history_error = set_task_event_with(
            &session,
            directory.path(),
            DataMode::Test,
            SetTaskEventRequest {
                expected_revision: assigned.revision,
                entry_id: source.id.to_string(),
                event_id: Some(event_id.to_string()),
            },
        )
        .unwrap_err();
        assert!(history_error.contains("迁移历史"), "{history_error}");

        // An ordinary task moved into the Future Log becomes Scheduled but has
        // no migration link; it remains eligible for event assignment.
        let plain_snapshot = add_rapid_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            AddRapidEntryRequest {
                expected_revision: assigned.revision,
                page_date: base.today.date.clone(),
                kind: JournalEntryKind::Task,
                raw_text: "未来计划任务".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        let plain_id = plain_snapshot
            .entries
            .iter()
            .find(|entry| entry.text == "未来计划任务")
            .unwrap()
            .id;
        let moved = move_entry_with(
            &session,
            directory.path(),
            DataMode::Test,
            MoveEntryRequest {
                expected_revision: plain_snapshot.revision,
                entry_id: plain_id.to_string(),
                destination: EntryDestination::Future {
                    month: JournalMonth::new(2027, 2),
                },
            },
        )
        .unwrap();
        let scheduled = moved
            .entries
            .iter()
            .find(|entry| entry.id == plain_id)
            .unwrap();
        assert_eq!(scheduled.state, JournalEntryState::Scheduled);
        assert_eq!(scheduled.migrated_from_id, None);
        assert_eq!(scheduled.migrated_to_id, None);
        let scheduled_assigned = set_task_event_with(
            &session,
            directory.path(),
            DataMode::Test,
            SetTaskEventRequest {
                expected_revision: moved.revision,
                entry_id: plain_id.to_string(),
                event_id: Some(event_id.to_string()),
            },
        )
        .unwrap();
        let scheduled = scheduled_assigned
            .entries
            .iter()
            .find(|entry| entry.id == plain_id)
            .unwrap();
        assert_eq!(scheduled.state, JournalEntryState::Scheduled);
        assert_eq!(scheduled.event_id, Some(event_id));
    }
}
