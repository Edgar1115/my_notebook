use crate::{JournalLoadState, JournalStore};
use chrono::{DateTime, Utc};
use desktodo_core::{
    decode_legacy_todos_in_zone, decode_legacy_weekly_in_zone, JournalMigrationPendingSource,
    JournalMigrationSource, JournalMigrationState,
};
use std::collections::{BTreeMap, HashSet};
use std::fs;
use std::path::Path;
use uuid::Uuid;

pub const TODOS_FILE_NAME: &str = "todos.json";
pub const WEEKLY_PLANS_FILE_NAME: &str = "weekly-plans.json";
const SOURCE_FILE_NAMES: [&str; 2] = [TODOS_FILE_NAME, WEEKLY_PLANS_FILE_NAME];

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct JournalMigrationReport {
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

pub fn has_legacy_files(data_directory: &Path) -> bool {
    SOURCE_FILE_NAMES
        .iter()
        .any(|name| data_directory.join(name).exists())
}

fn backup_existing_file(url: &Path, stamp: i64) -> std::io::Result<String> {
    let directory = url.parent().unwrap_or_else(|| Path::new("."));
    let base = url
        .file_stem()
        .and_then(|value| value.to_str())
        .unwrap_or("legacy");
    let ext = url
        .extension()
        .and_then(|value| value.to_str())
        .unwrap_or("json");
    let mut candidate = directory.join(format!("{base}.backup-{stamp}.{ext}"));
    if candidate.exists() {
        let suffix: String = Uuid::new_v4().to_string().chars().take(6).collect();
        candidate = directory.join(format!("{base}.backup-{stamp}-{suffix}.{ext}"));
    }
    fs::copy(url, &candidate)?;
    Ok(candidate
        .file_name()
        .and_then(|value| value.to_str())
        .unwrap_or_default()
        .to_string())
}

fn ordered_sources(
    source_names: &[&str],
    sources: &[JournalMigrationSource],
) -> Vec<JournalMigrationSource> {
    source_names
        .iter()
        .filter_map(|name| {
            sources
                .iter()
                .rev()
                .find(|source| source.file_name == *name)
                .cloned()
        })
        .collect()
}

fn record_success(
    file_name: &str,
    imported_count: i64,
    backup_by_file: &BTreeMap<String, String>,
    sources: &mut Vec<JournalMigrationSource>,
    pending_by_file: &mut BTreeMap<String, JournalMigrationPendingSource>,
    issues: &mut Vec<String>,
) {
    let backup_file_name = backup_by_file
        .get(file_name)
        .cloned()
        .or_else(|| {
            sources
                .iter()
                .rev()
                .find(|source| source.file_name == file_name)
                .map(|source| source.backup_file_name.clone())
        })
        .unwrap_or_default();
    sources.retain(|source| source.file_name != file_name);
    sources.push(JournalMigrationSource {
        file_name: file_name.to_string(),
        backup_file_name,
        item_count: imported_count,
    });
    pending_by_file.remove(file_name);
    issues.retain(|issue| !issue.starts_with(&format!("{file_name} 迁移失败：")));
}

fn record_failure(
    file_name: &str,
    reason: &str,
    timestamp: DateTime<Utc>,
    issues: &mut Vec<String>,
    pending_by_file: &mut BTreeMap<String, JournalMigrationPendingSource>,
) {
    issues.retain(|issue| !issue.starts_with(&format!("{file_name} 迁移失败：")));
    issues.push(format!(
        "{file_name} 迁移失败：{reason}；原文件与备份未改动，将在下次启动重试"
    ));
    pending_by_file.insert(
        file_name.to_string(),
        JournalMigrationPendingSource {
            file_name: file_name.to_string(),
            last_error: reason.to_string(),
            last_attempt_at: timestamp,
        },
    );
}

/// One-time, idempotent import of old `todos.json` and `weekly-plans.json`
/// into `journal.json`. Legacy files are never modified; timestamped backups
/// are made before the new journal is written.
pub fn migrate_if_needed(
    data_directory: &Path,
    store: &mut JournalStore,
) -> JournalMigrationReport {
    let mut report = JournalMigrationReport::default();
    if store.is_read_only() {
        let message = "只读预览模式不会运行迁移、创建备份或修改日志文件".to_string();
        report.error = Some(message.clone());
        report.issues = vec![message];
        return report;
    }
    if *store.load_state() == JournalLoadState::NotLoaded {
        store.load();
    } else if store
        .write_protection()
        .is_some_and(|protection| protection.can_retry_migration)
        || *store.load_state() == JournalLoadState::Missing
        || store.is_empty_journal()
        || store.migration_state().is_some()
    {
        // Never trust stale in-memory state on retry: if journal.json now
        // exists (including user-restored data), reload it first.
        let _ = store.reload_journal_from_disk_if_present();
    }
    if !store.can_run_legacy_migration() {
        return report;
    }
    if !store.ensure_write_ready() {
        let message = store
            .last_save_error()
            .unwrap_or("日志当前不可写入")
            .to_string();
        report.error = Some(message.clone());
        report.issues = vec![message];
        return report;
    }

    let existing_names: HashSet<String> = SOURCE_FILE_NAMES
        .iter()
        .filter(|name| data_directory.join(name).exists())
        .map(|name| name.to_string())
        .collect();
    let previous_state = store.migration_state().cloned();
    let mut candidate_names: Vec<String>;

    match store.load_state().clone() {
        JournalLoadState::Missing => {
            candidate_names = SOURCE_FILE_NAMES
                .iter()
                .filter(|name| existing_names.contains(**name))
                .map(|name| name.to_string())
                .collect();
        }
        JournalLoadState::Loaded => {
            if let Some(state) = &previous_state {
                if let Some(pending) = &state.pending_sources {
                    candidate_names = pending
                        .iter()
                        .map(|source| source.file_name.clone())
                        .collect();
                } else {
                    let completed: HashSet<&str> = state
                        .sources
                        .iter()
                        .map(|source| source.file_name.as_str())
                        .collect();
                    candidate_names = SOURCE_FILE_NAMES
                        .iter()
                        .filter(|name| {
                            existing_names.contains(**name) && !completed.contains(**name)
                        })
                        .map(|name| name.to_string())
                        .collect();
                }
            } else if store.is_empty_journal() {
                candidate_names = SOURCE_FILE_NAMES
                    .iter()
                    .filter(|name| existing_names.contains(**name))
                    .map(|name| name.to_string())
                    .collect();
            } else {
                return report;
            }
        }
        JournalLoadState::UnsupportedVersion(_)
        | JournalLoadState::UnknownField(_)
        | JournalLoadState::UnknownEnumValue(_)
        | JournalLoadState::IncompatibleStructure(_)
        | JournalLoadState::RecoveredFromCorruption { .. }
        | JournalLoadState::NotLoaded => return report,
    }

    let mut seen_names: HashSet<String> = HashSet::new();
    candidate_names.retain(|name| seen_names.insert(name.clone()));
    if candidate_names.is_empty() {
        return report;
    }

    let timestamp = store.now();
    let stamp = timestamp.timestamp();
    let missing_candidate_names: Vec<String> = candidate_names
        .iter()
        .filter(|name| !existing_names.contains(*name))
        .cloned()
        .collect();
    let attempted_names: Vec<String> = candidate_names
        .iter()
        .filter(|name| existing_names.contains(*name))
        .cloned()
        .collect();
    let mut issues: Vec<String> = previous_state
        .as_ref()
        .map(|state| state.issues.clone())
        .unwrap_or_default();
    let mut sources: Vec<JournalMigrationSource> = previous_state
        .as_ref()
        .map(|state| state.sources.clone())
        .unwrap_or_default();
    let mut pending_by_file: BTreeMap<String, JournalMigrationPendingSource> = BTreeMap::new();

    for missing_name in &missing_candidate_names {
        let prefix = format!("{missing_name} 迁移失败：");
        issues.retain(|issue| !issue.starts_with(&prefix));
        issues.push(format!("{missing_name} 已不存在，跳过旧版数据重试"));
    }

    if attempted_names.is_empty() {
        let pending: Vec<JournalMigrationPendingSource> = SOURCE_FILE_NAMES
            .iter()
            .filter_map(|name| pending_by_file.get(*name).cloned())
            .collect();
        let state = JournalMigrationState::new(
            previous_state
                .as_ref()
                .map(|state| state.migrated_at)
                .unwrap_or(timestamp),
            ordered_sources(&SOURCE_FILE_NAMES, &sources),
            issues.clone(),
            if pending.is_empty() {
                None
            } else {
                Some(pending)
            },
        );
        if !store.install_migration(
            store.data().entries.clone(),
            store.data().collections.clone(),
            store.data().daily_reflections.clone(),
            store.data().monthly_reflections.clone(),
            state,
        ) {
            let message = store.last_save_error().unwrap_or("保存失败").to_string();
            let error = format!("无法清除旧版迁移待重试状态：{message}");
            issues.push(error.clone());
            report.error = Some(error);
            report.issues = issues;
            return report;
        }
        report.performed = true;
        report.issues = issues;
        return report;
    }

    let mut backups: Vec<String> = Vec::new();
    let mut backup_by_file: BTreeMap<String, String> = BTreeMap::new();
    for name in &attempted_names {
        let url = data_directory.join(name);
        match backup_existing_file(&url, stamp) {
            Ok(backup) => {
                backups.push(backup.clone());
                backup_by_file.insert(name.clone(), backup);
            }
            Err(error) => {
                let message = format!("旧版数据备份失败，已保留原文件且未开始迁移：{error}");
                report.error = Some(message.clone());
                report.issues = vec![message];
                report.pending_sources = previous_state
                    .as_ref()
                    .and_then(|state| state.pending_sources.as_ref())
                    .map(|pending| {
                        pending
                            .iter()
                            .map(|source| source.file_name.clone())
                            .collect()
                    })
                    .unwrap_or_else(|| attempted_names.clone());
                if store.migration_state().is_none() && store.is_empty_journal() {
                    store.block_writes_for_migration_failure(
                        report.error.as_deref().unwrap_or_default(),
                    );
                }
                return report;
            }
        }
    }

    let mut work_data = store.data().clone();

    if attempted_names.contains(&TODOS_FILE_NAME.to_string()) {
        match fs::read(data_directory.join(TODOS_FILE_NAME)) {
            Ok(bytes) => {
                match decode_legacy_todos_in_zone(
                    &bytes,
                    &mut work_data,
                    timestamp,
                    &store.local_zone,
                ) {
                    Ok(result) => {
                        issues.extend(result.issues);
                        report.imported_todos = result.imported_todos as i64;
                        record_success(
                            TODOS_FILE_NAME,
                            report.imported_todos,
                            &backup_by_file,
                            &mut sources,
                            &mut pending_by_file,
                            &mut issues,
                        );
                    }
                    Err(error) => record_failure(
                        TODOS_FILE_NAME,
                        &error.reason(),
                        timestamp,
                        &mut issues,
                        &mut pending_by_file,
                    ),
                }
            }
            Err(_) => record_failure(
                TODOS_FILE_NAME,
                "格式错误",
                timestamp,
                &mut issues,
                &mut pending_by_file,
            ),
        }
    }

    if attempted_names.contains(&WEEKLY_PLANS_FILE_NAME.to_string()) {
        match fs::read(data_directory.join(WEEKLY_PLANS_FILE_NAME)) {
            Ok(bytes) => {
                match decode_legacy_weekly_in_zone(
                    &bytes,
                    &mut work_data,
                    timestamp,
                    &store.local_zone,
                ) {
                    Ok(result) => {
                        issues.extend(result.issues);
                        report.imported_occurrences = result.imported_occurrences as i64;
                        report.imported_templates = result.imported_templates as i64;
                        report.imported_reviews = result.imported_reviews as i64;
                        let imported_count = report.imported_occurrences
                            + report.imported_templates
                            + report.imported_reviews;
                        record_success(
                            WEEKLY_PLANS_FILE_NAME,
                            imported_count,
                            &backup_by_file,
                            &mut sources,
                            &mut pending_by_file,
                            &mut issues,
                        );
                    }
                    Err(error) => record_failure(
                        WEEKLY_PLANS_FILE_NAME,
                        &error.reason(),
                        timestamp,
                        &mut issues,
                        &mut pending_by_file,
                    ),
                }
            }
            Err(_) => record_failure(
                WEEKLY_PLANS_FILE_NAME,
                "格式错误",
                timestamp,
                &mut issues,
                &mut pending_by_file,
            ),
        }
    }

    let pending: Vec<JournalMigrationPendingSource> = SOURCE_FILE_NAMES
        .iter()
        .filter_map(|name| pending_by_file.get(*name).cloned())
        .collect();
    let state = JournalMigrationState::new(
        previous_state
            .as_ref()
            .map(|state| state.migrated_at)
            .unwrap_or(timestamp),
        ordered_sources(&SOURCE_FILE_NAMES, &sources),
        issues.clone(),
        if pending.is_empty() {
            None
        } else {
            Some(pending.clone())
        },
    );
    let pending_names: Vec<String> = pending
        .iter()
        .map(|source| source.file_name.clone())
        .collect();
    if !store.install_migration(
        work_data.entries,
        work_data.collections,
        work_data.daily_reflections,
        work_data.monthly_reflections,
        state,
    ) {
        let message = store
            .last_save_error()
            .unwrap_or("写入新日志文件失败")
            .to_string();
        let error = format!("无法写入 journal.json：{message}；旧版文件与备份均保留");
        issues.push(error.clone());
        report.error = Some(error);
        report.issues = issues;
        report.pending_sources = pending_names;
        if store.migration_state().is_none() && store.is_empty_journal() {
            store.block_writes_for_migration_failure(report.error.as_deref().unwrap_or_default());
        }
        return report;
    }
    report.performed = true;
    report.backups = backups;
    report.issues = issues;
    report.pending_sources = pending_names;
    report
}
