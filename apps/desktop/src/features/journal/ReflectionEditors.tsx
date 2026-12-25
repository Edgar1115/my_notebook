import { useEffect, useRef, useState } from "react";
import type { JournalMonth } from "@desktodo/contracts";
import type {
  DailyReflectionDraft,
  MonthlyReflectionDraft,
} from "../../app/uiState";
import type { ReflectionSaveResult } from "./types";

interface Status {
  tone: "info" | "error";
  text: string;
}

function failureStatus(message: string): Status {
  return {
    tone: "error",
    text: message.includes("草稿已保留")
      ? message
      : `${message}；草稿已保留，可重试或放弃草稿`,
  };
}

function StatusLine({ status }: { status: Status | null }) {
  if (!status) return null;
  return (
    <p
      className={`feedback feedback-${status.tone} reflection-status`}
      role={status.tone === "error" ? "alert" : "status"}
    >
      {status.text}
    </p>
  );
}

function ConflictBox({
  conflict,
  disabled,
  retryDisabled,
  onReload,
  onRetry,
}: {
  conflict: string;
  disabled: boolean;
  retryDisabled: boolean;
  onReload: () => void;
  onRetry: () => void;
}) {
  return (
    <div className="edit-conflict" role="alert">
      <p className="edit-conflict-text">{conflict}</p>
      <div className="edit-conflict-actions">
        <button
          type="button"
          className="pill-button"
          disabled={disabled}
          onClick={onReload}
        >
          重新载入
        </button>
        <button
          type="button"
          className="pill-button prominent"
          disabled={retryDisabled}
          onClick={onRetry}
        >
          重试
        </button>
      </div>
    </div>
  );
}

export function DailyReflectionEditor({
  date,
  savedText,
  draft,
  writable,
  busy,
  writeProtectionTitle,
  onChange,
  onClearDraft,
  onSave,
  onReload,
}: {
  date: string;
  savedText: string;
  draft: DailyReflectionDraft | undefined;
  writable: boolean;
  busy: boolean;
  writeProtectionTitle?: string | null;
  onChange: (text: string) => void;
  onClearDraft: () => void;
  onSave: (text: string) => Promise<ReflectionSaveResult>;
  onReload: () => Promise<boolean>;
}) {
  const dirty = draft !== undefined && draft.text !== savedText;
  const value = draft?.text ?? savedText;
  const [status, setStatus] = useState<Status | null>(() =>
    dirty ? { tone: "info", text: "有未保存草稿" } : null,
  );
  const [saving, setSaving] = useState(false);
  const [reloading, setReloading] = useState(false);
  const previousDateRef = useRef(date);
  const draftRef = useRef(draft);
  draftRef.current = draft;
  const savedRef = useRef(savedText);
  savedRef.current = savedText;

  useEffect(() => {
    if (previousDateRef.current === date) return;
    previousDateRef.current = date;
    const current = draftRef.current;
    setStatus(
      current !== undefined && current.text !== savedRef.current
        ? { tone: "info", text: "已恢复未保存草稿" }
        : null,
    );
  }, [date]);

  async function save() {
    if (saving || reloading) return;
    if (!writable) {
      setStatus({
        tone: "error",
        text: writeProtectionTitle ?? "数据写保护中，无法保存反思",
      });
      return;
    }
    if (busy) return;
    const current = draftRef.current;
    if (!current) {
      setStatus({ tone: "info", text: "内容未更改" });
      return;
    }
    if (!dirty || current.text === savedText) {
      onClearDraft();
      setStatus({ tone: "info", text: "内容未更改" });
      return;
    }
    setSaving(true);
    try {
      const result = await onSave(current.text);
      if (result.outcome === "failed") {
        if (result.conflict) {
          // The conflict box renders the Rust message and reload/retry actions.
          setStatus(null);
        } else {
          setStatus(failureStatus(result.message ?? "保存失败"));
        }
      } else if (result.outcome === "unchanged") {
        setStatus({ tone: "info", text: "内容未更改" });
      } else {
        setStatus({ tone: "info", text: "已保存" });
      }
    } finally {
      setSaving(false);
    }
  }

  async function reload() {
    if (saving || reloading || busy) return;
    setReloading(true);
    try {
      const loaded = await onReload();
      if (loaded) {
        setStatus({
          tone: "info",
          text: "已重新载入最新内容，草稿已保留，可重试保存",
        });
      }
    } finally {
      setReloading(false);
    }
  }

  function discard() {
    if (saving || reloading) return;
    onClearDraft();
    setStatus({
      tone: "info",
      text: savedText.length === 0 ? "已放弃草稿" : "已恢复为已保存内容",
    });
  }

  const actionsDisabled = busy || saving || reloading;

  return (
    <section className="reflection-editor" aria-label="日反思">
      <h3 className="section-label">日反思</h3>
      <p className="hint">今天的感受、卡点或值得记住的事</p>
      <textarea
        className="reflection-textarea"
        aria-label="日反思正文"
        placeholder="今天的感受、卡点或值得记住的事"
        value={value}
        disabled={!writable}
        rows={4}
        onChange={(event) => {
          onChange(event.target.value);
          setStatus(null);
        }}
      />
      <div className="reflection-actions">
        <button
          type="button"
          className="pill-button prominent"
          disabled={!writable || actionsDisabled}
          onClick={() => void save()}
        >
          保存反思
        </button>
        <button
          type="button"
          className="pill-button"
          disabled={saving || reloading}
          onClick={discard}
        >
          放弃草稿
        </button>
      </div>
      {draft?.conflict ? (
        <ConflictBox
          conflict={draft.conflict}
          disabled={actionsDisabled}
          retryDisabled={!writable || actionsDisabled}
          onReload={() => void reload()}
          onRetry={() => void save()}
        />
      ) : null}
      <StatusLine status={status} />
    </section>
  );
}

