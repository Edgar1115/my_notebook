import { useEffect, useRef, useState, type KeyboardEvent } from "react";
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

function isComposingKey(
  event: KeyboardEvent<HTMLInputElement>,
  compositionRef: React.RefObject<boolean>,
): boolean {
  return (
    compositionRef.current ||
    event.nativeEvent.isComposing === true ||
    event.nativeEvent.keyCode === 229 ||
    event.keyCode === 229
  );
}

function normalizeSingleLine(raw: string): string {
  return raw.split(/\s+/).filter(Boolean).join(" ");
}

export function JournalEntryRow({
  entry,
  nested,
  extraDetail,
  writable,
  busy,
  entriesById,
  collectionNames,
  onComplete,
  onReopen,
  onCancel,
  onMigrate,
  onPlan,
  onMove,
  onEdit,
  onCollections,
  onRemoveFromCollection,
  onDelete,
}: {
  entry: JournalEntry;
  nested: boolean;
  extraDetail?: string;
  writable: boolean;
  busy: boolean;
  entriesById: Map<string, JournalEntry>;
  collectionNames: Map<string, string>;
  onComplete?: (entryId: string) => void;
  onReopen?: (entryId: string) => void;
  onCancel?: (entryId: string) => void;
  onMigrate?: (entryId: string) => void;
  onPlan?: (entryId: string) => void;
  onMove?: (entryId: string) => void;
  onEdit?: (entryId: string, text: string) => Promise<boolean>;
  onCollections?: (entryId: string) => void;
  onRemoveFromCollection?: (entryId: string) => void;
  onDelete: (entryId: string) => void;
}) {
  const [confirmingDelete, setConfirmingDelete] = useState(false);
  const [editing, setEditing] = useState(false);
  const [draft, setDraft] = useState(entry.text);
  const [savingEdit, setSavingEdit] = useState(false);
  const editInputRef = useRef<HTMLInputElement>(null);
  const compositionRef = useRef(false);

  useEffect(() => {
    if (!writable || busy) {
      setConfirmingDelete(false);
    }
    if (!writable) {
      setEditing(false);
    }
  }, [writable, busy]);

  const disabled = !writable || busy;
  const isDone =
    entry.kind === "task" && (entry.state === "completed" || entry.state === "cancelled");
  const symbol = `${KIND_SYMBOL[entry.kind] ?? ""}${
    entry.kind === "task" ? (STATE_SIGNIFIER[entry.state] ?? "") : ""
  }`;
  const computedDetail = detailText(entry, entriesById, collectionNames);
  const detail = [extraDetail, computedDetail]
    .filter((part): part is string => Boolean(part))
    .join(" · ");
  // A record with migratedToId (or state migrated even when a target was
  // deleted) is migration history, not an active task. Its buttons must never
  // offer reopen/move/migrate actions that Rust would reject.
  const isMigrationHistory =
    Boolean(entry.migratedToId) || entry.state === "migrated";
  const isOpenTask =
    entry.kind === "task" && entry.state === "open" && !entry.migratedToId;
  const canReopen =
    entry.kind === "task" &&
    (entry.state === "completed" || entry.state === "cancelled") &&
    !entry.migratedToId;
  const canMove = Boolean(onMove) && !isMigrationHistory;

  function startEditing() {
    if (!onEdit || disabled) return;
    setDraft(entry.text);
    setEditing(true);
    setConfirmingDelete(false);
  }

  function cancelEditing() {
    setDraft(entry.text);
    setEditing(false);
  }

  async function saveEditing() {
    if (!onEdit || savingEdit) return;
    const normalized = normalizeSingleLine(draft);
    if (!normalized || normalized === entry.text) {
      cancelEditing();
      return;
    }
    setSavingEdit(true);
    try {
      const accepted = await onEdit(entry.id, draft);
      if (accepted) setEditing(false);
    } finally {
      setSavingEdit(false);
    }
  }

  return (
    <article
      className={`entry-row${nested ? " nested" : ""}`}
      data-testid={`entry-${entry.id}`}
      data-state={entry.state}
      data-kind={entry.kind}
    >
      <span
        className={`entry-symbol symbol-${entry.kind} state-${entry.state}`}
        aria-label="条目符号"
      >
        {symbol}
      </span>
      {editing ? (
        <div
          className="entry-edit"
          onBlur={(event) => {
            const next = event.relatedTarget as Node | null;
            if (next && event.currentTarget.contains(next)) return;
            void saveEditing();
          }}
        >
          <input
            ref={editInputRef}
            className="entry-edit-input"
            type="text"
            aria-label="编辑条目内容"
            value={draft}
            disabled={savingEdit || busy}
            autoComplete="off"
            spellCheck={false}
            autoFocus
            onChange={(event) => setDraft(event.target.value)}
            onCompositionStart={() => {
              compositionRef.current = true;
            }}
            onCompositionEnd={() => {
              compositionRef.current = false;
            }}
            onKeyDown={(event) => {
              if (isComposingKey(event, compositionRef)) return;
              if (event.key === "Enter") {
                event.preventDefault();
                void saveEditing();
              } else if (event.key === "Escape") {
                event.preventDefault();
                cancelEditing();
              }
            }}
          />
          <button
            type="button"
            className="pill-button entry-edit-button"
            aria-label="取消编辑"
            title="取消编辑"
            disabled={savingEdit}
            onMouseDown={(event) => event.preventDefault()}
            onClick={cancelEditing}
          >
            ×
          </button>
          <button
            type="button"
            className="pill-button prominent entry-edit-button"
            aria-label="保存编辑"
            title="保存编辑"
            disabled={savingEdit || busy}
            onMouseDown={(event) => event.preventDefault()}
            onClick={() => void saveEditing()}
          >
            ✓
          </button>
        </div>
      ) : (
        <button
          type="button"
          className={`entry-text entry-text-button${isDone ? " done" : ""}`}
          onClick={startEditing}
          disabled={!onEdit || disabled}
          title={onEdit ? "编辑条目内容" : undefined}
        >
          {entry.text}
        </button>
      )}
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
      ) : editing ? null : (
        <div className="entry-actions">
          {isOpenTask && onComplete ? (
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() => onComplete(entry.id)}
            >
              完成
            </button>
          ) : null}
          {isOpenTask && onCancel ? (
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() => onCancel(entry.id)}
            >
              取消
            </button>
          ) : null}
          {isOpenTask && onMigrate ? (
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() => onMigrate(entry.id)}
            >
              迁移
            </button>
          ) : null}
          {isOpenTask && onPlan ? (
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() => onPlan(entry.id)}
            >
              计划
            </button>
          ) : null}
          {canReopen && onReopen ? (
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() => onReopen(entry.id)}
            >
              {entry.state === "cancelled" ? "恢复" : "重开"}
            </button>
          ) : null}
          {canMove ? (
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() => onMove?.(entry.id)}
            >
              移到
            </button>
          ) : null}
          {onCollections ? (
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() => onCollections(entry.id)}
            >
              合集
            </button>
          ) : null}
          {onRemoveFromCollection ? (
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() => onRemoveFromCollection(entry.id)}
            >
              移出合集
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
