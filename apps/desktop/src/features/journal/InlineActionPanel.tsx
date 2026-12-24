import { useState } from "react";
import type {
  JournalEntry,
  JournalMonth,
  TaskActionOptionsView,
} from "@desktodo/contracts";
import type { InlineAction } from "./types";

function paletteTitle(action: InlineAction, entry: JournalEntry): string {
  if (action === "migrate") return `迁移未完成任务：「${entry.text}」`;
  if (action === "plan") return `计划到未来日志：「${entry.text}」`;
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
  onCancel,
  onRetry,
  onPickDate,
  onPickMonthly,
  onPickFuture,
}: {
  entry: JournalEntry;
  action: InlineAction;
  options: TaskActionOptionsView | null;
  loading: boolean;
  error: string | null;
  disabled: boolean;
  busy: boolean;
  onCancel: () => void;
  onRetry: () => void;
  onPickDate: (date: string) => void;
  onPickMonthly: (month: JournalMonth) => void;
  onPickFuture: (month: JournalMonth) => void;
}) {
  const [pickedDate, setPickedDate] = useState<string | null>(null);
  const [pickedMonthIndex, setPickedMonthIndex] = useState<number | null>(null);
  const defaultMonthIndex = options && options.months.length > 1 ? 1 : 0;
  const targetDate = pickedDate ?? options?.defaultDate.date ?? "";
  const monthIndex = pickedMonthIndex ?? defaultMonthIndex;

  const controlsDisabled = disabled || busy;
  const title = paletteTitle(action, entry);
  const hint =
    action === "plan"
      ? "选择未来日志的月份；原记录标记为已计划（<）并保留链接。"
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
      className="inline-palette"
      role="group"
      aria-label={title}
      data-testid={`inline-palette-${entry.id}`}
    >
      <p className="palette-title">{title}</p>
      <p className="palette-hint">{hint}</p>

      {error ? (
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
