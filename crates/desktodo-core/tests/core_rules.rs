use chrono::{TimeZone, Utc};
use desktodo_core::*;
use uuid::Uuid;

fn at(year: i32, month: u32, day: u32, hour: u32) -> chrono::DateTime<Utc> {
    Utc.with_ymd_and_hms(year, month, day, hour, 0, 0)
        .single()
        .unwrap()
}

fn empty() -> JournalData {
    JournalData::default()
}

#[test]
fn rapid_log_parser_matches_swift_rules() {
    let parse = |raw: &str| parse_rapid_log(raw, JournalEntryKind::Task);
    assert_eq!(
        parse("• 买牛奶"),
        Some(RapidLogInput {
            kind: JournalEntryKind::Task,
            text: "买牛奶".into()
        })
    );
    assert_eq!(
        parse("○ 开会"),
        Some(RapidLogInput {
            kind: JournalEntryKind::Event,
            text: "开会".into()
        })
    );
    assert_eq!(
        parse("– 一个想法"),
        Some(RapidLogInput {
            kind: JournalEntryKind::Note,
            text: "一个想法".into()
        })
    );
    assert_eq!(
        parse("•买牛奶"),
        Some(RapidLogInput {
            kind: JournalEntryKind::Task,
            text: "买牛奶".into()
        })
    );
    assert_eq!(
        parse("普通任务"),
        Some(RapidLogInput {
            kind: JournalEntryKind::Task,
            text: "普通任务".into()
        })
    );
    assert_eq!(
        parse("- [ ] 完成迁移"),
        Some(RapidLogInput {
            kind: JournalEntryKind::Task,
            text: "完成迁移".into()
        })
    );
    assert_eq!(
        parse("事件:  多  空格 "),
        Some(RapidLogInput {
            kind: JournalEntryKind::Event,
            text: "多 空格".into()
        })
    );
    assert_eq!(
        parse_rapid_log("普通笔记", JournalEntryKind::Note),
        Some(RapidLogInput {
            kind: JournalEntryKind::Note,
            text: "普通笔记".into()
        })
    );
    assert_eq!(parse("   "), None);
    assert_eq!(parse("•   "), None);
    assert_eq!(parse("•"), None);
}

#[test]
fn month_and_date_arithmetic_validation() {
    let month = JournalMonth::new(2026, 12);
    assert_eq!(month.iso(), "2026-12");
    assert_eq!(month.adding_months(1), JournalMonth::new(2027, 1));
    assert_eq!(month.adding_months(-11), JournalMonth::new(2026, 1));
    assert_eq!(month.day_count(), 31);
    assert_eq!(JournalMonth::new(2024, 2).day_count(), 29);
    assert_eq!(JournalMonth::from_iso("2026-12"), Some(month));
    assert_eq!(JournalMonth::from_iso("2026-13"), None);
    assert_eq!(
        LocalDate::from_iso("2026-12-23"),
        Some(LocalDate::new(2026, 12, 23))
    );
    assert_eq!(LocalDate::from_iso("2026-02-29"), None);
    assert_eq!(
        LocalDate::new(2024, 2, 29).adding_days(1),
        LocalDate::new(2024, 3, 1)
    );
    assert_eq!(
        JournalMonth::from_date(LocalDate::new(2026, 1, 5)),
        JournalMonth::new(2026, 1)
    );
}

