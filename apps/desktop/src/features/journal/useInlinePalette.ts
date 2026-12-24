import { useEffect, useRef, useState } from "react";
import type {
  JournalEntry,
  TaskActionOptionsRequest,
  TaskActionOptionsView,
} from "@desktodo/contracts";
import type { InlineAction } from "./types";

export interface ActiveInlinePalette {
  entryId: string;
  action: InlineAction;
  request: TaskActionOptionsRequest;
  options: TaskActionOptionsView | null;
  loading: boolean;
  error: string | null;
}

function errorText(error: unknown): string {
  if (typeof error === "string") return error;
  if (error instanceof Error) return error.message;
  return String(error);
}

export function useInlinePalette(
  loadOptions: (request: TaskActionOptionsRequest) => Promise<TaskActionOptionsView>,
) {
  const [palette, setPalette] = useState<ActiveInlinePalette | null>(null);
  const paletteRef = useRef<ActiveInlinePalette | null>(palette);
  paletteRef.current = palette;
  const requestSeq = useRef(0);
  const loadRef = useRef(loadOptions);
  loadRef.current = loadOptions;

  useEffect(
    () => () => {
      requestSeq.current += 1;
    },
    [],
  );

  function fetchOptions(
    entryId: string,
    action: InlineAction,
    request: TaskActionOptionsRequest,
  ) {
    const seq = ++requestSeq.current;
    if (action === "collections" || action === "assignEvent") {
      setPalette({
        entryId,
        action,
        request,
        options: null,
        loading: false,
        error: null,
      });
      return;
    }
    setPalette({
      entryId,
      action,
      request,
      options: null,
      loading: true,
      error: null,
    });
    void loadRef
      .current(request)
      .then((options) => {
        if (seq !== requestSeq.current) return;
        setPalette((current) =>
          current && current.entryId === entryId && current.action === action
            ? { ...current, options, loading: false, error: null }
            : current,
        );
      })
      .catch((error: unknown) => {
        if (seq !== requestSeq.current) return;
        setPalette((current) =>
          current && current.entryId === entryId && current.action === action
            ? { ...current, loading: false, error: errorText(error) }
            : current,
        );
      });
  }

  function togglePalette(
    entry: JournalEntry,
    action: InlineAction,
    request: TaskActionOptionsRequest,
  ) {
    const current = paletteRef.current;
    if (current && current.entryId === entry.id && current.action === action) {
      requestSeq.current += 1;
      setPalette(null);
      return;
    }
    fetchOptions(entry.id, action, request);
  }

  function closePalette() {
    requestSeq.current += 1;
    setPalette(null);
  }

  function retryPalette() {
    const current = paletteRef.current;
    if (!current) return;
    fetchOptions(current.entryId, current.action, current.request);
  }

  return { palette, togglePalette, closePalette, retryPalette };
}
