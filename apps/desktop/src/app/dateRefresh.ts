export const BACKGROUND_REFRESH_RETRY_MS = 30_000;

/// Delay until shortly after the next local midnight, used to schedule the
/// current-date refresh without relying on the backend clock.
export function millisecondsUntilNextLocalMidnight(now: Date): number {
  const next = new Date(
    now.getFullYear(),
    now.getMonth(),
    now.getDate() + 1,
    0,
    0,
    1,
    0,
  );
  return Math.max(1000, next.getTime() - now.getTime());
}
