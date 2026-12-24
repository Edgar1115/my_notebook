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
} from "@desktodo/contracts";
import { App } from "./App";
import type { JournalBridge } from "./bridge/journal";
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

function makeBridge(initial: JournalSnapshot = baseSnapshot) {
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
  } satisfies JournalBridge;
}

async function renderApp(bridge = makeBridge()) {
  render(<App bridge={bridge} />);
  await screen.findByRole("heading", { name: "日记" });
  return bridge;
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
    expect(screen.getByRole("button", { name: "合集" })).toBeTruthy();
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

    fireEvent.click(screen.getByRole("button", { name: "合集" }));
    expect(screen.getByText("合集将在后续阶段迁移。")).toBeTruthy();
    expect(screen.getByText("1 个合集")).toBeTruthy();
    expect(screen.getByText("合集 · 引用同一条记录，不复制内容")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "索引" }));
    expect(screen.getByText("索引将在后续阶段迁移。")).toBeTruthy();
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
    expect(screen.getByText("合集将在后续阶段迁移。")).toBeTruthy();
    fireEvent.keyDown(window, { key: "3", ctrlKey: true });
    expect(screen.getByText("索引将在后续阶段迁移。")).toBeTruthy();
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
    fireEvent.click(screen.getByRole("button", { name: "合集" }));
    expect(screen.getByText("合集将在后续阶段迁移。")).toBeTruthy();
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

    fireEvent.click(screen.getByRole("button", { name: "合集" }));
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

    fireEvent.click(screen.getByRole("button", { name: "合集" }));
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
    expect(screen.getByLabelText("目标月份")).toHaveProperty("value", "1");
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
    expect(within(palette).getByLabelText("目标月份")).toHaveProperty("value", "1");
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
    expect(within(palette).getByLabelText("目标月份")).toHaveProperty("value", "1");
    expect(
      within(palette).getByRole("button", { name: "迁移到所选日期" }),
    ).toBeTruthy();
    expect(
      within(palette).getByRole("button", { name: "迁移到该月月日志" }),
    ).toBeTruthy();

    fireEvent.change(within(palette).getByLabelText("目标日期"), {
      target: { value: "2026-12-25" },
    });
    fireEvent.change(within(palette).getByLabelText("目标月份"), {
      target: { value: "2" },
    });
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
    expect(within(retained).getByLabelText("目标月份")).toHaveProperty("value", "2");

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
      ],
    };
    const bridge = makeBridge(snapshot);
    await renderApp(bridge);
    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    await screen.findByText("2026年12月 – 2027年5月");

    for (const id of ["history-open", "history-scheduled"]) {
      const row = screen.getByTestId(`entry-${id}`);
      for (const label of ["完成", "取消", "迁移", "计划", "移到"]) {
        expect(within(row).queryByRole("button", { name: label })).toBeNull();
      }
      expect(within(row).getByRole("button", { name: "删除" })).toBeTruthy();
    }
    const target = screen.getByTestId("entry-migration-target");
    expect(within(target).getByRole("button", { name: "完成" })).toBeTruthy();
    expect(within(target).getByRole("button", { name: "移到" })).toBeTruthy();
    expect(within(target).getByRole("button", { name: "迁移" })).toBeTruthy();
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
