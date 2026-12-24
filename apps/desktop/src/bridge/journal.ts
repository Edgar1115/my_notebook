import { invoke } from "@tauri-apps/api/core";
import {
  COMMANDS,
  type AddRapidEntryRequest,
  type DeleteEntryRequest,
  type JournalSnapshot,
  type LocalDateView,
  type MigrationOutcomeView,
  type MigrationReportView,
  type ShiftLocalDateRequest,
  type ToggleTaskCompletionRequest,
} from "@desktodo/contracts";

export type SnapshotLoader = () => Promise<JournalSnapshot>;

/**
 * The sole bridge from React into the Rust runtime. React never reads or
 * writes journal files itself; all parsing, validation, date arithmetic and
 * persistence happen behind these commands.
 */
export interface JournalBridge {
  loadSnapshot: SnapshotLoader;
  reloadJournal: () => Promise<JournalSnapshot>;
  loadStartupMigrationReport: () => Promise<MigrationReportView | null>;
  retryMigration: () => Promise<MigrationOutcomeView>;
  addRapidEntry: (request: AddRapidEntryRequest) => Promise<JournalSnapshot>;
  toggleTaskCompletion: (
    request: ToggleTaskCompletionRequest,
  ) => Promise<JournalSnapshot>;
  deleteEntry: (request: DeleteEntryRequest) => Promise<JournalSnapshot>;
  shiftLocalDate: (request: ShiftLocalDateRequest) => Promise<LocalDateView>;
}

export const tauriJournalBridge: JournalBridge = {
  loadSnapshot: () => invoke<JournalSnapshot>(COMMANDS.getJournalSnapshot),
  reloadJournal: () => invoke<JournalSnapshot>(COMMANDS.reloadJournal),
  loadStartupMigrationReport: () =>
    invoke<MigrationReportView | null>(COMMANDS.getStartupMigrationReport),
  retryMigration: () =>
    invoke<MigrationOutcomeView>(COMMANDS.retryMigration),
  addRapidEntry: (request) =>
    invoke<JournalSnapshot>(COMMANDS.addRapidEntry, { request }),
  toggleTaskCompletion: (request) =>
    invoke<JournalSnapshot>(COMMANDS.toggleTaskCompletion, { request }),
  deleteEntry: (request) =>
    invoke<JournalSnapshot>(COMMANDS.deleteEntry, { request }),
  shiftLocalDate: (request) =>
    invoke<LocalDateView>(COMMANDS.shiftLocalDate, { request }),
};
