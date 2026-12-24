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
  AddRapidEntryRequest,
  DeleteEntryRequest,
  JournalEntry,
  JournalSnapshot,
  LocalDateView,
  MigrationOutcomeView,
  MigrationReportView,
  ShiftLocalDateRequest,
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
import { millisecondsUntilNextLocalMidnight } from "./app/dateRefresh";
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
    expect(screen.getByText("月日志将在后续阶段迁移。")).toBeTruthy();
    expect(screen.queryByRole("heading", { name: "日记" })).toBeNull();

    fireEvent.click(screen.getByRole("button", { name: "未来日志" }));
    expect(screen.getByText("未来日志将在后续阶段迁移。")).toBeTruthy();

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
    expect(screen.getByText("月日志将在后续阶段迁移。")).toBeTruthy();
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
