use chrono::{Datelike, Local, Offset};
use desktodo_core::*;
use serde_json::json;
use uuid::Uuid;

fn ts(raw: &str) -> chrono::DateTime<chrono::Utc> {
    parse_timestamp(raw).unwrap()
}

fn date(year: i32, month: u32, day: u32) -> LocalDate {
    LocalDate::new(year, month, day)
}

#[test]
fn named_zone_offsets_follow_iana_dst_transitions() {
    let new_york = LocalTimeZone::named("America/New_York").unwrap();
    assert_eq!(
        new_york.offset_minutes_at(&ts("2026-01-15T12:00:00.000Z")),
        -300
    );
    assert_eq!(
        new_york.offset_minutes_at(&ts("2026-07-01T12:00:00.000Z")),
        -240
    );
    assert_eq!(
        new_york.offset_minutes_at(&ts("2026-03-08T06:59:59.000Z")),
        -300
    );
    assert_eq!(
        new_york.offset_minutes_at(&ts("2026-03-08T07:00:00.000Z")),
        -240
    );
    assert_eq!(
        new_york.offset_minutes_at(&ts("2026-11-01T05:59:59.000Z")),
        -240
    );
    assert_eq!(
        new_york.offset_minutes_at(&ts("2026-11-01T06:00:00.000Z")),
        -300
    );

    let berlin = LocalTimeZone::named("Europe/Berlin").unwrap();
    assert_eq!(
        berlin.offset_minutes_at(&ts("2026-03-29T00:59:59.000Z")),
        60
    );
    assert_eq!(
        berlin.offset_minutes_at(&ts("2026-03-29T01:00:00.000Z")),
        120
    );
    assert_eq!(
        berlin.offset_minutes_at(&ts("2026-10-25T00:59:59.000Z")),
        120
    );
    assert_eq!(
        berlin.offset_minutes_at(&ts("2026-10-25T01:00:00.000Z")),
        60
    );

    let sydney = LocalTimeZone::named("Australia/Sydney").unwrap();
    assert_eq!(
        sydney.offset_minutes_at(&ts("2026-04-04T15:59:59.000Z")),
        660
    );
    assert_eq!(
        sydney.offset_minutes_at(&ts("2026-04-04T16:00:00.000Z")),
        600
    );
    assert_eq!(
        sydney.offset_minutes_at(&ts("2026-10-03T15:59:59.000Z")),
        600
    );
    assert_eq!(
        sydney.offset_minutes_at(&ts("2026-10-03T16:00:00.000Z")),
        660
    );

    assert!(LocalTimeZone::named("Not/AZone").is_err());
}

#[test]
fn local_date_handles_midnight_cross_day_and_dst_boundaries() {
    let shanghai = LocalTimeZone::named("Asia/Shanghai").unwrap();
    assert_eq!(
        shanghai.offset_minutes_at(&ts("2026-12-31T16:00:00.000Z")),
        480
    );
    assert_eq!(
        shanghai.local_date(&ts("2026-12-31T15:59:59.000Z")),
        date(2026, 12, 31)
    );
    assert_eq!(
        shanghai.local_date(&ts("2026-12-31T16:00:00.000Z")),
        date(2027, 1, 1)
    );

    let new_york = LocalTimeZone::named("America/New_York").unwrap();
    assert_eq!(
        new_york.local_date(&ts("2026-01-15T04:59:59.000Z")),
        date(2026, 1, 14)
    );
    assert_eq!(
        new_york.local_date(&ts("2026-01-15T05:00:00.000Z")),
        date(2026, 1, 15)
    );
    // 2026-07-01T04:30Z is 00:30 EDT, while a fixed UTC-5 offset would still
    // place it on June 30.
    assert_eq!(
        new_york.local_date(&ts("2026-07-01T04:30:00.000Z")),
        date(2026, 7, 1)
    );
    assert_eq!(
        LocalDate::from_timestamp(&ts("2026-07-01T04:30:00.000Z"), -300),
        date(2026, 6, 30)
    );
    // Spring-forward: 23:59:59 EDT on March 8 is still March 8; midnight is
    // March 9 after the offset changed from UTC-5 to UTC-4.
    assert_eq!(
        new_york.local_date(&ts("2026-03-09T03:59:59.000Z")),
        date(2026, 3, 8)
    );
    assert_eq!(
        new_york.local_date(&ts("2026-03-09T04:00:00.000Z")),
        date(2026, 3, 9)
    );
    // Fall-back: midnight after returning to UTC-5.
    assert_eq!(
        new_york.local_date(&ts("2026-11-02T04:59:59.000Z")),
        date(2026, 11, 1)
    );
    assert_eq!(
        new_york.local_date(&ts("2026-11-02T05:00:00.000Z")),
        date(2026, 11, 2)
    );

    let berlin = LocalTimeZone::named("Europe/Berlin").unwrap();
    assert_eq!(
        berlin.local_date(&ts("2026-03-28T22:59:59.000Z")),
        date(2026, 3, 28)
    );
    assert_eq!(
        berlin.local_date(&ts("2026-03-28T23:00:00.000Z")),
        date(2026, 3, 29)
    );
}

