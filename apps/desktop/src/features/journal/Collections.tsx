import { Fragment, useEffect, useState, type FormEvent } from "react";
import type {
  CollectionEditDraft,
  CollectionFormState,
  EntryEditDraft,
  RapidDraft,
} from "../../app/uiState";
import type { InlineAction, JournalActions } from "./types";
import { JournalEntryRow } from "./JournalEntryRow";
import { buildEventOptions } from "./eventOptions";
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
  entryEdits,
  collectionEdits,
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
  entryEdits: Record<string, EntryEditDraft>;
  collectionEdits: Record<string, CollectionEditDraft>;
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

  async function submitCollectionForm() {
    if (!form || disabled) return;
    if (form.mode === "rename") {
      const existing = snapshot.collections.find(
        (collection) => collection.id === form.collectionId,
      );
      if (!existing) {
        onFormChange({
          ...form,
          conflict: "编辑冲突：合集不存在或已被删除，草稿已保留，请重新载入",
        });
        setNotice(null);
        return;
      }
      if (existing.name !== form.originalName) {
        onFormChange({
          ...form,
          conflict:
            "编辑冲突：合集名称已被其他修改，草稿已保留，请重新载入后重试",
        });
        setNotice(null);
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
        form.originalColorHex,
        {
          baseRevision: form.baseRevision,
          originalName: form.originalName,
          originalColorHex: form.originalColorHex,
        },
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

  function submitForm(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    void submitCollectionForm();
  }

  function startCreate() {
    if (disabled) return;
    setNotice(null);
    onSelectCollection(null);
    setConfirmingDeleteId(null);
    onFormChange({
      mode: "create",
      collectionId: null,
      text: "",
      baseRevision: snapshot.revision,
      originalName: "",
      originalColorHex: null,
      conflict: null,
    });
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
      baseRevision: snapshot.revision,
      originalName: collection.name,
      originalColorHex: collection.colorHex ?? null,
      conflict: null,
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
    const eventOptions = buildEventOptions(snapshot.entries, snapshot.collections);

    function openPalette(entry: JournalEntry, action: InlineAction) {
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
          collections={snapshot.collections}
          eventOptions={eventOptions}
          excludeCollectionId={selected.id}
          onCreateCollection={actions.createCollectionForRapid}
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
                    onCollections={() => openPalette(entry, "collections")}
                    onAssignEvent={() => openPalette(entry, "assignEvent")}
                    deleteLabel="删除原始记录"
                    deleteConfirmTitle="删除原始记录？"
                    deleteConfirmDetail={`「${entry.text}」将从原日志永久删除，无法恢复；若只想取消在本合集的引用，请使用「移出合集」。`}
                    removeFromCollectionTitle="仅从本合集移出引用，不删除原始记录"
                    editDraft={entryEdits[entry.id]}
                    onBeginEdit={() => actions.beginEntryEdit(entry)}
                    onChangeEdit={(id, text) => actions.changeEntryEdit(id, text)}
                    onCancelEdit={(id) => actions.cancelEntryEdit(id)}
                    onSaveEdit={(id) => actions.saveEntryEdit(id)}
                    onReloadEdit={(id) => actions.reloadEntryEdit(id)}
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
        <span className="page-kicker" aria-hidden="true">
          THE COLLECTED LEDGER · 合集档案
        </span>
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
                  )?.name ?? form.originalName
                }」；留空或重复名称不会保存。`
              : "输入合集名称后回车；名称不能为空或重复。"}
          </p>
          {form.conflict ? (
            <div className="edit-conflict" role="alert">
              <p className="edit-conflict-text">{form.conflict}</p>
              <div className="edit-conflict-actions">
                <button
                  type="button"
                  className="pill-button"
                  disabled={busy}
                  onClick={() => void actions.reloadCollectionForm(form)}
                >
                  重新载入
                </button>
                <button
                  type="submit"
                  className="pill-button prominent"
                  disabled={disabled}
                >
                  重试
                </button>
              </div>
            </div>
          ) : null}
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
