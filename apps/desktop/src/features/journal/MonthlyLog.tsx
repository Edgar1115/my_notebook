import { Fragment, useEffect, useLayoutEffect, useRef, useState } from "react";
import type {
  EntryDestination,
  JournalEntry,
  JournalEntryLocation,
  JournalMonth,
  JournalSnapshot,
  LocalDateView,
  MonthCalendarView,
} from "@desktodo/contracts";
import {
  monthFromDate,
  type CollectionEditDraft,
  type EntryEditDraft,
  type MonthlyReflectionDraft,
  type RapidDraft,
} from "../../app/uiState";
import { buildEventOptions } from "./eventOptions";
import { InlineActionPanel } from "./InlineActionPanel";
import { JournalEntryRow } from "./JournalEntryRow";
import { MonthCalendar } from "./MonthCalendar";
import { RapidLogPanel } from "./RapidLogPanel";
import { MonthlyReflectionEditor } from "./ReflectionEditors";
import type {
  Feedback,
  InlineAction,
  JournalActions,
  RapidLogSubmission,
  ReflectionSaveResult,
} from "./types";
import { useInlinePalette } from "./useInlinePalette";

function errorText(error: unknown): string {
  if (typeof error === "string") return error;
  if (error instanceof Error) return error.message;
  return String(error);
}

function entryMonth(
  location: JournalEntryLocation,
  fallback: JournalMonth,
): JournalMonth {
  if (location.kind === "daily") return monthFromDate(location.date);
  if (location.kind === "monthly" || location.kind === "future") {
    return location.month;
  }
  return fallback;
}

