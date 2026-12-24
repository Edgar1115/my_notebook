use crate::model::*;
use crate::service::JournalData;
use crate::validation::{normalize_color_hex, normalize_line, normalize_multiline};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Deserializer, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet, HashSet};
use thiserror::Error;
use uuid::Uuid;

const TODOS_FILE: &str = "todos.json";
const WEEKLY_FILE: &str = "weekly-plans.json";
const WEEKLY_REVIEW_MERGE_MARKER: &str = "【旧版周复盘·迁移合并】";
const WEEKLY_GOAL_MERGE_MARKER: &str = "【旧版周目标·迁移合并】";

const FALLBACK_COLORS: &[&str] = &[
    "#1F44E6", "#6D4AE6", "#0F8B8D", "#B4690E", "#C2553F", "#2F8F5B", "#6B7280", "#B23A6B",
    "#3A7D44", "#8A5A2B",
];

#[derive(Clone, Debug, Error, Eq, PartialEq)]
pub enum LegacyError {
    #[error("{file} 版本不受支持（v{version}）")]
    UnsupportedVersion { file: &'static str, version: i64 },
    #[error("格式错误")]
    InvalidFormat,
}

impl LegacyError {
    pub fn reason(&self) -> String {
        self.to_string()
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct LegacyTodosResult {
    pub imported_todos: usize,
    pub issues: Vec<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct LegacyWeeklyResult {
    pub imported_occurrences: usize,
    pub imported_templates: usize,
    pub imported_reviews: usize,
    pub issues: Vec<String>,
}

fn raw_json(value: &Value) -> Option<String> {
    serde_json::to_string(value).ok()
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyTodoItem {
    id: Uuid,
    title: String,
    is_done: bool,
    #[serde(with = "timestamp_serde")]
    created_at: DateTime<Utc>,
    #[serde(default, rename = "completedAt", with = "optional_timestamp_serde")]
    completed_at: Option<DateTime<Utc>>,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct LegacyTodosEnvelope {
    #[allow(dead_code)]
    version: i64,
    items: Vec<LegacyTodoItem>,
}

fn parse_version(root: &Value, file: &'static str) -> Result<i64, LegacyError> {
    let value = root.get("version").ok_or(LegacyError::InvalidFormat)?;
    let version = value.as_i64().ok_or(LegacyError::InvalidFormat)?;
    if version != 1 {
        return Err(LegacyError::UnsupportedVersion { file, version });
    }
    Ok(version)
}

pub fn decode_legacy_todos(
    data: &[u8],
    journal: &mut JournalData,
    now: DateTime<Utc>,
    offset_minutes: i32,
) -> Result<LegacyTodosResult, LegacyError> {
    decode_legacy_todos_in_zone(data, journal, now, &LocalTimeZone::fixed(offset_minutes))
}

pub fn decode_legacy_todos_in_zone(
    data: &[u8],
    journal: &mut JournalData,
    _now: DateTime<Utc>,
    zone: &LocalTimeZone,
) -> Result<LegacyTodosResult, LegacyError> {
    let root: Value = serde_json::from_slice(data).map_err(|_| LegacyError::InvalidFormat)?;
    let _ = parse_version(&root, TODOS_FILE)?;
    let typed: LegacyTodosEnvelope =
        serde_json::from_value(root.clone()).map_err(|_| LegacyError::InvalidFormat)?;
    let raw_items = root
        .get("items")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();

    let mut used_entry_ids: HashSet<Uuid> = journal.entries.iter().map(|entry| entry.id).collect();
    let mut issues: Vec<String> = Vec::new();
    let mut imported_todos = 0usize;

    for (index, item) in typed.items.iter().enumerate() {
        let title = normalize_line(&item.title);
        if title.is_empty() {
            issues.push("待办中有空白标题记录，原文件与备份已保留".to_string());
            continue;
        }
        let created = zone.local_date(&item.created_at);
        let raw = raw_items
            .get(index)
            .and_then(raw_json)
            .unwrap_or_else(|| serde_json::to_string(item).unwrap_or_default());
        let mut summary = format!("旧版待办 · 创建于 {}", created.iso());
        if item.is_done {
            if let Some(completed_at) = item.completed_at {
                let completed = zone.local_date(&completed_at);
                summary.push_str(&format!(" · 完成于 {}", completed.iso()));
            } else {
                summary.push_str(" · 已完成");
            }
        }
        let entry_id = if used_entry_ids.insert(item.id) {
            item.id
        } else {
            let mut fresh = Uuid::new_v4();
            while !used_entry_ids.insert(fresh) {
                fresh = Uuid::new_v4();
            }
            fresh
        };
        journal.entries.push(JournalEntry::new(
            entry_id,
            JournalEntryKind::Task,
            if item.is_done {
                JournalEntryState::Completed
            } else {
                JournalEntryState::Open
            },
            title,
            JournalEntryLocation::Daily { date: created },
            Vec::new(),
            None,
            item.created_at,
            Some(item.completed_at.unwrap_or(item.created_at)),
            None,
            None,
            Some(JournalLegacyDetail::new("旧版待办", summary, Some(raw))),
        ));
        imported_todos += 1;
    }

    Ok(LegacyTodosResult {
        imported_todos,
        issues,
    })
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyCategory {
    id: Uuid,
    name: String,
    color_hex: String,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyTemplate {
    id: Uuid,
    title: String,
    category_id: Uuid,
    weekdays: Vec<u32>,
    #[serde(default)]
    start_minute: Option<i64>,
    #[serde(default)]
    time_label: Option<String>,
    duration_minutes: i64,
    #[serde(with = "timestamp_serde")]
    created_at: DateTime<Utc>,
    #[serde(with = "timestamp_serde")]
    updated_at: DateTime<Utc>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyReview {
    review: String,
    next_week_goals: String,
    #[serde(with = "timestamp_serde")]
    updated_at: DateTime<Utc>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
enum LegacyExceptionKind {
    Modified,
    Deleted,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyException {
    template_id: Uuid,
    date: LocalDate,
    kind: LegacyExceptionKind,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyExecution {
    #[serde(default)]
    planned_start_minute: Option<i64>,
    planned_duration_minutes: i64,
    #[serde(with = "timestamp_serde")]
    actual_started_at: DateTime<Utc>,
    #[serde(with = "timestamp_serde")]
    actual_completed_at: DateTime<Utc>,
    #[serde(default)]
    paused_seconds: f64,
    effective_seconds: f64,
}

#[derive(Clone, Debug, Deserialize, Serialize, Eq, PartialEq)]
#[serde(rename_all = "camelCase")]
struct LegacyActualMinutesMigration {
    #[serde(default)]
    original_actual_minutes: Option<i64>,
    included_execution_count: i64,
}

fn deserialize_double_option<'de, D, T>(deserializer: D) -> Result<Option<Option<T>>, D::Error>
where
    D: Deserializer<'de>,
    T: Deserialize<'de>,
{
    Deserialize::deserialize(deserializer).map(Some)
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyOccurrence {
    id: Uuid,
    date: LocalDate,
    title: String,
    category_id: Uuid,
    #[serde(default)]
    start_minute: Option<i64>,
    #[serde(default)]
    time_label: Option<String>,
    duration_minutes: i64,
    #[serde(default)]
    template_id: Option<Uuid>,
    is_done: bool,
    #[serde(default, with = "optional_timestamp_serde")]
    completed_at: Option<DateTime<Utc>>,
    #[serde(default)]
    actual_minutes: Option<i64>,
    #[serde(
        default,
        deserialize_with = "deserialize_double_option",
        skip_serializing
    )]
    manual_actual_minutes: Option<Option<i64>>,
    #[serde(default)]
    actual_minutes_migration: Option<LegacyActualMinutesMigration>,
    #[serde(default)]
    timer: Option<Value>,
    #[serde(default)]
    executions: Option<Vec<LegacyExecution>>,
    #[serde(default)]
    execution: Option<LegacyExecution>,
    #[serde(with = "timestamp_serde")]
    created_at: DateTime<Utc>,
}

impl LegacyOccurrence {
    fn merged_executions(&self) -> Vec<LegacyExecution> {
        let mut merged = self.executions.clone().unwrap_or_default();
        if let Some(legacy) = &self.execution {
            let duplicate = merged
                .iter()
                .any(|existing| execution_same(existing, legacy));
            if !duplicate {
                merged.push(legacy.clone());
            }
        }
        merged
    }

    fn manual_and_migration(
        &self,
        merged: &[LegacyExecution],
    ) -> (Option<i64>, Option<LegacyActualMinutesMigration>) {
        if let Some(manual) = self.manual_actual_minutes {
            return (manual, self.actual_minutes_migration.clone());
        }
        if let Some(stored) = &self.actual_minutes_migration {
            return (None, Some(stored.clone()));
        }
        if !merged.is_empty() {
            let raw_seconds: f64 = merged
                .iter()
                .map(|execution| execution.effective_seconds.max(0.0))
                .sum();
            let rounded_timer_minutes = (raw_seconds.max(0.0) / 60.0).round() as i64;
            if let Some(legacy_total) = self.actual_minutes {
                if legacy_total >= rounded_timer_minutes {
                    return (Some(legacy_total - rounded_timer_minutes), None);
                }
            }
            return (
                None,
                Some(LegacyActualMinutesMigration {
                    original_actual_minutes: self.actual_minutes,
                    included_execution_count: merged.len() as i64,
                }),
            );
        }
        (self.actual_minutes, None)
    }
}

fn execution_same(lhs: &LegacyExecution, rhs: &LegacyExecution) -> bool {
    lhs.planned_start_minute == rhs.planned_start_minute
        && lhs.planned_duration_minutes == rhs.planned_duration_minutes
        && lhs.actual_started_at == rhs.actual_started_at
        && lhs.actual_completed_at == rhs.actual_completed_at
        && lhs.paused_seconds.to_bits() == rhs.paused_seconds.to_bits()
        && lhs.effective_seconds.to_bits() == rhs.effective_seconds.to_bits()
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyWeek {
    week_start: LocalDate,
    #[serde(with = "timestamp_serde")]
    generated_at: DateTime<Utc>,
    #[serde(default)]
    occurrences: Vec<LegacyOccurrence>,
    #[serde(default)]
    review: Option<LegacyReview>,
    #[serde(default)]
    exceptions: Vec<LegacyException>,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct LegacyWeeklyEnvelope {
    #[allow(dead_code)]
    version: i64,
    categories: Vec<LegacyCategory>,
    templates: Vec<LegacyTemplate>,
    weeks: Vec<LegacyWeek>,
}

struct UniqueIds {
    entry_ids: HashSet<Uuid>,
    collection_ids: HashSet<Uuid>,
    collection_names: HashSet<String>,
}

impl UniqueIds {
    fn from_journal(journal: &JournalData) -> Self {
        Self {
            entry_ids: journal.entries.iter().map(|entry| entry.id).collect(),
            collection_ids: journal
                .collections
                .iter()
                .map(|collection| collection.id)
                .collect(),
            collection_names: journal
                .collections
                .iter()
                .map(|collection| normalize_line(&collection.name).to_lowercase())
                .collect(),
        }
    }

    fn entry_id(&mut self, preferred: Uuid) -> Uuid {
        if self.entry_ids.insert(preferred) {
            preferred
        } else {
            let mut fresh = Uuid::new_v4();
            while !self.entry_ids.insert(fresh) {
                fresh = Uuid::new_v4();
            }
            fresh
        }
    }

    fn collection_id(&mut self, preferred: Uuid) -> Uuid {
        if self.collection_ids.insert(preferred) {
            preferred
        } else {
            let mut fresh = Uuid::new_v4();
            while !self.collection_ids.insert(fresh) {
                fresh = Uuid::new_v4();
            }
            fresh
        }
    }

    fn collection_name(&mut self, raw: &str) -> String {
        let base = normalize_line(raw);
        let fallback = if base.is_empty() {
            "未命名合集".to_string()
        } else {
            base
        };
        let mut candidate = fallback.clone();
        let mut suffix = 2;
        while self.collection_names.contains(&candidate.to_lowercase()) {
            candidate = format!("{fallback} ({suffix})");
            suffix += 1;
        }
        self.collection_names.insert(candidate.to_lowercase());
        candidate
    }
}

fn plan_time_format(minute: i64) -> String {
    let clamped = minute.max(0);
    format!("{:02}:{:02}", clamped / 60, clamped % 60)
}

fn weekday_summary(weekdays: &[u32]) -> String {
    let sorted: BTreeSet<u32> = weekdays
        .iter()
        .copied()
        .filter(|day| (1..=7).contains(day))
        .collect();
    if sorted.is_empty() {
        return "未选择".to_string();
    }
    if sorted.len() == 7 {
        return "每天".to_string();
    }
    let weekdays_vec: Vec<u32> = sorted.into_iter().collect();
    if weekdays_vec == vec![1, 2, 3, 4, 5] {
        return "工作日".to_string();
    }
    let names = ["一", "二", "三", "四", "五", "六", "日"];
    let first = names[(weekdays_vec[0] - 1) as usize];
    let rest: Vec<&str> = weekdays_vec[1..]
        .iter()
        .map(|day| names[(day - 1) as usize])
        .collect();
    if rest.is_empty() {
        format!("周{first}")
    } else {
        format!("周{first}、{}", rest.join("、"))
    }
}

pub fn decode_legacy_weekly(
    data: &[u8],
    journal: &mut JournalData,
    now: DateTime<Utc>,
    offset_minutes: i32,
) -> Result<LegacyWeeklyResult, LegacyError> {
    decode_legacy_weekly_in_zone(data, journal, now, &LocalTimeZone::fixed(offset_minutes))
}

pub fn decode_legacy_weekly_in_zone(
    data: &[u8],
    journal: &mut JournalData,
    now: DateTime<Utc>,
    _zone: &LocalTimeZone,
) -> Result<LegacyWeeklyResult, LegacyError> {
    let root: Value = serde_json::from_slice(data).map_err(|_| LegacyError::InvalidFormat)?;
    let _ = parse_version(&root, WEEKLY_FILE)?;
    let envelope: LegacyWeeklyEnvelope =
        serde_json::from_value(root.clone()).map_err(|_| LegacyError::InvalidFormat)?;
    for week in &envelope.weeks {
        for occurrence in &week.occurrences {
            if let Some(timer) = &occurrence.timer {
                if !timer.is_object() {
                    return Err(LegacyError::InvalidFormat);
                }
            }
        }
    }
    let raw_weeks = root
        .get("weeks")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let raw_templates = root
        .get("templates")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();

    let mut unique = UniqueIds::from_journal(journal);
    let mut issues: Vec<String> = Vec::new();
    let mut imported_occurrences = 0usize;
    let mut imported_templates = 0usize;
    let mut imported_reviews = 0usize;

    let mut category_collection_ids: BTreeMap<Uuid, Uuid> = BTreeMap::new();
    let mut category_names: BTreeMap<Uuid, String> = BTreeMap::new();
    for (index, category) in envelope.categories.iter().enumerate() {
        let base_name = normalize_line(&category.name);
        let name = unique.collection_name(if base_name.is_empty() {
            "未命名分类"
        } else {
            &base_name
        });
        let fallback = FALLBACK_COLORS[index % FALLBACK_COLORS.len()];
        let color =
            normalize_color_hex(Some(&category.color_hex)).unwrap_or_else(|| fallback.to_string());
        let collection = JournalCollection::new(
            unique.collection_id(category.id),
            name.clone(),
            Some(color),
            false,
            now,
            Some(now),
        );
        category_collection_ids.insert(category.id, collection.id);
        category_names.insert(category.id, name);
        journal.collections.push(collection);
    }

    let mut reviewed_weeks_by_month: BTreeMap<JournalMonth, Vec<LegacyWeek>> = BTreeMap::new();
    let mut raw_week_by_start: BTreeMap<LocalDate, Value> = BTreeMap::new();
    let mut archive_collection: Option<JournalCollection> = None;

    for (week_index, week) in envelope.weeks.iter().enumerate() {
        let raw_week = raw_weeks.get(week_index);
        let raw_week_json = raw_week
            .and_then(raw_json)
            .unwrap_or_else(|| serde_json::to_string(week).unwrap_or_default());
        if let Some(raw_week) = raw_week {
            raw_week_by_start.insert(week.week_start, raw_week.clone());
        }
        if week.review.is_some() {
            let month = JournalMonth::from_date(week.week_start);
            reviewed_weeks_by_month
                .entry(month)
                .or_default()
                .push(week.clone());
        } else if !week.exceptions.is_empty() {
            if archive_collection.is_none() {
                let name = unique.collection_name("旧版周计划归档");
                let collection = JournalCollection::new(
                    Uuid::new_v4(),
                    name,
                    Some("#6B7280".to_string()),
                    false,
                    now,
                    Some(now),
                );
                journal.collections.push(collection.clone());
                archive_collection = Some(collection);
            }
            if let Some(collection) = &archive_collection {
                let entry_id = unique.entry_id(Uuid::new_v4());
                journal.entries.push(JournalEntry::new(
                    entry_id,
                    JournalEntryKind::Note,
                    JournalEntryState::Open,
                    format!("周计划归档 · {} 起", week.week_start.iso()),
                    JournalEntryLocation::Collection {
                        collection_id: collection.id,
                    },
                    Vec::new(),
                    None,
                    week.generated_at,
                    Some(week.generated_at),
                    None,
                    None,
                    Some(JournalLegacyDetail::new(
                        "旧版周计划",
                        format!(
                            "该周含 {} 条例外记录，原始周计划完整保留",
                            week.exceptions.len()
                        ),
                        Some(raw_week_json.clone()),
                    )),
                ));
            }
        }

        let raw_occurrences = raw_week
            .and_then(|value| value.get("occurrences"))
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        for (occurrence_index, occurrence) in week.occurrences.iter().enumerate() {
            let raw_occurrence_json = raw_occurrences
                .get(occurrence_index)
                .and_then(raw_json)
                .unwrap_or_else(|| serde_json::to_string(occurrence).unwrap_or_default());
            let title = normalize_line(&occurrence.title);
            if title.is_empty() {
                issues.push("旧版周计划中存在空白任务标题，原始记录已在备份中保留".to_string());
                continue;
            }
            let category_name = category_names
                .get(&occurrence.category_id)
                .cloned()
                .unwrap_or_else(|| "其他".to_string());
            let mut summary_parts =
                vec!["旧版周计划".to_string(), format!("分类：{category_name}")];
            if let Some(start) = occurrence.start_minute {
                summary_parts.push(format!(
                    "计划 {} · {} 分钟",
                    plan_time_format(start),
                    occurrence.duration_minutes
                ));
            } else if let Some(label) = occurrence
                .time_label
                .as_deref()
                .filter(|label| !label.is_empty())
            {
                summary_parts.push(format!(
                    "计划 {label} · {} 分钟",
                    occurrence.duration_minutes
                ));
            } else {
                summary_parts.push(format!("计划随时 · {} 分钟", occurrence.duration_minutes));
            }
            let merged_executions = occurrence.merged_executions();
            let (manual_actual_minutes, migration) =
                occurrence.manual_and_migration(&merged_executions);
            if let Some(manual) = manual_actual_minutes {
                summary_parts.push(format!("手动实际 {manual} 分钟"));
            }
            if let Some(actual) = occurrence.actual_minutes {
                summary_parts.push(format!("旧版实际 {actual} 分钟"));
            }
            if migration.is_some() {
                summary_parts.push("含旧版实际时长迁移记录".to_string());
            }
            if !merged_executions.is_empty() {
                summary_parts.push(format!("计时执行记录 {} 条", merged_executions.len()));
            }
            if occurrence.timer.is_some() {
                summary_parts.push("保留旧计时快照（不继续运行）".to_string());
            }
            let collection_ids = category_collection_ids
                .get(&occurrence.category_id)
                .copied()
                .into_iter()
                .collect();
            let entry_id = unique.entry_id(occurrence.id);
            journal.entries.push(JournalEntry::new(
                entry_id,
                JournalEntryKind::Task,
                if occurrence.is_done {
                    JournalEntryState::Completed
                } else {
                    JournalEntryState::Open
                },
                title,
                JournalEntryLocation::Daily {
                    date: occurrence.date,
                },
                collection_ids,
                None,
                occurrence.created_at,
                Some(occurrence.completed_at.unwrap_or(occurrence.created_at)),
                None,
                None,
                Some(JournalLegacyDetail::new(
                    "旧版周计划",
                    summary_parts.join(" · "),
                    Some(raw_occurrence_json),
                )),
            ));
            imported_occurrences += 1;
        }
    }

    if !envelope.templates.is_empty() {
        let name = unique.collection_name("旧版周期模板");
        let template_collection = JournalCollection::new(
            Uuid::new_v4(),
            name,
            Some("#1F44E6".to_string()),
            false,
            now,
            Some(now),
        );
        journal.collections.push(template_collection.clone());
        for (template_index, template) in envelope.templates.iter().enumerate() {
            let raw_template_json = raw_templates
                .get(template_index)
                .and_then(raw_json)
                .unwrap_or_else(|| serde_json::to_string(template).unwrap_or_default());
            let title = normalize_line(&template.title);
            if title.is_empty() {
                issues.push("旧版周期模板中存在空白任务标题，原始记录已在备份中保留".to_string());
                continue;
            }
            let mut summary_parts = vec![
                "旧版周期任务".to_string(),
                format!(
                    "分类：{}",
                    category_names
                        .get(&template.category_id)
                        .map(String::as_str)
                        .unwrap_or("其他")
                ),
                weekday_summary(&template.weekdays),
            ];
            if let Some(start) = template.start_minute {
                summary_parts.push(format!("开始 {}", plan_time_format(start)));
            } else if let Some(label) = template
                .time_label
                .as_deref()
                .filter(|label| !label.is_empty())
            {
                summary_parts.push(format!("时间 {label}"));
            }
            summary_parts.push(format!("预计 {} 分钟", template.duration_minutes));
            let collection_ids = category_collection_ids
                .get(&template.category_id)
                .copied()
                .into_iter()
                .collect();
            let entry_id = unique.entry_id(template.id);
            journal.entries.push(JournalEntry::new(
                entry_id,
                JournalEntryKind::Note,
                JournalEntryState::Open,
                title,
                JournalEntryLocation::Collection {
                    collection_id: template_collection.id,
                },
                collection_ids,
                None,
                template.created_at,
                Some(template.updated_at),
                None,
                None,
                Some(JournalLegacyDetail::new(
                    "旧版周期模板",
                    summary_parts.join(" · "),
                    Some(raw_template_json),
                )),
            ));
            imported_templates += 1;
        }
    }

    for (month, mut weeks) in reviewed_weeks_by_month {
        weeks.sort_by_key(|week| week.week_start);
        let reviews: Vec<(LocalDate, LegacyReview)> = weeks
            .iter()
            .filter_map(|week| week.review.clone().map(|review| (week.week_start, review)))
            .collect();
        if reviews.is_empty() {
            continue;
        }
        let review_text = reviews
            .iter()
            .map(|(week_start, review)| {
                let text = normalize_multiline(&review.review);
                format!(
                    "{} 周复盘：\n{}",
                    week_start.iso(),
                    if text.is_empty() {
                        "（未填写）"
                    } else {
                        &text
                    }
                )
            })
            .collect::<Vec<_>>()
            .join("\n\n");
        let goals_text = reviews
            .iter()
            .map(|(week_start, review)| {
                let text = normalize_multiline(&review.next_week_goals);
                format!(
                    "{} 下周目标：\n{}",
                    week_start.iso(),
                    if text.is_empty() {
                        "（未填写）"
                    } else {
                        &text
                    }
                )
            })
            .collect::<Vec<_>>()
            .join("\n\n");
        let latest = reviews
            .iter()
            .map(|(_, review)| review.updated_at)
            .max()
            .unwrap_or(now);
        let raw_weeks_for_month: Vec<Value> = weeks
            .iter()
            .filter_map(|week| raw_week_by_start.get(&week.week_start).cloned())
            .collect();
        let raw_bundle = if raw_weeks_for_month.len() == weeks.len() {
            raw_json(&json!({
                "month": { "year": month.year, "month": month.month },
                "weeks": raw_weeks_for_month
            }))
        } else {
            raw_json(&json!({
                "month": { "year": month.year, "month": month.month },
                "weeks": weeks
            }))
        };
        let legacy_detail = JournalLegacyDetail::new(
            "旧版周复盘",
            format!(
                "由旧版周计划中 {} 次周复盘合并，原始数据完整保留",
                reviews.len()
            ),
            raw_bundle,
        );
        if let Some(existing_index) = journal
            .monthly_reflections
            .iter()
            .position(|reflection| reflection.month == month)
        {
            let existing = journal.monthly_reflections[existing_index].clone();
            let already_merged = existing.legacy_detail.as_ref().is_some_and(|detail| {
                detail.source == legacy_detail.source && detail.raw_json == legacy_detail.raw_json
            });
            if !already_merged {
                let mut merged = existing.clone();
                if existing.review.is_empty() {
                    merged.review = review_text.clone();
                } else if !existing.review.contains(WEEKLY_REVIEW_MERGE_MARKER) {
                    merged.review = format!(
                        "{}\n\n{}\n{}",
                        existing.review, WEEKLY_REVIEW_MERGE_MARKER, review_text
                    );
                } else if !existing.review.contains(&review_text) {
                    merged.review = format!("{}\n\n{}", existing.review, review_text);
                }
                if existing.next_focus.is_empty() {
                    merged.next_focus = goals_text.clone();
                } else if !existing.next_focus.contains(WEEKLY_GOAL_MERGE_MARKER) {
                    merged.next_focus = format!(
                        "{}\n\n{}\n{}",
                        existing.next_focus, WEEKLY_GOAL_MERGE_MARKER, goals_text
                    );
                } else if !existing.next_focus.contains(&goals_text) {
                    merged.next_focus = format!("{}\n\n{}", existing.next_focus, goals_text);
                }
                let has_user_content =
                    !existing.review.is_empty() || !existing.next_focus.is_empty();
                merged.legacy_detail = Some(JournalLegacyDetail::new(
                    legacy_detail.source.clone(),
                    if has_user_content {
                        format!(
                            "已保留用户当前月度反思，与旧版周计划中 {} 次周复盘合并，原始数据完整保留",
                            reviews.len()
                        )
                    } else {
                        legacy_detail.summary.clone()
                    },
                    legacy_detail.raw_json.clone(),
                ));
                merged.updated_at = existing.updated_at.max(latest);
                journal.monthly_reflections[existing_index] = merged;
            }
        } else {
            journal
                .monthly_reflections
                .push(JournalMonthlyReflection::new(
                    month,
                    review_text,
                    goals_text,
                    latest,
                    Some(legacy_detail),
                ));
        }
        imported_reviews += reviews.len();
    }

    Ok(LegacyWeeklyResult {
        imported_occurrences,
        imported_templates,
        imported_reviews,
        issues,
    })
}
