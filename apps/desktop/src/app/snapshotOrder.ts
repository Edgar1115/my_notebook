import type { JournalSnapshot } from "@desktodo/contracts";

/**
 * Decides whether an async response may replace the currently displayed
 * snapshot. Revision is the primary monotonic guard; the request sequence
 * breaks ties for equal revisions (background refreshes, reloads and
 * activation refreshes can all read the same revision with different dates or
 * issue states). An older request must never roll back newer state.
 */
export function shouldApplySnapshot(
  current: JournalSnapshot | null,
  candidate: JournalSnapshot,
  candidateSeq: number,
  lastAppliedSeq: number,
): boolean {
  if (!current) return true;
  if (candidate.revision > current.revision) return true;
  if (candidate.revision < current.revision) return false;
  return candidateSeq > lastAppliedSeq;
}
