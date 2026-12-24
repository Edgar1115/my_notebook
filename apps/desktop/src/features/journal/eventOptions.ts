import type { JournalCollection, JournalEntry, JournalEntryLocation } from "@desktodo/contracts";

export interface EventOption {
  id: string;
  title: string;
}

export function eventLocationShortTitle(
  location: JournalEntryLocation,
  collectionNames: Map<string, string>,
): string {
  switch (location.kind) {
    case "daily": {
      const [, month, day] = location.date.split("-");
      return `${Number(month)}月${Number(day)}日`;
    }
    case "monthly":
      return `${location.month.year}年${location.month.month}月月志`;
    case "future":
      return `${location.month.year}年${location.month.month}月未来志`;
    case "collection":
      return `合集「${collectionNames.get(location.collectionId) ?? "已删除"}」`;
  }
}

export function eventOptionTitle(
  entry: JournalEntry,
  collectionNames: Map<string, string>,
): string {
  return `○ ${entry.text} · ${eventLocationShortTitle(entry.location, collectionNames)}`;
}

export function buildEventOptions(
  entries: JournalEntry[],
  collections: JournalCollection[],
): EventOption[] {
  const collectionNames = new Map(
    collections.map((collection) => [collection.id, collection.name]),
  );
  return entries
    .filter((entry) => entry.kind === "event")
    .map((entry) => ({
      id: entry.id,
      title: eventOptionTitle(entry, collectionNames),
    }));
}
