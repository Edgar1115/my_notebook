import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import {
  COMMANDS,
  DESKTOP_EVENTS,
  type DesktopSettingsView,
  type SetAlwaysOnTopRequest,
  type UpdateAppearanceRequest,
  type AddCollectionEntryRequest,
  type AddFutureEntryRequest,
  type AddMonthlyEntryRequest,
  type AddRapidEntryRequest,
  type ArchiveCollectionRequest,
  type CancelEntryRequest,
  type CreateCollectionRequest,
  type DeleteCollectionRequest,
  type DeleteEntryRequest,
  type IndexRequest,
  type IndexView,
  type ReflectionSaveView,
  type RemoveEntryFromCollectionRequest,
  type SaveDailyReflectionRequest,
  type SaveMonthlyReflectionRequest,
  type SetTaskEventRequest,
  type UpdateCollectionRequest,
  type UpdateEntryCollectionsRequest,
  type UpdateEntryRequest,
  type FutureRangeRequest,
  type FutureRangeView,
  type JournalSnapshot,
  type LocalDateView,
  type MigrateEntryRequest,
  type MigrateMonthOpenTasksRequest,
  type MigrationOutcomeView,
  type MigrationReportView,
  type MonthCalendarRequest,
  type MonthCalendarView,
  type MoveEntryRequest,
  type ReopenEntryRequest,
  type ShiftLocalDateRequest,
  type TaskActionOptionsRequest,
  type TaskActionOptionsView,
  type ToggleTaskCompletionRequest,
} from "@desktodo/contracts";

export type SnapshotLoader = () => Promise<JournalSnapshot>;

