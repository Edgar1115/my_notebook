use crate::model::*;
use crate::validation::{
    collection_name_issue, normalize_color_hex, normalize_line, normalize_multiline,
};
use chrono::{DateTime, Utc};
use uuid::Uuid;

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum JournalSaveOutcome {
    Saved,
    Unchanged,
    Failed(String),
}

#[derive(Clone, Debug, Eq, Hash, PartialEq)]
pub enum JournalIndexTarget {
    Daily(LocalDate),
    Monthly(JournalMonth),
    Future(JournalMonth),
    Collection(Uuid),
}

impl From<&JournalEntryLocation> for JournalIndexTarget {
    fn from(location: &JournalEntryLocation) -> Self {
        match location {
            JournalEntryLocation::Daily { date } => Self::Daily(*date),
            JournalEntryLocation::Monthly { month } => Self::Monthly(*month),
            JournalEntryLocation::Future { month } => Self::Future(*month),
            JournalEntryLocation::Collection { collection_id } => Self::Collection(*collection_id),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct JournalIndexItem {
    pub id: String,
    pub entry_id: Option<Uuid>,
    pub title: String,
    pub detail: String,
    pub month: JournalMonth,
    pub timestamp: DateTime<Utc>,
    pub target: JournalIndexTarget,
    pub is_reflection: bool,
    pub search_text: String,
}

/// Pure journal state and business rules. Persistence lives in
/// `desktodo-storage-json`; the Tauri command layer only calls these methods.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct JournalData {
    pub entries: Vec<JournalEntry>,
    pub collections: Vec<JournalCollection>,
    pub daily_reflections: Vec<JournalDailyReflection>,
    pub monthly_reflections: Vec<JournalMonthlyReflection>,
    pub migration_state: Option<JournalMigrationState>,
}

impl JournalData {
    pub fn is_empty_journal(&self) -> bool {
        self.entries.is_empty()
            && self.collections.is_empty()
            && self.daily_reflections.is_empty()
            && self.monthly_reflections.is_empty()
            && self.migration_state.is_none()
    }

    // MARK: - Queries

    pub fn entry(&self, id: Uuid) -> Option<&JournalEntry> {
        self.entries.iter().find(|entry| entry.id == id)
    }

    pub fn entries_at<'a>(&'a self, location: &'a JournalEntryLocation) -> Vec<&'a JournalEntry> {
        self.entries
            .iter()
            .filter(|entry| &entry.location == location)
            .collect()
    }

    pub fn daily_entries(&self, date: LocalDate) -> Vec<&JournalEntry> {
        self.entries
            .iter()
            .filter(|entry| entry.location == JournalEntryLocation::Daily { date })
            .collect()
    }

    pub fn monthly_entries(&self, month: JournalMonth) -> Vec<&JournalEntry> {
        self.entries
            .iter()
            .filter(|entry| entry.location == JournalEntryLocation::Monthly { month })
            .collect()
    }

    pub fn future_entries(&self, month: JournalMonth) -> Vec<&JournalEntry> {
        self.entries
            .iter()
            .filter(|entry| entry.location == JournalEntryLocation::Future { month })
            .collect()
    }

    pub fn collection(&self, id: Uuid) -> Option<&JournalCollection> {
        self.collections
            .iter()
            .find(|collection| collection.id == id)
    }

    /// Entries owned by a collection plus entries from logs that were
    /// referenced into it, in creation order without duplicates.
    pub fn collection_entries(&self, id: Uuid) -> Vec<&JournalEntry> {
        self.entries
            .iter()
            .filter(|entry| {
                entry.location == JournalEntryLocation::Collection { collection_id: id }
                    || entry.collection_ids.contains(&id)
            })
            .collect()
    }

    pub fn open_tasks(&self, location: &JournalEntryLocation) -> Vec<&JournalEntry> {
        self.entries
            .iter()
            .filter(|entry| &entry.location == location && entry.is_open_task())
            .collect()
    }

    pub fn event_entries(&self) -> Vec<&JournalEntry> {
        self.entries
            .iter()
            .filter(|entry| entry.kind == JournalEntryKind::Event)
            .collect()
    }

    pub fn tasks_assigned_to_event(&self, event_id: Uuid) -> Vec<&JournalEntry> {
        self.entries
            .iter()
            .filter(|entry| {
                entry.kind == JournalEntryKind::Task && entry.event_id == Some(event_id)
            })
            .collect()
    }

    /// Open tasks recorded in the Daily Log of `month`, matching the
    /// Monthly Log's "本月日记未完成任务" query and batch migration source.
    pub fn open_tasks_in_month(&self, month: JournalMonth) -> Vec<&JournalEntry> {
        self.entries
            .iter()
            .filter(|entry| {
                entry.is_open_task()
                    && matches!(
                        entry.location,
                        JournalEntryLocation::Daily { date }
                            if JournalMonth::from_date(date) == month
                    )
            })
            .collect()
    }

    pub fn active_dates(&self, month: JournalMonth) -> Vec<LocalDate> {
        let mut dates: Vec<LocalDate> = Vec::new();
        for entry in &self.entries {
            if let JournalEntryLocation::Daily { date } = &entry.location {
                if JournalMonth::from_date(*date) == month && !dates.contains(date) {
                    dates.push(*date);
                }
            }
        }
        for reflection in &self.daily_reflections {
            if JournalMonth::from_date(reflection.date) == month
                && !dates.contains(&reflection.date)
            {
                dates.push(reflection.date);
            }
        }
        dates.sort();
        dates
    }

    pub fn daily_entry_counts(&self, month: JournalMonth) -> Vec<(LocalDate, usize)> {
        let mut counts: Vec<(LocalDate, usize)> = Vec::new();
        for entry in &self.entries {
            if let JournalEntryLocation::Daily { date } = &entry.location {
                if JournalMonth::from_date(*date) == month {
                    if let Some((_, count)) = counts.iter_mut().find(|(d, _)| *d == *date) {
                        *count += 1;
                    } else {
                        counts.push((*date, 1));
                    }
                }
            }
        }
        counts
    }

    pub fn daily_reflection(&self, date: LocalDate) -> Option<&JournalDailyReflection> {
        self.daily_reflections
            .iter()
            .find(|reflection| reflection.date == date)
    }

    pub fn monthly_reflection(&self, month: JournalMonth) -> Option<&JournalMonthlyReflection> {
        self.monthly_reflections
            .iter()
            .find(|reflection| reflection.month == month)
    }

    pub fn index_items(&self, query: &str, offset_minutes: i32) -> Vec<JournalIndexItem> {
        self.index_items_in_zone(query, &LocalTimeZone::fixed(offset_minutes))
    }

    pub fn index_items_in_zone(&self, query: &str, zone: &LocalTimeZone) -> Vec<JournalIndexItem> {
        let mut items: Vec<JournalIndexItem> = Vec::new();
        for entry in &self.entries {
            let target = JournalIndexTarget::from(&entry.location);
            let kind_text = if entry.kind == JournalEntryKind::Task {
                format!("{} · {}", entry.kind.title(), entry.state.title())
            } else {
                entry.kind.title().to_string()
            };
            let location_text = match &entry.location {
                JournalEntryLocation::Daily { date } => format!("日记 · {}", date.iso()),
                JournalEntryLocation::Monthly { month } => {
                    format!("月志 · {}", month.title())
                }
                JournalEntryLocation::Future { month } => {
                    format!("未来志 · {}", month.title())
                }
                JournalEntryLocation::Collection { collection_id } => {
                    let name = self
                        .collection(*collection_id)
                        .map(|collection| collection.name.as_str())
                        .unwrap_or("已删除合集");
                    format!("合集 · {name}")
                }
            };
            let month = entry.location.month().unwrap_or_else(|| {
                let date = zone.local_date(&entry.created_at);
                JournalMonth::from_date(date)
            });
            let mut search_parts: Vec<String> =
                vec![entry.text.clone(), kind_text.clone(), location_text.clone()];
            let mut event_suffix = String::new();
            if entry.kind == JournalEntryKind::Task {
                if let Some(event_id) = entry.event_id {
                    if let Some(parent_event) = self.entry(event_id) {
                        if parent_event.kind == JournalEntryKind::Event {
                            search_parts.push(format!("归属事件 {}", parent_event.text));
                            event_suffix = format!(" · 归属事件：{}", parent_event.text);
                        }
                    }
                }
            }
            if let Some(legacy) = &entry.legacy_detail {
                search_parts.push(legacy.source.clone());
                search_parts.push(legacy.summary.clone());
            }
            items.push(JournalIndexItem {
                id: format!("entry-{}", entry.id.to_string().to_uppercase()),
                entry_id: Some(entry.id),
                title: entry.text.clone(),
                detail: format!(
                    "{} {} · {}{}",
                    entry.kind.symbol(),
                    kind_text,
                    location_text,
                    event_suffix
                ),
                month,
                timestamp: entry.updated_at,
                target,
                is_reflection: false,
                search_text: search_parts.join("\n"),
            });
        }
        for reflection in &self.daily_reflections {
            if reflection.text.is_empty() {
                continue;
            }
            items.push(JournalIndexItem {
                id: format!("daily-{}", reflection.date.iso()),
                entry_id: None,
                title: reflection.text.clone(),
                detail: format!("日反思 · {}", reflection.date.iso()),
                month: JournalMonth::from_date(reflection.date),
                timestamp: reflection.updated_at,
                target: JournalIndexTarget::Daily(reflection.date),
                is_reflection: true,
                search_text: format!("日反思 {}\n{}", reflection.date.iso(), reflection.text),
            });
        }
        for reflection in &self.monthly_reflections {
            if reflection.review.is_empty() && reflection.next_focus.is_empty() {
                continue;
            }
            let joined = [reflection.review.as_str(), reflection.next_focus.as_str()]
                .into_iter()
                .filter(|part| !part.is_empty())
                .collect::<Vec<_>>()
                .join("\n");
            items.push(JournalIndexItem {
                id: format!("monthly-{}", reflection.month.iso()),
                entry_id: None,
                title: joined.clone(),
                detail: format!("月度反思 · {}", reflection.month.title()),
                month: reflection.month,
                timestamp: reflection.updated_at,
                target: JournalIndexTarget::Monthly(reflection.month),
                is_reflection: true,
                search_text: format!("月度反思 {}\n{}", reflection.month.title(), joined),
            });
        }
        let needle = query.trim().to_lowercase();
        let mut filtered: Vec<JournalIndexItem> = if needle.is_empty() {
            items
        } else {
            items
                .into_iter()
                .filter(|item| item.search_text.to_lowercase().contains(&needle))
                .collect()
        };
        filtered.sort_by(|lhs, rhs| {
            if lhs.month != rhs.month {
                return rhs.month.cmp(&lhs.month);
            }
            if lhs.timestamp != rhs.timestamp {
                return rhs.timestamp.cmp(&lhs.timestamp);
            }
            lhs.id.cmp(&rhs.id)
        });
        filtered
    }

    // MARK: - Entry mutations

    pub fn add_entry(
        &mut self,
        kind: JournalEntryKind,
        text: &str,
        location: JournalEntryLocation,
        collection_ids: &[Uuid],
        event_id: Option<Uuid>,
        now: DateTime<Utc>,
    ) -> Option<JournalEntry> {
        let normalized = normalize_line(text);
        if normalized.is_empty() {
            return None;
        }
        if let Some(event_id) = event_id {
            let valid = kind == JournalEntryKind::Task
                && self
                    .entry(event_id)
                    .is_some_and(|parent| parent.kind == JournalEntryKind::Event);
            if !valid {
                return None;
            }
        }
        let owner_collection_id = match &location {
            JournalEntryLocation::Collection { collection_id } => {
                let owner = self.collection(*collection_id)?;
                Some(owner.id)
            }
            _ => None,
        };
        let mut references: Vec<Uuid> = Vec::new();
        for &id in collection_ids {
            let target = self.collection(id)?;
            if target.is_archived {
                return None;
            }
            if Some(id) == owner_collection_id || references.contains(&id) {
                continue;
            }
            references.push(id);
        }
        let entry = JournalEntry::new(
            Uuid::new_v4(),
            kind,
            JournalEntryState::Open,
            normalized,
            location,
            references,
            if kind == JournalEntryKind::Task {
                event_id
            } else {
                None
            },
            now,
            None,
            None,
            None,
            None,
        );
        self.entries.push(entry.clone());
        Some(entry)
    }

    pub fn update_entry(
        &mut self,
        id: Uuid,
        text: Option<&str>,
        kind: Option<JournalEntryKind>,
        now: DateTime<Utc>,
    ) -> bool {
        let Some(index) = self.entries.iter().position(|entry| entry.id == id) else {
            return false;
        };
        let normalized_text = text.map(normalize_line);
        if normalized_text.as_deref().is_some_and(str::is_empty) {
            return false;
        }
        let old_kind = self.entries[index].kind;
        let next_text = normalized_text.unwrap_or_else(|| self.entries[index].text.clone());
        let next_kind = kind.unwrap_or(old_kind);
        if next_text == self.entries[index].text && next_kind == old_kind {
            return false;
        }
        let old_entry = self.entries[index].clone();
        // Migration-chain records encode task history: converting their kind
        // would either reset the historical state to open or break the
        // bidirectional chain between source and target. Text edits remain
        // allowed, while a record merely moved legally into the Future Log
        // (Scheduled without migration links) is still an ordinary task.
        let in_migration_chain =
            old_entry.is_migration_history() || old_entry.migrated_from_id.is_some();
        if next_kind != old_kind && in_migration_chain {
            return false;
        }
        let mut updated = old_entry.clone();
        updated.text = next_text;
        if next_kind != old_kind {
            updated.kind = next_kind;
            if next_kind != JournalEntryKind::Task || old_kind != JournalEntryKind::Task {
                updated.state = JournalEntryState::Open;
            }
            if next_kind != JournalEntryKind::Task {
                updated.event_id = None;
            }
        }
        updated.updated_at = now;
        if old_kind == JournalEntryKind::Event && next_kind != JournalEntryKind::Event {
            for (other_index, other) in self.entries.iter_mut().enumerate() {
                if other_index != index && other.event_id == Some(id) {
                    other.event_id = None;
                    other.updated_at = now;
                }
            }
        }
        self.entries[index] = updated;
        true
    }

    pub fn set_task_event(&mut self, id: Uuid, event_id: Option<Uuid>, now: DateTime<Utc>) -> bool {
        let Some(index) = self.entries.iter().position(|entry| entry.id == id) else {
            return false;
        };
        // Only effective tasks may belong to events. A migration target keeps
        // its `migratedFromId` link and remains an active task; a source with
        // `migratedToId` (or legacy `migrated` state) is history. An ordinary
        // future task scheduled without a migration link is still a task.
        if self.entries[index].kind != JournalEntryKind::Task
            || self.entries[index].is_migration_history()
        {
            return false;
        }
        if let Some(event_id) = event_id {
            let valid = self
                .entry(event_id)
                .is_some_and(|parent| parent.kind == JournalEntryKind::Event);
            if !valid {
                return false;
            }
        }
        if self.entries[index].event_id == event_id {
            return false;
        }
        self.entries[index].event_id = event_id;
        self.entries[index].updated_at = now;
        true
    }

    pub fn toggle_task_completion(&mut self, id: Uuid, now: DateTime<Utc>) -> bool {
        let Some(index) = self.entries.iter().position(|entry| entry.id == id) else {
            return false;
        };
        let entry = &self.entries[index];
        if entry.kind != JournalEntryKind::Task
            || entry.migrated_to_id.is_some()
            || !matches!(
                entry.state,
                JournalEntryState::Open | JournalEntryState::Completed
            )
        {
            return false;
        }
        self.entries[index].state = if self.entries[index].state == JournalEntryState::Completed {
            JournalEntryState::Open
        } else {
            JournalEntryState::Completed
        };
        self.entries[index].updated_at = now;
        true
    }

    pub fn set_task_state(
        &mut self,
        id: Uuid,
        state: JournalEntryState,
        now: DateTime<Utc>,
    ) -> bool {
        if !matches!(
            state,
            JournalEntryState::Open | JournalEntryState::Completed | JournalEntryState::Cancelled
        ) {
            return false;
        }
        let Some(index) = self.entries.iter().position(|entry| entry.id == id) else {
            return false;
        };
        let entry = &self.entries[index];
        if entry.kind != JournalEntryKind::Task
            || entry.migrated_to_id.is_some()
            || entry.state == state
            || !matches!(
                entry.state,
                JournalEntryState::Open
                    | JournalEntryState::Completed
                    | JournalEntryState::Cancelled
            )
        {
            return false;
        }
        self.entries[index].state = state;
        self.entries[index].updated_at = now;
        true
    }

    pub fn cancel_entry(&mut self, id: Uuid, now: DateTime<Utc>) -> bool {
        if !self.entry(id).is_some_and(JournalEntry::is_open_task) {
            return false;
        }
        self.set_task_state(id, JournalEntryState::Cancelled, now)
    }

    pub fn reopen_entry(&mut self, id: Uuid, now: DateTime<Utc>) -> bool {
        let Some(current) = self.entry(id) else {
            return false;
        };
        if current.kind != JournalEntryKind::Task
            || !matches!(
                current.state,
                JournalEntryState::Completed | JournalEntryState::Cancelled
            )
        {
            return false;
        }
        self.set_task_state(id, JournalEntryState::Open, now)
    }

    pub fn delete_entry(&mut self, id: Uuid, now: DateTime<Utc>) -> bool {
        let Some(index) = self.entries.iter().position(|entry| entry.id == id) else {
            return false;
        };
        let removed_kind = self.entries[index].kind;
        self.entries.remove(index);
        for entry in &mut self.entries {
            if entry.migrated_from_id == Some(id) {
                entry.migrated_from_id = None;
            }
            if entry.migrated_to_id == Some(id) {
                entry.migrated_to_id = None;
                // Deleting a migration target must not turn its source into
                // an active or scheduled task that could be reactivated. The
                // source stays unlinked migration history (Migrated).
                if entry.kind == JournalEntryKind::Task
                    && matches!(
                        entry.state,
                        JournalEntryState::Open
                            | JournalEntryState::Migrated
                            | JournalEntryState::Scheduled
                    )
                {
                    entry.state = JournalEntryState::Migrated;
                }
                entry.updated_at = now;
            }
            if removed_kind == JournalEntryKind::Event && entry.event_id == Some(id) {
                entry.event_id = None;
                entry.updated_at = now;
            }
        }
        true
    }

    pub fn migrate_entry(
        &mut self,
        id: Uuid,
        destination: JournalEntryLocation,
        now: DateTime<Utc>,
    ) -> Option<JournalEntry> {
        let index = self.entries.iter().position(|entry| entry.id == id)?;
        let source = self.entries[index].clone();
        if !source.is_open_task()
            || source.migrated_to_id.is_some()
            || source.location == destination
        {
            return None;
        }
        if let JournalEntryLocation::Collection { collection_id } = destination {
            self.collection(collection_id)?;
        }
        let target = JournalEntry::new(
            Uuid::new_v4(),
            JournalEntryKind::Task,
            JournalEntryState::Open,
            source.text.clone(),
            destination.clone(),
            source.collection_ids.clone(),
            source.event_id,
            now,
            Some(now),
            Some(source.id),
            None,
            None,
        );
        self.entries[index].migrated_to_id = Some(target.id);
        self.entries[index].state = if destination.is_future() {
            JournalEntryState::Scheduled
        } else {
            JournalEntryState::Migrated
        };
        self.entries[index].updated_at = now;
        self.entries.push(target.clone());
        Some(target)
    }

    pub fn move_entry(
        &mut self,
        id: Uuid,
        destination: JournalEntryLocation,
        now: DateTime<Utc>,
    ) -> bool {
        let Some(index) = self.entries.iter().position(|entry| entry.id == id) else {
            return false;
        };
        if self.entries[index].location == destination {
            return false;
        }
        // Migrated/scheduled sources keep history pointing at their target;
        // moving them would break the link or turn archived history into an
        // active task again. A future-log task without `migratedToId` (including
        // one merely moved into the future) remains legally movable.
        if self.entries[index].is_migration_history() {
            return false;
        }
        if let JournalEntryLocation::Collection { collection_id } = destination {
            if self.collection(collection_id).is_none() {
                return false;
            }
        }
        let destination_is_future = destination.is_future();
        self.entries[index].location = destination;
        if self.entries[index].kind == JournalEntryKind::Task {
            if self.entries[index].state == JournalEntryState::Open && destination_is_future {
                self.entries[index].state = JournalEntryState::Scheduled;
            } else if self.entries[index].state == JournalEntryState::Scheduled
                && !destination_is_future
            {
                self.entries[index].state = JournalEntryState::Open;
            }
        }
        self.entries[index].updated_at = now;
        true
    }

    pub fn add_entry_to_collection(
        &mut self,
        entry_id: Uuid,
        collection_id: Uuid,
        now: DateTime<Utc>,
    ) -> bool {
        if self.collection(collection_id).is_none() {
            return false;
        }
        let Some(index) = self.entries.iter().position(|entry| entry.id == entry_id) else {
            return false;
        };
        if self.entries[index].location == (JournalEntryLocation::Collection { collection_id })
            || self.entries[index].collection_ids.contains(&collection_id)
        {
            return false;
        }
        self.entries[index].collection_ids.push(collection_id);
        self.entries[index].updated_at = now;
        true
    }

    pub fn remove_entry_from_collection(
        &mut self,
        entry_id: Uuid,
        collection_id: Uuid,
        now: DateTime<Utc>,
    ) -> bool {
        let Some(index) = self.entries.iter().position(|entry| entry.id == entry_id) else {
            return false;
        };
        let Some(position) = self.entries[index]
            .collection_ids
            .iter()
            .position(|id| *id == collection_id)
        else {
            return false;
        };
        self.entries[index].collection_ids.remove(position);
        self.entries[index].updated_at = now;
        true
    }

    /// Atomically replaces the active collection references of an entry.
    /// Existing references to archived collections are history and stay
    /// intact; owner collections are implicit and cannot be added as a
    /// reference. Invalid targets reject the whole edit before any mutation.
    pub fn set_entry_collections(
        &mut self,
        entry_id: Uuid,
        collection_ids: &[Uuid],
        now: DateTime<Utc>,
    ) -> Result<bool, String> {
        let Some(index) = self.entries.iter().position(|entry| entry.id == entry_id) else {
            return Err("条目不存在".to_string());
        };
        if self.entries[index].is_migration_history() {
            return Err("迁移历史记录不能修改合集引用".to_string());
        }
        let owner_id = self.entries[index].location.collection_id();
        let mut requested: Vec<Uuid> = Vec::new();
        for &id in collection_ids {
            if Some(id) == owner_id || requested.contains(&id) {
                continue;
            }
            let Some(collection) = self.collection(id) else {
                return Err("合集不存在".to_string());
            };
            if collection.is_archived {
                return Err("已归档合集不能新增引用".to_string());
            }
            requested.push(id);
        }
        let mut next: Vec<Uuid> = self.entries[index]
            .collection_ids
            .iter()
            .copied()
            .filter(|id| {
                Some(*id) != owner_id
                    && self
                        .collection(*id)
                        .is_some_and(|collection| collection.is_archived)
            })
            .collect();
        for id in requested {
            if !next.contains(&id) {
                next.push(id);
            }
        }
        if next == self.entries[index].collection_ids {
            return Ok(false);
        }
        self.entries[index].collection_ids = next;
        self.entries[index].updated_at = now;
        Ok(true)
    }

    // MARK: - Collection mutations

    pub fn add_collection(
        &mut self,
        name: &str,
        color_hex: Option<&str>,
        now: DateTime<Utc>,
    ) -> Option<JournalCollection> {
        if collection_name_issue(name, None, &self.collections).is_some() {
            return None;
        }
        let collection = JournalCollection::new(
            Uuid::new_v4(),
            normalize_line(name),
            normalize_color_hex(color_hex),
            false,
            now,
            None,
        );
        self.collections.push(collection.clone());
        Some(collection)
    }

    pub fn update_collection(
        &mut self,
        id: Uuid,
        name: &str,
        color_hex: Option<&str>,
        now: DateTime<Utc>,
    ) -> bool {
        let Some(index) = self
            .collections
            .iter()
            .position(|collection| collection.id == id)
        else {
            return false;
        };
        if collection_name_issue(name, Some(id), &self.collections).is_some() {
            return false;
        }
        let normalized_name = normalize_line(name);
        let normalized_color = normalize_color_hex(color_hex);
        if normalized_name == self.collections[index].name
            && normalized_color == self.collections[index].color_hex
        {
            return false;
        }
        self.collections[index].name = normalized_name;
        self.collections[index].color_hex = normalized_color;
        self.collections[index].updated_at = now;
        true
    }

    pub fn archive_collection(&mut self, id: Uuid, archived: bool, now: DateTime<Utc>) -> bool {
        let Some(index) = self
            .collections
            .iter()
            .position(|collection| collection.id == id)
        else {
            return false;
        };
        if self.collections[index].is_archived == archived {
            return false;
        }
        self.collections[index].is_archived = archived;
        self.collections[index].updated_at = now;
        true
    }

    /// Deletes a collection. Entries owned by it move to the daily log of
    /// their creation date; references from other logs/collections are removed.
    pub fn delete_collection(&mut self, id: Uuid, now: DateTime<Utc>, offset_minutes: i32) -> bool {
        self.delete_collection_in_zone(id, now, &LocalTimeZone::fixed(offset_minutes))
    }

    pub fn delete_collection_in_zone(
        &mut self,
        id: Uuid,
        now: DateTime<Utc>,
        zone: &LocalTimeZone,
    ) -> bool {
        let Some(collection_index) = self
            .collections
            .iter()
            .position(|collection| collection.id == id)
        else {
            return false;
        };
        self.collections.remove(collection_index);
        for entry in &mut self.entries {
            if entry.location == (JournalEntryLocation::Collection { collection_id: id }) {
                let date = zone.local_date(&entry.created_at);
                entry.location = JournalEntryLocation::Daily { date };
                entry.updated_at = now;
            }
            entry
                .collection_ids
                .retain(|collection_id| *collection_id != id);
        }
        true
    }

    // MARK: - Reflection mutations

    pub fn save_daily_reflection(
        &mut self,
        date: LocalDate,
        text: &str,
        now: DateTime<Utc>,
    ) -> JournalSaveOutcome {
        let normalized = normalize_multiline(text);
        let existing_index = self
            .daily_reflections
            .iter()
            .position(|reflection| reflection.date == date);
        let existing_text = existing_index
            .map(|index| self.daily_reflections[index].text.as_str())
            .unwrap_or("");
        if normalized == existing_text {
            return JournalSaveOutcome::Unchanged;
        }
        if normalized.is_empty() {
            if let Some(index) = existing_index {
                self.daily_reflections.remove(index);
            }
        } else if let Some(index) = existing_index {
            self.daily_reflections[index].text = normalized;
            self.daily_reflections[index].updated_at = now;
        } else {
            self.daily_reflections
                .push(JournalDailyReflection::new(date, normalized, now));
        }
        JournalSaveOutcome::Saved
    }

    pub fn save_monthly_reflection(
        &mut self,
        month: JournalMonth,
        review: &str,
        next_focus: &str,
        now: DateTime<Utc>,
    ) -> JournalSaveOutcome {
        let normalized_review = normalize_multiline(review);
        let normalized_next = normalize_multiline(next_focus);
        let existing_index = self
            .monthly_reflections
            .iter()
            .position(|reflection| reflection.month == month);
        let existing_review = existing_index
            .map(|index| self.monthly_reflections[index].review.as_str())
            .unwrap_or("");
        let existing_next = existing_index
            .map(|index| self.monthly_reflections[index].next_focus.as_str())
            .unwrap_or("");
        if normalized_review == existing_review && normalized_next == existing_next {
            return JournalSaveOutcome::Unchanged;
        }
        if normalized_review.is_empty() && normalized_next.is_empty() {
            if let Some(index) = existing_index {
                if self.monthly_reflections[index].legacy_detail.is_some() {
                    // Clearing visible fields must never discard migrated
                    // history. Keep the record (and raw legacy payload) while
                    // allowing ordinary empty reflections to be removed.
                    self.monthly_reflections[index].review.clear();
                    self.monthly_reflections[index].next_focus.clear();
                    self.monthly_reflections[index].updated_at = now;
                } else {
                    self.monthly_reflections.remove(index);
                }
            }
        } else if let Some(index) = existing_index {
            self.monthly_reflections[index].review = normalized_review;
            self.monthly_reflections[index].next_focus = normalized_next;
            self.monthly_reflections[index].updated_at = now;
        } else {
            self.monthly_reflections.push(JournalMonthlyReflection::new(
                month,
                normalized_review,
                normalized_next,
                now,
                None,
            ));
        }
        JournalSaveOutcome::Saved
    }
}
