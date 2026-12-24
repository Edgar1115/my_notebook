import {
  useRef,
  type FormEvent,
  type KeyboardEvent,
  type RefObject,
} from "react";
import type { JournalEntryKind } from "@desktodo/contracts";
import type { RapidDraft } from "../../app/uiState";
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
}) {
  const compositionRef = useRef(false);
  const controlsDisabled = disabled || busy;
  const recordDateValue = draft.recordDate || pageDate;
  const kind = showKindSelector ? draft.kind : "task";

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
    });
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

  return (
    <section className="rapid-panel" aria-label="快速记录">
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
          <input
            id="rapid-record-date"
            className="date-picker"
            type="date"
            aria-label="记录日期"
            value={recordDateValue}
            disabled={controlsDisabled}
            onChange={(event) => onDraftChange({ recordDate: event.target.value })}
          />
        </div>
      ) : null}

      <form className="rapid-form" onSubmit={handleFormSubmit} noValidate>
        <div className="rapid-input-bar">
          <input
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
