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
const MIN_POPOVER_HEIGHT = 140;

function pad(value: number, length: number): string {
  return String(value).padStart(length, "0");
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
  const cellRefs = useRef<Record<string, HTMLButtonElement | null>>({});
  const focusGridRef = useRef(false);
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
    const viewportWidth = window.innerWidth || 1024;
    const viewportHeight = window.innerHeight || 768;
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

    const belowSpace = Math.max(
      MIN_POPOVER_HEIGHT,
      viewportHeight - rect.bottom - POPOVER_GAP - VIEWPORT_MARGIN,
    );
    const aboveSpace = Math.max(
      MIN_POPOVER_HEIGHT,
      rect.top - POPOVER_GAP - VIEWPORT_MARGIN,
    );
    const naturalHeight = popover?.scrollHeight || FALLBACK_POPOVER_HEIGHT;
    const placement =
      naturalHeight > belowSpace && aboveSpace > belowSpace ? "above" : "below";
    const available = placement === "above" ? aboveSpace : belowSpace;
    const maxHeight = Math.max(
      MIN_POPOVER_HEIGHT,
      Math.min(MAX_POPOVER_HEIGHT, available),
    );
    const renderedHeight = Math.min(naturalHeight, maxHeight);
    const top =
      placement === "above"
        ? Math.max(VIEWPORT_MARGIN, rect.top - POPOVER_GAP - renderedHeight)
        : rect.bottom + POPOVER_GAP;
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
    const handleViewportChange = () => reposition();
    window.addEventListener("resize", handleViewportChange);
    window.addEventListener("scroll", handleViewportChange, true);
    return () => {
      window.removeEventListener("resize", handleViewportChange);
      window.removeEventListener("scroll", handleViewportChange, true);
    };
  }, [open, reposition]);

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
              <div className="editorial-date-header">
                <button
                  type="button"
                  className="editorial-date-nav"
                  aria-label="上一年"
                  onClick={() => shiftViewMonth(-12)}
                >
                  «
                </button>
                <button
                  type="button"
                  className="editorial-date-nav"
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
                  className="editorial-date-nav"
                  aria-label="下个月"
                  onClick={() => shiftViewMonth(1)}
                >
                  ›
                </button>
                <button
                  type="button"
                  className="editorial-date-nav"
                  aria-label="下一年"
                  onClick={() => shiftViewMonth(12)}
                >
                  »
                </button>
              </div>
              <div className="editorial-date-weekdays" aria-hidden="true">
                {WEEKDAY_LABELS.map((weekday) => (
                  <span className="editorial-date-weekday" key={weekday}>
                    {weekday}
                  </span>
                ))}
              </div>
              <div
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
            </div>,
            document.body,
          )
        : null}
    </span>
  );
}