export function MonthlyLog({
  snapshot,
  month,
  draft,
  onDraftChange,
  entryEdits,
  collectionEdits,
  busy,
  feedback,
  actions,
  onChangeMonth,
  onOpenDaily,
  onContentReady,
  reflectionDraft,
  onReflectionChange,
  onReflectionClear,
  onSaveReflection,
  onReloadReflection,
}: {
  snapshot: JournalSnapshot;
  month: JournalMonth;
  draft: RapidDraft;
  onDraftChange: (patch: Partial<RapidDraft>) => void;
  entryEdits: Record<string, EntryEditDraft>;
  collectionEdits: Record<string, CollectionEditDraft>;
  busy: boolean;
  feedback: Feedback | null;
  actions: JournalActions;
  onChangeMonth: (month: JournalMonth) => void;
  onOpenDaily: (date: LocalDateView) => void;
  onContentReady?: (key: string) => void;
  reflectionDraft: MonthlyReflectionDraft | undefined;
  onReflectionChange: (patch: { review?: string; nextFocus?: string }) => void;
  onReflectionClear: () => void;
  onSaveReflection: (
    review: string,
    nextFocus: string,
  ) => Promise<ReflectionSaveResult>;
  onReloadReflection: () => Promise<boolean>;
}) {
  const [calendar, setCalendar] = useState<MonthCalendarView | null>(null);
  const [calendarError, setCalendarError] = useState<string | null>(null);
  const [calendarReload, setCalendarReload] = useState(0);
  const [navBusy, setNavBusy] = useState(false);
  const actionsRef = useRef(actions);
  actionsRef.current = actions;
  const { palette, togglePalette, closePalette, retryPalette } =
    useInlinePalette(actions.loadTaskActionOptions);

  useEffect(() => {
    let active = true;
    actionsRef.current
      .loadMonthCalendar({ month, offsetMonths: 0 })
      .then((view) => {
        if (!active) return;
        setCalendar(view);
        setCalendarError(null);
      })
      .catch((error: unknown) => {
        if (active) setCalendarError(errorText(error));
      });
    return () => {
      active = false;
    };
  }, [month.year, month.month, snapshot.revision, snapshot.today.date, calendarReload]);

  useLayoutEffect(() => {
    if (
      !calendar ||
      calendar.month.year !== month.year ||
      calendar.month.month !== month.month
    ) {
      return;
    }
    // The calendar and all month content are committed to the DOM; the App can
    // now restore this page's saved scroll position with final layout height.
    onContentReady?.("journal-monthly");
  }, [calendar, month.year, month.month, onContentReady]);

  const monthPrefix = `${month.year}-${String(month.month).padStart(2, "0")}-`;
  const monthlyEntries = snapshot.entries.filter(
    (entry) =>
      entry.location.kind === "monthly" &&
      entry.location.month.year === month.year &&
      entry.location.month.month === month.month,
  );
  const openTasks = snapshot.entries.filter(
    (entry) =>
      entry.kind === "task" &&
      entry.state === "open" &&
      entry.location.kind === "daily" &&
      entry.location.date.startsWith(monthPrefix),
  );
  const entriesById = new Map(snapshot.entries.map((entry) => [entry.id, entry]));
  const collectionNames = new Map(
    snapshot.collections.map((collection) => [collection.id, collection.name]),
  );
  const writable = snapshot.writable;
  const eventOptions = buildEventOptions(snapshot.entries, snapshot.collections);
  const savedReflection = snapshot.monthlyReflections.find(
    (reflection) =>
      reflection.month.year === month.year &&
      reflection.month.month === month.month,
  );
  const controlsDisabled = busy || navBusy;

  async function navigateMonth(direction: "prev" | "next" | "current") {
    if (controlsDisabled) return;
    setNavBusy(true);
    closePalette();
    try {
      const request =
        direction === "current"
          ? {
              month: monthFromDate(snapshot.today.date),
              offsetMonths: 0,
            }
          : {
              month,
              offsetMonths: direction === "prev" ? -1 : 1,
            };
      const view = await actions.loadMonthCalendar(request);
      setCalendar(view);
      setCalendarError(null);
      onChangeMonth(view.month);
    } catch (error: unknown) {
      setCalendarError(errorText(error));
    } finally {
      setNavBusy(false);
    }
  }

  function openPalette(entry: JournalEntry, action: InlineAction) {
    togglePalette(entry, action, {
      referenceMonth: entryMonth(entry.location, month),
      viewMonth: month,
      viewDate: null,
      page: "monthly",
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
  async function migrateOpenTasks() {
    if (openTasks.length === 0) return;
    const accepted = await actions.migrateMonthOpenTasks(month, openTasks.length);
    if (accepted) closePalette();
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

  async function submitMonthly(input: RapidLogSubmission): Promise<boolean> {
    return actions.addMonthlyEntry(month, input);
  }

  function renderRow(entry: JournalEntry, extraDetail?: string) {
    return (
      <Fragment key={entry.id}>
        <JournalEntryRow
          entry={entry}
          nested={false}
          extraDetail={extraDetail}
          writable={writable}
          busy={busy}
          entriesById={entriesById}
          collectionNames={collectionNames}
          onComplete={(id) => void completeEntry(id)}
          onReopen={(id) => void reopenEntry(id)}
          onCancel={(id) => void cancelEntry(id)}
          onMigrate={() => openPalette(entry, "migrate")}
          onPlan={() => openPalette(entry, "plan")}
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
            onPickMonthly={(target) =>
              void pickDestination(
                { kind: "monthly", month: target },
                palette.action,
              )
            }
            onPickFuture={(target) =>
              void pickDestination(
                { kind: "future", month: target },
                palette.action,
              )
            }
          />
        ) : null}
      </Fragment>
    );
  }

  const monthTitle = calendar?.title ?? `${month.year}年${month.month}月`;

  return (
    <section className="page monthly-page" aria-label="月日志">
      <div className="page-heading">
        <span className="page-kicker" aria-hidden="true">
          THE MONTHLY ALMANAC · 月度纪事
        </span>
        <h2 className="page-title">月日志</h2>
        <p className="page-legend">
          月历中高亮日期已有记录，点击日期可进入当天日记。
        </p>
      </div>

      <p className="month-title">{monthTitle} · 月日志</p>

      <div className="month-nav" role="group" aria-label="月份切换">
        <button
          type="button"
          className="pill-button"
          disabled={controlsDisabled}
          onClick={() => void navigateMonth("prev")}
        >
          ‹ 上个月
        </button>
        <button
          type="button"
          className="pill-button"
          disabled={controlsDisabled}
          onClick={() => void navigateMonth("current")}
        >
          本月
        </button>
        <button
          type="button"
          className="pill-button"
          disabled={controlsDisabled}
          onClick={() => void navigateMonth("next")}
        >
          下个月 ›
        </button>
      </div>

      <div className="monthly-lead-grid">
        <div className="monthly-calendar-column">
          {calendarError ? (
            <div className="inline-error" role="alert">
              <span>无法载入月历：{calendarError}</span>
              <button
                type="button"
                className="pill-button"
                onClick={() => setCalendarReload((value) => value + 1)}
              >
                重试
              </button>
            </div>
          ) : null}

          {calendar ? (
            <MonthCalendar calendar={calendar} onSelectDate={onOpenDaily} />
          ) : !calendarError ? (
            <p className="hint" role="status">
              正在载入月历…
            </p>
          ) : null}
        </div>

        <div className="monthly-entry-column">
          <RapidLogPanel
            pageDate={`${month.year}-${String(month.month).padStart(2, "0")}-01`}
            draft={draft}
            onDraftChange={onDraftChange}
            disabled={!writable}
            busy={busy}
            onSubmit={submitMonthly}
            showRecordDate={false}
            placeholder="添加月日志条目…"
            inputLabel="月日志快速记录内容"
            collections={snapshot.collections}
            eventOptions={eventOptions}
            onCreateCollection={actions.createCollectionForRapid}
          />
        </div>
      </div>

      {feedback ? (
        <p
          className={`feedback feedback-${feedback.tone}`}
          role={feedback.tone === "error" ? "alert" : "status"}
        >
          {feedback.text}
        </p>
      ) : null}

      <h3 className="section-label">月志记录（{monthlyEntries.length}）</h3>
      {monthlyEntries.length === 0 ? (
        <p className="hint empty-hint">这个月还没有月志条目。</p>
      ) : (
        <div className="entry-list">
          {monthlyEntries.map((entry) => renderRow(entry))}
        </div>
      )}

      <h3 className="section-label">
        本月日记未完成任务（{openTasks.length}）
      </h3>
      {openTasks.length > 0 ? (
        <div className="batch-actions">
          <button
            type="button"
            className="pill-button prominent"
            disabled={!writable || busy}
            onClick={() => void migrateOpenTasks()}
          >
            全部迁移到下月
          </button>
        </div>
      ) : null}
      {openTasks.length === 0 ? (
        <p className="hint empty-hint">本月日记没有未完成任务。</p>
      ) : (
        <div className="entry-list">
          {openTasks.map((entry) =>
            renderRow(
              entry,
              entry.location.kind === "daily"
                ? `日记 ${entry.location.date}`
                : undefined,
            ),
          )}
        </div>
      )}

      <MonthlyReflectionEditor
        month={month}
        savedReview={savedReflection?.review ?? ""}
        savedNextFocus={savedReflection?.nextFocus ?? ""}
        draft={reflectionDraft}
        hasLegacyDetail={Boolean(savedReflection?.legacyDetail)}
        writable={writable}
        busy={busy}
        writeProtectionTitle={snapshot.writeProtection?.title}
        onChange={onReflectionChange}
        onClearDraft={onReflectionClear}
        onSave={onSaveReflection}
        onReload={onReloadReflection}
      />
    </section>
  );
}