#[test]
fn entries_states_migration_and_relations() {
    let mut journal = empty();
    let day1 = LocalDate::new(2026, 12, 23);
    let day2 = LocalDate::new(2026, 12, 24);
    let t0 = at(2026, 12, 23, 12);

    let task = journal
        .add_entry(
            JournalEntryKind::Task,
            "  写周报 ",
            JournalEntryLocation::Daily { date: day1 },
            &[],
            None,
            t0,
        )
        .unwrap();
    let event = journal
        .add_entry(
            JournalEntryKind::Event,
            "开会",
            JournalEntryLocation::Daily { date: day1 },
            &[],
            None,
            t0,
        )
        .unwrap();
    let note = journal
        .add_entry(
            JournalEntryKind::Note,
            "想法",
            JournalEntryLocation::Daily { date: day1 },
            &[],
            None,
            t0,
        )
        .unwrap();
    assert_eq!(task.text, "写周报");
    assert_eq!(
        journal
            .daily_entries(day1)
            .iter()
            .map(|e| e.id)
            .collect::<Vec<_>>(),
        vec![task.id, event.id, note.id]
    );
    assert!(journal
        .add_entry(
            JournalEntryKind::Task,
            "   ",
            JournalEntryLocation::Daily { date: day1 },
            &[],
            None,
            t0
        )
        .is_none());

    assert!(journal.toggle_task_completion(task.id, t0));
    assert_eq!(
        journal.entry(task.id).unwrap().state,
        JournalEntryState::Completed
    );
    assert!(journal.toggle_task_completion(task.id, t0));
    assert_eq!(
        journal.entry(task.id).unwrap().state,
        JournalEntryState::Open
    );
    assert!(!journal.toggle_task_completion(event.id, t0));
    assert!(!journal.cancel_entry(event.id, t0));
    assert!(!journal.cancel_entry(note.id, t0));
    assert!(journal.cancel_entry(task.id, t0));
    assert_eq!(
        journal.entry(task.id).unwrap().state,
        JournalEntryState::Cancelled
    );
    assert!(journal.reopen_entry(task.id, t0));
    assert_eq!(
        journal.entry(task.id).unwrap().state,
        JournalEntryState::Open
    );
    assert!(journal.set_task_state(task.id, JournalEntryState::Completed, t0));
    assert!(journal.reopen_entry(task.id, t0));
    assert!(!journal.set_task_state(task.id, JournalEntryState::Migrated, t0));

    // Task/event assignment only allows tasks pointing at actual events.
    assert!(journal.set_task_event(task.id, Some(event.id), t0));
    assert_eq!(journal.tasks_assigned_to_event(event.id)[0].id, task.id);
    assert!(!journal.set_task_event(note.id, Some(event.id), t0));
    assert!(!journal.set_task_event(task.id, Some(note.id), t0));
    assert!(!journal.set_task_event(task.id, Some(event.id), t0));
    assert!(journal
        .add_entry(
            JournalEntryKind::Note,
            "note",
            JournalEntryLocation::Daily { date: day1 },
            &[],
            Some(event.id),
            t0
        )
        .is_none());

    // Migration keeps the source, links both directions and carries event.
    let migrated = journal
        .migrate_entry(task.id, JournalEntryLocation::Daily { date: day2 }, t0)
        .unwrap();
    let source = journal.entry(task.id).unwrap();
    assert_eq!(source.state, JournalEntryState::Migrated);
    assert_eq!(source.migrated_to_id, Some(migrated.id));
    assert_eq!(migrated.migrated_from_id, Some(task.id));
    assert_eq!(migrated.event_id, Some(event.id));
    assert_eq!(
        migrated.location,
        JournalEntryLocation::Daily { date: day2 }
    );

    // Future destination marks the source scheduled (history), while its open
    // future target keeps the legal move/restore path.
    let future = journal
        .add_entry(
            JournalEntryKind::Task,
            "未来任务",
            JournalEntryLocation::Daily { date: day1 },
            &[],
            None,
            t0,
        )
        .unwrap();
    let future_dest = JournalEntryLocation::Future {
        month: JournalMonth::new(2027, 1),
    };
    let target = journal
        .migrate_entry(future.id, future_dest.clone(), t0)
        .unwrap();
    assert_eq!(
        journal.entry(future.id).unwrap().state,
        JournalEntryState::Scheduled
    );
    assert_eq!(
        journal.entry(future.id).unwrap().migrated_to_id,
        Some(target.id)
    );
    assert_eq!(target.location, future_dest);
    assert!(!journal.move_entry(future.id, JournalEntryLocation::Daily { date: day2 }, t0));
    assert_eq!(
        journal.entry(future.id).unwrap().state,
        JournalEntryState::Scheduled
    );
    assert!(journal.move_entry(target.id, JournalEntryLocation::Daily { date: day2 }, t0));
    assert_eq!(
        journal.entry(target.id).unwrap().state,
        JournalEntryState::Open
    );
    assert_eq!(
        journal.entry(target.id).unwrap().migrated_from_id,
        Some(future.id)
    );

    // Deleting an event detaches assigned tasks.
    let another = journal
        .add_entry(
            JournalEntryKind::Task,
            "归属任务",
            JournalEntryLocation::Daily { date: day1 },
            &[],
            Some(event.id),
            t0,
        )
        .unwrap();
    assert!(journal.delete_entry(event.id, t0));
    assert_eq!(journal.entry(another.id).unwrap().event_id, None);

    // Changing an event to another kind also detaches assigned tasks.
    let event2 = journal
        .add_entry(
            JournalEntryKind::Event,
            "事件二",
            JournalEntryLocation::Daily { date: day1 },
            &[],
            None,
            t0,
        )
        .unwrap();
    let assigned = journal
        .add_entry(
            JournalEntryKind::Task,
            "任务二",
            JournalEntryLocation::Daily { date: day1 },
            &[],
            Some(event2.id),
            t0,
        )
        .unwrap();
    assert!(journal.update_entry(event2.id, None, Some(JournalEntryKind::Note), t0));
    assert_eq!(journal.entry(assigned.id).unwrap().event_id, None);
    assert_eq!(
        journal.entry(event2.id).unwrap().state,
        JournalEntryState::Open
    );
}

