# Shared cross-platform fixtures

These JSON files are the shared compatibility samples for the current Swift
implementation and the future Tauri 2 + React + TypeScript + Rust application.
Both stacks must load or migrate the same files with the same observable result.

## Conventions

- UTF-8 JSON. Dates in envelopes are UTC ISO-8601 with milliseconds
  (`2026-12-23T12:00:00.000Z`); legacy parsers also accept ISO-8601 without
  fractional seconds.
- Calendar dates (`LocalDate`) use `yyyy-MM-dd` strings.
- Months (`JournalMonth`) use `{ "year": 2026, "month": 12 }`.
- IDs are UUID strings and must be preserved across load/save and migration.
- Swift encodes optionals by omitting nil keys. Readers must accept omitted
  optional keys and `null` for nullable optional values.
- Unknown fields in a v1 journal are never silently discarded. A reader that
  does not understand a field must refuse writes and leave the original file
  untouched; a future breaking layout requires a new `version`.
- Valid JSON that matches an unknown `version`, contains unknown fields, uses
  unknown enum strings, or is structurally incompatible (missing required
  fields, wrong field types, invalid nested values) enters compatibility write
  protection: writes are refused and the original bytes stay unchanged without
  a corruption backup. Only genuinely malformed JSON syntax uses the
  corruption-backup recovery path.
- When a source file's backup fails during the first legacy migration (no
  existing journal or migration state), the reader must not create an empty
  `journal.json` and must block ordinary journal mutations until migration is
  retried successfully. The failure state is retryable after an app restart.
- Before any migration retry (including after a failed first migration or a
  partial migration), re-check `journal.json` on disk. If a valid journal now
  exists (for example restored by the user), reload it and never overwrite it
  with stale in-memory migration state.
- Legacy weekly reviews imported into a month that already has user-authored
  monthly reflection content must merge into the single monthly reflection:
  keep the user's current review/goals as the leading content, append legacy
  reviews/goals under the explicit markers `【旧版周复盘·迁移合并】` and
  `【旧版周目标·迁移合并】`, and retain the original weekly JSON in
  `legacyDetail.rawJSON`. Repeating the retry must not duplicate the markers or
  historical text, and each month has at most one monthly reflection.

## Files

| File | Purpose | Expected invariants |
| --- | --- | --- |
| `journal/v1-full.json` | Canonical v1 journal | 7 entries (task/event/note, migrated pair, future scheduled task, collection-owned legacy task), 1 collection, daily and monthly reflections; UUIDs, timestamps, event assignment, migration links, collection references and legacy raw JSON survive load/save. |
| `journal/v1-pending-migration.json` | Interrupted migration | Existing todo import is preserved; `migrationState.pendingSources` lists only `weekly-plans.json`; retry imports that file once without re-importing `todos.json`. |
| `journal/v1-unknown-field.json` | Same version, unknown top-level field | Field/compatibility write protection; original bytes must not change and no backup replaces it. |
| `journal/v1-unknown-kind.json` | Same version, unknown entry kind (`futureTask`) | Enum compatibility write protection (not corruption recovery); original bytes and backups stay unchanged, ordinary mutations refused. |
| `journal/v1-unknown-state.json` | Same version, unknown entry state (`paused`) | Enum compatibility write protection (not corruption recovery); original bytes and backups stay unchanged, ordinary mutations refused. |
| `journal/v1-unknown-location.json` | Same version, unknown location kind (`weekly`) | Enum compatibility write protection (not corruption recovery); original bytes and backups stay unchanged, ordinary mutations refused. |
| `journal/v1-missing-field.json` | Valid JSON missing required `monthlyReflections` | Structural compatibility write protection (missing required field); original bytes stay unchanged, no corruption backup, ordinary mutations refused. |
| `journal/v1-type-mismatch.json` | Valid JSON with `entries` as a string | Structural compatibility write protection (wrong field type); original bytes stay unchanged, no corruption backup, ordinary mutations refused. |
| `journal/v1-missing-entry-field.json` | Valid JSON with an entry missing required `text` | Structural compatibility write protection for nested missing required fields; original bytes stay unchanged, no corruption backup. |
| `journal/unsupported-v99.json` | Future schema version | Version incompatibility write protection; original bytes must not change and no backup replaces it. |
| `journal/corrupt.json` | Unparseable JSON | Copied to a unique `journal.corrupt-<epoch>[-n].json` backup, then the store starts empty; existing backups are never deleted. |
| `legacy/todos-v1.json` | Legacy `todos.json` v1 | 2 items (open + completed) migrated as dated tasks with original IDs and read-only legacy detail. |
| `legacy/weekly-plans-v1.json` | Legacy `weekly-plans.json` v1 | 1 category, 1 recurring template, 2 weeks (1 reviewed with execution/manual/actual minutes, 1 exception-only). Migrates to 1 occurrence task, 1 archived template note, 1 archive note, 1 monthly reflection and 3 collections; raw timing/exception history is retained. If the target month already has a user monthly reflection, merge in place with the markers above and keep one monthly reflection. |
| `compat/cross-language-v1.json` | Shared cross-language manifest | Machine-readable expected summary loaded by both Swift and Rust compatibility tests: full-journal UUIDs/timestamps/state/collection references/event assignment/migration links/reflections/raw legacy detail; lossless legacy migration summary; and success/failure classification for all compatibility fixtures. |

## Ownership

- Swift tests (`Tests/DeskTodoCoreTests/`) and Rust tests
  (`crates/desktodo-storage-json/tests/`) read these files directly from the
  repository root (`fixtures/`); TypeScript contract tests use the Rust-generated
  contract. Do not fork copies per stack.
- `fixtures/compat/cross-language-v1.json` is the shared expectation manifest:
  `CrossLanguageCompatibilityTests.swift` and `cross_language_compat.rs` both
  decode it and assert the same semantic summary and failure classifications.
  Schema changes require updating this README, fixtures and both test suites
  together.
