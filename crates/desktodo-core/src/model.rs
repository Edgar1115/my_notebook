use chrono::{DateTime, Datelike, Local, NaiveDate, Offset, Utc};
use chrono_tz::Tz;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::str::FromStr;
use uuid::Uuid;

/// Calendar time zone used whenever a UTC timestamp becomes a `LocalDate`
/// (legacy todo import, index fallback, collection deletion, etc.).
///
/// `System` delegates to the operating system's local zone rules (including
/// historical DST transitions); `Named` exposes the bundled IANA database for
/// deterministic tests; `FixedOffset` preserves the original test API.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LocalTimeZone {
    FixedOffset(i32),
    Named(Tz),
    System,
}

impl LocalTimeZone {
    pub const fn fixed(offset_minutes: i32) -> Self {
        Self::FixedOffset(offset_minutes)
    }

    pub fn named(name: &str) -> Result<Self, String> {
        Tz::from_str(name)
            .map(Self::Named)
            .map_err(|_| format!("未知时区：{name}"))
    }

    pub const fn system() -> Self {
        Self::System
    }

    pub fn local_date(&self, value: &DateTime<Utc>) -> LocalDate {
        match self {
            Self::FixedOffset(offset_minutes) => LocalDate::from_timestamp(value, *offset_minutes),
            Self::Named(zone) => {
                let local = value.with_timezone(zone);
                LocalDate::new(local.year(), local.month(), local.day())
            }
            Self::System => {
                let local = value.with_timezone(&Local);
                LocalDate::new(local.year(), local.month(), local.day())
            }
        }
    }

    /// Offset in minutes at the given UTC instant, respecting DST when a named
    /// or system zone is used.
    pub fn offset_minutes_at(&self, value: &DateTime<Utc>) -> i32 {
        match self {
            Self::FixedOffset(offset_minutes) => *offset_minutes,
            Self::Named(zone) => {
                let local = value.with_timezone(zone);
                local.offset().fix().local_minus_utc() / 60
            }
            Self::System => {
                let local = value.with_timezone(&Local);
                local.offset().fix().local_minus_utc() / 60
            }
        }
    }
}

/// Timestamp format used by the Swift implementation: UTC ISO-8601 with
/// exactly three fractional millisecond digits.
pub fn format_timestamp(value: &DateTime<Utc>) -> String {
    value.format("%Y-%m-%dT%H:%M:%S%.3fZ").to_string()
}

pub fn parse_timestamp(raw: &str) -> Result<DateTime<Utc>, String> {
    DateTime::parse_from_rfc3339(raw)
        .map(|value| value.with_timezone(&Utc))
        .map_err(|_| format!("Invalid ISO-8601 date: {raw}"))
}

pub mod timestamp_serde {
    use super::*;

    pub fn serialize<S>(value: &DateTime<Utc>, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_str(&format_timestamp(value))
    }

    pub fn deserialize<'de, D>(deserializer: D) -> Result<DateTime<Utc>, D::Error>
    where
        D: Deserializer<'de>,
    {
        let raw = String::deserialize(deserializer)?;
        parse_timestamp(&raw).map_err(serde::de::Error::custom)
    }
}

pub mod optional_timestamp_serde {
    use super::*;

    pub fn serialize<S>(value: &Option<DateTime<Utc>>, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        match value {
            Some(timestamp) => serializer.serialize_some(&format_timestamp(timestamp)),
            None => serializer.serialize_none(),
        }
    }

    pub fn deserialize<'de, D>(deserializer: D) -> Result<Option<DateTime<Utc>>, D::Error>
    where
        D: Deserializer<'de>,
    {
        let raw = Option::<String>::deserialize(deserializer)?;
        match raw {
            Some(value) => parse_timestamp(&value)
                .map(Some)
                .map_err(serde::de::Error::custom),
            None => Ok(None),
        }
    }
}

/// A calendar month (`yyyy-MM`) used by monthly logs and the Future Log.
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd, Serialize, Deserialize)]
pub struct JournalMonth {
    pub year: i32,
    pub month: u32,
}

