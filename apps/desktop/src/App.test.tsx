import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { JournalSnapshot } from "@desktodo/contracts";
import { App } from "./App";

afterEach(() => cleanup());

const fullSnapshot: JournalSnapshot = {
  dataDirectory: "/tmp/desktodo-tauri-test",
  fileExists: true,
  loadState: "loaded",
  loadIssue: null,
  writeProtection: null,
  readOnly: false,
  dataMode: "test",
  entries: [
    {
      id: "22222222-2222-4222-8222-222222222222",
      kind: "event",
      state: "open",
      text: "AI-Meeting 项目启动",
      location: { kind: "daily", date: "2026-12-21" },
      collectionIds: ["11111111-1111-4111-8111-111111111111"],
      createdAt: "2026-12-21T01:00:00.000Z",
      updatedAt: "2026-12-21T01:00:00.000Z",
    },
    {
      id: "33333333-3333-4333-8333-333333333333",
      kind: "task",
      state: "completed",
      text: "准备会议材料",
      location: { kind: "daily", date: "2026-12-22" },
      collectionIds: [],
      eventId: "22222222-2222-4222-8222-222222222222",
      createdAt: "2026-12-21T02:00:00.000Z",
      updatedAt: "2026-12-21T02:30:00.000Z",
    },
    {
      id: "55555555-5555-4555-8555-555555555555",
      kind: "task",
      state: "migrated",
      text: "整理笔记",
      location: { kind: "daily", date: "2026-12-21" },
      collectionIds: [],
      migratedToId: "66666666-6666-4666-8666-666666666666",
      createdAt: "2026-12-21T04:00:00.000Z",
      updatedAt: "2026-12-23T04:00:00.000Z",
      legacyDetail: {
        source: "旧版周计划",
        summary: "保留旧计时快照（不继续运行）",
        rawJSON: "{\"effectiveSeconds\":1680}",
      },
    },
  ],
  collections: [
    {
      id: "11111111-1111-4111-8111-111111111111",
      name: "项目",
      colorHex: "#1F44E6",
      isArchived: false,
      createdAt: "2026-12-01T09:00:00.000Z",
      updatedAt: "2026-12-01T09:00:00.000Z",
    },
  ],
  dailyReflections: [
    {
      date: "2026-12-23",
      text: "今天推进顺利",
      updatedAt: "2026-12-23T13:00:00.000Z",
    },
  ],
  monthlyReflections: [
    {
      month: { year: 2026, month: 12 },
      review: "本月完成迁移准备",
      nextFocus: "继续验证跨平台方案",
      updatedAt: "2026-12-23T14:00:00.000Z",
      legacyDetail: {
        source: "旧版周复盘",
        summary: "由旧版周计划中 1 次周复盘合并",
      },
    },
  ],
  migrationState: {
    migratedAt: "2026-12-20T10:00:00.000Z",
    sources: [
      {
        fileName: "todos.json",
        backupFileName: "todos.backup-1790000000.json",
        itemCount: 2,
      },
    ],
    issues: [],
  },
};

describe("read-only journal preview", () => {
  it("renders the test journal, relationships, reflections and legacy details", async () => {
    const loader = vi.fn(async () => fullSnapshot);
    render(<App loadSnapshot={loader} />);

    await waitFor(() => {
      expect(screen.getAllByText("AI-Meeting 项目启动").length).toBe(2);
    });
    expect(loader).toHaveBeenCalledTimes(1);
    expect(screen.getByText(/不提供任何写入操作/)).toBeTruthy();
    expect(screen.getByText("归属事件")).toBeTruthy();
    expect(screen.getAllByText("准备会议材料").length).toBe(1);
    expect(screen.getByText("迁移去向")).toBeTruthy();
    expect(screen.getByText(/旧版只读详情 · 旧版周计划/)).toBeTruthy();
    expect(screen.getByText("本月完成迁移准备")).toBeTruthy();
    expect(screen.getByText("继续验证跨平台方案")).toBeTruthy();
    expect(screen.getByText("今天推进顺利")).toBeTruthy();
    expect(screen.getByText(/旧版来源：旧版周复盘/)).toBeTruthy();
    expect(screen.getByText("项目", { selector: ".collection-chip span:nth-of-type(2)" })).toBeTruthy();
    expect(document.querySelectorAll("button").length).toBe(0);
  });

  it("shows the write protection state from the Rust snapshot", async () => {
    const protectedSnapshot: JournalSnapshot = {
      ...fullSnapshot,
      loadState: "unknownEnumValue",
      loadIssue: "日志包含当前版本无法识别的类型值（$.entries[0].kind = futureTask）",
      writeProtection: {
        kind: "unknownEnumValue",
        title: "日志包含未知类型",
        message: "已禁止写入以保护原文件",
        canRetryMigration: false,
      },
      entries: [],
    };
    render(<App loadSnapshot={async () => protectedSnapshot} />);

    await waitFor(() => {
      expect(screen.getByText("日志包含未知类型")).toBeTruthy();
    });
    expect(screen.getByText("已禁止写入以保护原文件")).toBeTruthy();
    expect(screen.getByText("只读预览不会修改原文件")).toBeTruthy();
    expect(screen.getByText("测试日志中暂无条目")).toBeTruthy();
    expect(screen.getByText(/unknownEnumValue/)).toBeTruthy();
  });

  it("shows external modification protection in read-only preview mode", async () => {
    const externalSnapshot: JournalSnapshot = {
      ...fullSnapshot,
      readOnly: true,
      dataMode: "readOnlyPreview",
      writeProtection: {
        kind: "externalModification",
        title: "日志已在外部修改",
        message: "检测到磁盘上的日志已被外部修改，已禁止使用过期内存状态写入",
        canRetryMigration: false,
      },
    };
    render(<App loadSnapshot={async () => externalSnapshot} />);

    await waitFor(() => {
      expect(screen.getByText("日志已在外部修改")).toBeTruthy();
    });
    expect(
      screen.getByText("检测到磁盘上的日志已被外部修改，已禁止使用过期内存状态写入"),
    ).toBeTruthy();
    expect(screen.getByText("只读预览不会修改原文件")).toBeTruthy();
    expect(document.querySelectorAll("button").length).toBe(0);
  });

  it("shows a readable failure state when the bridge rejects", async () => {
    render(
      <App loadSnapshot={async () => Promise.reject(new Error("bridge offline"))} />,
    );
    await waitFor(() => {
      expect(screen.getByRole("alert")).toBeTruthy();
    });
    expect(screen.getByText("无法读取测试日志")).toBeTruthy();
    expect(screen.getByText(/bridge offline/)).toBeTruthy();
  });
});
