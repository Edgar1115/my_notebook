import { useEffect, useState } from "react";
import type {
  JournalEntry,
  JournalEntryLocation,
  JournalMonthlyReflection,
  JournalSnapshot,
} from "@desktodo/contracts";
import { loadJournalSnapshot, type SnapshotLoader } from "./bridge/journal";

const kindLabel: Record<string, string> = {
  task: "任务",
  event: "事件",
  note: "笔记",
};

const stateLabel: Record<string, string> = {
  open: "未完成",
  completed: "已完成",
  cancelled: "已取消",
  migrated: "已迁移",
  scheduled: "已计划",
};

function locationLabel(
  location: JournalEntryLocation,
  collectionNames: Map<string, string>,
): string {
  switch (location.kind) {
    case "daily":
      return `日记 · ${location.date}`;
    case "monthly":
      return `月志 · ${location.month.year}年${location.month.month}月`;
    case "future":
      return `未来志 · ${location.month.year}年${location.month.month}月`;
    case "collection":
      return `合集 · ${collectionNames.get(location.collectionId) ?? "已删除合集"}`;
  }
}

function EntryCard({
  entry,
  collectionNames,
  entryTexts,
}: {
  entry: JournalEntry;
  collectionNames: Map<string, string>;
  entryTexts: Map<string, string>;
}) {
  const assignedEvent =
    entry.kind === "task" && entry.eventId
      ? entryTexts.get(entry.eventId)
      : undefined;
  return (
    <article className="entry-card" data-testid={`entry-${entry.id}`}>
      <header className="entry-head">
        <span className={`kind-badge kind-${entry.kind}`}>
          {kindLabel[entry.kind] ?? entry.kind}
        </span>
        <strong>{entry.text}</strong>
        <span className={`state-badge state-${entry.state}`}>
          {stateLabel[entry.state] ?? entry.state}
        </span>
      </header>
      <dl className="entry-meta">
        <div>
          <dt>位置</dt>
          <dd>{locationLabel(entry.location, collectionNames)}</dd>
        </div>
        <div>
          <dt>创建</dt>
          <dd>{entry.createdAt}</dd>
        </div>
        <div>
          <dt>更新</dt>
          <dd>{entry.updatedAt}</dd>
        </div>
        <div>
          <dt>条目 ID</dt>
          <dd><code>{entry.id}</code></dd>
        </div>
        {assignedEvent ? (
          <div>
            <dt>归属事件</dt>
            <dd>{assignedEvent}</dd>
          </div>
        ) : null}
        {entry.collectionIds.length > 0 ? (
          <div>
            <dt>引用合集</dt>
            <dd>
              {entry.collectionIds
                .map((id) => collectionNames.get(id) ?? id)
                .join("、")}
            </dd>
          </div>
        ) : null}
        {entry.migratedFromId ? (
          <div>
            <dt>来自迁移</dt>
            <dd><code>{entry.migratedFromId}</code></dd>
          </div>
        ) : null}
        {entry.migratedToId ? (
          <div>
            <dt>迁移去向</dt>
            <dd><code>{entry.migratedToId}</code></dd>
          </div>
        ) : null}
      </dl>
      {entry.legacyDetail ? (
        <details className="legacy-detail">
          <summary>
            旧版只读详情 · {entry.legacyDetail.source}
          </summary>
          <p>{entry.legacyDetail.summary}</p>
          {entry.legacyDetail.rawJSON ? (
            <pre>{entry.legacyDetail.rawJSON}</pre>
          ) : null}
        </details>
      ) : null}
    </article>
  );
}

function MonthlyReflectionCard({
  reflection,
}: {
  reflection: JournalMonthlyReflection;
}) {
  return (
    <article className="reflection-card">
      <h3>
        {reflection.month.year}年{reflection.month.month}月 月度反思
      </h3>
      <p className="reflection-label">本月回顾</p>
      <p className="pre-wrap">{reflection.review || "（未填写）"}</p>
      <p className="reflection-label">下月重点</p>
      <p className="pre-wrap">{reflection.nextFocus || "（未填写）"}</p>
      {reflection.legacyDetail ? (
        <p className="hint">
          旧版来源：{reflection.legacyDetail.source} ·{" "}
          {reflection.legacyDetail.summary}
        </p>
      ) : null}
    </article>
  );
}

