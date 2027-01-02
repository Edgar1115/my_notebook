import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
} from "react";
import { DESKTOP_COMMANDS } from "@desktodo/contracts";
import type {
  DesktopSettingsView,
  EntryDestination,
  IndexTargetView,
  JournalMonth,
  JournalSnapshot,
  LocalDateView,
  MigrationReportView,
  TaskActionOptionsRequest,
  TaskActionOptionsView,
} from "@desktodo/contracts";
import { AppearanceSettingsDialog } from "./app/AppearanceSettingsDialog";
import {
  DesktopSettingsArbiter,
  type DesktopAppearancePatch,
} from "./app/desktopSettingsOrder";
import { isTauriRuntime } from "./app/desktopRuntime";
import {
  FONT_SCALE,
  clampFontScale,
  useAppearanceSettings,
  type AppearanceMode,
} from "./app/appearance";
import {
  BACKGROUND_REFRESH_RETRY_MS,
  millisecondsUntilNextLocalMidnight,
} from "./app/dateRefresh";
import { shouldApplySnapshot } from "./app/snapshotOrder";
import {
  collectionDetailScrollKey,
  collectionDraftScope,
  collectionsListScrollKey,
  dailyDraftScope,
  futureDraftScope,
  monthFromDate,
  monthKey,
  monthlyDraftScope,
  selectDraft,
  useJournalUiState,
  type JournalMode,
  type PrimaryTab,
  type RapidDraft,
} from "./app/uiState";
import { tauriJournalBridge, type JournalBridge } from "./bridge/journal";
import { Collections } from "./features/journal/Collections";
import { DailyLog } from "./features/journal/DailyLog";
import { FutureLog } from "./features/journal/FutureLog";
import { IndexPage } from "./features/journal/IndexPage";
import { MonthlyLog } from "./features/journal/MonthlyLog";
import type {
  Feedback,
  JournalActions,
  RapidLogSubmission,
} from "./features/journal/types";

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

const ASYNC_SCROLL_KEYS = new Set(["journal-monthly", "journal-future", "index"]);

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
    const indexableCount =
      snapshot.entries.length +
      snapshot.dailyReflections.filter((reflection) => reflection.text.length > 0).length +
      snapshot.monthlyReflections.filter(
        (reflection) =>
          reflection.review.length > 0 || reflection.nextFocus.length > 0,
      ).length;
    return indexableCount === 0
      ? "还没有可索引的记录"
      : `自动汇总 ${indexableCount} 条记录`;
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

function uniqueStrings(values: string[]): string[] {
  return [...new Set(values.filter((value) => value.trim().length > 0))];
}

function normalizeSingleLine(raw: string): string {
  return raw.split(/\s+/).filter(Boolean).join(" ");
}

function rapidNoticeParts(
  snapshot: JournalSnapshot,
  collectionIds: string[],
  eventId: string | null,
  excludeCollectionId?: string | null,
): string[] {
  const parts: string[] = [];
  for (const collectionId of new Set(collectionIds)) {
    if (collectionId === excludeCollectionId) continue;
    const collection = snapshot.collections.find(
      (item) => item.id === collectionId,
    );
    if (collection) parts.push(`已加入合集「${collection.name}」`);
  }
  if (eventId) {
    const event = snapshot.entries.find(
      (entry) => entry.id === eventId && entry.kind === "event",
    );
    if (event) parts.push(`已归属事件「${event.text}」`);
  }
  return parts;
}

function noticeFeedback(parts: string[]): Feedback | null {
  return parts.length > 0 ? { tone: "info", text: parts.join(" · ") } : null;
}

function sameIdSet(lhs: string[], rhs: string[]): boolean {
  if (lhs.length !== rhs.length) return false;
  const left = [...lhs].sort();
  const right = [...rhs].sort();
  return left.every((id, index) => id === right[index]);
}

const ENTRY_EDIT_CONFLICT =
  "编辑冲突：条目内容已被其他修改，草稿已保留，请重新载入后重试";
const ENTRY_MISSING_CONFLICT =
  "编辑冲突：条目不存在或已被删除，草稿已保留，请重新载入";
const COLLECTION_EDIT_CONFLICT =
  "编辑冲突：合集引用已被其他修改，草稿已保留，请重新载入后重试";
const COLLECTION_RENAME_CONFLICT =
  "编辑冲突：合集名称已被其他修改，草稿已保留，请重新载入后重试";
const COLLECTION_MISSING_CONFLICT =
  "编辑冲突：合集不存在或已被删除，草稿已保留，请重新载入";

function MastheadEmblem() {
  return (
    <svg
      className="masthead-emblem"
      viewBox="0 0 80 80"
      aria-hidden="true"
      focusable="false"
    >
      <circle cx="40" cy="40" r="36" />
      <circle cx="40" cy="40" r="31" strokeDasharray="1 2.5" />
      <path d="M40 8v7M22 14l4 6M58 14l-4 6M9 32l7 2M71 32l-7 2" />
      <path d="M20 50c7-3 14-3 20 0 6-3 13-3 20 0v12c-7-3-14-3-20 0-6-3-13-3-20 0V50Z" />
      <path d="M40 50v12M25 54c4-1.5 8-1.5 11 0M25 58c4-1.5 8-1.5 11 0M44 54c3-1.5 7-1.5 11 0M44 58c3-1.5 7-1.5 11 0" />
      <path d="M45 46c4-12 10-21 19-29-2 11-6 21-14 29M45 46l-3 4M50 37l4 1M54 31l4 1M58 25l3 1" />
      <path d="M40 17l2.5 2.5L40 22l-2.5-2.5L40 17Z" />
    </svg>
  );
}

