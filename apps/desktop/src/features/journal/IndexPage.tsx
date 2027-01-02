import { useEffect, useLayoutEffect, useRef, useState } from "react";
import type {
  IndexItemView,
  IndexTargetView,
  IndexView,
  JournalMonth,
  JournalSnapshot,
} from "@desktodo/contracts";
import type { JournalActions } from "./types";

function errorMessage(error: unknown): string {
  if (typeof error === "string") return error;
  if (error instanceof Error) return error.message;
  return String(error);
}

function monthTitle(month: JournalMonth): string {
  return `${month.year}年${month.month}月`;
}

export function IndexPage({
  snapshot,
  actions,
  query,
  onQueryChange,
  onJump,
  onContentReady,
}: {
  snapshot: JournalSnapshot;
  actions: JournalActions;
  query: string;
  onQueryChange: (query: string) => void;
  onJump: (target: IndexTargetView) => void;
  onContentReady?: (key: string) => void;
}) {
  const [items, setItems] = useState<IndexItemView[]>([]);
  const [loadedQuery, setLoadedQuery] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reload, setReload] = useState(0);
  const actionsRef = useRef(actions);
  actionsRef.current = actions;

  useEffect(() => {
    let active = true;
    setLoading(true);
    actionsRef.current
      .loadIndex({ query })
      .then((view: IndexView) => {
        if (!active) return;
        setItems(view.items);
        setLoadedQuery(query);
        setError(null);
        setLoading(false);
      })
      .catch((loadError: unknown) => {
        if (!active) return;
        setError(errorMessage(loadError));
        setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [query, snapshot.revision, reload]);

  const pending = loading || loadedQuery !== query;

  useLayoutEffect(() => {
    if (!loading) onContentReady?.("index");
  }, [loading, items, onContentReady]);

  const trimmedQuery = query.trim();
  const summary = trimmedQuery
    ? `搜索「${query}」：${items.length} 条结果`
    : `共 ${items.length} 条索引`;

  const groups: { month: JournalMonth; items: IndexItemView[] }[] = [];
  for (const item of items) {
    const existing = groups.find(
      (group) =>
        group.month.year === item.month.year &&
        group.month.month === item.month.month,
    );
    if (existing) {
      existing.items.push(item);
    } else {
      groups.push({ month: item.month, items: [item] });
    }
  }

  return (
    <section className="page index-page" aria-label="索引">
      <div className="page-heading">
        <span className="page-kicker" aria-hidden="true">
          THE GENERAL INDEX · 总索引
        </span>
        <h2 className="page-title">索引</h2>
        <p className="page-legend">
          自动汇总所有日志、合集与反思，不需要手动维护；点击「打开」即可跳转。
        </p>
      </div>

      <form
        className="index-search"
        onSubmit={(event) => {
          event.preventDefault();
          setReload((value) => value + 1);
        }}
      >
        <div className="rapid-input-bar">
          <input
            className="rapid-input"
            type="search"
            aria-label="搜索索引"
            placeholder="搜索全部日志、合集与反思…"
            value={query}
            autoComplete="off"
            spellCheck={false}
            onChange={(event) => onQueryChange(event.target.value)}
          />
          <button type="submit" className="pill-button submit-button">
            搜索
          </button>
        </div>
      </form>

      {error ? (
        <div className="feedback feedback-error" role="alert">
          <p className="index-error-text">无法载入索引：{error}</p>
          <button
            type="button"
            className="pill-button"
            onClick={() => setReload((value) => value + 1)}
          >
            重试
          </button>
        </div>
      ) : pending ? (
        <p className="hint" role="status">
          正在载入索引…
        </p>
      ) : (
        <>
          <p className="index-summary">{summary}</p>
          {items.length === 0 ? (
            <p className="hint empty-hint">
              {trimmedQuery
                ? "没有找到匹配的记录。"
                : "还没有可索引的记录。写下一篇日志或创建合集后会出现在这里。"}
            </p>
          ) : (
            groups.map((group) => (
              <section
                className="index-group"
                key={`${group.month.year}-${group.month.month}`}
                aria-label={monthTitle(group.month)}
              >
                <h3 className="section-label">
                  {monthTitle(group.month)}（{group.items.length}）
                </h3>
                <div className="index-list">
                  {group.items.map((item) => (
                    <article
                      className={`index-row${item.isReflection ? " reflection" : ""}`}
                      key={item.id}
                    >
                      <p className="index-title">{item.title}</p>
                      <p className="index-detail">{item.detail}</p>
                      <button
                        type="button"
                        className="pill-button index-open-button"
                        title="跳转到对应日志、合集或反思"
                        onClick={() => onJump(item.target)}
                      >
                        打开
                      </button>
                    </article>
                  ))}
                </div>
              </section>
            ))
          )}
        </>
      )}
    </section>
  );
}
