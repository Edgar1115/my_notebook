import {
  act,
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import type {
  DesktopSettingsView,
  SetAlwaysOnTopRequest,
  UpdateAppearanceRequest,
  AddFutureEntryRequest,
  AddMonthlyEntryRequest,
  AddRapidEntryRequest,
  CancelEntryRequest,
  DeleteEntryRequest,
  FutureRangeRequest,
  FutureRangeView,
  JournalEntry,
  JournalMonth,
  JournalSnapshot,
  LocalDateView,
  MigrateEntryRequest,
  MigrateMonthOpenTasksRequest,
  MigrationOutcomeView,
  MigrationReportView,
  MonthCalendarRequest,
  MonthCalendarView,
  MonthInfoView,
  MoveEntryRequest,
  ReopenEntryRequest,
  ShiftLocalDateRequest,
  TaskActionOptionsRequest,
  TaskActionOptionsView,
  ToggleTaskCompletionRequest,
  AddCollectionEntryRequest,
  ArchiveCollectionRequest,
  CreateCollectionRequest,
  DeleteCollectionRequest,
  IndexItemView,
  IndexRequest,
  IndexView,
  ReflectionSaveView,
  RemoveEntryFromCollectionRequest,
  SaveDailyReflectionRequest,
  SaveMonthlyReflectionRequest,
  SetTaskEventRequest,
  UpdateCollectionRequest,
  UpdateEntryCollectionsRequest,
  UpdateEntryRequest,
} from "@desktodo/contracts";
import { App } from "./App";
import type { DesktopEventHandlers, JournalBridge } from "./bridge/journal";
import {
  applyAppearanceSettings,
  clampFontScale,
  fontScalePercent,
  normalizeAppearanceSettings,
} from "./app/appearance";
import {
  BACKGROUND_REFRESH_RETRY_MS,
  millisecondsUntilNextLocalMidnight,
} from "./app/dateRefresh";
import { shouldApplySnapshot } from "./app/snapshotOrder";
import {
  createInitialUiState,
  dailyDraftScope,
  journalUiReducer,
  selectDraft,
} from "./app/uiState";

afterEach(() => {
  cleanup();
  document.documentElement.style.removeProperty("--font-scale");
  delete document.documentElement.dataset.appearance;
});

const today: LocalDateView = {
  date: "2026-12-23",
  weekday: "星期三",
  longDate: "2026年12月23日 · 星期三",
};

const baseEntries: JournalEntry[] = [
  {
    id: "task-open",
    kind: "task",
    state: "open",
    text: "写周报",
    location: { kind: "daily", date: "2026-12-23" },
    collectionIds: [],
    createdAt: "2026-12-23T01:00:00.000Z",
    updatedAt: "2026-12-23T01:00:00.000Z",
  },
  {
    id: "event-1",
    kind: "event",
    state: "open",
    text: "产品评审",
    location: { kind: "daily", date: "2026-12-23" },
    collectionIds: [],
    createdAt: "2026-12-23T01:05:00.000Z",
    updatedAt: "2026-12-23T01:05:00.000Z",
  },
  {
    id: "task-child",
    kind: "task",
    state: "completed",
    text: "准备材料",
    location: { kind: "daily", date: "2026-12-23" },
    collectionIds: ["collection-1"],
    eventId: "event-1",
    createdAt: "2026-12-23T01:10:00.000Z",
    updatedAt: "2026-12-23T01:20:00.000Z",
  },
  {
    id: "note-1",
    kind: "note",
    state: "open",
    text: "灵感",
    location: { kind: "daily", date: "2026-12-23" },
    collectionIds: [],
    createdAt: "2026-12-23T01:15:00.000Z",
    updatedAt: "2026-12-23T01:15:00.000Z",
  },
  {
    id: "task-tomorrow",
    kind: "task",
    state: "open",
    text: "明天任务",
    location: { kind: "daily", date: "2026-12-24" },
    collectionIds: [],
    createdAt: "2026-12-23T01:30:00.000Z",
    updatedAt: "2026-12-23T01:30:00.000Z",
  },
];

const baseSnapshot: JournalSnapshot = {
  dataDirectory: "/tmp/desktodo-tauri-test",
  fileExists: true,
  loadState: "loaded",
  loadIssue: null,
  corruptBackupFileName: null,
  writeProtection: null,
  canRetryMigration: false,
  readOnly: false,
  writable: true,
  revision: 7,
  today,
  dataMode: "test",
  entries: baseEntries,
  collections: [
    {
      id: "collection-1",
      name: "项目",
      colorHex: "#1F44E6",
      isArchived: false,
      createdAt: "2026-12-01T09:00:00.000Z",
      updatedAt: "2026-12-01T09:00:00.000Z",
    },
  ],
  dailyReflections: [],
  monthlyReflections: [],
  migrationState: null,
};

const WEEKDAYS = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"];

function dateView(date: string, offsetDays: number): LocalDateView {
  const value = new Date(`${date}T00:00:00.000Z`);
  value.setUTCDate(value.getUTCDate() + offsetDays);
  const iso = value.toISOString().slice(0, 10);
  const [year, month, day] = iso.split("-");
  const weekday = WEEKDAYS[value.getUTCDay()];
  return {
    date: iso,
    weekday,
    longDate: `${year}年${Number(month)}月${Number(day)}日 · ${weekday}`,
  };
}

function createDeferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

function emptyReport(overrides: Partial<MigrationReportView> = {}): MigrationReportView {
  return {
    performed: false,
    importedTodos: 0,
    importedOccurrences: 0,
    importedTemplates: 0,
    importedReviews: 0,
    backups: [],
    issues: [],
    error: null,
    pendingSources: [],
    ...overrides,
  };
}

function addMonths(month: JournalMonth, offset: number): JournalMonth {
  const total = month.year * 12 + (month.month - 1) + offset;
  const year = Math.floor(total / 12);
  const normalizedMonth = ((total % 12) + 12) % 12 + 1;
  return { year, month: normalizedMonth };
}

function monthTitle(month: JournalMonth): string {
  return `${month.year}年${month.month}月`;
}

function monthIso(month: JournalMonth): string {
  return `${month.year}-${String(month.month).padStart(2, "0")}`;
}

function monthInfo(month: JournalMonth): MonthInfoView {
  return {
    month,
    iso: monthIso(month),
    title: monthTitle(month),
    firstDay: dateView(`${monthIso(month)}-01`, 0),
  };
}

function makeCalendarView(
  month: JournalMonth,
  snapshot: JournalSnapshot = baseSnapshot,
): MonthCalendarView {
  const first = new Date(Date.UTC(month.year, month.month - 1, 1));
  const leadingEmptyCount = (first.getUTCDay() + 6) % 7;
  const dayCount = new Date(Date.UTC(month.year, month.month, 0)).getUTCDate();
  const days = Array.from({ length: dayCount }, (_, index) => {
    const day = index + 1;
    const iso = `${monthIso(month)}-${String(day).padStart(2, "0")}`;
    const hasEntries = snapshot.entries.some(
      (entry) =>
        entry.location.kind === "daily" && entry.location.date === iso,
    );
    const hasActivity =
      hasEntries ||
      snapshot.dailyReflections.some((reflection) => reflection.date === iso);
    return {
      date: dateView(iso, 0),
      day,
      isToday: snapshot.today.date === iso,
      hasEntries,
      hasActivity,
    };
  });
  return {
    month,
    iso: monthIso(month),
    title: monthTitle(month),
    leadingEmptyCount,
    days,
  };
}

function makeFutureRange(
  anchor: JournalMonth,
  offsetRanges: number,
): FutureRangeView {
  const start = addMonths(anchor, offsetRanges * 6);
  const months = Array.from({ length: 6 }, (_, index) =>
    monthInfo(addMonths(start, index)),
  );
  return {
    anchor: start,
    months,
    rangeTitle: `${months[0].title} – ${months[5].title}`,
  };
}

function makeTaskActionOptions(
  request: TaskActionOptionsRequest,
): TaskActionOptionsView {
  const months = Array.from({ length: 6 }, (_, index) =>
    monthInfo(addMonths(request.referenceMonth, index)),
  );
  let defaultDate: LocalDateView;
  if (request.page === "daily") {
    const base = request.viewDate ?? "2026-12-23";
    defaultDate = dateView(base, 1);
  } else if (request.page === "monthly") {
    defaultDate = monthInfo(addMonths(request.viewMonth, 1)).firstDay;
  } else {
    defaultDate = monthInfo(request.viewMonth).firstDay;
  }
  return { months, defaultDate };
}

function makeIndexView(snapshot: JournalSnapshot, query = ""): IndexView {
  const items: IndexItemView[] = [];
  const monthOfDate = (iso: string): JournalMonth => {
    const [year, month] = iso.split("-").map(Number);
    return { year, month };
  };
  for (const entry of snapshot.entries) {
    const target =
      entry.location.kind === "daily"
        ? {
            kind: "daily" as const,
            date: dateView(entry.location.date, 0),
          }
        : entry.location.kind === "monthly"
          ? { kind: "monthly" as const, month: entry.location.month }
          : entry.location.kind === "future"
            ? { kind: "future" as const, month: entry.location.month }
            : {
                kind: "collection" as const,
                collectionId: entry.location.collectionId,
              };
    const month =
      entry.location.kind === "daily"
        ? monthOfDate(entry.location.date)
        : entry.location.kind === "collection"
          ? monthOfDate(snapshot.today.date)
          : entry.location.month;
    items.push({
      id: `entry-${entry.id}`,
      entryId: entry.id,
      title: entry.text,
      detail: `${entry.kind} · ${entry.state}`,
      month,
      timestamp: entry.updatedAt,
      target,
      isReflection: false,
    });
  }
  for (const reflection of snapshot.dailyReflections) {
    if (!reflection.text) continue;
    const month = monthOfDate(reflection.date);
    items.push({
      id: `daily-${reflection.date}`,
      entryId: null,
      title: reflection.text,
      detail: `日反思 · ${reflection.date}`,
      month,
      timestamp: reflection.updatedAt,
      target: { kind: "daily", date: dateView(reflection.date, 0) },
      isReflection: true,
    });
  }
  for (const reflection of snapshot.monthlyReflections) {
    const title = [reflection.review, reflection.nextFocus].filter(Boolean).join("\n");
    if (!title) continue;
    items.push({
      id: `monthly-${monthIso(reflection.month)}`,
      entryId: null,
      title,
      detail: `月度反思 · ${monthTitle(reflection.month)}`,
      month: reflection.month,
      timestamp: reflection.updatedAt,
      target: { kind: "monthly", month: reflection.month },
      isReflection: true,
    });
  }
  const needle = query.trim().toLowerCase();
  return {
    items: needle
      ? items.filter((item) =>
          `${item.title}\n${item.detail}`.toLowerCase().includes(needle),
        )
      : items,
  };
}

function makeBridge(initial: JournalSnapshot = baseSnapshot) {
  let desktopSettings: DesktopSettingsView = {
    frame: null,
    pinned: false,
    fontScale: 1,
    appearance: "paper",
    trayAvailable: true,
    revision: 0,
    settingsError: null,
  };
  return {
    loadSnapshot: vi.fn(async () => initial),
    reloadJournal: vi.fn(async () => initial),
    loadStartupMigrationReport: vi.fn(async () => null as MigrationReportView | null),
    retryMigration: vi.fn(
      async (): Promise<MigrationOutcomeView> => ({
        snapshot: initial,
        report: emptyReport(),
      }),
    ),
    addRapidEntry: vi.fn(async (_request: AddRapidEntryRequest) => initial),
    toggleTaskCompletion: vi.fn(
      async (_request: ToggleTaskCompletionRequest) => initial,
    ),
    deleteEntry: vi.fn(async (_request: DeleteEntryRequest) => initial),
    shiftLocalDate: vi.fn(async (request: ShiftLocalDateRequest) =>
      dateView(request.date, request.offsetDays),
    ),
    addMonthlyEntry: vi.fn(async (_request: AddMonthlyEntryRequest) => initial),
    addFutureEntry: vi.fn(async (_request: AddFutureEntryRequest) => initial),
    cancelEntry: vi.fn(async (_request: CancelEntryRequest) => initial),
    reopenEntry: vi.fn(async (_request: ReopenEntryRequest) => initial),
    migrateEntry: vi.fn(async (_request: MigrateEntryRequest) => initial),
    moveEntry: vi.fn(async (_request: MoveEntryRequest) => initial),
    migrateMonthOpenTasks: vi.fn(
      async (_request: MigrateMonthOpenTasksRequest) => initial,
    ),
    getMonthCalendar: vi.fn(async (request: MonthCalendarRequest) =>
      makeCalendarView(addMonths(request.month, request.offsetMonths), initial),
    ),
    getFutureRange: vi.fn(async (request: FutureRangeRequest) =>
      makeFutureRange(request.anchor, request.offsetRanges),
    ),
    getTaskActionOptions: vi.fn(async (request: TaskActionOptionsRequest) =>
      makeTaskActionOptions(request),
    ),
    createCollection: vi.fn(async (_request: CreateCollectionRequest) => initial),
    updateCollection: vi.fn(async (_request: UpdateCollectionRequest) => initial),
    archiveCollection: vi.fn(async (_request: ArchiveCollectionRequest) => initial),
    deleteCollection: vi.fn(async (_request: DeleteCollectionRequest) => initial),
    addCollectionEntry: vi.fn(async (_request: AddCollectionEntryRequest) => initial),
    updateEntry: vi.fn(async (_request: UpdateEntryRequest) => initial),
    updateEntryCollections: vi.fn(
      async (_request: UpdateEntryCollectionsRequest) => initial,
    ),
    removeEntryFromCollection: vi.fn(
      async (_request: RemoveEntryFromCollectionRequest) => initial,
    ),
    setTaskEvent: vi.fn(async (_request: SetTaskEventRequest) => initial),
    saveDailyReflection: vi.fn(
      async (_request: SaveDailyReflectionRequest): Promise<ReflectionSaveView> => ({
        snapshot: initial,
        outcome: "saved",
      }),
    ),
    saveMonthlyReflection: vi.fn(
      async (_request: SaveMonthlyReflectionRequest): Promise<ReflectionSaveView> => ({
        snapshot: initial,
        outcome: "saved",
      }),
    ),
    getIndex: vi.fn(async (request: IndexRequest) =>
      makeIndexView(initial, request.query),
    ),
    getDesktopSettings: vi.fn(async () => desktopSettings),
    updateAppearance: vi.fn(async (request: UpdateAppearanceRequest) => {
      desktopSettings = {
        ...desktopSettings,
        revision: desktopSettings.revision + 1,
        fontScale:
          request.fontScale !== null ? request.fontScale : desktopSettings.fontScale,
        appearance:
          request.appearance !== null
            ? request.appearance
            : desktopSettings.appearance,
      };
      return desktopSettings;
    }),
    setAlwaysOnTop: vi.fn(async (request: SetAlwaysOnTopRequest) => {
      desktopSettings = {
        ...desktopSettings,
        revision: desktopSettings.revision + 1,
        pinned: request.pinned,
      };
      return desktopSettings;
    }),
    resetWindowSize: vi.fn(async () => desktopSettings),
    resetWindowPosition: vi.fn(async () => desktopSettings),
    retrySettingsSave: vi.fn(async () => desktopSettings),
    hideMainWindow: vi.fn(async () => {}),
    quitApp: vi.fn(async () => {}),
    subscribeDesktopEvents: vi.fn((_handlers: DesktopEventHandlers) => () => {}),
  } satisfies JournalBridge;
}

async function renderApp(bridge = makeBridge()) {
  render(<App bridge={bridge} />);
  await screen.findByRole("heading", { name: "日记" });
  return bridge;
}

function chooseAppearanceMode(dialog: HTMLElement, optionName: string) {
  fireEvent.click(within(dialog).getByRole("combobox", { name: "外观模式" }));
  fireEvent.click(screen.getByRole("option", { name: optionName }));
}

describe("stage 2.1 main window and journal shell", () => {
  it("renders the compact masthead, primary and secondary navigation in one window", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);

    expect(screen.getByText("星期三")).toBeTruthy();
    expect(screen.getByText("2026年12月")).toBeTruthy();
    expect(screen.getByText("23", { selector: ".day-number" })).toBeTruthy();
    expect(screen.getByText("今天 4 条记录 · 1 项未完成")).toBeTruthy();
    expect(screen.getByRole("navigation", { name: "主导航" })).toBeTruthy();
    const journalTab = screen.getByRole("button", { name: "日志" });
    expect(journalTab.getAttribute("aria-current")).toBe("page");
    expect(within(screen.getByRole("navigation", { name: "主导航" })).getByRole("button", { name: "合集" })).toBeTruthy();
    expect(screen.getByRole("button", { name: "索引" })).toBeTruthy();

    expect(screen.getByRole("navigation", { name: "日志视图" })).toBeTruthy();
    expect(screen.getByRole("button", { name: "日记" }).getAttribute("aria-pressed")).toBe(
      "true",
    );
    expect(screen.getByText("2026年12月23日 · 星期三")).toBeTruthy();
    expect(screen.getByText(/快速记录：• 任务/)).toBeTruthy();
    expect(document.querySelector(".footer-summary")?.textContent).toBe(
      "日志 · 快速记录 • 任务  ○ 事件  – 笔记",
    );
    expect(screen.getByText("⌘1 日志 · ⌘2 合集 · ⌘3 索引")).toBeTruthy();
    expect(bridge.loadSnapshot).toHaveBeenCalledTimes(1);

    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    expect(screen.getByRole("heading", { name: "月日志", level: 2 })).toBeTruthy();
    expect(
      screen.getByText("月历中高亮日期已有记录，点击日期可进入当天日记。"),
    ).toBeTruthy();
    expect(screen.queryByRole("heading", { name: "日记" })).toBeNull();
    await waitFor(() => {
      expect(screen.getByText("2026年12月 · 月日志")).toBeTruthy();
    });

    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    expect(screen.getByRole("heading", { name: "未来日志", level: 2 })).toBeTruthy();
    await waitFor(() => {
      expect(screen.getByText("2026年12月 – 2027年5月")).toBeTruthy();
    });

    fireEvent.click(within(screen.getByRole("navigation", { name: "主导航" })).getByRole("button", { name: "合集" }));
    expect(screen.getByRole("heading", { name: "合集", level: 2 })).toBeTruthy();
    expect(
      screen.getByText(/把相关的任务、事件和笔记汇聚到一起/),
    ).toBeTruthy();
    expect(screen.getByText("1 个合集")).toBeTruthy();
    expect(screen.getByText("合集 · 引用同一条记录，不复制内容")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "索引" }));
    expect(await screen.findByRole("heading", { name: "索引", level: 2 })).toBeTruthy();
    expect(await screen.findByText(/共 \d+ 条索引/)).toBeTruthy();
    expect(screen.getByText("索引 · 自动汇总日志、合集与反思")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "日志" }));
    expect(
      screen.getByRole("button", { name: "未来日志" }).getAttribute("aria-pressed"),
    ).toBe("true");
    fireEvent.click(screen.getByRole("button", { name: "日记" }));
    expect(screen.getByRole("heading", { name: "日记", level: 2 })).toBeTruthy();
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("switches primary tabs with Meta/Ctrl+1/2/3 shortcuts", async () => {
    await renderApp();
    fireEvent.keyDown(window, { key: "2", metaKey: true });
    expect(screen.getByRole("heading", { name: "合集", level: 2 })).toBeTruthy();
    fireEvent.keyDown(window, { key: "3", ctrlKey: true });
    expect(await screen.findByRole("heading", { name: "索引", level: 2 })).toBeTruthy();
    fireEvent.keyDown(window, { key: "1", metaKey: true });
    expect(screen.getByRole("heading", { name: "日记", level: 2 })).toBeTruthy();
  });

  it("renders the diary entry list, event grouping and row actions", async () => {
    await renderApp();
    const rows = document.querySelectorAll(".entry-row");
    expect(rows).toHaveLength(4);
    expect(screen.getByText("写周报")).toBeTruthy();
    expect(screen.getByText("产品评审")).toBeTruthy();
    expect(screen.getByText("准备材料")).toBeTruthy();
    expect(screen.getByText("灵感")).toBeTruthy();
    expect(screen.queryByText("明天任务")).toBeNull();
    expect(screen.getByText("今日记录（4）")).toBeTruthy();

    const eventRow = screen.getByTestId("entry-event-1");
    expect(screen.getByTestId("entry-task-child").classList.contains("nested")).toBe(true);
    expect(within(eventRow).getByText(/归属任务（1）：•× 准备材料（已完成）/)).toBeTruthy();
    expect(
      screen.getByText("合集：项目 · 归属事件：○ 产品评审"),
    ).toBeTruthy();

    const openRow = screen.getByTestId("entry-task-open");
    expect(within(openRow).getByRole("button", { name: "完成" })).toBeTruthy();
    expect(within(openRow).getByRole("button", { name: "删除" })).toBeTruthy();
    const completedRow = screen.getByTestId("entry-task-child");
    expect(within(completedRow).getByRole("button", { name: "重开" })).toBeTruthy();
    expect(completedRow.querySelector(".entry-text.done")).toBeTruthy();
    const noteRow = screen.getByTestId("entry-note-1");
    expect(within(noteRow).queryByRole("button", { name: "完成" })).toBeNull();
  });
});

describe("stage 2.1 daily log interactions", () => {
  it("submits raw rapid text with the selected kind and record date, then clears on success", async () => {
    const bridge = makeBridge();
    const addedEntry: JournalEntry = {
      id: "task-new",
      kind: "task",
      state: "open",
      text: "• 买牛奶",
      location: { kind: "daily", date: "2026-12-23" },
      collectionIds: [],
      createdAt: "2026-12-23T02:00:00.000Z",
      updatedAt: "2026-12-23T02:00:00.000Z",
    };
    bridge.addRapidEntry.mockResolvedValueOnce({
      ...baseSnapshot,
      revision: 8,
      entries: [...baseEntries, addedEntry],
    });
    await renderApp(bridge);

    expect(screen.getByLabelText("记录日期")).toHaveProperty("value", "2026-12-23");
    const input = screen.getByLabelText("快速记录内容");
    fireEvent.change(input, { target: { value: "  • 买牛奶 " } });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));

    await waitFor(() => {
      expect(bridge.addRapidEntry).toHaveBeenCalledWith({
        expectedRevision: 7,
        pageDate: "2026-12-23",
        kind: "task",
        rawText: "  • 买牛奶 ",
        recordDate: "2026-12-23",
        collectionIds: [],
        eventId: null,
      });
    });
    await waitFor(() => {
      expect((screen.getByLabelText("快速记录内容") as HTMLInputElement).value).toBe("");
    });
    expect(screen.getByText("• 买牛奶")).toBeTruthy();

    bridge.addRapidEntry.mockResolvedValueOnce({
      ...baseSnapshot,
      revision: 9,
      entries: [
        ...baseEntries,
        { ...addedEntry, text: "○ 客户会议", kind: "event", location: { kind: "daily", date: "2026-12-25" } },
      ],
    });
    fireEvent.click(screen.getByRole("button", { name: "○ 事件" }));
    fireEvent.change(screen.getByLabelText("记录日期"), {
      target: { value: "2026-12-25" },
    });
    fireEvent.change(screen.getByLabelText("快速记录内容"), {
      target: { value: "○ 客户会议" },
    });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));
    await waitFor(() => {
      expect(bridge.addRapidEntry).toHaveBeenLastCalledWith({
        expectedRevision: 8,
        pageDate: "2026-12-23",
        kind: "event",
        rawText: "○ 客户会议",
        recordDate: "2026-12-25",
        collectionIds: [],
        eventId: null,
      });
    });
    expect((await screen.findByRole("status")).textContent).toContain("已记录到 2026-12-25");

    bridge.addRapidEntry.mockResolvedValueOnce({
      ...baseSnapshot,
      revision: 10,
      entries: [
        ...baseEntries,
        { ...addedEntry, text: "只记录想法", kind: "note" },
      ],
    });
    fireEvent.click(screen.getByRole("button", { name: "– 笔记" }));
    expect(screen.queryByLabelText("记录日期")).toBeNull();
    fireEvent.change(screen.getByLabelText("快速记录内容"), {
      target: { value: "只记录想法" },
    });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));
    await waitFor(() => {
      expect(bridge.addRapidEntry).toHaveBeenLastCalledWith({
        expectedRevision: 9,
        pageDate: "2026-12-23",
        kind: "note",
        rawText: "只记录想法",
        recordDate: null,
        collectionIds: [],
        eventId: null,
      });
    });
  });

  it("keeps the rapid draft, shows save failure feedback and reloads the snapshot on failure", async () => {
    const bridge = makeBridge();
    bridge.addRapidEntry.mockRejectedValueOnce(new Error("磁盘已满，保存失败"));
    await renderApp(bridge);

    const input = screen.getByLabelText("快速记录内容");
    fireEvent.change(input, { target: { value: "失败后保留的草稿" } });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));

    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("磁盘已满，保存失败");
    expect((screen.getByLabelText("快速记录内容") as HTMLInputElement).value).toBe(
      "失败后保留的草稿",
    );
    await waitFor(() => expect(bridge.loadSnapshot).toHaveBeenCalledTimes(2));
  });

  it("refreshes stale revisions after rejection so the next submission uses the latest revision", async () => {
    const bridge = makeBridge();
    const refreshed: JournalSnapshot = {
      ...baseSnapshot,
      revision: 8,
      entries: [
        ...baseEntries,
        {
          id: "other-device",
          kind: "note",
          state: "open",
          text: "另一窗口新增",
          location: { kind: "daily", date: "2026-12-23" },
          collectionIds: [],
          createdAt: "2026-12-23T02:30:00.000Z",
          updatedAt: "2026-12-23T02:30:00.000Z",
        },
      ],
    };
    bridge.loadSnapshot
      .mockResolvedValueOnce(baseSnapshot)
      .mockResolvedValueOnce(refreshed);
    bridge.addRapidEntry
      .mockRejectedValueOnce(
        new Error("界面数据已过期（当前修订号 8，提交修订号 7），请重新载入后再操作"),
      )
      .mockResolvedValueOnce({ ...refreshed, revision: 9 });
    await renderApp(bridge);

    const input = screen.getByLabelText("快速记录内容");
    fireEvent.change(input, { target: { value: "保留的输入" } });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));

    expect((await screen.findByRole("alert")).textContent).toContain("界面数据已过期");
    await waitFor(() => expect(screen.getByText("另一窗口新增")).toBeTruthy());
    expect((screen.getByLabelText("快速记录内容") as HTMLInputElement).value).toBe(
      "保留的输入",
    );

    fireEvent.click(screen.getByRole("button", { name: "记录" }));
    await waitFor(() => {
      expect(bridge.addRapidEntry).toHaveBeenLastCalledWith(
        expect.objectContaining({ expectedRevision: 8, rawText: "保留的输入" }),
      );
    });
    await waitFor(() => {
      expect((screen.getByLabelText("快速记录内容") as HTMLInputElement).value).toBe("");
    });
  });

  it("ignores Enter during Chinese IME composition and submits after composition ends", async () => {
    const bridge = makeBridge();
    bridge.addRapidEntry.mockResolvedValueOnce({ ...baseSnapshot, revision: 8 });
    await renderApp(bridge);

    const input = screen.getByLabelText("快速记录内容");
    fireEvent.change(input, { target: { value: "zhongwen" } });
    fireEvent.compositionStart(input);
    fireEvent.keyDown(input, { key: "Enter", code: "Enter", keyCode: 229 });
    await Promise.resolve();
    expect(bridge.addRapidEntry).not.toHaveBeenCalled();
    expect((screen.getByLabelText("快速记录内容") as HTMLInputElement).value).toBe(
      "zhongwen",
    );

    fireEvent.compositionEnd(input);
    fireEvent.keyDown(input, { key: "Enter", code: "Enter", keyCode: 229 });
    await Promise.resolve();
    expect(bridge.addRapidEntry).not.toHaveBeenCalled();

    fireEvent.keyDown(input, { key: "Enter", code: "Enter" });
    await waitFor(() => {
      expect(bridge.addRapidEntry).toHaveBeenCalledWith(
        expect.objectContaining({ rawText: "zhongwen", kind: "task" }),
      );
    });
    await waitFor(() => {
      expect((screen.getByLabelText("快速记录内容") as HTMLInputElement).value).toBe("");
    });
  });

  it("toggles task completion with the snapshot revision", async () => {
    const bridge = makeBridge();
    const completedSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 8,
      entries: baseEntries.map((entry) =>
        entry.id === "task-open" ? { ...entry, state: "completed" } : entry,
      ),
    };
    bridge.toggleTaskCompletion.mockResolvedValueOnce(completedSnapshot);
    await renderApp(bridge);

    const openRow = screen.getByTestId("entry-task-open");
    fireEvent.click(within(openRow).getByRole("button", { name: "完成" }));
    await waitFor(() => {
      expect(bridge.toggleTaskCompletion).toHaveBeenCalledWith({
        expectedRevision: 7,
        entryId: "task-open",
      });
    });
    expect(
      await within(screen.getByTestId("entry-task-open")).findByRole("button", {
        name: "重开",
      }),
    ).toBeTruthy();

    const staleBridge = makeBridge();
    staleBridge.toggleTaskCompletion.mockRejectedValueOnce(
      new Error("界面数据已过期（当前修订号 9，提交修订号 7），请重新载入后再操作"),
    );
    cleanup();
    await renderApp(staleBridge);
    fireEvent.click(
      within(screen.getByTestId("entry-task-open")).getByRole("button", { name: "完成" }),
    );
    expect((await screen.findByRole("alert")).textContent).toContain("界面数据已过期");
    await waitFor(() => expect(staleBridge.loadSnapshot).toHaveBeenCalledTimes(2));
  });

  it("deletes entries only after inline confirmation and supports cancelling", async () => {
    const bridge = makeBridge();
    const deletedSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 8,
      entries: baseEntries.filter((entry) => entry.id !== "note-1"),
    };
    bridge.deleteEntry.mockResolvedValueOnce(deletedSnapshot);
    await renderApp(bridge);

    const noteRow = screen.getByTestId("entry-note-1");
    fireEvent.click(within(noteRow).getByRole("button", { name: "删除" }));
    expect(within(noteRow).getByText("删除这条记录？")).toBeTruthy();
    expect(within(noteRow).getByText("「灵感」删除后无法恢复。")).toBeTruthy();
    fireEvent.click(within(noteRow).getByRole("button", { name: "取消" }));
    expect(bridge.deleteEntry).not.toHaveBeenCalled();
    expect(within(noteRow).queryByText("删除这条记录？")).toBeNull();

    fireEvent.click(within(noteRow).getByRole("button", { name: "删除" }));
    const confirmGroup = within(noteRow).getByRole("group", { name: "确认删除" });
    fireEvent.click(within(confirmGroup).getByRole("button", { name: "删除" }));

    await waitFor(() => {
      expect(bridge.deleteEntry).toHaveBeenCalledWith({
        expectedRevision: 7,
        entryId: "note-1",
      });
    });
    await waitFor(() => {
      expect(screen.queryByText("灵感")).toBeNull();
    });
  });

  it("switches dates through the Rust date command and filters entries", async () => {
    const bridge = await renderApp();
    fireEvent.click(screen.getByRole("button", { name: "后一天 ›" }));
    await waitFor(() => {
      expect(bridge.shiftLocalDate).toHaveBeenCalledWith({
        date: "2026-12-23",
        offsetDays: 1,
      });
    });
    expect(await screen.findByText("2026年12月24日 · 星期四")).toBeTruthy();
    expect(screen.getByText("明天任务")).toBeTruthy();
    expect(screen.queryByText("写周报")).toBeNull();

    fireEvent.click(screen.getByRole("button", { name: "今天" }));
    await waitFor(() => {
      expect(bridge.shiftLocalDate).toHaveBeenLastCalledWith({
        date: "2026-12-23",
        offsetDays: 0,
      });
    });
    expect(await screen.findByText("2026年12月23日 · 星期三")).toBeTruthy();

    fireEvent.change(screen.getByLabelText("日记日期"), {
      target: { value: "2027-01-01" },
    });
    await waitFor(() => {
      expect(bridge.shiftLocalDate).toHaveBeenLastCalledWith({
        date: "2027-01-01",
        offsetDays: 0,
      });
    });
    expect(await screen.findByText("2027年1月1日 · 星期五")).toBeTruthy();
    expect(screen.getByText("这一天还没有记录。用上方的 •、○、– 写下第一行。")).toBeTruthy();
    expect(screen.getByText("2027年1月1日记录（0）")).toBeTruthy();
    expect(screen.queryByText("今日记录（0）")).toBeNull();
    expect(screen.getByLabelText("记录日期")).toHaveProperty("value", "2027-01-01");
  });
});

