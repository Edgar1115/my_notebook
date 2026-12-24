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

## Files

| File | Purpose | Expected invariants |
| --- | --- | --- |
| `journal/v1-full.json` | Canonical v1 journal | 7 entries (task/event/note, migrated pair, future scheduled task, collection-owned legacy task), 1 collection, daily and monthly reflections; UUIDs, timestamps, event assignment, migration links, collection references and legacy raw JSON survive load/save. |
| `journal/v1-pending-migration.json` | Interrupted migration | Existing todo import is preserved; `migrationState.pendingSources` lists only `weekly-plans.json`; retry imports that file once without re-importing `todos.json`. |
| `journal/v1-unknown-field.json` | Same version, unknown top-level field | Must be rejected for writes as unsupported schema; original bytes must not change. |
| `journal/unsupported-v99.json` | Future schema version | Rejected as unsupported version; original bytes must not be changed and no backup replaces it. |
| `journal/corrupt.json` | Unparseable JSON | Copied to a unique `journal.corrupt-<epoch>[-n].json` backup, then the store starts empty; existing backups are never deleted. |
| `legacy/todos-v1.json` | Legacy `todos.json` v1 | 2 items (open + completed) migrated as dated tasks with original IDs and read-only legacy detail. |
| `legacy/weekly-plans-v1.json` | Legacy `weekly-plans.json` v1 | 1 category, 1 recurring template, 2 weeks (1 reviewed with execution/manual/actual minutes, 1 exception-only). Migrates to 1 occurrence task, 1 archived template note, 1 archive note, 1 monthly reflection and 3 collections; raw timing/exception history is retained. |

## Ownership

- `tests` in Swift read these files from the repository root (`fixtures/`).
- Future Rust core tests and TypeScript contract tests should read the same
  directory; do not fork copies per stack. Schema changes require updating this
  README, fixtures and both test suites together.