export interface DesktopEventHandlers {
  onSettingsChanged?: (settings: DesktopSettingsView) => void;
  onCommand?: (command: string) => void;
}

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
  addMonthlyEntry: (request: AddMonthlyEntryRequest) => Promise<JournalSnapshot>;
  addFutureEntry: (request: AddFutureEntryRequest) => Promise<JournalSnapshot>;
  cancelEntry: (request: CancelEntryRequest) => Promise<JournalSnapshot>;
  reopenEntry: (request: ReopenEntryRequest) => Promise<JournalSnapshot>;
  migrateEntry: (request: MigrateEntryRequest) => Promise<JournalSnapshot>;
  moveEntry: (request: MoveEntryRequest) => Promise<JournalSnapshot>;
  migrateMonthOpenTasks: (
    request: MigrateMonthOpenTasksRequest,
  ) => Promise<JournalSnapshot>;
  getMonthCalendar: (request: MonthCalendarRequest) => Promise<MonthCalendarView>;
  getFutureRange: (request: FutureRangeRequest) => Promise<FutureRangeView>;
  getTaskActionOptions: (
    request: TaskActionOptionsRequest,
  ) => Promise<TaskActionOptionsView>;
  createCollection: (request: CreateCollectionRequest) => Promise<JournalSnapshot>;
  updateCollection: (request: UpdateCollectionRequest) => Promise<JournalSnapshot>;
  archiveCollection: (request: ArchiveCollectionRequest) => Promise<JournalSnapshot>;
  deleteCollection: (request: DeleteCollectionRequest) => Promise<JournalSnapshot>;
  addCollectionEntry: (request: AddCollectionEntryRequest) => Promise<JournalSnapshot>;
  updateEntry: (request: UpdateEntryRequest) => Promise<JournalSnapshot>;
  updateEntryCollections: (
    request: UpdateEntryCollectionsRequest,
  ) => Promise<JournalSnapshot>;
  removeEntryFromCollection: (
    request: RemoveEntryFromCollectionRequest,
  ) => Promise<JournalSnapshot>;
  setTaskEvent: (request: SetTaskEventRequest) => Promise<JournalSnapshot>;
  saveDailyReflection: (
    request: SaveDailyReflectionRequest,
  ) => Promise<ReflectionSaveView>;
  saveMonthlyReflection: (
    request: SaveMonthlyReflectionRequest,
  ) => Promise<ReflectionSaveView>;
  getIndex: (request: IndexRequest) => Promise<IndexView>;
  getDesktopSettings: () => Promise<DesktopSettingsView>;
  updateAppearance: (
    request: UpdateAppearanceRequest,
  ) => Promise<DesktopSettingsView>;
  setAlwaysOnTop: (
    request: SetAlwaysOnTopRequest,
  ) => Promise<DesktopSettingsView>;
  resetWindowSize: () => Promise<DesktopSettingsView>;
  resetWindowPosition: () => Promise<DesktopSettingsView>;
  retrySettingsSave: () => Promise<DesktopSettingsView>;
  hideMainWindow: () => Promise<void>;
  quitApp: () => Promise<void>;
  /** Subscribes to native menu/tray events; returns an unsubscribe cleanup. */
  subscribeDesktopEvents: (handlers: DesktopEventHandlers) => () => void;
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
  addMonthlyEntry: (request) =>
    invoke<JournalSnapshot>(COMMANDS.addMonthlyEntry, { request }),
  addFutureEntry: (request) =>
    invoke<JournalSnapshot>(COMMANDS.addFutureEntry, { request }),
  cancelEntry: (request) =>
    invoke<JournalSnapshot>(COMMANDS.cancelEntry, { request }),
  reopenEntry: (request) =>
    invoke<JournalSnapshot>(COMMANDS.reopenEntry, { request }),
  migrateEntry: (request) =>
    invoke<JournalSnapshot>(COMMANDS.migrateEntry, { request }),
  moveEntry: (request) =>
    invoke<JournalSnapshot>(COMMANDS.moveEntry, { request }),
  migrateMonthOpenTasks: (request) =>
    invoke<JournalSnapshot>(COMMANDS.migrateMonthOpenTasks, { request }),
  getMonthCalendar: (request) =>
    invoke<MonthCalendarView>(COMMANDS.getMonthCalendar, { request }),
  getFutureRange: (request) =>
    invoke<FutureRangeView>(COMMANDS.getFutureRange, { request }),
  getTaskActionOptions: (request) =>
    invoke<TaskActionOptionsView>(COMMANDS.getTaskActionOptions, { request }),
  createCollection: (request) =>
    invoke<JournalSnapshot>(COMMANDS.createCollection, { request }),
  updateCollection: (request) =>
    invoke<JournalSnapshot>(COMMANDS.updateCollection, { request }),
  archiveCollection: (request) =>
    invoke<JournalSnapshot>(COMMANDS.archiveCollection, { request }),
  deleteCollection: (request) =>
    invoke<JournalSnapshot>(COMMANDS.deleteCollection, { request }),
  addCollectionEntry: (request) =>
    invoke<JournalSnapshot>(COMMANDS.addCollectionEntry, { request }),
  updateEntry: (request) =>
    invoke<JournalSnapshot>(COMMANDS.updateEntry, { request }),
  updateEntryCollections: (request) =>
    invoke<JournalSnapshot>(COMMANDS.updateEntryCollections, { request }),
  removeEntryFromCollection: (request) =>
    invoke<JournalSnapshot>(COMMANDS.removeEntryFromCollection, { request }),
  setTaskEvent: (request) =>
    invoke<JournalSnapshot>(COMMANDS.setTaskEvent, { request }),
  saveDailyReflection: (request) =>
    invoke<ReflectionSaveView>(COMMANDS.saveDailyReflection, { request }),
  saveMonthlyReflection: (request) =>
    invoke<ReflectionSaveView>(COMMANDS.saveMonthlyReflection, { request }),
  getIndex: (request) => invoke<IndexView>(COMMANDS.getIndex, { request }),
  getDesktopSettings: () =>
    invoke<DesktopSettingsView>(COMMANDS.getDesktopSettings),
  updateAppearance: (request) =>
    invoke<DesktopSettingsView>(COMMANDS.updateAppearance, { request }),
  setAlwaysOnTop: (request) =>
    invoke<DesktopSettingsView>(COMMANDS.setAlwaysOnTop, { request }),
  resetWindowSize: () =>
    invoke<DesktopSettingsView>(COMMANDS.resetWindowSize),
  resetWindowPosition: () =>
    invoke<DesktopSettingsView>(COMMANDS.resetWindowPosition),
  retrySettingsSave: () =>
    invoke<DesktopSettingsView>(COMMANDS.retrySettingsSave),
  hideMainWindow: () => invoke<void>(COMMANDS.hideMainWindow),
  quitApp: () => invoke<void>(COMMANDS.quitApp),
  subscribeDesktopEvents: (handlers) => {
    let disposed = false;
    let unlistenSettings: (() => void) | undefined;
    let unlistenCommand: (() => void) | undefined;
    const cleanup = () => {
      disposed = true;
      unlistenSettings?.();
      unlistenCommand?.();
      unlistenSettings = undefined;
      unlistenCommand = undefined;
    };
    void (async () => {
      try {
        const unlisten = await listen<DesktopSettingsView>(
          DESKTOP_EVENTS.settingsChanged,
          (event) => {
            if (!disposed) {
              handlers.onSettingsChanged?.(
                event.payload as DesktopSettingsView,
              );
            }
          },
        );
        if (disposed) {
          unlisten();
          return;
        }
        unlistenSettings = unlisten;
        const commandUnlisten = await listen<string>(
          DESKTOP_EVENTS.command,
          (event) => {
            if (!disposed) handlers.onCommand?.(event.payload);
          },
        );
        if (disposed) {
          commandUnlisten();
          return;
        }
        unlistenCommand = commandUnlisten;
      } catch {
        // Browser/jsdom preview or restricted environments have no Tauri
        // event bridge; the in-app keyboard fallback still works.
      }
    })();
    return cleanup;
  },
};