#[test]
fn migration_history_cannot_be_reactivated_and_chains_preserve_links() {
    let mut journal = empty();
    let day = LocalDate::new(2026, 12, 23);
    let future = JournalEntryLocation::Future {
        month: JournalMonth::new(2027, 1),
    };
    let monthly = JournalEntryLocation::Monthly {
        month: JournalMonth::new(2027, 2),
    };
    let t0 = at(2026, 12, 23, 12);

    let source = journal
        .add_entry(
            JournalEntryKind::Task,
            "连续迁移",
            JournalEntryLocation::Daily { date: day },
            &[],
            None,
            t0,
        )
        .unwrap();
    let first = journal
        .migrate_entry(source.id, future.clone(), t0)
        .unwrap();
    assert_eq!(
        journal.entry(source.id).unwrap().state,
        JournalEntryState::Scheduled
    );
    assert_eq!(
        journal.entry(source.id).unwrap().migrated_to_id,
        Some(first.id)
    );

    // Consecutive migration is allowed on the open target. Every earlier link
    // stays intact, and duplicate migration of a history record cannot
    // overwrite the existing target link.
    let second = journal
        .migrate_entry(first.id, monthly.clone(), t0)
        .unwrap();
    assert_eq!(
        journal.entry(source.id).unwrap().migrated_to_id,
        Some(first.id)
    );
    assert_eq!(
        journal.entry(first.id).unwrap().migrated_from_id,
        Some(source.id)
    );
    assert_eq!(
        journal.entry(first.id).unwrap().migrated_to_id,
        Some(second.id)
    );
    assert_eq!(
        journal.entry(first.id).unwrap().state,
        JournalEntryState::Migrated
    );
    assert_eq!(
        journal.entry(second.id).unwrap().migrated_from_id,
        Some(first.id)
    );
    assert_eq!(journal.entry(second.id).unwrap().migrated_to_id, None);
    assert!(journal.entry(second.id).unwrap().is_open_task());

    for history_id in [source.id, first.id] {
        assert!(journal
            .migrate_entry(history_id, future.clone(), t0)
            .is_none());
        assert!(!journal.move_entry(history_id, JournalEntryLocation::Daily { date: day }, t0));
        assert!(!journal.reopen_entry(history_id, t0));
        assert!(!journal.cancel_entry(history_id, t0));
        assert!(!journal.toggle_task_completion(history_id, t0));
        assert!(!journal.set_task_state(history_id, JournalEntryState::Open, t0));
    }
    assert_eq!(
        journal.entry(source.id).unwrap().migrated_to_id,
        Some(first.id)
    );
    assert_eq!(
        journal.entry(first.id).unwrap().migrated_to_id,
        Some(second.id)
    );

    // A historical file may contain an `open` record that already has a
    // migratedToId. It must not count as an open task or become active via
    // move/reopen/migrate; the in-memory record itself is left untouched.
    let history_id = Uuid::new_v4();
    journal.entries.push(JournalEntry::new(
        history_id,
        JournalEntryKind::Task,
        JournalEntryState::Open,
        "历史遗留开放迁移记录",
        JournalEntryLocation::Daily { date: day },
        Vec::new(),
        None,
        t0,
        None,
        None,
        Some(second.id),
        None,
    ));
    let legacy = journal.entry(history_id).unwrap().clone();
    assert!(!legacy.is_open_task());
    assert!(legacy.is_migration_history());
    assert!(journal
        .open_tasks(&JournalEntryLocation::Daily { date: day })
        .is_empty());
    assert!(journal
        .migrate_entry(history_id, future.clone(), t0)
        .is_none());
    assert!(!journal.move_entry(history_id, monthly.clone(), t0));
    assert!(!journal.reopen_entry(history_id, t0));
    assert!(!journal.toggle_task_completion(history_id, t0));
    assert_eq!(journal.entry(history_id).unwrap(), &legacy);

    // A future-log task moved without migration can still move back and reopens.
    let movable = journal
        .add_entry(
            JournalEntryKind::Task,
            "普通未来任务",
            JournalEntryLocation::Daily { date: day },
            &[],
            None,
            t0,
        )
        .unwrap();
    assert!(journal.move_entry(movable.id, future.clone(), t0));
    assert_eq!(
        journal.entry(movable.id).unwrap().state,
        JournalEntryState::Scheduled
    );
    assert_eq!(journal.entry(movable.id).unwrap().migrated_to_id, None);
    assert!(journal.move_entry(movable.id, JournalEntryLocation::Daily { date: day }, t0));
    assert_eq!(
        journal.entry(movable.id).unwrap().state,
        JournalEntryState::Open
    );
}

