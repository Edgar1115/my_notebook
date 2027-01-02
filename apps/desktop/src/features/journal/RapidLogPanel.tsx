import {
  useEffect,
  useId,
  useRef,
  useState,
  type FormEvent,
  type KeyboardEvent,
  type RefObject,
} from "react";
import type { JournalCollection, JournalEntryKind } from "@desktodo/contracts";
import { EditorialDatePicker } from "../../app/EditorialDatePicker";
import { EditorialSelect, type EditorialSelectOption } from "../../app/EditorialSelect";
import type { RapidDraft } from "../../app/uiState";
import type { EventOption } from "./eventOptions";
import type { RapidLogSubmission } from "./types";

const KINDS: { kind: JournalEntryKind; label: string }[] = [
  { kind: "task", label: "• 任务" },
  { kind: "event", label: "○ 事件" },
  { kind: "note", label: "– 笔记" },
];

const EXPLANATION: Record<JournalEntryKind, string> = {
  task: "任务：要做的事，可完成、取消、迁移或计划",
  event: "事件：安排在特定日期发生，任务可归其下",
  note: "笔记：想法或信息，只记录，不追踪完成",
};

function isComposingKey(
  event: KeyboardEvent<HTMLInputElement>,
  compositionRef: RefObject<boolean>,
): boolean {
  return (
    compositionRef.current ||
    event.nativeEvent.isComposing === true ||
    event.nativeEvent.keyCode === 229 ||
    event.keyCode === 229
  );
}