describe("stage 2.1 write protection, readonly and appearance", () => {
  it("shows the protection banner, disables edits and reloads on action", async () => {
    const bridge = makeBridge();
    const protectedSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      writable: false,
      loadState: "unknownEnumValue",
      writeProtection: {
        kind: "unknownEnumValue",
        title: "日志包含未知类型",
        message: "已禁止写入以保护原文件",
        canRetryMigration: false,
      },
    };
    bridge.loadSnapshot.mockResolvedValue(protectedSnapshot);
    bridge.reloadJournal.mockResolvedValue({ ...baseSnapshot, revision: 8 });
    await renderApp(bridge);

    const banner = screen.getByRole("alert", { name: "数据写保护提示" });
    expect(banner.textContent).toContain("日志包含未知类型：已禁止写入以保护原文件");
    expect(screen.getByLabelText("快速记录内容")).toHaveProperty("disabled", true);
    expect(screen.getByRole("button", { name: "记录" })).toHaveProperty("disabled", true);
    expect(screen.getByRole("button", { name: "• 任务" })).toHaveProperty("disabled", true);
    expect(
      within(screen.getByTestId("entry-task-open")).getByRole("button", { name: "完成" }),
    ).toHaveProperty("disabled", true);
    expect(
      within(screen.getByTestId("entry-task-open")).getByRole("button", { name: "删除" }),
    ).toHaveProperty("disabled", true);

    fireEvent.click(screen.getByRole("button", { name: "重新载入" }));
    await waitFor(() => expect(bridge.reloadJournal).toHaveBeenCalledTimes(1));
    await waitFor(() => {
      expect(screen.queryByRole("alert", { name: "数据写保护提示" })).toBeNull();
    });
    expect(screen.getByLabelText("快速记录内容")).toHaveProperty("disabled", false);
    expect(screen.getByRole("button", { name: "记录" })).toHaveProperty("disabled", false);
  });

  it("uses retry migration for a migration-failed protection banner", async () => {
    const bridge = makeBridge();
    bridge.loadSnapshot.mockResolvedValue({
      ...baseSnapshot,
      writable: false,
      writeProtection: {
        kind: "legacyMigrationFailed",
        title: "旧版数据迁移未完成",
        message: "已暂停写入",
        canRetryMigration: true,
      },
    });
    bridge.retryMigration.mockResolvedValue({
      snapshot: { ...baseSnapshot, revision: 8 },
      report: emptyReport({ performed: true }),
    });
    await renderApp(bridge);

    fireEvent.click(screen.getByRole("button", { name: "重新尝试迁移" }));
    await waitFor(() => expect(bridge.retryMigration).toHaveBeenCalledTimes(1));
    expect(bridge.reloadJournal).not.toHaveBeenCalled();
    await waitFor(() => {
      expect(screen.queryByRole("alert", { name: "数据写保护提示" })).toBeNull();
    });
  });

  it("disables editing in readonly preview and allows reloading external modification notices", async () => {
    const bridge = makeBridge();
    bridge.loadSnapshot.mockResolvedValue({
      ...baseSnapshot,
      readOnly: true,
      writable: false,
      dataMode: "readOnlyPreview",
      writeProtection: {
        kind: "externalModification",
        title: "日志已在外部修改",
        message: "检测到磁盘上的日志已被外部修改",
        canRetryMigration: false,
      },
    });
    bridge.reloadJournal.mockResolvedValue(baseSnapshot);
    await renderApp(bridge);

    expect(screen.getByRole("alert", { name: "数据写保护提示" }).textContent).toContain(
      "日志已在外部修改：检测到磁盘上的日志已被外部修改",
    );
    expect(screen.getByLabelText("快速记录内容")).toHaveProperty("disabled", true);
    expect(screen.getByRole("button", { name: "记录" })).toHaveProperty("disabled", true);
    expect(
      within(screen.getByTestId("entry-task-child")).getByRole("button", { name: "重开" }),
    ).toHaveProperty("disabled", true);
    fireEvent.click(screen.getByRole("button", { name: "重新载入" }));
    await waitFor(() => expect(bridge.reloadJournal).toHaveBeenCalledTimes(1));
  });

  it("reserves global font-scale and appearance settings with clamping and CSS variables", () => {
    expect(clampFontScale(0.5)).toBe(0.75);
    expect(clampFontScale(2.5)).toBe(2);
    expect(clampFontScale(1.026)).toBe(1.05);
    expect(clampFontScale(Number.NaN)).toBe(1);
    expect(fontScalePercent(1.37)).toBe(135);
    expect(
      normalizeAppearanceSettings({ fontScale: 9, mode: "system" }),
    ).toEqual({ fontScale: 2, mode: "system" });
    expect(normalizeAppearanceSettings(null)).toEqual({ fontScale: 1, mode: "paper" });

    const applied = applyAppearanceSettings({ fontScale: 1.35, mode: "dark" });
    expect(applied).toEqual({ fontScale: 1.35, mode: "dark" });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.35");
    expect(document.documentElement.dataset.appearance).toBe("dark");
  });

  it("shows a readable load failure and recovers through retry", async () => {
    const bridge = makeBridge();
    bridge.loadSnapshot
      .mockRejectedValueOnce(new Error("bridge offline"))
      .mockResolvedValueOnce(baseSnapshot);
    render(<App bridge={bridge} />);

    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("无法读取日志");
    expect(alert.textContent).toContain("bridge offline");
    fireEvent.click(screen.getByRole("button", { name: "重试" }));
    expect(await screen.findByRole("heading", { name: "日记" })).toBeTruthy();
  });

  it("applies the default appearance CSS variable when the app loads", async () => {
    await renderApp();
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1");
    expect(document.documentElement.dataset.appearance).toBe("paper");
  });
});


describe("stage 2.1 follow-up unified state, feedback and date refresh", () => {
  it("keeps rapid drafts across journal and primary page switches, per date", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);

    const input = screen.getByLabelText("快速记录内容");
    fireEvent.change(input, { target: { value: "尚未提交的草稿" } });
    fireEvent.click(screen.getByRole("button", { name: "○ 事件" }));
    fireEvent.change(screen.getByLabelText("记录日期"), {
      target: { value: "2026-12-28" },
    });

    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    expect(screen.getByRole("heading", { name: "月日志", level: 2 })).toBeTruthy();
    fireEvent.click(within(screen.getByRole("navigation", { name: "主导航" })).getByRole("button", { name: "合集" }));
    expect(screen.getByRole("heading", { name: "合集", level: 2 })).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "日志" }));
    expect(
      screen.getByRole("button", { name: "月日志" }).getAttribute("aria-pressed"),
    ).toBe("true");

    fireEvent.click(screen.getByRole("button", { name: "日记" }));
    expect(screen.getByLabelText("快速记录内容")).toHaveProperty(
      "value",
      "尚未提交的草稿",
    );
    expect(screen.getByRole("button", { name: "○ 事件" }).getAttribute("aria-pressed")).toBe(
      "true",
    );
    expect(screen.getByLabelText("记录日期")).toHaveProperty("value", "2026-12-28");

    fireEvent.click(screen.getByRole("button", { name: "后一天 ›" }));
    await waitFor(() => {
      expect(bridge.shiftLocalDate).toHaveBeenCalledWith({
        date: "2026-12-23",
        offsetDays: 1,
      });
    });
    expect(screen.getByLabelText("快速记录内容")).toHaveProperty("value", "");

    fireEvent.click(screen.getByRole("button", { name: "‹ 前一天" }));
    await waitFor(() => {
      expect(bridge.shiftLocalDate).toHaveBeenLastCalledWith({
        date: "2026-12-24",
        offsetDays: -1,
      });
    });
    expect(screen.getByLabelText("快速记录内容")).toHaveProperty(
      "value",
      "尚未提交的草稿",
    );
  });

  it("clears only submitted text after save succeeds while keeping newer typing", async () => {
    const bridge = makeBridge();
    let resolveSave: ((snapshot: JournalSnapshot) => void) | undefined;
    bridge.addRapidEntry.mockImplementationOnce(
      () =>
        new Promise<JournalSnapshot>((resolve) => {
          resolveSave = resolve;
        }),
    );
    await renderApp(bridge);

    const input = screen.getByLabelText("快速记录内容");
    fireEvent.change(input, { target: { value: "已提交文本" } });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));
    expect(bridge.addRapidEntry).toHaveBeenCalledWith(
      expect.objectContaining({ rawText: "已提交文本" }),
    );

    fireEvent.change(input, { target: { value: "保存期间的新草稿" } });
    await act(async () => {
      resolveSave?.({ ...baseSnapshot, revision: 8 });
    });
    await waitFor(() => {
      expect(screen.getByLabelText("快速记录内容")).toHaveProperty(
        "value",
        "保存期间的新草稿",
      );
    });
  });

  it("preserves scroll positions independently for each page", async () => {
    await renderApp();
    const area = document.querySelector(".scroll-area") as HTMLDivElement;
    area.scrollTop = 135;
    fireEvent.scroll(area);

    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await waitFor(() => expect(area.scrollTop).toBe(0));
    area.scrollTop = 42;
    fireEvent.scroll(area);

    fireEvent.click(within(screen.getByRole("navigation", { name: "主导航" })).getByRole("button", { name: "合集" }));
    await waitFor(() => expect(area.scrollTop).toBe(0));
    area.scrollTop = 18;
    fireEvent.scroll(area);

    fireEvent.click(screen.getByRole("button", { name: "日志" }));
    fireEvent.click(screen.getByRole("button", { name: "日记" }));
    await waitFor(() => expect(area.scrollTop).toBe(135));

    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await waitFor(() => expect(area.scrollTop).toBe(42));
  });

  it("shows loadIssue and recovered corrupt backup feedback", async () => {
    const bridge = makeBridge();
    bridge.loadSnapshot.mockResolvedValue({
      ...baseSnapshot,
      loadState: "recoveredFromCorruption",
      loadIssue: "日志文件损坏（格式错误），已备份为 journal.corrupt-1.json 并重新开始",
      corruptBackupFileName: "journal.corrupt-1.json",
      entries: [],
    });
    await renderApp(bridge);
    const notice = screen.getByRole("status", { name: "日志状态提示" });
    expect(notice.textContent).toContain("日志文件损坏（格式错误）");
    expect(notice.textContent).toContain("损坏日志备份：journal.corrupt-1.json");
  });

  it("renders partial startup migration errors, pending sources and retry outcome", async () => {
    const bridge = makeBridge();
    const partialReport = emptyReport({
      performed: true,
      importedTodos: 2,
      issues: ["weekly-plans.json 迁移失败：格式错误；原文件与备份未改动，将在下次启动重试"],
      pendingSources: ["weekly-plans.json"],
    });
    bridge.loadStartupMigrationReport.mockResolvedValue(partialReport);
    const loaded: JournalSnapshot = {
      ...baseSnapshot,
      writable: false,
      writeProtection: {
        kind: "legacyMigrationFailed",
        title: "旧版数据迁移未完成",
        message: "存在待迁移数据",
        canRetryMigration: true,
      },
    };
    bridge.loadSnapshot.mockResolvedValue(loaded);
    bridge.retryMigration.mockResolvedValue({
      snapshot: { ...baseSnapshot, revision: 9 },
      report: emptyReport({
        performed: true,
        importedTodos: 3,
        importedOccurrences: 1,
      }),
    });
    await renderApp(bridge);

    const reportNotice = await screen.findByRole("alert", { name: "迁移报告" });
    expect(reportNotice.textContent).toContain("部分旧版数据迁移未完成");
    expect(reportNotice.textContent).toContain("weekly-plans.json 迁移失败");
    expect(reportNotice.textContent).toContain("待迁移文件：weekly-plans.json");

    fireEvent.click(screen.getByRole("button", { name: "重新尝试迁移" }));
    await waitFor(() => expect(bridge.retryMigration).toHaveBeenCalledTimes(1));
    await waitFor(() => {
      expect(screen.queryByRole("alert", { name: "数据写保护提示" })).toBeNull();
    });
    const completed = await screen.findByRole("status", { name: "迁移报告" });
    expect(completed.textContent).toContain("旧版数据迁移完成");
    expect(completed.textContent).toContain("导入待办 3 条");
  });

  it("refreshes today on window reactivation without changing a browsed historical date", async () => {
    const bridge = makeBridge();
    const nextToday = dateView("2026-12-24", 0);
    const refreshedSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      today: nextToday,
    };
    bridge.loadSnapshot
      .mockResolvedValueOnce(baseSnapshot)
      .mockResolvedValueOnce(refreshedSnapshot)
      .mockResolvedValue({ ...refreshedSnapshot, today: dateView("2026-12-25", 0) });
    await renderApp(bridge);
    expect(screen.getByText("2026年12月23日 · 星期三")).toBeTruthy();

    await act(async () => {
      window.dispatchEvent(new Event("focus"));
      await Promise.resolve();
    });
    await waitFor(() => {
      expect(screen.getByText("2026年12月24日 · 星期四")).toBeTruthy();
    });
    expect(screen.getByText("24", { selector: ".day-number" })).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "‹ 前一天" }));
    await waitFor(() => {
      expect(screen.getByText("2026年12月23日 · 星期三")).toBeTruthy();
    });
    await act(async () => {
      window.dispatchEvent(new Event("pageshow"));
      await Promise.resolve();
    });
    await waitFor(() => {
      expect(screen.getByText("25", { selector: ".day-number" })).toBeTruthy();
    });
    expect(screen.getByText("2026年12月23日 · 星期三")).toBeTruthy();
  });

  it("schedules a refresh at local midnight and calculates the delay", async () => {
    const now = new Date(2026, 11, 23, 23, 59, 58, 0);
    expect(millisecondsUntilNextLocalMidnight(now)).toBe(3000);
    expect(millisecondsUntilNextLocalMidnight(new Date(2026, 11, 31, 12, 0, 0, 0))).toBe(
      12 * 60 * 60 * 1000 + 1000,
    );

    vi.useFakeTimers({ toFake: ["Date", "setTimeout", "clearTimeout"] });
    vi.setSystemTime(now);
    const bridge = makeBridge();
    const tomorrow = dateView("2026-12-24", 0);
    bridge.loadSnapshot
      .mockResolvedValueOnce(baseSnapshot)
      .mockResolvedValue({ ...baseSnapshot, today: tomorrow });
    try {
      render(<App bridge={bridge} />);
      await act(async () => {
        await Promise.resolve();
        await Promise.resolve();
      });
      expect(screen.getByText("2026年12月23日 · 星期三")).toBeTruthy();
      await act(async () => {
        await vi.advanceTimersByTimeAsync(3100);
      });
      expect(bridge.loadSnapshot).toHaveBeenCalledTimes(2);
      await act(async () => {
        await Promise.resolve();
      });
      expect(screen.getByText("2026年12月24日 · 星期四")).toBeTruthy();
    } finally {
      vi.useRealTimers();
    }
  });

  it("reducer clears only the submitted draft and preserves newer text", () => {
    let state = createInitialUiState();
    const scope = dailyDraftScope("2026-12-23");
    state = journalUiReducer(state, {
      type: "updateDraft",
      scope,
      patch: { text: "提交中" },
    });
    state = journalUiReducer(state, {
      type: "clearDraftIfSubmitted",
      scope,
      submittedText: "提交中",
    });
    expect(selectDraft(state, scope).text).toBe("");
    state = journalUiReducer(state, {
      type: "updateDraft",
      scope,
      patch: { text: "提交中" },
    });
    state = journalUiReducer(state, {
      type: "updateDraft",
      scope,
      patch: { text: "更新内容" },
    });
    state = journalUiReducer(state, {
      type: "clearDraftIfSubmitted",
      scope,
      submittedText: "提交中",
    });
    expect(selectDraft(state, scope).text).toBe("更新内容");
  });
});

function makeEntry(overrides: Partial<JournalEntry> & Pick<JournalEntry, "id" | "text">): JournalEntry {
  return {
    kind: "task",
    state: "open",
    location: { kind: "daily", date: "2026-12-23" },
    collectionIds: [],
    createdAt: "2026-12-23T01:00:00.000Z",
    updatedAt: "2026-12-23T01:00:00.000Z",
    ...overrides,
  };
}