impl JournalMonth {
    pub const fn new(year: i32, month: u32) -> Self {
        Self { year, month }
    }

    pub fn from_date(date: LocalDate) -> Self {
        Self {
            year: date.year,
            month: date.month,
        }
    }

    pub fn from_iso(iso: &str) -> Option<Self> {
        let parts: Vec<&str> = iso.split('-').collect();
        if parts.len() != 2 || parts[0].len() != 4 || parts[1].len() != 2 {
            return None;
        }
        let year = parts[0].parse::<i32>().ok()?;
        let month = parts[1].parse::<u32>().ok()?;
        if !(1..=12).contains(&month) {
            return None;
        }
        Some(Self { year, month })
    }

    pub fn iso(&self) -> String {
        format!("{:04}-{:02}", self.year, self.month)
    }

    pub fn title(&self) -> String {
        format!("{}年{}月", self.year, self.month)
    }

    pub fn is_valid(&self) -> bool {
        (1..=9999).contains(&self.year) && (1..=12).contains(&self.month)
    }

    pub fn first_day(&self) -> LocalDate {
        LocalDate::new(self.year, self.month, 1)
    }

    pub fn day_count(&self) -> u32 {
        let first_next = if self.month == 12 {
            NaiveDate::from_ymd_opt(self.year + 1, 1, 1)
        } else {
            NaiveDate::from_ymd_opt(self.year, self.month + 1, 1)
        };
        match (self.first_day().to_naive(), first_next) {
            (Some(start), Some(next)) => (next - start).num_days().max(0) as u32,
            _ => 30,
        }
    }

    pub fn days(&self) -> Vec<LocalDate> {
        (1..=self.day_count())
            .map(|day| LocalDate::new(self.year, self.month, day))
            .filter(LocalDate::is_valid)
            .collect()
    }

    pub fn checked_adding_months(&self, months: i32) -> Option<Self> {
        if !self.is_valid() {
            return None;
        }
        let total = i64::from(self.year) * 12 + i64::from(self.month - 1) + i64::from(months);
        let year = total.div_euclid(12);
        let month = total.rem_euclid(12) as u32 + 1;
        if !(1..=9999).contains(&year) {
            return None;
        }
        Some(Self {
            year: year as i32,
            month,
        })
    }

    pub fn adding_months(&self, months: i32) -> Self {
        self.checked_adding_months(months).unwrap_or(*self)
    }
}

impl std::fmt::Display for JournalMonth {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(&self.iso())
    }
}

/// A calendar day without a time component or time zone. Stored in JSON as
/// `yyyy-MM-dd`, matching the Swift implementation exactly.
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct LocalDate {
    pub year: i32,
    pub month: u32,
    pub day: u32,
}

impl LocalDate {
    pub const fn new(year: i32, month: u32, day: u32) -> Self {
        Self { year, month, day }
    }

    pub fn from_naive(date: NaiveDate) -> Self {
        use chrono::Datelike;
        Self {
            year: date.year(),
            month: date.month(),
            day: date.day(),
        }
    }

    pub fn from_timestamp(value: &DateTime<Utc>, offset_minutes: i32) -> Self {
        let offset = chrono::FixedOffset::east_opt(offset_minutes * 60)
            .unwrap_or_else(|| chrono::FixedOffset::east_opt(0).expect("UTC offset"));
        let local = value.with_timezone(&offset);
        Self {
            year: local.year(),
            month: local.month(),
            day: local.day(),
        }
    }

    pub fn from_timestamp_in_zone(value: &DateTime<Utc>, zone: &LocalTimeZone) -> Self {
        zone.local_date(value)
    }

    pub fn from_iso(iso: &str) -> Option<Self> {
        let parts: Vec<&str> = iso.split('-').collect();
        if parts.len() != 3 || parts[0].len() != 4 || parts[1].len() != 2 || parts[2].len() != 2 {
            return None;
        }
        let year = parts[0].parse::<i32>().ok()?;
        let month = parts[1].parse::<u32>().ok()?;
        let day = parts[2].parse::<u32>().ok()?;
        let candidate = Self { year, month, day };
        candidate.is_valid().then_some(candidate)
    }