export function App({
  loadSnapshot = loadJournalSnapshot,
}: {
  loadSnapshot?: SnapshotLoader;
}) {
  const [snapshot, setSnapshot] = useState<JournalSnapshot | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);

  useEffect(() => {
    let active = true;
    loadSnapshot()
      .then((loaded) => {
        if (active) setSnapshot(loaded);
      })
      .catch((error: unknown) => {
        if (active) setLoadError(String(error));
      });
    return () => {
      active = false;
    };
  }, [loadSnapshot]);

  if (loadError) {
    return (
      <main className="app-shell">
        <header className="app-header">
          <h1>Desk Todo · 只读迁移预览</h1>
        </header>
        <section className="panel error-panel" role="alert">
          <h2>无法读取测试日志</h2>
          <p>{loadError}</p>
        </section>
      </main>
    );
  }

  if (!snapshot) {
    return (
      <main className="app-shell">
        <header className="app-header">
          <h1>Desk Todo · 只读迁移预览</h1>
        </header>
        <section className="panel">
          <p>正在读取独立测试数据目录中的 journal.json…</p>
        </section>
      </main>
    );
  }

  const collectionNames = new Map(
    snapshot.collections.map((collection) => [collection.id, collection.name]),
  );
  const entryTexts = new Map(
    snapshot.entries.map((entry) => [entry.id, entry.text]),
  );
  const sortedEntries = [...snapshot.entries].sort((lhs, rhs) =>
    lhs.createdAt < rhs.createdAt ? -1 : lhs.createdAt > rhs.createdAt ? 1 : 0,
  );

  return (
    <main className="app-shell">
      <header className="app-header">
        <div>
          <p className="eyebrow">阶段 1 · Rust 核心 + 只读展示</p>
          <h1>Desk Todo · 只读迁移预览</h1>
          <p className="readonly-note">
            仅展示独立测试数据目录中的日志；本页面不提供任何写入操作，不会触碰 Swift 用户数据目录。
          </p>
        </div>
        <div className="meta-chip">
          <span>加载状态</span>
          <strong>{snapshot.loadState}</strong>
        </div>
      </header>

      <section className="panel path-panel">
        <span>数据目录</span>
        <code>{snapshot.dataDirectory}</code>
        <span>{snapshot.fileExists ? "journal.json 已读取" : "journal.json 尚不存在"}</span>
      </section>

      {snapshot.writeProtection ? (
        <section className="protection-banner" role="status">
          <div>
            <h2>{snapshot.writeProtection.title}</h2>
            <p>{snapshot.writeProtection.message}</p>
          </div>
          <span className="protection-hint">只读预览不会修改原文件</span>
        </section>
      ) : null}

      {snapshot.loadIssue ? (
        <section className="panel hint-panel">
          <strong>读取提示</strong>
          <p>{snapshot.loadIssue}</p>
        </section>
      ) : null}

      <section className="stats-grid" aria-label="日志概览">
        <div className="stat-card">
          <span>条目</span>
          <strong>{snapshot.entries.length}</strong>
        </div>
        <div className="stat-card">
          <span>合集</span>
          <strong>{snapshot.collections.length}</strong>
        </div>
        <div className="stat-card">
          <span>日反思</span>
          <strong>{snapshot.dailyReflections.length}</strong>
        </div>
        <div className="stat-card">
          <span>月度反思</span>
          <strong>{snapshot.monthlyReflections.length}</strong>
        </div>
      </section>

      <section className="panel">
        <h2>合集</h2>
        {snapshot.collections.length === 0 ? (
          <p className="empty-text">暂无合集</p>
        ) : (
          <div className="collection-list">
            {snapshot.collections.map((collection) => (
              <div className="collection-chip" key={collection.id}>
                <span
                  className="swatch"
                  style={{ backgroundColor: collection.colorHex ?? "#6B7280" }}
                />
                <span>{collection.name}</span>
                {collection.isArchived ? <small>已归档</small> : null}
              </div>
            ))}
          </div>
        )}
      </section>

      <section className="panel">
        <h2>日志条目</h2>
        {sortedEntries.length === 0 ? (
          <p className="empty-text">测试日志中暂无条目</p>
        ) : (
          <div className="entry-list">
            {sortedEntries.map((entry) => (
              <EntryCard
                key={entry.id}
                entry={entry}
                collectionNames={collectionNames}
                entryTexts={entryTexts}
              />
            ))}
          </div>
        )}
      </section>

      <section className="panel">
        <h2>日反思</h2>
        {snapshot.dailyReflections.length === 0 ? (
          <p className="empty-text">暂无日反思</p>
        ) : (
          <div className="reflection-list">
            {snapshot.dailyReflections.map((reflection) => (
              <article className="reflection-card" key={reflection.date}>
                <h3>{reflection.date}</h3>
                <p className="pre-wrap">{reflection.text}</p>
              </article>
            ))}
          </div>
        )}
      </section>

      <section className="panel">
        <h2>月度反思</h2>
        {snapshot.monthlyReflections.length === 0 ? (
          <p className="empty-text">暂无月度反思</p>
        ) : (
          <div className="reflection-list">
            {snapshot.monthlyReflections.map((reflection) => (
              <MonthlyReflectionCard
                key={`${reflection.month.year}-${reflection.month.month}`}
                reflection={reflection}
              />
            ))}
          </div>
        )}
      </section>

      {snapshot.migrationState ? (
        <section className="panel">
          <h2>旧版迁移记录</h2>
          <p>
            迁移时间：{snapshot.migrationState.migratedAt} · 来源文件：
            {snapshot.migrationState.sources.length} 个
          </p>
          {snapshot.migrationState.pendingSources?.length ? (
            <p className="warning-text">
              待重试文件：
              {snapshot.migrationState.pendingSources
                .map((source) => source.fileName)
                .join("、")}
            </p>
          ) : null}
          {snapshot.migrationState.issues.length > 0 ? (
            <ul>
              {snapshot.migrationState.issues.map((issue, index) => (
                <li key={index}>{issue}</li>
              ))}
            </ul>
          ) : null}
        </section>
      ) : null}
    </main>
  );
}