describe("stage 2.2 monthly log and calendar", () => {
  it("renders calendar highlights, monthly entries, open daily tasks and jumps to a day", async () => {
    const snapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 11,
      dailyReflections: [
        {
          date: "2026-12-23",
          text: "今天推进顺利",
          updatedAt: "2026-12-23T13:00:00.000Z",
        },
      ],
      entries: [
        makeEntry({
          id: "open-22",
          text: "提交报表",
          location: { kind: "daily", date: "2026-12-22" },
        }),
        makeEntry({
          id: "open-24",
          text: "准备演示",
          location: { kind: "daily", date: "2026-12-24" },
        }),
        makeEntry({
          id: "done-23",
          text: "已完成事项",
          state: "completed",
          location: { kind: "daily", date: "2026-12-26" },
        }),
        makeEntry({
          id: "monthly-note",
          kind: "note",
          text: "本月笔记",
          location: { kind: "monthly", month: { year: 2026, month: 12 } },
        }),
        makeEntry({
          id: "monthly-task",
          text: "月志任务",
          location: { kind: "monthly", month: { year: 2026, month: 12 } },
        }),
        makeEntry({
          id: "future-note",
          kind: "note",
          text: "未来笔记",
          location: { kind: "future", month: { year: 2027, month: 1 } },
        }),
      ],
    };
    const bridge = makeBridge(snapshot);
    await renderApp(bridge);

    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    expect(await screen.findByText("2026年12月 · 月日志")).toBeTruthy();
    expect(
      screen.getByText("月历中高亮日期已有记录，点击日期可进入当天日记。"),
    ).toBeTruthy();

    const calendar = screen.getByRole("group", { name: "月历概览" });
    for (const weekday of ["一", "二", "三", "四", "五", "六", "日"]) {
      expect(within(calendar).getByText(weekday)).toBeTruthy();
    }
    const day22 = within(calendar).getByRole("button", {
      name: "2026年12月22日 · 星期二",
    });
    expect(day22.classList.contains("has-entries")).toBe(true);
    expect(day22.classList.contains("has-activity")).toBe(true);
    const day23 = within(calendar).getByRole("button", {
      name: "2026年12月23日 · 星期三",
    });
    expect(day23.classList.contains("is-today")).toBe(true);
    expect(day23.classList.contains("has-activity")).toBe(true);
    expect(day23.classList.contains("has-entries")).toBe(false);
    expect(day23.classList.contains("activity-only")).toBe(true);
    const day25 = within(calendar).getByRole("button", {
      name: "2026年12月25日 · 星期五",
    });
    expect(day25.classList.contains("has-activity")).toBe(false);

    expect(screen.getByText("月志记录（2）")).toBeTruthy();
    expect(screen.getByText("本月日记未完成任务（2）")).toBeTruthy();
    const monthlyTaskRow = screen.getByTestId("entry-monthly-task");
    for (const action of ["完成", "取消", "迁移", "计划", "删除"]) {
      expect(within(monthlyTaskRow).getByRole("button", { name: action })).toBeTruthy();
    }
    const noteRow = screen.getByTestId("entry-monthly-note");
    expect(within(noteRow).getByRole("button", { name: "删除" })).toBeTruthy();
    expect(within(noteRow).queryByRole("button", { name: "完成" })).toBeNull();

    const openRow = screen.getByTestId("entry-open-22");
    expect(within(openRow).getByText("日记 2026-12-22")).toBeTruthy();
    expect(screen.getByTestId("entry-open-24")).toBeTruthy();
    expect(screen.queryByText("已完成事项")).toBeNull();
    expect(screen.queryByText("未来笔记")).toBeNull();
    expect(
      screen.getByRole("button", { name: "全部迁移到下月" }),
    ).toBeTruthy();

    // Clicking a calendar date enters that day's Daily Log in the same window.
    fireEvent.click(day22);
    expect(await screen.findByRole("heading", { name: "日记", level: 2 })).toBeTruthy();
    expect(screen.getByText("2026年12月22日 · 星期二")).toBeTruthy();
    expect(screen.getByText("提交报表")).toBeTruthy();
    expect(screen.getByText("2026年12月22日记录（1）")).toBeTruthy();

    // Returning to Monthly Log restores the selected month.
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    expect(await screen.findByText("2026年12月 · 月日志")).toBeTruthy();
    expect(screen.getByText("月志记录（2）")).toBeTruthy();
  });

  it("navigates months in Rust, remembers per-month drafts and keeps the month on page switches", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");

    const input = screen.getByLabelText("月日志快速记录内容") as HTMLInputElement;
    expect(input.placeholder).toBe("添加月日志条目…");
    expect(screen.queryByLabelText("记录日期")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "– 笔记" }));
    fireEvent.change(input, { target: { value: "十二月草稿" } });

    fireEvent.click(screen.getByRole("button", { name: "‹ 上个月" }));
    await waitFor(() => {
      expect(bridge.getMonthCalendar).toHaveBeenCalledWith({
        month: { year: 2026, month: 12 },
        offsetMonths: -1,
      });
    });
    expect(await screen.findByText("2026年11月 · 月日志")).toBeTruthy();
    const novemberInput = screen.getByLabelText(
      "月日志快速记录内容",
    ) as HTMLInputElement;
    expect(novemberInput.value).toBe("");
    fireEvent.change(novemberInput, { target: { value: "十一月草稿" } });

    fireEvent.click(screen.getByRole("button", { name: "本月" }));
    await waitFor(() => {
      expect(bridge.getMonthCalendar).toHaveBeenCalledWith({
        month: { year: 2026, month: 12 },
        offsetMonths: 0,
      });
    });
    expect(await screen.findByText("2026年12月 · 月日志")).toBeTruthy();
    expect(screen.getByLabelText("月日志快速记录内容")).toHaveProperty(
      "value",
      "十二月草稿",
    );
    expect(
      screen.getByRole("button", { name: "– 笔记" }).getAttribute("aria-pressed"),
    ).toBe("true");

    fireEvent.click(within(screen.getByRole("navigation", { name: "主导航" })).getByRole("button", { name: "合集" }));
    fireEvent.click(screen.getByRole("button", { name: "日志" }));
    expect(screen.getByLabelText("月日志快速记录内容")).toHaveProperty(
      "value",
      "十二月草稿",
    );
    expect(screen.getByText("2026年12月 · 月日志")).toBeTruthy();
  });

  it("adds monthly entries through Rust and retains drafts on failure", async () => {
    const bridge = makeBridge();
    const added = makeEntry({
      id: "monthly-new",
      kind: "event",
      text: "评审",
      location: { kind: "monthly", month: { year: 2026, month: 12 } },
    });
    bridge.addMonthlyEntry.mockResolvedValueOnce({
      ...baseSnapshot,
      revision: 8,
      entries: [...baseEntries, added],
    });
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");

    fireEvent.click(screen.getByRole("button", { name: "○ 事件" }));
    fireEvent.change(screen.getByLabelText("月日志快速记录内容"), {
      target: { value: "○ 评审" },
    });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));
    await waitFor(() => {
      expect(bridge.addMonthlyEntry).toHaveBeenCalledWith({
        expectedRevision: 7,
        month: { year: 2026, month: 12 },
        kind: "event",
        rawText: "○ 评审",
        collectionIds: [],
        eventId: null,
      });
    });
    await waitFor(() => {
      expect(screen.getByLabelText("月日志快速记录内容")).toHaveProperty("value", "");
    });
    expect(screen.getByText("评审")).toBeTruthy();

    bridge.addMonthlyEntry.mockRejectedValueOnce(new Error("月志保存失败"));
    fireEvent.change(screen.getByLabelText("月日志快速记录内容"), {
      target: { value: "失败后保留的月志草稿" },
    });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("月志保存失败");
    expect(screen.getByLabelText("月日志快速记录内容")).toHaveProperty(
      "value",
      "失败后保留的月志草稿",
    );
  });

  it("migrates all open daily tasks of the month with one Rust batch command", async () => {
    const snapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 12,
      entries: [
        makeEntry({
          id: "open-a",
          text: "任务甲",
          location: { kind: "daily", date: "2026-12-22" },
        }),
        makeEntry({
          id: "open-b",
          text: "任务乙",
          location: { kind: "daily", date: "2026-12-24" },
        }),
      ],
    };
    const afterBatch: JournalSnapshot = {
      ...snapshot,
      revision: 13,
      entries: [
        makeEntry({
          id: "open-a",
          text: "任务甲",
          state: "migrated",
          location: { kind: "daily", date: "2026-12-22" },
          migratedToId: "target-a",
        }),
        makeEntry({
          id: "open-b",
          text: "任务乙",
          state: "migrated",
          location: { kind: "daily", date: "2026-12-24" },
          migratedToId: "target-b",
        }),
        makeEntry({
          id: "target-a",
          text: "任务甲",
          location: { kind: "monthly", month: { year: 2027, month: 1 } },
          migratedFromId: "open-a",
        }),
        makeEntry({
          id: "target-b",
          text: "任务乙",
          location: { kind: "monthly", month: { year: 2027, month: 1 } },
          migratedFromId: "open-b",
        }),
      ],
    };
    const bridge = makeBridge(snapshot);
    bridge.migrateMonthOpenTasks.mockResolvedValueOnce(afterBatch);
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");
    expect(screen.getByText("本月日记未完成任务（2）")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "全部迁移到下月" }));
    await waitFor(() => {
      expect(bridge.migrateMonthOpenTasks).toHaveBeenCalledWith({
        expectedRevision: 12,
        month: { year: 2026, month: 12 },
      });
    });
    expect(await screen.findByText("本月日记未完成任务（0）")).toBeTruthy();
    expect(screen.getByText("本月日记没有未完成任务。")).toBeTruthy();
    expect(screen.queryByRole("button", { name: "全部迁移到下月" })).toBeNull();
    expect(screen.getByRole("status").textContent).toContain(
      "已迁移 2 条未完成任务到下月月日志",
    );

    const failureBridge = makeBridge(snapshot);
    failureBridge.migrateMonthOpenTasks.mockRejectedValueOnce(
      new Error("批量保存失败，已全部回滚"),
    );
    cleanup();
    await renderApp(failureBridge);
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");
    fireEvent.click(screen.getByRole("button", { name: "全部迁移到下月" }));
    expect((await screen.findByRole("alert")).textContent).toContain(
      "批量保存失败，已全部回滚",
    );
    expect(screen.getByText("本月日记未完成任务（2）")).toBeTruthy();
    expect(screen.getByRole("button", { name: "全部迁移到下月" })).toBeTruthy();
  });

  it("opens monthly inline migrate options with next-month defaults", async () => {
    const snapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 9,
      entries: [
        makeEntry({
          id: "open-monthly-task",
          text: "迁移我",
          location: { kind: "daily", date: "2026-12-22" },
        }),
      ],
    };
    const bridge = makeBridge(snapshot);
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");
    const row = screen.getByTestId("entry-open-monthly-task");
    fireEvent.click(within(row).getByRole("button", { name: "迁移" }));
    await screen.findByRole("group", { name: "迁移未完成任务：「迁移我」" });
    expect(bridge.getTaskActionOptions).toHaveBeenCalledWith({
      referenceMonth: { year: 2026, month: 12 },
      viewMonth: { year: 2026, month: 12 },
      viewDate: null,
      page: "monthly",
    });
    expect(screen.getByLabelText("目标日期")).toHaveProperty("value", "2027-01-01");
    expect(
      screen.getByRole("combobox", { name: "目标月份" }).textContent,
    ).toContain("2027年1月");
  });
});

describe("stage 2.2 future log, inline migration and task transitions", () => {
  it("renders six future month cards, adds entries, preserves drafts and navigates Ranges", async () => {
    const bridge = makeBridge();
    const futureEntry = makeEntry({
      id: "future-new",
      kind: "event",
      text: "客户发布",
      location: { kind: "future", month: { year: 2027, month: 1 } },
    });
    bridge.addFutureEntry.mockResolvedValueOnce({
      ...baseSnapshot,
      revision: 8,
      entries: [...baseEntries, futureEntry],
    });
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    expect(await screen.findByText("2026年12月 – 2027年5月")).toBeTruthy();
    expect(
      screen.getByText(
        "按月份安排将来的任务、事件和笔记；用「移到」可把到期的条目移入某天或月日志。",
      ),
    ).toBeTruthy();

    const decemberCard = screen.getByRole("region", {
      name: "2026年12月 卡片",
    });
    expect(within(decemberCard).getByRole("heading", { name: "2026年12月" })).toBeTruthy();
    expect(within(decemberCard).getByText("这个月还没有安排。")).toBeTruthy();
    const januaryCard = screen.getByRole("region", { name: "2027年1月 卡片" });
    expect(within(januaryCard).getByText("这个月还没有安排。")).toBeTruthy();
    for (const title of [
      "2027年2月",
      "2027年3月",
      "2027年4月",
      "2027年5月",
    ]) {
      expect(screen.getByRole("region", { name: `${title} 卡片` })).toBeTruthy();
    }

    const januaryInput = within(januaryCard).getByLabelText("在 2027年1月 记录");
    expect(januaryInput.getAttribute("placeholder")).toBe("在 2027年1月 记录…");
    fireEvent.change(januaryInput, { target: { value: "○ 客户发布" } });
    fireEvent.click(
      within(januaryCard).getByRole("button", { name: "添加到本月" }),
    );
    await waitFor(() => {
      expect(bridge.addFutureEntry).toHaveBeenCalledWith({
        expectedRevision: 7,
        month: { year: 2027, month: 1 },
        kind: "task",
        rawText: "○ 客户发布",
        collectionIds: [],
        eventId: null,
      });
    });
    await waitFor(() => {
      expect(
        within(januaryCard).getByLabelText("在 2027年1月 记录"),
      ).toHaveProperty("value", "");
    });
    expect(within(januaryCard).getByText("客户发布")).toBeTruthy();
    expect(within(januaryCard).getByText("1 条")).toBeTruthy();

    // Drafts live in unified state and survive page switches.
    const decemberInput = within(decemberCard).getByLabelText("在 2026年12月 记录");
    fireEvent.change(decemberInput, { target: { value: "未来草稿" } });
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");
    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    expect(await screen.findByText("2026年12月 – 2027年5月")).toBeTruthy();
    expect(
      within(screen.getByRole("region", { name: "2026年12月 卡片" })).getByLabelText(
        "在 2026年12月 记录",
      ),
    ).toHaveProperty("value", "未来草稿");

    fireEvent.click(screen.getByRole("button", { name: "后六个月 ›" }));
    await waitFor(() => {
      expect(bridge.getFutureRange).toHaveBeenCalledWith({
        anchor: { year: 2026, month: 12 },
        offsetRanges: 1,
      });
    });
    expect(await screen.findByText("2027年6月 – 2027年11月")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "回到本月" }));
    await waitFor(() => {
      expect(bridge.getFutureRange).toHaveBeenCalledWith({
        anchor: { year: 2026, month: 12 },
        offsetRanges: 0,
      });
    });
    expect(await screen.findByText("2026年12月 – 2027年5月")).toBeTruthy();
  });

  it("retains future card drafts and shows feedback when adding fails", async () => {
    const bridge = makeBridge();
    bridge.addFutureEntry.mockRejectedValueOnce(new Error("未来保存失败"));
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    expect(await screen.findByText("2026年12月 – 2027年5月")).toBeTruthy();
    const card = screen.getByRole("region", { name: "2027年1月 卡片" });
    const input = within(card).getByLabelText("在 2027年1月 记录");
    fireEvent.change(input, { target: { value: "○ 失败保留" } });
    fireEvent.click(within(card).getByRole("button", { name: "添加到本月" }));
    expect((await screen.findByRole("alert")).textContent).toContain("未来保存失败");
    expect(within(card).getByLabelText("在 2027年1月 记录")).toHaveProperty(
      "value",
      "○ 失败保留",
    );
  });

  it("shows future row actions for each state and moves entries with the inline palette", async () => {
    const futureMonth = { year: 2027, month: 1 };
    const snapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 14,
      entries: [
        makeEntry({
          id: "future-open",
          text: "未来任务",
          location: { kind: "future", month: futureMonth },
        }),
        makeEntry({
          id: "future-done",
          text: "未来完成",
          state: "completed",
          location: { kind: "future", month: futureMonth },
        }),
        makeEntry({
          id: "future-cancelled",
          text: "未来取消",
          state: "cancelled",
          location: { kind: "future", month: futureMonth },
        }),
        makeEntry({
          id: "future-note",
          kind: "note",
          text: "未来笔记",
          location: { kind: "future", month: futureMonth },
        }),
        makeEntry({
          id: "future-scheduled",
          text: "未来计划",
          state: "scheduled",
          location: { kind: "future", month: futureMonth },
        }),
      ],
    };
    const bridge = makeBridge(snapshot);
    const movedSnapshot: JournalSnapshot = {
      ...snapshot,
      revision: 15,
      entries: snapshot.entries.map((entry) =>
        entry.id === "future-open"
          ? { ...entry, location: { kind: "monthly", month: { year: 2027, month: 2 } } }
          : entry,
      ),
    };
    bridge.moveEntry.mockResolvedValueOnce(movedSnapshot);
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    expect(await screen.findByText("2026年12月 – 2027年5月")).toBeTruthy();
    const card = screen.getByRole("region", { name: "2027年1月 卡片" });
    expect(within(card).getByText("5 条")).toBeTruthy();

    const openRow = within(card).getByTestId("entry-future-open");
    for (const action of ["完成", "取消", "迁移", "计划", "移到", "删除"]) {
      expect(within(openRow).getByRole("button", { name: action })).toBeTruthy();
    }
    const doneRow = within(card).getByTestId("entry-future-done");
    expect(within(doneRow).getByRole("button", { name: "重开" })).toBeTruthy();
    expect(within(doneRow).getByRole("button", { name: "移到" })).toBeTruthy();
    expect(within(doneRow).queryByRole("button", { name: "完成" })).toBeNull();
    const cancelledRow = within(card).getByTestId("entry-future-cancelled");
    expect(within(cancelledRow).getByRole("button", { name: "恢复" })).toBeTruthy();
    const noteRow = within(card).getByTestId("entry-future-note");
    expect(within(noteRow).getByRole("button", { name: "移到" })).toBeTruthy();
    expect(within(noteRow).getByRole("button", { name: "删除" })).toBeTruthy();
    expect(within(noteRow).queryByRole("button", { name: "迁移" })).toBeNull();
    const scheduledRow = within(card).getByTestId("entry-future-scheduled");
    expect(within(scheduledRow).getByRole("button", { name: "移到" })).toBeTruthy();
    expect(within(scheduledRow).queryByRole("button", { name: "重开" })).toBeNull();

    fireEvent.click(within(openRow).getByRole("button", { name: "移到" }));
    const palette = await within(card).findByRole("group", {
      name: "移动记录：「未来任务」",
    });
    expect(bridge.getTaskActionOptions).toHaveBeenCalledWith({
      referenceMonth: { year: 2027, month: 1 },
      viewMonth: { year: 2026, month: 12 },
      viewDate: null,
      page: "future",
    });
    expect(
      within(palette).getByText("选择目标日期，或按月份归入月日志 / 未来日志。"),
    ).toBeTruthy();
    expect(within(palette).getByLabelText("目标日期")).toHaveProperty(
      "value",
      "2026-12-01",
    );
    expect(
      within(palette).getByRole("combobox", { name: "目标月份" }).textContent,
    ).toContain("2027年2月");
    fireEvent.click(
      within(palette).getByRole("button", { name: "移到该月月日志" }),
    );
    await waitFor(() => {
      expect(bridge.moveEntry).toHaveBeenCalledWith({
        expectedRevision: 14,
        entryId: "future-open",
        destination: { kind: "monthly", month: { year: 2027, month: 2 } },
      });
    });
    await waitFor(() => {
      expect(within(card).queryByRole("group", { name: "移动记录：「未来任务」" })).toBeNull();
    });
  });

  it("runs daily inline migrate/plan actions, keeps panel state on failure and links both sides", async () => {
    const bridge = makeBridge();
    const migratedTarget = makeEntry({
      id: "task-open-target",
      text: "写周报",
      location: { kind: "future", month: { year: 2027, month: 2 } },
      migratedFromId: "task-open",
    });
    const failedThenMigrated = makeEntry({
      id: "task-open",
      text: "写周报",
      state: "migrated",
      location: { kind: "daily", date: "2026-12-23" },
      migratedToId: "task-open-target",
    });
    bridge.migrateEntry
      .mockRejectedValueOnce(new Error("迁移保存失败"))
      .mockResolvedValueOnce({
        ...baseSnapshot,
        revision: 8,
        entries: [
          ...baseEntries.filter((entry) => entry.id !== "task-open"),
          failedThenMigrated,
          migratedTarget,
        ],
      });
    await renderApp(bridge);
    const row = screen.getByTestId("entry-task-open");
    fireEvent.click(within(row).getByRole("button", { name: "迁移" }));
    const palette = await screen.findByRole("group", {
      name: "迁移未完成任务：「写周报」",
    });
    expect(bridge.getTaskActionOptions).toHaveBeenCalledWith({
      referenceMonth: { year: 2026, month: 12 },
      viewMonth: { year: 2026, month: 12 },
      viewDate: "2026-12-23",
      page: "daily",
    });
    expect(within(palette).getByLabelText("目标日期")).toHaveProperty(
      "value",
      "2026-12-24",
    );
    expect(
      within(palette).getByRole("combobox", { name: "目标月份" }).textContent,
    ).toContain("2027年1月");
    expect(
      within(palette).getByRole("button", { name: "迁移到所选日期" }),
    ).toBeTruthy();
    expect(
      within(palette).getByRole("button", { name: "迁移到该月月日志" }),
    ).toBeTruthy();

    fireEvent.change(within(palette).getByLabelText("目标日期"), {
      target: { value: "2026-12-25" },
    });
    fireEvent.click(
      within(palette).getByRole("combobox", { name: "目标月份" }),
    );
    fireEvent.click(screen.getByRole("option", { name: "2027年2月" }));
    fireEvent.click(
      within(palette).getByRole("button", { name: "迁移到该月未来日志" }),
    );
    await waitFor(() => {
      expect(bridge.migrateEntry).toHaveBeenCalledWith({
        expectedRevision: 7,
        entryId: "task-open",
        destination: { kind: "future", month: { year: 2027, month: 2 } },
      });
    });
    expect((await screen.findByRole("alert")).textContent).toContain(
      "迁移保存失败",
    );
    const retained = screen.getByRole("group", {
      name: "迁移未完成任务：「写周报」",
    });
    expect(within(retained).getByLabelText("目标日期")).toHaveProperty(
      "value",
      "2026-12-25",
    );
    expect(
      within(retained).getByRole("combobox", { name: "目标月份" }).textContent,
    ).toContain("2027年2月");

    fireEvent.click(
      within(retained).getByRole("button", { name: "迁移到所选日期" }),
    );
    await waitFor(() => {
      expect(bridge.migrateEntry).toHaveBeenLastCalledWith({
        expectedRevision: 7,
        entryId: "task-open",
        destination: { kind: "daily", date: "2026-12-25" },
      });
    });
    await waitFor(() => {
      expect(
        screen.queryByRole("group", { name: "迁移未完成任务：「写周报」" }),
      ).toBeNull();
    });
    expect(
      screen.getByTestId("entry-task-open").getAttribute("data-state"),
    ).toBe("migrated");
    expect(screen.getByText("已迁移到 未来日志（2027年2月）")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    expect(await screen.findByText("2026年12月 – 2027年5月")).toBeTruthy();
    expect(screen.getByTestId("entry-task-open-target").textContent).toContain(
      "来自 日记（2026-12-23）",
    );

    // Plan uses the future-only palette and keeps the source linked/scheduled.
    const scheduledBridge = makeBridge();
    const scheduledSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 8,
      entries: [
        ...baseEntries.filter((entry) => entry.id !== "task-open"),
        makeEntry({
          id: "task-open",
          text: "写周报",
          state: "scheduled",
          location: { kind: "daily", date: "2026-12-23" },
          migratedToId: "planned-target",
        }),
        makeEntry({
          id: "planned-target",
          text: "写周报",
          location: { kind: "future", month: { year: 2027, month: 1 } },
          migratedFromId: "task-open",
        }),
      ],
    };
    scheduledBridge.migrateEntry.mockResolvedValueOnce(scheduledSnapshot);
    cleanup();
    await renderApp(scheduledBridge);
    const planRow = screen.getByTestId("entry-task-open");
    fireEvent.click(within(planRow).getByRole("button", { name: "计划" }));
    const planPalette = await screen.findByRole("group", {
      name: "计划到未来日志：「写周报」",
    });
    expect(
      within(planPalette).getByText(
        "选择未来日志的月份；原记录标记为已计划（<）并保留链接。",
      ),
    ).toBeTruthy();
    expect(within(planPalette).queryByLabelText("目标日期")).toBeNull();
    expect(
      within(planPalette).queryByRole("button", { name: "迁移到该月月日志" }),
    ).toBeNull();
    fireEvent.click(
      within(planPalette).getByRole("button", { name: "计划到未来日志" }),
    );
    await waitFor(() => {
      expect(scheduledBridge.migrateEntry).toHaveBeenCalledWith({
        expectedRevision: 7,
        entryId: "task-open",
        destination: { kind: "future", month: { year: 2027, month: 1 } },
      });
    });
    await waitFor(() => {
      expect(
        screen.queryByRole("group", { name: "计划到未来日志：「写周报」" }),
      ).toBeNull();
    });
    const plannedSource = screen.getByTestId("entry-task-open");
    expect(plannedSource.getAttribute("data-state")).toBe("scheduled");
    expect(plannedSource.textContent).toContain("<");
    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    expect(await screen.findByText("2026年12月 – 2027年5月")).toBeTruthy();
    expect(screen.getByTestId("entry-planned-target").textContent).toContain(
      "来自 日记（2026-12-23）",
    );
  });

  it("cancels, reopens and restores tasks through dedicated Rust commands", async () => {
    const bridge = makeBridge();
    const cancelledSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 8,
      entries: baseEntries.map((entry) =>
        entry.id === "task-open" ? { ...entry, state: "cancelled" } : entry,
      ),
    };
    const restoredSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 9,
      entries: baseEntries.map((entry) =>
        entry.id === "task-open"
          ? { ...entry, state: "cancelled" }
          : entry.id === "task-child"
            ? { ...entry, state: "open" }
            : entry,
      ),
    };
    bridge.cancelEntry.mockResolvedValueOnce(cancelledSnapshot);
    bridge.reopenEntry
      .mockResolvedValueOnce({ ...baseSnapshot, revision: 9 })
      .mockResolvedValueOnce(restoredSnapshot);
    await renderApp(bridge);

    const openRow = screen.getByTestId("entry-task-open");
    fireEvent.click(within(openRow).getByRole("button", { name: "取消" }));
    await waitFor(() => {
      expect(bridge.cancelEntry).toHaveBeenCalledWith({
        expectedRevision: 7,
        entryId: "task-open",
      });
    });
    const cancelledRow = await screen.findByTestId("entry-task-open");
    expect(cancelledRow.getAttribute("data-state")).toBe("cancelled");
    expect(within(cancelledRow).getByRole("button", { name: "恢复" })).toBeTruthy();
    expect(within(cancelledRow).queryByRole("button", { name: "完成" })).toBeNull();

    fireEvent.click(within(cancelledRow).getByRole("button", { name: "恢复" }));
    await waitFor(() => {
      expect(bridge.reopenEntry).toHaveBeenCalledWith({
        expectedRevision: 8,
        entryId: "task-open",
      });
    });
    expect(
      (await screen.findByTestId("entry-task-open")).getAttribute("data-state"),
    ).toBe("open");

    const completedRow = screen.getByTestId("entry-task-child");
    fireEvent.click(within(completedRow).getByRole("button", { name: "重开" }));
    await waitFor(() => {
      expect(bridge.reopenEntry).toHaveBeenLastCalledWith({
        expectedRevision: 9,
        entryId: "task-child",
      });
    });
    expect(bridge.toggleTaskCompletion).not.toHaveBeenCalled();
    expect(
      (await screen.findByTestId("entry-task-child")).querySelector(".entry-text.done"),
    ).toBeNull();
  });
});

