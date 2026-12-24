import type { JournalEntry, JournalSnapshot, LocalDateView } from "@desktodo/contracts";
import type { RapidDraft } from "../../app/uiState";
import { JournalEntryRow } from "./JournalEntryRow";
import { RapidLogPanel } from "./RapidLogPanel";
import type { Feedback, RapidLogSubmission } from "./types";

interface DisplayEntry {
  entry: JournalEntry;
  nested: boolean;
}

function groupDailyEntries(entries: JournalEntry[]): DisplayEntry[] {
  const todaysEventIds = new Set(
    entries.filter((entry) => entry.kind === "event").map((entry) => entry.id),
  );
  const display: DisplayEntry[] = [];
  for (const entry of entries) {
    if (entry.kind === "event") {
      display.push({ entry, nested: false });
      for (const task of entries) {
        if (task.kind === "task" && task.eventId === entry.id) {
          display.push({ entry: task, nested: true });
        }
      }
    } else if (
      entry.kind === "task" &&
      entry.eventId &&
      todaysEventIds.has(entry.eventId)
    ) {
      continue;
    } else {
      display.push({ entry, nested: false });
    }
  }
  return display;
}

export function DailyLog({
  snapshot,
  dateView,
  draft,
  onDraftChange,
  busy,
  feedback,
  onShiftDate,
  onSelectDate,
  onGoToday,
  onSubmitRapid,
  onToggleTask,
  onDeleteEntry,
}: {
  snapshot: JournalSnapshot;
  dateView: LocalDateView;
  draft: RapidDraft;
  onDraftChange: (patch: Partial<RapidDraft>) => void;
  busy: boolean;
  feedback: Feedback | null;
  onShiftDate: (offsetDays: number) => void;
  onSelectDate: (date: string) => void;
  onGoToday: () => void;
  onSubmitRapid: (input: RapidLogSubmission) => Promise<boolean>;
  onToggleTask: (entryId: string) => void;
  onDeleteEntry: (entryId: string) => void;
}) {
  const dailyEntries = snapshot.entries.filter(
    (entry) =>
      entry.location.kind === "daily" && entry.location.date === dateView.date,
  );
  const displayEntries = groupDailyEntries(dailyEntries);
  const entriesById = new Map(snapshot.entries.map((entry) => [entry.id, entry]));
  const collectionNames = new Map(
    snapshot.collections.map((collection) => [collection.id, collection.name]),
  );
  const writable = snapshot.writable;
  const isToday = dateView.date === snapshot.today.date;
  const recordTitle = isToday
    ? "今日记录"
    : `${dateView.longDate.split(" · ")[0]}记录`;

  return (
    <section className="page daily-page" aria-label="日记">
      <div className="page-heading">
        <h2 className="page-title">日记</h2>
        <p className="page-legend">
          快速记录：• 任务　○ 事件　– 笔记 · 状态：× 已完成　~ 已取消　&gt;
          已迁移　&lt; 已计划
        </p>
      </div>

      <p className="daily-date-title">{dateView.longDate}</p>

      <div className="date-nav" role="group" aria-label="日期切换">
        <button
          type="button"
          className="pill-button"
          disabled={busy}
          onClick={() => onShiftDate(-1)}
        >
          ‹ 前一天
        </button>
        <button
          type="button"
          className="pill-button"
          disabled={busy}
          onClick={onGoToday}
        >
          今天
        </button>
        <button
          type="button"
          className="pill-button"
          disabled={busy}
          onClick={() => onShiftDate(1)}
        >
          后一天 ›
        </button>
        <input
          type="date"
          className="date-picker"
          aria-label="日记日期"
          value={dateView.date}
          disabled={busy}
          onChange={(event) => {
            const value = event.target.value;
            if (value) onSelectDate(value);
          }}
        />
      </div>

      <RapidLogPanel
        pageDate={dateView.date}
        draft={draft}
        onDraftChange={onDraftChange}
        disabled={!writable}
        busy={busy}
        onSubmit={onSubmitRapid}
      />

      {feedback ? (
        <p
          className={`feedback feedback-${feedback.tone}`}
          role={feedback.tone === "error" ? "alert" : "status"}
        >
          {feedback.text}
        </p>
      ) : null}

      <h3 className="section-label">
        {recordTitle}（{dailyEntries.length}）
      </h3>
      {displayEntries.length === 0 ? (
        <p className="hint empty-hint">
          {isToday
            ? "今天还没有记录。用上方的 •、○、– 写下第一行。"
            : "这一天还没有记录。用上方的 •、○、– 写下第一行。"}
        </p>
      ) : (
        <div className="entry-list">
          {displayEntries.map(({ entry, nested }) => (
            <JournalEntryRow
              key={entry.id}
              entry={entry}
              nested={nested}
              writable={writable}
              busy={busy}
              entriesById={entriesById}
              collectionNames={collectionNames}
              onToggle={onToggleTask}
              onDelete={onDeleteEntry}
            />
          ))}
        </div>
      )}
    </section>
  );
}
