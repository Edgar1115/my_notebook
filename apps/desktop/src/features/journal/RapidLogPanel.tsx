import {
  useEffect,
  useRef,
  useState,
  type FormEvent,
  type KeyboardEvent,
  type RefObject,
} from "react";
import type { JournalEntryKind } from "@desktodo/contracts";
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
  disabled,
  busy,
  onSubmit,
}: {
  pageDate: string;
  disabled: boolean;
  busy: boolean;
  onSubmit: (input: RapidLogSubmission) => Promise<boolean>;
}) {
  const [kind, setKind] = useState<JournalEntryKind>("task");
  const [recordDate, setRecordDate] = useState(pageDate);
  const [draft, setDraft] = useState("");
  const compositionRef = useRef(false);

  useEffect(() => {
    setRecordDate(pageDate);
  }, [pageDate]);

  const controlsDisabled = disabled || busy;

  async function submitDraft() {
    if (controlsDisabled) return;
    const submitted = draft;
    const accepted = await onSubmit({
      kind,
      rawText: submitted,
      recordDate: kind === "note" ? null : recordDate || null,
    });
    if (accepted) {
      setDraft((current) => (current === submitted ? "" : current));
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

  return (
    <section className="rapid-panel" aria-label="快速记录">
      <div className="kind-row">
        <div className="kind-buttons" role="group" aria-label="条目类型">
          {KINDS.map((option) => (
            <button
              key={option.kind}
              type="button"
              className={`pill-button kind-button${kind === option.kind ? " active" : ""}`}
              aria-pressed={kind === option.kind}
              disabled={controlsDisabled}
              onClick={() => setKind(option.kind)}
            >
              {option.label}
            </button>
          ))}
        </div>
        <p className="kind-hint">{EXPLANATION[kind]}</p>
      </div>

      {kind !== "note" ? (
        <div className="record-date-row">
          <label htmlFor="rapid-record-date">记录日期</label>
          <input
            id="rapid-record-date"
            className="date-picker"
            type="date"
            aria-label="记录日期"
            value={recordDate}
            disabled={controlsDisabled}
            onChange={(event) => setRecordDate(event.target.value)}
          />
        </div>
      ) : null}

      <form className="rapid-form" onSubmit={handleFormSubmit} noValidate>
        <div className="rapid-input-bar">
          <input
            className="rapid-input"
            type="text"
            aria-label="快速记录内容"
            placeholder="写下一件事、事件或笔记…"
            value={draft}
            disabled={disabled}
            autoComplete="off"
            spellCheck={false}
            onChange={(event) => setDraft(event.target.value)}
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
            记录
          </button>
        </div>
      </form>
    </section>
  );
}
