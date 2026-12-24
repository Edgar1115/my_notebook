import { useCallback, useEffect, useState } from "react";
import type { JournalSnapshot } from "@desktodo/contracts";
import { useAppearanceSettings } from "./app/appearance";
import { tauriJournalBridge, type JournalBridge } from "./bridge/journal";
import { DailyLog } from "./features/journal/DailyLog";
import type { Feedback, RapidLogSubmission } from "./features/journal/types";

type PrimaryTab = "journal" | "collections" | "index";
type JournalMode = "daily" | "monthly" | "future";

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

export function App({
  bridge = tauriJournalBridge,
}: {
  bridge?: JournalBridge;
}) {
  const { settings: appearance } = useAppearanceSettings();
  const [snapshot, setSnapshot] = useState<JournalSnapshot | null>(null);
  const [dateView, setDateView] = useState<JournalSnapshot["today"] | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [activeTab, setActiveTab] = useState<PrimaryTab>("journal");
  const [journalMode, setJournalMode] = useState<JournalMode>("daily");
  const [feedback, setFeedback] = useState<Feedback | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    let active = true;
    bridge
      .loadSnapshot()
      .then((loaded) => {
        if (!active) return;
        setSnapshot(loaded);
        setDateView(loaded.today);
      })
      .catch((error: unknown) => {
        if (active) setLoadError(errorMessage(error));
      });
    return () => {
      active = false;
    };
  }, [bridge]);

  useEffect(() => {
    const handleKeyDown = (event: KeyboardEvent) => {
      if (!(event.metaKey || event.ctrlKey) || event.altKey || event.shiftKey) return;
      if (event.key === "1") {
        event.preventDefault();
        setActiveTab("journal");
      } else if (event.key === "2") {
        event.preventDefault();
        setActiveTab("collections");
      } else if (event.key === "3") {
        event.preventDefault();
        setActiveTab("index");
      }
    };
    window.addEventListener("keydown", handleKeyDown);
    return () => window.removeEventListener("keydown", handleKeyDown);
  }, []);

  const resyncSnapshot = useCallback(async () => {
    try {
      const latest = await bridge.loadSnapshot();
      setSnapshot(latest);
    } catch {
      // Keep the previous snapshot and the visible error feedback.
    }
  }, [bridge]);

  async function retryLoad() {
    setLoadError(null);
    try {
      const loaded = await bridge.loadSnapshot();
      setSnapshot(loaded);
      setDateView(loaded.today);
    } catch (error: unknown) {
      setLoadError(errorMessage(error));
    }
  }

  async function requestDate(date: string, offsetDays: number) {
    if (busy) return;
    setBusy(true);
    try {
      const next = await bridge.shiftLocalDate({ date, offsetDays });
      setDateView(next);
      setFeedback(null);
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
    } finally {
      setBusy(false);
    }
  }

  async function handleAddRapid(input: RapidLogSubmission): Promise<boolean> {
    if (!snapshot || !dateView || busy) return false;
    const pageDate = dateView.date;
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
      const next = snapshot.writeProtection.canRetryMigration
        ? await bridge.retryMigration()
        : await bridge.reloadJournal();
      setSnapshot(next);
      setFeedback(null);
    } catch (error: unknown) {
      setFeedback({ tone: "error", text: errorMessage(error) });
      await resyncSnapshot();
    } finally {
      setBusy(false);
    }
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

  if (!snapshot || !dateView) {
    return (
      <main className="app-shell app-shell-centered">
        <p className="state-text" role="status">
          正在读取日志…
        </p>
      </main>
    );
  }

  const [todayYear, todayMonth, todayDay] = snapshot.today.date.split("-");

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
              onClick={() => setActiveTab(tab.id)}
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

      <div className="scroll-area">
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
                    setJournalMode(mode.id);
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
                dateView={dateView}
                busy={busy}
                feedback={feedback}
                onShiftDate={(offsetDays) => void requestDate(dateView.date, offsetDays)}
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