    pub fn iso(&self) -> String {
        format!("{:04}-{:02}-{:02}", self.year, self.month, self.day)
    }

    pub fn is_valid(&self) -> bool {
        NaiveDate::from_ymd_opt(self.year, self.month, self.day).is_some()
    }

    pub fn to_naive(&self) -> Option<NaiveDate> {
        NaiveDate::from_ymd_opt(self.year, self.month, self.day)
    }

    pub fn checked_adding_days(&self, days: i64) -> Option<Self> {
        let date = self.to_naive()?;
        let delta = chrono::Duration::try_days(days)?;
        date.checked_add_signed(delta).map(Self::from_naive)
    }

    pub fn adding_days(&self, days: i64) -> Self {
        self.checked_adding_days(days).unwrap_or(*self)
    }

    /// Monday-based weekday index (0 = Monday, 6 = Sunday) for calendars.
    pub fn weekday_index_from_monday(&self) -> Option<u32> {
        use chrono::Datelike;
        self.to_naive()
            .map(|date| date.weekday().num_days_from_monday())
    }

    /// Chinese weekday label matching the Swift app's `JournalDateFormat`.
    pub fn weekday_name(&self) -> String {
        use chrono::Datelike;
        match self.to_naive().map(|date| date.weekday()) {
            Some(chrono::Weekday::Mon) => "星期一",
            Some(chrono::Weekday::Tue) => "星期二",
            Some(chrono::Weekday::Wed) => "星期三",
            Some(chrono::Weekday::Thu) => "星期四",
            Some(chrono::Weekday::Fri) => "星期五",
            Some(chrono::Weekday::Sat) => "星期六",
            Some(chrono::Weekday::Sun) => "星期日",
            None => "",
        }
        .to_string()
    }

    pub fn long_title(&self) -> String {
        format!(
            "{}年{}月{}日 · {}",
            self.year,
            self.month,
            self.day,
            self.weekday_name()
        )
    }
}

impl Serialize for LocalDate {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_str(&self.iso())
    }
}

impl<'de> Deserialize<'de> for LocalDate {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        let raw = String::deserialize(deserializer)?;
        LocalDate::from_iso(&raw)
            .ok_or_else(|| serde::de::Error::custom(format!("Invalid local date: {raw}")))
    }
}

impl std::fmt::Display for LocalDate {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(&self.iso())
    }
}

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum JournalEntryKind {
    Task,
    Event,
    Note,
}

impl JournalEntryKind {
    pub const fn symbol(&self) -> &'static str {
        match self {
            Self::Task => "•",
            Self::Event => "○",
            Self::Note => "–",
        }
    }

    pub const fn title(&self) -> &'static str {
        match self {
            Self::Task => "任务",
            Self::Event => "事件",
            Self::Note => "笔记",
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum JournalEntryState {
    Open,
    Completed,
    Cancelled,
    Migrated,
    Scheduled,
}

impl JournalEntryState {
    pub const fn title(&self) -> &'static str {
        match self {
            Self::Open => "未完成",
            Self::Completed => "已完成",
            Self::Cancelled => "已取消",
            Self::Migrated => "已迁移",
            Self::Scheduled => "已计划",
        }
    }

    pub const fn signifier(&self) -> &'static str {
        match self {
            Self::Open => "",
            Self::Completed => "×",
            Self::Cancelled => "~",
            Self::Migrated => ">",
            Self::Scheduled => "<",
        }
    }
}

#[derive(Clone, Debug, Eq, Hash, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum JournalEntryLocation {
    Daily {
        date: LocalDate,
    },
    Monthly {
        month: JournalMonth,
    },
    Future {
        month: JournalMonth,
    },
    Collection {
        #[serde(rename = "collectionId")]
        collection_id: Uuid,
    },
}

impl JournalEntryLocation {
    pub fn month(&self) -> Option<JournalMonth> {
        match self {
            Self::Daily { date } => Some(JournalMonth::from_date(*date)),
            Self::Monthly { month } | Self::Future { month } => Some(*month),
            Self::Collection { .. } => None,
        }
    }