describe("stage 2.2 review follow-up", () => {
  it("limits historical migration records in the UI while keeping legal future moves", async () => {
    const futureMonth = { year: 2027, month: 1 };
    const snapshot: JournalSnapshot = {
      ...baseSnapshot,
      entries: [
        makeEntry({
          id: "history-open",
          text: "历史开放迁移记录",
          state: "open",
          location: { kind: "future", month: futureMonth },
          migratedToId: "migration-target",
        }),
        makeEntry({
          id: "history-scheduled",
          text: "已计划迁移来源",
          state: "scheduled",
          location: { kind: "future", month: futureMonth },
          migratedToId: "migration-target",
        }),
        makeEntry({
          id: "migration-target",
          text: "迁移目标",
          state: "open",
          location: { kind: "future", month: futureMonth },
          migratedFromId: "history-open",
        }),
        makeEntry({
          id: "scheduled-plain",
          text: "普通计划任务",
          state: "scheduled",
          location: { kind: "future", month: futureMonth },
        }),
      ],
    };
    const bridge = makeBridge(snapshot);
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    await screen.findByText("2026年12月 – 2027年5月");

    for (const id of ["history-open", "history-scheduled"]) {
      const row = screen.getByTestId(`entry-${id}`);
      for (const label of ["完成", "取消", "迁移", "计划", "移到", "合集", "归属事件"]) {
        expect(within(row).queryByRole("button", { name: label })).toBeNull();
      }
      expect(within(row).getByRole("button", { name: "删除" })).toBeTruthy();
    }
    const target = screen.getByTestId("entry-migration-target");
    expect(within(target).getByRole("button", { name: "完成" })).toBeTruthy();
    expect(within(target).getByRole("button", { name: "移到" })).toBeTruthy();
    expect(within(target).getByRole("button", { name: "迁移" })).toBeTruthy();
    expect(within(target).getByRole("button", { name: "合集" })).toBeTruthy();
    expect(within(target).getByRole("button", { name: "归属事件" })).toBeTruthy();
    // A Scheduled task without migration links is an ordinary planned task.
    const scheduledPlain = screen.getByTestId("entry-scheduled-plain");
    expect(within(scheduledPlain).getByRole("button", { name: "合集" })).toBeTruthy();
    expect(
      within(scheduledPlain).getByRole("button", { name: "归属事件" }),
    ).toBeTruthy();
  });

  it("offers retry migration for a writable journal with pending sources and hides it in readonly", async () => {
    const partialReport = emptyReport({
      performed: true,
      importedTodos: 2,
      issues: ["weekly-plans.json 迁移失败：格式错误；原文件与备份未改动，将在下次启动重试"],
      pendingSources: ["weekly-plans.json"],
    });
    const pendingMigrationState = {
      migratedAt: "2026-12-23T01:00:00.000Z",
      sources: [],
      issues: partialReport.issues,
      pendingSources: [
        {
          fileName: "weekly-plans.json",
          lastError: "格式错误",
          lastAttemptAt: "2026-12-23T01:00:00.000Z",
        },
      ],
    };
    const bridge = makeBridge();
    bridge.loadStartupMigrationReport.mockResolvedValue(partialReport);
    bridge.loadSnapshot.mockResolvedValue({
      ...baseSnapshot,
      writable: true,
      writeProtection: null,
      canRetryMigration: true,
      migrationState: pendingMigrationState,
    } as JournalSnapshot);
    bridge.retryMigration.mockResolvedValue({
      snapshot: {
        ...baseSnapshot,
        revision: 8,
        writable: true,
        canRetryMigration: false,
        migrationState: {
          ...pendingMigrationState,
          issues: [],
          pendingSources: [],
        },
      },
      report: emptyReport({ performed: true, importedOccurrences: 1 }),
    });
    await renderApp(bridge);

    const reportNotice = await screen.findByRole("alert", { name: "迁移报告" });
    const input = screen.getByLabelText("快速记录内容");
    expect(input).toHaveProperty("disabled", false);
    expect(screen.getByRole("button", { name: "记录" })).toHaveProperty(
      "disabled",
      false,
    );
    fireEvent.click(
      within(reportNotice).getByRole("button", { name: "重新尝试迁移" }),
    );
    await waitFor(() => expect(bridge.retryMigration).toHaveBeenCalledTimes(1));
    await waitFor(() => {
      expect(screen.queryByRole("button", { name: "重新尝试迁移" })).toBeNull();
    });
    const completed = await screen.findByRole("status", { name: "迁移报告" });
    expect(completed.textContent).toContain("旧版数据迁移完成");
    expect(screen.getByLabelText("快速记录内容")).toHaveProperty(
      "disabled",
      false,
    );

    cleanup();
    const readonlyBridge = makeBridge();
    readonlyBridge.loadStartupMigrationReport.mockResolvedValue(partialReport);
    readonlyBridge.loadSnapshot.mockResolvedValue({
      ...baseSnapshot,
      readOnly: true,
      writable: false,
      dataMode: "readOnlyPreview",
      canRetryMigration: true,
      migrationState: pendingMigrationState,
    } as JournalSnapshot);
    await renderApp(readonlyBridge);
    await screen.findByRole("alert", { name: "迁移报告" });
    expect(
      screen.queryByRole("button", { name: "重新尝试迁移" }),
    ).toBeNull();
    expect(readonlyBridge.retryMigration).not.toHaveBeenCalled();
  });

  it("ignores older out-of-order refresh responses with the same or lower revision", async () => {
    expect(
      shouldApplySnapshot(baseSnapshot, { ...baseSnapshot, revision: 8 }, 1, 5),
    ).toBe(true);
    expect(
      shouldApplySnapshot(baseSnapshot, { ...baseSnapshot, revision: 6 }, 9, 1),
    ).toBe(false);
    expect(shouldApplySnapshot(baseSnapshot, baseSnapshot, 5, 5)).toBe(false);
    expect(shouldApplySnapshot(baseSnapshot, baseSnapshot, 6, 5)).toBe(true);

    const bridge = makeBridge();
    let resolveOlder: ((value: JournalSnapshot) => void) | undefined;
    let resolveNewer: ((value: JournalSnapshot) => void) | undefined;
    bridge.loadSnapshot
      .mockResolvedValueOnce(baseSnapshot)
      .mockImplementationOnce(
        () =>
          new Promise<JournalSnapshot>((resolve) => {
            resolveOlder = resolve;
          }),
      )
      .mockImplementationOnce(
        () =>
          new Promise<JournalSnapshot>((resolve) => {
            resolveNewer = resolve;
          }),
      );
    await renderApp(bridge);
    await act(async () => {
      window.dispatchEvent(new Event("focus"));
    });
    await act(async () => {
      window.dispatchEvent(new Event("pageshow"));
    });
    expect(bridge.loadSnapshot).toHaveBeenCalledTimes(3);
    await act(async () => {
      resolveNewer?.({
        ...baseSnapshot,
        revision: 7,
        today: dateView("2026-12-25", 0),
      });
      await Promise.resolve();
    });
    await waitFor(() => {
      expect(screen.getByText("25", { selector: ".day-number" })).toBeTruthy();
    });
    await act(async () => {
      resolveOlder?.({
        ...baseSnapshot,
        revision: 7,
        today: dateView("2026-12-24", 0),
      });
      await Promise.resolve();
    });
    expect(screen.getByText("25", { selector: ".day-number" })).toBeTruthy();
    expect(screen.queryByText("24", { selector: ".day-number" })).toBeNull();

    cleanup();
    const mutationBridge = makeBridge();
    let resolveRefresh: ((value: JournalSnapshot) => void) | undefined;
    let resolveMutation: ((value: JournalSnapshot) => void) | undefined;
    mutationBridge.loadSnapshot
      .mockResolvedValueOnce(baseSnapshot)
      .mockImplementationOnce(
        () =>
          new Promise<JournalSnapshot>((resolve) => {
            resolveRefresh = resolve;
          }),
      );
    mutationBridge.toggleTaskCompletion.mockImplementationOnce(
      () =>
        new Promise<JournalSnapshot>((resolve) => {
          resolveMutation = resolve;
        }),
    );
    await renderApp(mutationBridge);
    await act(async () => {
      window.dispatchEvent(new Event("focus"));
    });
    fireEvent.click(
      within(screen.getByTestId("entry-task-open")).getByRole("button", {
        name: "完成",
      }),
    );
    await act(async () => {
      resolveMutation?.({
        ...baseSnapshot,
        revision: 8,
        entries: baseEntries.map((entry) =>
          entry.id === "task-open" ? { ...entry, state: "completed" } : entry,
        ),
      });
      await Promise.resolve();
    });
    await waitFor(() => {
      expect(
        within(screen.getByTestId("entry-task-open")).getByRole("button", {
          name: "重开",
        }),
      ).toBeTruthy();
    });
    await act(async () => {
      resolveRefresh?.({
        ...baseSnapshot,
        revision: 7,
        today: dateView("2026-12-24", 0),
      });
      await Promise.resolve();
    });
    expect(
      within(screen.getByTestId("entry-task-open")).getByRole("button", {
        name: "重开",
      }),
    ).toBeTruthy();
    expect(screen.getByText("23", { selector: ".day-number" })).toBeTruthy();
    expect(screen.queryByText("24", { selector: ".day-number" })).toBeNull();
  });

  it("retries a failed midnight refresh after a bounded delay and preserves history drafts", async () => {
    const now = new Date(2026, 11, 23, 23, 59, 58, 0);
    vi.useFakeTimers({ toFake: ["Date", "setTimeout", "clearTimeout"] });
    vi.setSystemTime(now);
    const bridge = makeBridge();
    const tomorrow = dateView("2026-12-24", 0);
    bridge.loadSnapshot
      .mockResolvedValueOnce(baseSnapshot)
      .mockRejectedValueOnce(new Error("bridge temporarily offline"))
      .mockResolvedValue({
        ...baseSnapshot,
        today: tomorrow,
      });
    try {
      render(<App bridge={bridge} />);
      await act(async () => {
        await Promise.resolve();
        await Promise.resolve();
      });
      expect(screen.getByText("2026年12月23日 · 星期三")).toBeTruthy();
      fireEvent.change(screen.getByLabelText("快速记录内容"), {
        target: { value: "午夜前草稿" },
      });
      await act(async () => {
        await vi.advanceTimersByTimeAsync(3100);
      });
      expect(bridge.loadSnapshot).toHaveBeenCalledTimes(2);
      expect(screen.getByText("2026年12月23日 · 星期三")).toBeTruthy();
      expect(screen.getByLabelText("快速记录内容")).toHaveProperty(
        "value",
        "午夜前草稿",
      );
      await act(async () => {
        await vi.advanceTimersByTimeAsync(BACKGROUND_REFRESH_RETRY_MS - 101);
      });
      expect(bridge.loadSnapshot).toHaveBeenCalledTimes(2);
      await act(async () => {
        await vi.advanceTimersByTimeAsync(1);
      });
      expect(bridge.loadSnapshot).toHaveBeenCalledTimes(3);
      await act(async () => {
        await Promise.resolve();
      });
      expect(screen.getByText("2026年12月24日 · 星期四")).toBeTruthy();
      // The old day's draft remains attached to its date and is restored when
      // navigating back to the now-historical day.
      fireEvent.click(screen.getByRole("button", { name: "‹ 前一天" }));
      await act(async () => {
        await Promise.resolve();
        await Promise.resolve();
      });
      expect(screen.getByText("2026年12月23日 · 星期三")).toBeTruthy();
      expect(screen.getByLabelText("快速记录内容")).toHaveProperty(
        "value",
        "午夜前草稿",
      );
    } finally {
      vi.useRealTimers();
    }
  });

  it("restores monthly and future scroll only after async content is laid out", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);
    const area = document.querySelector(".scroll-area") as HTMLDivElement;
    area.scrollTop = 120;
    fireEvent.scroll(area);

    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");
    await waitFor(() => expect(area.scrollTop).toBe(0));
    area.scrollTop = 40;
    fireEvent.scroll(area);
    fireEvent.click(screen.getByRole("button", { name: "日记" }));
    await waitFor(() => expect(area.scrollTop).toBe(120));

    let resolveCalendar: ((view: MonthCalendarView) => void) | undefined;
    bridge.getMonthCalendar.mockImplementationOnce(
      () =>
        new Promise<MonthCalendarView>((resolve) => {
          resolveCalendar = resolve;
        }),
    );
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    expect(area.scrollTop).toBe(0);
    // Simulate the browser clamping the initial short placeholder and firing a
    // scroll event; it must not overwrite the stored origin.
    area.scrollTop = 0;
    fireEvent.scroll(area);
    await act(async () => {
      resolveCalendar?.(makeCalendarView({ year: 2026, month: 12 }));
      await Promise.resolve();
    });
    await waitFor(() => expect(area.scrollTop).toBe(40));

    fireEvent.click(screen.getByRole("button", { name: "日记" }));
    await waitFor(() => expect(area.scrollTop).toBe(120));
    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    await screen.findByText("2026年12月 – 2027年5月");
    area.scrollTop = 55;
    fireEvent.scroll(area);
    fireEvent.click(screen.getByRole("button", { name: "日记" }));
    await waitFor(() => expect(area.scrollTop).toBe(120));

    let resolveRange: ((view: FutureRangeView) => void) | undefined;
    bridge.getFutureRange.mockImplementationOnce(
      () =>
        new Promise<FutureRangeView>((resolve) => {
          resolveRange = resolve;
        }),
    );
    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    expect(area.scrollTop).toBe(0);
    area.scrollTop = 0;
    fireEvent.scroll(area);
    await act(async () => {
      resolveRange?.(makeFutureRange({ year: 2026, month: 12 }, 0));
      await Promise.resolve();
    });
    await waitFor(() => expect(area.scrollTop).toBe(55));
  });
});

function goPrimary(name: "日志" | "合集" | "索引") {
  fireEvent.click(
    within(screen.getByRole("navigation", { name: "主导航" })).getByRole(
      "button",
      { name },
    ),
  );
}

describe("stage 2.3 collections and index migration", () => {
  it("creates, validates, renames, archives, restores and deletes collections with confirmation", async () => {
    const bridge = makeBridge();
    const createdCollection = {
      id: "collection-2",
      name: "学习",
      isArchived: false,
      createdAt: "2026-12-23T02:00:00.000Z",
      updatedAt: "2026-12-23T02:00:00.000Z",
    };
    bridge.createCollection.mockResolvedValueOnce({
      ...baseSnapshot,
      revision: 8,
      collections: [...baseSnapshot.collections, createdCollection],
    });
    await renderApp(bridge);
    goPrimary("合集");

    expect(screen.getByRole("heading", { name: "合集", level: 2 })).toBeTruthy();
    expect(
      screen.getByText(/把相关的任务、事件和笔记汇聚到一起/),
    ).toBeTruthy();
    const projectRow = screen.getByTestId("collection-collection-1");
    expect(within(projectRow).getByText("项目")).toBeTruthy();
    expect(within(projectRow).getByText("1 条记录")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "新建合集" }));
    expect(
      screen.getByText("输入合集名称后回车；名称不能为空或重复。"),
    ).toBeTruthy();
    let input = screen.getByLabelText("新合集名称");
    fireEvent.change(input, { target: { value: "学习" } });
    fireEvent.click(screen.getByRole("button", { name: "创建合集" }));
    await waitFor(() =>
      expect(bridge.createCollection).toHaveBeenCalledWith({
        expectedRevision: 7,
        name: "学习",
        colorHex: null,
      }),
    );
    await waitFor(() => expect(screen.queryByLabelText("新合集名称")).toBeNull());
    expect(screen.getByText("已创建合集：学习")).toBeTruthy();
    expect(screen.getByTestId("collection-collection-2")).toBeTruthy();

    bridge.createCollection.mockRejectedValueOnce(new Error("合集名称重复"));
    fireEvent.click(screen.getByRole("button", { name: "新建合集" }));
    input = screen.getByLabelText("新合集名称");
    fireEvent.change(input, { target: { value: "项目" } });
    fireEvent.click(screen.getByRole("button", { name: "创建合集" }));
    expect(await screen.findByText("合集名称重复")).toBeTruthy();
    expect(screen.getByLabelText("新合集名称")).toHaveProperty("value", "项目");
    fireEvent.click(screen.getByRole("button", { name: "取消新建" }));
    expect(screen.queryByLabelText("新合集名称")).toBeNull();

    fireEvent.click(within(screen.getByTestId("collection-collection-1")).getByRole("button", { name: "重命名" }));
    input = screen.getByLabelText("合集名称");
    expect(input).toHaveProperty("value", "项目");
    expect(screen.getByText(/正在重命名「项目」/)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "保存名称" }));
    expect(screen.getByText("内容未更改")).toBeTruthy();
    expect(bridge.updateCollection).not.toHaveBeenCalled();

    fireEvent.click(within(screen.getByTestId("collection-collection-1")).getByRole("button", { name: "重命名" }));
    fireEvent.change(screen.getByLabelText("合集名称"), {
      target: { value: "工作" },
    });
    const renamedSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 9,
      collections: [
        { ...baseSnapshot.collections[0], name: "工作" },
        createdCollection,
      ],
    };
    bridge.updateCollection.mockResolvedValueOnce(renamedSnapshot);
    fireEvent.click(screen.getByRole("button", { name: "保存名称" }));
    await waitFor(() =>
      expect(bridge.updateCollection).toHaveBeenCalledWith({
        expectedRevision: 8,
        collectionId: "collection-1",
        name: "工作",
        colorHex: "#1F44E6",
        baseRevision: 8,
        originalName: "项目",
        originalColorHex: "#1F44E6",
      }),
    );
    expect(await screen.findByText("已重命名合集")).toBeTruthy();
    expect(within(screen.getByTestId("collection-collection-1")).getByText("工作")).toBeTruthy();

    const archivedSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 10,
      collections: [
        { ...baseSnapshot.collections[0], name: "工作", isArchived: true },
        createdCollection,
      ],
    };
    bridge.archiveCollection.mockResolvedValueOnce(archivedSnapshot);
    fireEvent.click(within(screen.getByTestId("collection-collection-1")).getByRole("button", { name: "归档" }));
    await waitFor(() =>
      expect(bridge.archiveCollection).toHaveBeenCalledWith({
        expectedRevision: 9,
        collectionId: "collection-1",
        archived: true,
      }),
    );
    expect(await screen.findByText("已归档合集")).toBeTruthy();
    expect(screen.getByText("已归档")).toBeTruthy();
    expect(within(screen.getByTestId("collection-collection-1")).getByText("1 条记录 · 已归档")).toBeTruthy();
    expect(within(screen.getByTestId("collection-collection-1")).getByRole("button", { name: "恢复" })).toBeTruthy();

    bridge.archiveCollection.mockResolvedValueOnce({
      ...archivedSnapshot,
      revision: 11,
      collections: [
        { ...archivedSnapshot.collections[0], isArchived: false },
        createdCollection,
      ],
    });
    fireEvent.click(within(screen.getByTestId("collection-collection-1")).getByRole("button", { name: "恢复" }));
    expect(await screen.findByText("已恢复合集")).toBeTruthy();
    await waitFor(() =>
      expect(bridge.archiveCollection).toHaveBeenLastCalledWith({
        expectedRevision: 10,
        collectionId: "collection-1",
        archived: false,
      }),
    );

    fireEvent.click(within(screen.getByTestId("collection-collection-2")).getByRole("button", { name: "删除" }));
    const confirm = screen.getByRole("group", { name: "确认删除合集" });
    expect(within(confirm).getByText("删除合集「学习」？")).toBeTruthy();
    expect(
      within(confirm).getByText(
        "合集内的条目会保留并移到创建当天的日志，不会删除任何记录。",
      ),
    ).toBeTruthy();
    fireEvent.click(within(confirm).getByRole("button", { name: "取消" }));
    expect(bridge.deleteCollection).not.toHaveBeenCalled();
    fireEvent.click(within(screen.getByTestId("collection-collection-2")).getByRole("button", { name: "删除" }));
    bridge.deleteCollection.mockResolvedValueOnce({
      ...baseSnapshot,
      revision: 12,
      entries: baseEntries.map((entry) =>
        entry.id === "task-child" ? { ...entry, collectionIds: [] } : entry,
      ),
    });
    fireEvent.click(
      within(screen.getByRole("group", { name: "确认删除合集" })).getByRole("button", {
        name: "删除",
      }),
    );
    await waitFor(() =>
      expect(bridge.deleteCollection).toHaveBeenCalledWith({
        expectedRevision: 11,
        collectionId: "collection-2",
      }),
    );
    expect(await screen.findByText("已删除合集，条目仍保留在日志中")).toBeTruthy();
    expect(screen.queryByTestId("collection-collection-2")).toBeNull();
  });

  it("shows collection detail, preserves its rapid draft, supports inline edit and referenced removal", async () => {
    const ownedEntry = makeEntry({
      id: "owned-1",
      kind: "note",
      text: "合集自有记录",
      location: { kind: "collection", collectionId: "collection-1" },
    });
    const detailSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 10,
      entries: [...baseEntries, ownedEntry],
    };
    const bridge = makeBridge(detailSnapshot);
    await renderApp(bridge);
    goPrimary("合集");
    fireEvent.click(within(screen.getByTestId("collection-collection-1")).getByRole("button", { name: "打开" }));

    expect(screen.getByRole("heading", { name: "项目", level: 2 })).toBeTruthy();
    expect(screen.getByText("2 条记录 · 条目可完成、迁移或移出合集")).toBeTruthy();
    const referencedRow = screen.getByTestId("entry-task-child");
    expect(within(referencedRow).getByText(/来自 日记（2026-12-23）/)).toBeTruthy();
    expect(within(referencedRow).getByRole("button", { name: "移出合集" })).toBeTruthy();
    expect(within(screen.getByTestId("entry-owned-1")).queryByRole("button", { name: "移出合集" })).toBeNull();

    const rapidInput = screen.getByPlaceholderText("在合集中添加条目…");
    fireEvent.change(rapidInput, { target: { value: "合集草稿保留" } });
    goPrimary("索引");
    await screen.findByRole("heading", { name: "索引", level: 2 });
    goPrimary("合集");
    expect(screen.getByPlaceholderText("在合集中添加条目…")).toHaveProperty(
      "value",
      "合集草稿保留",
    );

    const addedEntry = makeEntry({
      id: "owned-2",
      kind: "task",
      text: "合集草稿保留",
      location: { kind: "collection", collectionId: "collection-1" },
    });
    bridge.addCollectionEntry.mockResolvedValueOnce({
      ...detailSnapshot,
      revision: 11,
      entries: [...detailSnapshot.entries, addedEntry],
    });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));
    await waitFor(() =>
      expect(bridge.addCollectionEntry).toHaveBeenCalledWith({
        expectedRevision: 10,
        collectionId: "collection-1",
        kind: "task",
        rawText: "合集草稿保留",
        collectionIds: [],
        eventId: null,
      }),
    );
    await waitFor(() =>
      expect(screen.getByPlaceholderText("在合集中添加条目…")).toHaveProperty(
        "value",
        "",
      ),
    );
    expect(screen.getByText("合集草稿保留")).toBeTruthy();

    fireEvent.click(screen.getByText("合集自有记录"));
    const editInput = screen.getByLabelText("编辑条目内容");
    expect(editInput).toHaveProperty("value", "合集自有记录");
    fireEvent.change(editInput, { target: { value: "合集内容已更新" } });
    bridge.updateEntry.mockResolvedValueOnce({
      ...detailSnapshot,
      revision: 12,
      entries: detailSnapshot.entries.map((entry) =>
        entry.id === "owned-1" ? { ...entry, text: "合集内容已更新" } : entry,
      ),
    });
    fireEvent.click(screen.getByRole("button", { name: "保存编辑" }));
    await waitFor(() =>
      expect(bridge.updateEntry).toHaveBeenCalledWith({
        expectedRevision: 11,
        entryId: "owned-1",
        text: "合集内容已更新",
        kind: null,
        baseRevision: 11,
        originalText: "合集自有记录",
      }),
    );
    await waitFor(() => expect(screen.queryByLabelText("编辑条目内容")).toBeNull());
    expect(screen.getByText("合集内容已更新")).toBeTruthy();

    fireEvent.click(screen.getByText("合集内容已更新"));
    fireEvent.change(screen.getByLabelText("编辑条目内容"), {
      target: { value: "保存失败的草稿" },
    });
    bridge.updateEntry.mockRejectedValueOnce(new Error("编辑失败"));
    fireEvent.click(screen.getByRole("button", { name: "保存编辑" }));
    expect(await screen.findByText("编辑失败")).toBeTruthy();
    expect(screen.getByLabelText("编辑条目内容")).toHaveProperty(
      "value",
      "保存失败的草稿",
    );
    fireEvent.click(screen.getByRole("button", { name: "取消编辑" }));
    expect(screen.queryByLabelText("编辑条目内容")).toBeNull();

    const removedSnapshot: JournalSnapshot = {
      ...detailSnapshot,
      revision: 13,
      entries: detailSnapshot.entries.map((entry) =>
        entry.id === "task-child" ? { ...entry, collectionIds: [] } : entry,
      ),
    };
    bridge.removeEntryFromCollection.mockResolvedValueOnce(removedSnapshot);
    fireEvent.click(within(screen.getByTestId("entry-task-child")).getByRole("button", { name: "移出合集" }));
    await waitFor(() =>
      expect(bridge.removeEntryFromCollection).toHaveBeenCalledWith({
        expectedRevision: 12,
        entryId: "task-child",
        collectionId: "collection-1",
      }),
    );
    expect(await screen.findByText("已从合集移出，原记录仍保留在日志中")).toBeTruthy();
    expect(screen.queryByTestId("entry-task-child")).toBeNull();
    goPrimary("日志");
    expect(screen.getByText("准备材料")).toBeTruthy();
  });

  it("edits collection references inline with atomic save retry and keeps panel state on failure", async () => {
    const multiSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 12,
      collections: [
        ...baseSnapshot.collections,
        {
          id: "collection-2",
          name: "学习",
          isArchived: false,
          createdAt: "2026-12-02T09:00:00.000Z",
          updatedAt: "2026-12-02T09:00:00.000Z",
        },
        {
          id: "collection-archived",
          name: "旧合集",
          isArchived: true,
          createdAt: "2026-12-03T09:00:00.000Z",
          updatedAt: "2026-12-03T09:00:00.000Z",
        },
      ],
    };
    const bridge = makeBridge(multiSnapshot);
    await renderApp(bridge);
    const noteRow = screen.getByTestId("entry-note-1");
    fireEvent.click(within(noteRow).getByRole("button", { name: "合集" }));
    const palette = screen.getByTestId("inline-palette-note-1");
    expect(
      within(palette).getByText("加入或移出合集：「灵感」"),
    ).toBeTruthy();
    expect(within(palette).queryByText("旧合集")).toBeNull();
    const projectButton = within(palette).getByRole("button", { name: "项目" });
    expect(projectButton.getAttribute("aria-pressed")).toBe("false");
    fireEvent.click(projectButton);
    expect(
      within(palette).getByRole("button", { name: "✓ 项目" }).getAttribute(
        "aria-pressed",
      ),
    ).toBe("true");
    fireEvent.click(within(palette).getByRole("button", { name: "学习" }));
    expect(
      within(palette).getByRole("button", { name: "✓ 学习" }).getAttribute(
        "aria-pressed",
      ),
    ).toBe("true");

    bridge.updateEntryCollections.mockRejectedValueOnce(new Error("合集不存在"));
    fireEvent.click(within(palette).getByRole("button", { name: "完成" }));
    expect(await screen.findByText("合集不存在")).toBeTruthy();
    expect(bridge.updateEntryCollections).toHaveBeenCalledWith({
      expectedRevision: 12,
      entryId: "note-1",
      collectionIds: ["collection-1", "collection-2"],
      baseRevision: 12,
      originalCollectionIds: [],
    });
    expect(
      within(screen.getByTestId("inline-palette-note-1")).getByRole("button", {
        name: "✓ 学习",
      }).getAttribute("aria-pressed"),
    ).toBe("true");

    bridge.updateEntryCollections.mockResolvedValueOnce({
      ...multiSnapshot,
      revision: 13,
      entries: multiSnapshot.entries.map((entry) =>
        entry.id === "note-1"
          ? { ...entry, collectionIds: ["collection-1", "collection-2"] }
          : entry,
      ),
    });
    fireEvent.click(
      within(screen.getByTestId("inline-palette-note-1")).getByRole("button", {
        name: "完成",
      }),
    );
    await waitFor(() =>
      expect(screen.queryByTestId("inline-palette-note-1")).toBeNull(),
    );
    expect(screen.getByTestId("entry-note-1").textContent).toContain(
      "合集：项目、学习",
    );

    fireEvent.click(
      within(screen.getByTestId("entry-note-1")).getByRole("button", {
        name: "合集",
      }),
    );
    const reopened = screen.getByTestId("inline-palette-note-1");
    fireEvent.click(within(reopened).getByRole("button", { name: "✓ 项目" }));
    bridge.updateEntryCollections.mockResolvedValueOnce({
      ...multiSnapshot,
      revision: 14,
      entries: multiSnapshot.entries.map((entry) =>
        entry.id === "note-1"
          ? { ...entry, collectionIds: ["collection-2"] }
          : entry,
      ),
    });
    fireEvent.mouseDown(document.body);
    await waitFor(() =>
      expect(bridge.updateEntryCollections).toHaveBeenLastCalledWith({
        expectedRevision: 13,
        entryId: "note-1",
        collectionIds: ["collection-2"],
        baseRevision: 13,
        originalCollectionIds: ["collection-1", "collection-2"],
      }),
    );
    await waitFor(() =>
      expect(screen.queryByTestId("inline-palette-note-1")).toBeNull(),
    );
    expect(screen.getByTestId("entry-note-1").textContent).toContain(
      "合集：学习",
    );
  });

  it("hides previous index results while a new keyword query is loading", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);
    goPrimary("索引");
    expect(await screen.findByText("共 5 条索引")).toBeTruthy();
    expect(screen.getByText("写周报")).toBeTruthy();
    let resolveQuery: ((view: IndexView) => void) | undefined;
    bridge.getIndex.mockImplementationOnce(
      (request: IndexRequest) =>
        new Promise<IndexView>((resolve) => {
          resolveQuery = () => resolve(makeIndexView(baseSnapshot, request.query));
        }),
    );
    fireEvent.change(screen.getByLabelText("搜索索引"), {
      target: { value: "产品" },
    });
    expect(screen.getByText("正在载入索引…")).toBeTruthy();
    expect(screen.queryByText("写周报")).toBeNull();
    expect(screen.queryByText("共 5 条索引")).toBeNull();
    await act(async () => {
      resolveQuery?.(makeIndexView(baseSnapshot, "产品"));
    });
    expect(await screen.findByText("搜索「产品」：1 条结果")).toBeTruthy();
    expect(screen.getByText("产品评审")).toBeTruthy();
  });

  it("searches the index, jumps in the same window and preserves drafts, query and scroll", async () => {
    const indexEntries: JournalEntry[] = [
      ...baseEntries,
      makeEntry({
        id: "monthly-note",
        kind: "note",
        text: "月度会议纪要",
        location: { kind: "monthly", month: { year: 2026, month: 12 } },
      }),
      makeEntry({
        id: "future-task",
        kind: "task",
        text: "未来月度复盘",
        location: { kind: "future", month: { year: 2027, month: 1 } },
      }),
      makeEntry({
        id: "collection-note",
        kind: "note",
        text: "合集论文记录",
        location: { kind: "collection", collectionId: "collection-1" },
      }),
    ];
    const indexSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 14,
      entries: indexEntries,
      dailyReflections: [
        {
          date: "2026-12-23",
          text: "推进顺利的反思",
          updatedAt: "2026-12-23T13:00:00.000Z",
        },
      ],
      monthlyReflections: [
        {
          month: { year: 2026, month: 12 },
          review: "十二月回顾内容",
          nextFocus: "继续验证",
          updatedAt: "2026-12-23T14:00:00.000Z",
        },
      ],
    };
    const bridge = makeBridge(indexSnapshot);
    bridge.getIndex.mockImplementation(async (request: IndexRequest) =>
      makeIndexView(indexSnapshot, request.query),
    );
    await renderApp(bridge);
    fireEvent.change(screen.getByLabelText("快速记录内容"), {
      target: { value: "索引跳转前草稿" },
    });
    goPrimary("索引");
    expect(await screen.findByText("共 10 条索引")).toBeTruthy();
    expect(screen.getByText("自动汇总 10 条记录")).toBeTruthy();
    expect(screen.getByText("2026年12月（9）")).toBeTruthy();
    expect(screen.getByText("2027年1月（1）")).toBeTruthy();

    const area = document.querySelector(".scroll-area") as HTMLDivElement;
    area.scrollTop = 48;
    fireEvent.scroll(area);

    fireEvent.change(screen.getByLabelText("搜索索引"), {
      target: { value: "会议" },
    });
    expect(await screen.findByText("搜索「会议」：1 条结果")).toBeTruthy();
    await waitFor(() =>
      expect(bridge.getIndex).toHaveBeenLastCalledWith({ query: "会议" }),
    );
    expect(screen.getByText("月度会议纪要")).toBeTruthy();
    fireEvent.change(screen.getByLabelText("搜索索引"), {
      target: { value: "不存在" },
    });
    expect(await screen.findByText("没有找到匹配的记录。")).toBeTruthy();
    fireEvent.change(screen.getByLabelText("搜索索引"), {
      target: { value: "" },
    });
    expect(await screen.findByText("共 10 条索引")).toBeTruthy();

    const openItem = (title: string) => {
      const row = screen.getByText(title).closest(".index-row");
      expect(row).toBeTruthy();
      fireEvent.click(within(row as HTMLElement).getByRole("button", { name: "打开" }));
    };

    openItem("月度会议纪要");
    await waitFor(() =>
      expect(screen.getByText("2026年12月 · 月日志")).toBeTruthy(),
    );
    expect(screen.getByRole("button", { name: "月日志" }).getAttribute("aria-pressed")).toBe("true");
    goPrimary("索引");
    expect(await screen.findByLabelText("搜索索引")).toHaveProperty("value", "");
    await waitFor(() => expect(area.scrollTop).toBe(48));

    fireEvent.change(screen.getByLabelText("搜索索引"), {
      target: { value: "未来月度复盘" },
    });
    expect(await screen.findByText("未来月度复盘")).toBeTruthy();
    openItem("未来月度复盘");
    await waitFor(() =>
      expect(screen.getByText("2027年1月 – 2027年6月")).toBeTruthy(),
    );
    expect(screen.getByRole("button", { name: "未来日志" }).getAttribute("aria-pressed")).toBe("true");

    goPrimary("索引");
    fireEvent.change(await screen.findByLabelText("搜索索引"), {
      target: { value: "合集论文记录" },
    });
    expect(await screen.findByText("合集论文记录")).toBeTruthy();
    openItem("合集论文记录");
    expect(await screen.findByRole("heading", { name: "项目", level: 2 })).toBeTruthy();

    goPrimary("索引");
    fireEvent.change(await screen.findByLabelText("搜索索引"), {
      target: { value: "明日任务" },
    });
    fireEvent.change(screen.getByLabelText("搜索索引"), {
      target: { value: "明天任务" },
    });
    expect(await screen.findByText("明天任务")).toBeTruthy();
    openItem("明天任务");
    await waitFor(() =>
      expect(screen.getByText(dateView("2026-12-24", 0).longDate)).toBeTruthy(),
    );

    goPrimary("日志");
    fireEvent.click(screen.getByRole("button", { name: "日记" }));
    fireEvent.click(screen.getByRole("button", { name: "‹ 前一天" }));
    await waitFor(() =>
      expect(screen.getByText(dateView("2026-12-23", 0).longDate)).toBeTruthy(),
    );
    expect(screen.getByLabelText("快速记录内容")).toHaveProperty(
      "value",
      "索引跳转前草稿",
    );
    goPrimary("索引");
    expect(await screen.findByLabelText("搜索索引")).toHaveProperty(
      "value",
      "明天任务",
    );
  });

  it("keeps collections and index readable while writes are disabled", async () => {
    const readonlySnapshot: JournalSnapshot = {
      ...baseSnapshot,
      readOnly: true,
      writable: false,
      dataMode: "readOnlyPreview",
    };
    const bridge = makeBridge(readonlySnapshot);
    bridge.getIndex.mockImplementation(async (request: IndexRequest) =>
      makeIndexView(readonlySnapshot, request.query),
    );
    await renderApp(bridge);
    goPrimary("合集");
    expect(screen.getByRole("button", { name: "新建合集" })).toHaveProperty(
      "disabled",
      true,
    );
    const row = screen.getByTestId("collection-collection-1");
    expect(within(row).getByRole("button", { name: "重命名" })).toHaveProperty(
      "disabled",
      true,
    );
    expect(within(row).getByRole("button", { name: "归档" })).toHaveProperty(
      "disabled",
      true,
    );
    expect(within(row).getByRole("button", { name: "删除" })).toHaveProperty(
      "disabled",
      true,
    );
    fireEvent.click(within(row).getByRole("button", { name: "打开" }));
    expect(screen.getByPlaceholderText("在合集中添加条目…")).toHaveProperty(
      "disabled",
      true,
    );
    expect(screen.getByRole("button", { name: "记录" })).toHaveProperty(
      "disabled",
      true,
    );
    goPrimary("索引");
    expect(await screen.findByText("共 5 条索引")).toBeTruthy();
    expect(screen.getByText("写周报")).toBeTruthy();
  });
});

