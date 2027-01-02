import { Fragment } from "react";
import type {
  EntryDestination,
  JournalEntry,
  JournalSnapshot,
  LocalDateView,
} from "@desktodo/contracts";
import {
  monthFromDate,
  type CollectionEditDraft,
  type DailyReflectionDraft,
  type EntryEditDraft,
  type RapidDraft,
} from "../../app/uiState";
import { buildEventOptions } from "./eventOptions";
import { InlineActionPanel } from "./InlineActionPanel";
import { JournalEntryRow } from "./JournalEntryRow";
import { RapidLogPanel } from "./RapidLogPanel";
import { DailyReflectionEditor } from "./ReflectionEditors";
import type {
  Feedback,
  InlineAction,
  JournalActions,
  RapidLogSubmission,
  ReflectionSaveResult,
} from "./types";
import { useInlinePalette } from "./useInlinePalette";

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
  entryEdits,
  collectionEdits,
  busy,
  feedback,
  actions,
  onShiftDate,
  onSelectDate,
  onGoToday,
  onSubmitRapid,
  reflectionDraft,
  onReflectionChange,
  onReflectionClear,
  onSaveReflection,
  onReloadReflection,
  rapidFocusSignal,
}: {
  snapshot: JournalSnapshot;
  dateView: LocalDateView;
  draft: RapidDraft;
  onDraftChange: (patch: Partial<RapidDraft>) => void;
  entryEdits: Record<string, EntryEditDraft>;
  collectionEdits: Record<string, CollectionEditDraft>;
  busy: boolean;
  feedback: Feedback | null;
  actions: JournalActions;
  onShiftDate: (offsetDays: number) => void;
  onSelectDate: (date: string) => void;
  onGoToday: () => void;
  onSubmitRapid: (input: RapidLogSubmission) => Promise<boolean>;
  reflectionDraft: DailyReflectionDraft | undefined;
  onReflectionChange: (text: string) => void;
  onReflectionClear: () => void;
  onSaveReflection: (text: string) => Promise<ReflectionSaveResult>;
  onReloadReflection: () => Promise<boolean>;
  rapidFocusSignal?: number;
}) {
  const { palette, togglePalette, closePalette, retryPalette } =
    useInlinePalette(actions.loadTaskActionOptions);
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
  const eventOptions = buildEventOptions(snapshot.entries, snapshot.collections);
  const savedReflection =
    snapshot.dailyReflections.find(
      (reflection) => reflection.date === dateView.date,
    )?.text ?? "";
  const isToday = dateView.date === snapshot.today.date;
  const recordTitle = isToday
    ? "今日记录"
    : `${dateView.longDate.split(" · ")[0]}记录`;

  function openPalette(entry: JournalEntry, action: InlineAction) {
    const viewMonth = monthFromDate(dateView.date);
    const referenceMonth =
      entry.location.kind === "daily"
        ? monthFromDate(entry.location.date)
        : viewMonth;
    togglePalette(entry, action, {
      referenceMonth,
      viewMonth,
      viewDate: dateView.date,
      page: "daily",
    });
  }

  async function completeEntry(id: string) {
    if (await actions.completeTask(id)) closePalette();
  }
  async function reopenEntry(id: string) {
    if (await actions.reopenTask(id)) closePalette();
  }
  async function cancelEntry(id: string) {
    if (await actions.cancelTask(id)) closePalette();
  }
  async function deleteEntry(id: string) {
    if (await actions.deleteEntry(id)) closePalette();
  }

  async function saveCollections() {
    const entryId = palette?.entryId;
    if (!entryId) return;
    if (await actions.saveCollectionEdit(entryId)) {
      closePalette();
    }
  }

  async function pickEvent(eventId: string | null) {
    const entryId = palette?.entryId;
    if (!entryId) return;
    if (await actions.assignTaskEvent(entryId, eventId)) {
      closePalette();
    }
  }

  async function pickDestination(
    destination: EntryDestination,
    action: InlineAction,
  ) {
    const entryId = palette?.entryId;
    if (!entryId) return;
    const accepted =
      action === "move"
        ? await actions.moveEntry(entryId, destination)
        : await actions.migrateEntry(entryId, destination);
    if (accepted) closePalette();
  }

  return (
    <section className="page daily-page" aria-label="日记">
      <div className="page-heading">
        <span className="page-kicker" aria-hidden="true">
          THE DAILY JOURNAL · 每日手记
        </span>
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

      <div className="daily-front-grid">
        <div className="daily-lead-column">
          <RapidLogPanel
            pageDate={dateView.date}
            draft={draft}
            onDraftChange={onDraftChange}
            disabled={!writable}
            busy={busy}
            onSubmit={onSubmitRapid}
            collections={snapshot.collections}
            eventOptions={eventOptions}
            onCreateCollection={actions.createCollectionForRapid}
            focusSignal={rapidFocusSignal}
          />

          {feedback ? (
            <p
              className={`feedback feedback-${feedback.tone}`}
              role={feedback.tone === "error" ? "alert" : "status"}
            >
              {feedback.text}
            </p>
          ) : null}
        </div>

        <aside className="daily-aside-column">
          <DailyReflectionEditor
            date={dateView.date}
            savedText={savedReflection}
            draft={reflectionDraft}
            writable={writable}
            busy={busy}
            writeProtectionTitle={snapshot.writeProtection?.title}
            onChange={onReflectionChange}
            onClearDraft={onReflectionClear}
            onSave={onSaveReflection}
            onReload={onReloadReflection}
          />
        </aside>
      </div>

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
            <Fragment key={entry.id}>
              <JournalEntryRow
                entry={entry}
                nested={nested}
                writable={writable}
                busy={busy}
                entriesById={entriesById}
                collectionNames={collectionNames}
                onComplete={(id) => void completeEntry(id)}
                onReopen={(id) => void reopenEntry(id)}
                onCancel={(id) => void cancelEntry(id)}
                onMigrate={(id) => openPalette(entry, "migrate")}
                onPlan={(id) => openPalette(entry, "plan")}
                editDraft={entryEdits[entry.id]}
                    onBeginEdit={() => actions.beginEntryEdit(entry)}
                    onChangeEdit={(id, text) => actions.changeEntryEdit(id, text)}
                    onCancelEdit={(id) => actions.cancelEntryEdit(id)}
                    onSaveEdit={(id) => actions.saveEntryEdit(id)}
                    onReloadEdit={(id) => actions.reloadEntryEdit(id)}
                onCollections={(id) => openPalette(entry, "collections")}
                onAssignEvent={(id) => openPalette(entry, "assignEvent")}
                onDelete={(id) => void deleteEntry(id)}
              />
              {palette?.entryId === entry.id ? (
                <InlineActionPanel
                  key={`${palette.entryId}-${palette.action}`}
                  entry={entry}
                  action={palette.action}
                  options={palette.options}
                  loading={palette.loading}
                  error={palette.error}
                  disabled={!writable}
                  busy={busy}
                  collections={snapshot.collections}
                  collectionDraft={collectionEdits[entry.id]}
                  onBeginCollectionEdit={() => actions.beginCollectionEdit(entry)}
                  onChangeCollectionEdit={(ids) => actions.changeCollectionEdit(entry.id, ids)}
                  onCancelCollectionEdit={() => actions.cancelCollectionEdit(entry.id)}
                  onReloadCollectionEdit={() => void actions.reloadCollectionEdit(entry.id)}
                  onCompleteCollections={() => void saveCollections()}
                  eventOptions={eventOptions}
                  onPickEvent={(eventId) => void pickEvent(eventId)}
                  onCancel={closePalette}
                  onRetry={retryPalette}
                  onPickDate={(date) =>
                    void pickDestination({ kind: "daily", date }, palette.action)
                  }
                  onPickMonthly={(month) =>
                    void pickDestination(
                      { kind: "monthly", month },
                      palette.action,
                    )
                  }
                  onPickFuture={(month) =>
                    void pickDestination(
                      { kind: "future", month },
                      palette.action,
                    )
                  }
                />
              ) : null}
            </Fragment>
          ))}
        </div>
      )}
    </section>
  );
}
