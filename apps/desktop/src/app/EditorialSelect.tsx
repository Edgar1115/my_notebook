import {
  useCallback,
  useEffect,
  useId,
  useLayoutEffect,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
} from "react";
import { createPortal } from "react-dom";

export interface EditorialSelectOption {
  value: string;
  label: string;
  tone?: "create";
}

interface EditorialSelectProps {
  id?: string;
  label: string;
  menuHeading: string;
  value: string;
  options: EditorialSelectOption[];
  onChange: (value: string) => void;
  disabled?: boolean;
}

interface MenuPosition {
  left: number;
  top: number;
  width: number;
  maxHeight: number;
  placement: "below" | "above";
}

const FALLBACK_MENU_WIDTH = 208;
const VIEWPORT_MARGIN = 8;
const MENU_GAP = 4;
const MAX_MENU_HEIGHT = 272;
const MIN_MENU_HEIGHT = 96;

export function EditorialSelect({
  id,
  label,
  menuHeading,
  value,
  options,
  onChange,
  disabled = false,
}: EditorialSelectProps) {
  const baseId = useId().replace(/[^a-zA-Z0-9_-]/g, "");
  const triggerId = id ?? `${baseId}-trigger`;
  const listboxId = `${baseId}-listbox`;
  const triggerRef = useRef<HTMLButtonElement>(null);
  const menuRef = useRef<HTMLDivElement>(null);
  const optionRefs = useRef<Array<HTMLButtonElement | null>>([]);
  const [open, setOpen] = useState(false);

  const selectedIndex = options.findIndex((option) => option.value === value);
  const resolvedSelectedIndex = selectedIndex >= 0 ? selectedIndex : 0;
  const selectedOption = options[resolvedSelectedIndex];
  const [activeIndex, setActiveIndex] = useState(resolvedSelectedIndex);
  const safeActiveIndex = options.length
    ? Math.min(Math.max(activeIndex, 0), options.length - 1)
    : 0;

  const [position, setPosition] = useState<MenuPosition>({
    left: VIEWPORT_MARGIN,
    top: VIEWPORT_MARGIN,
    width: FALLBACK_MENU_WIDTH,
    maxHeight: MAX_MENU_HEIGHT,
    placement: "below",
  });

  const optionId = (index: number) => `${baseId}-option-${index}`;

  const reposition = useCallback(() => {
    const trigger = triggerRef.current;
    if (!trigger) return;
    const rect = trigger.getBoundingClientRect();
    const viewportWidth = window.innerWidth || 1024;
    const viewportHeight = window.innerHeight || 768;
    const width = Math.max(rect.width, FALLBACK_MENU_WIDTH);
    let left = rect.left;
    if (left + width > viewportWidth - VIEWPORT_MARGIN) {
      left = viewportWidth - width - VIEWPORT_MARGIN;
    }
    if (left < VIEWPORT_MARGIN) left = VIEWPORT_MARGIN;

    const belowSpace = Math.max(
      MIN_MENU_HEIGHT,
      viewportHeight - rect.bottom - MENU_GAP - VIEWPORT_MARGIN,
    );
    const aboveSpace = Math.max(
      MIN_MENU_HEIGHT,
      rect.top - MENU_GAP - VIEWPORT_MARGIN,
    );
    const naturalHeight =
      menuRef.current?.scrollHeight || options.length * 36 + 36;
    const placement =
      naturalHeight > belowSpace && aboveSpace > belowSpace ? "above" : "below";
    const available = placement === "above" ? aboveSpace : belowSpace;
    const maxHeight = Math.max(
      MIN_MENU_HEIGHT,
      Math.min(MAX_MENU_HEIGHT, available),
    );
    const renderedHeight = Math.min(naturalHeight, maxHeight);
    const top =
      placement === "above"
        ? Math.max(VIEWPORT_MARGIN, rect.top - MENU_GAP - renderedHeight)
        : rect.bottom + MENU_GAP;

    setPosition({ left, top, width, maxHeight, placement });
  }, [options.length]);

  function openMenu() {
    if (disabled || options.length === 0) return;
    setActiveIndex(resolvedSelectedIndex);
    setOpen(true);
  }

  function closeMenu() {
    setOpen(false);
  }

  function commitOption(index: number) {
    const option = options[index];
    if (!option) return;
    setOpen(false);
    triggerRef.current?.focus();
    onChange(option.value);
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
    function handleMenuKeyDown(event: KeyboardEvent) {
      if (event.key !== "Escape") return;
      if (event.isComposing || event.keyCode === 229) return;
      event.preventDefault();
      event.stopPropagation();
      setOpen(false);
      triggerRef.current?.focus();
    }
    function handleOutsideMouseDown(event: MouseEvent) {
      const target = event.target as Node | null;
      if (!target) return;
      if (
        triggerRef.current?.contains(target) ||
        menuRef.current?.contains(target)
      ) {
        return;
      }
      setOpen(false);
    }
    function handleWindowBlur() {
      setOpen(false);
    }
    document.addEventListener("keydown", handleMenuKeyDown, true);
    document.addEventListener("mousedown", handleOutsideMouseDown);
    window.addEventListener("blur", handleWindowBlur);
    return () => {
      document.removeEventListener("keydown", handleMenuKeyDown, true);
      document.removeEventListener("mousedown", handleOutsideMouseDown);
      window.removeEventListener("blur", handleWindowBlur);
    };
  }, [open]);

  useEffect(() => {
    if (disabled) setOpen(false);
  }, [disabled]);

  useEffect(() => {
    if (!open) return;
    optionRefs.current[safeActiveIndex]?.scrollIntoView?.({
      block: "nearest",
    });
  }, [open, safeActiveIndex]);

  function handleTriggerClick() {
    if (disabled) return;
    if (open) {
      closeMenu();
      return;
    }
    openMenu();
  }

  function handleTriggerKeyDown(
    event: ReactKeyboardEvent<HTMLButtonElement>,
  ) {
    if (disabled) return;
    if (!open) {
      if (
        event.key === "ArrowDown" ||
        event.key === "ArrowUp" ||
        event.key === "Enter" ||
        event.key === " "
      ) {
        event.preventDefault();
        openMenu();
      }
      return;
    }
    switch (event.key) {
      case "ArrowDown":
        event.preventDefault();
        if (options.length > 0) {
          setActiveIndex((current) => (current + 1) % options.length);
        }
        break;
      case "ArrowUp":
        event.preventDefault();
        if (options.length > 0) {
          setActiveIndex(
            (current) => (current - 1 + options.length) % options.length,
          );
        }
        break;
      case "Home":
        event.preventDefault();
        setActiveIndex(0);
        break;
      case "End":
        event.preventDefault();
        setActiveIndex(Math.max(options.length - 1, 0));
        break;
      case "Enter":
      case " ":
        event.preventDefault();
        commitOption(safeActiveIndex);
        break;
      case "Escape":
        event.preventDefault();
        closeMenu();
        break;
      case "Tab":
        closeMenu();
        break;
      default:
        break;
    }
  }

  return (
    <div className="editorial-select rapid-select">
      <button
        ref={triggerRef}
        id={triggerId}
        type="button"
        role="combobox"
        className="editorial-select-trigger"
        aria-label={label}
        aria-haspopup="listbox"
        aria-expanded={open}
        aria-controls={open ? listboxId : undefined}
        aria-activedescendant={
          open && options.length > 0 ? optionId(safeActiveIndex) : undefined
        }
        disabled={disabled}
        title={selectedOption?.label}
        onClick={handleTriggerClick}
        onKeyDown={handleTriggerKeyDown}
      >
        <span className="editorial-select-value">
          {selectedOption?.label ?? ""}
        </span>
        <svg
          className="editorial-select-chevron"
          width="10"
          height="6"
          viewBox="0 0 10 6"
          aria-hidden="true"
          focusable="false"
        >
          <path d="M1 1l4 4 4-4" />
        </svg>
      </button>
      {open
        ? createPortal(
            <div
              ref={menuRef}
              className="editorial-select-menu"
              data-placement={position.placement}
              style={{
                left: position.left,
                top: position.top,
                width: position.width,
                maxHeight: position.maxHeight,
              }}
            >
              <p className="editorial-select-heading" aria-hidden="true">
                {menuHeading}
              </p>
              <div
                id={listboxId}
                className="editorial-select-list"
                role="listbox"
                aria-label={label}
              >
                {options.map((option, index) => {
                  const selected = option.value === value;
                  const active = index === safeActiveIndex;
                  return (
                    <button
                      key={`${option.value}-${index}`}
                      ref={(element) => {
                        optionRefs.current[index] = element;
                      }}
                      id={optionId(index)}
                      type="button"
                      role="option"
                      aria-selected={selected}
                      tabIndex={-1}
                      className={`editorial-select-option${
                        active ? " is-active" : ""
                      }${selected ? " is-selected" : ""}${
                        option.tone === "create" ? " is-create" : ""
                      }`}
                      onMouseDown={(event) => event.preventDefault()}
                      onMouseEnter={() => setActiveIndex(index)}
                      onClick={() => commitOption(index)}
                    >
                      <span
                        className="editorial-select-mark"
                        aria-hidden="true"
                      >
                        {selected ? "◆" : ""}
                      </span>
                      <span className="editorial-select-option-label">
                        {option.label}
                      </span>
                    </button>
                  );
                })}
              </div>
            </div>,
            document.body,
          )
        : null}
    </div>
  );
}
