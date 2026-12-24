import type { JournalEntryKind } from "@desktodo/contracts";

export interface Feedback {
  tone: "error" | "info";
  text: string;
}

export interface RapidLogSubmission {
  kind: JournalEntryKind;
  rawText: string;
  recordDate: string | null;
}