#[test]
fn collections_references_and_deletion_rules() {
    let mut journal = empty();
    let t0 = at(2026, 12, 23, 12);
    let reading = journal
        .add_collection("  阅读 ", Some("#b4690e"), t0)
        .unwrap();
    assert_eq!(reading.name, "阅读");
    assert_eq!(reading.color_hex.as_deref(), Some("#B4690E"));
    assert!(journal.add_collection("阅读", None, t0).is_none());
    assert!(journal.add_collection("   ", None, t0).is_none());
    let project = journal.add_collection("项目", None, t0).unwrap();
    assert!(journal
        .update_collection(project.id, "阅读", None, t0)
        .eq(&false));
    assert!(journal.update_collection(project.id, "项目二", Some("bad"), t0));
    assert_eq!(journal.collection(project.id).unwrap().color_hex, None);

    let day = LocalDate::new(2026, 12, 23);
    let note = journal
        .add_entry(
            JournalEntryKind::Note,
            "参考",
            JournalEntryLocation::Daily { date: day },
            &[reading.id, reading.id, reading.id],
            None,
            t0,
        )
        .unwrap();
    assert_eq!(note.collection_ids, vec![reading.id]);
    let owned = journal
        .add_entry(
            JournalEntryKind::Note,
            "合集条目",
            JournalEntryLocation::Collection {
                collection_id: reading.id,
            },
            &[reading.id, project.id],
            None,
            t0,
        )
        .unwrap();
    assert_eq!(owned.collection_ids, vec![project.id]);
    assert_eq!(
        journal
            .collection_entries(reading.id)
            .iter()
            .map(|e| e.id)
            .collect::<Vec<_>>(),
        vec![note.id, owned.id]
    );
    assert!(!journal.add_entry_to_collection(note.id, reading.id, t0));
    assert!(journal.add_entry_to_collection(note.id, project.id, t0));
    assert!(journal.remove_entry_from_collection(note.id, project.id, t0));
    assert!(!journal.remove_entry_from_collection(note.id, project.id, t0));

    assert!(journal.archive_collection(project.id, true, t0));
    assert!(journal
        .add_entry(
            JournalEntryKind::Note,
            "归档引用",
            JournalEntryLocation::Daily { date: day },
            &[project.id],
            None,
            t0,
        )
        .is_none());
    let owned_archived = journal
        .add_entry(
            JournalEntryKind::Note,
            "归档合集内",
            JournalEntryLocation::Collection {
                collection_id: project.id,
            },
            &[],
            None,
            t0,
        )
        .unwrap();
    assert!(journal.delete_collection(reading.id, t0, 0));
    assert!(journal.collection(reading.id).is_none());
    let moved = journal.entry(owned.id).unwrap();
    assert_eq!(moved.location, JournalEntryLocation::Daily { date: day });
    assert_eq!(moved.collection_ids, vec![project.id]);
    assert!(journal.entry(note.id).unwrap().collection_ids.is_empty());
    assert!(journal.entry(owned_archived.id).is_some());
}

