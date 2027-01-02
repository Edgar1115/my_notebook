import {
  useCallback,
  useEffect,
  useId,
  useLayoutEffect,
  useRef,
  useState,
  type ChangeEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from "react";
import { createPortal } from "react-dom";

interface EditorialDatePickerProps {
  id?: string;
  label: string;
  value: string;
  onChange: (value: string) => void;
  disabled?: boolean;
}

interface DateParts {
  year: number;
  month: number;
  day: number;
}

interface CalendarCell {
  iso: string;
  day: number;
  inMonth: boolean;
}

interface PopoverPosition {
  left: number;
  top: number;
  maxHeight: number;
  placement: "below" | "above";
}

const WEEKDAY_LABELS = ["一", "二", "三", "四", "五", "六", "日"];
const FALLBACK_POPOVER_WIDTH = 272;
const FALLBACK_POPOVER_HEIGHT = 320;
const VIEWPORT_MARGIN = 8;
const POPOVER_GAP = 4;
const MAX_POPOVER_HEIGHT = 420;

function pad(value: number, length: number): string {
  return String(value).padStart(length, "0");
}

interface PopoverMetrics {
  naturalHeight: number;
  chromeHeight: number;
  gridRowHeight: number;
}

interface VisibleBounds {
  width: number;
  height: number;
}

interface PendingFocusRestore {
  /** Set once the picker's own input was disabled by this date operation. */
  sawDisabled: boolean;
  /** Set when the user deliberately moves focus to another control. */
  cancelled: boolean;
}

function px(value: string): number {
  const parsed = Number.parseFloat(value);
  return Number.isFinite(parsed) ? parsed : 0;
}

/**
 * Intersects the trigger's rect with the WebView viewport and every clipping
 * ancestor (the log scroll area, app shell, etc.). A rect that is merely still
 * inside the viewport but scrolled under an `overflow` container is hidden.
 */
function visibleTriggerBounds(
  trigger: HTMLElement,
  rect: DOMRect,
  viewportWidth: number,
  viewportHeight: number,
): VisibleBounds {
  let left = Math.max(rect.left, 0);
  let top = Math.max(rect.top, 0);
  let right = Math.min(rect.right, viewportWidth);
  let bottom = Math.min(rect.bottom, viewportHeight);
  for (
    let ancestor = trigger.parentElement;
    ancestor;
    ancestor = ancestor.parentElement
  ) {
    const style = window.getComputedStyle(ancestor);
    const clipsX = style.overflowX !== "visible";
    const clipsY = style.overflowY !== "visible";
    if (!clipsX && !clipsY) continue;
    const bounds = ancestor.getBoundingClientRect();
    if (clipsX) {
      left = Math.max(left, bounds.left);
      right = Math.min(right, bounds.right);
    }
    if (clipsY) {
      top = Math.max(top, bounds.top);
      bottom = Math.min(bottom, bounds.bottom);
    }
  }
  return {
    width: Math.max(0, right - left),
    height: Math.max(0, bottom - top),
  };
}

function measurePopover(
  popover: HTMLElement | null,
  header: HTMLElement | null,
  weekdays: HTMLElement | null,
  body: HTMLElement | null,
  grid: HTMLElement | null,
): PopoverMetrics {
  if (!popover) {
    return {
      naturalHeight: FALLBACK_POPOVER_HEIGHT,
      chromeHeight: FALLBACK_POPOVER_HEIGHT,
      gridRowHeight: 0,
    };
  }
  if (popover.offsetWidth === 0 && popover.offsetHeight === 0) {
    return {
      naturalHeight: FALLBACK_POPOVER_HEIGHT,
      chromeHeight: FALLBACK_POPOVER_HEIGHT,
      gridRowHeight: 0,
    };
  }
  const style = window.getComputedStyle(popover);
  const chrome =
    px(style.paddingTop) +
    px(style.paddingBottom) +
    px(style.borderTopWidth) +
    px(style.borderBottomWidth) +
    (header ? header.offsetHeight + px(window.getComputedStyle(header).marginBottom) : 0);
  const bodyHeight = body?.scrollHeight ?? FALLBACK_POPOVER_HEIGHT;
  const weekdayHeight = weekdays?.offsetHeight ?? 0;
  const gridRowHeight =
    grid?.querySelector<HTMLElement>(".editorial-date-day")?.offsetHeight ?? 0;
  return {
    naturalHeight: Math.max(1, chrome + bodyHeight),
    chromeHeight: chrome + weekdayHeight,
    gridRowHeight,
  };
}

function isoFromParts(year: number, month: number, day: number): string {
  return `${pad(year, 4)}-${pad(month, 2)}-${pad(day, 2)}`;
}

function parseIsoDate(value: string): DateParts | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  if (!match) return null;
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  if (month < 1 || month > 12 || day < 1) return null;
  if (day > daysInMonth(year, month)) return null;
  return { year, month, day };
}

