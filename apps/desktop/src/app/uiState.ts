import { useReducer } from "react";
import type { JournalEntryKind, JournalMonth, LocalDateView } from "@desktodo/contracts";

export type PrimaryTab = "journal" | "collections" | "index";
export type JournalMode = "daily" | "monthly" | "future";

export interface RapidDraft {
  text: string;
  kind: JournalEntryKind;
  recordDate: string;
  collectionId: string | null;
  eventId: string | null;
}

export interface DailyReflectionDraft {
  text: string;
  baseRevision: number;
  originalText: string;
  conflict: string | null;
}

export interface MonthlyReflectionDraft {
  review: string;
  nextFocus: string;
  baseRevision: number;
  originalReview: string;
  originalNextFocus: string;
  conflict: string | null;
}

export interface CollectionFormState {
  mode: "create" | "rename";
  collectionId: string | null;
  text: string;
  baseRevision: number;
  originalName: string;
  originalColorHex: string | null;
  conflict: string | null;
}

export interface EntryEditDraft {
  entryId: string;
  baseRevision: number;
  originalText: string;
  text: string;
  conflict: string | null;
}

export interface CollectionEditDraft {
  entryId: string;
  baseRevision: number;
  originalCollectionIds: string[];
  selectedCollectionIds: string[];
  conflict: string | null;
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
  dailyReflectionDrafts: Record<string, DailyReflectionDraft>;
  monthlyReflectionDrafts: Record<string, MonthlyReflectionDraft>;
  entryEdits: Record<string, EntryEditDraft>;
  collectionEdits: Record<string, CollectionEditDraft>;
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
  | {
      type: "setCollectionFormConflict";
      collectionId: string;
      conflict: string | null;
    }
  | { type: "setIndexQuery"; query: string }
  | { type: "updateDraft"; scope: string; patch: Partial<RapidDraft> }
  | { type: "clearDraftIfSubmitted"; scope: string; submittedText: string }
  | {
      type: "setDailyReflectionDraft";
      date: string;
      text: string;
      savedText: string;
      baseRevision: number;
    }
  | {
      type: "clearDailyReflectionDraft";
      date: string;
      submittedText?: string;
      savedText?: string;
      baseRevision?: number;
    }
  | { type: "setDailyReflectionConflict"; date: string; conflict: string | null }
  | {
      type: "rebaseDailyReflectionDraft";
      date: string;
      savedText: string;
      baseRevision: number;
    }
  | {
      type: "setMonthlyReflectionDraft";
      month: JournalMonth;
      patch: { review?: string; nextFocus?: string };
      savedReview: string;
      savedNextFocus: string;
      baseRevision: number;
    }
  | {
      type: "clearMonthlyReflectionDraft";
      month: JournalMonth;
      submitted?: { review: string; nextFocus: string };
      savedReview?: string;
      savedNextFocus?: string;
      baseRevision?: number;
    }
  | { type: "setMonthlyReflectionConflict"; month: JournalMonth; conflict: string | null }
  | {
      type: "rebaseMonthlyReflectionDraft";
      month: JournalMonth;
      savedReview: string;
      savedNextFocus: string;
      baseRevision: number;
    }
  | {
      type: "beginEntryEdit";
      entryId: string;
      baseRevision: number;
      originalText: string;
    }
  | { type: "updateEntryEditText"; entryId: string; text: string }
  | { type: "setEntryEditConflict"; entryId: string; conflict: string | null }
  | {
      type: "rebaseEntryEdit";
      entryId: string;
      baseRevision: number;
      originalText: string;
    }
  | { type: "cancelEntryEdit"; entryId: string }
  | {
      type: "beginCollectionEdit";
      entryId: string;
      baseRevision: number;
      originalCollectionIds: string[];
      selectedCollectionIds: string[];
    }
  | {
      type: "updateCollectionEditSelection";
      entryId: string;
      selectedCollectionIds: string[];
    }
  | {
      type: "setCollectionEditConflict";
      entryId: string;
      conflict: string | null;
    }
  | {
      type: "rebaseCollectionEdit";
      entryId: string;
      baseRevision: number;
      originalCollectionIds: string[];
    }
  | { type: "cancelCollectionEdit"; entryId: string }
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

export function collectionsListScrollKey(): string {
  return "collections-list";
}

export function collectionDetailScrollKey(collectionId: string): string {
  return `collection-detail-${collectionId}`;
}

export const EMPTY_RAPID_DRAFT: RapidDraft = {
  text: "",
  kind: "task",
  recordDate: "",
  collectionId: null,
  eventId: null,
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
    dailyReflectionDrafts: {},
    monthlyReflectionDrafts: {},
    entryEdits: {},
    collectionEdits: {},
    scrollPositions: {},
  };
}

