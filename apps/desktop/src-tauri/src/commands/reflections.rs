use crate::AppState;
use desktodo_contracts::{
    JournalSnapshot, ReflectionSaveStatus, ReflectionSaveView, SaveDailyReflectionRequest,
    SaveMonthlyReflectionRequest,
};
use desktodo_core::{JournalSaveOutcome, LocalDate};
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
    session
        .write_with_snapshot(
            request.expected_revision,
            |store| reflection_status(store.save_daily_reflection(date, &request.text)),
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
    session
        .write_with_snapshot(
            request.expected_revision,
            |store| {
                reflection_status(store.save_monthly_reflection(
                    request.month,
                    &request.review,
                    &request.next_focus,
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
    use desktodo_contracts::{SaveDailyReflectionRequest, SaveMonthlyReflectionRequest};
    use desktodo_core::JournalMonth;
    use desktodo_core::LocalTimeZone;
    use std::path::PathBuf;
    use std::sync::Arc;

    fn fixed_time() -> chrono::DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 12, 23, 12, 0, 0)
            .single()
            .unwrap()
    }

    fn setup() -> (tempfile::TempDir, JournalSession, PathBuf, DataMode) {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        let session = JournalSession::open(
            &path,
            LocalTimeZone::fixed(480),
            Arc::new(fixed_time) as desktodo_storage_json::Clock,
            false,
        )
        .unwrap();
        session.load().unwrap();
        (directory, session, path, DataMode::Test)
    }

    #[test]
    fn daily_reflection_saves_reports_unchanged_and_persists() {
        let (directory, session, path, mode) = setup();
        let revision = session.snapshot(|store| store.revision()).unwrap();
        let saved = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            SaveDailyReflectionRequest {
                expected_revision: revision,
                date: "2026-12-23".into(),
                text: "  今天很专注  ".into(),
            },
        )
        .unwrap();
        assert_eq!(saved.outcome, ReflectionSaveStatus::Saved);
        assert_eq!(saved.snapshot.revision, revision + 1);
        assert_eq!(saved.snapshot.daily_reflections[0].text, "今天很专注");

        let unchanged = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            SaveDailyReflectionRequest {
                expected_revision: saved.snapshot.revision,
                date: "2026-12-23".into(),
                text: "今天很专注".into(),
            },
        )
        .unwrap();
        assert_eq!(unchanged.outcome, ReflectionSaveStatus::Unchanged);
        assert_eq!(unchanged.snapshot.revision, saved.snapshot.revision);

        // Invalid date is rejected without touching the revision.
        let error = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            SaveDailyReflectionRequest {
                expected_revision: unchanged.snapshot.revision,
                date: "2026-02-30".into(),
                text: "无效日期".into(),
            },
        )
        .unwrap_err();
        assert!(error.contains("日期格式无效"), "unexpected error: {error}");

        // Empting the reflection removes it and restores the previous file
        // format on disk.
        let cleared = save_daily_reflection_with(
            &session,
            directory.path(),
            mode,
            SaveDailyReflectionRequest {
                expected_revision: unchanged.snapshot.revision,
                date: "2026-12-23".into(),
                text: "   ".into(),
            },
        )
        .unwrap();
        assert_eq!(cleared.outcome, ReflectionSaveStatus::Saved);
        assert!(cleared.snapshot.daily_reflections.is_empty());
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.contains("\"dailyReflections\""), "{text}");
        assert!(!text.contains("今天很专注"), "{text}");
    }

    #[test]
    fn monthly_reflection_saves_both_fields_together_and_preserves_legacy() {
        let (directory, session, _path, mode) = setup();
        let month = JournalMonth::new(2026, 12);
        let revision = session.snapshot(|store| store.revision()).unwrap();
        let saved = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            SaveMonthlyReflectionRequest {
                expected_revision: revision,
                month,
                review: " 本月完成 ".into(),
                next_focus: " 下月早起 ".into(),
            },
        )
        .unwrap();
        assert_eq!(saved.outcome, ReflectionSaveStatus::Saved);
        assert_eq!(saved.snapshot.monthly_reflections.len(), 1);
        assert_eq!(saved.snapshot.monthly_reflections[0].review, "本月完成");
        assert_eq!(saved.snapshot.monthly_reflections[0].next_focus, "下月早起");

        // Clear both fields: record removed, outcome saved.
        let cleared = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            SaveMonthlyReflectionRequest {
                expected_revision: saved.snapshot.revision,
                month,
                review: String::new(),
                next_focus: String::new(),
            },
        )
        .unwrap();
        assert_eq!(cleared.outcome, ReflectionSaveStatus::Saved);
        assert!(cleared.snapshot.monthly_reflections.is_empty());

        let error = save_monthly_reflection_with(
            &session,
            directory.path(),
            mode,
            SaveMonthlyReflectionRequest {
                expected_revision: cleared.snapshot.revision,
                month: JournalMonth::new(2026, 13),
                review: "x".into(),
                next_focus: String::new(),
            },
        )
        .unwrap_err();
        assert!(error.contains("月份格式无效"), "unexpected error: {error}");
    }

    #[test]
    fn monthly_reflection_rejects_stale_revision_and_keeps_stored_legacy() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.json");
        let session = JournalSession::open(
            &path,
            LocalTimeZone::fixed(480),
            Arc::new(fixed_time) as desktodo_storage_json::Clock,
            false,
        )
        .unwrap();
        session.load().unwrap();
        let month = JournalMonth::new(2026, 12);
        let revision = session.snapshot(|store| store.revision()).unwrap();
        let first = save_monthly_reflection_with(
            &session,
            directory.path(),
            DataMode::Test,
            SaveMonthlyReflectionRequest {
                expected_revision: revision,
                month,
                review: "初版".into(),
                next_focus: "重点".into(),
            },
        )
        .unwrap();
        assert_eq!(first.outcome, ReflectionSaveStatus::Saved);
        let error = save_monthly_reflection_with(
            &session,
            directory.path(),
            DataMode::Test,
            SaveMonthlyReflectionRequest {
                expected_revision: revision,
                month,
                review: "基于旧版本".into(),
                next_focus: "重点".into(),
            },
        )
        .unwrap_err();
        assert!(
            error.contains("版本") || error.contains("重新"),
            "unexpected error: {error}"
        );
        let snapshot = session
            .snapshot(|store| {
                desktodo_contracts::JournalSnapshot::from_store_with_mode(
                    store,
                    directory.path(),
                    DataMode::Test,
                )
            })
            .unwrap();
        assert_eq!(snapshot.monthly_reflections[0].review, "初版");
    }
}
