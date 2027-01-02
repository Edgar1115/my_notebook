import { Fragment, useEffect, useLayoutEffect, useRef, useState } from "react";
import type {
  EntryDestination,
  FutureRangeView,
  JournalEntry,
  JournalEntryLocation,
  JournalMonth,
  JournalSnapshot,
  MonthInfoView,
} from "@desktodo/contracts";
import {
  EMPTY_RAPID_DRAFT,
  futureDraftScope,
  monthFromDate,
  type CollectionEditDraft,
  type EntryEditDraft,
  type RapidDraft,
} from "../../app/uiState";
import { buildEventOptions } from "./eventOptions";
import { InlineActionPanel } from "./InlineActionPanel";
import { JournalEntryRow } from "./JournalEntryRow";
import { RapidLogPanel } from "./RapidLogPanel";
import type {
  Feedback,
  InlineAction,
  JournalActions,
  RapidLogSubmission,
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

export function FutureLog({
  snapshot,
  anchor,
  drafts,
  entryEdits,
  collectionEdits,
  onDraftChange,
  busy,
  feedback,
  actions,
  onChangeAnchor,
  onContentReady,
}: {
  snapshot: JournalSnapshot;
  anchor: JournalMonth;
  drafts: Record<string, RapidDraft>;
  entryEdits: Record<string, EntryEditDraft>;
  collectionEdits: Record<string, CollectionEditDraft>;
  onDraftChange: (month: JournalMonth, patch: Partial<RapidDraft>) => void;
  busy: boolean;
  feedback: Feedback | null;
  actions: JournalActions;
  onChangeAnchor: (month: JournalMonth) => void;
  onContentReady?: (key: string) => void;
}) {
  const [range, setRange] = useState<FutureRangeView | null>(null);
  const [rangeError, setRangeError] = useState<string | null>(null);
  const [rangeReload, setRangeReload] = useState(0);
  const [navBusy, setNavBusy] = useState(false);
  const actionsRef = useRef(actions);
  actionsRef.current = actions;
  const { palette, togglePalette, closePalette, retryPalette } =
    useInlinePalette(actions.loadTaskActionOptions);

  useEffect(() => {
    let active = true;
    actionsRef.current
      .loadFutureRange({ anchor, offsetRanges: 0 })
      .then((view) => {
        if (!active) return;
        setRange(view);
        setRangeError(null);
      })
      .catch((error: unknown) => {
        if (active) setRangeError(errorText(error));
      });
    return () => {
      active = false;
    };
  }, [anchor.year, anchor.month, rangeReload]);

  useLayoutEffect(() => {
    if (
      !range ||
      range.anchor.year !== anchor.year ||
      range.anchor.month !== anchor.month
    ) {
      return;
    }
    // Six month cards are in the DOM after the async range response; restore
    // scroll only now that the page has its full height.
    onContentReady?.("journal-future");
  }, [range, anchor.year, anchor.month, onContentReady]);

  const entriesById = new Map(snapshot.entries.map((entry) => [entry.id, entry]));
  const collectionNames = new Map(
    snapshot.collections.map((collection) => [collection.id, collection.name]),
  );
  const writable = snapshot.writable;
  const eventOptions = buildEventOptions(snapshot.entries, snapshot.collections);
  const controlsDisabled = busy || navBusy;

  async function navigateRange(direction: "prev" | "next" | "current") {
    if (controlsDisabled) return;
    setNavBusy(true);
    closePalette();
    try {
      const request =
        direction === "current"
          ? {
              anchor: monthFromDate(snapshot.today.date),
              offsetRanges: 0,
            }
          : {
              anchor,
              offsetRanges: direction === "prev" ? -1 : 1,
            };
      const view = await actions.loadFutureRange(request);
      setRange(view);
      setRangeError(null);
      onChangeAnchor(view.anchor);
    } catch (error: unknown) {
      setRangeError(errorText(error));
    } finally {
      setNavBusy(false);
    }
  }

  function openPalette(entry: JournalEntry, action: InlineAction) {
    togglePalette(entry, action, {
      referenceMonth: entryMonth(entry.location, anchor),
      viewMonth: anchor,
      viewDate: null,
      page: "future",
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

  async function submitForMonth(
    month: JournalMonth,
    input: RapidLogSubmission,
  ): Promise<boolean> {
    return actions.addFutureEntry(month, input);
  }

  function monthEntries(month: JournalMonth): JournalEntry[] {
    return snapshot.entries.filter(
      (entry) =>
        entry.location.kind === "future" &&
        entry.location.month.year === month.year &&
        entry.location.month.month === month.month,
    );
  }

  function renderCard(monthInfo: MonthInfoView, index: number) {
    const entries = monthEntries(monthInfo.month);
    const scope = futureDraftScope(monthInfo.month);
    const draft = drafts[scope] ?? EMPTY_RAPID_DRAFT;
    return (
      <section
        className="future-month-card"
        aria-label={`${monthInfo.title} 卡片`}
        key={monthInfo.iso}
      >
        <div className="future-month-header">
          <div className="future-month-heading-group">
            <span className="future-month-index" aria-hidden="true">
              {String(index + 1).padStart(2, "0")}
            </span>
            <h3 className="future-month-title">{monthInfo.title}</h3>
          </div>
          {entries.length > 0 ? (
            <span className="future-month-count">{entries.length} 条</span>
          ) : null}
        </div>
        {entries.length === 0 ? (
          <p className="hint empty-hint">这个月还没有安排。</p>
        ) : (
          <div className="entry-list">
            {entries.map((entry) => (
              <Fragment key={entry.id}>
                <JournalEntryRow
                  entry={entry}
                  nested={false}
                  writable={writable}
                  busy={busy}
                  entriesById={entriesById}
                  collectionNames={collectionNames}
                  onComplete={(id) => void completeEntry(id)}
                  onReopen={(id) => void reopenEntry(id)}
                  onCancel={(id) => void cancelEntry(id)}
                  onMigrate={() => openPalette(entry, "migrate")}
                  onPlan={() => openPalette(entry, "plan")}
                  onMove={() => openPalette(entry, "move")}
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
                      void pickDestination(
                        { kind: "daily", date },
                        palette.action,
                      )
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
            ))}
          </div>
        )}
        <RapidLogPanel
          pageDate={monthInfo.firstDay.date}
          draft={draft}
          onDraftChange={(patch) => onDraftChange(monthInfo.month, patch)}
          disabled={!writable}
          busy={busy}
          onSubmit={(input) => submitForMonth(monthInfo.month, input)}
          showKindSelector={false}
          showRecordDate={false}
          placeholder={`在 ${monthInfo.title} 记录…`}
          submitLabel="添加到本月"
          inputLabel={`在 ${monthInfo.title} 记录`}
          collections={snapshot.collections}
          eventOptions={eventOptions}
          onCreateCollection={actions.createCollectionForRapid}
        />
      </section>
    );
  }

  return (
    <section className="page future-page" aria-label="未来日志">
      <div className="page-heading">
        <span className="page-kicker" aria-hidden="true">
          THE FORWARD ALMANAC · 未来日程
        </span>
        <h2 className="page-title">未来日志</h2>
        <p className="page-legend">
          按月份安排将来的任务、事件和笔记；用「移到」可把到期的条目移入某天或月日志。
        </p>
      </div>

      <p className="range-title">
        {range ? range.rangeTitle : "正在载入未来日志…"}
      </p>

      <div className="range-nav" role="group" aria-label="未来月份范围">
        <button
          type="button"
          className="pill-button"
          disabled={controlsDisabled}
          onClick={() => void navigateRange("prev")}
        >
          ‹ 前六个月
        </button>
        <button
          type="button"
          className="pill-button"
          disabled={controlsDisabled}
          onClick={() => void navigateRange("current")}
        >
          回到本月
        </button>
        <button
          type="button"
          className="pill-button"
          disabled={controlsDisabled}
          onClick={() => void navigateRange("next")}
        >
          后六个月 ›
        </button>
      </div>

      {feedback ? (
        <p
          className={`feedback feedback-${feedback.tone}`}
          role={feedback.tone === "error" ? "alert" : "status"}
        >
          {feedback.text}
        </p>
      ) : null}

      {rangeError ? (
        <div className="inline-error" role="alert">
          <span>无法载入未来月份：{rangeError}</span>
          <button
            type="button"
            className="pill-button"
            onClick={() => setRangeReload((value) => value + 1)}
          >
            重试
          </button>
        </div>
      ) : null}

      {range ? (
        <div className="future-cards">
          {range.months.map((monthInfo, index) => renderCard(monthInfo, index))}
        </div>
      ) : !rangeError ? (
        <p className="hint" role="status">
          正在载入未来月份…
        </p>
      ) : null}
    </section>
  );
}