describe("stage 2.3 review follow-up: edit conflicts, drafts and scroll", () => {
  it("keeps title drafts across navigation, protects against external edits, and reloads/retries", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);

    fireEvent.click(screen.getByText("写周报"));
    fireEvent.change(screen.getByLabelText("编辑条目内容"), {
      target: { value: "我的标题草稿" },
    });

    // Navigating away and back must not discard the title edit draft.
    goPrimary("索引");
    await screen.findByRole("heading", { name: "索引", level: 2 });
    goPrimary("日志");
    expect(screen.getByLabelText("编辑条目内容")).toHaveProperty(
      "value",
      "我的标题草稿",
    );

    // A background refresh changes the same field while the draft is open.
    const externalText = "外部更新后的标题";
    const externalSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 8,
      entries: baseEntries.map((entry) =>
        entry.id === "task-open" ? { ...entry, text: externalText } : entry,
      ),
    };
    bridge.loadSnapshot.mockResolvedValueOnce(externalSnapshot);
    await act(async () => {
      window.dispatchEvent(new Event("focus"));
      await Promise.resolve();
    });
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("编辑冲突");
    expect(screen.getByLabelText("编辑条目内容")).toHaveProperty(
      "value",
      "我的标题草稿",
    );

    // Reload adopts the newest baseline while preserving the draft.
    bridge.reloadJournal.mockResolvedValueOnce({
      ...externalSnapshot,
      revision: 9,
    });
    fireEvent.click(screen.getByRole("button", { name: "重新载入" }));
    await waitFor(() => expect(screen.queryByRole("alert")).toBeNull());
    expect(screen.getByLabelText("编辑条目内容")).toHaveProperty(
      "value",
      "我的标题草稿",
    );

    bridge.updateEntry.mockResolvedValueOnce({
      ...externalSnapshot,
      revision: 10,
      entries: baseEntries.map((entry) =>
        entry.id === "task-open" ? { ...entry, text: "我的标题草稿" } : entry,
      ),
    });
    fireEvent.click(screen.getByRole("button", { name: "保存编辑" }));
    await waitFor(() =>
      expect(bridge.updateEntry).toHaveBeenCalledWith({
        expectedRevision: 9,
        entryId: "task-open",
        text: "我的标题草稿",
        kind: null,
        baseRevision: 9,
        originalText: externalText,
      }),
    );
    await waitFor(() =>
      expect(screen.queryByLabelText("编辑条目内容")).toBeNull(),
    );
    expect(screen.getByText("我的标题草稿")).toBeTruthy();
  });

  it("keeps title and collection drafts when writes become read-only", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);

    fireEvent.click(screen.getByText("写周报"));
    fireEvent.change(screen.getByLabelText("编辑条目内容"), {
      target: { value: "写保护前标题草稿" },
    });

    const protectedSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 8,
      readOnly: true,
      writable: false,
      writeProtection: {
        kind: "externalModification",
        title: "日志已在外部修改",
        message: "请重新载入",
        canRetryMigration: false,
      },
    };
    bridge.loadSnapshot.mockResolvedValueOnce(protectedSnapshot);
    await act(async () => {
      window.dispatchEvent(new Event("focus"));
      await Promise.resolve();
    });
    const input = screen.getByLabelText("编辑条目内容");
    await waitFor(() => expect(input).toHaveProperty("disabled", true));
    expect(input).toHaveProperty("value", "写保护前标题草稿");
    // Blur while protected must not submit or clear the edit draft.
    fireEvent.blur(input);
    await Promise.resolve();
    expect(bridge.updateEntry).not.toHaveBeenCalled();
    expect(screen.getByLabelText("编辑条目内容")).toHaveProperty(
      "value",
      "写保护前标题草稿",
    );
    // Only an explicit cancel clears the draft while protected.
    expect(screen.getByRole("button", { name: "取消编辑" })).toHaveProperty(
      "disabled",
      false,
    );
  });

  it("detects stale title edits rejected by Rust and retains the draft for retry", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);
    fireEvent.click(screen.getByText("写周报"));
    fireEvent.change(screen.getByLabelText("编辑条目内容"), {
      target: { value: "服务器端冲突草稿" },
    });
    const externalSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 8,
      entries: baseEntries.map((entry) =>
        entry.id === "task-open" ? { ...entry, text: "外部已修改" } : entry,
      ),
    };
    bridge.updateEntry.mockRejectedValueOnce(
      new Error("编辑冲突：条目内容已被其他修改，草稿已保留，请重新载入后重试"),
    );
    bridge.loadSnapshot.mockResolvedValueOnce(externalSnapshot);
    fireEvent.click(screen.getByRole("button", { name: "保存编辑" }));
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("编辑冲突");
    expect(screen.getByLabelText("编辑条目内容")).toHaveProperty(
      "value",
      "服务器端冲突草稿",
    );
    await waitFor(() => expect(bridge.loadSnapshot).toHaveBeenCalledTimes(2));
  });

  it("protects collection rename drafts against external changes and retries after reload", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);
    goPrimary("合集");
    fireEvent.click(
      within(screen.getByTestId("collection-collection-1")).getByRole("button", {
        name: "重命名",
      }),
    );
    fireEvent.change(screen.getByLabelText("合集名称"), {
      target: { value: "我的重命名草稿" },
    });

    const externalCollection = {
      ...baseSnapshot.collections[0],
      name: "外部改名",
      colorHex: "#B4690E",
    };
    const externalSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 9,
      collections: [externalCollection],
    };
    bridge.loadSnapshot.mockResolvedValueOnce(externalSnapshot);
    await act(async () => {
      window.dispatchEvent(new Event("focus"));
      await Promise.resolve();
    });
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("编辑冲突");
    expect(screen.getByLabelText("合集名称")).toHaveProperty(
      "value",
      "我的重命名草稿",
    );

    bridge.reloadJournal.mockResolvedValueOnce({
      ...externalSnapshot,
      revision: 10,
    });
    fireEvent.click(screen.getByRole("button", { name: "重新载入" }));
    await waitFor(() => expect(screen.queryByRole("alert")).toBeNull());
    expect(screen.getByLabelText("合集名称")).toHaveProperty(
      "value",
      "我的重命名草稿",
    );

    bridge.updateCollection.mockResolvedValueOnce({
      ...externalSnapshot,
      revision: 11,
      collections: [{ ...externalCollection, name: "我的重命名草稿" }],
    });
    fireEvent.click(screen.getByRole("button", { name: "保存名称" }));
    await waitFor(() =>
      expect(bridge.updateCollection).toHaveBeenCalledWith({
        expectedRevision: 10,
        collectionId: "collection-1",
        name: "我的重命名草稿",
        colorHex: "#B4690E",
        baseRevision: 10,
        originalName: "外部改名",
        originalColorHex: "#B4690E",
      }),
    );
    await waitFor(() => expect(screen.queryByLabelText("合集名称")).toBeNull());
  });

  it("adds the collection palette to collection detail, excludes the owner, preserves drafts and resolves conflicts", async () => {
    const ownedEntry = makeEntry({
      id: "owned-1",
      kind: "note",
      text: "合集自有条目",
      location: { kind: "collection", collectionId: "collection-1" },
      collectionIds: [],
    });
    const snapshot: JournalSnapshot = {
      ...baseSnapshot,
      revision: 12,
      collections: [
        ...baseSnapshot.collections,
        {
          id: "collection-2",
          name: "学习",
          isArchived: false,
          createdAt: "2026-12-02T09:00:00.000Z",
          updatedAt: "2026-12-02T09:00:00.000Z",
        },
      ],
      entries: [...baseEntries, ownedEntry],
    };
    const bridge = makeBridge(snapshot);
    await renderApp(bridge);
    goPrimary("合集");
    fireEvent.click(
      within(screen.getByTestId("collection-collection-1")).getByRole("button", {
        name: "打开",
      }),
    );
    const ownedRow = screen.getByTestId("entry-owned-1");
    expect(within(ownedRow).getByText("删除原始记录")).toBeTruthy();
    fireEvent.click(within(ownedRow).getByRole("button", { name: "合集" }));
    let palette = screen.getByTestId("inline-palette-owned-1");
    // The owning collection is not offered as a duplicate reference.
    expect(within(palette).queryByRole("button", { name: "项目" })).toBeNull();
    expect(within(palette).getByRole("button", { name: "学习" })).toBeTruthy();

    fireEvent.click(within(palette).getByRole("button", { name: "学习" }));
    expect(
      within(palette)
        .getByRole("button", { name: "✓ 学习" })
        .getAttribute("aria-pressed"),
    ).toBe("true");

    // Draft survives switching tabs; reopening the palette restores the choice.
    goPrimary("索引");
    await screen.findByRole("heading", { name: "索引", level: 2 });
    goPrimary("合集");
    fireEvent.click(
      within(screen.getByTestId("entry-owned-1")).getByRole("button", {
        name: "合集",
      }),
    );
    palette = screen.getByTestId("inline-palette-owned-1");
    expect(
      within(palette)
        .getByRole("button", { name: "✓ 学习" })
        .getAttribute("aria-pressed"),
    ).toBe("true");

    // External reference edit conflicts with the open draft.
    const externalEntry = {
      ...ownedEntry,
      collectionIds: ["collection-2"],
    };
    const externalSnapshot: JournalSnapshot = {
      ...snapshot,
      revision: 13,
      entries: snapshot.entries.map((entry) =>
        entry.id === "owned-1" ? externalEntry : entry,
      ),
    };
    bridge.loadSnapshot.mockResolvedValueOnce(externalSnapshot);
    await act(async () => {
      window.dispatchEvent(new Event("focus"));
      await Promise.resolve();
    });
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("编辑冲突");

    bridge.reloadJournal.mockResolvedValueOnce({
      ...externalSnapshot,
      revision: 14,
    });
    fireEvent.click(within(palette).getByRole("button", { name: "重新载入" }));
    await waitFor(() =>
      expect(within(palette).queryByRole("alert")).toBeNull(),
    );
    expect(
      within(palette)
        .getByRole("button", { name: "✓ 学习" })
        .getAttribute("aria-pressed"),
    ).toBe("true");

    bridge.updateEntryCollections.mockResolvedValueOnce({
      ...externalSnapshot,
      revision: 15,
    });
    fireEvent.click(within(palette).getByRole("button", { name: "完成" }));
    await waitFor(() =>
      expect(bridge.updateEntryCollections).toHaveBeenCalledWith({
        expectedRevision: 14,
        entryId: "owned-1",
        collectionIds: ["collection-2"],
        baseRevision: 14,
        originalCollectionIds: ["collection-2"],
      }),
    );
    await waitFor(() =>
      expect(screen.queryByTestId("inline-palette-owned-1")).toBeNull(),
    );
  });

  it("restores separate scroll positions for the collections list and each detail", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);
    goPrimary("合集");
    const area = document.querySelector(".scroll-area") as HTMLDivElement;

    area.scrollTop = 90;
    fireEvent.scroll(area);
    fireEvent.click(
      within(screen.getByTestId("collection-collection-1")).getByRole("button", {
        name: "打开",
      }),
    );
    await waitFor(() => expect(area.scrollTop).toBe(0));

    area.scrollTop = 33;
    fireEvent.scroll(area);
    fireEvent.click(screen.getByRole("button", { name: "‹ 全部合集" }));
    await waitFor(() => expect(area.scrollTop).toBe(90));

    fireEvent.click(
      within(screen.getByTestId("collection-collection-1")).getByRole("button", {
        name: "打开",
      }),
    );
    await waitFor(() => expect(area.scrollTop).toBe(33));
  });
});

