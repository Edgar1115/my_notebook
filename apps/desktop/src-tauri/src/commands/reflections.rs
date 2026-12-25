use crate::AppState;
use desktodo_contracts::{
    JournalSnapshot, ReflectionSaveStatus, ReflectionSaveView, SaveDailyReflectionRequest,
    SaveMonthlyReflectionRequest,
};
use desktodo_core::{normalize_multiline, JournalSaveOutcome, LocalDate};
use desktodo_storage_json::{DataMode, JournalSession, SessionError};
use std::path::Path;
use tauri::State;

fn reflection_status(outcome: JournalSaveOutcome) -> Result<ReflectionSaveStatus, SessionError> {
    match outcome {
        JournalSaveOutcome::Saved => Ok(ReflectionSaveStatus::Saved),
        JournalSaveOutcome::Unchanged => Ok(ReflectionSaveStatus::Unchanged),
        JournalSaveOutcome::Failed(message) => Err(SessionError::Rejected(message)),
    }
}

pub(crate) fn save_daily_reflection_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: SaveDailyReflectionRequest,
) -> Result<ReflectionSaveView, String> {
    let date = LocalDate::from_iso(&request.date)
        .filter(LocalDate::is_valid)
        .ok_or_else(|| "日期格式无效".to_string())?;
    let base_revision = request.base_revision;
    let expected_revision = request.expected_revision;
    let submitted = normalize_multiline(&request.text);
    let original = normalize_multiline(&request.original_text);
    session
        .write_with_snapshot(
            expected_revision,
            |store| {
                if base_revision > expected_revision {
                    return Err(SessionError::Rejected("基准版本无效".to_string()));
                }
                // An unchanged draft never overwrites a newer external value.
                if submitted == original {
                    return Ok(ReflectionSaveStatus::Unchanged);
                }
                let existing = store
                    .data()
                    .daily_reflection(date)
                    .map(|reflection| reflection.text.clone())
                    .unwrap_or_default();
                if existing == submitted {
                    return Ok(ReflectionSaveStatus::Unchanged);
                }
                if existing != original {
                    return Err(SessionError::Rejected(
                        "编辑冲突：日反思内容已被其他修改，草稿已保留，请重新载入后重试"
                            .to_string(),
                    ));
                }
                reflection_status(store.save_daily_reflection(date, &request.text))
            },
            |store, outcome| ReflectionSaveView {
                snapshot: JournalSnapshot::from_store_with_mode(store, data_directory, mode),
                outcome,
            },
        )
        .map_err(|error| error.to_string())
}

pub(crate) fn save_monthly_reflection_with(
    session: &JournalSession,
    data_directory: &Path,
    mode: DataMode,
    request: SaveMonthlyReflectionRequest,
) -> Result<ReflectionSaveView, String> {
    if !request.month.is_valid() {
        return Err("月份格式无效".to_string());
    }
    let base_revision = request.base_revision;
    let expected_revision = request.expected_revision;
    let original_review = normalize_multiline(&request.original_review);
    let original_next = normalize_multiline(&request.original_next_focus);
    let submitted_review = normalize_multiline(&request.review);
    let submitted_next = normalize_multiline(&request.next_focus);
    let review_modified = submitted_review != original_review;
    let next_modified = submitted_next != original_next;
    session
        .write_with_snapshot(
            expected_revision,
            |store| {
                if base_revision > expected_revision {
                    return Err(SessionError::Rejected("基准版本无效".to_string()));
                }
                if !review_modified && !next_modified {
                    return Ok(ReflectionSaveStatus::Unchanged);
                }
                let existing = store.data().monthly_reflection(request.month);
                let current_review = existing
                    .map(|reflection| reflection.review.clone())
                    .unwrap_or_default();
                let current_next = existing
                    .map(|reflection| reflection.next_focus.clone())
                    .unwrap_or_default();

                // Merge per field: fields the draft did not modify keep any
                // newer external value; modified fields reject a conflicting
                // external change instead of silently overwriting it.
                let effective_review = if !review_modified {
                    current_review.clone()
                } else if current_review == original_review || current_review == submitted_review {
                    submitted_review.clone()
                } else {
                    return Err(SessionError::Rejected(
                        "编辑冲突：月度反思的本月回顾已被其他修改，草稿已保留，请重新载入后重试"
                            .to_string(),
                    ));
                };
                let effective_next = if !next_modified {
                    current_next.clone()
                } else if current_next == original_next || current_next == submitted_next {
                    submitted_next.clone()
                } else {
                    return Err(SessionError::Rejected(
                        "编辑冲突：月度反思的下月重点已被其他修改，草稿已保留，请重新载入后重试"
                            .to_string(),
                    ));
                };
                if effective_review == current_review && effective_next == current_next {
                    return Ok(ReflectionSaveStatus::Unchanged);
                }
                reflection_status(store.save_monthly_reflection(
                    request.month,
                    &effective_review,
                    &effective_next,
                ))
            },
            |store, outcome| ReflectionSaveView {
                snapshot: JournalSnapshot::from_store_with_mode(store, data_directory, mode),
                outcome,
            },
        )
        .map_err(|error| error.to_string())
}