function sameCollectionForm(
  lhs: CollectionFormState | null,
  rhs: CollectionFormState | null,
): boolean {
  if (lhs === rhs) return true;
  if (!lhs || !rhs) return false;
  return (
    lhs.mode === rhs.mode &&
    lhs.collectionId === rhs.collectionId &&
    lhs.text === rhs.text &&
    lhs.baseRevision === rhs.baseRevision &&
    lhs.originalName === rhs.originalName &&
    lhs.originalColorHex === rhs.originalColorHex &&
    lhs.conflict === rhs.conflict
  );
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
      if (sameCollectionForm(state.collectionForm, action.form)) return state;
      if (!state.collectionForm && !action.form) return state;
      return { ...state, collectionForm: action.form };
    }
    case "setCollectionFormConflict": {
      const form = state.collectionForm;
      if (
        !form ||
        form.mode !== "rename" ||
        form.collectionId !== action.collectionId ||
        form.conflict === action.conflict
      ) {
        return state;
      }
      return {
        ...state,
        collectionForm: { ...form, conflict: action.conflict },
      };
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
        current.collectionId === next.collectionId &&
        current.eventId === next.eventId &&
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
    case "setDailyReflectionDraft": {
      const current = state.dailyReflectionDrafts[action.date];
      const next: DailyReflectionDraft = current
        ? { ...current, text: action.text }
        : {
            text: action.text,
            baseRevision: action.baseRevision,
            originalText: action.savedText,
            conflict: null,
          };
      if (
        current &&
        current.text === next.text &&
        current.baseRevision === next.baseRevision &&
        current.originalText === next.originalText &&
        current.conflict === next.conflict
      ) {
        return state;
      }
      return {
        ...state,
        dailyReflectionDrafts: {
          ...state.dailyReflectionDrafts,
          [action.date]: next,
        },
      };
    }
    case "clearDailyReflectionDraft": {
      const current = state.dailyReflectionDrafts[action.date];
      if (current === undefined) return state;
      if (
        action.submittedText !== undefined &&
        current.text !== action.submittedText
      ) {
        if (
          action.savedText === undefined ||
          action.baseRevision === undefined
        ) {
          return state;
        }
        // Keep edits made while the request was in flight, but rebase them on
        // the snapshot that was just saved so the next save does not conflict
        // with our own write.
        return {
          ...state,
          dailyReflectionDrafts: {
            ...state.dailyReflectionDrafts,
            [action.date]: {
              ...current,
              baseRevision: action.baseRevision,
              originalText: action.savedText,
              conflict: null,
            },
          },
        };
      }
      const next = { ...state.dailyReflectionDrafts };
      delete next[action.date];
      return { ...state, dailyReflectionDrafts: next };
    }
    case "setDailyReflectionConflict": {
      const current = state.dailyReflectionDrafts[action.date];
      if (!current || current.conflict === action.conflict) return state;
      return {
        ...state,
        dailyReflectionDrafts: {
          ...state.dailyReflectionDrafts,
          [action.date]: { ...current, conflict: action.conflict },
        },
      };
    }
    case "rebaseDailyReflectionDraft": {
      const current = state.dailyReflectionDrafts[action.date];
      if (!current) return state;
      return {
        ...state,
        dailyReflectionDrafts: {
          ...state.dailyReflectionDrafts,
          [action.date]: {
            ...current,
            baseRevision: action.baseRevision,
            originalText: action.savedText,
            conflict: null,
          },
        },
      };
    }
    case "setMonthlyReflectionDraft": {
      const month = monthKey(action.month);
      const current = state.monthlyReflectionDrafts[month];
      // First edit starts from the full saved reflection (both fields), never
      // from empty placeholders, so editing one field keeps the other.
      const next: MonthlyReflectionDraft = current
        ? { ...current, ...action.patch }
        : {
            review: action.savedReview,
            nextFocus: action.savedNextFocus,
            ...action.patch,
            baseRevision: action.baseRevision,
            originalReview: action.savedReview,
            originalNextFocus: action.savedNextFocus,
            conflict: null,
          };
      if (
        current &&
        current.review === next.review &&
        current.nextFocus === next.nextFocus
      ) {
        return state;
      }
      return {
        ...state,
        monthlyReflectionDrafts: {
          ...state.monthlyReflectionDrafts,
          [month]: next,
        },
      };
    }
    case "clearMonthlyReflectionDraft": {
      const month = monthKey(action.month);
      const current = state.monthlyReflectionDrafts[month];
      if (current === undefined) return state;
      if (
        action.submitted &&
        (current.review !== action.submitted.review ||
          current.nextFocus !== action.submitted.nextFocus)
      ) {
        if (
          action.savedReview === undefined ||
          action.savedNextFocus === undefined ||
          action.baseRevision === undefined
        ) {
          return state;
        }
        return {
          ...state,
          monthlyReflectionDrafts: {
            ...state.monthlyReflectionDrafts,
            [month]: {
              ...current,
              baseRevision: action.baseRevision,
              originalReview: action.savedReview,
              originalNextFocus: action.savedNextFocus,
              conflict: null,
            },
          },
        };
      }
      const next = { ...state.monthlyReflectionDrafts };
      delete next[month];
      return { ...state, monthlyReflectionDrafts: next };
    }
    case "setMonthlyReflectionConflict": {
      const month = monthKey(action.month);
      const current = state.monthlyReflectionDrafts[month];
      if (!current || current.conflict === action.conflict) return state;
      return {
        ...state,
        monthlyReflectionDrafts: {
          ...state.monthlyReflectionDrafts,
          [month]: { ...current, conflict: action.conflict },
        },
      };
    }
    case "rebaseMonthlyReflectionDraft": {
      const month = monthKey(action.month);
      const current = state.monthlyReflectionDrafts[month];
      if (!current) return state;
      return {
        ...state,
        monthlyReflectionDrafts: {
          ...state.monthlyReflectionDrafts,
          [month]: {
            ...current,
            baseRevision: action.baseRevision,
            originalReview: action.savedReview,
            originalNextFocus: action.savedNextFocus,
            conflict: null,
          },
        },
      };
    }
    case "beginEntryEdit": {
      if (state.entryEdits[action.entryId]) return state;
      return {
        ...state,
        entryEdits: {
          ...state.entryEdits,
          [action.entryId]: {
            entryId: action.entryId,
            baseRevision: action.baseRevision,
            originalText: action.originalText,
            text: action.originalText,
            conflict: null,
          },
        },
      };
    }
    case "updateEntryEditText": {
      const current = state.entryEdits[action.entryId];
      if (!current || current.text === action.text) return state;
      return {
        ...state,
        entryEdits: {
          ...state.entryEdits,
          [action.entryId]: { ...current, text: action.text },
        },
      };
    }
    case "setEntryEditConflict": {
      const current = state.entryEdits[action.entryId];
      if (!current || current.conflict === action.conflict) return state;
      return {
        ...state,
        entryEdits: {
          ...state.entryEdits,
          [action.entryId]: { ...current, conflict: action.conflict },
        },
      };
    }
    case "rebaseEntryEdit": {
      const current = state.entryEdits[action.entryId];
      if (!current) return state;
      return {
        ...state,
        entryEdits: {
          ...state.entryEdits,
          [action.entryId]: {
            ...current,
            baseRevision: action.baseRevision,
            originalText: action.originalText,
            conflict: null,
          },
        },
      };
    }
    case "cancelEntryEdit": {
      if (!state.entryEdits[action.entryId]) return state;
      const next = { ...state.entryEdits };
      delete next[action.entryId];
      return { ...state, entryEdits: next };
    }
    case "beginCollectionEdit": {
      if (state.collectionEdits[action.entryId]) return state;
      return {
        ...state,
        collectionEdits: {
          ...state.collectionEdits,
          [action.entryId]: {
            entryId: action.entryId,
            baseRevision: action.baseRevision,
            originalCollectionIds: action.originalCollectionIds,
            selectedCollectionIds: action.selectedCollectionIds,
            conflict: null,
          },
        },
      };
    }
    case "updateCollectionEditSelection": {
      const current = state.collectionEdits[action.entryId];
      if (
        !current ||
        (current.selectedCollectionIds.length ===
          action.selectedCollectionIds.length &&
          current.selectedCollectionIds.every(
            (id, index) => id === action.selectedCollectionIds[index],
          ))
      ) {
        return state;
      }
      return {
        ...state,
        collectionEdits: {
          ...state.collectionEdits,
          [action.entryId]: {
            ...current,
            selectedCollectionIds: action.selectedCollectionIds,
          },
        },
      };
    }
    case "setCollectionEditConflict": {
      const current = state.collectionEdits[action.entryId];
      if (!current || current.conflict === action.conflict) return state;
      return {
        ...state,
        collectionEdits: {
          ...state.collectionEdits,
          [action.entryId]: { ...current, conflict: action.conflict },
        },
      };
    }
    case "rebaseCollectionEdit": {
      const current = state.collectionEdits[action.entryId];
      if (!current) return state;
      return {
        ...state,
        collectionEdits: {
          ...state.collectionEdits,
          [action.entryId]: {
            ...current,
            baseRevision: action.baseRevision,
            originalCollectionIds: action.originalCollectionIds,
            conflict: null,
          },
        },
      };
    }
    case "cancelCollectionEdit": {
      if (!state.collectionEdits[action.entryId]) return state;
      const next = { ...state.collectionEdits };
      delete next[action.entryId];
      return { ...state, collectionEdits: next };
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