#[test]
fn reflections_index_and_search_match_swift_rules() {
    let mut journal = empty();
    let day = LocalDate::new(2026, 12, 23);
    let month = JournalMonth::new(2026, 12);
    let t0 = at(2026, 12, 23, 12);
    assert_eq!(
        journal.save_daily_reflection(day, " 今天很专注 \n", t0),
        JournalSaveOutcome::Saved
    );
    assert_eq!(
        journal.save_daily_reflection(day, "今天很专注", t0),
        JournalSaveOutcome::Unchanged
    );
    assert_eq!(
        journal.save_daily_reflection(day, "   ", t0),
        JournalSaveOutcome::Saved
    );
    assert!(journal.daily_reflection(day).is_none());
    assert_eq!(
        journal.save_daily_reflection(day, "今天很专注", t0),
        JournalSaveOutcome::Saved
    );

    assert_eq!(
        journal.save_monthly_reflection(month, "本月完成", "下月早起", t0),
        JournalSaveOutcome::Saved
    );
    assert_eq!(
        journal.save_monthly_reflection(month, " 本月完成 ", "下月早起", t0),
        JournalSaveOutcome::Unchanged
    );
    assert_eq!(
        journal.save_monthly_reflection(month, "", "下月早起", t0),
        JournalSaveOutcome::Saved
    );
    assert_eq!(journal.monthly_reflections.len(), 1);
    assert_eq!(
        journal.save_monthly_reflection(month, "", "", t0),
        JournalSaveOutcome::Saved
    );
    assert!(journal.monthly_reflections.is_empty());

    let event = journal
        .add_entry(
            JournalEntryKind::Event,
            "项目启动会",
            JournalEntryLocation::Daily { date: day },
            &[],
            None,
            t0,
        )
        .unwrap();
    let task = journal
        .add_entry(
            JournalEntryKind::Task,
            "准备答辩 PPT",
            JournalEntryLocation::Daily { date: day },
            &[],
            None,
            t0,
        )
        .unwrap();
    assert!(journal.set_task_event(task.id, Some(event.id), t0));
    assert!(journal.toggle_task_completion(task.id, t0));
    journal.save_monthly_reflection(month, "月度复盘内容", "继续验证", t0);

    let items = journal.index_items("", 0);
    assert!(items
        .iter()
        .any(|item| item.id == format!("entry-{}", task.id.to_string().to_uppercase())));
    let task_item = items
        .iter()
        .find(|item| item.entry_id == Some(task.id))
        .unwrap();
    assert!(task_item.detail.contains("归属事件：项目启动会"));
    assert_eq!(task_item.target, JournalIndexTarget::Daily(day));
    assert_eq!(items.iter().filter(|item| item.is_reflection).count(), 2);
    let event_search = journal.index_items("项目启动会", 0);
    assert!(event_search
        .iter()
        .any(|item| item.entry_id == Some(task.id)));
    let monthly_search = journal.index_items("月度复盘内容", 0);
    assert_eq!(monthly_search.len(), 1);
    assert_eq!(monthly_search[0].target, JournalIndexTarget::Monthly(month));
    assert!(journal.index_items("不存在的关键字", 0).is_empty());
}

#[test]
fn monthly_open_task_query_only_includes_daily_tasks_in_the_month() {
    let mut journal = JournalData::default();
    let now = Utc
        .with_ymd_and_hms(2026, 12, 23, 12, 0, 0)
        .single()
        .unwrap();
    let day = |d| LocalDate::new(2026, 12, d);
    let monthly = JournalMonth::new(2026, 12);
    let daily_open = journal
        .add_entry(
            JournalEntryKind::Task,
            "daily open",
            JournalEntryLocation::Daily { date: day(22) },
            &[],
            None,
            now,
        )
        .unwrap();
    let daily_done = journal
        .add_entry(
            JournalEntryKind::Task,
            "daily done",
            JournalEntryLocation::Daily { date: day(23) },
            &[],
            None,
            now,
        )
        .unwrap();
    assert!(journal.toggle_task_completion(daily_done.id, now));
    let monthly_open = journal
        .add_entry(
            JournalEntryKind::Task,
            "monthly open",
            JournalEntryLocation::Monthly { month: monthly },
            &[],
            None,
            now,
        )
        .unwrap();
    let future_open = journal
        .add_entry(
            JournalEntryKind::Task,
            "future open",
            JournalEntryLocation::Future { month: monthly },
            &[],
            None,
            now,
        )
        .unwrap();
    let other_month = journal
        .add_entry(
            JournalEntryKind::Task,
            "other month",
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 11, 30),
            },
            &[],
            None,
            now,
        )
        .unwrap();
    let ids: Vec<_> = journal
        .open_tasks_in_month(monthly)
        .into_iter()
        .map(|entry| entry.id)
        .collect();
    assert_eq!(ids, vec![daily_open.id]);
    assert!(!ids.contains(&daily_done.id));
    assert!(!ids.contains(&monthly_open.id));
    assert!(!ids.contains(&future_open.id));
    assert!(!ids.contains(&other_month.id));
}