#[test]
fn system_zone_matches_operating_system_rules_at_instant() {
    let instant = ts("2026-12-23T12:34:56.000Z");
    let system = LocalTimeZone::system();
    let expected = instant.with_timezone(&Local);
    assert_eq!(
        system.local_date(&instant),
        LocalDate::new(expected.year(), expected.month(), expected.day())
    );
    assert_eq!(
        system.offset_minutes_at(&instant),
        expected.offset().fix().local_minus_utc() / 60
    );
}

#[test]
fn legacy_todos_and_month_helpers_use_zone_rules_not_fixed_offsets() {
    let payload = json!({
        "version": 1,
        "items": [
            {
                "id": "aaaaaaaa-0000-4000-8000-000000000001",
                "title": "夏令时待办",
                "isDone": false,
                "createdAt": "2026-07-01T04:30:00.000Z"
            },
            {
                "id": "aaaaaaaa-0000-4000-8000-000000000002",
                "title": "跨日完成",
                "isDone": true,
                "createdAt": "2026-03-08T06:30:00.000Z",
                "completedAt": "2026-03-09T03:30:00.000Z"
            }
        ]
    });
    let bytes = serde_json::to_vec(&payload).unwrap();
    let new_york = LocalTimeZone::named("America/New_York").unwrap();

    let mut journal = JournalData::default();
    let result = decode_legacy_todos_in_zone(
        &bytes,
        &mut journal,
        ts("2026-12-23T12:00:00.000Z"),
        &new_york,
    )
    .unwrap();
    assert_eq!(result.imported_todos, 2);
    let summer = journal
        .entries
        .iter()
        .find(|entry| entry.text == "夏令时待办")
        .unwrap();
    assert_eq!(
        summer.location,
        JournalEntryLocation::Daily {
            date: date(2026, 7, 1)
        }
    );
    let summary = &summer.legacy_detail.as_ref().unwrap().summary;
    assert!(summary.contains("创建于 2026-07-01"), "{summary}");

    let completed = journal
        .entries
        .iter()
        .find(|entry| entry.text == "跨日完成")
        .unwrap();
    assert_eq!(
        completed.location,
        JournalEntryLocation::Daily {
            date: date(2026, 3, 8)
        }
    );
    let summary = &completed.legacy_detail.as_ref().unwrap().summary;
    assert!(summary.contains("创建于 2026-03-08"), "{summary}");
    assert!(summary.contains("完成于 2026-03-08"), "{summary}");

    // The legacy fixed-offset API keeps its original semantics.
    let mut fixed_journal = JournalData::default();
    decode_legacy_todos(
        &bytes,
        &mut fixed_journal,
        ts("2026-12-23T12:00:00.000Z"),
        -300,
    )
    .unwrap();
    let fixed_summer = fixed_journal
        .entries
        .iter()
        .find(|entry| entry.text == "夏令时待办")
        .unwrap();
    assert_eq!(
        fixed_summer.location,
        JournalEntryLocation::Daily {
            date: date(2026, 6, 30)
        }
    );

    let midnight = ts("2026-07-01T04:30:00.000Z");
    assert!(timestamp_in_month_in_zone(
        &midnight,
        JournalMonth::new(2026, 7),
        &new_york
    ));
    assert!(!timestamp_in_month(
        &midnight,
        JournalMonth::new(2026, 7),
        -300
    ));
}

#[test]
fn collection_index_and_delete_use_zone_converted_dates() {
    let created = ts("2026-07-01T04:30:00.000Z");
    let collection_id = Uuid::parse_str("11111111-1111-4111-8111-111111111111").unwrap();
    let entry_id = Uuid::parse_str("44444444-4444-4444-8444-444444444444").unwrap();
    let now = ts("2026-12-23T12:00:00.000Z");
    let new_york = LocalTimeZone::named("America/New_York").unwrap();

    let mut data = JournalData::default();
    data.collections.push(JournalCollection::new(
        collection_id,
        "合集",
        None,
        false,
        created,
        Some(created),
    ));
    data.entries.push(JournalEntry::new(
        entry_id,
        JournalEntryKind::Note,
        JournalEntryState::Open,
        "合集笔记",
        JournalEntryLocation::Collection { collection_id },
        vec![collection_id],
        None,
        created,
        Some(created),
        None,
        None,
        None,
    ));

    let index = data.index_items_in_zone("", &new_york);
    let item = index
        .iter()
        .find(|item| item.entry_id == Some(entry_id))
        .unwrap();
    assert_eq!(item.month, JournalMonth::new(2026, 7));
    let fixed_index = data.index_items("", -300);
    let fixed_item = fixed_index
        .iter()
        .find(|item| item.entry_id == Some(entry_id))
        .unwrap();
    assert_eq!(fixed_item.month, JournalMonth::new(2026, 6));

    let mut zoned = data.clone();
    assert!(zoned.delete_collection_in_zone(collection_id, now, &new_york));
    let moved = zoned.entry(entry_id).unwrap();
    assert_eq!(
        moved.location,
        JournalEntryLocation::Daily {
            date: date(2026, 7, 1)
        }
    );
    assert_eq!(moved.updated_at, now);
    assert!(moved.collection_ids.is_empty());

    let mut fixed = data;
    assert!(fixed.delete_collection(collection_id, now, -300));
    assert_eq!(
        fixed.entry(entry_id).unwrap().location,
        JournalEntryLocation::Daily {
            date: date(2026, 6, 30)
        }
    );
}
