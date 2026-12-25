use super::journal::{parse_entry_id, write_snapshot_with};
use crate::AppState;
use desktodo_contracts::{
    AddCollectionEntryRequest, ArchiveCollectionRequest, CreateCollectionRequest,
    DeleteCollectionRequest, IndexRequest, IndexView, JournalSnapshot,
    RemoveEntryFromCollectionRequest, UpdateCollectionRequest, UpdateEntryCollectionsRequest,
    UpdateEntryRequest,
};
use desktodo_core::{
    collection_name_issue, normalize_color_hex, normalize_line, parse_rapid_log, JournalEntryKind,
    JournalEntryLocation,
};
use desktodo_storage_json::{DataMode, JournalSession, SessionError};
use std::collections::BTreeSet;
use std::path::Path;
use tauri::State;
use uuid::Uuid;

fn parse_collection_id(raw: &str) -> Result<Uuid, SessionError> {
    Uuid::parse_str(raw).map_err(|_| SessionError::Rejected("合集编号无效".to_string()))
}

fn parse_collection_ids(raw: &[String]) -> Result<Vec<Uuid>, SessionError> {
    raw.iter().map(|value| parse_collection_id(value)).collect()
}

fn rejected(error: impl Into<String>) -> SessionError {
    SessionError::Rejected(error.into())
}

pub(crate) fn create_collection_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: CreateCollectionRequest,
) -> Result<JournalSnapshot, String> {
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            if let Some(issue) = collection_name_issue(&request.name, None, store.collections()) {
                return Err(rejected(issue));
            }
            if store
                .add_collection(&request.name, request.color_hex.as_deref())
                .is_none()
            {
                return Err(rejected(store.last_save_error().unwrap_or("创建合集失败")));
            }
            Ok(())
        },
    )
}

pub(crate) fn update_collection_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: UpdateCollectionRequest,
) -> Result<JournalSnapshot, String> {
    let id = parse_collection_id(&request.collection_id).map_err(|error| error.to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            if request.base_revision > request.expected_revision {
                return Err(rejected("基准版本无效"));
            }
            let Some(existing) = store.data().collection(id).cloned() else {
                return Err(rejected(
                    "编辑冲突：合集不存在或已被删除，草稿已保留，请重新载入",
                ));
            };
            if normalize_line(&request.original_name) != existing.name {
                return Err(rejected(
                    "编辑冲突：合集名称已被其他修改，草稿已保留，请重新载入后重试",
                ));
            }
            if let Some(issue) = collection_name_issue(&request.name, Some(id), store.collections())
            {
                return Err(rejected(issue));
            }
            let normalized_name = normalize_line(&request.name);
            let existing_color = normalize_color_hex(existing.color_hex.as_deref());
            let original_color = normalize_color_hex(request.original_color_hex.as_deref());
            let requested_color = normalize_color_hex(request.color_hex.as_deref());
            let effective_color = if existing_color != original_color {
                if requested_color != original_color {
                    return Err(rejected(
                        "编辑冲突：合集颜色已被其他修改，草稿已保留，请重新载入后重试",
                    ));
                }
                existing_color.clone()
            } else {
                requested_color.clone()
            };
            if normalized_name == existing.name && effective_color == existing_color {
                return Err(rejected("内容未更改"));
            }
            if !store.update_collection(id, &request.name, effective_color.as_deref()) {
                return Err(rejected(store.last_save_error().unwrap_or("保存合集失败")));
            }
            Ok(())
        },
    )
}

pub(crate) fn archive_collection_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: ArchiveCollectionRequest,
) -> Result<JournalSnapshot, String> {
    let id = parse_collection_id(&request.collection_id).map_err(|error| error.to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            let Some(existing) = store.data().collection(id) else {
                return Err(rejected("合集不存在"));
            };
            if existing.is_archived == request.archived {
                return Err(rejected("内容未更改"));
            }
            if !store.archive_collection(id, request.archived) {
                return Err(rejected(store.last_save_error().unwrap_or("归档操作失败")));
            }
            Ok(())
        },
    )
}

pub(crate) fn delete_collection_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: DeleteCollectionRequest,
) -> Result<JournalSnapshot, String> {
    let id = parse_collection_id(&request.collection_id).map_err(|error| error.to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            if store.data().collection(id).is_none() {
                return Err(rejected("合集不存在"));
            }
            if !store.delete_collection(id) {
                return Err(rejected(store.last_save_error().unwrap_or("删除合集失败")));
            }
            Ok(())
        },
    )
}

pub(crate) fn add_collection_entry_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: AddCollectionEntryRequest,
) -> Result<JournalSnapshot, String> {
    let collection_id =
        parse_collection_id(&request.collection_id).map_err(|error| error.to_string())?;
    let reference_ids =
        parse_collection_ids(&request.collection_ids).map_err(|error| error.to_string())?;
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
            if store.data().collection(collection_id).is_none() {
                return Err(rejected("合集不存在"));
            }
            let parsed = parse_rapid_log(&request.raw_text, request.kind)
                .ok_or_else(|| rejected("请输入有效内容"))?;
            if event_id.is_some() && parsed.kind != JournalEntryKind::Task {
                return Err(rejected("只有任务可以归属事件"));
            }
            if let Some(event_id) = event_id {
                let valid_event = store
                    .data()
                    .entry(event_id)
                    .is_some_and(|entry| entry.kind == JournalEntryKind::Event);
                if !valid_event {
                    return Err(rejected("归属事件不存在"));
                }
            }
            for &reference_id in &reference_ids {
                if reference_id == collection_id {
                    continue;
                }
                let Some(target) = store.data().collection(reference_id) else {
                    return Err(rejected("合集不存在"));
                };
                if target.is_archived {
                    return Err(rejected("已归档合集不能新增引用"));
                }
            }
            let added = store.add_entry(
                parsed.kind,
                &parsed.text,
                JournalEntryLocation::Collection { collection_id },
                &reference_ids,
                if parsed.kind == JournalEntryKind::Task {
                    event_id
                } else {
                    None
                },
            );
            if added.is_none() {
                return Err(rejected(store.last_save_error().unwrap_or("添加失败")));
            }
            Ok(())
        },
    )
}