describe("stage 2.4 reflections, full inline editing, rapid pickers and event assignment", () => {
  it("saves, retries, discards and preserves per-date daily reflection drafts across dates and tabs", async () => {
    let latest: JournalSnapshot = { ...baseSnapshot, revision: 7 };
    const bridge = makeBridge(latest);
    bridge.loadSnapshot.mockImplementation(async () => latest);
    bridge.saveDailyReflection.mockImplementation(async (request) => {
      if (request.text === "今天很专注") {
        latest = {
          ...latest,
          revision: latest.revision + 1,
          dailyReflections: [
            {
              date: request.date,
              text: request.text,
              updatedAt: "2026-12-23T02:00:00.000Z",
            },
          ],
        };
        return { snapshot: latest, outcome: "saved" };
      }
      latest = {
        ...latest,
        revision: latest.revision + 1,
        dailyReflections: [
          {
            date: request.date,
            text: request.text,
            updatedAt: "2026-12-23T03:00:00.000Z",
          },
        ],
      };
      return { snapshot: latest, outcome: "saved" };
    });
    await renderApp(bridge);

    const textarea = screen.getByLabelText("日反思正文") as HTMLTextAreaElement;
    fireEvent.change(textarea, { target: { value: "今天很专注" } });
    fireEvent.click(screen.getByRole("button", { name: "保存反思" }));
    await waitFor(() => expect(bridge.saveDailyReflection).toHaveBeenCalledWith({
      expectedRevision: 7,
      baseRevision: 7,
      date: "2026-12-23",
      text: "今天很专注",
      originalText: "",
    }));
    expect(await screen.findByText("已保存")).toBeTruthy();

    // Saving unchanged content reports 内容未更改 without a Rust call.
    fireEvent.click(screen.getByRole("button", { name: "保存反思" }));
    expect(await screen.findByText("内容未更改")).toBeTruthy();
    expect(bridge.saveDailyReflection).toHaveBeenCalledTimes(1);

    // Failure keeps the unsaved draft and allows retry from the latest revision.
    fireEvent.change(textarea, { target: { value: "新的反思草稿" } });
    bridge.saveDailyReflection.mockRejectedValueOnce(new Error("磁盘写入失败"));
    fireEvent.click(screen.getByRole("button", { name: "保存反思" }));
    await waitFor(() =>
      expect(screen.getByText(/磁盘写入失败；草稿已保留/)).toBeTruthy(),
    );
    expect(textarea.value).toBe("新的反思草稿");

    // Per-date drafts survive date navigation and primary-tab switches.
    fireEvent.click(screen.getByRole("button", { name: "后一天 ›" }));
    await waitFor(() =>
      expect(screen.getByText("2026年12月24日 · 星期四")).toBeTruthy(),
    );
    const nextTextarea = screen.getByLabelText("日反思正文") as HTMLTextAreaElement;
    expect(nextTextarea.value).toBe("");
    fireEvent.change(nextTextarea, { target: { value: "24日草稿" } });
    const nav = screen.getByRole("navigation", { name: "主导航" });
    fireEvent.click(within(nav).getByRole("button", { name: "合集" }));
    fireEvent.click(within(nav).getByRole("button", { name: "日志" }));
    expect((screen.getByLabelText("日反思正文") as HTMLTextAreaElement).value).toBe(
      "24日草稿",
    );
    fireEvent.click(screen.getByRole("button", { name: "‹ 前一天" }));
    await waitFor(() =>
      expect(screen.getByText("2026年12月23日 · 星期三")).toBeTruthy(),
    );
    expect((screen.getByLabelText("日反思正文") as HTMLTextAreaElement).value).toBe(
      "新的反思草稿",
    );
    expect(await screen.findByText("已恢复未保存草稿")).toBeTruthy();

    // Retry succeeds with the refreshed latest revision and clears the draft.
    fireEvent.click(screen.getByRole("button", { name: "保存反思" }));
    await waitFor(() =>
      expect(bridge.saveDailyReflection).toHaveBeenLastCalledWith({
        expectedRevision: 8,
        baseRevision: 8,
        date: "2026-12-23",
        text: "新的反思草稿",
        originalText: "今天很专注",
      }),
    );
    await waitFor(() => expect(screen.getByText("已保存")).toBeTruthy());

    // Discard restores the saved content and reports the Swift status.
    fireEvent.change(screen.getByLabelText("日反思正文"), {
      target: { value: "会被放弃" },
    });
    fireEvent.click(screen.getByRole("button", { name: "放弃草稿" }));
    expect((screen.getByLabelText("日反思正文") as HTMLTextAreaElement).value).toBe(
      "新的反思草稿",
    );
    expect(await screen.findByText("已恢复为已保存内容")).toBeTruthy();

    // Write protection disables the editor and save button.
    const protectedBridge = makeBridge({
      ...baseSnapshot,
      writable: false,
      readOnly: true,
      writeProtection: {
        kind: "legacyMigrationFailed",
        title: "旧版数据迁移失败",
        message: "请先处理迁移",
        canRetryMigration: false,
      },
    });
    cleanup();
    await renderApp(protectedBridge);
    expect((screen.getByLabelText("日反思正文") as HTMLTextAreaElement).disabled).toBe(
      true,
    );
    expect(
      (screen.getByRole("button", { name: "保存反思" }) as HTMLButtonElement).disabled,
    ).toBe(true);
  });

  it("saves monthly review and next focus in one command, preserves legacy hints and per-month drafts", async () => {
    let latest: JournalSnapshot = {
      ...baseSnapshot,
      monthlyReflections: [
        {
          month: { year: 2026, month: 12 },
          review: "已有回顾",
          nextFocus: "",
          updatedAt: "2026-12-20T01:00:00.000Z",
          legacyDetail: {
            source: "weekly-plans.json",
            summary: "旧版周复盘",
            rawJSON: "{}",
          },
        },
      ],
    };
    const bridge = makeBridge(latest);
    bridge.loadSnapshot.mockImplementation(async () => latest);
    bridge.saveMonthlyReflection.mockImplementation(async (request) => {
      latest = {
        ...latest,
        revision: latest.revision + 1,
        monthlyReflections: [
          {
            month: request.month,
            review: request.review,
            nextFocus: request.nextFocus,
            updatedAt: "2026-12-23T02:00:00.000Z",
            legacyDetail:
              request.month.year === 2026 && request.month.month === 12
                ? {
                    source: "weekly-plans.json",
                    summary: "旧版周复盘",
                    rawJSON: "{}",
                  }
                : undefined,
          },
        ],
      };
      return { snapshot: latest, outcome: "saved" };
    });
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));

    expect(
      await screen.findByText("含旧版周复盘记录，可编辑后保存"),
    ).toBeTruthy();
    const review = screen.getByLabelText("本月回顾") as HTMLTextAreaElement;
    const focus = screen.getByLabelText("下月重点") as HTMLTextAreaElement;
    expect(review.value).toBe("已有回顾");

    fireEvent.change(review, { target: { value: "12月回顾草稿" } });
    fireEvent.change(focus, { target: { value: "1月重点草稿" } });
    bridge.saveMonthlyReflection.mockRejectedValueOnce(new Error("月度保存失败"));
    fireEvent.click(screen.getByRole("button", { name: "保存月度反思" }));
    await waitFor(() =>
      expect(screen.getByText(/月度保存失败；草稿已保留/)).toBeTruthy(),
    );
    expect(review.value).toBe("12月回顾草稿");
    expect(focus.value).toBe("1月重点草稿");

    fireEvent.click(screen.getByRole("button", { name: "保存月度反思" }));
    await waitFor(() =>
      expect(bridge.saveMonthlyReflection).toHaveBeenLastCalledWith({
        expectedRevision: 7,
        baseRevision: 7,
        month: { year: 2026, month: 12 },
        review: "12月回顾草稿",
        nextFocus: "1月重点草稿",
        originalReview: "已有回顾",
        originalNextFocus: "",
      }),
    );
    expect(await screen.findByText("已保存")).toBeTruthy();

    // Leaving both fields unchanged reports 内容未更改.
    fireEvent.click(screen.getByRole("button", { name: "保存月度反思" }));
    expect(await screen.findByText("内容未更改")).toBeTruthy();

    // Per-month drafts survive month navigation.
    fireEvent.change(review, { target: { value: "十二月未保存" } });
    fireEvent.click(screen.getByRole("button", { name: "下个月 ›" }));
    await waitFor(() =>
      expect(screen.getByText("2027年1月 · 月日志")).toBeTruthy(),
    );
    const januaryReview = screen.getByLabelText("本月回顾") as HTMLTextAreaElement;
    expect(januaryReview.value).toBe("");
    fireEvent.change(januaryReview, { target: { value: "一月草稿" } });
    fireEvent.click(screen.getByRole("button", { name: "‹ 上个月" }));
    await waitFor(() =>
      expect(screen.getByText("2026年12月 · 月日志")).toBeTruthy(),
    );
    expect((screen.getByLabelText("本月回顾") as HTMLTextAreaElement).value).toBe(
      "十二月未保存",
    );
    expect(await screen.findByText("已恢复未保存草稿")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "放弃草稿" }));
    expect((screen.getByLabelText("本月回顾") as HTMLTextAreaElement).value).toBe(
      "12月回顾草稿",
    );
    expect(await screen.findByText("已放弃未保存草稿")).toBeTruthy();
  });

  it("edits full entries inline in monthly, future and collection detail with IME and retry protection", async () => {
    const ownedEntry: JournalEntry = {
      id: "owned-1",
      kind: "note",
      state: "open",
      text: "合集原始条目",
      location: { kind: "collection", collectionId: "collection-1" },
      collectionIds: [],
      createdAt: "2026-12-23T01:00:00.000Z",
      updatedAt: "2026-12-23T01:00:00.000Z",
    };
    const monthlyEntry: JournalEntry = {
      ...ownedEntry,
      id: "monthly-1",
      text: "月志条目",
      location: { kind: "monthly", month: { year: 2026, month: 12 } },
    };
    const futureEntry: JournalEntry = {
      ...ownedEntry,
      id: "future-1",
      text: "未来条目",
      location: { kind: "future", month: { year: 2027, month: 1 } },
    };
    const initial: JournalSnapshot = {
      ...baseSnapshot,
      entries: [...baseEntries, ownedEntry, monthlyEntry, futureEntry],
    };
    const bridge = makeBridge(initial);
    bridge.loadSnapshot.mockResolvedValue(initial);
    await renderApp(bridge);

    // Monthly log inline edit: IME Enter does not save, blur saves on retry.
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    fireEvent.click(await screen.findByRole("button", { name: "月志条目" }));
    const monthlyInput = screen.getByLabelText("编辑条目内容") as HTMLInputElement;
    fireEvent.change(monthlyInput, { target: { value: "月志新标题" } });
    bridge.updateEntry.mockRejectedValueOnce(new Error("保存失败"));
    fireEvent.keyDown(monthlyInput, { key: "Enter", code: "Enter", keyCode: 229 });
    expect(bridge.updateEntry).not.toHaveBeenCalled();
    fireEvent.keyDown(monthlyInput, { key: "Enter", code: "Enter" });
    await waitFor(() => expect(bridge.updateEntry).toHaveBeenCalledTimes(1));
    expect(monthlyInput.value).toBe("月志新标题");
    fireEvent.blur(monthlyInput);
    await waitFor(() => expect(bridge.updateEntry).toHaveBeenCalledTimes(2));
    expect(bridge.updateEntry).toHaveBeenLastCalledWith(
      expect.objectContaining({
        entryId: "monthly-1",
        text: "月志新标题",
        baseRevision: 7,
        originalText: "月志条目",
      }),
    );

    // Future log inline edit with Escape cancellation.
    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    fireEvent.click(await screen.findByRole("button", { name: "未来条目" }));
    const futureInput = screen.getByLabelText("编辑条目内容") as HTMLInputElement;
    fireEvent.change(futureInput, { target: { value: "不应保存" } });
    fireEvent.keyDown(futureInput, { key: "Escape", code: "Escape" });
    expect(screen.queryByLabelText("编辑条目内容")).toBeNull();
    expect(screen.getByRole("button", { name: "未来条目" })).toBeTruthy();

    // Collection detail inline edit also uses the shared controlled draft.
    const nav = screen.getByRole("navigation", { name: "主导航" });
    fireEvent.click(within(nav).getByRole("button", { name: "合集" }));
    fireEvent.click(
      within(screen.getByTestId("collection-collection-1")).getByRole("button", {
        name: "打开",
      }),
    );
    fireEvent.click(await screen.findByRole("button", { name: "合集原始条目" }));
    const detailInput = screen.getByLabelText("编辑条目内容") as HTMLInputElement;
    fireEvent.change(detailInput, { target: { value: "合集条目新标题" } });
    fireEvent.click(screen.getByRole("button", { name: "保存编辑" }));
    await waitFor(() =>
      expect(bridge.updateEntry).toHaveBeenLastCalledWith(
        expect.objectContaining({
          entryId: "owned-1",
          text: "合集条目新标题",
        }),
      ),
    );
  });

  it("selects collections and events in rapid entry, creates collections inline and hides event picker for non-tasks", async () => {
    const archivedCollection = {
      id: "collection-archived",
      name: "旧项目",
      colorHex: undefined,
      isArchived: true,
      createdAt: "2026-12-01T09:00:00.000Z",
      updatedAt: "2026-12-01T09:00:00.000Z",
    };
    const initial: JournalSnapshot = {
      ...baseSnapshot,
      collections: [...baseSnapshot.collections, archivedCollection],
    };
    const bridge = makeBridge(initial);
    bridge.loadSnapshot.mockResolvedValue(initial);
    bridge.addRapidEntry.mockResolvedValueOnce({ ...initial, revision: 9 });
    await renderApp(bridge);

    const collectionSelect = screen.getByRole("combobox", { name: "条目合集" });
    expect(collectionSelect.textContent).toContain("不加入合集");
    fireEvent.click(collectionSelect);
    expect(collectionSelect.getAttribute("aria-expanded")).toBe("true");
    const collectionList = screen.getByRole("listbox", { name: "条目合集" });
    expect(
      within(collectionList).getByRole("option", { name: "不加入合集" }),
    ).toBeTruthy();
    expect(
      within(collectionList).getByRole("option", { name: "项目" }),
    ).toBeTruthy();
    expect(
      within(collectionList).getByRole("option", { name: "＋ 新建合集" }),
    ).toBeTruthy();
    expect(
      within(collectionList).queryByRole("option", { name: "旧项目" }),
    ).toBeNull();
    fireEvent.click(within(collectionList).getByRole("option", { name: "项目" }));
    expect(screen.queryByRole("listbox", { name: "条目合集" })).toBeNull();
    expect(collectionSelect.textContent).toContain("项目");

    const eventSelect = screen.getByRole("combobox", { name: "归属事件" });
    fireEvent.click(eventSelect);
    const eventList = screen.getByRole("listbox", { name: "归属事件" });
    expect(
      within(eventList).getByRole("option", { name: "不归属事件" }),
    ).toBeTruthy();
    expect(
      within(eventList).getByRole("option", { name: "○ 产品评审 · 12月23日" }),
    ).toBeTruthy();
    fireEvent.click(
      within(eventList).getByRole("option", { name: "○ 产品评审 · 12月23日" }),
    );
    expect(eventSelect.textContent).toContain("产品评审");
    fireEvent.change(screen.getByLabelText("快速记录内容"), {
      target: { value: "带归属的任务" },
    });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));
    await waitFor(() =>
      expect(bridge.addRapidEntry).toHaveBeenCalledWith(
        expect.objectContaining({
          rawText: "带归属的任务",
          collectionIds: ["collection-1"],
          eventId: "event-1",
        }),
      ),
    );
    expect(
      (await screen.findByRole("status")).textContent,
    ).toContain("已加入合集「项目」 · 已归属事件「产品评审」");

    // Inline creation failure keeps the creator and its input open.
    const failedCollectionSelect = screen.getByRole("combobox", { name: "条目合集" });
    fireEvent.click(failedCollectionSelect);
    fireEvent.click(screen.getByRole("option", { name: "＋ 新建合集" }));
    const nameInput = screen.getByLabelText("新合集名称") as HTMLInputElement;
    fireEvent.change(nameInput, { target: { value: "新合集" } });
    bridge.createCollection.mockRejectedValueOnce(new Error("合集名称已存在"));
    fireEvent.click(screen.getByRole("button", { name: "创建" }));
    await waitFor(() => expect(screen.getByText("合集名称已存在")).toBeTruthy());
    expect((screen.getByLabelText("新合集名称") as HTMLInputElement).value).toBe(
      "新合集",
    );

    // Successful retry selects the newly created collection and closes the creator.
    bridge.createCollection.mockResolvedValueOnce({
      ...initial,
      revision: 10,
      collections: [
        ...initial.collections,
        {
          id: "collection-new",
          name: "新合集",
          colorHex: undefined,
          isArchived: false,
          createdAt: "2026-12-23T02:00:00.000Z",
          updatedAt: "2026-12-23T02:00:00.000Z",
        },
      ],
    });
    fireEvent.click(screen.getByRole("button", { name: "创建" }));
    await waitFor(() => expect(screen.queryByLabelText("新合集名称")).toBeNull());
    expect(
      screen.getByRole("combobox", { name: "条目合集" }).textContent,
    ).toContain("新合集");
    expect(bridge.createCollection).toHaveBeenLastCalledWith(
      expect.objectContaining({ name: "新合集", colorHex: null }),
    );

    fireEvent.change(screen.getByLabelText("快速记录内容"), {
      target: { value: "新合集任务" },
    });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));
    await waitFor(() =>
      expect(bridge.addRapidEntry).toHaveBeenLastCalledWith(
        expect.objectContaining({
          rawText: "新合集任务",
          collectionIds: ["collection-new"],
          eventId: "event-1",
        }),
      ),
    );

    // Event and note kinds hide the event picker and never send an event id.
    fireEvent.click(screen.getByRole("button", { name: "○ 事件" }));
    expect(screen.queryByLabelText("归属事件")).toBeNull();
    bridge.addRapidEntry.mockResolvedValueOnce({ ...initial, revision: 10 });
    fireEvent.change(screen.getByLabelText("快速记录内容"), {
      target: { value: "○ 新事件" },
    });
    fireEvent.click(screen.getByRole("button", { name: "记录" }));
    await waitFor(() =>
      expect(bridge.addRapidEntry).toHaveBeenLastCalledWith(
        expect.objectContaining({ kind: "event", eventId: null }),
      ),
    );
    fireEvent.click(screen.getByRole("button", { name: "– 笔记" }));
    expect(screen.queryByLabelText("归属事件")).toBeNull();
  });

  it("supports keyboard selection, Escape and outside dismissal on editorial pickers", async () => {
    const bridge = makeBridge({ ...baseSnapshot });
    await renderApp(bridge);
    const collectionSelect = screen.getByRole("combobox", { name: "条目合集" });
    collectionSelect.focus();
    fireEvent.keyDown(collectionSelect, { key: "ArrowDown" });
    expect(collectionSelect.getAttribute("aria-expanded")).toBe("true");
    const list = screen.getByRole("listbox", { name: "条目合集" });
    expect(
      within(list)
        .getByRole("option", { name: "不加入合集" })
        .getAttribute("aria-selected"),
    ).toBe("true");
    fireEvent.keyDown(collectionSelect, { key: "ArrowDown" });
    fireEvent.keyDown(collectionSelect, { key: "Enter" });
    expect(screen.queryByRole("listbox", { name: "条目合集" })).toBeNull();
    expect(collectionSelect.textContent).toContain("项目");

    fireEvent.keyDown(collectionSelect, { key: "ArrowDown" });
    expect(collectionSelect.getAttribute("aria-expanded")).toBe("true");
    fireEvent.keyDown(collectionSelect, { key: "Escape" });
    expect(screen.queryByRole("listbox", { name: "条目合集" })).toBeNull();
    expect(collectionSelect.getAttribute("aria-expanded")).toBe("false");

    fireEvent.keyDown(collectionSelect, { key: " " });
    expect(collectionSelect.getAttribute("aria-expanded")).toBe("true");
    fireEvent.mouseDown(document.body);
    expect(screen.queryByRole("listbox", { name: "条目合集" })).toBeNull();
  });

  it("opens the editorial date calendar, selects days and supports keyboard navigation", async () => {
    const bridge = makeBridge({ ...baseSnapshot });
    await renderApp(bridge);
    const recordDate = screen.getByRole("combobox", {
      name: "记录日期",
    }) as HTMLInputElement;
    expect(recordDate.value).toBe("2026-12-23");

    fireEvent.click(recordDate);
    let dialog = screen.getByRole("dialog", { name: "选择日期" });
    expect(within(dialog).getByText("2026年12月")).toBeTruthy();
    expect(document.activeElement).toBe(
      within(dialog).getByRole("button", { name: "2026年12月23日" }),
    );
    fireEvent.keyDown(document.activeElement!, { key: "ArrowRight" });
    expect(document.activeElement).toBe(
      within(dialog).getByRole("button", { name: "2026年12月24日" }),
    );
    fireEvent.keyDown(document.activeElement!, { key: "ArrowDown" });
    expect(document.activeElement).toBe(
      within(dialog).getByRole("button", { name: "2026年12月31日" }),
    );
    fireEvent.keyDown(document.activeElement!, { key: "ArrowRight" });
    expect(within(dialog).getByText("2027年1月")).toBeTruthy();
    expect(document.activeElement).toBe(
      within(dialog).getByRole("button", { name: "2027年1月1日" }),
    );
    fireEvent.keyDown(document.activeElement!, { key: "Enter" });
    expect(screen.queryByRole("dialog", { name: "选择日期" })).toBeNull();
    expect(recordDate.value).toBe("2027-01-01");

    fireEvent.click(recordDate);
    dialog = screen.getByRole("dialog", { name: "选择日期" });
    fireEvent.click(within(dialog).getByRole("button", { name: "下一年" }));
    expect(within(dialog).getByText("2028年1月")).toBeTruthy();
    fireEvent.click(within(dialog).getByRole("button", { name: "上个月" }));
    expect(within(dialog).getByText("2027年12月")).toBeTruthy();
    fireEvent.click(
      within(dialog).getByRole("button", { name: "2027年12月25日" }),
    );
    expect(screen.queryByRole("dialog", { name: "选择日期" })).toBeNull();
    expect(recordDate.value).toBe("2027-12-25");

    fireEvent.click(recordDate);
    dialog = screen.getByRole("dialog", { name: "选择日期" });
    fireEvent.keyDown(dialog, { key: "Escape" });
    expect(screen.queryByRole("dialog", { name: "选择日期" })).toBeNull();
    expect(recordDate.value).toBe("2027-12-25");
    expect(document.activeElement).toBe(recordDate);
  });

  it("keeps calendar focus after mouse month navigation and restores it on Escape for all three date fields", async () => {
    const bridge = makeBridge({ ...baseSnapshot });
    await renderApp(bridge);

    async function exerciseDatePicker(
      input: HTMLInputElement,
      initialValue: string,
      expectedNextMonthDay: string,
      expectedNextYearDay: string,
      expectedAfterArrow: string,
      expectedFinalIso: string,
    ) {
      fireEvent.click(input);
      let dialog = screen.getByRole("dialog", { name: "选择日期" });
      expect(within(dialog).getByText("2026年12月")).toBeTruthy();

      fireEvent.click(within(dialog).getByRole("button", { name: "下个月" }));
      expect(screen.getByRole("dialog", { name: "选择日期" })).toBeTruthy();
      expect(within(dialog).getByText("2027年1月")).toBeTruthy();
      const focusedAfterMonth = document.activeElement as HTMLElement | null;
      expect(focusedAfterMonth).not.toBeNull();
      expect(dialog.contains(focusedAfterMonth)).toBe(true);
      expect(focusedAfterMonth?.getAttribute("aria-label")).toBe(
        expectedNextMonthDay,
      );
      expect(input.value).toBe(initialValue);

      fireEvent.keyDown(document.activeElement!, { key: "Escape" });
      expect(screen.queryByRole("dialog", { name: "选择日期" })).toBeNull();
      expect(document.activeElement).toBe(input);
      expect(input.value).toBe(initialValue);

      fireEvent.click(input);
      dialog = screen.getByRole("dialog", { name: "选择日期" });
      fireEvent.click(within(dialog).getByRole("button", { name: "下一年" }));
      expect(within(dialog).getByText("2027年12月")).toBeTruthy();
      const focusedAfterYear = document.activeElement as HTMLElement | null;
      expect(focusedAfterYear).not.toBeNull();
      expect(dialog.contains(focusedAfterYear)).toBe(true);
      expect(focusedAfterYear?.getAttribute("aria-label")).toBe(
        expectedNextYearDay,
      );
      fireEvent.keyDown(document.activeElement!, { key: "ArrowRight" });
      expect((document.activeElement as HTMLElement).getAttribute("aria-label")).toBe(
        expectedAfterArrow,
      );
      fireEvent.keyDown(document.activeElement!, { key: "Enter" });
      expect(screen.queryByRole("dialog", { name: "选择日期" })).toBeNull();
      expect(document.activeElement).toBe(input);
      await waitFor(() => expect(input.value).toBe(expectedFinalIso));
    }

    const recordDate = screen.getByRole("combobox", {
      name: "记录日期",
    }) as HTMLInputElement;
    await exerciseDatePicker(
      recordDate,
      "2026-12-23",
      "2027年1月23日",
      "2027年12月23日",
      "2027年12月24日",
      "2027-12-24",
    );

    const taskRow = screen.getByTestId("entry-task-open");
    fireEvent.click(within(taskRow).getByRole("button", { name: "迁移" }));
    const palette = await screen.findByRole("group", {
      name: "迁移未完成任务：「写周报」",
    });
    const targetDate = within(palette).getByLabelText(
      "目标日期",
    ) as HTMLInputElement;
    expect(targetDate.value).toBe("2026-12-24");
    // Day 24 shifts to 2027-12-25 after ArrowRight.
    await exerciseDatePicker(
      targetDate,
      "2026-12-24",
      "2027年1月24日",
      "2027年12月24日",
      "2027年12月25日",
      "2027-12-25",
    );
    expect(
      screen.getByRole("group", { name: "迁移未完成任务：「写周报」" }),
    ).toBeTruthy();

    const journalDate = screen.getByRole("combobox", {
      name: "日记日期",
    }) as HTMLInputElement;
    await exerciseDatePicker(
      journalDate,
      "2026-12-23",
      "2027年1月23日",
      "2027年12月23日",
      "2027年12月24日",
      "2027-12-24",
    );
    await waitFor(() =>
      expect(screen.getByText("2027年12月24日 · 星期五")).toBeTruthy(),
    );
  });

  it("keeps focus on a control the user chose while an async date request is pending", async () => {
    const bridge = makeBridge({ ...baseSnapshot });
    await renderApp(bridge);
    const pendingRequest = createDeferred<LocalDateView>();
    bridge.shiftLocalDate.mockImplementationOnce(() => pendingRequest.promise);
    const journalDate = screen.getByRole("combobox", {
      name: "日记日期",
    }) as HTMLInputElement;

    fireEvent.click(journalDate);
    fireEvent.click(
      within(screen.getByRole("dialog", { name: "选择日期" })).getByRole(
        "button",
        { name: "2026年12月24日" },
      ),
    );
    expect(journalDate.disabled).toBe(true);

    const navButton = within(
      screen.getByRole("navigation", { name: "主导航" }),
    ).getByRole("button", { name: "合集" });
    navButton.focus();
    expect(document.activeElement).toBe(navButton);

    await act(async () => {
      pendingRequest.resolve(dateView("2026-12-24", 0));
      await pendingRequest.promise;
    });
    await waitFor(() => expect(journalDate.value).toBe("2026-12-24"));
    expect(journalDate.disabled).toBe(false);
    expect(document.activeElement).toBe(navButton);
  });

  it("restores focus to the date input after an async date request disabled it", async () => {
    const bridge = makeBridge({ ...baseSnapshot });
    await renderApp(bridge);
    const pendingRequest = createDeferred<LocalDateView>();
    bridge.shiftLocalDate.mockImplementationOnce(() => pendingRequest.promise);
    const journalDate = screen.getByRole("combobox", {
      name: "日记日期",
    }) as HTMLInputElement;

    fireEvent.click(journalDate);
    fireEvent.click(
      within(screen.getByRole("dialog", { name: "选择日期" })).getByRole(
        "button",
        { name: "2026年12月24日" },
      ),
    );
    expect(journalDate.disabled).toBe(true);
    // WebKit blurs a focused input when the busy state disables it.
    journalDate.blur();
    expect(document.activeElement).not.toBe(journalDate);

    await act(async () => {
      pendingRequest.resolve(dateView("2026-12-24", 0));
      await pendingRequest.promise;
    });
    await waitFor(() => expect(journalDate.value).toBe("2026-12-24"));
    expect(journalDate.disabled).toBe(false);
    await waitFor(() => expect(document.activeElement).toBe(journalDate));

    fireEvent.keyDown(journalDate, { key: "ArrowDown" });
    expect(screen.getByRole("dialog", { name: "选择日期" })).toBeTruthy();
  });

  it("clears focus restoration after a synchronous date selection before unrelated busy changes", async () => {
    const bridge = makeBridge({ ...baseSnapshot });
    await renderApp(bridge);
    const recordDate = screen.getByRole("combobox", {
      name: "记录日期",
    }) as HTMLInputElement;

    fireEvent.click(recordDate);
    fireEvent.click(
      within(screen.getByRole("dialog", { name: "选择日期" })).getByRole(
        "button",
        { name: "2026年12月24日" },
      ),
    );
    expect(recordDate.value).toBe("2026-12-24");
    expect(screen.queryByRole("dialog", { name: "选择日期" })).toBeNull();

    const pendingRequest = createDeferred<LocalDateView>();
    bridge.shiftLocalDate.mockImplementationOnce(() => pendingRequest.promise);
    fireEvent.click(screen.getByRole("button", { name: "后一天 ›" }));
    expect(bridge.shiftLocalDate).toHaveBeenLastCalledWith({
      date: "2026-12-23",
      offsetDays: 1,
    });
    recordDate.blur();
    expect(document.activeElement).toBe(document.body);

    await act(async () => {
      pendingRequest.resolve(dateView("2026-12-24", 0));
      await pendingRequest.promise;
    });
    await waitFor(() =>
      expect(screen.getByText("2026年12月24日 · 星期四")).toBeTruthy(),
    );
    expect(recordDate.disabled).toBe(false);
    expect(document.activeElement).not.toBe(recordDate);
    expect(document.activeElement).toBe(document.body);
  });

  it("assigns, reassigns and cancels task event ownership through the inline palette", async () => {
    let latest: JournalSnapshot = { ...baseSnapshot, revision: 7 };
    const bridge = makeBridge(latest);
    bridge.loadSnapshot.mockImplementation(async () => latest);
    bridge.setTaskEvent.mockImplementation(async (request) => {
      latest = {
        ...latest,
        revision: latest.revision + 1,
        entries: latest.entries.map((entry) =>
          entry.id === request.entryId
            ? { ...entry, eventId: request.eventId ?? undefined }
            : entry,
        ),
      };
      return latest;
    });
    await renderApp(bridge);

    const taskRow = screen.getByTestId("entry-task-open");
    fireEvent.click(within(taskRow).getByRole("button", { name: "归属事件" }));
    const palette = await screen.findByTestId("inline-palette-task-open");
    expect(within(palette).getByText("归属事件：「写周报」")).toBeTruthy();
    expect(
      within(palette).getByText(
        "选择一个事件，把这条任务归到它下面；也可以选择「不归属事件」。",
      ),
    ).toBeTruthy();
    expect(
      within(palette).getByRole("button", { name: "✓ 不归属事件" }),
    ).toBeTruthy();
    fireEvent.click(
      within(palette).getByRole("button", { name: "○ 产品评审 · 12月23日" }),
    );
    await waitFor(() =>
      expect(bridge.setTaskEvent).toHaveBeenCalledWith({
        expectedRevision: 7,
        entryId: "task-open",
        eventId: "event-1",
      }),
    );
    expect(
      (await screen.findByRole("status")).textContent,
    ).toContain("已归属事件「产品评审」");
    await waitFor(() =>
      expect(screen.queryByTestId("inline-palette-task-open")).toBeNull(),
    );
    expect(
      within(screen.getByTestId("entry-task-open")).getByText(/归属事件：○ 产品评审/),
    ).toBeTruthy();

    // Reopening shows the current event and selecting the same one is a no-op.
    fireEvent.click(
      within(screen.getByTestId("entry-task-open")).getByRole("button", {
        name: "归属事件",
      }),
    );
    const currentPalette = await screen.findByTestId("inline-palette-task-open");
    expect(
      within(currentPalette).getByText(
        "当前归属：○ 产品评审 · 12月23日。选择其他事件可改归属，或选择「不归属事件」取消归属。",
      ),
    ).toBeTruthy();
    fireEvent.click(
      within(currentPalette).getByRole("button", {
        name: "✓ ○ 产品评审 · 12月23日",
      }),
    );
    expect(await screen.findByText("该任务已归属此事件")).toBeTruthy();
    expect(bridge.setTaskEvent).toHaveBeenCalledTimes(1);

    // Cancelling ownership clears only the task link and closes the palette.
    fireEvent.click(
      within(screen.getByTestId("entry-task-open")).getByRole("button", {
        name: "归属事件",
      }),
    );
    const unassignPalette = await screen.findByTestId("inline-palette-task-open");
    fireEvent.click(within(unassignPalette).getByRole("button", { name: "不归属事件" }));
    await waitFor(() =>
      expect(bridge.setTaskEvent).toHaveBeenLastCalledWith({
        expectedRevision: 8,
        entryId: "task-open",
        eventId: null,
      }),
    );
    expect(
      (await screen.findByRole("status")).textContent,
    ).toContain("已取消事件归属");
    await waitFor(() =>
      expect(screen.queryByTestId("inline-palette-task-open")).toBeNull(),
    );
  });
});