#[test]
fn entry_collection_reference_edits_are_atomic_and_preserve_archived_history() {
    let mut journal = JournalData::default();
    let now = Utc
        .with_ymd_and_hms(2026, 12, 23, 12, 0, 0)
        .single()
        .unwrap();
    let first = journal.add_collection("第一", None, now).unwrap();
    let second = journal.add_collection("第二", None, now).unwrap();
    let archived = journal.add_collection("归档", None, now).unwrap();
    let entry = journal
        .add_entry(
            JournalEntryKind::Task,
            "跨合集记录",
            JournalEntryLocation::Daily {
                date: LocalDate::new(2026, 12, 23),
            },
            &[first.id, archived.id],
            None,
            now,
        )
        .unwrap();
    assert!(journal.archive_collection(archived.id, true, now));
    assert_eq!(
        journal.set_entry_collections(entry.id, &[second.id], now),
        Ok(true)
    );
    let updated = journal.entry(entry.id).unwrap();
    assert_eq!(updated.collection_ids, vec![archived.id, second.id]);
    assert_eq!(
        journal.set_entry_collections(entry.id, &[second.id], now),
        Ok(false),
        "repeating the same active set is a no-op"
    );
    let before = journal.clone();
    assert_eq!(
        journal.set_entry_collections(entry.id, &[second.id, Uuid::new_v4()], now),
        Err("合集不存在".to_string())
    );
    assert_eq!(
        journal, before,
        "an invalid target rolls back the whole edit"
    );
    assert_eq!(
        journal.set_entry_collections(entry.id, &[archived.id], now),
        Err("已归档合集不能新增引用".to_string())
    );
    assert_eq!(journal, before);

    let owned = journal
        .add_entry(
            JournalEntryKind::Note,
            "合集自有条目",
            JournalEntryLocation::Collection {
                collection_id: first.id,
            },
            &[],
            None,
            now,
        )
        .unwrap();
    assert_eq!(
        journal.set_entry_collections(owned.id, &[first.id], now),
        Ok(false),
        "owner collection is implicit, not a reference"
    );
    assert_eq!(
        journal.set_entry_collections(owned.id, &[second.id], now),
        Ok(true)
    );
    assert_eq!(
        journal.entry(owned.id).unwrap().collection_ids,
        vec![second.id]
    );
    assert!(journal.delete_collection(first.id, now, 480));
    let moved = journal.entry(owned.id).unwrap();
    assert_eq!(
        moved.location,
        JournalEntryLocation::Daily {
            date: LocalDate::new(2026, 12, 23)
        }
    );
    assert_eq!(moved.collection_ids, vec![second.id]);
}

