import type {
  EntryDestination,
  FutureRangeRequest,
  FutureRangeView,
  IndexRequest,
  IndexView,
  JournalEntryKind,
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
}

export type InlineAction = "migrate" | "plan" | "move" | "collections";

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
  editEntry: (entryId: string, text: string) => Promise<boolean>;
  updateEntryCollections: (
    entryId: string,
    collectionIds: string[],
  ) => Promise<boolean>;
  removeEntryFromCollection: (
    entryId: string,
    collectionId: string,
  ) => Promise<boolean>;
  createCollection: (name: string, colorHex: string | null) => Promise<boolean>;
  updateCollection: (
    collectionId: string,
    name: string,
    colorHex: string | null,
  ) => Promise<boolean>;
  archiveCollection: (
    collectionId: string,
    archived: boolean,
  ) => Promise<boolean>;
  deleteCollection: (collectionId: string) => Promise<boolean>;
  addCollectionEntry: (
    collectionId: string,
    input: RapidLogSubmission,
  ) => Promise<boolean>;
  loadIndex: (request: IndexRequest) => Promise<IndexView>;
}
