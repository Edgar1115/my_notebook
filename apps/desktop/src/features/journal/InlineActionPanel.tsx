import { useEffect, useRef, useState } from "react";
import type {
  JournalCollection,
  JournalEntry,
  JournalMonth,
  TaskActionOptionsView,
} from "@desktodo/contracts";
import type { CollectionEditDraft } from "../../app/uiState";
import type { InlineAction } from "./types";

function paletteTitle(action: InlineAction, entry: JournalEntry): string {
  if (action === "migrate") return `迁移未完成任务：「${entry.text}」`;
  if (action === "plan") return `计划到未来日志：「${entry.text}」`;
  if (action === "collections") return `加入或移出合集：「${entry.text}」`;
  return `移动记录：「${entry.text}」`;
}

export function InlineActionPanel({
  entry,
  action,
  options,
  loading,
  error,
  disabled,
  busy,
  collections = [],
  collectionDraft = null,
  onBeginCollectionEdit,
  onChangeCollectionEdit,
  onCancelCollectionEdit,
  onReloadCollectionEdit,
  onCancel,
  onRetry,
  onPickDate,
  onPickMonthly,
  onPickFuture,
  onCompleteCollections,
}: {
  entry: JournalEntry;
  action: InlineAction;
  options: TaskActionOptionsView | null;
  loading: boolean;
  error: string | null;
  disabled: boolean;
  busy: boolean;
  collections?: JournalCollection[];
  collectionDraft?: CollectionEditDraft | null;
  onBeginCollectionEdit?: () => void;
  onChangeCollectionEdit?: (collectionIds: string[]) => void;
  onCancelCollectionEdit?: () => void;
  onReloadCollectionEdit?: () => void;
  onCancel: () => void;
  onRetry: () => void;
  onPickDate: (date: string) => void;
  onPickMonthly: (month: JournalMonth) => void;
  onPickFuture: (month: JournalMonth) => void;
  onCompleteCollections?: (collectionIds: string[]) => void | Promise<void>;
}) {
  const [pickedDate, setPickedDate] = useState<string | null>(null);
  const [pickedMonthIndex, setPickedMonthIndex] = useState<number | null>(null);
  const ownerCollectionId =
    entry.location.kind === "collection"
      ? entry.location.collectionId
      : null;
  const activeCollections = collections.filter(
    (collection) =>
      !collection.isArchived && collection.id !== ownerCollectionId,
  );
  const activeCollectionIds = new Set(activeCollections.map((collection) => collection.id));
  const fallbackSelected = entry.collectionIds.filter((id) =>
    activeCollectionIds.has(id),
  );
  const selectedCollections = (
    collectionDraft ? collectionDraft.selectedCollectionIds : fallbackSelected
  ).filter((id) => activeCollectionIds.has(id));
  const panelRef = useRef<HTMLElement>(null);
  const completingRef = useRef(false);
  const beginRef = useRef(onBeginCollectionEdit);
  beginRef.current = onBeginCollectionEdit;

  useEffect(() => {
    if (action === "collections") {
      beginRef.current?.();
    }
  }, [action, entry.id]);

  async function completeCollectionEdit() {
    if (!onCompleteCollections || completingRef.current) return;
    completingRef.current = true;
    try {
      await onCompleteCollections(selectedCollections);
    } finally {
      completingRef.current = false;
    }
  }
  const completeRef = useRef(completeCollectionEdit);
  completeRef.current = completeCollectionEdit;

  useEffect(() => {
    if (action !== "collections") return;
    const handleOutside = (event: MouseEvent) => {
      const panel = panelRef.current;
      if (!panel) return;
      const target = event.target as Node | null;
      if (target && panel.contains(target)) return;
      void completeRef.current();
    };
    document.addEventListener("mousedown", handleOutside);
    return () => document.removeEventListener("mousedown", handleOutside);
  }, [action]);
  const defaultMonthIndex = options && options.months.length > 1 ? 1 : 0;
  const targetDate = pickedDate ?? options?.defaultDate.date ?? "";
  const monthIndex = pickedMonthIndex ?? defaultMonthIndex;

  const controlsDisabled = disabled || busy;
  const title = paletteTitle(action, entry);
  const hint =
    action === "plan"
      ? "选择未来日志的月份；原记录标记为已计划（<）并保留链接。"
      : action === "collections"
        ? "点击合集勾选或取消；点击「完成」或框外保存本次合集编辑。合集仅引用同一条记录，不会复制内容。"
        : "选择目标日期，或按月份归入月日志 / 未来日志。";
  const dateButtonLabel =
    action === "move" ? "移到所选日期" : "迁移到所选日期";
  const monthlyButtonLabel =
    action === "move" ? "移到该月月日志" : "迁移到该月月日志";
  const futureButtonLabel =
    action === "plan"
      ? "计划到未来日志"
      : action === "move"
        ? "移到该月未来日志"
        : "迁移到该月未来日志";
  const selectedMonth = options?.months[monthIndex]?.month ?? null;

  return (
    <section
      ref={panelRef}
      className="inline-palette"
      role="group"
      aria-label={title}
      data-testid={`inline-palette-${entry.id}`}
    >
      <p className="palette-title">{title}</p>
      <p className="palette-hint">{hint}</p>

      {action === "collections" ? (
        <>
          {collectionDraft?.conflict ? (
            <div className="edit-conflict" role="alert">
              <p className="edit-conflict-text">{collectionDraft.conflict}</p>
              <div className="edit-conflict-actions">
                <button
                  type="button"
                  className="pill-button"
                  disabled={busy}
                  onClick={() => void onReloadCollectionEdit?.()}
                >
                  重新载入
                </button>
                <button
                  type="button"
                  className="pill-button prominent"
                  disabled={controlsDisabled}
                  onClick={() => void completeCollectionEdit()}
                >
                  重试
                </button>
              </div>
            </div>
          ) : null}
          {activeCollections.length === 0 ? (
            <p className="palette-status">还没有合集，请到「合集」标签创建。</p>
          ) : (
            <div className="palette-collection-list" role="group" aria-label="选择合集">
              {activeCollections.map((collection) => {
                const selected = selectedCollections.includes(collection.id);
                return (
                  <button
                    key={collection.id}
                    type="button"
                    className={`pill-button palette-collection-button${selected ? " active" : ""}`}
                    aria-pressed={selected}
                    disabled={controlsDisabled}
                    onClick={() => {
                      const next = selected
                        ? selectedCollections.filter((id) => id !== collection.id)
                        : [...selectedCollections, collection.id];
                      if (!collectionDraft) onBeginCollectionEdit?.();
                      onChangeCollectionEdit?.(next);
                    }}
                  >
                    {selected ? `✓ ${collection.name}` : collection.name}
                  </button>
                );
              })}
            </div>
          )}
          <div className="palette-actions">
            <button
              type="button"
              className="pill-button prominent"
              disabled={controlsDisabled}
              onClick={() => void completeCollectionEdit()}
            >
              完成
            </button>
            <button
              type="button"
              className="pill-button"
              disabled={busy}
              onClick={() => {
                onCancelCollectionEdit?.();
                onCancel();
              }}
            >
              取消
            </button>
          </div>
        </>
      ) : error ? (
        <>
          <p className="palette-error" role="alert">
            无法载入目标选项：{error}
          </p>
          <div className="palette-actions">
            <button type="button" className="pill-button" onClick={onRetry}>
              重试
            </button>
            <button type="button" className="pill-button" onClick={onCancel}>
              取消
            </button>
          </div>
        </>
      ) : loading || !options ? (
        <>
          <p className="palette-status" role="status">
            正在载入目标选项…
          </p>
          <div className="palette-actions">
            <button type="button" className="pill-button" onClick={onCancel}>
              取消
            </button>
          </div>
        </>
      ) : (
        <>
          {action !== "plan" ? (
            <div className="palette-date-row">
              <input
                className="date-picker"
                type="date"
                aria-label="目标日期"
                value={targetDate}
                disabled={controlsDisabled}
                onChange={(event) => setPickedDate(event.target.value)}
              />
              <button
                type="button"
                className="pill-button"
                disabled={controlsDisabled || !targetDate}
                onClick={() => onPickDate(targetDate)}
              >
                {dateButtonLabel}
              </button>
            </div>
          ) : null}

          <div className="palette-month-row">
            <label className="palette-label" htmlFor={`palette-month-${entry.id}`}>
              目标月份
            </label>
            <select
              id={`palette-month-${entry.id}`}
              className="date-picker palette-select"
              aria-label="目标月份"
              value={String(monthIndex)}
              disabled={controlsDisabled}
              onChange={(event) => setPickedMonthIndex(Number(event.target.value))}
            >
              {options.months.map((item, index) => (
                <option key={item.iso} value={String(index)}>
                  {item.title}
                </option>
              ))}
            </select>
          </div>

          <div className="palette-actions">
            {action !== "plan" ? (
              <button
                type="button"
                className="pill-button"
                disabled={controlsDisabled || !selectedMonth}
                onClick={() => selectedMonth && onPickMonthly(selectedMonth)}
              >
                {monthlyButtonLabel}
              </button>
            ) : null}
            <button
              type="button"
              className="pill-button prominent"
              disabled={controlsDisabled || !selectedMonth}
              onClick={() => selectedMonth && onPickFuture(selectedMonth)}
            >
              {futureButtonLabel}
            </button>
            <button
              type="button"
              className="pill-button"
              disabled={busy}
              onClick={onCancel}
            >
              取消
            </button>
          </div>
        </>
      )}
    </section>
  );
}