function daysInMonth(year: number, month: number): number {
  return new Date(Date.UTC(year, month, 0)).getUTCDate();
}

function localTodayIso(): string {
  const now = new Date();
  return isoFromParts(
    now.getFullYear(),
    now.getMonth() + 1,
    now.getDate(),
  );
}

function buildCalendarCells(year: number, month: number): CalendarCell[] {
  const firstWeekday = (new Date(Date.UTC(year, month - 1, 1)).getUTCDay() + 6) % 7;
  return Array.from({ length: 42 }, (_, index) => {
    const date = new Date(Date.UTC(year, month - 1, 1 - firstWeekday + index));
    const cellYear = date.getUTCFullYear();
    const cellMonth = date.getUTCMonth() + 1;
    return {
      iso: isoFromParts(cellYear, cellMonth, date.getUTCDate()),
      day: date.getUTCDate(),
      inMonth: cellYear === year && cellMonth === month,
    };
  });
}

function dateLabel(parts: DateParts): string {
  return `${parts.year}年${parts.month}月${parts.day}日`;
}

export function EditorialDatePicker({
  id,
  label,
  value,
  onChange,
  disabled = false,
}: EditorialDatePickerProps) {
  const baseId = useId().replace(/[^a-zA-Z0-9_-]/g, "");
  const popoverId = `${baseId}-calendar`;
  const triggerRef = useRef<HTMLInputElement>(null);
  const popoverRef = useRef<HTMLDivElement>(null);
  const headerRef = useRef<HTMLDivElement>(null);
  const weekdaysRef = useRef<HTMLDivElement>(null);
  const bodyRef = useRef<HTMLDivElement>(null);
  const gridRef = useRef<HTMLDivElement>(null);
  const cellRefs = useRef<Record<string, HTMLButtonElement | null>>({});
  const focusGridRef = useRef(false);
  const pendingFocusRestoreRef = useRef<PendingFocusRestore | null>(null);
  const [open, setOpen] = useState(false);
  const [focusNonce, setFocusNonce] = useState(0);

  const todayIso = localTodayIso();
  const seedParts =
    parseIsoDate(value) ?? parseIsoDate(todayIso) ?? { year: 2026, month: 1, day: 1 };
  const [viewYear, setViewYear] = useState(seedParts.year);
  const [viewMonth, setViewMonth] = useState(seedParts.month);
  const [activeDate, setActiveDate] = useState(isoFromParts(seedParts.year, seedParts.month, seedParts.day));
  const [position, setPosition] = useState<PopoverPosition>({
    left: VIEWPORT_MARGIN,
    top: VIEWPORT_MARGIN,
    maxHeight: MAX_POPOVER_HEIGHT,
    placement: "below",
  });

  const reposition = useCallback(() => {
    const trigger = triggerRef.current;
    if (!trigger) return;
    const rect = trigger.getBoundingClientRect();
    const viewportWidth =
      document.documentElement.clientWidth || window.innerWidth || 1024;
    const viewportHeight =
      document.documentElement.clientHeight || window.innerHeight || 768;
    const hasLayoutBox = rect.width > 0 && rect.height > 0;
    if (hasLayoutBox) {
      const visible = visibleTriggerBounds(
        trigger,
        rect,
        viewportWidth,
        viewportHeight,
      );
      if (visible.width <= 0 || visible.height <= 0) {
        // Scrolled fully behind a clipping container: close without moving
        // focus or scrolling, so the user's scroll position stays intact.
        setOpen(false);
        return;
      }
    }

    const popover = popoverRef.current;
    const width = Math.min(
      popover?.offsetWidth || FALLBACK_POPOVER_WIDTH,
      Math.max(200, viewportWidth - VIEWPORT_MARGIN * 2),
    );
    let left = rect.left;
    if (left + width > viewportWidth - VIEWPORT_MARGIN) {
      left = viewportWidth - width - VIEWPORT_MARGIN;
    }
    if (left < VIEWPORT_MARGIN) left = VIEWPORT_MARGIN;

    const metrics = measurePopover(
      popover,
      headerRef.current,
      weekdaysRef.current,
      bodyRef.current,
      gridRef.current,
    );
    const desiredHeight = Math.min(metrics.naturalHeight, MAX_POPOVER_HEIGHT);
    const belowSpace = Math.max(
      0,
      viewportHeight - VIEWPORT_MARGIN - rect.bottom - POPOVER_GAP,
    );
    const aboveSpace = Math.max(
      0,
      rect.top - POPOVER_GAP - VIEWPORT_MARGIN,
    );
    const viewportHeightBudget = Math.max(
      0,
      viewportHeight - VIEWPORT_MARGIN * 2,
    );

    let placement: "below" | "above";
    let top: number;
    let maxHeight: number;
    if (desiredHeight <= belowSpace) {
      placement = "below";
      maxHeight = Math.min(MAX_POPOVER_HEIGHT, belowSpace);
      top = rect.bottom + POPOVER_GAP;
    } else if (desiredHeight <= aboveSpace) {
      placement = "above";
      maxHeight = Math.min(MAX_POPOVER_HEIGHT, aboveSpace);
      const renderedHeight = Math.min(metrics.naturalHeight, maxHeight);
      top = Math.max(
        VIEWPORT_MARGIN,
        rect.top - POPOVER_GAP - renderedHeight,
      );
    } else {
      const bestPlacement = belowSpace >= aboveSpace ? "below" : "above";
      const bestSpace = Math.max(belowSpace, aboveSpace);
      const minUsableHeight = Math.min(
        desiredHeight,
        metrics.chromeHeight + metrics.gridRowHeight * 2,
      );
      if (bestSpace > 0 && bestSpace >= minUsableHeight) {
        placement = bestPlacement;
        maxHeight = Math.min(MAX_POPOVER_HEIGHT, bestSpace);
        if (placement === "below") {
          top = rect.bottom + POPOVER_GAP;
        } else {
          const renderedHeight = Math.min(metrics.naturalHeight, maxHeight);
          top = Math.max(
            VIEWPORT_MARGIN,
            rect.top - POPOVER_GAP - renderedHeight,
          );
        }
      } else {
        // Tiny windows leave too little room above or below the trigger.
        // Clamp the popover inside the viewport (even if it overlaps the
        // trigger) so the header and a scrollable day grid remain reachable.
        placement = bestPlacement;
        maxHeight = Math.min(MAX_POPOVER_HEIGHT, viewportHeightBudget);
        const renderedHeight = Math.min(metrics.naturalHeight, maxHeight);
        const preferredTop =
          placement === "below"
            ? rect.bottom + POPOVER_GAP
            : rect.top - POPOVER_GAP - renderedHeight;
        const maxTop = Math.max(
          VIEWPORT_MARGIN,
          viewportHeight - VIEWPORT_MARGIN - renderedHeight,
        );
        top = Math.max(
          VIEWPORT_MARGIN,
          Math.min(preferredTop, maxTop),
        );
      }
    }
    setPosition({ left, top, maxHeight, placement });
  }, []);

  function requestGridFocus() {
    focusGridRef.current = true;
    setFocusNonce((current) => current + 1);
  }

  function openPicker() {
    if (disabled) return;
    const parts =
      parseIsoDate(value) ??
      parseIsoDate(todayIso) ?? { year: 2026, month: 1, day: 1 };
    const seed = isoFromParts(parts.year, parts.month, parts.day);
    setViewYear(parts.year);
    setViewMonth(parts.month);
    setActiveDate(seed);
    requestGridFocus();
    setOpen(true);
  }

  function closeAndRestore() {
    setOpen(false);
    triggerRef.current?.focus();
  }

  function selectDate(iso: string) {
    // Scope focus restoration to this particular selection. It is cleared
    // after the selection render (sync) or once its busy state clears (async).
    pendingFocusRestoreRef.current = {
      sawDisabled: false,
      cancelled: false,
    };
    setOpen(false);
    triggerRef.current?.focus();
    onChange(iso);
  }

  function shiftViewMonth(deltaMonths: number) {
    const target = new Date(Date.UTC(viewYear, viewMonth - 1 + deltaMonths, 1));
    const nextYear = target.getUTCFullYear();
    const nextMonth = target.getUTCMonth() + 1;
    const currentParts = parseIsoDate(activeDate);
    const day = currentParts
      ? Math.min(currentParts.day, daysInMonth(nextYear, nextMonth))
      : 1;
    setViewYear(nextYear);
    setViewMonth(nextMonth);
    setActiveDate(isoFromParts(nextYear, nextMonth, day));
    requestGridFocus();
  }

  function commitActiveDate(nextIso: string) {
    const parts = parseIsoDate(nextIso);
    if (!parts) return;
    setViewYear(parts.year);
    setViewMonth(parts.month);
    setActiveDate(nextIso);
    requestGridFocus();
  }

  function moveActiveDays(deltaDays: number) {
    const parts = parseIsoDate(activeDate) ?? seedParts;
    const target = new Date(
      Date.UTC(parts.year, parts.month - 1, parts.day + deltaDays),
    );
    commitActiveDate(
      isoFromParts(
        target.getUTCFullYear(),
        target.getUTCMonth() + 1,
        target.getUTCDate(),
      ),
    );
  }

  function moveActiveMonths(deltaMonths: number) {
    const parts = parseIsoDate(activeDate) ?? seedParts;
    const target = new Date(Date.UTC(parts.year, parts.month - 1 + deltaMonths, 1));
    const nextYear = target.getUTCFullYear();
    const nextMonth = target.getUTCMonth() + 1;
    const day = Math.min(parts.day, daysInMonth(nextYear, nextMonth));
    commitActiveDate(isoFromParts(nextYear, nextMonth, day));
  }

  useLayoutEffect(() => {
    if (!open) return;
    reposition();
  }, [open, reposition]);

  useEffect(() => {
    if (!open) return;
    const handleViewportChange = (event: Event) => {
      const target = event.target;
      if (target instanceof Node && popoverRef.current?.contains(target)) {
        return;
      }
      reposition();
    };
    window.addEventListener("resize", handleViewportChange);
    window.addEventListener("scroll", handleViewportChange, true);
    return () => {
      window.removeEventListener("resize", handleViewportChange);
      window.removeEventListener("scroll", handleViewportChange, true);
    };
  }, [open, reposition]);

  useEffect(() => {
    if (!open) return;
    function handlePickerKeyDown(event: KeyboardEvent) {
      if (event.key !== "Escape") return;
      if (event.isComposing || event.keyCode === 229) return;
      event.preventDefault();
      event.stopPropagation();
      closeAndRestore();
    }
    document.addEventListener("keydown", handlePickerKeyDown, true);
    return () =>
      document.removeEventListener("keydown", handlePickerKeyDown, true);
  }, [open]);

  useEffect(() => {
    if (!open) return;
    function handleOutsideMouseDown(event: MouseEvent) {
      const target = event.target as Node | null;
      if (!target) return;
      if (
        triggerRef.current?.contains(target) ||
        popoverRef.current?.contains(target)
      ) {
        return;
      }
      setOpen(false);
    }
    function handleFocusIn(event: FocusEvent) {
      const target = event.target as Node | null;
      if (!target) return;
      if (
        triggerRef.current?.contains(target) ||
        popoverRef.current?.contains(target)
      ) {
        return;
      }
      setOpen(false);
    }
    function handleWindowBlur() {
      setOpen(false);
    }
    document.addEventListener("mousedown", handleOutsideMouseDown);
    document.addEventListener("focusin", handleFocusIn);
    window.addEventListener("blur", handleWindowBlur);
    return () => {
      document.removeEventListener("mousedown", handleOutsideMouseDown);
      document.removeEventListener("focusin", handleFocusIn);
      window.removeEventListener("blur", handleWindowBlur);
    };
  }, [open]);

  useEffect(() => {
    if (disabled) setOpen(false);
  }, [disabled]);

  // Some date changes hit the Rust store asynchronously and briefly disable
  // the input. WebKit blurs a disabled element, so restore focus once the
  // busy state clears — but only for this selection and only when the user
  // has not deliberately moved focus to another control in the meantime.
  useEffect(() => {
    function handleFocusMove(event: FocusEvent) {
      const pending = pendingFocusRestoreRef.current;
      if (!pending) return;
      const target = event.target as Node | null;
      if (!target || target === triggerRef.current) return;
      if (target === document.body || target === document.documentElement) {
        return;
      }
      if (popoverRef.current?.contains(target)) return;
      pending.cancelled = true;
    }
    document.addEventListener("focusin", handleFocusMove, true);
    return () => document.removeEventListener("focusin", handleFocusMove, true);
  }, []);

  useEffect(() => {
    const pending = pendingFocusRestoreRef.current;
    if (!pending) return;
    if (disabled) {
      pending.sawDisabled = true;
      return;
    }
    pendingFocusRestoreRef.current = null;
    if (!pending.sawDisabled || pending.cancelled) return;
    const active = document.activeElement;
    const focusUnclaimed =
      active === null ||
      active === document.body ||
      active === document.documentElement ||
      active === triggerRef.current;
    if (focusUnclaimed && active !== triggerRef.current) {
      triggerRef.current?.focus();
    }
  });

  useEffect(() => {
    if (!open || !focusGridRef.current) return;
    focusGridRef.current = false;
    cellRefs.current[activeDate]?.focus();
  }, [open, activeDate, focusNonce]);

  function handleTriggerClick() {
    if (disabled) return;
    if (open) {
      setOpen(false);
      return;
    }
    openPicker();
  }

  function handleInputChange(event: ChangeEvent<HTMLInputElement>) {
    const next = event.target.value.trim();
    const parts = parseIsoDate(next);
    if (!parts) return;
    setViewYear(parts.year);
    setViewMonth(parts.month);
    setActiveDate(isoFromParts(parts.year, parts.month, parts.day));
    onChange(next);
  }

  function handleTriggerKeyDown(event: ReactKeyboardEvent<HTMLInputElement>) {
    if (disabled) return;
    if (!open) {
      if (
        event.key === "ArrowDown" ||
        event.key === "ArrowUp" ||
        event.key === "Enter" ||
        event.key === " "
      ) {
        event.preventDefault();
        openPicker();
      }
      return;
    }
    if (event.key === "Escape") {
      event.preventDefault();
      closeAndRestore();
    }
  }

  function handlePopoverKeyDown(event: ReactKeyboardEvent<HTMLDivElement>) {
    if (event.key === "Escape") {
      event.preventDefault();
      event.stopPropagation();
      closeAndRestore();
    }
  }

  function handleDayKeyDown(
    event: ReactKeyboardEvent<HTMLButtonElement>,
    iso: string,
  ) {
    switch (event.key) {
      case "ArrowLeft":
        event.preventDefault();
        moveActiveDays(-1);
        break;
      case "ArrowRight":
        event.preventDefault();
        moveActiveDays(1);
        break;
      case "ArrowUp":
        event.preventDefault();
        moveActiveDays(-7);
        break;
      case "ArrowDown":
        event.preventDefault();
        moveActiveDays(7);
        break;
      case "Home": {
        event.preventDefault();
        const parts = parseIsoDate(iso);
        if (parts) {
          const weekday =
            (new Date(
              Date.UTC(parts.year, parts.month - 1, parts.day),
            ).getUTCDay() +
              6) %
            7;
          moveActiveDays(-weekday);
        }
        break;
      }
      case "End": {
        event.preventDefault();
        const parts = parseIsoDate(iso);
        if (parts) {
          const weekday =
            (new Date(
              Date.UTC(parts.year, parts.month - 1, parts.day),
            ).getUTCDay() +
              6) %
            7;
          moveActiveDays(6 - weekday);
        }
        break;
      }
      case "PageUp":
        event.preventDefault();
        moveActiveMonths(event.shiftKey ? -12 : -1);
        break;
      case "PageDown":
        event.preventDefault();
        moveActiveMonths(event.shiftKey ? 12 : 1);
        break;
      case "Enter":
      case " ":
        event.preventDefault();
        selectDate(iso);
        break;
      default:
        break;
    }
  }

  const cells = buildCalendarCells(viewYear, viewMonth);

  return (
    <span className="editorial-date">
      <input
        ref={triggerRef}
        id={id}
        type="text"
        role="combobox"
        className="editorial-date-input"
        aria-label={label}
        aria-haspopup="dialog"
        aria-expanded={open}
        aria-controls={open ? popoverId : undefined}
        aria-autocomplete="none"
        value={value}
        readOnly
        disabled={disabled}
        autoComplete="off"
        spellCheck={false}
        onClick={handleTriggerClick}
        onChange={handleInputChange}
        onKeyDown={handleTriggerKeyDown}
      />
      <svg
        className="editorial-date-icon"
        viewBox="0 0 16 16"
        aria-hidden="true"
        focusable="false"
      >
        <rect x="1.5" y="3" width="13" height="11" />
        <path d="M1.5 6.5h13M5 1.5v3M11 1.5v3M5 9h1M8 9h1M11 9h1M5 11.5h1M8 11.5h1" />
      </svg>
      {open
        ? createPortal(
            <div
              ref={popoverRef}
              id={popoverId}
              className="editorial-date-popover"
              role="dialog"
              aria-label="选择日期"
              data-placement={position.placement}
              style={{
                left: position.left,
                top: position.top,
                maxHeight: position.maxHeight,
              }}
              onKeyDown={handlePopoverKeyDown}
            >
              <div ref={headerRef} className="editorial-date-header">
                <button
                  type="button"
                  className="editorial-date-nav editorial-date-nav-prev-year"
                  aria-label="上一年"
                  onClick={() => shiftViewMonth(-12)}
                >
                  «
                </button>
                <button
                  type="button"
                  className="editorial-date-nav editorial-date-nav-prev-month"
                  aria-label="上个月"
                  onClick={() => shiftViewMonth(-1)}
                >
                  ‹
                </button>
                <p className="editorial-date-title" aria-live="polite">
                  {viewYear}年{viewMonth}月
                </p>
                <button
                  type="button"
                  className="editorial-date-nav editorial-date-nav-next-month"
                  aria-label="下个月"
                  onClick={() => shiftViewMonth(1)}
                >
                  ›
                </button>
                <button
                  type="button"
                  className="editorial-date-nav editorial-date-nav-next-year"
                  aria-label="下一年"
                  onClick={() => shiftViewMonth(12)}
                >
                  »
                </button>
              </div>
              <div ref={bodyRef} className="editorial-date-body">
                <div
                  ref={weekdaysRef}
                  className="editorial-date-weekdays"
                  aria-hidden="true"
                >
                  {WEEKDAY_LABELS.map((weekday) => (
                    <span className="editorial-date-weekday" key={weekday}>
                      {weekday}
                    </span>
                  ))}
                </div>
                <div
                  ref={gridRef}
                  className="editorial-date-grid"
                  role="group"
                  aria-label={`${viewYear}年${viewMonth}月`}
                >
                  {cells.map((cell) => {
                    const parts = parseIsoDate(cell.iso);
                    if (!parts) return null;
                    const selected = cell.iso === value;
                    const today = cell.iso === todayIso;
                    const active = cell.iso === activeDate;
                    return (
                      <button
                        key={cell.iso}
                        ref={(element) => {
                          cellRefs.current[cell.iso] = element;
                        }}
                        type="button"
                        className={`editorial-date-day${
                          cell.inMonth ? "" : " is-outside"
                        }${selected ? " is-selected" : ""}${
                          today ? " is-today" : ""
                        }`}
                        aria-label={dateLabel(parts)}
                        aria-pressed={selected}
                        aria-current={today ? "date" : undefined}
                        tabIndex={active ? 0 : -1}
                        data-date={cell.iso}
                        onClick={() => selectDate(cell.iso)}
                        onKeyDown={(event) =>
                          handleDayKeyDown(event, cell.iso)
                        }
                      >
                        {cell.day}
                      </button>
                    );
                  })}
                </div>
              </div>
            </div>,
            document.body,
          )
        : null}
    </span>
  );
}