#[test]
fn migration_history_type_changes_and_target_deletion_cannot_reactivate_tasks() {
    let mut journal = empty();
    let day = LocalDate::new(2026, 12, 23);
    let future = JournalEntryLocation::Future {
        month: JournalMonth::new(2027, 1),
    };
    let t0 = at(2026, 12, 23, 12);

    let source = journal
        .add_entry(
            JournalEntryKind::Task,
            "迁移历史来源",
            JournalEntryLocation::Daily { date: day },
            &[],
            None,
            t0,
        )
        .unwrap();
    let target = journal
        .migrate_entry(source.id, future.clone(), t0)
        .unwrap();
    assert_eq!(
        journal.entry(source.id).unwrap().state,
        JournalEntryState::Scheduled
    );

    // Changing the type of a migration source must never reset it to open or
    // detach it from the chain. Text edits remain allowed.
    assert!(!journal.update_entry(source.id, None, Some(JournalEntryKind::Note), t0));
    assert!(!journal.update_entry(source.id, None, Some(JournalEntryKind::Task), t0));
    let source_before = journal.entry(source.id).unwrap().clone();
    assert_eq!(
        source_before.state,
        JournalEntryState::Scheduled,
        "rejected type change keeps history state and links"
    );
    assert_eq!(source_before.migrated_to_id, Some(target.id));
    assert!(journal.update_entry(source.id, Some("历史文字"), None, t0));
    assert_eq!(journal.entry(source.id).unwrap().text, "历史文字");

    // The open migration target is still an active task, but its type is
    // part of the migration chain and cannot be converted either.
    assert!(!journal.update_entry(target.id, None, Some(JournalEntryKind::Note), t0));
    assert_eq!(
        journal.entry(target.id).unwrap().kind,
        JournalEntryKind::Task
    );
    assert_eq!(
        journal.entry(target.id).unwrap().migrated_from_id,
        Some(source.id)
    );

    // Deleting the target detaches the source but leaves it as historical
    // (Migrated), never as an active/scheduled task that could be reopened,
    // moved, migrated again, or converted into an open task.
    assert!(journal.delete_entry(target.id, t0));
    let detached = journal.entry(source.id).unwrap().clone();
    assert_eq!(detached.migrated_to_id, None);
    assert_eq!(detached.state, JournalEntryState::Migrated);
    assert!(detached.is_migration_history());
    assert!(!detached.is_open_task());
    assert!(!journal.update_entry(source.id, None, Some(JournalEntryKind::Note), t0));
    assert!(!journal.update_entry(source.id, None, Some(JournalEntryKind::Task), t0));
    assert!(!journal.move_entry(source.id, JournalEntryLocation::Daily { date: day }, t0));
    assert!(!journal.reopen_entry(source.id, t0));
    assert!(!journal.cancel_entry(source.id, t0));
    assert!(journal
        .migrate_entry(source.id, future.clone(), t0)
        .is_none());
    assert_eq!(
        journal.entry(source.id).unwrap().state,
        JournalEntryState::Migrated
    );

    // A Future Log task that was only moved (no migration links) stays a
    // legitimate task and may still change type after being moved back.
    let movable = journal
        .add_entry(
            JournalEntryKind::Task,
            "合法未来任务",
            JournalEntryLocation::Daily { date: day },
            &[],
            None,
            t0,
        )
        .unwrap();
    assert!(journal.move_entry(movable.id, future.clone(), t0));
    assert_eq!(
        journal.entry(movable.id).unwrap().state,
        JournalEntryState::Scheduled
    );
    assert_eq!(journal.entry(movable.id).unwrap().migrated_to_id, None);
    assert!(journal.move_entry(movable.id, JournalEntryLocation::Daily { date: day }, t0));
    assert!(journal.update_entry(movable.id, None, Some(JournalEntryKind::Note), t0));
    assert_eq!(
        journal.entry(movable.id).unwrap().kind,
        JournalEntryKind::Note
    );
    assert_eq!(
        journal.entry(movable.id).unwrap().state,
        JournalEntryState::Open
    );
}

#[test]
fn deleting_event_unbinds_assigned_tasks_without_removing_tasks() {
    let mut journal = empty();
    let day = LocalDate::new(2026, 12, 23);
    let t0 = at(2026, 12, 23, 12);
    let event = journal
        .add_entry(
            JournalEntryKind::Event,
            "启动会",
            JournalEntryLocation::Daily { date: day },
            &[],
            None,
            t0,
        )
        .unwrap();
    let task = journal
        .add_entry(
            JournalEntryKind::Task,
            "准备材料",
            JournalEntryLocation::Daily { date: day },
            &[],
            Some(event.id),
            t0,
        )
        .unwrap();
    let note = journal
        .add_entry(
            JournalEntryKind::Note,
            "会议笔记",
            JournalEntryLocation::Daily { date: day },
            &[],
            None,
            t0,
        )
        .unwrap();
    assert!(journal.delete_entry(event.id, t0));
    let remaining_task = journal.entry(task.id).unwrap();
    assert_eq!(remaining_task.event_id, None);
    assert_eq!(
        remaining_task.location,
        JournalEntryLocation::Daily { date: day }
    );
    assert_eq!(remaining_task.state, JournalEntryState::Open);
    assert!(journal.entry(note.id).is_some());
    assert!(journal.entry(event.id).is_none());
}

