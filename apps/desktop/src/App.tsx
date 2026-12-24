import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
} from "react";
import type {
  JournalSnapshot,
  MigrationReportView,
} from "@desktodo/contracts";
import { useAppearanceSettings } from "./app/appearance";
import { millisecondsUntilNextLocalMidnight } from "./app/dateRefresh";
import {
  dailyDraftScope,
  selectDraft,
  useJournalUiState,
  type JournalMode,
  type PrimaryTab,
} from "./app/uiState";
import { tauriJournalBridge, type JournalBridge } from "./bridge/journal";
import { DailyLog } from "./features/journal/DailyLog";
import type { Feedback, RapidLogSubmission } from "./features/journal/types";

const PRIMARY_TABS: { id: PrimaryTab; label: string }[] = [
  { id: "journal", label: "日志" },
  { id: "collections", label: "合集" },
  { id: "index", label: "索引" },
];

const JOURNAL_MODES: { id: JournalMode; label: string }[] = [
  { id: "daily", label: "日记" },
  { id: "monthly", label: "月日志" },
  { id: "future", label: "未来日志" },
];

const FOOTER_SUMMARY: Record<PrimaryTab, string> = {
  journal: "日志 · 快速记录 • 任务  ○ 事件  – 笔记",
  collections: "合集 · 引用同一条记录，不复制内容",
  index: "索引 · 自动汇总日志、合集与反思",
};

function errorMessage(error: unknown): string {
  if (typeof error === "string") return error;
  if (error instanceof Error) return error.message;
  return String(error);
}

function mastheadStatus(snapshot: JournalSnapshot, activeTab: PrimaryTab): string {
  if (activeTab === "collections") {
    const active = snapshot.collections.filter((collection) => !collection.isArchived).length;
    const archived = snapshot.collections.length - active;
    if (snapshot.collections.length === 0) return "还没有合集";
    return archived > 0 ? `${active} 个合集 · ${archived} 个已归档` : `${active} 个合集`;
  }
  if (activeTab === "index") {
    return "索引将在后续阶段迁移";
  }
  const todayEntries = snapshot.entries.filter(
    (entry) => entry.location.kind === "daily" && entry.location.date === snapshot.today.date,
  );
  const openTasks = todayEntries.filter(
    (entry) => entry.kind === "task" && entry.state === "open",
  ).length;
  if (todayEntries.length === 0) return "今天还没有记录";
  if (openTasks === 0) return `今天 ${todayEntries.length} 条记录 · 全部完成`;
  return `今天 ${todayEntries.length} 条记录 · ${openTasks} 项未完成`;
}

function PlaceholderPage({ title, message }: { title: string; message: string }) {
  return (
    <section className="page placeholder-page" aria-label={title}>
      <h2 className="page-title">{title}</h2>
      <p className="hint">{message}</p>
    </section>
  );
}

function uniqueStrings(values: string[]): string[] {
  return [...new Set(values.filter((value) => value.trim().length > 0))];
}

function SystemNotices({
  snapshot,
  startupReport,
}: {
  snapshot: JournalSnapshot;
  startupReport: MigrationReportView | null;
}) {
  const loadIssue = snapshot.loadIssue;
  const recovered = snapshot.loadState === "recoveredFromCorruption";
  const recoveredWithBackup = recovered && Boolean(snapshot.corruptBackupFileName);
  const loadIssueIsError = Boolean(loadIssue) && !recoveredWithBackup;

  const migrationIssues = uniqueStrings([
    ...(startupReport?.issues ?? []),
    ...(snapshot.migrationState?.issues ?? []),
  ]);
  const pendingSources = uniqueStrings([
    ...(startupReport?.pendingSources ?? []),
    ...(snapshot.migrationState?.pendingSources?.map((source) => source.fileName) ?? []),
  ]);
  const migrationError = startupReport?.error ?? null;
  const migrationBackups = uniqueStrings([
    ...(startupReport?.backups ?? []),
    ...(snapshot.migrationState?.sources.map((source) => source.backupFileName) ?? []),
  ]);
  const performed = startupReport?.performed ?? false;
  const hasMigrationProblems = Boolean(
    migrationError || migrationIssues.length > 0 || pendingSources.length > 0,
  );
  const showMigrationNotice =
    performed ||
    hasMigrationProblems ||
    Boolean(startupReport) ||
    Boolean(snapshot.migrationState);

  return (
    <>
      {loadIssue ? (
        <section
          className={`notice ${loadIssueIsError ? "notice-error" : "notice-info"}`}
          role={loadIssueIsError ? "alert" : "status"}
          aria-label="日志状态提示"
        >
          <p className="notice-text">{loadIssue}</p>
          {snapshot.corruptBackupFileName ? (
            <p className="notice-detail">
              损坏日志备份：{snapshot.corruptBackupFileName}
            </p>
          ) : null}
        </section>
      ) : null}

      {showMigrationNotice ? (
        <section
          className={`notice ${
            hasMigrationProblems ? "notice-error" : "notice-info"
          }`}
          role={hasMigrationProblems ? "alert" : "status"}
          aria-label="迁移报告"
        >
          <p className="notice-title">
            {migrationError
              ? "旧版数据迁移失败"
              : pendingSources.length > 0 || migrationIssues.length > 0
                ? "部分旧版数据迁移未完成"
                : "旧版数据迁移完成"}
          </p>
          {migrationError ? (
            <p className="notice-text">错误：{migrationError}</p>
          ) : null}
          {migrationIssues.map((issue) => (
            <p className="notice-text" key={issue}>
              {issue}
            </p>
          ))}
          {pendingSources.length > 0 ? (
            <p className="notice-detail">
              待迁移文件：{pendingSources.join("、")}
            </p>
          ) : null}
          {performed && !hasMigrationProblems ? (
            <p className="notice-text">
              导入待办 {startupReport?.importedTodos ?? 0} 条、日程{" "}
              {startupReport?.importedOccurrences ?? 0} 条、模板{" "}
              {startupReport?.importedTemplates ?? 0} 条、复盘{" "}
              {startupReport?.importedReviews ?? 0} 条
            </p>
          ) : null}
          {migrationBackups.length > 0 ? (
            <p className="notice-detail">迁移备份：{migrationBackups.join("、")}</p>
          ) : null}
          {!startupReport ? (
            <p className="notice-detail">日志中保留了旧版数据迁移记录。</p>
          ) : null}
        </section>
      ) : null}
    </>
  );
}