pub(crate) fn update_entry_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: UpdateEntryRequest,
) -> Result<JournalSnapshot, String> {
    let id = parse_entry_id(&request.entry_id).map_err(|error| error.to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            if request.base_revision > request.expected_revision {
                return Err(rejected("基准版本无效"));
            }
            let Some(existing) = store.data().entry(id).cloned() else {
                return Err(rejected(
                    "编辑冲突：条目不存在或已被删除，草稿已保留，请重新载入",
                ));
            };
            if normalize_line(&request.original_text) != existing.text {
                return Err(rejected(
                    "编辑冲突：条目内容已被其他修改，草稿已保留，请重新载入后重试",
                ));
            }
            if let Some(raw) = request.text.as_deref() {
                if normalize_line(raw).is_empty() {
                    return Err(rejected("条目内容不能为空"));
                }
            }
            let next_text = request
                .text
                .as_deref()
                .map(normalize_line)
                .unwrap_or_else(|| existing.text.clone());
            let next_kind = request.kind.unwrap_or(existing.kind);
            if next_text == existing.text && next_kind == existing.kind {
                return Err(rejected("内容未更改"));
            }
            if !store.update_entry(id, request.text.as_deref(), request.kind) {
                return Err(rejected(
                    store
                        .last_save_error()
                        .unwrap_or("无法编辑该记录（迁移历史记录不能修改类型）"),
                ));
            }
            Ok(())
        },
    )
}

pub(crate) fn update_entry_collections_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: UpdateEntryCollectionsRequest,
) -> Result<JournalSnapshot, String> {
    let entry_id = parse_entry_id(&request.entry_id).map_err(|error| error.to_string())?;
    let collection_ids =
        parse_collection_ids(&request.collection_ids).map_err(|error| error.to_string())?;
    let original_collection_ids = parse_collection_ids(&request.original_collection_ids)
        .map_err(|error| error.to_string())?;
    let original_set: BTreeSet<Uuid> = original_collection_ids.into_iter().collect();
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            if request.base_revision > request.expected_revision {
                return Err(rejected("基准版本无效"));
            }
            let Some(existing) = store.data().entry(entry_id) else {
                return Err(rejected(
                    "编辑冲突：条目不存在或已被删除，草稿已保留，请重新载入",
                ));
            };
            let current_set: BTreeSet<Uuid> = existing.collection_ids.iter().copied().collect();
            if current_set != original_set {
                return Err(rejected(
                    "编辑冲突：合集引用已被其他修改，草稿已保留，请重新载入后重试",
                ));
            }
            match store.set_entry_collections(entry_id, &collection_ids) {
                Ok(_) => Ok(()),
                Err(message) => Err(SessionError::Rejected(message)),
            }
        },
    )
}

pub(crate) fn remove_entry_from_collection_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: RemoveEntryFromCollectionRequest,
) -> Result<JournalSnapshot, String> {
    let entry_id = parse_entry_id(&request.entry_id).map_err(|error| error.to_string())?;
    let collection_id =
        parse_collection_id(&request.collection_id).map_err(|error| error.to_string())?;
    write_snapshot_with(
        session,
        data_directory,
        mode,
        request.expected_revision,
        |store| {
            let Some(entry) = store.data().entry(entry_id) else {
                return Err(rejected("条目不存在"));
            };
            if !entry.collection_ids.contains(&collection_id) {
                return Err(rejected("该条目不在合集中"));
            }
            if !store.remove_entry_from_collection(entry_id, collection_id) {
                return Err(rejected(store.last_save_error().unwrap_or("移出合集失败")));
            }
            Ok(())
        },
    )
}

pub(crate) fn get_index_with(session: &JournalSession, query: &str) -> Result<IndexView, String> {
    session
        .snapshot(|store| IndexView::from_data(store.data(), query, store.local_zone()))
        .map_err(|error| error.to_string())
}