    pub fn collection_id(&self) -> Option<Uuid> {
        match self {
            Self::Collection { collection_id } => Some(*collection_id),
            _ => None,
        }
    }

    pub fn daily_date(&self) -> Option<LocalDate> {
        match self {
            Self::Daily { date } => Some(*date),
            _ => None,
        }
    }

    pub fn is_future(&self) -> bool {
        matches!(self, Self::Future { .. })
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JournalLegacyDetail {
    pub source: String,
    pub summary: String,
    #[serde(rename = "rawJSON", default, skip_serializing_if = "Option::is_none")]
    pub raw_json: Option<String>,
}

impl JournalLegacyDetail {
    pub fn new(
        source: impl Into<String>,
        summary: impl Into<String>,
        raw_json: Option<String>,
    ) -> Self {
        Self {
            source: source.into(),
            summary: summary.into(),
            raw_json,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JournalEntry {
    pub id: Uuid,
    pub kind: JournalEntryKind,
    pub state: JournalEntryState,
    pub text: String,
    pub location: JournalEntryLocation,
    pub collection_ids: Vec<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub event_id: Option<Uuid>,
    #[serde(with = "timestamp_serde")]
    pub created_at: DateTime<Utc>,
    #[serde(with = "timestamp_serde")]
    pub updated_at: DateTime<Utc>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub migrated_from_id: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub migrated_to_id: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub legacy_detail: Option<JournalLegacyDetail>,
}

impl JournalEntry {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        id: Uuid,
        kind: JournalEntryKind,
        state: JournalEntryState,
        text: impl Into<String>,
        location: JournalEntryLocation,
        collection_ids: Vec<Uuid>,
        event_id: Option<Uuid>,
        created_at: DateTime<Utc>,
        updated_at: Option<DateTime<Utc>>,
        migrated_from_id: Option<Uuid>,
        migrated_to_id: Option<Uuid>,
        legacy_detail: Option<JournalLegacyDetail>,
    ) -> Self {
        Self {
            id,
            kind,
            state,
            text: text.into(),
            location,
            collection_ids,
            event_id: if kind == JournalEntryKind::Task {
                event_id
            } else {
                None
            },
            created_at,
            updated_at: updated_at.unwrap_or(created_at),
            migrated_from_id,
            migrated_to_id,
            legacy_detail,
        }
    }

    /// An effective open task. A record that already has a `migratedToId` is a
    /// historical migration source (even if an older file left it `open`) and
    /// must never be treated as an active task again.
    pub fn is_open_task(&self) -> bool {
        self.kind == JournalEntryKind::Task
            && self.state == JournalEntryState::Open
            && self.migrated_to_id.is_none()
    }

    /// Historical migration source records are read-only history: they may be
    /// deleted or displayed, but cannot move, reopen or migrate again.
    pub fn is_migration_history(&self) -> bool {
        self.migrated_to_id.is_some() || self.state == JournalEntryState::Migrated
    }

    pub fn is_archived_task_state(&self) -> bool {
        self.kind == JournalEntryKind::Task
            && matches!(
                self.state,
                JournalEntryState::Migrated | JournalEntryState::Scheduled
            )
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JournalCollection {
    pub id: Uuid,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color_hex: Option<String>,
    pub is_archived: bool,
    #[serde(with = "timestamp_serde")]
    pub created_at: DateTime<Utc>,
    #[serde(with = "timestamp_serde")]
    pub updated_at: DateTime<Utc>,
}

impl JournalCollection {
    pub fn new(
        id: Uuid,
        name: impl Into<String>,
        color_hex: Option<String>,
        is_archived: bool,
        created_at: DateTime<Utc>,
        updated_at: Option<DateTime<Utc>>,
    ) -> Self {
        Self {
            id,
            name: name.into(),
            color_hex,
            is_archived,
            created_at,
            updated_at: updated_at.unwrap_or(created_at),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JournalDailyReflection {
    pub date: LocalDate,
    pub text: String,
    #[serde(with = "timestamp_serde")]
    pub updated_at: DateTime<Utc>,
}

impl JournalDailyReflection {
    pub fn new(date: LocalDate, text: impl Into<String>, updated_at: DateTime<Utc>) -> Self {
        Self {
            date,
            text: text.into(),
            updated_at,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JournalMonthlyReflection {
    pub month: JournalMonth,
    pub review: String,
    pub next_focus: String,
    #[serde(with = "timestamp_serde")]
    pub updated_at: DateTime<Utc>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub legacy_detail: Option<JournalLegacyDetail>,
}

impl JournalMonthlyReflection {
    pub fn new(
        month: JournalMonth,
        review: impl Into<String>,
        next_focus: impl Into<String>,
        updated_at: DateTime<Utc>,
        legacy_detail: Option<JournalLegacyDetail>,
    ) -> Self {
        Self {
            month,
            review: review.into(),
            next_focus: next_focus.into(),
            updated_at,
            legacy_detail,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JournalMigrationSource {
    pub file_name: String,
    pub backup_file_name: String,
    pub item_count: i64,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JournalMigrationPendingSource {
    pub file_name: String,
    pub last_error: String,
    #[serde(with = "timestamp_serde")]
    pub last_attempt_at: DateTime<Utc>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JournalMigrationState {
    #[serde(with = "timestamp_serde")]
    pub migrated_at: DateTime<Utc>,
    pub sources: Vec<JournalMigrationSource>,
    pub issues: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_sources: Option<Vec<JournalMigrationPendingSource>>,
}

impl JournalMigrationState {
    /// Legacy sources still waiting for retry (or failure issues recorded for
    /// them) mean migration can be retried even while the journal itself is
    /// otherwise writable.
    pub fn needs_retry(&self) -> bool {
        self.pending_sources
            .as_ref()
            .is_some_and(|sources| !sources.is_empty())
            || self.issues.iter().any(|issue| issue.contains("迁移失败"))
    }
}

impl JournalMigrationState {
    pub fn new(
        migrated_at: DateTime<Utc>,
        sources: Vec<JournalMigrationSource>,
        issues: Vec<String>,
        pending_sources: Option<Vec<JournalMigrationPendingSource>>,
    ) -> Self {
        Self {
            migrated_at,
            sources,
            issues,
            pending_sources,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JournalFile {
    pub version: i64,
    pub entries: Vec<JournalEntry>,
    pub collections: Vec<JournalCollection>,
    pub daily_reflections: Vec<JournalDailyReflection>,
    pub monthly_reflections: Vec<JournalMonthlyReflection>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub migration_state: Option<JournalMigrationState>,
}

pub const CURRENT_VERSION: i64 = 1;

/// Format a timestamp as local `yyyy-MM-dd` using a fixed minute offset.
pub fn local_date_from_timestamp(value: &DateTime<Utc>, offset_minutes: i32) -> LocalDate {
    LocalDate::from_timestamp(value, offset_minutes)
}

/// Format a timestamp as local `yyyy-MM-dd` using timezone rules (including DST).
pub fn local_date_from_timestamp_in_zone(value: &DateTime<Utc>, zone: &LocalTimeZone) -> LocalDate {
    zone.local_date(value)
}

/// Returns `true` when a timestamp falls in the given month using the supplied
/// fixed UTC offset.
pub fn timestamp_in_month(value: &DateTime<Utc>, month: JournalMonth, offset_minutes: i32) -> bool {
    let date = LocalDate::from_timestamp(value, offset_minutes);
    date.year == month.year && date.month == month.month
}

/// Returns `true` when a timestamp falls in the given month in `zone`.
pub fn timestamp_in_month_in_zone(
    value: &DateTime<Utc>,
    month: JournalMonth,
    zone: &LocalTimeZone,
) -> bool {
    let date = zone.local_date(value);
    date.year == month.year && date.month == month.month
}

#[allow(dead_code)]
fn _assert_datelike(value: &NaiveDate) -> i32 {
    value.year()
}
