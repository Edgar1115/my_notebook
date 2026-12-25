import type { CollectionFormState } from "../../app/uiState";
import type {
  EntryDestination,
  FutureRangeRequest,
  FutureRangeView,
  IndexRequest,
  IndexView,
  JournalEntryKind,
  JournalEntry,
  JournalMonth,
  MonthCalendarRequest,
  MonthCalendarView,
  TaskActionOptionsRequest,
  TaskActionOptionsView,
} from "@desktodo/contracts";

export interface Feedback {
  tone: "error" | "info";
  text: string;
}

export interface RapidLogSubmission {
  kind: JournalEntryKind;
  rawText: string;
  recordDate: string | null;
  collectionIds: string[];
  eventId: string | null;
}

export interface ReflectionSaveResult {
  outcome: "saved" | "unchanged" | "failed";
  message?: string;
  conflict?: boolean;
}

export type InlineAction =
  | "migrate"
  | "plan"
  | "move"
  | "collections"
  | "assignEvent";

/**
 * High-level journal operations supplied by App. Each mutation validates the
 * latest snapshot revision in Rust, preserves drafts/panel state on failure,
 * and refreshes the snapshot on success.
 */
export interface JournalActions {
  completeTask: (entryId: string) => Promise<boolean>;
  reopenTask: (entryId: string) => Promise<boolean>;
  cancelTask: (entryId: string) => Promise<boolean>;
  deleteEntry: (entryId: string) => Promise<boolean>;
  migrateEntry: (entryId: string, destination: EntryDestination) => Promise<boolean>;
  moveEntry: (entryId: string, destination: EntryDestination) => Promise<boolean>;
  migrateMonthOpenTasks: (month: JournalMonth, count: number) => Promise<boolean>;
  addMonthlyEntry: (
    month: JournalMonth,
    input: RapidLogSubmission,
  ) => Promise<boolean>;
  addFutureEntry: (
    month: JournalMonth,
    input: RapidLogSubmission,
  ) => Promise<boolean>;
  loadTaskActionOptions: (
    request: TaskActionOptionsRequest,
  ) => Promise<TaskActionOptionsView>;
  loadMonthCalendar: (request: MonthCalendarRequest) => Promise<MonthCalendarView>;
  loadFutureRange: (request: FutureRangeRequest) => Promise<FutureRangeView>;
  beginEntryEdit: (entry: JournalEntry) => void;
  changeEntryEdit: (entryId: string, text: string) => void;
  cancelEntryEdit: (entryId: string) => void;
  saveEntryEdit: (entryId: string) => Promise<boolean>;
  reloadEntryEdit: (entryId: string) => Promise<void>;
  beginCollectionEdit: (entry: JournalEntry) => void;
  changeCollectionEdit: (
    entryId: string,
    selectedCollectionIds: string[],
  ) => void;
  cancelCollectionEdit: (entryId: string) => void;
  saveCollectionEdit: (entryId: string) => Promise<boolean>;
  reloadCollectionEdit: (entryId: string) => Promise<void>;
  reloadJournal: () => Promise<boolean>;
  removeEntryFromCollection: (
    entryId: string,
    collectionId: string,
  ) => Promise<boolean>;
  createCollection: (name: string, colorHex: string | null) => Promise<boolean>;
  updateCollection: (
    collectionId: string,
    name: string,
    colorHex: string | null,
    baseline: {
      baseRevision: number;
      originalName: string;
      originalColorHex: string | null;
    },
  ) => Promise<boolean>;
  reloadCollectionForm: (form: CollectionFormState) => Promise<void>;
  archiveCollection: (
    collectionId: string,
    archived: boolean,
  ) => Promise<boolean>;
  deleteCollection: (collectionId: string) => Promise<boolean>;
  addCollectionEntry: (
    collectionId: string,
    input: RapidLogSubmission,
  ) => Promise<boolean>;
  createCollectionForRapid: (
    name: string,
  ) => Promise<{ collectionId?: string; error?: string }>;
  assignTaskEvent: (
    entryId: string,
    eventId: string | null,
  ) => Promise<boolean>;
  setDailyReflectionDraft: (date: string, text: string) => void;
  clearDailyReflectionDraft: (date: string) => void;
  saveDailyReflection: (date: string, text: string) => Promise<ReflectionSaveResult>;
  reloadDailyReflection: (date: string) => Promise<boolean>;
  setMonthlyReflectionDraft: (
    month: JournalMonth,
    patch: { review?: string; nextFocus?: string },
  ) => void;
  clearMonthlyReflectionDraft: (month: JournalMonth) => void;
  saveMonthlyReflection: (
    month: JournalMonth,
    review: string,
    nextFocus: string,
  ) => Promise<ReflectionSaveResult>;
  reloadMonthlyReflection: (month: JournalMonth) => Promise<boolean>;
  loadIndex: (request: IndexRequest) => Promise<IndexView>;
}