describe("stage 2.4 review fixes: reflection baselines, conflicts and draft retention", () => {
  const dec = (review: string, nextFocus: string) => ({
    month: { year: 2026, month: 12 },
    review,
    nextFocus,
    updatedAt: "2026-12-23T02:00:00.000Z",
  });
  const jan = (review: string, nextFocus: string) => ({
    month: { year: 2027, month: 1 },
    review,
    nextFocus,
    updatedAt: "2026-12-23T02:00:00.000Z",
  });

  it("starts monthly drafts from both saved fields, preserves untouched fields, supports explicit clearing, cross-month edits and restart", async () => {
    let latest: JournalSnapshot = {
      ...baseSnapshot,
      monthlyReflections: [
        dec("十二月回顾", "十二月重点"),
        jan("一月回顾", "一月重点"),
      ],
    };
    const bridge = makeBridge(latest);
    bridge.loadSnapshot.mockImplementation(async () => latest);
    bridge.saveMonthlyReflection.mockImplementation(async (request) => {
      const existing = latest.monthlyReflections.find(
        (reflection) =>
          reflection.month.year === request.month.year &&
          reflection.month.month === request.month.month,
      );
      const nextReflection = {
        month: request.month,
        review: request.review,
        nextFocus: request.nextFocus,
        updatedAt: "2026-12-23T03:00:00.000Z",
        ...(existing?.legacyDetail ? { legacyDetail: existing.legacyDetail } : {}),
      };
      latest = {
        ...latest,
        revision: latest.revision + 1,
        monthlyReflections: existing
          ? latest.monthlyReflections.map((reflection) =>
              reflection.month.year === request.month.year &&
              reflection.month.month === request.month.month
                ? nextReflection
                : reflection,
            )
          : [...latest.monthlyReflections, nextReflection],
      };
      return { snapshot: latest, outcome: "saved" };
    });
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");

    const review = screen.getByLabelText("本月回顾") as HTMLTextAreaElement;
    const focus = screen.getByLabelText("下月重点") as HTMLTextAreaElement;
    expect(review.value).toBe("十二月回顾");
    expect(focus.value).toBe("十二月重点");

    // Edit only review: the untouched next-focus field must be submitted too.
    fireEvent.change(review, { target: { value: "十二月新回顾" } });
    fireEvent.click(screen.getByRole("button", { name: "保存月度反思" }));
    await waitFor(() =>
      expect(bridge.saveMonthlyReflection).toHaveBeenLastCalledWith({
        expectedRevision: 7,
        baseRevision: 7,
        month: { year: 2026, month: 12 },
        review: "十二月新回顾",
        nextFocus: "十二月重点",
        originalReview: "十二月回顾",
        originalNextFocus: "十二月重点",
      }),
    );
    expect(await screen.findByText("已保存")).toBeTruthy();
    expect(review.value).toBe("十二月新回顾");
    expect(focus.value).toBe("十二月重点");

    // Cross-month: January starts from January's own saved fields.
    fireEvent.click(screen.getByRole("button", { name: "下个月 ›" }));
    await screen.findByText("2027年1月 · 月日志");
    let janReview = screen.getByLabelText("本月回顾") as HTMLTextAreaElement;
    let janFocus = screen.getByLabelText("下月重点") as HTMLTextAreaElement;
    expect(janReview.value).toBe("一月回顾");
    expect(janFocus.value).toBe("一月重点");
    fireEvent.change(janFocus, { target: { value: "一月新重点" } });
    fireEvent.click(screen.getByRole("button", { name: "保存月度反思" }));
    await waitFor(() =>
      expect(bridge.saveMonthlyReflection).toHaveBeenLastCalledWith({
        expectedRevision: 8,
        baseRevision: 8,
        month: { year: 2027, month: 1 },
        review: "一月回顾",
        nextFocus: "一月新重点",
        originalReview: "一月回顾",
        originalNextFocus: "一月重点",
      }),
    );
    expect(await screen.findByText("已保存")).toBeTruthy();

    // Back to December: clearing only next-focus keeps review untouched.
    fireEvent.click(screen.getByRole("button", { name: "‹ 上个月" }));
    await screen.findByText("2026年12月 · 月日志");
    const decReview = screen.getByLabelText("本月回顾") as HTMLTextAreaElement;
    const decFocus = screen.getByLabelText("下月重点") as HTMLTextAreaElement;
    expect(decReview.value).toBe("十二月新回顾");
    expect(decFocus.value).toBe("十二月重点");
    fireEvent.change(decFocus, { target: { value: "" } });
    fireEvent.click(screen.getByRole("button", { name: "保存月度反思" }));
    await waitFor(() =>
      expect(bridge.saveMonthlyReflection).toHaveBeenLastCalledWith({
        expectedRevision: 9,
        baseRevision: 9,
        month: { year: 2026, month: 12 },
        review: "十二月新回顾",
        nextFocus: "",
        originalReview: "十二月新回顾",
        originalNextFocus: "十二月重点",
      }),
    );
    expect(await screen.findByText("已保存")).toBeTruthy();
    expect(decReview.value).toBe("十二月新回顾");
    expect(decFocus.value).toBe("");

    // Restart: a fresh app instance reads saved fields in both months.
    cleanup();
    const restarted = makeBridge(latest);
    restarted.loadSnapshot.mockResolvedValue(latest);
    await renderApp(restarted);
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");
    expect((screen.getByLabelText("本月回顾") as HTMLTextAreaElement).value).toBe(
      "十二月新回顾",
    );
    expect((screen.getByLabelText("下月重点") as HTMLTextAreaElement).value).toBe(
      "",
    );
    fireEvent.click(screen.getByRole("button", { name: "下个月 ›" }));
    await screen.findByText("2027年1月 · 月日志");
    expect((screen.getByLabelText("本月回顾") as HTMLTextAreaElement).value).toBe(
      "一月回顾",
    );
    expect((screen.getByLabelText("下月重点") as HTMLTextAreaElement).value).toBe(
      "一月新重点",
    );
  });

  it("shows monthly field conflicts, keeps the draft, reloads the latest baseline and retries", async () => {
    let latest: JournalSnapshot = {
      ...baseSnapshot,
      monthlyReflections: [dec("原回顾", "原重点")],
    };
    const bridge = makeBridge(latest);
    bridge.loadSnapshot.mockImplementation(async () => latest);
    bridge.reloadJournal.mockImplementation(async () => latest);
    bridge.saveMonthlyReflection.mockRejectedValueOnce(
      new Error(
        "编辑冲突：月度反思的本月回顾已被其他修改，草稿已保留，请重新载入后重试",
      ),
    );
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");
    const region = screen.getByRole("region", { name: "月度反思" });
    fireEvent.change(within(region).getByLabelText("本月回顾"), {
      target: { value: "我的草稿" },
    });

    // External change to the same field while the draft is open.
    latest = {
      ...latest,
      revision: 8,
      monthlyReflections: [dec("外部回顾", "原重点")],
    };
    fireEvent.click(within(region).getByRole("button", { name: "保存月度反思" }));
    const conflictAlert = await within(region).findByRole("alert");
    expect(conflictAlert.textContent).toContain("编辑冲突");
    expect(conflictAlert.textContent).toContain("草稿已保留");
    expect(
      (within(region).getByLabelText("本月回顾") as HTMLTextAreaElement).value,
    ).toBe("我的草稿");
    expect(
      (within(region).getByLabelText("下月重点") as HTMLTextAreaElement).value,
    ).toBe("原重点");
    expect(bridge.saveMonthlyReflection).toHaveBeenLastCalledWith({
      expectedRevision: 7,
      baseRevision: 7,
      month: { year: 2026, month: 12 },
      review: "我的草稿",
      nextFocus: "原重点",
      originalReview: "原回顾",
      originalNextFocus: "原重点",
    });

    // Reload updates the baseline while keeping the user's draft.
    fireEvent.click(within(region).getByRole("button", { name: "重新载入" }));
    expect(
      await within(region).findByText(
        "已重新载入最新内容，草稿已保留，可重试保存",
      ),
    ).toBeTruthy();
    expect(
      (within(region).getByLabelText("本月回顾") as HTMLTextAreaElement).value,
    ).toBe("我的草稿");
    expect(within(region).queryByRole("alert")).toBeNull();

    bridge.saveMonthlyReflection.mockImplementationOnce(async (request) => {
      latest = {
        ...latest,
        revision: latest.revision + 1,
        monthlyReflections: [
          dec(request.review, request.nextFocus),
        ],
      };
      return { snapshot: latest, outcome: "saved" };
    });
    fireEvent.click(
      within(region).getByRole("button", { name: "保存月度反思" }),
    );
    await waitFor(() =>
      expect(bridge.saveMonthlyReflection).toHaveBeenLastCalledWith({
        expectedRevision: 8,
        baseRevision: 8,
        month: { year: 2026, month: 12 },
        review: "我的草稿",
        nextFocus: "原重点",
        originalReview: "外部回顾",
        originalNextFocus: "原重点",
      }),
    );
    expect(await within(region).findByText("已保存")).toBeTruthy();
    expect(
      (within(region).getByLabelText("本月回顾") as HTMLTextAreaElement).value,
    ).toBe("我的草稿");
  });

  it("shows daily conflicts, keeps the draft, reloads and retries", async () => {
    let latest: JournalSnapshot = {
      ...baseSnapshot,
      dailyReflections: [
        {
          date: "2026-12-23",
          text: "原日反思",
          updatedAt: "2026-12-23T02:00:00.000Z",
        },
      ],
    };
    const bridge = makeBridge(latest);
    bridge.loadSnapshot.mockImplementation(async () => latest);
    bridge.reloadJournal.mockImplementation(async () => latest);
    bridge.saveDailyReflection.mockRejectedValueOnce(
      new Error("编辑冲突：日反思内容已被其他修改，草稿已保留，请重新载入后重试"),
    );
    await renderApp(bridge);
    const region = screen.getByRole("region", { name: "日反思" });
    const textarea = within(region).getByLabelText(
      "日反思正文",
    ) as HTMLTextAreaElement;
    expect(textarea.value).toBe("原日反思");
    fireEvent.change(textarea, { target: { value: "我的日反思草稿" } });
    latest = {
      ...latest,
      revision: 8,
      dailyReflections: [
        {
          date: "2026-12-23",
          text: "外部日反思",
          updatedAt: "2026-12-23T03:00:00.000Z",
        },
      ],
    };
    fireEvent.click(within(region).getByRole("button", { name: "保存反思" }));
    const alert = await within(region).findByRole("alert");
    expect(alert.textContent).toContain("编辑冲突");
    expect(textarea.value).toBe("我的日反思草稿");
    fireEvent.click(within(region).getByRole("button", { name: "重新载入" }));
    expect(
      await within(region).findByText(
        "已重新载入最新内容，草稿已保留，可重试保存",
      ),
    ).toBeTruthy();
    bridge.saveDailyReflection.mockImplementationOnce(async (request) => {
      latest = {
        ...latest,
        revision: latest.revision + 1,
        dailyReflections: [
          {
            date: request.date,
            text: request.text,
            updatedAt: "2026-12-23T04:00:00.000Z",
          },
        ],
      };
      return { snapshot: latest, outcome: "saved" };
    });
    fireEvent.click(within(region).getByRole("button", { name: "保存反思" }));
    await waitFor(() =>
      expect(bridge.saveDailyReflection).toHaveBeenLastCalledWith({
        expectedRevision: 8,
        baseRevision: 8,
        date: "2026-12-23",
        text: "我的日反思草稿",
        originalText: "外部日反思",
      }),
    );
    expect(await within(region).findByText("已保存")).toBeTruthy();
    expect(textarea.value).toBe("我的日反思草稿");
  });

  it("keeps edits made while reflection saves are in flight and clears only the submitted draft", async () => {
    let latest: JournalSnapshot = {
      ...baseSnapshot,
      monthlyReflections: [dec("原回顾", "原重点")],
    };
    const bridge = makeBridge(latest);
    bridge.loadSnapshot.mockImplementation(async () => latest);

    let resolveDaily!: (view: ReflectionSaveView) => void;
    bridge.saveDailyReflection.mockImplementationOnce(
      () =>
        new Promise<ReflectionSaveView>((resolve) => {
          resolveDaily = resolve;
        }),
    );
    let resolveMonthly!: (view: ReflectionSaveView) => void;
    bridge.saveMonthlyReflection.mockImplementationOnce(
      () =>
        new Promise<ReflectionSaveView>((resolve) => {
          resolveMonthly = resolve;
        }),
    );
    await renderApp(bridge);
    const daily = screen.getByLabelText("日反思正文") as HTMLTextAreaElement;
    fireEvent.change(daily, { target: { value: "日反思第一次提交" } });
    fireEvent.click(screen.getByRole("button", { name: "保存反思" }));
    await waitFor(() => expect(bridge.saveDailyReflection).toHaveBeenCalledTimes(1));
    fireEvent.change(daily, { target: { value: "请求期间追加的日反思" } });
    latest = {
      ...latest,
      revision: 8,
      dailyReflections: [
        {
          date: "2026-12-23",
          text: "日反思第一次提交",
          updatedAt: "2026-12-23T05:00:00.000Z",
        },
      ],
    };
    await act(async () => {
      resolveDaily({ snapshot: latest, outcome: "saved" });
    });
    expect(await screen.findByText("已保存")).toBeTruthy();
    expect(daily.value).toBe("请求期间追加的日反思");

    // The retained draft was rebased on the saved snapshot, so the next save
    // submits the newer text without a false conflict.
    let resolveSecondDaily!: (view: ReflectionSaveView) => void;
    bridge.saveDailyReflection.mockImplementationOnce(
      () =>
        new Promise<ReflectionSaveView>((resolve) => {
          resolveSecondDaily = resolve;
        }),
    );
    fireEvent.click(screen.getByRole("button", { name: "保存反思" }));
    await waitFor(() =>
      expect(bridge.saveDailyReflection).toHaveBeenLastCalledWith({
        expectedRevision: 8,
        baseRevision: 8,
        date: "2026-12-23",
        text: "请求期间追加的日反思",
        originalText: "日反思第一次提交",
      }),
    );
    latest = {
      ...latest,
      revision: 9,
      dailyReflections: [
        {
          date: "2026-12-23",
          text: "请求期间追加的日反思",
          updatedAt: "2026-12-23T06:00:00.000Z",
        },
      ],
    };
    await act(async () => {
      resolveSecondDaily({ snapshot: latest, outcome: "saved" });
    });
    await waitFor(() => expect(daily.value).toBe("请求期间追加的日反思"));

    // Monthly: edit another field while the save request is in flight.
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");
    const monthRegion = screen.getByRole("region", { name: "月度反思" });
    const review = within(monthRegion).getByLabelText(
      "本月回顾",
    ) as HTMLTextAreaElement;
    const focus = within(monthRegion).getByLabelText(
      "下月重点",
    ) as HTMLTextAreaElement;
    fireEvent.change(review, { target: { value: "月回顾提交" } });
    fireEvent.click(
      within(monthRegion).getByRole("button", { name: "保存月度反思" }),
    );
    await waitFor(() =>
      expect(bridge.saveMonthlyReflection).toHaveBeenCalledTimes(1),
    );
    fireEvent.change(focus, { target: { value: "请求期间追加的重点" } });
    latest = {
      ...latest,
      revision: 10,
      monthlyReflections: [dec("月回顾提交", "原重点")],
    };
    await act(async () => {
      resolveMonthly({ snapshot: latest, outcome: "saved" });
    });
    expect(await within(monthRegion).findByText("已保存")).toBeTruthy();
    expect(review.value).toBe("月回顾提交");
    expect(focus.value).toBe("请求期间追加的重点");

    bridge.saveMonthlyReflection.mockImplementationOnce(async (request) => {
      latest = {
        ...latest,
        revision: latest.revision + 1,
        monthlyReflections: [dec(request.review, request.nextFocus)],
      };
      return { snapshot: latest, outcome: "saved" };
    });
    fireEvent.click(
      within(monthRegion).getByRole("button", { name: "保存月度反思" }),
    );
    await waitFor(() =>
      expect(bridge.saveMonthlyReflection).toHaveBeenLastCalledWith({
        expectedRevision: 10,
        baseRevision: 10,
        month: { year: 2026, month: 12 },
        review: "月回顾提交",
        nextFocus: "请求期间追加的重点",
        originalReview: "月回顾提交",
        originalNextFocus: "原重点",
      }),
    );
  });

  it("keeps daily and monthly drafts when write protection activates or pages change", async () => {
    let latest: JournalSnapshot = { ...baseSnapshot };
    const bridge = makeBridge(latest);
    bridge.loadSnapshot.mockImplementation(async () => latest);
    await renderApp(bridge);
    const daily = screen.getByLabelText("日反思正文") as HTMLTextAreaElement;
    fireEvent.change(daily, { target: { value: "写保护前日反思" } });
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");
    const review = screen.getByLabelText("本月回顾") as HTMLTextAreaElement;
    const focus = screen.getByLabelText("下月重点") as HTMLTextAreaElement;
    fireEvent.change(review, { target: { value: "写保护前月回顾" } });
    fireEvent.change(focus, { target: { value: "写保护前月重点" } });

    latest = {
      ...latest,
      revision: latest.revision + 1,
      writable: false,
      readOnly: true,
      writeProtection: {
        kind: "legacyMigrationFailed",
        title: "旧版数据迁移失败",
        message: "请先处理迁移",
        canRetryMigration: false,
      },
    };
    await act(async () => {
      window.dispatchEvent(new Event("focus"));
    });
    await waitFor(() => expect(review.disabled).toBe(true));
    expect(review.value).toBe("写保护前月回顾");
    expect(focus.value).toBe("写保护前月重点");

    fireEvent.click(screen.getByRole("button", { name: "日记" }));
    const protectedDaily = screen.getByLabelText(
      "日反思正文",
    ) as HTMLTextAreaElement;
    expect(protectedDaily.disabled).toBe(true);
    expect(protectedDaily.value).toBe("写保护前日反思");
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    await screen.findByText("2026年12月 · 月日志");
    expect(
      (screen.getByLabelText("本月回顾") as HTMLTextAreaElement).value,
    ).toBe("写保护前月回顾");
    expect((screen.getByLabelText("下月重点") as HTMLTextAreaElement).value).toBe(
      "写保护前月重点",
    );
  });

  it("retains in-flight reflection draft updates for unchanged outcomes via the reducer", () => {
    let state = createInitialUiState();
    state = journalUiReducer(state, {
      type: "setDailyReflectionDraft",
      date: "2026-12-23",
      text: "已提交",
      savedText: "",
      baseRevision: 1,
    });
    state = journalUiReducer(state, {
      type: "setDailyReflectionDraft",
      date: "2026-12-23",
      text: "期间新增",
      savedText: "",
      baseRevision: 1,
    });
    state = journalUiReducer(state, {
      type: "clearDailyReflectionDraft",
      date: "2026-12-23",
      submittedText: "已提交",
      savedText: "已提交",
      baseRevision: 3,
    });
    expect(state.dailyReflectionDrafts["2026-12-23"]).toMatchObject({
      text: "期间新增",
      originalText: "已提交",
      baseRevision: 3,
      conflict: null,
    });

    const month = { year: 2026, month: 12 };
    state = journalUiReducer(state, {
      type: "setMonthlyReflectionDraft",
      month,
      patch: { review: "已提交回顾" },
      savedReview: "原回顾",
      savedNextFocus: "原重点",
      baseRevision: 3,
    });
    expect(state.monthlyReflectionDrafts["2026-12"]).toMatchObject({
      review: "已提交回顾",
      nextFocus: "原重点",
      originalReview: "原回顾",
      originalNextFocus: "原重点",
    });
    state = journalUiReducer(state, {
      type: "setMonthlyReflectionDraft",
      month,
      patch: { nextFocus: "期间新增重点" },
      savedReview: "原回顾",
      savedNextFocus: "原重点",
      baseRevision: 3,
    });
    state = journalUiReducer(state, {
      type: "clearMonthlyReflectionDraft",
      month,
      submitted: { review: "已提交回顾", nextFocus: "原重点" },
      savedReview: "已提交回顾",
      savedNextFocus: "原重点",
      baseRevision: 4,
    });
    expect(state.monthlyReflectionDrafts["2026-12"]).toMatchObject({
      review: "已提交回顾",
      nextFocus: "期间新增重点",
      originalReview: "已提交回顾",
      originalNextFocus: "原重点",
      baseRevision: 4,
      conflict: null,
    });

    // Matching submissions clear the draft entirely.
    state = journalUiReducer(state, {
      type: "clearDailyReflectionDraft",
      date: "2026-12-23",
      submittedText: "期间新增",
      savedText: "期间新增",
      baseRevision: 5,
    });
    expect(state.dailyReflectionDrafts["2026-12-23"]).toBeUndefined();
    state = journalUiReducer(state, {
      type: "clearMonthlyReflectionDraft",
      month,
      submitted: { review: "已提交回顾", nextFocus: "期间新增重点" },
      savedReview: "已提交回顾",
      savedNextFocus: "期间新增重点",
      baseRevision: 5,
    });
    expect(state.monthlyReflectionDrafts["2026-12"]).toBeUndefined();
  });
});