export function App({
  bridge = tauriJournalBridge,
}: {
  bridge?: JournalBridge;
}) {
  const { settings: appearance } = useAppearanceSettings();
  const [ui, dispatch] = useJournalUiState();
  const [snapshot, setSnapshot] = useState<JournalSnapshot | null>(null);
  const [startupReport, setStartupReport] = useState<MigrationReportView | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [feedback, setFeedback] = useState<Feedback | null>(null);
  const [busy, setBusy] = useState(false);
  const busyRef = useRef(busy);
  busyRef.current = busy;
  const lastTodayRef = useRef<string | null>(null);
  const scrollAreaRef = useRef<HTMLDivElement>(null);

  const activeTab = ui.primaryTab;
  const journalMode = ui.journalMode;
  const dailyDate = ui.dailyDate;
  const scrollKey =
    activeTab === "journal" ? `journal-${journalMode}` : activeTab;

  useEffect(() => {
    let active = true;
    bridge
      .loadSnapshot()
      .then((loaded) => {
        if (active) setSnapshot(loaded);
      })
      .catch((error: unknown) => {
        if (active) setLoadError(errorMessage(error));
      });
    bridge
      .loadStartupMigrationReport()
      .then((report) => {
        if (active) setStartupReport(report);
      })
      .catch(() => {
        // Startup reports are supplemental; snapshot/load errors surface elsewhere.
      });
    return () => {
      active = false;
    };
  }, [bridge]);

  useEffect(() => {
    if (!snapshot) return;
    const previousToday = lastTodayRef.current;
    if (!dailyDate) {
      dispatch({ type: "initializeToday", today: snapshot.today });
      lastTodayRef.current = snapshot.today.date;
      return;
    }
    if (previousToday && previousToday !== snapshot.today.date) {
      dispatch({
        type: "todayChanged",
        previousTodayDate: previousToday,
        today: snapshot.today,
      });
    }
    lastTodayRef.current = snapshot.today.date;
  }, [snapshot, dailyDate]);

  const resyncSnapshot = useCallback(async () => {
    try {
      const latest = await bridge.loadSnapshot();
      setSnapshot(latest);
    } catch {
      // Keep the previous snapshot and the visible error feedback.
    }
  }, [bridge]);

  const refreshCurrentDate = useCallback(async (): Promise<boolean> => {
    if (busyRef.current) return false;
    try {
      const latest = await bridge.loadSnapshot();
      setSnapshot(latest);
    } catch {
      // A background refresh must not replace the visible session with an error.
    }
    return true;
  }, [bridge]);

  useEffect(() => {
    if (!snapshot) return;
    let active = true;
    let timer: number | undefined;
    const schedule = (delay: number) => {
      timer = window.setTimeout(() => {
        void refreshCurrentDate().then((attempted) => {
          if (!active) return;
          if (attempted) {
            schedule(millisecondsUntilNextLocalMidnight(new Date()));
          } else {
            schedule(30000);
          }
        });
      }, delay);
    };
    schedule(millisecondsUntilNextLocalMidnight(new Date()));
    const handleFocus = () => {
      void refreshCurrentDate();
    };
    const handleVisibility = () => {
      if (document.visibilityState === "visible") void refreshCurrentDate();
    };
    window.addEventListener("focus", handleFocus);
    window.addEventListener("pageshow", handleFocus);
    document.addEventListener("visibilitychange", handleVisibility);
    return () => {
      active = false;
      if (timer !== undefined) window.clearTimeout(timer);
      window.removeEventListener("focus", handleFocus);
      window.removeEventListener("pageshow", handleFocus);
      document.removeEventListener("visibilitychange", handleVisibility);
    };
  }, [snapshot !== null, refreshCurrentDate]);

  useLayoutEffect(() => {
    const area = scrollAreaRef.current;
    if (!area) return;
    area.scrollTop = ui.scrollPositions[scrollKey] ?? 0;
  }, [scrollKey]);

  useEffect(() => {
    const handleKeyDown = (event: KeyboardEvent) => {
      if (!(event.metaKey || event.ctrlKey) || event.altKey || event.shiftKey) return;
      if (event.key === "1") {
        event.preventDefault();
        dispatch({ type: "setPrimaryTab", tab: "journal" });
      } else if (event.key === "2") {
        event.preventDefault();
        dispatch({ type: "setPrimaryTab", tab: "collections" });
      } else if (event.key === "3") {
        event.preventDefault();
        dispatch({ type: "setPrimaryTab", tab: "index" });
      }
    };
    window.addEventListener("keydown", handleKeyDown);
    return () => window.removeEventListener("keydown", handleKeyDown);
  }, []);

  async function retryLoad() {
    setLoadError(null);
    try {
      const loaded = await bridge.loadSnapshot();
      setSnapshot(loaded);
    } catch (error: unknown) {
      setLoadError(errorMessage(error));
    }
  }

  async function requestDate(date: string, offsetDays: number) {
    if (busy) return;
    setBusy(true);
    try {
      const next = await bridge.shiftLocalDate({ date, offsetDays });
      dispatch({ type: "setDailyDate", date: next });
      setFeedback(null);
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
    } finally {
      setBusy(false);
    }
  }

  async function handleAddRapid(input: RapidLogSubmission): Promise<boolean> {
    if (!snapshot || !dailyDate || busy) return false;
    const pageDate = dailyDate.date;
    const scope = dailyDraftScope(pageDate);
    setBusy(true);
    try {
      const next = await bridge.addRapidEntry({
        expectedRevision: snapshot.revision,
        pageDate,
        kind: input.kind,
        rawText: input.rawText,
        recordDate: input.recordDate,
      });
      setSnapshot(next);
      dispatch({
        type: "clearDraftIfSubmitted",
        scope,
        submittedText: input.rawText,
      });
      const targetDate =
        input.kind === "note" ? pageDate : (input.recordDate ?? pageDate);
      setFeedback(
        targetDate !== pageDate
          ? { tone: "info", text: `已记录到 ${targetDate}` }
          : null,
      );
      return true;
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
      await resyncSnapshot();
      return false;
    } finally {
      setBusy(false);
    }
  }

  async function handleToggleTask(entryId: string) {
    if (!snapshot || busy) return;
    setBusy(true);
    try {
      const next = await bridge.toggleTaskCompletion({
        expectedRevision: snapshot.revision,
        entryId,
      });
      setSnapshot(next);
      setFeedback(null);
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
      await resyncSnapshot();
    } finally {
      setBusy(false);
    }
  }

  async function handleDeleteEntry(entryId: string) {
    if (!snapshot || busy) return;
    setBusy(true);
    try {
      const next = await bridge.deleteEntry({
        expectedRevision: snapshot.revision,
        entryId,
      });
      setSnapshot(next);
      setFeedback(null);
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
      await resyncSnapshot();
    } finally {
      setBusy(false);
    }
  }

  async function handleProtectionAction() {
    if (!snapshot?.writeProtection || busy) return;
    setBusy(true);
    try {
      if (snapshot.writeProtection.canRetryMigration) {
        const outcome = await bridge.retryMigration();
        setSnapshot(outcome.snapshot);
        setStartupReport(outcome.report);
      } else {
        const next = await bridge.reloadJournal();
        setSnapshot(next);
      }
      setFeedback(null);
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
      await resyncSnapshot();
    } finally {
      setBusy(false);
    }
  }

  function changeScrollPosition() {
    const area = scrollAreaRef.current;
    if (!area) return;
    dispatch({
      type: "setScrollPosition",
      key: scrollKey,
      top: area.scrollTop,
    });
  }

  if (loadError) {
    return (
      <main className="app-shell app-shell-centered">
        <section className="state-card" role="alert">
          <h1>无法读取日志</h1>
          <p className="hint">{loadError}</p>
          <button type="button" className="pill-button prominent" onClick={retryLoad}>
            重试
          </button>
        </section>
      </main>
    );
  }

  if (!snapshot || !dailyDate) {
    return (
      <main className="app-shell app-shell-centered">
        <p className="state-text" role="status">
          正在读取日志…
        </p>
      </main>
    );
  }

  const [todayYear, todayMonth, todayDay] = snapshot.today.date.split("-");
  const dailyDraft = selectDraft(ui, dailyDraftScope(dailyDate.date));

  return (
    <main
      className="app-shell"
      data-appearance={appearance.mode}
      data-font-scale={Math.round(appearance.fontScale * 100)}
    >
      <header className="top-chrome">
        <div className="masthead">
          <span className="day-number" aria-hidden="true">
            {Number(todayDay)}
          </span>
          <div className="masthead-date">
            <span className="weekday">{snapshot.today.weekday}</span>
            <span className="month">
              {todayYear}年{Number(todayMonth)}月
            </span>
            <span className="masthead-status">
              <span className="status-dot" aria-hidden="true" />
              <span>{mastheadStatus(snapshot, activeTab)}</span>
            </span>
          </div>
        </div>

        <nav className="primary-tabs" aria-label="主导航">
          {PRIMARY_TABS.map((tab) => (
            <button
              key={tab.id}
              type="button"
              className={`primary-tab${activeTab === tab.id ? " active" : ""}`}
              aria-current={activeTab === tab.id ? "page" : undefined}
              onClick={() => dispatch({ type: "setPrimaryTab", tab: tab.id })}
            >
              {tab.label}
            </button>
          ))}
        </nav>
      </header>

      {snapshot.writeProtection ? (
        <section className="protection-banner" role="alert" aria-label="数据写保护提示">
          <p className="protection-message">
            {snapshot.writeProtection.title}：{snapshot.writeProtection.message}
          </p>
          <button
            type="button"
            className="pill-button prominent protection-action"
            disabled={busy}
            onClick={handleProtectionAction}
          >
            {snapshot.writeProtection.canRetryMigration ? "重新尝试迁移" : "重新载入"}
          </button>
        </section>
      ) : null}

      <SystemNotices snapshot={snapshot} startupReport={startupReport} />

      <div
        className="scroll-area"
        ref={scrollAreaRef}
        onScroll={changeScrollPosition}
      >
        {feedback && (activeTab !== "journal" || journalMode !== "daily") ? (
          <p
            className={`feedback feedback-${feedback.tone}`}
            role={feedback.tone === "error" ? "alert" : "status"}
          >
            {feedback.text}
          </p>
        ) : null}
        {activeTab === "journal" ? (
          <>
            <nav className="journal-tabs" aria-label="日志视图">
              {JOURNAL_MODES.map((mode) => (
                <button
                  key={mode.id}
                  type="button"
                  className={`pill-button journal-tab${journalMode === mode.id ? " active" : ""}`}
                  aria-pressed={journalMode === mode.id}
                  onClick={() => {
                    dispatch({ type: "setJournalMode", mode: mode.id });
                    setFeedback(null);
                  }}
                >
                  {mode.label}
                </button>
              ))}
            </nav>

            {journalMode === "daily" ? (
              <DailyLog
                snapshot={snapshot}
                dateView={dailyDate}
                draft={dailyDraft}
                onDraftChange={(patch) =>
                  dispatch({
                    type: "updateDraft",
                    scope: dailyDraftScope(dailyDate.date),
                    patch,
                  })
                }
                busy={busy}
                feedback={feedback}
                onShiftDate={(offsetDays) => void requestDate(dailyDate.date, offsetDays)}
                onSelectDate={(date) => void requestDate(date, 0)}
                onGoToday={() => void requestDate(snapshot.today.date, 0)}
                onSubmitRapid={handleAddRapid}
                onToggleTask={(entryId) => void handleToggleTask(entryId)}
                onDeleteEntry={(entryId) => void handleDeleteEntry(entryId)}
              />
            ) : journalMode === "monthly" ? (
              <PlaceholderPage title="月日志" message="月日志将在后续阶段迁移。" />
            ) : (
              <PlaceholderPage title="未来日志" message="未来日志将在后续阶段迁移。" />
            )}
          </>
        ) : activeTab === "collections" ? (
          <PlaceholderPage title="合集" message="合集将在后续阶段迁移。" />
        ) : (
          <PlaceholderPage title="索引" message="索引将在后续阶段迁移。" />
        )}
      </div>

      <footer className="app-footer">
        <span className="footer-summary">{FOOTER_SUMMARY[activeTab]}</span>
        <span className="footer-hint">⌘1 日志 · ⌘2 合集 · ⌘3 索引</span>
      </footer>
    </main>
  );
}
