use desktodo_core::{
    JournalCollection, JournalDailyReflection, JournalData, JournalEntry, JournalEntryKind,
    JournalEntryLocation, JournalMigrationState, JournalMonth, JournalMonthlyReflection, LocalDate,
};
use desktodo_storage_json::{
    DataMode, JournalLoadState, JournalMigrationReport, JournalStore, WriteProtectionKind,
};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::path::Path;

pub const COMMAND_GET_JOURNAL_SNAPSHOT: &str = "get_journal_snapshot";
pub const COMMAND_RELOAD_JOURNAL: &str = "reload_journal";
pub const COMMAND_RETRY_MIGRATION: &str = "retry_migration";
pub const COMMAND_ADD_RAPID_ENTRY: &str = "add_rapid_entry";
pub const COMMAND_TOGGLE_TASK_COMPLETION: &str = "toggle_task_completion";
pub const COMMAND_DELETE_ENTRY: &str = "delete_entry";
pub const COMMAND_SHIFT_LOCAL_DATE: &str = "shift_local_date";
pub const COMMAND_GET_STARTUP_MIGRATION_REPORT: &str = "get_startup_migration_report";
pub const COMMAND_ADD_MONTHLY_ENTRY: &str = "add_monthly_entry";
pub const COMMAND_ADD_FUTURE_ENTRY: &str = "add_future_entry";
pub const COMMAND_CANCEL_ENTRY: &str = "cancel_entry";
pub const COMMAND_REOPEN_ENTRY: &str = "reopen_entry";
pub const COMMAND_MIGRATE_ENTRY: &str = "migrate_entry";
pub const COMMAND_MOVE_ENTRY: &str = "move_entry";
pub const COMMAND_MIGRATE_MONTH_OPEN_TASKS: &str = "migrate_month_open_tasks";
pub const COMMAND_GET_MONTH_CALENDAR: &str = "get_month_calendar";
pub const COMMAND_GET_FUTURE_RANGE: &str = "get_future_range";
pub const COMMAND_GET_TASK_ACTION_OPTIONS: &str = "get_task_action_options";
pub const COMMAND_CREATE_COLLECTION: &str = "create_collection";
pub const COMMAND_UPDATE_COLLECTION: &str = "update_collection";
pub const COMMAND_ARCHIVE_COLLECTION: &str = "archive_collection";
pub const COMMAND_DELETE_COLLECTION: &str = "delete_collection";
pub const COMMAND_ADD_COLLECTION_ENTRY: &str = "add_collection_entry";
pub const COMMAND_UPDATE_ENTRY: &str = "update_entry";
pub const COMMAND_UPDATE_ENTRY_COLLECTIONS: &str = "update_entry_collections";
pub const COMMAND_REMOVE_ENTRY_FROM_COLLECTION: &str = "remove_entry_from_collection";
pub const COMMAND_GET_INDEX: &str = "get_index";
pub const COMMAND_SAVE_DAILY_REFLECTION: &str = "save_daily_reflection";
pub const COMMAND_SAVE_MONTHLY_REFLECTION: &str = "save_monthly_reflection";
pub const COMMAND_SET_TASK_EVENT: &str = "set_task_event";
pub const COMMAND_GET_DESKTOP_SETTINGS: &str = "get_desktop_settings";
pub const COMMAND_UPDATE_APPEARANCE: &str = "update_appearance";
pub const COMMAND_SET_ALWAYS_ON_TOP: &str = "set_always_on_top";
pub const COMMAND_RESET_WINDOW_SIZE: &str = "reset_window_size";
pub const COMMAND_RESET_WINDOW_POSITION: &str = "reset_window_position";
pub const COMMAND_HIDE_MAIN_WINDOW: &str = "hide_main_window";
pub const COMMAND_QUIT_APP: &str = "quit_app";
pub const COMMAND_RETRY_SETTINGS_SAVE: &str = "retry_settings_save";
pub const EVENT_DESKTOP_SETTINGS_CHANGED: &str = "desktop-settings-changed";
pub const EVENT_DESKTOP_COMMAND: &str = "desktop-command";
pub const DESKTOP_COMMAND_OPEN_APPEARANCE_SETTINGS: &str = "open-appearance-settings";
pub const DESKTOP_COMMAND_FOCUS_RAPID_LOG: &str = "focus-rapid-log";
pub const DESKTOP_COMMAND_SWITCH_JOURNAL: &str = "switch-journal";
pub const DESKTOP_COMMAND_SWITCH_COLLECTIONS: &str = "switch-collections";
pub const DESKTOP_COMMAND_SWITCH_INDEX: &str = "switch-index";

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
    pub collection_ids: Vec<String>,
    pub event_id: Option<String>,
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
pub struct AddMonthlyEntryRequest {
    pub expected_revision: u64,
    pub month: JournalMonth,
    pub kind: JournalEntryKind,
    pub raw_text: String,
    pub collection_ids: Vec<String>,
    pub event_id: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AddFutureEntryRequest {
    pub expected_revision: u64,
    pub month: JournalMonth,
    pub kind: JournalEntryKind,
    pub raw_text: String,
    pub collection_ids: Vec<String>,
    pub event_id: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CancelEntryRequest {
    pub expected_revision: u64,
    pub entry_id: String,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReopenEntryRequest {
    pub expected_revision: u64,
    pub entry_id: String,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum EntryDestination {
    Daily { date: String },
    Monthly { month: JournalMonth },
    Future { month: JournalMonth },
}

impl EntryDestination {
    pub fn into_location(self) -> Result<JournalEntryLocation, String> {
        match self {
            Self::Daily { date } => LocalDate::from_iso(&date)
                .filter(|value| value.is_valid())
                .map(|date| JournalEntryLocation::Daily { date })
                .ok_or_else(|| "目标日期格式无效".to_string()),
            Self::Monthly { month } => {
                if !month.is_valid() {
                    return Err("目标月份格式无效".to_string());
                }
                Ok(JournalEntryLocation::Monthly { month })
            }
            Self::Future { month } => {
                if !month.is_valid() {
                    return Err("目标月份格式无效".to_string());
                }
                Ok(JournalEntryLocation::Future { month })
            }
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MigrateEntryRequest {
    pub expected_revision: u64,
    pub entry_id: String,
    pub destination: EntryDestination,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MoveEntryRequest {
    pub expected_revision: u64,
    pub entry_id: String,
    pub destination: EntryDestination,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MigrateMonthOpenTasksRequest {
    pub expected_revision: u64,
    pub month: JournalMonth,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MonthCalendarRequest {
    pub month: JournalMonth,
    pub offset_months: i32,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MonthCalendarDayView {
    pub date: LocalDateView,
    pub day: u32,
    pub is_today: bool,
    pub has_entries: bool,
    pub has_activity: bool,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MonthCalendarView {
    pub month: JournalMonth,
    pub iso: String,
    pub title: String,
    pub leading_empty_count: usize,
    pub days: Vec<MonthCalendarDayView>,
}

impl MonthCalendarView {
    pub fn from_data(data: &JournalData, today: LocalDate, month: JournalMonth) -> Option<Self> {
        if !month.is_valid() {
            return None;
        }
        let counts: HashMap<LocalDate, usize> =
            data.daily_entry_counts(month).into_iter().collect();
        let active: HashSet<LocalDate> = data.active_dates(month).into_iter().collect();
        let days = month
            .days()
            .into_iter()
            .map(|date| MonthCalendarDayView {
                date: LocalDateView::from_date(date),
                day: date.day,
                is_today: date == today,
                has_entries: counts.get(&date).copied().unwrap_or(0) > 0,
                has_activity: active.contains(&date),
            })
            .collect();
        let leading_empty_count =
            month.first_day().weekday_index_from_monday().unwrap_or(0) as usize;
        Some(Self {
            month,
            iso: month.iso(),
            title: month.title(),
            leading_empty_count,
            days,
        })
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MonthInfoView {
    pub month: JournalMonth,
    pub iso: String,
    pub title: String,
    pub first_day: LocalDateView,
}

impl MonthInfoView {
    pub fn from_month(month: JournalMonth) -> Option<Self> {
        month.is_valid().then(|| Self {
            month,
            iso: month.iso(),
            title: month.title(),
            first_day: LocalDateView::from_date(month.first_day()),
        })
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FutureRangeRequest {
    pub anchor: JournalMonth,
    pub offset_ranges: i32,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FutureRangeView {
    pub anchor: JournalMonth,
    pub months: Vec<MonthInfoView>,
    pub range_title: String,
}

impl FutureRangeView {
    pub fn new(anchor: JournalMonth, offset_ranges: i32) -> Result<Self, String> {
        if !anchor.is_valid() {
            return Err("月份格式无效".to_string());
        }
        let offset = offset_ranges
            .checked_mul(6)
            .ok_or_else(|| "月份偏移超出范围".to_string())?;
        let start = anchor
            .checked_adding_months(offset)
            .ok_or_else(|| "月份超出有效范围".to_string())?;
        let mut months = Vec::with_capacity(6);
        for index in 0..6 {
            let month = start
                .checked_adding_months(index)
                .ok_or_else(|| "月份超出有效范围".to_string())?;
            months
                .push(MonthInfoView::from_month(month).ok_or_else(|| "月份格式无效".to_string())?);
        }
        let range_title = format!(
            "{} – {}",
            months
                .first()
                .map(|month| month.title.as_str())
                .unwrap_or(""),
            months
                .last()
                .map(|month| month.title.as_str())
                .unwrap_or("")
        );
        Ok(Self {
            anchor: start,
            months,
            range_title,
        })
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TaskActionPage {
    Daily,
    Monthly,
    Future,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TaskActionOptionsRequest {
    pub reference_month: JournalMonth,
    pub view_month: JournalMonth,
    pub view_date: Option<String>,
    pub page: TaskActionPage,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TaskActionOptionsView {
    pub months: Vec<MonthInfoView>,
    pub default_date: LocalDateView,
}

impl TaskActionOptionsView {
    pub fn new(request: &TaskActionOptionsRequest) -> Result<Self, String> {
        if !request.reference_month.is_valid() {
            return Err("参考月份格式无效".to_string());
        }
        if !request.view_month.is_valid() {
            return Err("当前月份格式无效".to_string());
        }
        let mut months = Vec::with_capacity(6);
        for index in 0..6 {
            let month = request
                .reference_month
                .checked_adding_months(index)
                .ok_or_else(|| "月份超出有效范围".to_string())?;
            months
                .push(MonthInfoView::from_month(month).ok_or_else(|| "月份格式无效".to_string())?);
        }
        let default_date = match request.page {
            TaskActionPage::Daily => {
                let raw = request
                    .view_date
                    .as_deref()
                    .ok_or_else(|| "缺少日记日期".to_string())?;
                let date = LocalDate::from_iso(raw)
                    .filter(|value| value.is_valid())
                    .ok_or_else(|| "日期格式无效".to_string())?;
                date.checked_adding_days(1)
                    .filter(|value| value.is_valid())
                    .ok_or_else(|| "日期超出有效范围".to_string())?
            }
            TaskActionPage::Monthly => request
                .view_month
                .checked_adding_months(1)
                .ok_or_else(|| "月份超出有效范围".to_string())?
                .first_day(),
            TaskActionPage::Future => request.view_month.first_day(),
        };
        Ok(Self {
            months,
            default_date: LocalDateView::from_date(default_date),
        })
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateCollectionRequest {
    pub expected_revision: u64,
    pub name: String,
    pub color_hex: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateCollectionRequest {
    pub expected_revision: u64,
    pub collection_id: String,
    pub name: String,
    pub color_hex: Option<String>,
    pub base_revision: u64,
    pub original_name: String,
    pub original_color_hex: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ArchiveCollectionRequest {
    pub expected_revision: u64,
    pub collection_id: String,
    pub archived: bool,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeleteCollectionRequest {
    pub expected_revision: u64,
    pub collection_id: String,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AddCollectionEntryRequest {
    pub expected_revision: u64,
    pub collection_id: String,
    pub kind: JournalEntryKind,
    pub raw_text: String,
    pub collection_ids: Vec<String>,
    pub event_id: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateEntryRequest {
    pub expected_revision: u64,
    pub entry_id: String,
    pub text: Option<String>,
    pub kind: Option<JournalEntryKind>,
    pub base_revision: u64,
    pub original_text: String,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateEntryCollectionsRequest {
    pub expected_revision: u64,
    pub entry_id: String,
    pub collection_ids: Vec<String>,
    pub base_revision: u64,
    pub original_collection_ids: Vec<String>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SetTaskEventRequest {
    pub expected_revision: u64,
    pub entry_id: String,
    pub event_id: Option<String>,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AppearanceMode {
    #[default]
    Paper,
    System,
    Dark,
}

impl AppearanceMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Paper => "paper",
            Self::System => "system",
            Self::Dark => "dark",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "paper" => Some(Self::Paper),
            "system" => Some(Self::System),
            "dark" => Some(Self::Dark),
            _ => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WindowFrameState {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub scale_factor: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DesktopSettingsView {
    pub frame: Option<WindowFrameState>,
    pub pinned: bool,
    pub font_scale: f64,
    pub appearance: AppearanceMode,
    pub tray_available: bool,
    /// Monotonic backend settings revision used to discard stale command
    /// responses and events.
    pub revision: u64,
    /// Last persistence failure; the in-memory value remains active until a
    /// retry or later update succeeds.
    pub settings_error: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateAppearanceRequest {
    pub font_scale: Option<f64>,
    pub appearance: Option<AppearanceMode>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SetAlwaysOnTopRequest {
    pub pinned: bool,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SaveDailyReflectionRequest {
    pub expected_revision: u64,
    pub base_revision: u64,
    pub date: String,
    pub text: String,
    pub original_text: String,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SaveMonthlyReflectionRequest {
    pub expected_revision: u64,
    pub base_revision: u64,
    pub month: JournalMonth,
    pub review: String,
    pub next_focus: String,
    pub original_review: String,
    pub original_next_focus: String,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ReflectionSaveStatus {
    Saved,
    Unchanged,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReflectionSaveView {
    pub snapshot: JournalSnapshot,
    pub outcome: ReflectionSaveStatus,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoveEntryFromCollectionRequest {
    pub expected_revision: u64,
    pub entry_id: String,
    pub collection_id: String,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IndexRequest {
    pub query: String,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum IndexTargetView {
    Daily {
        date: LocalDateView,
    },
    Monthly {
        month: JournalMonth,
    },
    Future {
        month: JournalMonth,
    },
    Collection {
        #[serde(rename = "collectionId")]
        collection_id: String,
    },
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IndexItemView {
    pub id: String,
    pub entry_id: Option<String>,
    pub title: String,
    pub detail: String,
    pub month: JournalMonth,
    pub timestamp: String,
    pub target: IndexTargetView,
    pub is_reflection: bool,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IndexView {
    pub items: Vec<IndexItemView>,
}

impl IndexView {
    pub fn from_data(data: &JournalData, query: &str, zone: &desktodo_core::LocalTimeZone) -> Self {
        use desktodo_core::JournalIndexTarget;
        let items = data
            .index_items_in_zone(query, zone)
            .into_iter()
            .map(|item| IndexItemView {
                id: item.id,
                entry_id: item.entry_id.map(|id| id.to_string()),
                title: item.title,
                detail: item.detail,
                month: item.month,
                timestamp: item
                    .timestamp
                    .to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
                target: match item.target {
                    JournalIndexTarget::Daily(date) => IndexTargetView::Daily {
                        date: LocalDateView::from_date(date),
                    },
                    JournalIndexTarget::Monthly(month) => IndexTargetView::Monthly { month },
                    JournalIndexTarget::Future(month) => IndexTargetView::Future { month },
                    JournalIndexTarget::Collection(collection_id) => IndexTargetView::Collection {
                        collection_id: collection_id.to_string(),
                    },
                },
                is_reflection: item.is_reflection,
            })
            .collect();
        Self { items }
    }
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
    pub can_retry_migration: bool,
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
        let write_protection = store
            .write_protection()
            .map(|protection| WriteProtectionView {
                kind: protection_kind_name(protection.kind).to_string(),
                title: protection.title,
                message: protection.message,
                can_retry_migration: protection.can_retry_migration,
            });
        let can_retry_migration = if store.is_read_only() || mode.is_read_only() {
            false
        } else {
            write_protection
                .as_ref()
                .is_some_and(|protection| protection.can_retry_migration)
                || store
                    .migration_state()
                    .is_some_and(|state| state.needs_retry())
        };
        Self {
            data_directory: data_directory.to_string_lossy().to_string(),
            file_exists: store.file_exists(),
            load_state: load_state_name(store.load_state()).to_string(),
            load_issue: store.last_load_issue().map(ToString::to_string),
            corrupt_backup_file_name,
            write_protection,
            can_retry_migration,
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
        "  collectionIds: string[];",
        "  eventId: string | null;",
        "}",
        "export interface ToggleTaskCompletionRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "}",
        "export interface DeleteEntryRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "}",
        "export interface AddMonthlyEntryRequest {",
        "  expectedRevision: number;",
        "  month: JournalMonth;",
        "  kind: JournalEntryKind;",
        "  rawText: string;",
        "  collectionIds: string[];",
        "  eventId: string | null;",
        "}",
        "export interface AddFutureEntryRequest {",
        "  expectedRevision: number;",
        "  month: JournalMonth;",
        "  kind: JournalEntryKind;",
        "  rawText: string;",
        "  collectionIds: string[];",
        "  eventId: string | null;",
        "}",
        "export interface CancelEntryRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "}",
        "export interface ReopenEntryRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "}",
        "export type EntryDestination =",
        "  | { kind: \"daily\"; date: string }",
        "  | { kind: \"monthly\"; month: JournalMonth }",
        "  | { kind: \"future\"; month: JournalMonth };",
        "export interface MigrateEntryRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "  destination: EntryDestination;",
        "}",
        "export interface MoveEntryRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "  destination: EntryDestination;",
        "}",
        "export interface MigrateMonthOpenTasksRequest {",
        "  expectedRevision: number;",
        "  month: JournalMonth;",
        "}",
        "export interface MonthCalendarRequest {",
        "  month: JournalMonth;",
        "  offsetMonths: number;",
        "}",
        "export interface MonthCalendarDayView {",
        "  date: LocalDateView;",
        "  day: number;",
        "  isToday: boolean;",
        "  hasEntries: boolean;",
        "  hasActivity: boolean;",
        "}",
        "export interface MonthCalendarView {",
        "  month: JournalMonth;",
        "  iso: string;",
        "  title: string;",
        "  leadingEmptyCount: number;",
        "  days: MonthCalendarDayView[];",
        "}",
        "export interface MonthInfoView {",
        "  month: JournalMonth;",
        "  iso: string;",
        "  title: string;",
        "  firstDay: LocalDateView;",
        "}",
        "export interface FutureRangeRequest {",
        "  anchor: JournalMonth;",
        "  offsetRanges: number;",
        "}",
        "export interface FutureRangeView {",
        "  anchor: JournalMonth;",
        "  months: MonthInfoView[];",
        "  rangeTitle: string;",
        "}",
        "export type TaskActionPage = \"daily\" | \"monthly\" | \"future\";",
        "export interface TaskActionOptionsRequest {",
        "  referenceMonth: JournalMonth;",
        "  viewMonth: JournalMonth;",
        "  viewDate: string | null;",
        "  page: TaskActionPage;",
        "}",
        "export interface TaskActionOptionsView {",
        "  months: MonthInfoView[];",
        "  defaultDate: LocalDateView;",
        "}",
        "export interface CreateCollectionRequest {",
        "  expectedRevision: number;",
        "  name: string;",
        "  colorHex: string | null;",
        "}",
        "export interface UpdateCollectionRequest {",
        "  expectedRevision: number;",
        "  collectionId: string;",
        "  name: string;",
        "  colorHex: string | null;",
        "  baseRevision: number;",
        "  originalName: string;",
        "  originalColorHex: string | null;",
        "}",
        "export interface ArchiveCollectionRequest {",
        "  expectedRevision: number;",
        "  collectionId: string;",
        "  archived: boolean;",
        "}",
        "export interface DeleteCollectionRequest {",
        "  expectedRevision: number;",
        "  collectionId: string;",
        "}",
        "export interface AddCollectionEntryRequest {",
        "  expectedRevision: number;",
        "  collectionId: string;",
        "  kind: JournalEntryKind;",
        "  rawText: string;",
        "  collectionIds: string[];",
        "  eventId: string | null;",
        "}",
        "export interface UpdateEntryRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "  text: string | null;",
        "  kind: JournalEntryKind | null;",
        "  baseRevision: number;",
        "  originalText: string;",
        "}",
        "export interface UpdateEntryCollectionsRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "  collectionIds: string[];",
        "  baseRevision: number;",
        "  originalCollectionIds: string[];",
        "}",
        "export interface SetTaskEventRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "  eventId: string | null;",
        "}",
        "export type AppearanceMode = \"paper\" | \"system\" | \"dark\";",
        "export interface WindowFrameState {",
        "  x: number;",
        "  y: number;",
        "  width: number;",
        "  height: number;",
        "  scaleFactor: number;",
        "}",
        "export interface DesktopSettingsView {",
        "  frame: WindowFrameState | null;",
        "  pinned: boolean;",
        "  fontScale: number;",
        "  appearance: AppearanceMode;",
        "  trayAvailable: boolean;",
        "  revision: number;",
        "  settingsError: string | null;",
        "}",
        "export interface UpdateAppearanceRequest {",
        "  fontScale: number | null;",
        "  appearance: AppearanceMode | null;",
        "}",
        "export interface SetAlwaysOnTopRequest {",
        "  pinned: boolean;",
        "}",
        "export interface SaveDailyReflectionRequest {",
        "  expectedRevision: number;",
        "  baseRevision: number;",
        "  date: string;",
        "  text: string;",
        "  originalText: string;",
        "}",
        "export interface SaveMonthlyReflectionRequest {",
        "  expectedRevision: number;",
        "  baseRevision: number;",
        "  month: JournalMonth;",
        "  review: string;",
        "  nextFocus: string;",
        "  originalReview: string;",
        "  originalNextFocus: string;",
        "}",
        "export type ReflectionSaveStatus = \"saved\" | \"unchanged\";",
        "export interface ReflectionSaveView {",
        "  snapshot: JournalSnapshot;",
        "  outcome: ReflectionSaveStatus;",
        "}",
        "export interface RemoveEntryFromCollectionRequest {",
        "  expectedRevision: number;",
        "  entryId: string;",
        "  collectionId: string;",
        "}",
        "export interface IndexRequest {",
        "  query: string;",
        "}",
        "export type IndexTargetView =",
        "  | { kind: \"daily\"; date: LocalDateView }",
        "  | { kind: \"monthly\"; month: JournalMonth }",
        "  | { kind: \"future\"; month: JournalMonth }",
        "  | { kind: \"collection\"; collectionId: string };",
        "export interface IndexItemView {",
        "  id: string;",
        "  entryId: string | null;",
        "  title: string;",
        "  detail: string;",
        "  month: JournalMonth;",
        "  timestamp: string;",
        "  target: IndexTargetView;",
        "  isReflection: boolean;",
        "}",
        "export interface IndexView {",
        "  items: IndexItemView[];",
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
        "  canRetryMigration: boolean;",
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
        "  addMonthlyEntry: \"add_monthly_entry\",",
        "  addFutureEntry: \"add_future_entry\",",
        "  cancelEntry: \"cancel_entry\",",
        "  reopenEntry: \"reopen_entry\",",
        "  migrateEntry: \"migrate_entry\",",
        "  moveEntry: \"move_entry\",",
        "  migrateMonthOpenTasks: \"migrate_month_open_tasks\",",
        "  getMonthCalendar: \"get_month_calendar\",",
        "  getFutureRange: \"get_future_range\",",
        "  getTaskActionOptions: \"get_task_action_options\",",
        "  createCollection: \"create_collection\",",
        "  updateCollection: \"update_collection\",",
        "  archiveCollection: \"archive_collection\",",
        "  deleteCollection: \"delete_collection\",",
        "  addCollectionEntry: \"add_collection_entry\",",
        "  updateEntry: \"update_entry\",",
        "  updateEntryCollections: \"update_entry_collections\",",
        "  removeEntryFromCollection: \"remove_entry_from_collection\",",
        "  getIndex: \"get_index\",",
        "  saveDailyReflection: \"save_daily_reflection\",",
        "  saveMonthlyReflection: \"save_monthly_reflection\",",
        "  setTaskEvent: \"set_task_event\",",
        "  getDesktopSettings: \"get_desktop_settings\",",
        "  updateAppearance: \"update_appearance\",",
        "  setAlwaysOnTop: \"set_always_on_top\",",
        "  resetWindowSize: \"reset_window_size\",",
        "  resetWindowPosition: \"reset_window_position\",",
        "  hideMainWindow: \"hide_main_window\",",
        "  quitApp: \"quit_app\",",
        "  retrySettingsSave: \"retry_settings_save\",",
        "} as const;",
        "export const DESKTOP_EVENTS = {",
        "  settingsChanged: \"desktop-settings-changed\",",
        "  command: \"desktop-command\",",
        "} as const;",
        "export const DESKTOP_COMMANDS = {",
        "  openAppearanceSettings: \"open-appearance-settings\",",
        "  focusRapidLog: \"focus-rapid-log\",",
        "  switchJournal: \"switch-journal\",",
        "  switchCollections: \"switch-collections\",",
        "  switchIndex: \"switch-index\",",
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
                "canRetryMigration",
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
        assert_eq!(value["canRetryMigration"], false);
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
        assert_eq!(value["canRetryMigration"], false);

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

        // Partial legacy migration leaves a writable journal whose only retry
        // signal is migrationState; the snapshot must still expose it, while a
        // read-only preview must never claim migration can be retried.
        let partial_dir = temp_directory("partial-retry");
        let partial_path = partial_dir.join("journal.json");
        let partial_json = serde_json::json!({
            "version": 1,
            "entries": [],
            "collections": [],
            "dailyReflections": [],
            "monthlyReflections": [],
            "migrationState": {
                "migratedAt": "2026-12-23T00:00:00.000Z",
                "sources": [],
                "issues": [],
                "pendingSources": [{
                    "fileName": "weekly-plans.json",
                    "lastError": "格式错误",
                    "lastAttemptAt": "2026-12-23T00:00:00.000Z"
                }]
            }
        });
        fs::write(&partial_path, partial_json.to_string()).unwrap();
        let mut partial_store = JournalStore::with_offset(&partial_path, 0);
        partial_store.load();
        let partial =
            JournalSnapshot::from_store_with_mode(&partial_store, &partial_dir, DataMode::Test);
        assert!(partial.writable);
        assert!(partial.write_protection.is_none());
        assert!(partial.can_retry_migration);
        assert!(partial
            .migration_state
            .as_ref()
            .is_some_and(JournalMigrationState::needs_retry));
        let mut partial_readonly = JournalStore::with_offset(&partial_path, 0).with_read_only(true);
        partial_readonly.load();
        let readonly_partial = JournalSnapshot::from_store_with_mode(
            &partial_readonly,
            &partial_dir,
            DataMode::ReadOnlyPreview,
        );
        assert!(!readonly_partial.can_retry_migration);
        fs::remove_dir_all(partial_dir).ok();
        fs::remove_dir_all(directory).ok();
    }
    #[test]
    fn stage_2_1_followup_and_stage_2_2_contracts_are_serialized_and_listed() {
        let ts = generate_typescript_contract();
        for constant in [
            COMMAND_GET_STARTUP_MIGRATION_REPORT,
            COMMAND_ADD_MONTHLY_ENTRY,
            COMMAND_ADD_FUTURE_ENTRY,
            COMMAND_CANCEL_ENTRY,
            COMMAND_REOPEN_ENTRY,
            COMMAND_MIGRATE_ENTRY,
            COMMAND_MOVE_ENTRY,
            COMMAND_MIGRATE_MONTH_OPEN_TASKS,
            COMMAND_GET_MONTH_CALENDAR,
            COMMAND_GET_FUTURE_RANGE,
            COMMAND_GET_TASK_ACTION_OPTIONS,
        ] {
            assert!(
                ts.contains(&format!("\"{constant}\"")),
                "missing {constant}"
            );
        }

        let destination = serde_json::to_value(EntryDestination::Future {
            month: JournalMonth::new(2027, 1),
        })
        .unwrap();
        assert_eq!(
            destination,
            serde_json::json!({"kind": "future", "month": {"year": 2027, "month": 1}})
        );
        let request = serde_json::to_value(AddMonthlyEntryRequest {
            expected_revision: 2,
            month: JournalMonth::new(2026, 12),
            kind: JournalEntryKind::Task,
            raw_text: "• 月志".into(),
            collection_ids: vec![],
            event_id: None,
        })
        .unwrap();
        assert_eq!(request["expectedRevision"], 2);
        assert_eq!(
            request["month"],
            serde_json::json!({"year": 2026, "month": 12})
        );
        assert_eq!(request["rawText"], "• 月志");
        let migrate = serde_json::to_value(MigrateEntryRequest {
            expected_revision: 3,
            entry_id: "entry-1".into(),
            destination: EntryDestination::Daily {
                date: "2026-12-25".into(),
            },
        })
        .unwrap();
        assert_eq!(migrate["entryId"], "entry-1");
        assert_eq!(migrate["destination"]["kind"], "daily");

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

        let range = FutureRangeView::new(JournalMonth::new(2026, 11), 1).unwrap();
        assert_eq!(range.anchor, JournalMonth::new(2027, 5));
        assert_eq!(range.months.len(), 6);
        assert_eq!(range.range_title, "2027年5月 – 2027年10月");
        let ts = generate_typescript_contract();
        for key in [
            "corruptBackupFileName",
            "leadingEmptyCount",
            "hasActivity",
            "offsetMonths",
            "offsetRanges",
            "rangeTitle",
            "defaultDate",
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
            collection_ids: vec![],
            event_id: None,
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

    #[test]
    fn stage_2_3_collection_and_index_contracts_and_commands_are_exposed() {
        let ts = generate_typescript_contract();
        for constant in [
            COMMAND_CREATE_COLLECTION,
            COMMAND_UPDATE_COLLECTION,
            COMMAND_ARCHIVE_COLLECTION,
            COMMAND_DELETE_COLLECTION,
            COMMAND_ADD_COLLECTION_ENTRY,
            COMMAND_UPDATE_ENTRY,
            COMMAND_UPDATE_ENTRY_COLLECTIONS,
            COMMAND_REMOVE_ENTRY_FROM_COLLECTION,
            COMMAND_GET_INDEX,
        ] {
            assert!(ts.contains(&format!("\"{constant}\"")));
        }
        for key in [
            "colorHex",
            "collectionIds",
            "collectionId",
            "isReflection",
            "timestamp",
            "IndexTargetView",
        ] {
            assert!(ts.contains(key), "TypeScript contract missing {key}");
        }
        let create = serde_json::to_value(CreateCollectionRequest {
            expected_revision: 4,
            name: "项目".into(),
            color_hex: Some("#1F44E6".into()),
        })
        .unwrap();
        assert_eq!(
            object_keys(&create),
            strings(&["colorHex", "expectedRevision", "name"])
        );
        let update_entry = serde_json::to_value(UpdateEntryRequest {
            expected_revision: 5,
            entry_id: "entry-1".into(),
            text: Some("新标题".into()),
            kind: None,
            base_revision: 4,
            original_text: "旧标题".into(),
        })
        .unwrap();
        assert_eq!(
            object_keys(&update_entry),
            strings(&[
                "baseRevision",
                "entryId",
                "expectedRevision",
                "kind",
                "originalText",
                "text",
            ])
        );
        let update_collection = serde_json::to_value(UpdateCollectionRequest {
            expected_revision: 5,
            collection_id: "collection-1".into(),
            name: "新名称".into(),
            color_hex: None,
            base_revision: 4,
            original_name: "旧名称".into(),
            original_color_hex: None,
        })
        .unwrap();
        assert_eq!(
            object_keys(&update_collection),
            strings(&[
                "baseRevision",
                "collectionId",
                "colorHex",
                "expectedRevision",
                "name",
                "originalColorHex",
                "originalName",
            ])
        );
        let update_collections = serde_json::to_value(UpdateEntryCollectionsRequest {
            expected_revision: 5,
            entry_id: "entry-1".into(),
            collection_ids: vec!["collection-1".into()],
            base_revision: 4,
            original_collection_ids: vec![],
        })
        .unwrap();
        assert_eq!(
            object_keys(&update_collections),
            strings(&[
                "baseRevision",
                "collectionIds",
                "entryId",
                "expectedRevision",
                "originalCollectionIds",
            ])
        );
        let target = serde_json::to_value(IndexTargetView::Collection {
            collection_id: "collection-1".into(),
        })
        .unwrap();
        assert_eq!(
            target,
            serde_json::json!({"kind": "collection", "collectionId": "collection-1"})
        );
        let daily_target = serde_json::to_value(IndexTargetView::Daily {
            date: LocalDateView::from_date(LocalDate::new(2026, 12, 23)),
        })
        .unwrap();
        assert_eq!(daily_target["kind"], "daily");
        assert_eq!(daily_target["date"]["date"], "2026-12-23");
        let view = serde_json::to_value(IndexItemView {
            id: "entry-1".into(),
            entry_id: Some("entry-1".into()),
            title: "标题".into(),
            detail: "任务".into(),
            month: JournalMonth::new(2026, 12),
            timestamp: "2026-12-23T01:00:00.000Z".into(),
            target: IndexTargetView::Monthly {
                month: JournalMonth::new(2026, 12),
            },
            is_reflection: false,
        })
        .unwrap();
        assert_eq!(
            object_keys(&view),
            strings(&[
                "detail",
                "entryId",
                "id",
                "isReflection",
                "month",
                "target",
                "timestamp",
                "title",
            ])
        );
    }

    #[test]
    fn stage24_rapid_reflection_and_event_contracts_serialize_as_swift_fields() {
        let rapid = serde_json::to_value(AddRapidEntryRequest {
            expected_revision: 1,
            page_date: "2026-12-23".into(),
            kind: JournalEntryKind::Task,
            raw_text: "任务".into(),
            record_date: None,
            collection_ids: vec!["collection-1".into()],
            event_id: Some("event-1".into()),
        })
        .unwrap();
        assert_eq!(rapid["collectionIds"], serde_json::json!(["collection-1"]));
        assert_eq!(rapid["eventId"], "event-1");
        let monthly = serde_json::to_value(AddMonthlyEntryRequest {
            expected_revision: 2,
            month: JournalMonth::new(2026, 12),
            kind: JournalEntryKind::Event,
            raw_text: "事件".into(),
            collection_ids: vec![],
            event_id: None,
        })
        .unwrap();
        assert_eq!(monthly["collectionIds"], serde_json::json!([]));
        assert!(monthly.as_object().unwrap().contains_key("eventId"));
        let future = serde_json::to_value(AddFutureEntryRequest {
            expected_revision: 3,
            month: JournalMonth::new(2027, 1),
            kind: JournalEntryKind::Note,
            raw_text: "笔记".into(),
            collection_ids: vec![],
            event_id: None,
        })
        .unwrap();
        assert!(future.as_object().unwrap().contains_key("collectionIds"));
        assert!(future.as_object().unwrap().contains_key("eventId"));

        let set_event = serde_json::to_value(SetTaskEventRequest {
            expected_revision: 4,
            entry_id: "entry-1".into(),
            event_id: None,
        })
        .unwrap();
        assert_eq!(
            object_keys(&set_event),
            strings(&["entryId", "eventId", "expectedRevision"])
        );
        assert!(set_event["eventId"].is_null());

        let daily_reflection = serde_json::to_value(SaveDailyReflectionRequest {
            expected_revision: 5,
            base_revision: 4,
            date: "2026-12-23".into(),
            text: "日反思".into(),
            original_text: "旧日反思".into(),
        })
        .unwrap();
        assert_eq!(
            object_keys(&daily_reflection),
            strings(&[
                "baseRevision",
                "date",
                "expectedRevision",
                "originalText",
                "text"
            ])
        );
        let monthly_reflection = serde_json::to_value(SaveMonthlyReflectionRequest {
            expected_revision: 6,
            base_revision: 5,
            month: JournalMonth::new(2026, 12),
            review: "本月回顾".into(),
            next_focus: "下月重点".into(),
            original_review: "原回顾".into(),
            original_next_focus: "原重点".into(),
        })
        .unwrap();
        assert_eq!(
            object_keys(&monthly_reflection),
            strings(&[
                "baseRevision",
                "expectedRevision",
                "month",
                "nextFocus",
                "originalNextFocus",
                "originalReview",
                "review"
            ])
        );
        assert_eq!(
            serde_json::to_value(ReflectionSaveStatus::Saved).unwrap(),
            serde_json::json!("saved")
        );
        assert_eq!(
            serde_json::to_value(ReflectionSaveStatus::Unchanged).unwrap(),
            serde_json::json!("unchanged")
        );
        assert_eq!(COMMAND_SAVE_DAILY_REFLECTION, "save_daily_reflection");
        assert_eq!(COMMAND_SAVE_MONTHLY_REFLECTION, "save_monthly_reflection");
        assert_eq!(COMMAND_SET_TASK_EVENT, "set_task_event");
    }
    #[test]
    fn stage25_desktop_settings_and_appearance_contracts_serialize() {
        let view = DesktopSettingsView {
            frame: Some(WindowFrameState {
                x: 10.5,
                y: 20.25,
                width: 752.0,
                height: 1240.0,
                scale_factor: 2.0,
            }),
            pinned: true,
            font_scale: 1.5,
            appearance: AppearanceMode::Dark,
            tray_available: true,
            revision: 4,
            settings_error: Some("Permission denied".to_string()),
        };
        let value = serde_json::to_value(&view).unwrap();
        assert_eq!(
            object_keys(&value),
            strings(&[
                "appearance",
                "fontScale",
                "frame",
                "pinned",
                "revision",
                "settingsError",
                "trayAvailable"
            ])
        );
        assert_eq!(value["appearance"], "dark");
        assert_eq!(value["pinned"], true);
        assert_eq!(value["trayAvailable"], true);
        assert_eq!(value["revision"], 4);
        assert_eq!(value["settingsError"], "Permission denied");
        assert_eq!(
            object_keys(&value["frame"]),
            strings(&["height", "scaleFactor", "width", "x", "y"])
        );
        assert_eq!(value["frame"]["scaleFactor"], 2.0);

        let empty = serde_json::to_value(DesktopSettingsView {
            frame: None,
            pinned: false,
            font_scale: 1.0,
            appearance: AppearanceMode::Paper,
            tray_available: false,
            revision: 0,
            settings_error: None,
        })
        .unwrap();
        assert!(empty["frame"].is_null());
        assert!(empty["settingsError"].is_null());

        let appearance = serde_json::to_value(UpdateAppearanceRequest {
            font_scale: Some(1.25),
            appearance: None,
        })
        .unwrap();
        assert_eq!(
            object_keys(&appearance),
            strings(&["appearance", "fontScale"])
        );
        assert_eq!(appearance["fontScale"], 1.25);
        assert!(appearance["appearance"].is_null());

        let pin = serde_json::to_value(SetAlwaysOnTopRequest { pinned: true }).unwrap();
        assert_eq!(object_keys(&pin), strings(&["pinned"]));

        for mode in [
            AppearanceMode::Paper,
            AppearanceMode::System,
            AppearanceMode::Dark,
        ] {
            assert_eq!(AppearanceMode::parse(mode.as_str()), Some(mode));
            assert_eq!(serde_json::to_value(mode).unwrap(), mode.as_str());
        }

        let ts = generate_typescript_contract();
        for expected in [
            "export type AppearanceMode = \"paper\" | \"system\" | \"dark\";",
            "export interface WindowFrameState {",
            "export interface DesktopSettingsView {",
            "export interface UpdateAppearanceRequest {",
            "export interface SetAlwaysOnTopRequest {",
            "  getDesktopSettings: \"get_desktop_settings\",",
            "  updateAppearance: \"update_appearance\",",
            "  setAlwaysOnTop: \"set_always_on_top\",",
            "  resetWindowSize: \"reset_window_size\",",
            "  resetWindowPosition: \"reset_window_position\",",
            "  hideMainWindow: \"hide_main_window\",",
            "  quitApp: \"quit_app\",",
            "  retrySettingsSave: \"retry_settings_save\",",
            "export const DESKTOP_EVENTS = {",
            "  settingsChanged: \"desktop-settings-changed\",",
            "  command: \"desktop-command\",",
            "export const DESKTOP_COMMANDS = {",
            "  openAppearanceSettings: \"open-appearance-settings\",",
            "  focusRapidLog: \"focus-rapid-log\",",
            "  switchJournal: \"switch-journal\",",
            "  switchCollections: \"switch-collections\",",
            "  switchIndex: \"switch-index\",",
        ] {
            assert!(
                ts.contains(expected),
                "missing TypeScript contract text: {expected}"
            );
        }
        assert_eq!(COMMAND_GET_DESKTOP_SETTINGS, "get_desktop_settings");
        assert_eq!(COMMAND_UPDATE_APPEARANCE, "update_appearance");
        assert_eq!(COMMAND_SET_ALWAYS_ON_TOP, "set_always_on_top");
        assert_eq!(COMMAND_RESET_WINDOW_SIZE, "reset_window_size");
        assert_eq!(COMMAND_RESET_WINDOW_POSITION, "reset_window_position");
        assert_eq!(COMMAND_HIDE_MAIN_WINDOW, "hide_main_window");
        assert_eq!(COMMAND_QUIT_APP, "quit_app");
        assert_eq!(COMMAND_RETRY_SETTINGS_SAVE, "retry_settings_save");
        assert_eq!(EVENT_DESKTOP_SETTINGS_CHANGED, "desktop-settings-changed");
        assert_eq!(EVENT_DESKTOP_COMMAND, "desktop-command");
        assert_eq!(
            DESKTOP_COMMAND_OPEN_APPEARANCE_SETTINGS,
            "open-appearance-settings"
        );
        assert_eq!(DESKTOP_COMMAND_FOCUS_RAPID_LOG, "focus-rapid-log");
        assert_eq!(DESKTOP_COMMAND_SWITCH_JOURNAL, "switch-journal");
        assert_eq!(DESKTOP_COMMAND_SWITCH_COLLECTIONS, "switch-collections");
        assert_eq!(DESKTOP_COMMAND_SWITCH_INDEX, "switch-index");
    }
}