describe("stage 2.5 desktop interaction: appearance, pin, tray commands and shortcuts", () => {
  const desktopView = (
    patch: Partial<DesktopSettingsView> = {},
  ): DesktopSettingsView => ({
    frame: null,
    pinned: false,
    fontScale: 1,
    appearance: "paper",
    trayAvailable: true,
    revision: 0,
    settingsError: null,
    ...patch,
  });

  const deferred = <T,>() => {
    let resolve!: (value: T) => void;
    let reject!: (reason?: unknown) => void;
    const promise = new Promise<T>((res, rej) => {
      resolve = res;
      reject = rej;
    });
    return { promise, resolve, reject };
  };

  it("restores persisted font scale, appearance mode and pin state on startup", async () => {
    const bridge = makeBridge();
    bridge.getDesktopSettings.mockResolvedValue(
      desktopView({ pinned: true, fontScale: 1.5, appearance: "dark" }),
    );
    await renderApp(bridge);

    await waitFor(() => {
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.5");
      expect(document.documentElement.dataset.appearance).toBe("dark");
    });
    expect(
      document.querySelector(".app-shell")?.getAttribute("data-font-scale"),
    ).toBe("150");
    const pinButton = screen.getByRole("button", { name: "取消置顶" });
    expect(pinButton.getAttribute("aria-pressed")).toBe("true");
    expect(pinButton.getAttribute("title")).toBe("已置顶 · 点击取消始终置顶");
  });

  it("previews and persists 75%-200% font steps live from the appearance dialog and resets", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    const dialog = screen.getByRole("dialog", { name: "外观设置" });
    const slider = within(dialog).getByRole("slider", { name: "字体大小" });
    expect(slider.getAttribute("min")).toBe("75");
    expect(slider.getAttribute("max")).toBe("200");
    expect(slider.getAttribute("step")).toBe("5");
    expect(within(dialog).getByText("当前字体大小：")).toBeTruthy();
    expect(within(dialog).getByText("100%")).toBeTruthy();

    fireEvent.change(slider, { target: { value: "150" } });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.5");
    expect(
      document.querySelector(".app-shell")?.getAttribute("data-font-scale"),
    ).toBe("150");
    expect(within(dialog).getByText("150%")).toBeTruthy();
    expect(bridge.updateAppearance).toHaveBeenLastCalledWith({
      fontScale: 1.5,
      appearance: null,
    });
    expect(within(dialog).getByText(/预览：/)).toBeTruthy();

    fireEvent.change(slider, { target: { value: "75" } });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("0.75");
    fireEvent.change(slider, { target: { value: "200" } });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("2");
    expect(bridge.updateAppearance).toHaveBeenLastCalledWith({
      fontScale: 2,
      appearance: null,
    });

    fireEvent.click(within(dialog).getByRole("button", { name: "恢复默认字体（100%）" }));
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1");
    expect(bridge.updateAppearance).toHaveBeenLastCalledWith({
      fontScale: 1,
      appearance: null,
    });

    chooseAppearanceMode(dialog, "跟随系统");
    expect(document.documentElement.dataset.appearance).toBe("system");
    expect(bridge.updateAppearance).toHaveBeenLastCalledWith({
      fontScale: null,
      appearance: "system",
    });
    chooseAppearanceMode(dialog, "深色");
    expect(document.documentElement.dataset.appearance).toBe("dark");
  });

  it("closes only the appearance dropdown on the first Escape and the dialog on the second", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    const dialog = screen.getByRole("dialog", { name: "外观设置" });
    const modeTrigger = within(dialog).getByRole("combobox", {
      name: "外观模式",
    });
    expect(document.documentElement.dataset.appearance).toBe("paper");

    fireEvent.click(modeTrigger);
    expect(modeTrigger.getAttribute("aria-expanded")).toBe("true");
    expect(screen.getByRole("listbox", { name: "外观模式" })).toBeTruthy();

    fireEvent.keyDown(modeTrigger, { key: "Escape" });
    expect(screen.queryByRole("listbox", { name: "外观模式" })).toBeNull();
    expect(modeTrigger.getAttribute("aria-expanded")).toBe("false");
    expect(document.activeElement).toBe(modeTrigger);
    expect(screen.getByRole("dialog", { name: "外观设置" })).toBeTruthy();
    expect(document.documentElement.dataset.appearance).toBe("paper");
    expect(bridge.updateAppearance).not.toHaveBeenCalled();

    fireEvent.keyDown(modeTrigger, { key: "Escape" });
    expect(screen.queryByRole("dialog", { name: "外观设置" })).toBeNull();
  });

  it("supports Cmd/Ctrl font shortcuts, rapid focus shortcut and IME composition guard", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);

    fireEvent.keyDown(window, { key: "=", metaKey: true });
    await waitFor(() =>
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.05"),
    );
    expect(bridge.updateAppearance).toHaveBeenLastCalledWith({
      fontScale: 1.05,
      appearance: null,
    });
    fireEvent.keyDown(window, { key: "+", metaKey: true, shiftKey: true });
    await waitFor(() =>
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.1"),
    );
    fireEvent.keyDown(window, { key: "-", ctrlKey: true });
    await waitFor(() =>
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.05"),
    );
    fireEvent.keyDown(window, { key: "0", metaKey: true });
    await waitFor(() =>
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1"),
    );

    // IME composition events never trigger desktop shortcuts.
    fireEvent.keyDown(window, { key: ",", metaKey: true, isComposing: true });
    fireEvent.keyDown(window, { key: ",", metaKey: true, keyCode: 229 });
    fireEvent.keyDown(window, { key: "=", metaKey: true, keyCode: 229 });
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1");
    expect(bridge.hideMainWindow).not.toHaveBeenCalled();
    expect(bridge.quitApp).not.toHaveBeenCalled();

    fireEvent.keyDown(window, { key: ",", metaKey: true });
    expect(screen.getByRole("dialog", { name: "外观设置" })).toBeTruthy();
    fireEvent.keyDown(window, { key: "Escape" });
    expect(screen.queryByRole("dialog")).toBeNull();

    fireEvent.click(screen.getByRole("button", { name: "后一天 ›" }));
    await waitFor(() =>
      expect(screen.getByText("2026年12月24日 · 星期四")).toBeTruthy(),
    );
    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    expect(screen.getByRole("heading", { name: "月日志", level: 2 })).toBeTruthy();

    fireEvent.keyDown(window, { key: "n", metaKey: true });
    const rapidInput = await screen.findByRole("textbox", { name: "快速记录内容" });
    expect(screen.getByRole("heading", { name: "日记", level: 2 })).toBeTruthy();
    expect(screen.getByText("2026年12月23日 · 星期三")).toBeTruthy();
    await waitFor(() => expect(document.activeElement).toBe(rapidInput));

    // Cmd/Ctrl+W is close-to-background, not quit.
    fireEvent.keyDown(window, { key: "w", metaKey: true });
    expect(bridge.hideMainWindow).toHaveBeenCalledTimes(1);
    expect(bridge.quitApp).not.toHaveBeenCalled();
    fireEvent.keyDown(window, { key: "q", ctrlKey: true });
    expect(bridge.quitApp).toHaveBeenCalledTimes(1);
  });

  it("keeps pin state consistent across the main button, bridge and native settings events", async () => {
    const bridge = makeBridge();
    const handlers: DesktopEventHandlers = {};
    bridge.subscribeDesktopEvents.mockImplementation((next) => {
      Object.assign(handlers, next);
      return () => {};
    });
    await renderApp(bridge);
    await waitFor(() => expect(bridge.subscribeDesktopEvents).toHaveBeenCalled());

    const pinButton = screen.getByRole("button", { name: "始终置顶" });
    expect(pinButton.getAttribute("aria-pressed")).toBe("false");
    fireEvent.click(pinButton);
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "取消置顶" }).getAttribute("aria-pressed")).toBe(
        "true",
      ),
    );
    expect(bridge.setAlwaysOnTop).toHaveBeenLastCalledWith({ pinned: true });

    // A change made from the tray/menu arrives as settings-changed.
    act(() => {
      handlers.onSettingsChanged?.(
        desktopView({ pinned: false, fontScale: 1.25, revision: 2 }),
      );
    });
    expect(screen.getByRole("button", { name: "始终置顶" }).getAttribute("aria-pressed")).toBe(
      "false",
    );
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.25");

    bridge.setAlwaysOnTop.mockRejectedValueOnce("无法切换始终置顶：unsupported");
    fireEvent.click(screen.getByRole("button", { name: "始终置顶" }));
    await waitFor(() =>
      expect(screen.getByText("无法切换始终置顶：unsupported")).toBeTruthy(),
    );
    expect(screen.getByRole("button", { name: "始终置顶" }).getAttribute("aria-pressed")).toBe(
      "false",
    );
  });

  it("routes tray/menu commands to dialog, tabs and rapid log focus", async () => {
    const bridge = makeBridge();
    const handlers: DesktopEventHandlers = {};
    bridge.subscribeDesktopEvents.mockImplementation((next) => {
      Object.assign(handlers, next);
      return () => {};
    });
    await renderApp(bridge);
    await waitFor(() => expect(bridge.subscribeDesktopEvents).toHaveBeenCalled());

    act(() => handlers.onCommand?.("open-appearance-settings"));
    const opened = screen.getByRole("dialog", { name: "外观设置" });
    expect(opened).toBeTruthy();
    fireEvent.click(within(opened).getByRole("button", { name: "完成" }));
    expect(screen.queryByRole("dialog")).toBeNull();

    act(() => handlers.onCommand?.("switch-collections"));
    expect(screen.getByRole("heading", { name: "合集", level: 2 })).toBeTruthy();
    act(() => handlers.onCommand?.("switch-index"));
    expect(await screen.findByRole("heading", { name: "索引", level: 2 })).toBeTruthy();
    act(() => handlers.onCommand?.("switch-journal"));
    expect(screen.getByRole("heading", { name: "日记", level: 2 })).toBeTruthy();

    act(() => handlers.onCommand?.("focus-rapid-log"));
    const input = screen.getByRole("textbox", { name: "快速记录内容" });
    await waitFor(() => expect(document.activeElement).toBe(input));

    const cleanup = bridge.subscribeDesktopEvents.mock.results[0]?.value as (() => void) | undefined;
    expect(typeof cleanup).toBe("function");
  });

  it("offers reset window size/position, close-to-background and quit from the dialog", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    const dialog = screen.getByRole("dialog", { name: "外观设置" });
    fireEvent.click(within(dialog).getByRole("button", { name: "恢复默认窗口大小" }));
    await waitFor(() => expect(bridge.resetWindowSize).toHaveBeenCalledTimes(1));
    fireEvent.click(within(dialog).getByRole("button", { name: "恢复默认位置" }));
    await waitFor(() => expect(bridge.resetWindowPosition).toHaveBeenCalledTimes(1));
    fireEvent.click(within(dialog).getByRole("button", { name: "退出 Desk Todo" }));
    await waitFor(() => expect(bridge.quitApp).toHaveBeenCalledTimes(1));
    expect(bridge.hideMainWindow).not.toHaveBeenCalled();

    fireEvent.click(within(dialog).getByRole("button", { name: "完成" }));
    fireEvent.click(screen.getByRole("button", { name: "关闭窗口" }));
    expect(bridge.hideMainWindow).toHaveBeenCalledTimes(1);
    expect(bridge.quitApp).toHaveBeenCalledTimes(1);

    // Backdrop click also closes the appearance dialog.
    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    fireEvent.mouseDown(document.querySelector(".appearance-backdrop") as Element);
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("keeps window controls and appearance usable under journal write protection", async () => {
    const protectedSnapshot: JournalSnapshot = {
      ...baseSnapshot,
      writable: false,
      writeProtection: {
        kind: "externalModification",
        title: "数据写保护中",
        message: "日志目录当前不可写，业务写入已暂停",
        canRetryMigration: false,
      },
    };
    const bridge = makeBridge(protectedSnapshot);
    await renderApp(bridge);
    expect(screen.getByRole("alert", { name: "数据写保护提示" })).toBeTruthy();
    const pinButton = screen.getByRole("button", { name: "始终置顶" });
    expect(pinButton.hasAttribute("disabled")).toBe(false);
    fireEvent.click(pinButton);
    await waitFor(() =>
      expect(bridge.setAlwaysOnTop).toHaveBeenCalledWith({ pinned: true }),
    );
    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    const dialog = screen.getByRole("dialog", { name: "外观设置" });
    const slider = within(dialog).getByRole("slider", { name: "字体大小" });
    expect(slider.hasAttribute("disabled")).toBe(false);
    fireEvent.change(slider, { target: { value: "125" } });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.25");
    expect(bridge.updateAppearance).toHaveBeenLastCalledWith({
      fontScale: 1.25,
      appearance: null,
    });
    fireEvent.click(within(dialog).getByRole("button", { name: "恢复默认窗口大小" }));
    await waitFor(() => expect(bridge.resetWindowSize).toHaveBeenCalled());
    fireEvent.keyDown(window, { key: "Escape" });
    fireEvent.click(screen.getByRole("button", { name: "关闭窗口" }));
    expect(bridge.hideMainWindow).toHaveBeenCalled();
  });

  it("keeps the newest rapid font slider value when responses arrive out of order", async () => {
    const bridge = makeBridge();
    const first = deferred<DesktopSettingsView>();
    const second = deferred<DesktopSettingsView>();
    const third = deferred<DesktopSettingsView>();
    bridge.updateAppearance
      .mockReturnValueOnce(first.promise)
      .mockReturnValueOnce(second.promise)
      .mockReturnValueOnce(third.promise);
    await renderApp(bridge);
    await waitFor(() =>
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1"),
    );
    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    const slider = screen.getByRole("slider", { name: "字体大小" });

    fireEvent.change(slider, { target: { value: "125" } });
    fireEvent.change(slider, { target: { value: "150" } });
    fireEvent.change(slider, { target: { value: "175" } });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.75");
    expect(bridge.updateAppearance).toHaveBeenCalledTimes(3);

    // The newest request settles first; the two slower, older responses must
    // not roll the live preview back.
    await act(async () => {
      third.resolve(desktopView({ revision: 3, fontScale: 1.75 }));
    });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.75");
    await act(async () => {
      second.resolve(desktopView({ revision: 2, fontScale: 1.5 }));
      first.resolve(desktopView({ revision: 1, fontScale: 1.25 }));
    });
    await waitFor(() =>
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.75"),
    );
  });

  it("does not let a slow appearance response overwrite a newer menu event", async () => {
    const bridge = makeBridge();
    const handlers: DesktopEventHandlers = {};
    const pending = deferred<DesktopSettingsView>();
    bridge.updateAppearance.mockReturnValueOnce(pending.promise);
    bridge.subscribeDesktopEvents.mockImplementation((next) => {
      Object.assign(handlers, next);
      return () => {};
    });
    await renderApp(bridge);
    await waitFor(() => expect(bridge.subscribeDesktopEvents).toHaveBeenCalled());
    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    fireEvent.change(screen.getByRole("slider", { name: "字体大小" }), {
      target: { value: "125" },
    });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.25");

    act(() => {
      handlers.onSettingsChanged?.(
        desktopView({ revision: 2, fontScale: 1.4, appearance: "dark" }),
      );
    });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.25");
    expect(document.documentElement.dataset.appearance).toBe("dark");

    // Request was processed by the store before the menu event (rev 1 < 2).
    await act(async () => {
      pending.resolve(desktopView({ revision: 1, fontScale: 1.25, appearance: "paper" }));
    });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.4");
    expect(document.documentElement.dataset.appearance).toBe("dark");
  });

  it("ignores stale settings snapshots by revision regardless of arrival order", async () => {
    const bridge = makeBridge();
    const handlers: DesktopEventHandlers = {};
    bridge.subscribeDesktopEvents.mockImplementation((next) => {
      Object.assign(handlers, next);
      return () => {};
    });
    await renderApp(bridge);
    await waitFor(() => expect(bridge.subscribeDesktopEvents).toHaveBeenCalled());

    act(() => {
      handlers.onSettingsChanged?.(
        desktopView({
          revision: 5,
          fontScale: 1.3,
          appearance: "dark",
          pinned: true,
          trayAvailable: false,
        }),
      );
    });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.3");
    expect(document.documentElement.dataset.appearance).toBe("dark");
    expect(
      screen.getByRole("button", { name: "取消置顶" }).getAttribute("aria-pressed"),
    ).toBe("true");

    act(() => {
      handlers.onSettingsChanged?.(
        desktopView({
          revision: 4,
          fontScale: 1.1,
          appearance: "paper",
          pinned: false,
          trayAvailable: true,
        }),
      );
    });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.3");
    expect(document.documentElement.dataset.appearance).toBe("dark");
    expect(
      screen.getByRole("button", { name: "取消置顶" }).getAttribute("aria-pressed"),
    ).toBe("true");
  });

  it("serializes consecutive pin toggles and rolls back only a failed latest toggle", async () => {
    const bridge = makeBridge();
    const first = deferred<DesktopSettingsView>();
    const second = deferred<DesktopSettingsView>();
    const third = deferred<DesktopSettingsView>();
    bridge.setAlwaysOnTop
      .mockReturnValueOnce(first.promise)
      .mockReturnValueOnce(second.promise)
      .mockReturnValueOnce(third.promise);
    await renderApp(bridge);
    await waitFor(() => expect(bridge.getDesktopSettings).toHaveBeenCalled());

    fireEvent.click(screen.getByRole("button", { name: "始终置顶" }));
    expect(
      screen.getByRole("button", { name: "取消置顶" }).getAttribute("aria-pressed"),
    ).toBe("true");
    fireEvent.click(screen.getByRole("button", { name: "取消置顶" }));
    expect(
      screen.getByRole("button", { name: "始终置顶" }).getAttribute("aria-pressed"),
    ).toBe("false");
    fireEvent.click(screen.getByRole("button", { name: "始终置顶" }));
    expect(
      screen.getByRole("button", { name: "取消置顶" }).getAttribute("aria-pressed"),
    ).toBe("true");
    expect(bridge.setAlwaysOnTop.mock.calls).toEqual([
      [{ pinned: true }],
      [{ pinned: false }],
      [{ pinned: true }],
    ]);

    await act(async () => {
      third.resolve(desktopView({ revision: 3, pinned: true }));
    });
    await act(async () => {
      second.resolve(desktopView({ revision: 2, pinned: false }));
      first.resolve(desktopView({ revision: 1, pinned: true }));
    });
    expect(
      screen.getByRole("button", { name: "取消置顶" }).getAttribute("aria-pressed"),
    ).toBe("true");

    const failing = deferred<DesktopSettingsView>();
    bridge.setAlwaysOnTop.mockReturnValueOnce(failing.promise);
    fireEvent.click(screen.getByRole("button", { name: "取消置顶" }));
    expect(
      screen.getByRole("button", { name: "始终置顶" }).getAttribute("aria-pressed"),
    ).toBe("false");
    await act(async () => {
      failing.reject(new Error("无法切换始终置顶：unsupported"));
    });
    await waitFor(() =>
      expect(screen.getByText("无法切换始终置顶：unsupported")).toBeTruthy(),
    );
    expect(
      screen.getByRole("button", { name: "取消置顶" }).getAttribute("aria-pressed"),
    ).toBe("true");
  });

  it("ignores a superseded pin failure while a newer toggle is still pending", async () => {
    const bridge = makeBridge();
    const first = deferred<DesktopSettingsView>();
    const second = deferred<DesktopSettingsView>();
    bridge.setAlwaysOnTop
      .mockReturnValueOnce(first.promise)
      .mockReturnValueOnce(second.promise);
    await renderApp(bridge);

    fireEvent.click(screen.getByRole("button", { name: "始终置顶" }));
    fireEvent.click(screen.getByRole("button", { name: "取消置顶" }));
    await act(async () => {
      first.reject(new Error("stale pin failure"));
    });
    expect(screen.queryByText("stale pin failure")).toBeNull();
    expect(
      screen.getByRole("button", { name: "始终置顶" }).getAttribute("aria-pressed"),
    ).toBe("false");
    await act(async () => {
      second.resolve(desktopView({ revision: 2, pinned: false }));
    });
    expect(
      screen.getByRole("button", { name: "始终置顶" }).getAttribute("aria-pressed"),
    ).toBe("false");
  });

  it("surfaces persistence failures, keeps in-memory settings and retries without touching journal", async () => {
    const bridge = makeBridge();
    bridge.getDesktopSettings.mockResolvedValueOnce(
      desktopView({
        revision: 1,
        fontScale: 1.5,
        appearance: "dark",
        settingsError: "无法写入设置：Permission denied",
      }),
    );
    await renderApp(bridge);

    const banner = await screen.findByRole("alert", { name: "设置尚未持久化提示" });
    expect(banner.textContent).toContain("无法写入设置：Permission denied");
    expect(banner.textContent).toContain("journal.json");
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.5");
    expect(document.documentElement.dataset.appearance).toBe("dark");

    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    const dialog = screen.getByRole("dialog", { name: "外观设置" });
    expect(screen.queryByRole("alert", { name: "设置尚未持久化提示" })).toBeTruthy();
    const dialogAlert = within(dialog).getByRole("alert", {
      name: "设置尚未持久化提示",
    });
    expect(dialogAlert.textContent).toContain("无法写入设置：Permission denied");

    bridge.retrySettingsSave.mockResolvedValueOnce(
      desktopView({ revision: 2, fontScale: 1.5, appearance: "dark", settingsError: null }),
    );
    fireEvent.click(within(dialog).getByRole("button", { name: "重试保存设置" }));
    await waitFor(() =>
      expect(
        within(dialog).queryByRole("alert", { name: "设置尚未持久化提示" }),
      ).toBeNull(),
    );
    expect(bridge.retrySettingsSave).toHaveBeenCalledTimes(1);
    fireEvent.click(within(dialog).getByRole("button", { name: "完成" }));
    expect(screen.queryByRole("alert", { name: "设置尚未持久化提示" })).toBeNull();
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.5");

    // A new write failure keeps the in-memory value and shows the retry banner.
    bridge.updateAppearance.mockResolvedValueOnce(
      desktopView({
        revision: 3,
        fontScale: 1.75,
        appearance: "dark",
        settingsError: "无法写入设置：磁盘只读",
      }),
    );
    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    const reopened = screen.getByRole("dialog", { name: "外观设置" });
    fireEvent.change(within(reopened).getByRole("slider", { name: "字体大小" }), {
      target: { value: "175" },
    });
    await waitFor(() =>
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.75"),
    );
    await waitFor(() =>
      expect(
        within(reopened).getByRole("alert", { name: "设置尚未持久化提示" }).textContent,
      ).toContain("磁盘只读"),
    );
    fireEvent.click(within(reopened).getByRole("button", { name: "完成" }));
    const mainBanner = screen.getByRole("alert", { name: "设置尚未持久化提示" });
    expect(mainBanner.textContent).toContain("磁盘只读");
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.75");

    bridge.retrySettingsSave.mockResolvedValueOnce(
      desktopView({ revision: 4, fontScale: 1.75, appearance: "dark", settingsError: null }),
    );
    fireEvent.click(within(mainBanner).getByRole("button", { name: "重试保存设置" }));
    await waitFor(() =>
      expect(screen.queryByRole("alert", { name: "设置尚未持久化提示" })).toBeNull(),
    );
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.75");
    expect(bridge.retrySettingsSave).toHaveBeenCalledTimes(2);
    expect(bridge.loadSnapshot).toHaveBeenCalledTimes(1);
    expect(bridge.reloadJournal).not.toHaveBeenCalled();
  });

  it("uses native accelerators only in the Tauri runtime and keeps keydown fallback for plain web", async () => {
    const internalsKey = "__TAURI_INTERNALS__";
    const host = window as unknown as Record<string, unknown>;
    const hadInternals = Object.prototype.hasOwnProperty.call(host, internalsKey);
    const previousInternals = host[internalsKey];
    host[internalsKey] = {};
    try {
      const bridge = makeBridge();
      const handlers: DesktopEventHandlers = {};
      bridge.subscribeDesktopEvents.mockImplementation((next) => {
        Object.assign(handlers, next);
        return () => {};
      });
      await renderApp(bridge);
      await waitFor(() => expect(bridge.subscribeDesktopEvents).toHaveBeenCalled());

      // In Tauri the native menu owns these shortcuts; DOM keydown is inert.
      for (const key of [",", "=", "n", "w", "q"]) {
        fireEvent.keyDown(window, { key, metaKey: true });
      }
      expect(screen.queryByRole("dialog")).toBeNull();
      expect(bridge.updateAppearance).not.toHaveBeenCalled();
      expect(bridge.hideMainWindow).not.toHaveBeenCalled();
      expect(bridge.quitApp).not.toHaveBeenCalled();
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1");

      // One native menu font action arrives once as a settings event.
      act(() => {
        handlers.onSettingsChanged?.(desktopView({ fontScale: 1.05, revision: 1 }));
      });
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.05");
      fireEvent.keyDown(window, { key: "=", metaKey: true });
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.05");
      expect(bridge.updateAppearance).not.toHaveBeenCalled();

      // Escape still closes the dialog opened by the native menu command.
      act(() => {
        handlers.onCommand?.("open-appearance-settings");
      });
      expect(screen.getByRole("dialog", { name: "外观设置" })).toBeTruthy();
      fireEvent.keyDown(window, { key: "Escape" });
      expect(screen.queryByRole("dialog")).toBeNull();

      // Tab switching happens only from the native menu command, not twice.
      fireEvent.keyDown(window, { key: "2", ctrlKey: true });
      expect(screen.getByRole("heading", { name: "日记", level: 2 })).toBeTruthy();
      act(() => {
        handlers.onCommand?.("switch-collections");
      });
      expect(screen.getByRole("heading", { name: "合集", level: 2 })).toBeTruthy();
    } finally {
      if (hadInternals) host[internalsKey] = previousInternals;
      else delete host[internalsKey];
    }
  });

  it("steps font scale by exactly 5% once per key press and ignores IME composition keys", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);
    await waitFor(() => expect(bridge.getDesktopSettings).toHaveBeenCalled());

    fireEvent.keyDown(window, { key: "=", metaKey: true });
    await waitFor(() =>
      expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.05"),
    );
    expect(bridge.updateAppearance).toHaveBeenCalledTimes(1);
    expect(bridge.updateAppearance).toHaveBeenLastCalledWith({
      fontScale: 1.05,
      appearance: null,
    });

    for (const key of ["=", "-", "0", ",", "n", "w", "q", "1", "2", "3"]) {
      fireEvent.keyDown(window, { key, metaKey: true, isComposing: true });
      fireEvent.keyDown(window, { key, metaKey: true, keyCode: 229 });
    }
    await act(async () => {
      await Promise.resolve();
    });
    expect(bridge.updateAppearance).toHaveBeenCalledTimes(1);
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.05");
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(bridge.hideMainWindow).not.toHaveBeenCalled();
    expect(bridge.quitApp).not.toHaveBeenCalled();
  });
});

describe("stage 2.6 acceptance regressions", () => {
  it("keeps a long Chinese rapid draft across secondary navigation and guards inline edit IME composition", async () => {
    const bridge = makeBridge();
    await renderApp(bridge);
    const longDraft =
      "长中文草稿：" +
      "切换月日志和日记后，输入框中的未提交内容必须完整保留，不能因为页面重绘而丢失。".repeat(5);
    const rapidInput = screen.getByRole("textbox", { name: "快速记录内容" });
    fireEvent.change(rapidInput, { target: { value: longDraft } });

    fireEvent.click(screen.getByRole("button", { name: "月日志" }));
    expect(screen.getByRole("heading", { name: "月日志", level: 2 })).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "日记" }));
    expect(await screen.findByRole("textbox", { name: "快速记录内容" })).toHaveProperty(
      "value",
      longDraft,
    );

    fireEvent.click(screen.getByText("写周报"));
    const editInput = screen.getByLabelText("编辑条目内容");
    expect(document.activeElement).toBe(editInput);
    const longTitle =
      "行内编辑长中文标题：" +
      "在中文输入法组合态按回车不能提前提交，组合结束后按回车才保存并保持焦点与布局稳定。".repeat(5);
    fireEvent.change(editInput, { target: { value: longTitle } });
    fireEvent.compositionStart(editInput);
    fireEvent.keyDown(editInput, { key: "Enter", keyCode: 229, isComposing: true });
    expect(bridge.updateEntry).not.toHaveBeenCalled();
    expect(screen.getByLabelText("编辑条目内容")).toHaveProperty("value", longTitle);

    fireEvent.compositionEnd(editInput);
    fireEvent.keyDown(editInput, { key: "Enter" });
    await waitFor(() =>
      expect(bridge.updateEntry).toHaveBeenCalledWith(
        expect.objectContaining({
          entryId: "task-open",
          text: longTitle,
          originalText: "写周报",
        }),
      ),
    );
  });
});

describe("stage 2.6 review regressions: settings events and cross-field appearance", () => {
  const desktopView = (
    patch: Partial<DesktopSettingsView> = {},
  ): DesktopSettingsView => ({
    frame: null,
    pinned: false,
    fontScale: 1,
    appearance: "paper",
    trayAvailable: true,
    revision: 0,
    settingsError: null,
    ...patch,
  });

  const deferred = <T,>() => {
    let resolve!: (value: T) => void;
    let reject!: (reason?: unknown) => void;
    const promise = new Promise<T>((res, rej) => {
      resolve = res;
      reject = rej;
    });
    return { promise, resolve, reject };
  };

  it("keeps the pending font preview when the theme changes before the font response", async () => {
    const bridge = makeBridge();
    const fontRequest = deferred<DesktopSettingsView>();
    const themeRequest = deferred<DesktopSettingsView>();
    bridge.updateAppearance
      .mockReturnValueOnce(fontRequest.promise)
      .mockReturnValueOnce(themeRequest.promise);
    await renderApp(bridge);
    await waitFor(() => expect(bridge.getDesktopSettings).toHaveBeenCalled());

    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    const dialog = screen.getByRole("dialog", { name: "外观设置" });
    fireEvent.change(within(dialog).getByRole("slider", { name: "字体大小" }), {
      target: { value: "125" },
    });
    chooseAppearanceMode(dialog, "深色");
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.25");
    expect(document.documentElement.dataset.appearance).toBe("dark");

    // Theme response arrives first with the older font value; the still
    // pending font preview must remain visible.
    await act(async () => {
      themeRequest.resolve(
        desktopView({ revision: 1, fontScale: 1, appearance: "dark" }),
      );
    });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.25");
    expect(document.documentElement.dataset.appearance).toBe("dark");

    await act(async () => {
      fontRequest.resolve(
        desktopView({ revision: 2, fontScale: 1.25, appearance: "dark" }),
      );
    });
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.25");
    expect(document.documentElement.dataset.appearance).toBe("dark");
  });

  it("keeps the pending theme preview when font changes before the theme response", async () => {
    const bridge = makeBridge();
    const themeRequest = deferred<DesktopSettingsView>();
    const fontRequest = deferred<DesktopSettingsView>();
    bridge.updateAppearance
      .mockReturnValueOnce(themeRequest.promise)
      .mockReturnValueOnce(fontRequest.promise);
    await renderApp(bridge);
    await waitFor(() => expect(bridge.getDesktopSettings).toHaveBeenCalled());

    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    const dialog = screen.getByRole("dialog", { name: "外观设置" });
    chooseAppearanceMode(dialog, "跟随系统");
    fireEvent.change(within(dialog).getByRole("slider", { name: "字体大小" }), {
      target: { value: "150" },
    });
    expect(document.documentElement.dataset.appearance).toBe("system");
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.5");

    await act(async () => {
      fontRequest.resolve(
        desktopView({ revision: 1, fontScale: 1.5, appearance: "paper" }),
      );
    });
    expect(document.documentElement.dataset.appearance).toBe("system");
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.5");

    await act(async () => {
      themeRequest.resolve(
        desktopView({ revision: 2, fontScale: 1.5, appearance: "system" }),
      );
    });
    expect(document.documentElement.dataset.appearance).toBe("system");
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1.5");
  });

  it("rolls back only the failed field while the other pending preview stays visible", async () => {
    const bridge = makeBridge();
    const fontRequest = deferred<DesktopSettingsView>();
    const themeRequest = deferred<DesktopSettingsView>();
    bridge.updateAppearance
      .mockReturnValueOnce(fontRequest.promise)
      .mockReturnValueOnce(themeRequest.promise);
    await renderApp(bridge);
    await waitFor(() => expect(bridge.getDesktopSettings).toHaveBeenCalled());

    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    const dialog = screen.getByRole("dialog", { name: "外观设置" });
    fireEvent.change(within(dialog).getByRole("slider", { name: "字体大小" }), {
      target: { value: "125" },
    });
    chooseAppearanceMode(dialog, "深色");

    await act(async () => {
      fontRequest.reject(new Error("字体保存失败"));
    });
    await waitFor(() =>
      expect(screen.getByText("外观设置保存失败：字体保存失败")).toBeTruthy(),
    );
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1");
    expect(document.documentElement.dataset.appearance).toBe("dark");

    await act(async () => {
      themeRequest.reject(new Error("主题保存失败"));
    });
    await waitFor(() =>
      expect(screen.getByText("外观设置保存失败：主题保存失败")).toBeTruthy(),
    );
    expect(document.documentElement.dataset.appearance).toBe("paper");
    expect(document.documentElement.style.getPropertyValue("--font-scale")).toBe("1");
  });

  it("keeps the newest rapid theme change when same-field responses arrive out of order", async () => {
    const bridge = makeBridge();
    const first = deferred<DesktopSettingsView>();
    const second = deferred<DesktopSettingsView>();
    bridge.updateAppearance
      .mockReturnValueOnce(first.promise)
      .mockReturnValueOnce(second.promise);
    await renderApp(bridge);
    await waitFor(() => expect(bridge.getDesktopSettings).toHaveBeenCalled());

    fireEvent.click(screen.getByRole("button", { name: "外观设置" }));
    const dialog = screen.getByRole("dialog", { name: "外观设置" });
    chooseAppearanceMode(dialog, "跟随系统");
    chooseAppearanceMode(dialog, "深色");
    await act(async () => {
      second.resolve(desktopView({ revision: 2, appearance: "dark" }));
    });
    await act(async () => {
      first.resolve(desktopView({ revision: 1, appearance: "system" }));
    });
    expect(document.documentElement.dataset.appearance).toBe("dark");
  });

  it("shows and clears the persistence banner from background geometry failure/recovery events without touching the journal", async () => {
    const bridge = makeBridge();
    const handlers: DesktopEventHandlers = {};
    bridge.subscribeDesktopEvents.mockImplementation((next) => {
      Object.assign(handlers, next);
      return () => {};
    });
    await renderApp(bridge);
    await waitFor(() => expect(bridge.subscribeDesktopEvents).toHaveBeenCalled());

    act(() => {
      handlers.onSettingsChanged?.(
        desktopView({
          revision: 2,
          frame: {
            x: 100,
            y: 120,
            width: 500,
            height: 700,
            scaleFactor: 2,
          },
          settingsError: "无法写入设置：Permission denied",
        }),
      );
    });
    const banner = await screen.findByRole("alert", { name: "设置尚未持久化提示" });
    expect(banner.textContent).toContain("无法写入设置：Permission denied");
    expect(banner.textContent).toContain("journal.json");
    expect(bridge.reloadJournal).not.toHaveBeenCalled();

    act(() => {
      handlers.onSettingsChanged?.(
        desktopView({
          revision: 3,
          frame: {
            x: 100,
            y: 120,
            width: 500,
            height: 700,
            scaleFactor: 2,
          },
          settingsError: null,
        }),
      );
    });
    await waitFor(() =>
      expect(screen.queryByRole("alert", { name: "设置尚未持久化提示" })).toBeNull(),
    );
    expect(bridge.reloadJournal).not.toHaveBeenCalled();
    expect(bridge.loadSnapshot).toHaveBeenCalledTimes(1);
  });
});
