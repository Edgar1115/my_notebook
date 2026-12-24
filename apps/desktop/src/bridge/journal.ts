import { invoke } from "@tauri-apps/api/core";
import { COMMANDS, type JournalSnapshot } from "@desktodo/contracts";

export type SnapshotLoader = () => Promise<JournalSnapshot>;

/// The only bridge into the desktop runtime for stage 1. It is deliberately
/// read-only: every mutation belongs to the Rust core in later stages.
export const loadJournalSnapshot: SnapshotLoader = () =>
  invoke<JournalSnapshot>(COMMANDS.getJournalSnapshot);