function SystemNotices({
  snapshot,
  startupReport,
  canRetryMigration,
  busy,
  onRetryMigration,
}: {
  snapshot: JournalSnapshot;
  startupReport: MigrationReportView | null;
  canRetryMigration: boolean;
  busy: boolean;
  onRetryMigration: () => void;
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
          {canRetryMigration && !snapshot.writeProtection ? (
            <div className="notice-actions">
              <button
                type="button"
                className="pill-button prominent"
                disabled={busy}
                onClick={onRetryMigration}
              >
                重新尝试迁移
              </button>
            </div>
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
  const { settings: appearance, update: updateAppearanceSettings } =
    useAppearanceSettings();
  const appearanceRef = useRef(appearance);
  appearanceRef.current = appearance;
  const desktopArbiterRef = useRef<DesktopSettingsArbiter | null>(null);
  if (!desktopArbiterRef.current) {
    desktopArbiterRef.current = new DesktopSettingsArbiter();
  }
  const desktopArbiter = desktopArbiterRef.current;
  const [pinned, setPinned] = useState(false);
  const [trayAvailable, setTrayAvailable] = useState(true);
  const [settingsError, setSettingsError] = useState<string | null>(null);
  const [appearanceDialogOpen, setAppearanceDialogOpen] = useState(false);
  const appearanceDialogOpenRef = useRef(appearanceDialogOpen);
  appearanceDialogOpenRef.current = appearanceDialogOpen;
  const [rapidFocusSignal, setRapidFocusSignal] = useState(0);
  const [ui, dispatch] = useJournalUiState();
  const uiRef = useRef(ui);
  uiRef.current = ui;
  const [snapshot, setSnapshot] = useState<JournalSnapshot | null>(null);
  const [startupReport, setStartupReport] = useState<MigrationReportView | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [feedback, setFeedback] = useState<Feedback | null>(null);
  const [busy, setBusy] = useState(false);
  const busyRef = useRef(busy);
  busyRef.current = busy;
  const snapshotRef = useRef<JournalSnapshot | null>(snapshot);
  snapshotRef.current = snapshot;
  const lastTodayRef = useRef<string | null>(null);
  const scrollAreaRef = useRef<HTMLDivElement>(null);
  const contentRef = useRef<HTMLDivElement>(null);
  const scrollPositionsRef = useRef(ui.scrollPositions);
  scrollPositionsRef.current = ui.scrollPositions;
  const [contentReadyKey, setContentReadyKey] = useState<string | null>(null);
  const restoringRef = useRef<{ key: string; target: number } | null>(null);
  const programmaticTopRef = useRef<number | null>(null);
  const requestSeqRef = useRef(0);
  const appliedSeqRef = useRef(0);

  const syncResolvedDesktopSettings = useCallback(() => {
    const resolved = desktopArbiter.resolve();
    if (!resolved) return;
    const { view } = resolved;
    setPinned(Boolean(view.pinned));
    setTrayAvailable(Boolean(view.trayAvailable));
    setSettingsError(view.settingsError ?? null);
    updateAppearanceSettings({
      fontScale: view.fontScale,
      mode: view.appearance,
    });
  }, [desktopArbiter, updateAppearanceSettings]);

  const applyDesktopSettings = useCallback(
    (view: DesktopSettingsView) => {
      desktopArbiter.accept(view);
      syncResolvedDesktopSettings();
    },
    [desktopArbiter, syncResolvedDesktopSettings],
  );

  const persistAppearance = useCallback(
    async (patch: DesktopAppearancePatch) => {
      if (typeof bridge.updateAppearance !== "function") {
        updateAppearanceSettings({
          fontScale: patch.fontScale,
          mode: patch.appearance,
        });
        return;
      }
      const request = desktopArbiter.beginAppearance(patch);
      if (desktopArbiter.resolve()) {
        syncResolvedDesktopSettings();
      } else {
        updateAppearanceSettings({
          fontScale: patch.fontScale,
          mode: patch.appearance,
        });
      }
      try {
        const view = await bridge.updateAppearance({
          fontScale: patch.fontScale ?? null,
          appearance: patch.appearance ?? null,
        });
        desktopArbiter.accept(view);
        desktopArbiter.settleAppearance(request.token);
        syncResolvedDesktopSettings();
      } catch (error: unknown) {
        const latest = desktopArbiter.settleAppearance(request.token);
        syncResolvedDesktopSettings();
        if (latest) {
          setFeedback({
            tone: "error",
            text: `外观设置保存失败：${errorMessage(error)}`,
          });
        }
      }
    },
    [
      bridge,
      desktopArbiter,
      syncResolvedDesktopSettings,
      updateAppearanceSettings,
    ],
  );

  const changeFontScale = useCallback(
    (next: number) => {
      const normalized = clampFontScale(next);
      void persistAppearance({ fontScale: normalized });
    },
    [persistAppearance],
  );

  const changeFontScaleBy = useCallback(
    (delta: number) => {
      const current =
        desktopArbiter.resolve()?.view.fontScale ?? appearanceRef.current.fontScale;
      changeFontScale(current + delta);
    },
    [changeFontScale, desktopArbiter],
  );

  const resetFontScale = useCallback(() => {
    changeFontScale(FONT_SCALE.defaultValue);
  }, [changeFontScale]);

  const changeAppearanceMode = useCallback(
    (mode: AppearanceMode) => {
      void persistAppearance({ appearance: mode });
    },
    [persistAppearance],
  );

  const togglePin = useCallback(async () => {
    if (typeof bridge.setAlwaysOnTop !== "function") {
      setPinned((current) => !current);
      return;
    }
    const request = desktopArbiter.beginPinToggle();
    if (desktopArbiter.resolve()) {
      syncResolvedDesktopSettings();
    } else {
      setPinned(request.pinned);
    }
    try {
      const view = await bridge.setAlwaysOnTop({ pinned: request.pinned });
      desktopArbiter.accept(view);
      desktopArbiter.settlePin(request.token);
      syncResolvedDesktopSettings();
    } catch (error: unknown) {
      const latest = desktopArbiter.settlePin(request.token);
      syncResolvedDesktopSettings();
      if (latest) {
        setFeedback({ tone: "error", text: errorMessage(error) });
      }
    }
  }, [bridge, desktopArbiter, syncResolvedDesktopSettings]);

  const hideMainWindow = useCallback(() => {
    if (typeof bridge.hideMainWindow !== "function") return;
    void Promise.resolve(bridge.hideMainWindow()).catch(() => {
      // Hiding keeps the process alive; a rejected invoke must not crash UI.
    });
  }, [bridge]);

  const quitApplication = useCallback(() => {
    if (typeof bridge.quitApp !== "function") return;
    void Promise.resolve(bridge.quitApp()).catch((error: unknown) => {
      setFeedback({ tone: "error", text: errorMessage(error) });
    });
  }, [bridge]);

  const resetWindowSize = useCallback(async () => {
    if (typeof bridge.resetWindowSize !== "function") return;
    try {
      const view = await bridge.resetWindowSize();
      applyDesktopSettings(view);
    } catch (error: unknown) {
      setFeedback({
        tone: "error",
        text: `恢复默认窗口大小失败：${errorMessage(error)}`,
      });
    }
  }, [bridge, applyDesktopSettings]);

  const resetWindowPosition = useCallback(async () => {
    if (typeof bridge.resetWindowPosition !== "function") return;
    try {
      const view = await bridge.resetWindowPosition();
      applyDesktopSettings(view);
    } catch (error: unknown) {
      setFeedback({
        tone: "error",
        text: `恢复默认位置失败：${errorMessage(error)}`,
      });
    }
  }, [bridge, applyDesktopSettings]);

  const retrySettingsSave = useCallback(async () => {
    if (typeof bridge.retrySettingsSave !== "function") return;
    try {
      const view = await bridge.retrySettingsSave();
      applyDesktopSettings(view);
    } catch (error: unknown) {
      setFeedback({
        tone: "error",
        text: `重试保存设置失败：${errorMessage(error)}`,
      });
    }
  }, [bridge, applyDesktopSettings]);

  const focusRapidLog = useCallback(() => {
    const current = snapshotRef.current;
    setFeedback(null);
    dispatch({ type: "setPrimaryTab", tab: "journal" });
    dispatch({ type: "setJournalMode", mode: "daily" });
    if (current) {
      dispatch({ type: "setDailyDate", date: current.today });
      dispatch({ type: "setScrollPosition", key: "journal-daily", top: 0 });
    }
    setRapidFocusSignal((value) => value + 1);
  }, [dispatch]);

  const handleDesktopCommand = useCallback(
    (command: string) => {
      switch (command) {
        case DESKTOP_COMMANDS.openAppearanceSettings:
          setAppearanceDialogOpen(true);
          break;
        case DESKTOP_COMMANDS.focusRapidLog:
          focusRapidLog();
          break;
        case DESKTOP_COMMANDS.switchJournal:
          setFeedback(null);
          dispatch({ type: "setPrimaryTab", tab: "journal" });
          break;
        case DESKTOP_COMMANDS.switchCollections:
          setFeedback(null);
          dispatch({ type: "setPrimaryTab", tab: "collections" });
          break;
        case DESKTOP_COMMANDS.switchIndex:
          setFeedback(null);
          dispatch({ type: "setPrimaryTab", tab: "index" });
          break;
      }
    },
    [dispatch, focusRapidLog],
  );

  useEffect(() => {
    let active = true;
    if (typeof bridge.getDesktopSettings === "function") {
      void bridge
        .getDesktopSettings()
        .then((view) => {
          if (active) applyDesktopSettings(view);
        })
        .catch(() => {
          // Desktop settings are optional outside the Tauri runtime.
        });
    }
    const unsubscribe =
      typeof bridge.subscribeDesktopEvents === "function"
        ? bridge.subscribeDesktopEvents({
            onSettingsChanged: (view) => {
              if (active) applyDesktopSettings(view);
            },
            onCommand: (command) => {
              if (active) handleDesktopCommand(command);
            },
          })
        : undefined;
    return () => {
      active = false;
      unsubscribe?.();
    };
  }, [bridge, applyDesktopSettings, handleDesktopCommand]);

  useEffect(() => {
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.isComposing || event.keyCode === 229) return;
      if (event.key === "Escape" && appearanceDialogOpenRef.current) {
        event.preventDefault();
        setAppearanceDialogOpen(false);
        return;
      }
      // In the Tauri shell the native menu accelerators own these shortcuts;
      // only plain browser previews / jsdom use the keydown fallback so one
      // key press never triggers the same action twice.
      if (isTauriRuntime()) return;
      const modifier = event.metaKey || event.ctrlKey;
      if (!modifier || event.altKey) return;
      const key = event.key;
      const isPlus = key === "=" || key === "+";
      const isMinus = key === "-" || key === "_";
      if (event.shiftKey && !isPlus && !isMinus) return;
      const lower = key.toLowerCase();
      if (key === "1") {
        event.preventDefault();
        setFeedback(null);
        dispatch({ type: "setPrimaryTab", tab: "journal" });
      } else if (key === "2") {
        event.preventDefault();
        setFeedback(null);
        dispatch({ type: "setPrimaryTab", tab: "collections" });
      } else if (key === "3") {
        event.preventDefault();
        setFeedback(null);
        dispatch({ type: "setPrimaryTab", tab: "index" });
      } else if (lower === "n") {
        event.preventDefault();
        focusRapidLog();
      } else if (lower === "w") {
        event.preventDefault();
        hideMainWindow();
      } else if (lower === "q") {
        event.preventDefault();
        quitApplication();
      } else if (key === ",") {
        event.preventDefault();
        setAppearanceDialogOpen(true);
      } else if (isPlus) {
        event.preventDefault();
        changeFontScaleBy(FONT_SCALE.step);
      } else if (isMinus) {
        event.preventDefault();
        changeFontScaleBy(-FONT_SCALE.step);
      } else if (key === "0") {
        event.preventDefault();
        resetFontScale();
      }
    };
    window.addEventListener("keydown", handleKeyDown);
    return () => window.removeEventListener("keydown", handleKeyDown);
  }, [
    changeFontScaleBy,
    dispatch,
    focusRapidLog,
    hideMainWindow,
    quitApplication,
    resetFontScale,
  ]);

  const activeTab = ui.primaryTab;
  const journalMode = ui.journalMode;
  const dailyDate = ui.dailyDate;
  const scrollKey =
    activeTab === "journal"
      ? `journal-${journalMode}`
      : activeTab === "collections"
        ? ui.collectionSelectedId
          ? collectionDetailScrollKey(ui.collectionSelectedId)
          : collectionsListScrollKey()
        : "index";

  const nextRequestSeq = useCallback(() => {
    requestSeqRef.current += 1;
    return requestSeqRef.current;
  }, []);

  const applySnapshot = useCallback(
    (candidate: JournalSnapshot, seq: number): boolean => {
      if (
        !shouldApplySnapshot(
          snapshotRef.current,
          candidate,
          seq,
          appliedSeqRef.current,
        )
      ) {
        return false;
      }
      snapshotRef.current = candidate;
      appliedSeqRef.current = Math.max(appliedSeqRef.current, seq);
      setSnapshot(candidate);
      return true;
    },
    [],
  );

  useEffect(() => {
    let active = true;
    const seq = nextRequestSeq();
    bridge
      .loadSnapshot()
      .then((loaded) => {
        if (active) applySnapshot(loaded, seq);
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
  }, [bridge, nextRequestSeq, applySnapshot]);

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

  useEffect(() => {
    if (!snapshot) return;
    const entriesById = new Map(
      snapshot.entries.map((entry) => [entry.id, entry]),
    );
    for (const draft of Object.values(ui.entryEdits)) {
      const current = entriesById.get(draft.entryId);
      const conflict = !current
        ? ENTRY_MISSING_CONFLICT
        : current.text !== draft.originalText
          ? ENTRY_EDIT_CONFLICT
          : null;
      if (draft.conflict !== conflict) {
        dispatch({
          type: "setEntryEditConflict",
          entryId: draft.entryId,
          conflict,
        });
      }
    }
    for (const draft of Object.values(ui.collectionEdits)) {
      const current = entriesById.get(draft.entryId);
      const conflict = !current
        ? ENTRY_MISSING_CONFLICT
        : !sameIdSet(current.collectionIds, draft.originalCollectionIds)
          ? COLLECTION_EDIT_CONFLICT
          : null;
      if (draft.conflict !== conflict) {
        dispatch({
          type: "setCollectionEditConflict",
          entryId: draft.entryId,
          conflict,
        });
      }
    }
    const form = ui.collectionForm;
    if (form?.mode === "rename" && form.collectionId) {
      const existing = snapshot.collections.find(
        (collection) => collection.id === form.collectionId,
      );
      const conflict = !existing
        ? COLLECTION_MISSING_CONFLICT
        : existing.name !== form.originalName
          ? COLLECTION_RENAME_CONFLICT
          : null;
      if (form.conflict !== conflict) {
        dispatch({
          type: "setCollectionFormConflict",
          collectionId: form.collectionId,
          conflict,
        });
      }
    }
  }, [snapshot, ui.entryEdits, ui.collectionEdits, ui.collectionForm]);

  const resyncSnapshot = useCallback(async () => {
    const seq = nextRequestSeq();
    try {
      const latest = await bridge.loadSnapshot();
      applySnapshot(latest, seq);
    } catch {
      // Keep the previous snapshot and the visible error feedback.
    }
  }, [bridge, nextRequestSeq, applySnapshot]);

  const refreshCurrentDate = useCallback(async (): Promise<boolean> => {
    if (busyRef.current) return false;
    const seq = nextRequestSeq();
    try {
      const latest = await bridge.loadSnapshot();
      applySnapshot(latest, seq);
      return true;
    } catch {
      // A background refresh must not replace the visible session with an error;
      // the midnight scheduler retries after a bounded delay instead.
      return false;
    }
  }, [bridge, nextRequestSeq, applySnapshot]);

  useEffect(() => {
    if (!snapshot) return;
    let active = true;
    let timer: number | undefined;
    const schedule = (delay: number) => {
      timer = window.setTimeout(() => {
        void refreshCurrentDate().then((succeeded) => {
          if (!active) return;
          if (succeeded) {
            schedule(millisecondsUntilNextLocalMidnight(new Date()));
          } else {
            schedule(BACKGROUND_REFRESH_RETRY_MS);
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

  const markContentReady = useCallback((key: string) => {
    setContentReadyKey((current) => (current === key ? current : key));
  }, []);

  const writeScrollTop = useCallback((top: number) => {
    const area = scrollAreaRef.current;
    if (!area) return;
    area.scrollTop = Math.max(0, top);
    // Remember the clamped value actually applied by the browser so the
    // resulting scroll event is not persisted as a user position.
    programmaticTopRef.current = area.scrollTop;
  }, []);

  useLayoutEffect(() => {
    const asyncKey = ASYNC_SCROLL_KEYS.has(scrollKey);
    setContentReadyKey(asyncKey ? null : scrollKey);
  }, [scrollKey]);

  useLayoutEffect(() => {
    const area = scrollAreaRef.current;
    if (!area) return;
    const target = Math.max(0, scrollPositionsRef.current[scrollKey] ?? 0);
    const waitingForAsync =
      ASYNC_SCROLL_KEYS.has(scrollKey) && contentReadyKey !== scrollKey;
    restoringRef.current = { key: scrollKey, target };
    if (waitingForAsync && target > 0) {
      // Clear any carry-over offset from the previous page without recording
      // the transient (height-clamped) value while async content is pending.
      if (area.scrollTop !== 0) writeScrollTop(0);
      return;
    }
    // Runs after React committed the DOM (including async page content), so
    // layout is ready and scrollHeight reflects the final page height.
    writeScrollTop(target);
    restoringRef.current = null;
  }, [scrollKey, contentReadyKey, writeScrollTop]);

  async function retryLoad() {
    setLoadError(null);
    const seq = nextRequestSeq();
    try {
      const loaded = await bridge.loadSnapshot();
      applySnapshot(loaded, seq);
    } catch (error: unknown) {
      setLoadError(errorMessage(error));
    }
  }

  async function requestDate(date: string, offsetDays: number) {
    if (busyRef.current) return;
    busyRef.current = true;
    setBusy(true);
    try {
      const next = await bridge.shiftLocalDate({ date, offsetDays });
      dispatch({ type: "setDailyDate", date: next });
      setFeedback(null);
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
    } finally {
      busyRef.current = false;
      setBusy(false);
    }
  }

  const runMutation = useCallback(
    async (
      operation: (expectedRevision: number) => Promise<JournalSnapshot>,
      options?: {
        feedback?: Feedback | null;
        onError?: (message: string) => boolean | void;
      },
    ): Promise<boolean> => {
      const current = snapshotRef.current;
      if (!current || busyRef.current) return false;
      busyRef.current = true;
      setBusy(true);
      const seq = nextRequestSeq();
      try {
        const next = await operation(current.revision);
        applySnapshot(next, seq);
        setFeedback(options?.feedback ?? null);
        return true;
      } catch (error: unknown) {
        const message = errorMessage(error);
        const handled = options?.onError?.(message) === true;
        if (!handled) {
          setFeedback({ tone: "error", text: message });
        }
        await resyncSnapshot();
        return false;
      } finally {
        busyRef.current = false;
        setBusy(false);
      }
    },
    [applySnapshot, nextRequestSeq, resyncSnapshot],
  );

  async function handleAddRapid(input: RapidLogSubmission): Promise<boolean> {
    const current = snapshotRef.current;
    if (!current || !dailyDate || busyRef.current) return false;
    const pageDate = dailyDate.date;
    const scope = dailyDraftScope(pageDate);
    busyRef.current = true;
    setBusy(true);
    const seq = nextRequestSeq();
    try {
      const next = await bridge.addRapidEntry({
        expectedRevision: current.revision,
        pageDate,
        kind: input.kind,
        rawText: input.rawText,
        recordDate: input.recordDate,
        collectionIds: input.collectionIds,
        eventId: input.eventId,
      });
      applySnapshot(next, seq);
      dispatch({
        type: "clearDraftIfSubmitted",
        scope,
        submittedText: input.rawText,
      });
      const targetDate =
        input.kind === "note" ? pageDate : (input.recordDate ?? pageDate);
      const parts = [
        ...(targetDate !== pageDate ? [`已记录到 ${targetDate}`] : []),
        ...rapidNoticeParts(current, input.collectionIds, input.eventId),
      ];
      setFeedback(noticeFeedback(parts));
      return true;
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
      await resyncSnapshot();
      return false;
    } finally {
      busyRef.current = false;
      setBusy(false);
    }
  }

  async function handleAddCollectionEntry(
    collectionId: string,
    input: RapidLogSubmission,
  ): Promise<boolean> {
    const current = snapshotRef.current;
    if (!current || busyRef.current) return false;
    const scope = collectionDraftScope(collectionId);
    busyRef.current = true;
    setBusy(true);
    const seq = nextRequestSeq();
    try {
      const next = await bridge.addCollectionEntry({
        expectedRevision: current.revision,
        collectionId,
        kind: input.kind,
        rawText: input.rawText,
        collectionIds: input.collectionIds,
        eventId: input.eventId,
      });
      applySnapshot(next, seq);
      dispatch({
        type: "clearDraftIfSubmitted",
        scope,
        submittedText: input.rawText,
      });
      setFeedback(
        noticeFeedback(
          rapidNoticeParts(current, input.collectionIds, input.eventId, collectionId),
        ),
      );
      return true;
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
      await resyncSnapshot();
      return false;
    } finally {
      busyRef.current = false;
      setBusy(false);
    }
  }

  function jumpToIndexTarget(target: IndexTargetView) {
    setFeedback(null);
    switch (target.kind) {
      case "daily":
        dispatch({ type: "setScrollPosition", key: "journal-daily", top: 0 });
        dispatch({ type: "setDailyDate", date: target.date });
        dispatch({ type: "setJournalMode", mode: "daily" });
        dispatch({ type: "setPrimaryTab", tab: "journal" });
        break;
      case "monthly":
        dispatch({ type: "setScrollPosition", key: "journal-monthly", top: 0 });
        dispatch({ type: "setMonthlyMonth", month: target.month });
        dispatch({ type: "setJournalMode", mode: "monthly" });
        dispatch({ type: "setPrimaryTab", tab: "journal" });
        break;
      case "future":
        dispatch({ type: "setScrollPosition", key: "journal-future", top: 0 });
        dispatch({ type: "setFutureAnchor", month: target.month });
        dispatch({ type: "setJournalMode", mode: "future" });
        dispatch({ type: "setPrimaryTab", tab: "journal" });
        break;
      case "collection":
        dispatch({
          type: "setScrollPosition",
          key: collectionDetailScrollKey(target.collectionId),
          top: 0,
        });
        dispatch({ type: "setCollectionForm", form: null });
        dispatch({
          type: "setCollectionSelectedId",
          collectionId: target.collectionId,
        });
        dispatch({ type: "setPrimaryTab", tab: "collections" });
        break;
    }
  }

  async function retryMigrationAction() {
    const current = snapshotRef.current;
    if (!current || current.readOnly || busyRef.current) return;
    busyRef.current = true;
    setBusy(true);
    const seq = nextRequestSeq();
    try {
      const outcome = await bridge.retryMigration();
      applySnapshot(outcome.snapshot, seq);
      setStartupReport(outcome.report);
      setFeedback(null);
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
      await resyncSnapshot();
    } finally {
      busyRef.current = false;
      setBusy(false);
    }
  }

  async function reloadJournalAction(): Promise<boolean> {
    const current = snapshotRef.current;
    if (!current || busyRef.current) return false;
    busyRef.current = true;
    setBusy(true);
    const seq = nextRequestSeq();
    try {
      const next = await bridge.reloadJournal();
      applySnapshot(next, seq);
      setFeedback(null);
      return true;
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
      await resyncSnapshot();
      return false;
    } finally {
      busyRef.current = false;
      setBusy(false);
    }
  }

  async function handleProtectionAction() {
    const current = snapshotRef.current;
    if (!current?.writeProtection || busyRef.current) return;
    if (current.writeProtection.canRetryMigration && !current.readOnly) {
      await retryMigrationAction();
    } else {
      await reloadJournalAction();
    }
  }

  function changeScrollPosition() {
    const area = scrollAreaRef.current;
    if (!area) return;
    if (restoringRef.current?.key === scrollKey) {
      // Async content is still settling; ignore height-clamped scroll events so
      // the stored origin for this page is never overwritten with 0.
      return;
    }
    const actual = area.scrollTop;
    const expected = programmaticTopRef.current;
    programmaticTopRef.current = null;
    if (expected !== null && Math.abs(actual - expected) < 1) {
      // Scroll event produced by our own restoration write.
      return;
    }
    dispatch({
      type: "setScrollPosition",
      key: scrollKey,
      top: actual,
    });
  }

  function openDailyFromMonthly(date: LocalDateView) {
    dispatch({ type: "setDailyDate", date });
    dispatch({ type: "setJournalMode", mode: "daily" });
    setFeedback(null);
  }

  const actions: JournalActions = {
    completeTask: (entryId) =>
      runMutation((expectedRevision) =>
        bridge.toggleTaskCompletion({ expectedRevision, entryId }),
      ),
    reopenTask: (entryId) =>
      runMutation((expectedRevision) =>
        bridge.reopenEntry({ expectedRevision, entryId }),
      ),
    cancelTask: (entryId) =>
      runMutation((expectedRevision) =>
        bridge.cancelEntry({ expectedRevision, entryId }),
      ),
    deleteEntry: (entryId) =>
      runMutation((expectedRevision) =>
        bridge.deleteEntry({ expectedRevision, entryId }),
      ),
    migrateEntry: (entryId: string, destination: EntryDestination) =>
      runMutation((expectedRevision) =>
        bridge.migrateEntry({ expectedRevision, entryId, destination }),
      ),
    moveEntry: (entryId: string, destination: EntryDestination) =>
      runMutation((expectedRevision) =>
        bridge.moveEntry({ expectedRevision, entryId, destination }),
      ),
    migrateMonthOpenTasks: (month: JournalMonth, count: number) =>
      runMutation(
        (expectedRevision) =>
          bridge.migrateMonthOpenTasks({ expectedRevision, month }),
        {
          feedback: {
            tone: "info",
            text: `已迁移 ${count} 条未完成任务到下月月日志`,
          },
        },
      ),
    addMonthlyEntry: async (month: JournalMonth, input: RapidLogSubmission) => {
      const before = snapshotRef.current;
      const accepted = await runMutation(
        (expectedRevision) =>
          bridge.addMonthlyEntry({
            expectedRevision,
            month,
            kind: input.kind,
            rawText: input.rawText,
            collectionIds: input.collectionIds,
            eventId: input.eventId,
          }),
        { feedback: null },
      );
      if (accepted) {
        dispatch({
          type: "clearDraftIfSubmitted",
          scope: monthlyDraftScope(month),
          submittedText: input.rawText,
        });
        setFeedback(
          before
            ? noticeFeedback(
                rapidNoticeParts(before, input.collectionIds, input.eventId),
              )
            : null,
        );
      }
      return accepted;
    },
    addFutureEntry: async (month: JournalMonth, input: RapidLogSubmission) => {
      const before = snapshotRef.current;
      const accepted = await runMutation(
        (expectedRevision) =>
          bridge.addFutureEntry({
            expectedRevision,
            month,
            kind: input.kind,
            rawText: input.rawText,
            collectionIds: input.collectionIds,
            eventId: input.eventId,
          }),
        { feedback: null },
      );
      if (accepted) {
        dispatch({
          type: "clearDraftIfSubmitted",
          scope: futureDraftScope(month),
          submittedText: input.rawText,
        });
        setFeedback(
          before
            ? noticeFeedback(
                rapidNoticeParts(before, input.collectionIds, input.eventId),
              )
            : null,
        );
      }
      return accepted;
    },
    loadTaskActionOptions: (request: TaskActionOptionsRequest): Promise<TaskActionOptionsView> =>
      bridge.getTaskActionOptions(request),
    loadMonthCalendar: (request) => bridge.getMonthCalendar(request),
    loadFutureRange: (request) => bridge.getFutureRange(request),
    beginEntryEdit: (entry) => {
      const current = snapshotRef.current;
      if (!current) return;
      dispatch({
        type: "beginEntryEdit",
        entryId: entry.id,
        baseRevision: current.revision,
        originalText: entry.text,
      });
    },
    changeEntryEdit: (entryId, text) =>
      dispatch({ type: "updateEntryEditText", entryId, text }),
    cancelEntryEdit: (entryId) =>
      dispatch({ type: "cancelEntryEdit", entryId }),
    saveEntryEdit: async (entryId) => {
      const draft = uiRef.current.entryEdits[entryId];
      const current = snapshotRef.current;
      if (!draft || !current || busyRef.current || !current.writable) return false;
      const entry = current.entries.find((item) => item.id === entryId);
      if (!entry) {
        dispatch({
          type: "setEntryEditConflict",
          entryId,
          conflict: ENTRY_MISSING_CONFLICT,
        });
        return false;
      }
      if (entry.text !== draft.originalText) {
        dispatch({
          type: "setEntryEditConflict",
          entryId,
          conflict: ENTRY_EDIT_CONFLICT,
        });
        return false;
      }
      const normalized = normalizeSingleLine(draft.text);
      if (!normalized) {
        setFeedback({ tone: "error", text: "条目内容不能为空" });
        return false;
      }
      if (normalized === entry.text) {
        dispatch({ type: "cancelEntryEdit", entryId });
        setFeedback(null);
        return true;
      }
      const accepted = await runMutation(
        (expectedRevision) =>
          bridge.updateEntry({
            expectedRevision,
            entryId,
            text: draft.text,
            kind: null,
            baseRevision: draft.baseRevision,
            originalText: draft.originalText,
          }),
        {
          onError: (message) => {
            if (message.includes("编辑冲突")) {
              dispatch({
                type: "setEntryEditConflict",
                entryId,
                conflict: message,
              });
              return true;
            }
            return false;
          },
        },
      );
      if (accepted) {
        dispatch({ type: "cancelEntryEdit", entryId });
      }
      return accepted;
    },
    reloadEntryEdit: async (entryId) => {
      const reloaded = await reloadJournalAction();
      if (!reloaded) return;
      const latest = snapshotRef.current;
      const entry = latest?.entries.find((item) => item.id === entryId);
      if (!latest || !entry) {
        dispatch({
          type: "setEntryEditConflict",
          entryId,
          conflict: ENTRY_MISSING_CONFLICT,
        });
        return;
      }
      dispatch({
        type: "rebaseEntryEdit",
        entryId,
        baseRevision: latest.revision,
        originalText: entry.text,
      });
      setFeedback({
        tone: "info",
        text: "已重新载入最新内容，草稿已保留，可重试保存",
      });
    },
    beginCollectionEdit: (entry) => {
      const current = snapshotRef.current;
      if (!current) return;
      const ownerId =
        entry.location.kind === "collection"
          ? entry.location.collectionId
          : null;
      const activeIds = new Set(
        current.collections
          .filter((collection) => !collection.isArchived)
          .map((collection) => collection.id),
      );
      const selected = entry.collectionIds.filter(
        (id) => activeIds.has(id) && id !== ownerId,
      );
      dispatch({
        type: "beginCollectionEdit",
        entryId: entry.id,
        baseRevision: current.revision,
        originalCollectionIds: entry.collectionIds,
        selectedCollectionIds: selected,
      });
    },
    changeCollectionEdit: (entryId, selectedCollectionIds) =>
      dispatch({
        type: "updateCollectionEditSelection",
        entryId,
        selectedCollectionIds,
      }),
    cancelCollectionEdit: (entryId) =>
      dispatch({ type: "cancelCollectionEdit", entryId }),
    saveCollectionEdit: async (entryId) => {
      const draft = uiRef.current.collectionEdits[entryId];
      const current = snapshotRef.current;
      if (!draft || !current || busyRef.current || !current.writable) return false;
      const entry = current.entries.find((item) => item.id === entryId);
      if (!entry) {
        dispatch({
          type: "setCollectionEditConflict",
          entryId,
          conflict: ENTRY_MISSING_CONFLICT,
        });
        return false;
      }
      if (!sameIdSet(entry.collectionIds, draft.originalCollectionIds)) {
        dispatch({
          type: "setCollectionEditConflict",
          entryId,
          conflict: COLLECTION_EDIT_CONFLICT,
        });
        return false;
      }
      const accepted = await runMutation(
        (expectedRevision) =>
          bridge.updateEntryCollections({
            expectedRevision,
            entryId,
            collectionIds: draft.selectedCollectionIds,
            baseRevision: draft.baseRevision,
            originalCollectionIds: draft.originalCollectionIds,
          }),
        {
          onError: (message) => {
            if (message.includes("编辑冲突")) {
              dispatch({
                type: "setCollectionEditConflict",
                entryId,
                conflict: message,
              });
              return true;
            }
            return false;
          },
        },
      );
      if (accepted) {
        dispatch({ type: "cancelCollectionEdit", entryId });
      }
      return accepted;
    },
    reloadCollectionEdit: async (entryId) => {
      const reloaded = await reloadJournalAction();
      if (!reloaded) return;
      const latest = snapshotRef.current;
      const entry = latest?.entries.find((item) => item.id === entryId);
      if (!latest || !entry) {
        dispatch({
          type: "setCollectionEditConflict",
          entryId,
          conflict: ENTRY_MISSING_CONFLICT,
        });
        return;
      }
      dispatch({
        type: "rebaseCollectionEdit",
        entryId,
        baseRevision: latest.revision,
        originalCollectionIds: entry.collectionIds,
      });
      setFeedback({
        tone: "info",
        text: "已重新载入最新内容，草稿已保留，可重试保存",
      });
    },
    reloadJournal: reloadJournalAction,
    removeEntryFromCollection: (entryId, collectionId) =>
      runMutation(
        (expectedRevision) =>
          bridge.removeEntryFromCollection({
            expectedRevision,
            entryId,
            collectionId,
          }),
        { feedback: { tone: "info", text: "已从合集移出，原记录仍保留在日志中" } },
      ),
    createCollection: (name, colorHex) =>
      runMutation(
        (expectedRevision) =>
          bridge.createCollection({ expectedRevision, name, colorHex }),
        {
          feedback: {
            tone: "info",
            text: `已创建合集：${normalizeSingleLine(name)}`,
          },
        },
      ),
    updateCollection: (collectionId, name, colorHex, baseline) =>
      runMutation(
        (expectedRevision) =>
          bridge.updateCollection({
            expectedRevision,
            collectionId,
            name,
            colorHex,
            baseRevision: baseline.baseRevision,
            originalName: baseline.originalName,
            originalColorHex: baseline.originalColorHex,
          }),
        {
          feedback: { tone: "info", text: "已重命名合集" },
          onError: (message) => {
            if (message.includes("编辑冲突")) {
              dispatch({
                type: "setCollectionFormConflict",
                collectionId,
                conflict: message,
              });
              return true;
            }
            return false;
          },
        },
      ),
    reloadCollectionForm: async (form) => {
      if (!form.collectionId) return;
      const reloaded = await reloadJournalAction();
      if (!reloaded) return;
      const latest = snapshotRef.current;
      const existing = latest?.collections.find(
        (collection) => collection.id === form.collectionId,
      );
      if (!latest || !existing) {
        dispatch({
          type: "setCollectionFormConflict",
          collectionId: form.collectionId,
          conflict: COLLECTION_MISSING_CONFLICT,
        });
        return;
      }
      dispatch({
        type: "setCollectionForm",
        form: {
          ...form,
          baseRevision: latest.revision,
          originalName: existing.name,
          originalColorHex: existing.colorHex ?? null,
          conflict: null,
        },
      });
      setFeedback({
        tone: "info",
        text: "已重新载入最新内容，草稿已保留，可重试保存",
      });
    },
    archiveCollection: (collectionId, archived) =>
      runMutation(
        (expectedRevision) =>
          bridge.archiveCollection({
            expectedRevision,
            collectionId,
            archived,
          }),
        {
          feedback: {
            tone: "info",
            text: archived ? "已归档合集" : "已恢复合集",
          },
        },
      ),
    deleteCollection: (collectionId) =>
      runMutation(
        (expectedRevision) =>
          bridge.deleteCollection({ expectedRevision, collectionId }),
        {
          feedback: {
            tone: "info",
            text: "已删除合集，条目仍保留在日志中",
          },
        },
      ),
    addCollectionEntry: handleAddCollectionEntry,
    createCollectionForRapid: async (name) => {
      const current = snapshotRef.current;
      if (!current) return { error: "无法创建合集" };
      if (busyRef.current) return { error: "正在处理其他操作，请稍后重试" };
      busyRef.current = true;
      setBusy(true);
      const seq = nextRequestSeq();
      try {
        const next = await bridge.createCollection({
          expectedRevision: current.revision,
          name,
          colorHex: null,
        });
        applySnapshot(next, seq);
        const existingIds = new Set(
          current.collections.map((collection) => collection.id),
        );
        const created = next.collections.find(
          (collection) => !existingIds.has(collection.id),
        );
        if (!created) return { error: "创建合集失败" };
        setFeedback({
          tone: "info",
          text: `已创建合集：${normalizeSingleLine(created.name)}`,
        });
        return { collectionId: created.id };
      } catch (error: unknown) {
        const message = errorMessage(error);
        await resyncSnapshot();
        return { error: message };
      } finally {
        busyRef.current = false;
        setBusy(false);
      }
    },
    assignTaskEvent: async (entryId, eventId) => {
      const current = snapshotRef.current;
      if (!current || busyRef.current) return false;
      const entry = current.entries.find((item) => item.id === entryId);
      if (!entry) return false;
      const currentEventId = entry.eventId ?? null;
      if (currentEventId === eventId) {
        setFeedback({
          tone: "info",
          text: currentEventId
            ? "该任务已归属此事件"
            : "该任务尚未归属任何事件",
        });
        return true;
      }
      const event = eventId
        ? current.entries.find(
            (item) => item.id === eventId && item.kind === "event",
          )
        : null;
      return runMutation(
        (expectedRevision) =>
          bridge.setTaskEvent({ expectedRevision, entryId, eventId }),
        {
          feedback: eventId
            ? {
                tone: "info",
                text: `已归属事件「${event?.text ?? ""}」`,
              }
            : { tone: "info", text: "已取消事件归属" },
        },
      );
    },
    setDailyReflectionDraft: (date, text) => {
      const current = snapshotRef.current;
      if (!current) return;
      const savedText =
        current.dailyReflections.find((reflection) => reflection.date === date)
          ?.text ?? "";
      dispatch({
        type: "setDailyReflectionDraft",
        date,
        text,
        savedText,
        baseRevision: current.revision,
      });
    },
    clearDailyReflectionDraft: (date) =>
      dispatch({ type: "clearDailyReflectionDraft", date }),
    saveDailyReflection: async (date, text) => {
      const current = snapshotRef.current;
      const draft = uiRef.current.dailyReflectionDrafts[date];
      if (!current || !draft || busyRef.current) {
        return { outcome: "failed", message: "正在处理其他操作，请稍后重试" };
      }
      if (!current.writable) {
        return {
          outcome: "failed",
          message: current.writeProtection?.title ?? "数据写保护中，无法保存反思",
        };
      }
      busyRef.current = true;
      setBusy(true);
      const seq = nextRequestSeq();
      try {
        const view = await bridge.saveDailyReflection({
          expectedRevision: current.revision,
          baseRevision: draft.baseRevision,
          date,
          text,
          originalText: draft.originalText,
        });
        applySnapshot(view.snapshot, seq);
        const savedText =
          view.snapshot.dailyReflections.find(
            (reflection) => reflection.date === date,
          )?.text ?? "";
        dispatch({
          type: "clearDailyReflectionDraft",
          date,
          submittedText: text,
          savedText,
          baseRevision: view.snapshot.revision,
        });
        setFeedback(null);
        return { outcome: view.outcome };
      } catch (error: unknown) {
        const message = errorMessage(error);
        const conflict = message.includes("编辑冲突");
        if (conflict) {
          dispatch({ type: "setDailyReflectionConflict", date, conflict: message });
        }
        await resyncSnapshot();
        return { outcome: "failed", message, conflict };
      } finally {
        busyRef.current = false;
        setBusy(false);
      }
    },
    reloadDailyReflection: async (date) => {
      const current = snapshotRef.current;
      const draft = uiRef.current.dailyReflectionDrafts[date];
      if (!current || !draft || busyRef.current) return false;
      const reloaded = await reloadJournalAction();
      if (!reloaded) return false;
      const latest = snapshotRef.current;
      if (!latest) return false;
      const savedText =
        latest.dailyReflections.find((reflection) => reflection.date === date)
          ?.text ?? "";
      dispatch({
        type: "rebaseDailyReflectionDraft",
        date,
        savedText,
        baseRevision: latest.revision,
      });
      setFeedback(null);
      return true;
    },
    setMonthlyReflectionDraft: (month, patch) => {
      const current = snapshotRef.current;
      if (!current) return;
      const saved = current.monthlyReflections.find(
        (reflection) =>
          reflection.month.year === month.year &&
          reflection.month.month === month.month,
      );
      dispatch({
        type: "setMonthlyReflectionDraft",
        month,
        patch,
        savedReview: saved?.review ?? "",
        savedNextFocus: saved?.nextFocus ?? "",
        baseRevision: current.revision,
      });
    },
    clearMonthlyReflectionDraft: (month) =>
      dispatch({ type: "clearMonthlyReflectionDraft", month }),
    saveMonthlyReflection: async (month, review, nextFocus) => {
      const current = snapshotRef.current;
      const draft = uiRef.current.monthlyReflectionDrafts[monthKey(month)];
      if (!current || !draft || busyRef.current) {
        return { outcome: "failed", message: "正在处理其他操作，请稍后重试" };
      }
      if (!current.writable) {
        return {
          outcome: "failed",
          message: current.writeProtection?.title ?? "数据写保护中，无法保存反思",
        };
      }
      busyRef.current = true;
      setBusy(true);
      const seq = nextRequestSeq();
      try {
        const view = await bridge.saveMonthlyReflection({
          expectedRevision: current.revision,
          baseRevision: draft.baseRevision,
          month,
          review,
          nextFocus,
          originalReview: draft.originalReview,
          originalNextFocus: draft.originalNextFocus,
        });
        applySnapshot(view.snapshot, seq);
        const saved = view.snapshot.monthlyReflections.find(
          (reflection) =>
            reflection.month.year === month.year &&
            reflection.month.month === month.month,
        );
        dispatch({
          type: "clearMonthlyReflectionDraft",
          month,
          submitted: { review, nextFocus },
          savedReview: saved?.review ?? "",
          savedNextFocus: saved?.nextFocus ?? "",
          baseRevision: view.snapshot.revision,
        });
        setFeedback(null);
        return { outcome: view.outcome };
      } catch (error: unknown) {
        const message = errorMessage(error);
        const conflict = message.includes("编辑冲突");
        if (conflict) {
          dispatch({
            type: "setMonthlyReflectionConflict",
            month,
            conflict: message,
          });
        }
        await resyncSnapshot();
        return { outcome: "failed", message, conflict };
      } finally {
        busyRef.current = false;
        setBusy(false);
      }
    },
    reloadMonthlyReflection: async (month) => {
      const current = snapshotRef.current;
      const draft = uiRef.current.monthlyReflectionDrafts[monthKey(month)];
      if (!current || !draft || busyRef.current) return false;
      const reloaded = await reloadJournalAction();
      if (!reloaded) return false;
      const latest = snapshotRef.current;
      if (!latest) return false;
      const saved = latest.monthlyReflections.find(
        (reflection) =>
          reflection.month.year === month.year &&
          reflection.month.month === month.month,
      );
      dispatch({
        type: "rebaseMonthlyReflectionDraft",
        month,
        savedReview: saved?.review ?? "",
        savedNextFocus: saved?.nextFocus ?? "",
        baseRevision: latest.revision,
      });
      setFeedback(null);
      return true;
    },
    loadIndex: (request) => bridge.getIndex(request),
  };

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
  const monthlyMonth = ui.monthlyMonth ?? monthFromDate(dailyDate.date);
  const futureAnchor = ui.futureAnchor ?? monthFromDate(dailyDate.date);
  const monthlyDraft = selectDraft(ui, monthlyDraftScope(monthlyMonth));
  const collectionDraft = selectDraft(
    ui,
    collectionDraftScope(ui.collectionSelectedId ?? ""),
  );
  const canRetryMigration =
    !snapshot.readOnly &&
    (snapshot.canRetryMigration ||
      snapshot.writeProtection?.canRetryMigration === true ||
      Boolean(startupReport?.error) ||
      Boolean(startupReport?.pendingSources.length));

  return (
    <main
      className="app-shell"
      data-appearance={appearance.mode}
      data-font-scale={Math.round(appearance.fontScale * 100)}
    >
      <header className="top-chrome">
        <div className="window-actions" role="toolbar" aria-label="窗口控制">
          <span className="issue-folio" aria-hidden="true">
            VOL. I · 手记晨昏刊
          </span>
          <button
            type="button"
            className={`pill-button window-action-button pin-button${pinned ? " active" : ""}`}
            aria-label={pinned ? "取消置顶" : "始终置顶"}
            aria-pressed={pinned}
            title={pinned ? "已置顶 · 点击取消始终置顶" : "普通窗口 · 点击始终置顶"}
            onClick={() => void togglePin()}
          >
            {pinned ? "取消置顶" : "始终置顶"}
          </button>
          <button
            type="button"
            className="pill-button window-action-button"
            aria-label="外观设置"
            title="外观设置…"
            onClick={() => setAppearanceDialogOpen(true)}
          >
            外观设置
          </button>
          <button
            type="button"
            className="pill-button window-action-button"
            aria-label="关闭窗口"
            title="关闭窗口（应用继续在后台运行）"
            onClick={() => hideMainWindow()}
          >
            关闭窗口
          </button>
        </div>
        <div className="masthead">
          <MastheadEmblem />
          <div className="nameplate">
            <span className="nameplate-kicker" aria-hidden="true">
              THE DAILY LEDGER
            </span>
            <span className="nameplate-title">Desk Todo</span>
            <span className="nameplate-subtitle" aria-hidden="true">
              桌面手记 · 晨昏刊
            </span>
          </div>
          <div className="masthead-date-block">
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
        </div>

        <nav className="primary-tabs" aria-label="主导航">
          {PRIMARY_TABS.map((tab, index) => (
            <button
              key={tab.id}
              type="button"
              className={`primary-tab${activeTab === tab.id ? " active" : ""}`}
              aria-current={activeTab === tab.id ? "page" : undefined}
              onClick={() => {
                setFeedback(null);
                dispatch({ type: "setPrimaryTab", tab: tab.id });
              }}
            >
              <span className="nav-index" aria-hidden="true">
                {String(index + 1).padStart(2, "0")}
              </span>
              <span>{tab.label}</span>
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
            {snapshot.writeProtection.canRetryMigration && !snapshot.readOnly
              ? "重新尝试迁移"
              : "重新载入"}
          </button>
        </section>
      ) : null}

      <SystemNotices
        snapshot={snapshot}
        startupReport={startupReport}
        canRetryMigration={canRetryMigration}
        busy={busy}
        onRetryMigration={() => void retryMigrationAction()}
      />

      {settingsError && !appearanceDialogOpen ? (
        <section
          className="settings-persistence-banner"
          role="alert"
          aria-label="设置尚未持久化提示"
        >
          <p className="settings-persistence-message">
            设置尚未持久化：{settingsError}。当前更改仅在本次运行内生效，不会写入 journal.json。
          </p>
          <button
            type="button"
            className="pill-button prominent"
            onClick={() => void retrySettingsSave()}
          >
            重试保存设置
          </button>
        </section>
      ) : null}

      <div
        className="scroll-area"
        ref={scrollAreaRef}
        onScroll={changeScrollPosition}
      >
        <div className="scroll-content" ref={contentRef}>
          {feedback && activeTab !== "journal" ? (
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
              {JOURNAL_MODES.map((mode, index) => (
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
                  <span className="journal-tab-index" aria-hidden="true">
                    {String(index + 1).padStart(2, "0")}
                  </span>
                  <span>{mode.label}</span>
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
                entryEdits={ui.entryEdits}
                collectionEdits={ui.collectionEdits}
                busy={busy}
                feedback={feedback}
                actions={actions}
                onShiftDate={(offsetDays) => void requestDate(dailyDate.date, offsetDays)}
                onSelectDate={(date) => void requestDate(date, 0)}
                onGoToday={() => void requestDate(snapshot.today.date, 0)}
                onSubmitRapid={handleAddRapid}
                reflectionDraft={ui.dailyReflectionDrafts[dailyDate.date]}
                onReflectionChange={(text) =>
                  actions.setDailyReflectionDraft(dailyDate.date, text)
                }
                onReflectionClear={() =>
                  actions.clearDailyReflectionDraft(dailyDate.date)
                }
                onSaveReflection={(text) =>
                  actions.saveDailyReflection(dailyDate.date, text)
                }
                onReloadReflection={() =>
                  actions.reloadDailyReflection(dailyDate.date)
                }
                rapidFocusSignal={rapidFocusSignal}
              />
            ) : journalMode === "monthly" ? (
              <MonthlyLog
                snapshot={snapshot}
                month={monthlyMonth}
                draft={monthlyDraft}
                onDraftChange={(patch) =>
                  dispatch({
                    type: "updateDraft",
                    scope: monthlyDraftScope(monthlyMonth),
                    patch,
                  })
                }
                entryEdits={ui.entryEdits}
                collectionEdits={ui.collectionEdits}
                busy={busy}
                feedback={feedback}
                actions={actions}
                onChangeMonth={(month) => {
                  dispatch({ type: "setMonthlyMonth", month });
                  setFeedback(null);
                }}
                onOpenDaily={openDailyFromMonthly}
                onContentReady={markContentReady}
                reflectionDraft={
                  ui.monthlyReflectionDrafts[monthKey(monthlyMonth)]
                }
                onReflectionChange={(patch) =>
                  actions.setMonthlyReflectionDraft(monthlyMonth, patch)
                }
                onReflectionClear={() =>
                  actions.clearMonthlyReflectionDraft(monthlyMonth)
                }
                onSaveReflection={(review, nextFocus) =>
                  actions.saveMonthlyReflection(
                    monthlyMonth,
                    review,
                    nextFocus,
                  )
                }
                onReloadReflection={() =>
                  actions.reloadMonthlyReflection(monthlyMonth)
                }
              />
            ) : (
              <FutureLog
                snapshot={snapshot}
                anchor={futureAnchor}
                drafts={ui.drafts}
                entryEdits={ui.entryEdits}
                collectionEdits={ui.collectionEdits}
                onDraftChange={(month: JournalMonth, patch: Partial<RapidDraft>) =>
                  dispatch({
                    type: "updateDraft",
                    scope: futureDraftScope(month),
                    patch,
                  })
                }
                busy={busy}
                feedback={feedback}
                actions={actions}
                onChangeAnchor={(month) => {
                  dispatch({ type: "setFutureAnchor", month });
                  setFeedback(null);
                }}
                onContentReady={markContentReady}
              />
            )}
          </>
        ) : activeTab === "collections" ? (
          <Collections
            snapshot={snapshot}
            actions={actions}
            selectedId={ui.collectionSelectedId}
            onSelectCollection={(collectionId) =>
              dispatch({ type: "setCollectionSelectedId", collectionId })
            }
            form={ui.collectionForm}
            onFormChange={(form) => dispatch({ type: "setCollectionForm", form })}
            entryEdits={ui.entryEdits}
            collectionEdits={ui.collectionEdits}
            draft={collectionDraft}
            onDraftChange={(patch) => {
              if (!ui.collectionSelectedId) return;
              dispatch({
                type: "updateDraft",
                scope: collectionDraftScope(ui.collectionSelectedId),
                patch,
              });
            }}
            busy={busy}
          />
        ) : (
          <IndexPage
            snapshot={snapshot}
            actions={actions}
            query={ui.indexQuery}
            onQueryChange={(query) => dispatch({ type: "setIndexQuery", query })}
            onJump={jumpToIndexTarget}
            onContentReady={markContentReady}
          />
        )}
        </div>
      </div>

      <footer className="app-footer">
        <span className="footer-summary">{FOOTER_SUMMARY[activeTab]}</span>
        <span className="footer-hint">⌘1 日志 · ⌘2 合集 · ⌘3 索引</span>
      </footer>

      {appearanceDialogOpen ? (
        <AppearanceSettingsDialog
          appearance={appearance}
          trayAvailable={trayAvailable}
          settingsError={settingsError}
          onRetrySettingsSave={() => void retrySettingsSave()}
          onFontScaleChange={changeFontScale}
          onModeChange={changeAppearanceMode}
          onResetFont={resetFontScale}
          onResetWindowSize={() => void resetWindowSize()}
          onResetWindowPosition={() => void resetWindowPosition()}
          onQuit={quitApplication}
          onClose={() => setAppearanceDialogOpen(false)}
        />
      ) : null}
    </main>
  );
}
