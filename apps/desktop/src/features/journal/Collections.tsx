import { Fragment, useEffect, useState, type FormEvent } from "react";
import type {
  CollectionFormState,
  RapidDraft,
} from "../../app/uiState";
import type { JournalActions } from "./types";
import { JournalEntryRow } from "./JournalEntryRow";
import { InlineActionPanel } from "./InlineActionPanel";
import { RapidLogPanel } from "./RapidLogPanel";
import { useInlinePalette } from "./useInlinePalette";
import type {
  EntryDestination,
  JournalCollection,
  JournalEntry,
  JournalEntryLocation,
  JournalSnapshot,
} from "@desktodo/contracts";
import { monthFromDate } from "../../app/uiState";

function normalizeSingleLine(raw: string): string {
  return raw.split(/\s+/).filter(Boolean).join(" ");
}

function collectionEntries(snapshot: JournalSnapshot, collectionId: string): JournalEntry[] {
  return snapshot.entries.filter(
    (entry) =>
      (entry.location.kind === "collection" &&
        entry.location.collectionId === collectionId) ||
      entry.collectionIds.includes(collectionId),
  );
}

function entryLocationSource(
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

export function Collections({
  snapshot,
  actions,
  selectedId,
  onSelectCollection,
  form,
  onFormChange,
  draft,
  onDraftChange,
  busy,
}: {
  snapshot: JournalSnapshot;
  actions: JournalActions;
  selectedId: string | null;
  onSelectCollection: (collectionId: string | null) => void;
  form: CollectionFormState | null;
  onFormChange: (form: CollectionFormState | null) => void;
  draft: RapidDraft;
  onDraftChange: (patch: Partial<RapidDraft>) => void;
  busy: boolean;
}) {
  const [confirmingDeleteId, setConfirmingDeleteId] = useState<string | null>(null);
  const [notice, setNotice] = useState<{
    tone: "error" | "info";
    text: string;
  } | null>(null);
  const { palette, togglePalette, closePalette, retryPalette } =
    useInlinePalette(actions.loadTaskActionOptions);
  const writable = snapshot.writable;
  const disabled = !writable || busy;
  const selected = selectedId
    ? snapshot.collections.find((collection) => collection.id === selectedId) ?? null
    : null;

  useEffect(() => {
    if (selectedId && !selected) {
      onSelectCollection(null);
    }
  }, [selectedId, selected, onSelectCollection]);

  useEffect(() => {
    if (!writable) {
      setConfirmingDeleteId(null);
      closePalette();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [writable]);

  async function submitForm(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!form || disabled) return;
    if (form.mode === "rename") {
      const existing = snapshot.collections.find(
        (collection) => collection.id === form.collectionId,
      );
      if (!existing) {
        setNotice({ tone: "error", text: "原合集已不存在" });
        onFormChange(null);
        return;
      }
      if (normalizeSingleLine(form.text) === existing.name) {
        setNotice({ tone: "info", text: "内容未更改" });
        onFormChange(null);
        return;
      }
      const accepted = await actions.updateCollection(
        existing.id,
        form.text,
        existing.colorHex ?? null,
      );
      if (accepted) {
        onFormChange(null);
        setNotice(null);
      }
      return;
    }
    const accepted = await actions.createCollection(form.text, null);
    if (accepted) {
      onFormChange(null);
      setNotice(null);
    }
  }

  function startCreate() {
    if (disabled) return;
    setNotice(null);
    onSelectCollection(null);
    setConfirmingDeleteId(null);
    onFormChange({ mode: "create", collectionId: null, text: "" });
  }

  function startRename(collection: JournalCollection) {
    if (disabled) return;
    setNotice(null);
    setConfirmingDeleteId(null);
    onSelectCollection(null);
    onFormChange({
      mode: "rename",
      collectionId: collection.id,
      text: collection.name,
    });
  }

  async function deleteCollection(id: string) {
    setConfirmingDeleteId(null);
    const accepted = await actions.deleteCollection(id);
    if (accepted) {
      if (form?.collectionId === id) onFormChange(null);
      if (selectedId === id) onSelectCollection(null);
      closePalette();
      setNotice(null);
    }
  }

  async function removeReference(entryId: string, collectionId: string) {
    if (await actions.removeEntryFromCollection(entryId, collectionId)) {
      closePalette();
    }
  }

  function confirmDelete(id: string, name: string) {
    return (
      <div className="delete-confirm" role="group" aria-label="确认删除合集">
        <p className="delete-confirm-title">删除合集「{name}」？</p>
        <p className="delete-confirm-detail">
          合集内的条目会保留并移到创建当天的日志，不会删除任何记录。
        </p>
        <div className="delete-confirm-actions">
          <button
            type="button"
            className="pill-button"
            onClick={() => setConfirmingDeleteId(null)}
          >
            取消
          </button>
          <button
            type="button"
            className="pill-button prominent danger-button"
            disabled={disabled}
            onClick={() => void deleteCollection(id)}
          >
            删除
          </button>
        </div>
      </div>
    );
  }

  function renderCollectionRow(collection: JournalCollection) {
    const count = collectionEntries(snapshot, collection.id).length;
    return (
      <article
        className="collection-row"
        key={collection.id}
        data-testid={`collection-${collection.id}`}
      >
        <div className="collection-row-main">
          <span
            className="collection-dot"
            style={{ color: collection.colorHex ?? "var(--accent)" }}
            aria-hidden="true"
          >
            ●
          </span>
          <div className="collection-row-text">
            <p className="collection-name">{collection.name}</p>
            <p className="collection-meta">
              {count} 条记录{collection.isArchived ? " · 已归档" : ""}
            </p>
          </div>
        </div>
        <div className="collection-row-actions">
          <button
            type="button"
            className="pill-button"
            disabled={busy}
            title="打开合集查看与添加条目"
            onClick={() => {
              setNotice(null);
              setConfirmingDeleteId(null);
              onFormChange(null);
              onSelectCollection(collection.id);
            }}
          >
            打开
          </button>
          <button
            type="button"
            className="pill-button"
            disabled={disabled}
            onClick={() => startRename(collection)}
          >
            重命名
          </button>
          <button
            type="button"
            className="pill-button"
            disabled={disabled}
            title={collection.isArchived ? "取消归档" : "归档后仍保留记录"}
            onClick={() =>
              void actions.archiveCollection(collection.id, !collection.isArchived)
            }
          >
            {collection.isArchived ? "恢复" : "归档"}
          </button>
          <button
            type="button"
            className="pill-button delete-button"
            disabled={disabled}
            title="删除合集（条目移到创建当天日志，不删除记录）"
            onClick={() => setConfirmingDeleteId(collection.id)}
          >
            删除
          </button>
        </div>
        {confirmingDeleteId === collection.id
          ? confirmDelete(collection.id, collection.name)
          : null}
      </article>
    );
  }

  if (selected) {
    const count = collectionEntries(snapshot, selected.id).length;
    const entriesById = new Map(snapshot.entries.map((entry) => [entry.id, entry]));
    const collectionNames = new Map(
      snapshot.collections.map((collection) => [collection.id, collection.name]),
    );
    const detailEntries = collectionEntries(snapshot, selected.id);
    const todayMonth = monthFromDate(snapshot.today.date);

    function openPalette(entry: JournalEntry, action: "migrate" | "plan") {
      togglePalette(entry, action, {
        referenceMonth: todayMonth,
        viewMonth: todayMonth,
        viewDate: snapshot.today.date,
        page: "daily",
      });
    }

    async function applyEntryMutation(operation: () => Promise<boolean>) {
      if (await operation()) closePalette();
    }

    async function pickDestination(
      destination: EntryDestination,
      action: "migrate" | "plan",
    ) {
      const entryId = palette?.entryId;
      if (!entryId) return;
      const accepted =
        action === "migrate"
          ? await actions.migrateEntry(entryId, destination)
          : await actions.migrateEntry(entryId, destination);
      if (accepted) closePalette();
    }

    return (
      <section className="page collections-page collection-detail" aria-label="合集详情">
        <div className="collection-detail-header">
          <button
            type="button"
            className="pill-button"
            disabled={busy}
            onClick={() => {
              closePalette();
              setConfirmingDeleteId(null);
              onSelectCollection(null);
              onFormChange(null);
            }}
          >
            ‹ 全部合集
          </button>
          <div className="collection-detail-title">
            <h2 className="page-title">{selected.name}</h2>
            <p className="collection-meta">
              {count} 条记录{selected.isArchived ? " · 已归档" : ""} · 条目可完成、迁移或移出合集
            </p>
          </div>
          <div className="collection-detail-actions">
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() => startRename(selected)}
            >
              重命名
            </button>
            <button
              type="button"
              className="pill-button"
              disabled={disabled}
              onClick={() =>
                void actions.archiveCollection(selected.id, !selected.isArchived)
              }
            >
              {selected.isArchived ? "恢复合集" : "归档合集"}
            </button>
            <button
              type="button"
              className="pill-button delete-button"
              disabled={disabled}
              onClick={() => setConfirmingDeleteId(selected.id)}
            >
              删除合集
            </button>
          </div>
        </div>
        {notice ? (
          <p
            className={`feedback feedback-${notice.tone}`}
            role={notice.tone === "error" ? "alert" : "status"}
          >
            {notice.text}
          </p>
        ) : null}
        {confirmingDeleteId === selected.id ? confirmDelete(selected.id, selected.name) : null}

        <RapidLogPanel
          pageDate={snapshot.today.date}
          draft={draft}
          onDraftChange={onDraftChange}
          disabled={!writable}
          busy={busy}
          showRecordDate={false}
          placeholder="在合集中添加条目…"
          onSubmit={(input) => actions.addCollectionEntry(selected.id, input)}
        />

        {detailEntries.length === 0 ? (
          <p className="hint empty-hint">
            这个合集还没有条目。可以在上方添加，或到日记中把记录加入此合集。
          </p>
        ) : (
          <div className="entry-list">
            {detailEntries.map((entry) => {
              const isReferenced = !(
                entry.location.kind === "collection" &&
                entry.location.collectionId === selected.id
              );
              const extraDetail = isReferenced
                ? `来自 ${entryLocationSource(entry.location, collectionNames)}`
                : undefined;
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
                    onComplete={(id) => void applyEntryMutation(() => actions.completeTask(id))}
                    onReopen={(id) => void applyEntryMutation(() => actions.reopenTask(id))}
                    onCancel={(id) => void applyEntryMutation(() => actions.cancelTask(id))}
                    onMigrate={() => openPalette(entry, "migrate")}
                    onPlan={() => openPalette(entry, "plan")}
                    onEdit={(id, text) => actions.editEntry(id, text)}
                    onRemoveFromCollection={
                      isReferenced
                        ? (id) => void removeReference(id, selected.id)
                        : undefined
                    }
                    onDelete={(id) => void applyEntryMutation(() => actions.deleteEntry(id))}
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
                      onCancel={closePalette}
                      onRetry={retryPalette}
                      onPickDate={(date) =>
                        void pickDestination({ kind: "daily", date }, palette.action as "migrate" | "plan")
                      }
                      onPickMonthly={(month) =>
                        void pickDestination(
                          { kind: "monthly", month },
                          palette.action as "migrate" | "plan",
                        )
                      }
                      onPickFuture={(month) =>
                        void pickDestination(
                          { kind: "future", month },
                          palette.action as "migrate" | "plan",
                        )
                      }
                    />
                  ) : null}
                </Fragment>
              );
            })}
          </div>
        )}
      </section>
    );
  }

  const activeCollections = snapshot.collections.filter((collection) => !collection.isArchived);
  const archivedCollections = snapshot.collections.filter((collection) => collection.isArchived);
  const isRenaming = form?.mode === "rename";

  return (
    <section className="page collections-page" aria-label="合集">
      <div className="page-heading">
        <h2 className="page-title">合集</h2>
        <p className="page-legend">
          把相关的任务、事件和笔记汇聚到一起；日志条目加入合集只做引用，不会复制内容。
        </p>
      </div>

      {!form ? (
        <div className="collection-toolbar">
          <button
            type="button"
            className="pill-button prominent"
            disabled={disabled}
            onClick={startCreate}
          >
            新建合集
          </button>
        </div>
      ) : (
        <form className="collection-form" onSubmit={(event) => void submitForm(event)} noValidate>
          <div className="rapid-input-bar">
            <input
              className="rapid-input"
              type="text"
              aria-label={isRenaming ? "合集名称" : "新合集名称"}
              placeholder={isRenaming ? "合集名称" : "新合集名称"}
              value={form.text}
              disabled={disabled}
              autoFocus
              autoComplete="off"
              spellCheck={false}
              onChange={(event) =>
                onFormChange({ ...form, text: event.target.value })
              }
            />
            <button
              type="submit"
              className="pill-button prominent submit-button"
              disabled={disabled}
            >
              {isRenaming ? "保存名称" : "创建合集"}
            </button>
          </div>
          <p className="hint">
            {isRenaming
              ? `正在重命名「${
                  snapshot.collections.find(
                    (collection) => collection.id === form.collectionId,
                  )?.name ?? ""
                }」；留空或重复名称不会保存。`
              : "输入合集名称后回车；名称不能为空或重复。"}
          </p>
          <div className="collection-form-actions">
            <button
              type="button"
              className="pill-button"
              disabled={busy}
              onClick={() => {
                setNotice(null);
                onFormChange(null);
              }}
            >
              {isRenaming ? "取消重命名" : "取消新建"}
            </button>
          </div>
        </form>
      )}

      {notice ? (
        <p
          className={`feedback feedback-${notice.tone}`}
          role={notice.tone === "error" ? "alert" : "status"}
        >
          {notice.text}
        </p>
      ) : null}

      {snapshot.collections.length === 0 ? (
        <p className="hint empty-hint">还没有合集。点击「新建合集」创建第一个合集。</p>
      ) : (
        <>
          <div className="collection-list">
            {activeCollections.map((collection) => renderCollectionRow(collection))}
          </div>
          {archivedCollections.length > 0 ? (
            <>
              <h3 className="section-label">已归档</h3>
              <div className="collection-list">
                {archivedCollections.map((collection) => renderCollectionRow(collection))}
              </div>
            </>
          ) : null}
        </>
      )}
    </section>
  );
}