#[test]
fn event_assignment_respects_migration_history_and_scheduled_tasks() {
    let mut journal = empty();
    let day = LocalDate::new(2026, 12, 23);
    let next_day = LocalDate::new(2026, 12, 24);
    let future = JournalEntryLocation::Future {
        month: JournalMonth::new(2027, 1),
    };
    let t0 = at(2026, 12, 23, 12);
    let event = journal
        .add_entry(
            JournalEntryKind::Event,
            "启动会",
            JournalEntryLocation::Daily { date: day },
            &[],
            None,
            t0,
        )
        .unwrap();
    let scheduled = journal
        .add_entry(
            JournalEntryKind::Task,
            "合法未来任务",
            JournalEntryLocation::Daily { date: day },
            &[],
            None,
            t0,
        )
        .unwrap();
    assert!(journal.move_entry(scheduled.id, future.clone(), t0));
    assert_eq!(
        journal.entry(scheduled.id).unwrap().state,
        JournalEntryState::Scheduled
    );
    // A scheduled task without migration links is still an ordinary planned
    // task and keeps its state when assigned to an event.
    assert!(journal.set_task_event(scheduled.id, Some(event.id), t0));
    let scheduled = journal.entry(scheduled.id).unwrap();
    assert_eq!(scheduled.event_id, Some(event.id));
    assert_eq!(scheduled.state, JournalEntryState::Scheduled);
    assert_eq!(scheduled.migrated_to_id, None);
    assert_eq!(scheduled.migrated_from_id, None);

    let migrated = journal
        .add_entry(
            JournalEntryKind::Task,
            "已迁移任务",
            JournalEntryLocation::Daily { date: day },
            &[],
            None,
            t0,
        )
        .unwrap();
    let target = journal
        .migrate_entry(
            migrated.id,
            JournalEntryLocation::Daily { date: next_day },
            t0,
        )
        .unwrap();
    // The open migration target keeps its bidirectional link and may still be
    // assigned an event.
    assert!(journal.set_task_event(target.id, Some(event.id), t0));
    let target_after = journal.entry(target.id).unwrap();
    assert_eq!(target_after.event_id, Some(event.id));
    assert_eq!(target_after.migrated_from_id, Some(migrated.id));
    assert_eq!(target_after.state, JournalEntryState::Open);
    assert_eq!(
        journal.entry(migrated.id).unwrap().migrated_to_id,
        Some(target.id)
    );
    // The migration history source cannot be assigned an event.
    assert!(!journal.set_task_event(migrated.id, Some(event.id), t0));
    assert_eq!(journal.entry(migrated.id).unwrap().event_id, None);
    assert_eq!(
        journal.entry(migrated.id).unwrap().state,
        JournalEntryState::Migrated
    );
}

#[test]
fn editing_monthly_reflection_preserves_legacy_detail() {
    let mut journal = empty();
    let month = JournalMonth::new(2026, 12);
    let t0 = at(2026, 12, 23, 12);
    let legacy = JournalLegacyDetail::new(
        "weekly-plans.json",
        "旧版周复盘摘要",
        Some("{\"week\":1}".to_string()),
    );
    journal
        .monthly_reflections
        .push(JournalMonthlyReflection::new(
            month,
            "旧版复盘",
            "",
            t0,
            Some(legacy.clone()),
        ));
    assert_eq!(
        journal.save_monthly_reflection(month, "新版回顾", "新版重点", t0),
        JournalSaveOutcome::Saved
    );
    let saved = journal.monthly_reflection(month).unwrap();
    assert_eq!(saved.review, "新版回顾");
    assert_eq!(saved.next_focus, "新版重点");
    assert_eq!(saved.legacy_detail, Some(legacy.clone()));
    // Editing back to the stored text is a no-op and keeps the legacy record.
    assert_eq!(
        journal.save_monthly_reflection(month, "新版回顾", "新版重点", t0),
        JournalSaveOutcome::Unchanged
    );
    assert!(journal
        .monthly_reflection(month)
        .unwrap()
        .legacy_detail
        .is_some());
    // Clearing visible fields keeps migrated history and its raw payload.
    assert_eq!(
        journal.save_monthly_reflection(month, "", "", t0),
        JournalSaveOutcome::Saved
    );
    let cleared = journal.monthly_reflection(month).unwrap();
    assert_eq!(cleared.review, "");
    assert_eq!(cleared.next_focus, "");
    assert_eq!(cleared.legacy_detail, Some(legacy));
    // An ordinary empty reflection can still be removed.
    let ordinary_month = JournalMonth::new(2027, 1);
    assert_eq!(
        journal.save_monthly_reflection(ordinary_month, "普通回顾", "", t0),
        JournalSaveOutcome::Saved
    );
    assert_eq!(
        journal.save_monthly_reflection(ordinary_month, "", "", t0),
        JournalSaveOutcome::Saved
    );
    assert!(journal.monthly_reflection(ordinary_month).is_none());
}