#[tauri::command]
pub fn create_collection(
    state: State<'_, AppState>,
    request: CreateCollectionRequest,
) -> Result<JournalSnapshot, String> {
    create_collection_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn update_collection(
    state: State<'_, AppState>,
    request: UpdateCollectionRequest,
) -> Result<JournalSnapshot, String> {
    update_collection_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn archive_collection(
    state: State<'_, AppState>,
    request: ArchiveCollectionRequest,
) -> Result<JournalSnapshot, String> {
    archive_collection_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn delete_collection(
    state: State<'_, AppState>,
    request: DeleteCollectionRequest,
) -> Result<JournalSnapshot, String> {
    delete_collection_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn add_collection_entry(
    state: State<'_, AppState>,
    request: AddCollectionEntryRequest,
) -> Result<JournalSnapshot, String> {
    add_collection_entry_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn update_entry(
    state: State<'_, AppState>,
    request: UpdateEntryRequest,
) -> Result<JournalSnapshot, String> {
    update_entry_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn update_entry_collections(
    state: State<'_, AppState>,
    request: UpdateEntryCollectionsRequest,
) -> Result<JournalSnapshot, String> {
    update_entry_collections_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn remove_entry_from_collection(
    state: State<'_, AppState>,
    request: RemoveEntryFromCollectionRequest,
) -> Result<JournalSnapshot, String> {
    remove_entry_from_collection_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn get_index(state: State<'_, AppState>, request: IndexRequest) -> Result<IndexView, String> {
    get_index_with(&state.session, &request.query)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::commands::journal::{add_rapid_entry_with, snapshot_of};
    use chrono::{TimeZone, Utc};
    use desktodo_contracts::{AddRapidEntryRequest, DeleteEntryRequest, JournalSnapshot};
    use desktodo_core::{JournalEntryState, LocalDate, LocalTimeZone};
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

    fn setup(
        journal: Option<&str>,
        read_only: bool,
    ) -> (tempfile::TempDir, JournalSession, PathBuf, DataMode) {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        if let Some(name) = journal {
            fs::copy(fixtures_dir().join(name), &path).unwrap();
        }
        let session = JournalSession::open(
            &path,
            LocalTimeZone::fixed(480),
            Arc::new(fixed_time) as desktodo_storage_json::Clock,
            read_only,
        )
        .unwrap();
        session.load().unwrap();
        let mode = if read_only {
            DataMode::ReadOnlyPreview
        } else {
            DataMode::Test
        };
        (directory, session, path, mode)
    }

    fn snapshot(session: &JournalSession, directory: &Path, mode: DataMode) -> JournalSnapshot {
        snapshot_of(session, directory, mode).unwrap()
    }

    #[test]
    fn collection_crud_validation_archive_restore_and_delete_move_entries_to_daily() {
        let (directory, session, path, mode) = setup(None, false);
        let initial = snapshot(&session, directory.path(), mode);
        assert_eq!(initial.revision, 1);

        let created = create_collection_with(
            &session,
            directory.path(),
            mode,
            CreateCollectionRequest {
                expected_revision: initial.revision,
                name: "  工作   项目  ".into(),
                color_hex: Some("#1f44e6".into()),
            },
        )
        .unwrap();
        assert_eq!(created.revision, initial.revision + 1);
        let work = created.collections[0].clone();
        assert_eq!(work.name, "工作 项目");
        assert_eq!(work.color_hex.as_deref(), Some("#1F44E6"));
        assert!(!work.is_archived);

        let duplicate = create_collection_with(
            &session,
            directory.path(),
            mode,
            CreateCollectionRequest {
                expected_revision: created.revision,
                name: "工作 项目".into(),
                color_hex: None,
            },
        )
        .unwrap_err();
        assert!(duplicate.contains("合集名称重复"));
        let empty = create_collection_with(
            &session,
            directory.path(),
            mode,
            CreateCollectionRequest {
                expected_revision: created.revision,
                name: "   ".into(),
                color_hex: None,
            },
        )
        .unwrap_err();
        assert!(empty.contains("合集名称不能为空"));

        let second_created = create_collection_with(
            &session,
            directory.path(),
            mode,
            CreateCollectionRequest {
                expected_revision: created.revision,
                name: "生活".into(),
                color_hex: None,
            },
        )
        .unwrap();
        let life = second_created
            .collections
            .iter()
            .find(|collection| collection.name == "生活")
            .unwrap()
            .clone();

        let unchanged = update_collection_with(
            &session,
            directory.path(),
            mode,
            UpdateCollectionRequest {
                expected_revision: second_created.revision,
                collection_id: work.id.to_string(),
                name: "工作 项目".into(),
                color_hex: Some("#1F44E6".into()),
                base_revision: created.revision,
                original_name: "工作 项目".into(),
                original_color_hex: Some("#1F44E6".into()),
            },
        )
        .unwrap_err();
        assert!(unchanged.contains("内容未更改"));
        let renamed = update_collection_with(
            &session,
            directory.path(),
            mode,
            UpdateCollectionRequest {
                expected_revision: second_created.revision,
                collection_id: work.id.to_string(),
                name: "工作".into(),
                color_hex: work.color_hex.clone(),
                base_revision: created.revision,
                original_name: "工作 项目".into(),
                original_color_hex: work.color_hex.clone(),
            },
        )
        .unwrap();
        assert_eq!(renamed.revision, second_created.revision + 1);
        assert_eq!(
            renamed
                .collections
                .iter()
                .find(|collection| collection.id == work.id)
                .unwrap()
                .name,
            "工作"
        );
        let rename_duplicate = update_collection_with(
            &session,
            directory.path(),
            mode,
            UpdateCollectionRequest {
                expected_revision: renamed.revision,
                collection_id: work.id.to_string(),
                name: "生活".into(),
                color_hex: work.color_hex.clone(),
                base_revision: renamed.revision,
                original_name: "工作".into(),
                original_color_hex: work.color_hex.clone(),
            },
        )
        .unwrap_err();
        assert!(rename_duplicate.contains("合集名称重复"));

        let archived = archive_collection_with(
            &session,
            directory.path(),
            mode,
            ArchiveCollectionRequest {
                expected_revision: renamed.revision,
                collection_id: work.id.to_string(),
                archived: true,
            },
        )
        .unwrap();
        assert!(
            archived
                .collections
                .iter()
                .find(|collection| collection.id == work.id)
                .unwrap()
                .is_archived
        );
        let archive_again = archive_collection_with(
            &session,
            directory.path(),
            mode,
            ArchiveCollectionRequest {
                expected_revision: archived.revision,
                collection_id: work.id.to_string(),
                archived: true,
            },
        )
        .unwrap_err();
        assert!(archive_again.contains("内容未更改"));
        let restored = archive_collection_with(
            &session,
            directory.path(),
            mode,
            ArchiveCollectionRequest {
                expected_revision: archived.revision,
                collection_id: work.id.to_string(),
                archived: false,
            },
        )
        .unwrap();
        assert!(
            !restored
                .collections
                .iter()
                .find(|collection| collection.id == work.id)
                .unwrap()
                .is_archived
        );

        let owned_added = add_collection_entry_with(
            &session,
            directory.path(),
            mode,
            AddCollectionEntryRequest {
                expected_revision: restored.revision,
                collection_id: work.id.to_string(),
                kind: JournalEntryKind::Task,
                raw_text: "• 合集里的任务".into(),
                collection_ids: vec![life.id.to_string()],
                event_id: None,
            },
        )
        .unwrap();
        let owned = owned_added
            .entries
            .iter()
            .find(|entry| entry.text == "合集里的任务")
            .unwrap();
        assert_eq!(
            owned.location,
            JournalEntryLocation::Collection {
                collection_id: work.id
            }
        );
        assert_eq!(owned.collection_ids, vec![life.id]);

        let daily_added = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: owned_added.revision,
                page_date: "2026-12-22".into(),
                kind: JournalEntryKind::Note,
                raw_text: "– 被引用的日记".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        let daily = daily_added
            .entries
            .iter()
            .find(|entry| entry.text == "被引用的日记")
            .unwrap();
        let referenced = update_entry_collections_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryCollectionsRequest {
                expected_revision: daily_added.revision,
                entry_id: daily.id.to_string(),
                collection_ids: vec![work.id.to_string(), life.id.to_string()],
                base_revision: daily_added.revision,
                original_collection_ids: vec![],
            },
        )
        .unwrap();
        assert!(referenced
            .entries
            .iter()
            .find(|entry| entry.id == daily.id)
            .unwrap()
            .collection_ids
            .contains(&work.id));

        let deleted = delete_collection_with(
            &session,
            directory.path(),
            mode,
            DeleteCollectionRequest {
                expected_revision: referenced.revision,
                collection_id: work.id.to_string(),
            },
        )
        .unwrap();
        assert!(!deleted.collections.iter().any(|c| c.id == work.id));
        let moved = deleted
            .entries
            .iter()
            .find(|entry| entry.text == "合集里的任务")
            .unwrap();
        assert_eq!(
            moved.location,
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 23)
            }
        );
        assert_eq!(moved.collection_ids, vec![life.id]);
        let preserved = deleted
            .entries
            .iter()
            .find(|entry| entry.text == "被引用的日记")
            .unwrap();
        assert_eq!(
            preserved.location,
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 22)
            }
        );
        assert_eq!(preserved.collection_ids, vec![life.id]);

        let reloaded = snapshot_of(&session, directory.path(), mode).unwrap();
        assert_eq!(reloaded.revision, deleted.revision);
        assert!(path.exists());
    }

    #[test]
    fn inline_edit_and_atomic_collection_toggle_roll_back_on_invalid_target() {
        let (directory, session, _, mode) = setup(Some("journal/v1-full.json"), false);
        let initial = snapshot(&session, directory.path(), mode);
        let existing_collection = initial.collections[0].clone();
        let entry = initial
            .entries
            .iter()
            .find(|entry| entry.text == "准备会议材料")
            .unwrap()
            .clone();

        let added = create_collection_with(
            &session,
            directory.path(),
            mode,
            CreateCollectionRequest {
                expected_revision: initial.revision,
                name: "复盘".into(),
                color_hex: None,
            },
        )
        .unwrap();
        let review = added
            .collections
            .iter()
            .find(|collection| collection.name == "复盘")
            .unwrap()
            .clone();

        let updated = update_entry_collections_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryCollectionsRequest {
                expected_revision: added.revision,
                entry_id: entry.id.to_string(),
                collection_ids: vec![review.id.to_string()],
                base_revision: added.revision,
                original_collection_ids: entry.collection_ids.iter().map(Uuid::to_string).collect(),
            },
        )
        .unwrap();
        assert_eq!(updated.revision, added.revision + 1);
        assert_eq!(
            updated
                .entries
                .iter()
                .find(|item| item.id == entry.id)
                .unwrap()
                .collection_ids,
            vec![review.id]
        );

        // One valid id plus one invalid id must reject the whole batch with
        // no partial reference added and no revision change.
        let invalid = update_entry_collections_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryCollectionsRequest {
                expected_revision: updated.revision,
                entry_id: entry.id.to_string(),
                collection_ids: vec![
                    existing_collection.id.to_string(),
                    Uuid::new_v4().to_string(),
                ],
                base_revision: updated.revision,
                original_collection_ids: vec![review.id.to_string()],
            },
        )
        .unwrap_err();
        assert!(invalid.contains("合集不存在"));
        let after_failure = snapshot(&session, directory.path(), mode);
        assert_eq!(after_failure.revision, updated.revision);
        assert_eq!(
            after_failure
                .entries
                .iter()
                .find(|item| item.id == entry.id)
                .unwrap()
                .collection_ids,
            vec![review.id]
        );

        let edited = update_entry_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryRequest {
                expected_revision: updated.revision,
                entry_id: entry.id.to_string(),
                text: Some("  准备   会议资料  ".into()),
                kind: None,
                base_revision: added.revision,
                original_text: entry.text.clone(),
            },
        )
        .unwrap();
        let edited_entry = edited
            .entries
            .iter()
            .find(|item| item.id == entry.id)
            .unwrap();
        assert_eq!(edited_entry.text, "准备 会议资料");
        assert_eq!(edited_entry.kind, JournalEntryKind::Task);
        assert_eq!(edited_entry.state, JournalEntryState::Open);
        let blank = update_entry_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryRequest {
                expected_revision: edited.revision,
                entry_id: entry.id.to_string(),
                text: Some("   ".into()),
                kind: None,
                base_revision: edited.revision,
                original_text: edited_entry.text.clone(),
            },
        )
        .unwrap_err();
        assert!(blank.contains("条目内容不能为空"));
        let unchanged = update_entry_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryRequest {
                expected_revision: edited.revision,
                entry_id: entry.id.to_string(),
                text: Some("准备 会议资料".into()),
                kind: Some(JournalEntryKind::Task),
                base_revision: edited.revision,
                original_text: edited_entry.text.clone(),
            },
        )
        .unwrap_err();
        assert!(unchanged.contains("内容未更改"));

        let removed = remove_entry_from_collection_with(
            &session,
            directory.path(),
            mode,
            RemoveEntryFromCollectionRequest {
                expected_revision: edited.revision,
                entry_id: entry.id.to_string(),
                collection_id: review.id.to_string(),
            },
        )
        .unwrap();
        let original = removed
            .entries
            .iter()
            .find(|item| item.id == entry.id)
            .unwrap();
        assert_eq!(
            original.location,
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 22)
            },
            "removing a reference never deletes the original log entry"
        );
        assert!(original.collection_ids.is_empty());
        let remove_again = remove_entry_from_collection_with(
            &session,
            directory.path(),
            mode,
            RemoveEntryFromCollectionRequest {
                expected_revision: removed.revision,
                entry_id: entry.id.to_string(),
                collection_id: review.id.to_string(),
            },
        )
        .unwrap_err();
        assert!(remove_again.contains("该条目不在合集中"));
    }

    #[test]
    fn collection_entry_validation_supports_event_and_rejects_archived_or_bad_refs() {
        let (directory, session, _, mode) = setup(None, false);
        let start = snapshot(&session, directory.path(), mode);
        let created = create_collection_with(
            &session,
            directory.path(),
            mode,
            CreateCollectionRequest {
                expected_revision: start.revision,
                name: "活动".into(),
                color_hex: None,
            },
        )
        .unwrap();
        let active = created.collections[0].clone();
        let archived_created = create_collection_with(
            &session,
            directory.path(),
            mode,
            CreateCollectionRequest {
                expected_revision: created.revision,
                name: "归档".into(),
                color_hex: None,
            },
        )
        .unwrap();
        let archived = archived_created
            .collections
            .iter()
            .find(|collection| collection.name == "归档")
            .unwrap()
            .clone();
        let archived_state = archive_collection_with(
            &session,
            directory.path(),
            mode,
            ArchiveCollectionRequest {
                expected_revision: archived_created.revision,
                collection_id: archived.id.to_string(),
                archived: true,
            },
        )
        .unwrap();
        let with_event = add_rapid_entry_with(
            &session,
            directory.path(),
            mode,
            AddRapidEntryRequest {
                expected_revision: archived_state.revision,
                page_date: "2026-12-23".into(),
                kind: JournalEntryKind::Event,
                raw_text: "○ 发布会".into(),
                record_date: None,
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap();
        let event = with_event
            .entries
            .iter()
            .find(|entry| entry.text == "发布会")
            .unwrap()
            .clone();
        let added = add_collection_entry_with(
            &session,
            directory.path(),
            mode,
            AddCollectionEntryRequest {
                expected_revision: with_event.revision,
                collection_id: active.id.to_string(),
                kind: JournalEntryKind::Task,
                raw_text: "• 准备发布会".into(),
                collection_ids: vec![],
                event_id: Some(event.id.to_string()),
            },
        )
        .unwrap();
        let task = added
            .entries
            .iter()
            .find(|entry| entry.text == "准备发布会")
            .unwrap();
        assert_eq!(task.event_id, Some(event.id));
        assert_eq!(
            task.location,
            JournalEntryLocation::Collection {
                collection_id: active.id
            }
        );

        let archived_ref = add_collection_entry_with(
            &session,
            directory.path(),
            mode,
            AddCollectionEntryRequest {
                expected_revision: added.revision,
                collection_id: active.id.to_string(),
                kind: JournalEntryKind::Note,
                raw_text: "– 引用归档".into(),
                collection_ids: vec![archived.id.to_string()],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(archived_ref.contains("已归档合集不能新增引用"));
        let event_kind_with_id = add_collection_entry_with(
            &session,
            directory.path(),
            mode,
            AddCollectionEntryRequest {
                expected_revision: added.revision,
                collection_id: active.id.to_string(),
                kind: JournalEntryKind::Event,
                raw_text: "○ 活动".into(),
                collection_ids: vec![],
                event_id: Some(event.id.to_string()),
            },
        )
        .unwrap_err();
        assert!(event_kind_with_id.contains("只有任务可以归属事件"));
        let missing_event = add_collection_entry_with(
            &session,
            directory.path(),
            mode,
            AddCollectionEntryRequest {
                expected_revision: added.revision,
                collection_id: active.id.to_string(),
                kind: JournalEntryKind::Task,
                raw_text: "任务".into(),
                collection_ids: vec![],
                event_id: Some(Uuid::new_v4().to_string()),
            },
        )
        .unwrap_err();
        assert!(missing_event.contains("归属事件不存在"));
        let empty = add_collection_entry_with(
            &session,
            directory.path(),
            mode,
            AddCollectionEntryRequest {
                expected_revision: added.revision,
                collection_id: active.id.to_string(),
                kind: JournalEntryKind::Note,
                raw_text: "   ".into(),
                collection_ids: vec![],
                event_id: None,
            },
        )
        .unwrap_err();
        assert!(empty.contains("请输入有效内容"));
        let unchanged = snapshot(&session, directory.path(), mode);
        assert_eq!(unchanged.revision, added.revision);
    }

    #[test]
    fn edit_conflicts_detect_external_field_changes_but_allow_unrelated_updates() {
        let (directory, session, _, mode) = setup(Some("journal/v1-full.json"), false);
        let initial = snapshot(&session, directory.path(), mode);
        let entry = initial
            .entries
            .iter()
            .find(|entry| entry.text == "准备会议材料")
            .unwrap()
            .clone();
        let source = initial
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == "55555555-5555-4555-8555-555555555555")
            .unwrap()
            .clone();
        let collection = initial.collections[0].clone();

        // Unrelated change advances the revision; a stale text edit still
        // succeeds because the edited field itself is unchanged.
        let after_unrelated = create_collection_with(
            &session,
            directory.path(),
            mode,
            CreateCollectionRequest {
                expected_revision: initial.revision,
                name: "无关变更".into(),
                color_hex: None,
            },
        )
        .unwrap();
        assert!(after_unrelated.revision > initial.revision);
        let edited = update_entry_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryRequest {
                expected_revision: after_unrelated.revision,
                entry_id: entry.id.to_string(),
                text: Some("准备 会议资料".into()),
                kind: None,
                base_revision: initial.revision,
                original_text: entry.text.clone(),
            },
        )
        .unwrap();
        assert_eq!(
            edited
                .entries
                .iter()
                .find(|item| item.id == entry.id)
                .unwrap()
                .text,
            "准备 会议资料"
        );

        // Another writer changes the same entry; submitting the stale draft
        // with the latest expected revision must not overwrite it.
        let externally_edited = update_entry_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryRequest {
                expected_revision: edited.revision,
                entry_id: entry.id.to_string(),
                text: Some("外部修改后的标题".into()),
                kind: None,
                base_revision: edited.revision,
                original_text: "准备 会议资料".into(),
            },
        )
        .unwrap();
        let conflict = update_entry_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryRequest {
                expected_revision: externally_edited.revision,
                entry_id: entry.id.to_string(),
                text: Some("基于旧草稿的标题".into()),
                kind: None,
                base_revision: edited.revision,
                original_text: "准备 会议资料".into(),
            },
        )
        .unwrap_err();
        assert!(conflict.contains("编辑冲突"), "{conflict}");
        assert!(conflict.contains("草稿已保留"));
        let after_conflict = snapshot(&session, directory.path(), mode);
        assert_eq!(after_conflict.revision, externally_edited.revision);
        assert_eq!(
            after_conflict
                .entries
                .iter()
                .find(|item| item.id == entry.id)
                .unwrap()
                .text,
            "外部修改后的标题"
        );

        // Collection references: stale baseline after another reference edit
        // is rejected instead of silently replacing the newer references.
        let refs_changed = update_entry_collections_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryCollectionsRequest {
                expected_revision: after_conflict.revision,
                entry_id: entry.id.to_string(),
                collection_ids: vec![collection.id.to_string()],
                base_revision: after_conflict.revision,
                original_collection_ids: vec![],
            },
        )
        .unwrap();
        let ref_conflict = update_entry_collections_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryCollectionsRequest {
                expected_revision: refs_changed.revision,
                entry_id: entry.id.to_string(),
                collection_ids: vec![],
                base_revision: after_conflict.revision,
                original_collection_ids: vec![],
            },
        )
        .unwrap_err();
        assert!(ref_conflict.contains("编辑冲突"), "{ref_conflict}");
        assert_eq!(
            snapshot(&session, directory.path(), mode)
                .entries
                .iter()
                .find(|item| item.id == entry.id)
                .unwrap()
                .collection_ids,
            vec![collection.id]
        );

        // Rename conflict when the name changed externally.
        let renamed = update_collection_with(
            &session,
            directory.path(),
            mode,
            UpdateCollectionRequest {
                expected_revision: refs_changed.revision,
                collection_id: collection.id.to_string(),
                name: "项目新名".into(),
                color_hex: collection.color_hex.clone(),
                base_revision: refs_changed.revision,
                original_name: collection.name.clone(),
                original_color_hex: collection.color_hex.clone(),
            },
        )
        .unwrap();
        let rename_conflict = update_collection_with(
            &session,
            directory.path(),
            mode,
            UpdateCollectionRequest {
                expected_revision: renamed.revision,
                collection_id: collection.id.to_string(),
                name: "旧草稿名称".into(),
                color_hex: collection.color_hex.clone(),
                base_revision: refs_changed.revision,
                original_name: collection.name.clone(),
                original_color_hex: collection.color_hex.clone(),
            },
        )
        .unwrap_err();
        assert!(rename_conflict.contains("编辑冲突"), "{rename_conflict}");
        assert_eq!(
            snapshot(&session, directory.path(), mode)
                .collections
                .iter()
                .find(|item| item.id == collection.id)
                .unwrap()
                .name,
            "项目新名"
        );

        // Unrelated color change is preserved when a stale rename draft is
        // applied after reloading the latest snapshot.
        let recolored = update_collection_with(
            &session,
            directory.path(),
            mode,
            UpdateCollectionRequest {
                expected_revision: renamed.revision,
                collection_id: collection.id.to_string(),
                name: "项目新名".into(),
                color_hex: Some("#B4690E".into()),
                base_revision: renamed.revision,
                original_name: "项目新名".into(),
                original_color_hex: collection.color_hex.clone(),
            },
        )
        .unwrap();
        let stale_rename = update_collection_with(
            &session,
            directory.path(),
            mode,
            UpdateCollectionRequest {
                expected_revision: recolored.revision,
                collection_id: collection.id.to_string(),
                name: "项目最终名".into(),
                color_hex: collection.color_hex.clone(),
                base_revision: renamed.revision,
                original_name: "项目新名".into(),
                original_color_hex: collection.color_hex.clone(),
            },
        )
        .unwrap();
        let final_collection = stale_rename
            .collections
            .iter()
            .find(|item| item.id == collection.id)
            .unwrap();
        assert_eq!(final_collection.name, "项目最终名");
        assert_eq!(final_collection.color_hex.as_deref(), Some("#B4690E"));

        // Historical migration sources reject type changes through the
        // command while storing the snapshot unchanged.
        let history_error = update_entry_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryRequest {
                expected_revision: stale_rename.revision,
                entry_id: source.id.to_string(),
                text: None,
                kind: Some(JournalEntryKind::Note),
                base_revision: stale_rename.revision,
                original_text: source.text.clone(),
            },
        )
        .unwrap_err();
        assert!(history_error.contains("迁移历史") || history_error.contains("编辑失败"));
        assert_eq!(
            snapshot(&session, directory.path(), mode).revision,
            stale_rename.revision
        );
    }

    #[test]
    fn deleting_a_migration_target_keeps_scheduled_source_as_history() {
        use crate::commands::journal::delete_entry_with;
        use crate::commands::planning::{migrate_entry_with, move_entry_with};
        use desktodo_contracts::{EntryDestination, MigrateEntryRequest, MoveEntryRequest};
        let (directory, session, _, mode) = setup(Some("journal/v1-full.json"), false);
        let initial = snapshot(&session, directory.path(), mode);
        let source = initial
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == "77777777-7777-4777-8777-777777777777")
            .unwrap()
            .clone();
        // Move the future task back to daily and migrate it into the future so
        // the source is Scheduled with a live migration target link.
        let moved = move_entry_with(
            &session,
            directory.path(),
            mode,
            MoveEntryRequest {
                expected_revision: initial.revision,
                entry_id: source.id.to_string(),
                destination: EntryDestination::Daily {
                    date: "2026-12-23".into(),
                },
            },
        )
        .unwrap();
        let migrated = migrate_entry_with(
            &session,
            directory.path(),
            mode,
            MigrateEntryRequest {
                expected_revision: moved.revision,
                entry_id: source.id.to_string(),
                destination: EntryDestination::Future {
                    month: desktodo_core::JournalMonth::new(2027, 1),
                },
            },
        )
        .unwrap();
        let scheduled = migrated
            .entries
            .iter()
            .find(|entry| entry.id == source.id)
            .unwrap()
            .clone();
        assert_eq!(scheduled.state, JournalEntryState::Scheduled);
        let target_id = scheduled.migrated_to_id.expect("target link");
        let deleted = delete_entry_with(
            &session,
            directory.path(),
            mode,
            DeleteEntryRequest {
                expected_revision: migrated.revision,
                entry_id: target_id.to_string(),
            },
        )
        .unwrap();
        let detached = deleted
            .entries
            .iter()
            .find(|entry| entry.id == source.id)
            .unwrap();
        assert_eq!(detached.migrated_to_id, None);
        assert_eq!(detached.state, JournalEntryState::Migrated);
        assert!(!detached.is_open_task());
        // Reopening/moving/converting the detached source is rejected.
        assert!(move_entry_with(
            &session,
            directory.path(),
            mode,
            MoveEntryRequest {
                expected_revision: deleted.revision,
                entry_id: source.id.to_string(),
                destination: EntryDestination::Daily {
                    date: "2026-12-23".into(),
                },
            },
        )
        .unwrap_err()
        .contains("移动"));
    }

    #[test]
    fn index_aggregates_all_sources_and_readonly_rejects_mutations() {
        let (_directory, session, _, _mode) = setup(Some("journal/v1-full.json"), false);
        let all = get_index_with(&session, "").unwrap();
        assert_eq!(all.items.len(), 9);
        assert!(all.items.iter().any(|item| matches!(
            item.target,
            desktodo_contracts::IndexTargetView::Future { .. }
        )));
        assert!(all.items.iter().any(|item| matches!(
            item.target,
            desktodo_contracts::IndexTargetView::Collection { .. }
        )));

        let meeting = get_index_with(&session, "会议").unwrap();
        assert_eq!(meeting.items.len(), 2);
        assert!(meeting.items.iter().any(|item| matches!(
            &item.target,
            desktodo_contracts::IndexTargetView::Daily { date } if date.date == "2026-12-22"
        )));
        assert!(meeting.items.iter().any(|item| matches!(
            &item.target,
            desktodo_contracts::IndexTargetView::Monthly { month }
                if *month == desktodo_core::JournalMonth::new(2026, 12)
        )));
        assert!(meeting
            .items
            .iter()
            .all(|item| !item.timestamp.is_empty() && item.entry_id.is_some()));

        let collection = get_index_with(&session, "读论文").unwrap();
        assert_eq!(collection.items.len(), 1);
        assert_eq!(
            collection.items[0].target,
            desktodo_contracts::IndexTargetView::Collection {
                collection_id: "11111111-1111-4111-8111-111111111111".into()
            }
        );
        let reflection = get_index_with(&session, "推进顺利").unwrap();
        assert_eq!(reflection.items.len(), 1);
        assert!(reflection.items[0].is_reflection);
        assert!(reflection.items[0].entry_id.is_none());
        let monthly_reflection = get_index_with(&session, "验证").unwrap();
        assert_eq!(monthly_reflection.items.len(), 1);
        assert!(monthly_reflection.items[0].is_reflection);
        assert!(get_index_with(&session, "完全不存在")
            .unwrap()
            .items
            .is_empty());

        let (ro_dir, ro_session, ro_path, ro_mode) = setup(Some("journal/v1-full.json"), true);
        let ro_before = snapshot(&ro_session, ro_dir.path(), ro_mode);
        assert!(ro_before.read_only);
        assert!(!ro_before.writable);
        assert_eq!(get_index_with(&ro_session, "会议").unwrap().items.len(), 2);
        assert!(create_collection_with(
            &ro_session,
            ro_dir.path(),
            ro_mode,
            CreateCollectionRequest {
                expected_revision: ro_before.revision,
                name: "只读".into(),
                color_hex: None,
            },
        )
        .unwrap_err()
        .contains("只读"));
        assert!(update_entry_collections_with(
            &ro_session,
            ro_dir.path(),
            ro_mode,
            UpdateEntryCollectionsRequest {
                expected_revision: ro_before.revision,
                entry_id: "33333333-3333-4333-8333-333333333333".into(),
                collection_ids: vec![],
                base_revision: ro_before.revision,
                original_collection_ids: vec![],
            },
        )
        .unwrap_err()
        .contains("只读"));
        assert!(delete_collection_with(
            &ro_session,
            ro_dir.path(),
            ro_mode,
            DeleteCollectionRequest {
                expected_revision: ro_before.revision,
                collection_id: "11111111-1111-4111-8111-111111111111".into(),
            },
        )
        .unwrap_err()
        .contains("只读"));
        let ro_after = snapshot(&ro_session, ro_dir.path(), ro_mode);
        assert_eq!(ro_after.revision, ro_before.revision);
        assert_eq!(
            fs::read(&ro_path).unwrap(),
            fs::read(fixtures_dir().join("journal/v1-full.json")).unwrap()
        );
    }

    #[test]
    fn collection_edits_allow_targets_and_scheduled_tasks_but_block_migration_history() {
        let (directory, session, _, mode) = setup(Some("journal/v1-full.json"), false);
        let initial = snapshot(&session, directory.path(), mode);
        let collection_id = "11111111-1111-4111-8111-111111111111";
        let history_id = "55555555-5555-4555-8555-555555555555";
        let target_id = "66666666-6666-4666-8666-666666666666";
        let scheduled_id = "77777777-7777-4777-8777-777777777777";

        // A migration target carrying migratedFromId is an effective task.
        let target_updated = update_entry_collections_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryCollectionsRequest {
                expected_revision: initial.revision,
                entry_id: target_id.into(),
                collection_ids: vec![collection_id.into()],
                base_revision: initial.revision,
                original_collection_ids: vec![],
            },
        )
        .unwrap();
        let target = target_updated
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == target_id)
            .unwrap();
        assert_eq!(target.collection_ids.len(), 1);
        assert_eq!(
            target.migrated_from_id.map(|id| id.to_string()),
            Some(history_id.to_string())
        );
        assert_eq!(target.state, JournalEntryState::Open);

        // Migration history sources cannot add or edit collection references.
        let history_error = update_entry_collections_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryCollectionsRequest {
                expected_revision: target_updated.revision,
                entry_id: history_id.into(),
                collection_ids: vec![collection_id.into()],
                base_revision: target_updated.revision,
                original_collection_ids: vec![],
            },
        )
        .unwrap_err();
        assert!(history_error.contains("迁移历史"), "{history_error}");

        // A Scheduled task without migration links (ordinary future-log task)
        // can still edit collection references.
        let scheduled_updated = update_entry_collections_with(
            &session,
            directory.path(),
            mode,
            UpdateEntryCollectionsRequest {
                expected_revision: target_updated.revision,
                entry_id: scheduled_id.into(),
                collection_ids: vec![],
                base_revision: target_updated.revision,
                original_collection_ids: vec![collection_id.into()],
            },
        )
        .unwrap();
        let scheduled = scheduled_updated
            .entries
            .iter()
            .find(|entry| entry.id.to_string() == scheduled_id)
            .unwrap();
        assert_eq!(scheduled.state, JournalEntryState::Scheduled);
        assert!(scheduled.collection_ids.is_empty());
        assert_eq!(scheduled.migrated_to_id, None);
    }
}
