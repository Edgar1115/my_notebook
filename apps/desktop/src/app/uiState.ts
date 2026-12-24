import { useReducer } from "react";
import type { JournalEntryKind, JournalMonth, LocalDateView } from "@desktodo/contracts";

export type PrimaryTab = "journal" | "collections" | "index";
export type JournalMode = "daily" | "monthly" | "future";

export interface RapidDraft {
  text: string;
  kind: JournalEntryKind;
  recordDate: string;
}

export interface CollectionFormState {
  mode: "create" | "rename";
  collectionId: string | null;
  text: string;
}

export interface JournalUiState {
  primaryTab: PrimaryTab;
  journalMode: JournalMode;
  dailyDate: LocalDateView | null;
  monthlyMonth: JournalMonth | null;
  futureAnchor: JournalMonth | null;
  collectionSelectedId: string | null;
  collectionForm: CollectionFormState | null;
  indexQuery: string;
  drafts: Record<string, RapidDraft>;
  scrollPositions: Record<string, number>;
}

export type JournalUiAction =
  | { type: "initializeToday"; today: LocalDateView }
  | { type: "todayChanged"; previousTodayDate: string; today: LocalDateView }
  | { type: "setPrimaryTab"; tab: PrimaryTab }
  | { type: "setJournalMode"; mode: JournalMode }
  | { type: "setDailyDate"; date: LocalDateView }
  | { type: "setMonthlyMonth"; month: JournalMonth }
  | { type: "setFutureAnchor"; month: JournalMonth }
  | { type: "setCollectionSelectedId"; collectionId: string | null }
  | { type: "setCollectionForm"; form: CollectionFormState | null }
  | { type: "setIndexQuery"; query: string }
  | { type: "updateDraft"; scope: string; patch: Partial<RapidDraft> }
  | { type: "clearDraftIfSubmitted"; scope: string; submittedText: string }
  | { type: "setScrollPosition"; key: string; top: number };

export function monthFromDate(iso: string): JournalMonth {
  const [year, month] = iso.split("-").map(Number);
  return { year: year || 1970, month: month || 1 };
}

export function monthKey(month: JournalMonth): string {
  return `${month.year}-${String(month.month).padStart(2, "0")}`;
}

export function dailyDraftScope(date: string): string {
  return `daily:${date}`;
}

export function monthlyDraftScope(month: JournalMonth): string {
  return `monthly:${monthKey(month)}`;
}

export function futureDraftScope(month: JournalMonth): string {
  return `future:${monthKey(month)}`;
}

export function collectionDraftScope(collectionId: string): string {
  return `collection:${collectionId}`;
}

export const EMPTY_RAPID_DRAFT: RapidDraft = {
  text: "",
  kind: "task",
  recordDate: "",
};

export function selectDraft(state: JournalUiState, scope: string): RapidDraft {
  return state.drafts[scope] ?? EMPTY_RAPID_DRAFT;
}

export function createInitialUiState(): JournalUiState {
  return {
    primaryTab: "journal",
    journalMode: "daily",
    dailyDate: null,
    monthlyMonth: null,
    futureAnchor: null,
    collectionSelectedId: null,
    collectionForm: null,
    indexQuery: "",
    drafts: {},
    scrollPositions: {},
  };
}

export function journalUiReducer(
  state: JournalUiState,
  action: JournalUiAction,
): JournalUiState {
  switch (action.type) {
    case "initializeToday": {
      const todayMonth = monthFromDate(action.today.date);
      return {
        ...state,
        dailyDate: state.dailyDate ?? action.today,
        monthlyMonth: state.monthlyMonth ?? todayMonth,
        futureAnchor: state.futureAnchor ?? todayMonth,
      };
    }
    case "todayChanged": {
      if (state.dailyDate?.date !== action.previousTodayDate) return state;
      return { ...state, dailyDate: action.today };
    }
    case "setPrimaryTab":
      return state.primaryTab === action.tab
        ? state
        : { ...state, primaryTab: action.tab };
    case "setJournalMode":
      return state.journalMode === action.mode
        ? state
        : { ...state, journalMode: action.mode };
    case "setDailyDate":
      return state.dailyDate?.date === action.date.date
        ? state
        : { ...state, dailyDate: action.date };
    case "setMonthlyMonth":
      return monthKey(state.monthlyMonth ?? { year: 0, month: 0 }) ===
        monthKey(action.month)
        ? state
        : { ...state, monthlyMonth: action.month };
    case "setFutureAnchor":
      return monthKey(state.futureAnchor ?? { year: 0, month: 0 }) ===
        monthKey(action.month)
        ? state
        : { ...state, futureAnchor: action.month };
    case "setCollectionSelectedId":
      return state.collectionSelectedId === action.collectionId
        ? state
        : { ...state, collectionSelectedId: action.collectionId };
    case "setCollectionForm": {
      if (
        state.collectionForm === action.form ||
        (state.collectionForm &&
          action.form &&
          state.collectionForm.mode === action.form.mode &&
          state.collectionForm.collectionId === action.form.collectionId &&
          state.collectionForm.text === action.form.text)
      ) {
        return state;
      }
      if (!state.collectionForm && !action.form) return state;
      return { ...state, collectionForm: action.form };
    }
    case "setIndexQuery":
      return state.indexQuery === action.query
        ? state
        : { ...state, indexQuery: action.query };
    case "updateDraft": {
      const current = state.drafts[action.scope] ?? EMPTY_RAPID_DRAFT;
      const next = { ...current, ...action.patch };
      if (
        current.text === next.text &&
        current.kind === next.kind &&
        current.recordDate === next.recordDate &&
        state.drafts[action.scope]
      ) {
        return state;
      }
      return {
        ...state,
        drafts: { ...state.drafts, [action.scope]: next },
      };
    }
    case "clearDraftIfSubmitted": {
      const current = state.drafts[action.scope];
      if (!current || current.text !== action.submittedText) return state;
      return {
        ...state,
        drafts: {
          ...state.drafts,
          [action.scope]: { ...current, text: "" },
        },
      };
    }
    case "setScrollPosition": {
      if ((state.scrollPositions[action.key] ?? 0) === action.top) return state;
      return {
        ...state,
        scrollPositions: { ...state.scrollPositions, [action.key]: action.top },
      };
    }
  }
}

export function useJournalUiState() {
  return useReducer(journalUiReducer, undefined, createInitialUiState);
}
