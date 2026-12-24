import { useEffect, useState } from "react";
import type { JournalEntry, JournalEntryLocation } from "@desktodo/contracts";

const KIND_SYMBOL: Record<string, string> = {
  task: "•",
  event: "○",
  note: "–",
};

const STATE_SIGNIFIER: Record<string, string> = {
  open: "",
  completed: "×",
  cancelled: "~",
  migrated: ">",
  scheduled: "<",
};

function shortLocation(
  location: JournalEntryLocation,
  collectionNames: Map<string, string>,
): string {
  switch (location.kind) {
    case "daily":
      return "日记";
    case "monthly":
      return `${location.month.year}年${location.month.month}月月志`;
    case "future":
      return `${location.month.year}年${location.month.month}月未来志`;
    case "collection":
      return `合集「${collectionNames.get(location.collectionId) ?? "已删除"}」`;
  }
}

function locationTitle(
  location: JournalEntryLocation,
  collectionNames: Map<string, string>,
): string {
  switch (location.kind) {
    case "daily":
      return `日记（${location.date}）`;
    case "monthly":
      return `月日志（${location.month.year}年${location.month.month}月）`;
    case "future":
      return `未来日志（${location.month.year}年${location.month.month}月）`;
    case "collection":
      return `合集「${collectionNames.get(location.collectionId) ?? "已删除"}」`;
  }
}

function detailText(
  entry: JournalEntry,
  entriesById: Map<string, JournalEntry>,
  collectionNames: Map<string, string>,
): string {
  const parts: string[] = [];
  const collectionLinks = entry.collectionIds
    .map((id) => collectionNames.get(id))
    .filter((name): name is string => Boolean(name));
  if (collectionLinks.length > 0) {
    parts.push(`合集：${collectionLinks.join("、")}`);
  }
  if (entry.kind === "task" && entry.eventId) {
    const parentEvent = entriesById.get(entry.eventId);
    if (parentEvent?.kind === "event") {
      parts.push(`归属事件：○ ${parentEvent.text}`);
    }
  }
  if (entry.kind === "event") {
    const nestedTasks = [...entriesById.values()].filter(
      (other) =>
        other.kind === "task" &&
        other.eventId === entry.id &&
        other.state !== "cancelled" &&
        other.state !== "migrated" &&
        other.state !== "scheduled",
    );
    if (nestedTasks.length > 0) {
      const summary = nestedTasks
        .map((task) => {
          const symbol = `${KIND_SYMBOL[task.kind] ?? ""}${STATE_SIGNIFIER[task.state] ?? ""}`;
          return task.state === "completed" || task.state === "cancelled"
            ? `${symbol} ${task.text}（${task.state === "completed" ? "已完成" : "已取消"}）`
            : `${symbol} ${task.text}`;
        })
        .join("、");
      parts.push(`归属任务（${nestedTasks.length}）：${summary}`);
    }
  }
  if (entry.migratedFromId) {
    const source = entriesById.get(entry.migratedFromId);
    if (source) {
      parts.push(`来自 ${locationTitle(source.location, collectionNames)}`);
    }
  }
  if (entry.migratedToId) {
    const target = entriesById.get(entry.migratedToId);
    if (target) {
      parts.push(`已迁移到 ${locationTitle(target.location, collectionNames)}`);
    }
  }
  if (entry.legacyDetail) {
    parts.push(`旧版记录：${entry.legacyDetail.summary}`);
  }
  return parts.join(" · ");
}

export function JournalEntryRow({
  entry,
  nested,
  writable,
  busy,
  entriesById,
  collectionNames,
  onToggle,
  onDelete,
}: {
  entry: JournalEntry;
  nested: boolean;
  writable: boolean;
  busy: boolean;
  entriesById: Map<string, JournalEntry>;
  collectionNames: Map<string, string>;
  onToggle: (entryId: string) => void;
  onDelete: (entryId: string) => void;
}) {
  const [confirmingDelete, setConfirmingDelete] = useState(false);

  useEffect(() => {
    if (!writable) setConfirmingDelete(false);
  }, [writable]);

  const disabled = !writable || busy;
  const isDone =
    entry.kind === "task" && (entry.state === "completed" || entry.state === "cancelled");
  const symbol = `${KIND_SYMBOL[entry.kind] ?? ""}${
    entry.kind === "task" ? (STATE_SIGNIFIER[entry.state] ?? "") : ""
  }`;
  const detail = detailText(entry, entriesById, collectionNames);

  return (
    <article
      className={`entry-row${nested ? " nested" : ""}`}
      data-testid={`entry-${entry.id}`}
    >
      <span
        className={`entry-symbol symbol-${entry.kind} state-${entry.state}`}
        aria-label="条目符号"
      >
        {symbol}
      </span>
      <p className={`entry-text${isDone ? " done" : ""}`}>{entry.text}</p>
      {detail ? <p className="entry-detail">{detail}</p> : null}

      {confirmingDelete ? (
        <div className="delete-confirm" role="group" aria-label="确认删除">
          <p className="delete-confirm-title">删除这条记录？</p>
          <p className="delete-confirm-detail">
            「{entry.text}」删除后无法恢复。
          </p>
          <div className="delete-confirm-actions">
            <button
              type="button"
              className="pill-button"
              onClick={() => setConfirmingDelete(false)}
            >
              取消
            </button>
            <button
              type="button"
              className="pill-button prominent danger-button"
              disabled={disabled}
              onClick={() => {
                setConfirmingDelete(false);
                onDelete(entry.id);
              }}
            >
              删除
            </button>
          </div>
        </div>
      ) : (
        <div className="entry-actions">
          {entry.kind === "task" && entry.state === "open" ? (
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() => onToggle(entry.id)}
            >
              完成
            </button>
          ) : null}
          {entry.kind === "task" && entry.state === "completed" ? (
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() => onToggle(entry.id)}
            >
              重开
            </button>
          ) : null}
          <button
            type="button"
            className="pill-button delete-button"
            disabled={disabled}
            onClick={() => setConfirmingDelete(true)}
          >
            删除
          </button>
        </div>
      )}
    </article>
  );
}