#[tauri::command]
pub fn save_daily_reflection(
    state: State<'_, AppState>,
    request: SaveDailyReflectionRequest,
) -> Result<ReflectionSaveView, String> {
    save_daily_reflection_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[tauri::command]
pub fn save_monthly_reflection(
    state: State<'_, AppState>,
    request: SaveMonthlyReflectionRequest,
) -> Result<ReflectionSaveView, String> {
    save_monthly_reflection_with(
        &state.session,
        &state.data_directory,
        state.data_mode,
        request,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::{TimeZone, Utc};
    use desktodo_core::JournalMonth;
    use desktodo_core::LocalTimeZone;
    use std::path::PathBuf;
    use std::sync::Arc;

    fn fixed_time() -> chrono::DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 12, 23, 12, 0, 0)
            .single()
            .unwrap()
    }

    fn open_session(path: &Path) -> JournalSession {
        let session = JournalSession::open(
            path,
            LocalTimeZone::fixed(480),
            Arc::new(fixed_time) as desktodo_storage_json::Clock,
            false,
        )
        .unwrap();
        session.load().unwrap();
        session
    }

    fn setup() -> (tempfile::TempDir, JournalSession, PathBuf, DataMode) {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        let session = open_session(&path);
        (directory, session, path, DataMode::Test)
    }

    fn snapshot(session: &JournalSession, directory: &Path, mode: DataMode) -> JournalSnapshot {
        session
            .snapshot(|store| JournalSnapshot::from_store_with_mode(store, directory, mode))
            .unwrap()
    }

    fn daily_request(
        expected_revision: u64,
        base_revision: u64,
        date: &str,
        text: &str,
        original_text: &str,
    ) -> SaveDailyReflectionRequest {
        SaveDailyReflectionRequest {
            expected_revision,
            base_revision,
            date: date.into(),
            text: text.into(),
            original_text: original_text.into(),
        }
    }

    fn monthly_request(
        expected_revision: u64,
        base_revision: u64,
        month: JournalMonth,
        review: &str,
        next_focus: &str,
        original_review: &str,
        original_next_focus: &str,
    ) -> SaveMonthlyReflectionRequest {
        SaveMonthlyReflectionRequest {
            expected_revision,
            base_revision,
            month,
            review: review.into(),
            next_focus: next_focus.into(),
            original_review: original_review.into(),
            original_next_focus: original_next_focus.into(),
        }
    }

    #[test]
    fn daily_reflection_saves_reports_unchanged_and_persists() {
        let (directory, session, path, mode) = setup();
        let revision = session.snapshot(|store| store.revision()).unwrap();
        let saved = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            daily_request(revision, revision, "2026-12-23", "  今天很专注  ", ""),
        )
        .unwrap();
        assert_eq!(saved.outcome, ReflectionSaveStatus::Saved);
        assert_eq!(saved.snapshot.revision, revision + 1);
        assert_eq!(saved.snapshot.daily_reflections[0].text, "今天很专注");

        let unchanged = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            daily_request(
                saved.snapshot.revision,
                saved.snapshot.revision,
                "2026-12-23",
                "今天很专注",
                "今天很专注",
            ),
        )
        .unwrap();
        assert_eq!(unchanged.outcome, ReflectionSaveStatus::Unchanged);
        assert_eq!(unchanged.snapshot.revision, saved.snapshot.revision);

        // Invalid date is rejected without touching the revision.
        let error = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            daily_request(
                unchanged.snapshot.revision,
                unchanged.snapshot.revision,
                "2026-02-30",
                "无效日期",
                "",
            ),
        )
        .unwrap_err();
        assert!(error.contains("日期格式无效"), "unexpected error: {error}");

        // Empting an ordinary reflection removes it and restores the previous
        // file format on disk.
        let cleared = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            daily_request(
                unchanged.snapshot.revision,
                unchanged.snapshot.revision,
                "2026-12-23",
                "   ",
                "今天很专注",
            ),
        )
        .unwrap();
        assert_eq!(cleared.outcome, ReflectionSaveStatus::Saved);
        assert!(cleared.snapshot.daily_reflections.is_empty());
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.contains("\"dailyReflections\""), "{text}");
        assert!(!text.contains("今天很专注"), "{text}");
    }

    #[test]
    fn daily_reflection_detects_same_field_conflict_and_allows_reload_retry() {
        let (directory, session, _path, mode) = setup();
        let first_revision = session.snapshot(|store| store.revision()).unwrap();
        let first = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            daily_request(first_revision, first_revision, "2026-12-23", "初稿", ""),
        )
        .unwrap();
        let draft_base = first.snapshot.revision;
        // Another writer saves the same reflection while the draft is open,
        // and then an unrelated entry raises the journal revision again.
        let external = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            daily_request(draft_base, draft_base, "2026-12-23", "外部修改", "初稿"),
        )
        .unwrap();
        assert_eq!(external.outcome, ReflectionSaveStatus::Saved);
        let unrelated_revision = session.snapshot(|store| store.revision()).unwrap();

        // The old draft submits against the latest revision but its baseline
        // still sees the same field changed externally: it must conflict, not
        // silently overwrite.
        let conflict = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            daily_request(
                unrelated_revision,
                draft_base,
                "2026-12-23",
                "我的草稿",
                "初稿",
            ),
        )
        .unwrap_err();
        assert!(conflict.contains("编辑冲突"), "{conflict}");
        let after_conflict = snapshot(&session, directory.path(), mode);
        assert_eq!(after_conflict.daily_reflections[0].text, "外部修改");

        // Submitting an unchanged draft must not overwrite the newer external
        // value, even against the latest revision.
        let untouched = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            daily_request(
                after_conflict.revision,
                draft_base,
                "2026-12-23",
                "初稿",
                "初稿",
            ),
        )
        .unwrap();
        assert_eq!(untouched.outcome, ReflectionSaveStatus::Unchanged);
        assert_eq!(untouched.snapshot.daily_reflections[0].text, "外部修改");

        // Reloading takes the new baseline while keeping the user's draft,
        // and the retry succeeds from the refreshed revision.
        let retried = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            daily_request(
                after_conflict.revision,
                after_conflict.revision,
                "2026-12-23",
                "我的草稿",
                "外部修改",
            ),
        )
        .unwrap();
        assert_eq!(retried.outcome, ReflectionSaveStatus::Saved);
        assert_eq!(retried.snapshot.daily_reflections[0].text, "我的草稿");
    }

    #[test]
    fn monthly_reflection_saves_both_fields_together_and_preserves_legacy() {
        let (directory, session, path, mode) = setup();
        let month = JournalMonth::new(2026, 12);
        let revision = session.snapshot(|store| store.revision()).unwrap();
        let saved = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            monthly_request(
                revision,
                revision,
                month,
                " 本月完成 ",
                " 下月早起 ",
                "",
                "",
            ),
        )
        .unwrap();
        assert_eq!(saved.outcome, ReflectionSaveStatus::Saved);
        assert_eq!(saved.snapshot.monthly_reflections.len(), 1);
        assert_eq!(saved.snapshot.monthly_reflections[0].review, "本月完成");
        assert_eq!(saved.snapshot.monthly_reflections[0].next_focus, "下月早起");

        // Clear both fields of an ordinary reflection: record removed.
        let cleared = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            monthly_request(
                saved.snapshot.revision,
                saved.snapshot.revision,
                month,
                "",
                "",
                "本月完成",
                "下月早起",
            ),
        )
        .unwrap();
        assert_eq!(cleared.outcome, ReflectionSaveStatus::Saved);
        assert!(cleared.snapshot.monthly_reflections.is_empty());
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(!text.contains("本月完成"), "{text}");

        let error = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            monthly_request(
                cleared.snapshot.revision,
                cleared.snapshot.revision,
                JournalMonth::new(2026, 13),
                "x",
                "",
                "",
                "",
            ),
        )
        .unwrap_err();
        assert!(error.contains("月份格式无效"), "unexpected error: {error}");
    }

    #[test]
    fn monthly_single_field_edits_preserve_other_field_and_merge_unrelated_changes() {
        let (directory, session, _path, mode) = setup();
        let month = JournalMonth::new(2026, 12);
        let revision = session.snapshot(|store| store.revision()).unwrap();
        let saved = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            monthly_request(revision, revision, month, "原回顾", "原重点", "", ""),
        )
        .unwrap();
        let base = saved.snapshot.revision;

        // Editing only review keeps the untouched next-focus field intact.
        let review_only = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            monthly_request(base, base, month, "新回顾", "原重点", "原回顾", "原重点"),
        )
        .unwrap();
        assert_eq!(review_only.outcome, ReflectionSaveStatus::Saved);
        assert_eq!(review_only.snapshot.monthly_reflections[0].review, "新回顾");
        assert_eq!(
            review_only.snapshot.monthly_reflections[0].next_focus,
            "原重点"
        );
        let base = review_only.snapshot.revision;

        // Only next-focus changes; review is preserved.
        let focus_only = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            monthly_request(base, base, month, "新回顾", "新重点", "新回顾", "原重点"),
        )
        .unwrap();
        assert_eq!(focus_only.snapshot.monthly_reflections[0].review, "新回顾");
        assert_eq!(
            focus_only.snapshot.monthly_reflections[0].next_focus,
            "新重点"
        );
        let base = focus_only.snapshot.revision;

        // An unrelated external edit to next-focus is preserved when the
        // draft only changed review.
        let external = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            monthly_request(base, base, month, "新回顾", "外部重点", "新回顾", "新重点"),
        )
        .unwrap();
        let merged = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            monthly_request(
                external.snapshot.revision,
                base,
                month,
                "仅改回顾草稿",
                "新重点",
                "新回顾",
                "新重点",
            ),
        )
        .unwrap();
        assert_eq!(merged.outcome, ReflectionSaveStatus::Saved);
        assert_eq!(
            merged.snapshot.monthly_reflections[0].review,
            "仅改回顾草稿"
        );
        assert_eq!(
            merged.snapshot.monthly_reflections[0].next_focus,
            "外部重点"
        );

        // Explicitly clearing the modified field is distinct from leaving it
        // untouched, and clearing one field keeps the other.
        let cleared_review = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            monthly_request(
                merged.snapshot.revision,
                merged.snapshot.revision,
                month,
                "",
                "外部重点",
                "仅改回顾草稿",
                "外部重点",
            ),
        )
        .unwrap();
        assert_eq!(cleared_review.outcome, ReflectionSaveStatus::Saved);
        assert_eq!(cleared_review.snapshot.monthly_reflections[0].review, "");
        assert_eq!(
            cleared_review.snapshot.monthly_reflections[0].next_focus,
            "外部重点"
        );
    }

    #[test]
    fn monthly_reflection_rejects_stale_revision_and_keeps_stored_legacy() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        let session = open_session(&path);
        let month = JournalMonth::new(2026, 12);
        let revision = session.snapshot(|store| store.revision()).unwrap();
        let first = save_monthly_reflection_with(
            &session,
            directory.path(),
            DataMode::Test,
            monthly_request(revision, revision, month, "初版", "重点", "", ""),
        )
        .unwrap();
        assert_eq!(first.outcome, ReflectionSaveStatus::Saved);
        let error = save_monthly_reflection_with(
            &session,
            directory.path(),
            DataMode::Test,
            monthly_request(
                revision,
                revision,
                month,
                "基于旧版本",
                "重点",
                "初版",
                "重点",
            ),
        )
        .unwrap_err();
        assert!(
            error.contains("版本") || error.contains("重新"),
            "unexpected error: {error}"
        );
        let after = snapshot(&session, directory.path(), DataMode::Test);
        assert_eq!(after.monthly_reflections[0].review, "初版");
    }

    #[test]
    fn monthly_same_field_conflict_keeps_external_value_and_legacy_detail() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        let fixture = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../../fixtures/journal/v1-full.json");
        std::fs::copy(&fixture, &path).unwrap();
        let session = open_session(&path);
        let month = JournalMonth::new(2026, 12);
        let initial = snapshot(&session, directory.path(), DataMode::Test);
        let stored = initial
            .monthly_reflections
            .iter()
            .find(|reflection| reflection.month == month)
            .unwrap()
            .clone();
        let legacy = stored.legacy_detail.clone().expect("fixture legacy detail");
        let base = initial.revision;

        // External edit to review while the draft is based on the fixture.
        let external = save_monthly_reflection_with(
            &session,
            directory.path(),
            DataMode::Test,
            monthly_request(
                base,
                base,
                month,
                "外部回顾",
                &stored.next_focus,
                &stored.review,
                &stored.next_focus,
            ),
        )
        .unwrap();
        assert_eq!(external.outcome, ReflectionSaveStatus::Saved);

        let conflict = save_monthly_reflection_with(
            &session,
            directory.path(),
            DataMode::Test,
            monthly_request(
                external.snapshot.revision,
                base,
                month,
                "我的回顾草稿",
                &stored.next_focus,
                &stored.review,
                &stored.next_focus,
            ),
        )
        .unwrap_err();
        assert!(conflict.contains("编辑冲突"), "{conflict}");
        let conflicted = snapshot(&session, directory.path(), DataMode::Test);
        assert_eq!(conflicted.monthly_reflections[0].review, "外部回顾");
        assert_eq!(
            conflicted.monthly_reflections[0].legacy_detail,
            Some(legacy.clone())
        );

        // Clearing the fields must retain the record and its original legacy
        // detail, and the state survives reopening the journal from disk.
        let cleared = save_monthly_reflection_with(
            &session,
            directory.path(),
            DataMode::Test,
            monthly_request(
                conflicted.revision,
                conflicted.revision,
                month,
                "",
                "",
                "外部回顾",
                &stored.next_focus,
            ),
        )
        .unwrap();
        assert_eq!(cleared.outcome, ReflectionSaveStatus::Saved);
        assert_eq!(cleared.snapshot.monthly_reflections.len(), 1);
        assert_eq!(cleared.snapshot.monthly_reflections[0].review, "");
        assert_eq!(cleared.snapshot.monthly_reflections[0].next_focus, "");
        assert_eq!(
            cleared.snapshot.monthly_reflections[0].legacy_detail,
            Some(legacy.clone())
        );
        drop(session);

        let reopened = open_session(&path);
        let reloaded = snapshot(&reopened, directory.path(), DataMode::Test);
        assert_eq!(reloaded.monthly_reflections.len(), 1);
        assert_eq!(reloaded.monthly_reflections[0].review, "");
        assert_eq!(reloaded.monthly_reflections[0].next_focus, "");
        assert_eq!(reloaded.monthly_reflections[0].legacy_detail, Some(legacy));
    }

    #[test]
    fn monthly_single_field_edits_survive_month_switch_and_restart() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        let session = open_session(&path);
        let december = JournalMonth::new(2026, 12);
        let january = JournalMonth::new(2027, 1);
        let revision = session.snapshot(|store| store.revision()).unwrap();
        let first = save_monthly_reflection_with(
            &session,
            directory.path(),
            DataMode::Test,
            monthly_request(
                revision,
                revision,
                december,
                "十二月回顾",
                "十二月重点",
                "",
                "",
            ),
        )
        .unwrap();
        let second = save_monthly_reflection_with(
            &session,
            directory.path(),
            DataMode::Test,
            monthly_request(
                first.snapshot.revision,
                first.snapshot.revision,
                january,
                "一月回顾",
                "一月重点",
                "",
                "",
            ),
        )
        .unwrap();

        // Edit only December review, preserving December next-focus.
        let dec_base = second.snapshot.revision;
        let edited_dec = save_monthly_reflection_with(
            &session,
            directory.path(),
            DataMode::Test,
            monthly_request(
                dec_base,
                dec_base,
                december,
                "十二月新回顾",
                "十二月重点",
                "十二月回顾",
                "十二月重点",
            ),
        )
        .unwrap();
        // Edit only January next-focus, preserving January review.
        let jan_base = edited_dec.snapshot.revision;
        let edited_jan = save_monthly_reflection_with(
            &session,
            directory.path(),
            DataMode::Test,
            monthly_request(
                jan_base,
                jan_base,
                january,
                "一月回顾",
                "一月新重点",
                "一月回顾",
                "一月重点",
            ),
        )
        .unwrap();
        assert_eq!(edited_jan.snapshot.monthly_reflections.len(), 2);

        // Restart: reopen from disk and confirm both months kept both fields.
        drop(session);
        let reopened = open_session(&path);
        let reloaded = snapshot(&reopened, directory.path(), DataMode::Test);
        let find = |month: JournalMonth| {
            reloaded
                .monthly_reflections
                .iter()
                .find(|reflection| reflection.month == month)
                .unwrap()
        };
        let dec = find(december);
        assert_eq!(dec.review, "十二月新回顾");
        assert_eq!(dec.next_focus, "十二月重点");
        let jan = find(january);
        assert_eq!(jan.review, "一月回顾");
        assert_eq!(jan.next_focus, "一月新重点");
    }
}