export function MonthlyReflectionEditor({
  month,
  savedReview,
  savedNextFocus,
  draft,
  hasLegacyDetail,
  writable,
  busy,
  writeProtectionTitle,
  onChange,
  onClearDraft,
  onSave,
  onReload,
}: {
  month: JournalMonth;
  savedReview: string;
  savedNextFocus: string;
  draft: MonthlyReflectionDraft | undefined;
  hasLegacyDetail: boolean;
  writable: boolean;
  busy: boolean;
  writeProtectionTitle?: string | null;
  onChange: (patch: { review?: string; nextFocus?: string }) => void;
  onClearDraft: () => void;
  onSave: (review: string, nextFocus: string) => Promise<ReflectionSaveResult>;
  onReload: () => Promise<boolean>;
}) {
  const review = draft?.review ?? savedReview;
  const nextFocus = draft?.nextFocus ?? savedNextFocus;
  const dirty =
    draft !== undefined &&
    (draft.review !== savedReview || draft.nextFocus !== savedNextFocus);
  const monthKey = `${month.year}-${month.month}`;
  const [status, setStatus] = useState<Status | null>(() =>
    dirty ? { tone: "info", text: "有未保存草稿" } : null,
  );
  const [saving, setSaving] = useState(false);
  const [reloading, setReloading] = useState(false);
  const previousMonthRef = useRef(monthKey);
  const draftRef = useRef(draft);
  draftRef.current = draft;
  const savedRef = useRef({ savedReview, savedNextFocus });
  savedRef.current = { savedReview, savedNextFocus };

  useEffect(() => {
    if (previousMonthRef.current === monthKey) return;
    previousMonthRef.current = monthKey;
    const current = draftRef.current;
    setStatus(
      current !== undefined &&
        (current.review !== savedRef.current.savedReview ||
          current.nextFocus !== savedRef.current.savedNextFocus)
        ? { tone: "info", text: "已恢复未保存草稿" }
        : null,
    );
  }, [monthKey]);

  async function save() {
    if (saving || reloading) return;
    if (!writable) {
      setStatus({
        tone: "error",
        text: writeProtectionTitle ?? "数据写保护中，无法保存反思",
      });
      return;
    }
    if (busy) return;
    const current = draftRef.current;
    if (!current) {
      setStatus({ tone: "info", text: "内容未更改" });
      return;
    }
    if (
      !dirty ||
      (current.review === savedReview && current.nextFocus === savedNextFocus)
    ) {
      onClearDraft();
      setStatus({ tone: "info", text: "内容未更改" });
      return;
    }
    setSaving(true);
    try {
      const result = await onSave(current.review, current.nextFocus);
      if (result.outcome === "failed") {
        if (result.conflict) {
          setStatus(null);
        } else {
          setStatus(failureStatus(result.message ?? "保存失败"));
        }
      } else if (result.outcome === "unchanged") {
        setStatus({ tone: "info", text: "内容未更改" });
      } else {
        setStatus({ tone: "info", text: "已保存" });
      }
    } finally {
      setSaving(false);
    }
  }

  async function reload() {
    if (saving || reloading || busy) return;
    setReloading(true);
    try {
      const loaded = await onReload();
      if (loaded) {
        setStatus({
          tone: "info",
          text: "已重新载入最新内容，草稿已保留，可重试保存",
        });
      }
    } finally {
      setReloading(false);
    }
  }

  function discard() {
    if (saving || reloading) return;
    onClearDraft();
    setStatus({ tone: "info", text: "已放弃未保存草稿" });
  }

  const actionsDisabled = busy || saving || reloading;

  return (
    <section className="reflection-editor" aria-label="月度反思">
      <h3 className="section-label">月度反思</h3>
      {hasLegacyDetail ? (
        <p className="hint">含旧版周复盘记录，可编辑后保存</p>
      ) : null}
      <label className="reflection-label" htmlFor={`monthly-review-${monthKey}`}>
        本月回顾
      </label>
      <textarea
        id={`monthly-review-${monthKey}`}
        className="reflection-textarea"
        aria-label="本月回顾"
        placeholder="这个月完成了什么、有什么值得记住…"
        value={review}
        disabled={!writable}
        rows={4}
        onChange={(event) => {
          onChange({ review: event.target.value });
          setStatus(null);
        }}
      />
      <label className="reflection-label" htmlFor={`monthly-focus-${monthKey}`}>
        下月重点
      </label>
      <textarea
        id={`monthly-focus-${monthKey}`}
        className="reflection-textarea"
        aria-label="下月重点"
        placeholder="下个月想重点推进的事…"
        value={nextFocus}
        disabled={!writable}
        rows={3}
        onChange={(event) => {
          onChange({ nextFocus: event.target.value });
          setStatus(null);
        }}
      />
      <div className="reflection-actions">
        <button
          type="button"
          className="pill-button prominent"
          disabled={!writable || actionsDisabled}
          onClick={() => void save()}
        >
          保存月度反思
        </button>
        <button
          type="button"
          className="pill-button"
          disabled={saving || reloading}
          onClick={discard}
        >
          放弃草稿
        </button>
      </div>
      {draft?.conflict ? (
        <ConflictBox
          conflict={draft.conflict}
          disabled={actionsDisabled}
          retryDisabled={!writable || actionsDisabled}
          onReload={() => void reload()}
          onRetry={() => void save()}
        />
      ) : null}
      <StatusLine status={status} />
    </section>
  );
}