export function RapidLogPanel({
  pageDate,
  draft,
  onDraftChange,
  disabled,
  busy,
  onSubmit,
  showKindSelector = true,
  showRecordDate = true,
  placeholder = "写下一件事、事件或笔记…",
  submitLabel = "记录",
  inputLabel = "快速记录内容",
  collections = [],
  eventOptions = [],
  excludeCollectionId = null,
  onCreateCollection,
  focusSignal,
}: {
  pageDate: string;
  draft: RapidDraft;
  onDraftChange: (patch: Partial<RapidDraft>) => void;
  disabled: boolean;
  busy: boolean;
  onSubmit: (input: RapidLogSubmission) => Promise<boolean>;
  showKindSelector?: boolean;
  showRecordDate?: boolean;
  placeholder?: string;
  submitLabel?: string;
  inputLabel?: string;
  collections?: JournalCollection[];
  eventOptions?: EventOption[];
  excludeCollectionId?: string | null;
  onCreateCollection?: (
    name: string,
  ) => Promise<{ collectionId?: string; error?: string }>;
  focusSignal?: number;
}) {
  const compositionRef = useRef(false);
  const inputRef = useRef<HTMLInputElement>(null);
  const collectionSelectId = useId();
  const eventSelectId = useId();
  const [creatingCollection, setCreatingCollection] = useState(false);
  const [newCollectionName, setNewCollectionName] = useState("");
  const [createError, setCreateError] = useState<string | null>(null);
  const [creatingBusy, setCreatingBusy] = useState(false);
  const controlsDisabled = disabled || busy || creatingBusy;
  const recordDateValue = draft.recordDate || pageDate;
  const kind = showKindSelector ? draft.kind : "task";
  const selectableCollections = collections.filter(
    (collection) =>
      !collection.isArchived && collection.id !== excludeCollectionId,
  );
  const selectedCollectionId = selectableCollections.some(
    (collection) => collection.id === draft.collectionId,
  )
    ? draft.collectionId
    : null;
  const selectedEventId =
    kind === "task" &&
    eventOptions.some((option) => option.id === draft.eventId)
      ? draft.eventId
      : null;
  const collectionOptions: EditorialSelectOption[] = [
    { value: "", label: "不加入合集" },
    ...selectableCollections.map((collection) => ({
      value: collection.id,
      label: collection.name,
    })),
    ...(onCreateCollection
      ? [{ value: "__create__", label: "＋ 新建合集", tone: "create" as const }]
      : []),
  ];
  const eventSelectOptions: EditorialSelectOption[] = [
    { value: "", label: "不归属事件" },
    ...eventOptions.map((option) => ({
      value: option.id,
      label: option.title,
    })),
  ];

  useEffect(() => {
    if (focusSignal === undefined || focusSignal <= 0) return;
    const input = inputRef.current;
    if (!input || input.disabled) return;
    input.focus();
    input.scrollIntoView?.({ block: "nearest" });
  }, [focusSignal]);

  async function submitDraft() {
    if (controlsDisabled) return;
    const submitted = draft.text;
    await onSubmit({
      kind,
      rawText: submitted,
      recordDate:
        showRecordDate && kind !== "note"
          ? draft.recordDate || pageDate || null
          : null,
      collectionIds: selectedCollectionId ? [selectedCollectionId] : [],
      eventId: kind === "task" ? selectedEventId : null,
    });
  }

  async function createCollection(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (creatingBusy || disabled) return;
    if (!onCreateCollection) {
      setCreateError("无法创建合集");
      return;
    }
    setCreatingBusy(true);
    setCreateError(null);
    try {
      const result = await onCreateCollection(newCollectionName);
      if (result.collectionId) {
        onDraftChange({ collectionId: result.collectionId });
        setCreatingCollection(false);
        setNewCollectionName("");
        setCreateError(null);
      } else {
        setCreateError(result.error ?? "创建合集失败");
      }
    } catch (error: unknown) {
      setCreateError(error instanceof Error ? error.message : String(error));
    } finally {
      setCreatingBusy(false);
    }
  }

  function handleFormSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (compositionRef.current) return;
    void submitDraft();
  }

  function handleInputKeyDown(event: KeyboardEvent<HTMLInputElement>) {
    if (event.key !== "Enter") return;
    if (isComposingKey(event, compositionRef)) return;
    event.preventDefault();
    void submitDraft();
  }

  function handleCollectionSelect(value: string) {
    if (value === "__create__") {
      setCreatingCollection(true);
      setNewCollectionName("");
      setCreateError(null);
      return;
    }
    setCreatingCollection(false);
    setCreateError(null);
    onDraftChange({ collectionId: value || null });
  }

  return (
    <section className="rapid-panel" aria-label="快速记录">
      <p className="rapid-kicker" aria-hidden="true">
        <span>速记栏</span>
        <span>QUICK DESK</span>
      </p>
      {showKindSelector ? (
        <div className="kind-row">
          <div className="kind-buttons" role="group" aria-label="条目类型">
            {KINDS.map((option) => (
              <button
                key={option.kind}
                type="button"
                className={`pill-button kind-button${kind === option.kind ? " active" : ""}`}
                aria-pressed={kind === option.kind}
                disabled={controlsDisabled}
                onClick={() => onDraftChange({ kind: option.kind })}
              >
                {option.label}
              </button>
            ))}
          </div>
          <p className="kind-hint">{EXPLANATION[kind]}</p>
        </div>
      ) : null}

      {showRecordDate && kind !== "note" ? (
        <div className="record-date-row">
          <label htmlFor="rapid-record-date">记录日期</label>
          <EditorialDatePicker
            id="rapid-record-date"
            label="记录日期"
            value={recordDateValue}
            disabled={controlsDisabled}
            onChange={(value) => onDraftChange({ recordDate: value })}
          />
        </div>
      ) : null}

      <div className="rapid-picker-row">
        <div className="rapid-picker">
          <label htmlFor={collectionSelectId}>合集</label>
          <EditorialSelect
            id={collectionSelectId}
            label="条目合集"
            menuHeading="合集索引 · COLLECTIONS"
            value={
              creatingCollection
                ? "__create__"
                : (selectedCollectionId ?? "")
            }
            options={collectionOptions}
            disabled={controlsDisabled}
            onChange={handleCollectionSelect}
          />
        </div>
        {kind === "task" ? (
          <div className="rapid-picker">
            <label htmlFor={eventSelectId}>归属事件</label>
            <EditorialSelect
              id={eventSelectId}
              label="归属事件"
              menuHeading="事件索引 · EVENTS"
              value={selectedEventId ?? ""}
              options={eventSelectOptions}
              disabled={controlsDisabled}
              onChange={(value) =>
                onDraftChange({ eventId: value || null })
              }
            />
          </div>
        ) : null}
      </div>

      {creatingCollection ? (
        <form
          className="inline-collection-creator"
          aria-label="新建合集"
          onSubmit={(event) => void createCollection(event)}
          noValidate
        >
          <div className="rapid-input-bar">
            <input
              className="rapid-input"
              type="text"
              aria-label="新合集名称"
              placeholder="新合集名称"
              value={newCollectionName}
              disabled={creatingBusy || disabled}
              autoFocus
              autoComplete="off"
              spellCheck={false}
              onChange={(event) => {
                setNewCollectionName(event.target.value);
                setCreateError(null);
              }}
            />
            <button
              type="submit"
              className="pill-button prominent"
              disabled={creatingBusy || disabled}
            >
              创建
            </button>
            <button
              type="button"
              className="pill-button"
              disabled={creatingBusy}
              onClick={() => {
                setCreatingCollection(false);
                setNewCollectionName("");
                setCreateError(null);
              }}
            >
              取消
            </button>
          </div>
          {createError ? (
            <p className="inline-error" role="alert">
              {createError}
            </p>
          ) : null}
        </form>
      ) : null}

      <form className="rapid-form" onSubmit={handleFormSubmit} noValidate>
        <div className="rapid-input-bar">
          <input
            ref={inputRef}
            className="rapid-input"
            type="text"
            aria-label={inputLabel}
            placeholder={placeholder}
            value={draft.text}
            disabled={disabled}
            autoComplete="off"
            spellCheck={false}
            onChange={(event) => onDraftChange({ text: event.target.value })}
            onCompositionStart={() => {
              compositionRef.current = true;
            }}
            onCompositionEnd={() => {
              compositionRef.current = false;
            }}
            onKeyDown={handleInputKeyDown}
          />
          <button
            type="submit"
            className="pill-button prominent submit-button"
            disabled={controlsDisabled}
          >
            {submitLabel}
          </button>
        </div>
      </form>
    </section>
  );
}
