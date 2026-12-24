import Foundation

public struct JournalMigrationSource: Codable, Equatable {
    public var fileName: String
    public var backupFileName: String
    public var itemCount: Int

    public init(fileName: String, backupFileName: String, itemCount: Int) {
        self.fileName = fileName
        self.backupFileName = backupFileName
        self.itemCount = itemCount
    }
}

public struct JournalMigrationState: Codable, Equatable {
    public var migratedAt: Date
    public var sources: [JournalMigrationSource]
    public var issues: [String]

    public init(
        migratedAt: Date = Date(),
        sources: [JournalMigrationSource] = [],
        issues: [String] = []
    ) {
        self.migratedAt = migratedAt
        self.sources = sources
        self.issues = issues
    }
}

struct JournalMigrationPayload {
    var entries: [JournalEntry]
    var collections: [JournalCollection]
    var dailyReflections: [JournalDailyReflection] = []
    var monthlyReflections: [JournalMonthlyReflection] = []
    var migrationState: JournalMigrationState
}

/// JSON-backed bullet journal storage. All mutations are synchronous and
/// atomic; a failed write rolls the in-memory state back to the previous
/// snapshot and surfaces the error through `lastSaveError`/`onError`.
public final class BulletJournalStore {
    private struct FileEnvelope: Codable {
        var version: Int
        var entries: [JournalEntry]
        var collections: [JournalCollection]
        var dailyReflections: [JournalDailyReflection]
        var monthlyReflections: [JournalMonthlyReflection]
        var migrationState: JournalMigrationState?
    }

    private struct Snapshot {
        let entries: [JournalEntry]
        let collections: [JournalCollection]
        let dailyReflections: [JournalDailyReflection]
        let monthlyReflections: [JournalMonthlyReflection]
        let migrationState: JournalMigrationState?
    }

    private enum StoreError: Error, CustomStringConvertible {
        case unsupportedVersion(Int)
        case writesBlocked

        var description: String {
            switch self {
            case .unsupportedVersion(let version):
                return "版本不受支持（v\(version)）"
            case .writesBlocked:
                return "原始数据文件无法备份，已禁止覆盖原文件"
            }
        }
    }

    public static let currentVersion = 1

    public let fileURL: URL
    public let calendar: Calendar
    public private(set) var entries: [JournalEntry] = []
    public private(set) var collections: [JournalCollection] = []
    public private(set) var dailyReflections: [JournalDailyReflection] = []
    public private(set) var monthlyReflections: [JournalMonthlyReflection] = []
    public private(set) var migrationState: JournalMigrationState?
    public private(set) var lastLoadIssue: String?
    public private(set) var lastSaveError: String?

    public var onChange: (() -> Void)?
    public var onError: ((String) -> Void)?

    private let fileManager: FileManager
    private let now: () -> Date
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var writesBlocked = false

    public init(
        fileURL: URL,
        calendar: Calendar = .weeklyPlan(),
        fileManager: FileManager = .default,
        now: @escaping () -> Date = Date.init
    ) {
        self.fileURL = fileURL
        self.calendar = calendar
        self.fileManager = fileManager
        self.now = now

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(fractional.string(from: date))
        }
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = fractional.date(from: raw) ?? plain.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date: \(raw)"
            )
        }
        self.decoder = decoder
    }

    // MARK: - Persistence

    public func load() {
        lastLoadIssue = nil
        lastSaveError = nil
        writesBlocked = false
        guard fileManager.fileExists(atPath: fileURL.path) else {
            entries = []
            collections = []
            dailyReflections = []
            monthlyReflections = []
            migrationState = nil
            // Create the versioned journal file immediately so the data
            // location is stable even before the first entry is logged.
            try? persist()
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let envelope = try decoder.decode(FileEnvelope.self, from: data)
            guard envelope.version == Self.currentVersion else {
                throw StoreError.unsupportedVersion(envelope.version)
            }
            entries = envelope.entries
            collections = envelope.collections
            dailyReflections = envelope.dailyReflections
            monthlyReflections = envelope.monthlyReflections
            migrationState = envelope.migrationState
        } catch {
            recoverFromCorruptFile(reason: (error as? StoreError)?.description ?? "格式错误")
        }
    }

    private func recoverFromCorruptFile(reason: String) {
        entries = []
        collections = []
        dailyReflections = []
        monthlyReflections = []
        migrationState = nil
        let stamp = Int(now().timeIntervalSince1970)
        let base = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension.isEmpty ? "json" : fileURL.pathExtension
        let backupURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent("\(base).corrupt-\(stamp).\(ext)")
        do {
            if fileManager.fileExists(atPath: backupURL.path) {
                try fileManager.removeItem(at: backupURL)
            }
            try fileManager.copyItem(at: fileURL, to: backupURL)
            lastLoadIssue = "日志文件损坏（\(reason)），已备份为 \(backupURL.lastPathComponent) 并重新开始"
        } catch {
            writesBlocked = true
            lastLoadIssue = "日志文件损坏（\(reason)），且备份失败，已禁止写入以保护原文件"
        }
    }

    private func snapshot() -> Snapshot {
        Snapshot(
            entries: entries,
            collections: collections,
            dailyReflections: dailyReflections,
            monthlyReflections: monthlyReflections,
            migrationState: migrationState
        )
    }

    private func restore(_ snapshot: Snapshot) {
        entries = snapshot.entries
        collections = snapshot.collections
        dailyReflections = snapshot.dailyReflections
        monthlyReflections = snapshot.monthlyReflections
        migrationState = snapshot.migrationState
    }

    private func persist() throws {
        guard !writesBlocked else { throw StoreError.writesBlocked }
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let envelope = FileEnvelope(
            version: Self.currentVersion,
            entries: entries,
            collections: collections,
            dailyReflections: dailyReflections,
            monthlyReflections: monthlyReflections,
            migrationState: migrationState
        )
        let data = try encoder.encode(envelope)
        try data.write(to: fileURL, options: [.atomic])
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// Persists the current state; on failure restores `previous` so callers
    /// never observe in-memory changes that did not reach disk.
    @discardableResult
    private func commit(restoring previous: Snapshot) -> Bool {
        do {
            try persist()
            lastSaveError = nil
            onChange?()
            return true
        } catch {
            restore(previous)
            let message = "保存失败：\(error.localizedDescription)"
            lastSaveError = message
            onError?(message)
            onChange?()
            return false
        }
    }

    // MARK: - Queries

    public var today: LocalDate {
        LocalDate(date: now(), calendar: calendar)
    }

    public func entry(id: UUID) -> JournalEntry? {
        entries.first(where: { $0.id == id })
    }

    public func entries(at location: JournalEntryLocation) -> [JournalEntry] {
        entries.filter { $0.location == location }
    }

    public func dailyEntries(on date: LocalDate) -> [JournalEntry] {
        entries(at: .daily(date))
    }

    public func monthlyEntries(in month: JournalMonth) -> [JournalEntry] {
        entries(at: .monthly(month))
    }

    public func futureEntries(in month: JournalMonth) -> [JournalEntry] {
        entries(at: .future(month))
    }

    public func collection(id: UUID) -> JournalCollection? {
        collections.first(where: { $0.id == id })
    }

    /// Entries owned by a collection plus entries from logs that were
    /// referenced into it, in creation order without duplicates.
    public func collectionEntries(id: UUID) -> [JournalEntry] {
        entries.filter { entry in
            entry.location == .collection(id) || entry.collectionIds.contains(id)
        }
    }

    public func openTasks(at location: JournalEntryLocation) -> [JournalEntry] {
        entries.filter { $0.location == location && $0.isOpenTask }
    }

    /// All events that a task can optionally belong to.
    public func eventEntries() -> [JournalEntry] {
        entries.filter { $0.kind == .event }
    }

    /// Tasks assigned to an event (including completed/cancelled ones).
    public func tasks(assignedToEvent eventID: UUID) -> [JournalEntry] {
        entries.filter { $0.kind == .task && $0.eventId == eventID }
    }

    /// Open tasks logged inside a month's daily or monthly logs (not future
    /// log items, which are scheduled separately).
    public func openTasks(in month: JournalMonth) -> [JournalEntry] {
        entries.filter { entry in
            guard entry.isOpenTask else { return false }
            switch entry.location {
            case .daily(let date): return JournalMonth(date: date) == month
            case .monthly(let entryMonth): return entryMonth == month
            case .future, .collection: return false
            }
        }
    }

    public func activeDates(in month: JournalMonth) -> Set<LocalDate> {
        var dates = Set<LocalDate>()
        for entry in entries {
            if case .daily(let date) = entry.location,
               JournalMonth(date: date) == month {
                dates.insert(date)
            }
        }
        for reflection in dailyReflections where JournalMonth(date: reflection.date) == month {
            dates.insert(reflection.date)
        }
        return dates
    }

    public func dailyEntryCounts(in month: JournalMonth) -> [LocalDate: Int] {
        var counts: [LocalDate: Int] = [:]
        for entry in entries {
            if case .daily(let date) = entry.location,
               JournalMonth(date: date) == month {
                counts[date, default: 0] += 1
            }
        }
        return counts
    }

    public func dailyReflection(on date: LocalDate) -> JournalDailyReflection? {
        dailyReflections.first(where: { $0.date == date })
    }

    public func monthlyReflection(for month: JournalMonth) -> JournalMonthlyReflection? {
        monthlyReflections.first(where: { $0.month == month })
    }

    /// Derived index over every entry, daily/monthly reflection. Collection
    /// definitions and all logs are searched from this single source.
    public func indexItems(matching query: String = "") -> [JournalIndexItem] {
        var items: [JournalIndexItem] = []
        for entry in entries {
            let target = JournalIndexTarget(location: entry.location)
            let locationText: String
            switch entry.location {
            case .daily(let date):
                locationText = "日记 · \(date.iso)"
            case .monthly(let month):
                locationText = "月志 · \(month.title)"
            case .future(let month):
                locationText = "未来志 · \(month.title)"
            case .collection(let id):
                locationText = "合集 · \(collection(id: id)?.name ?? "已删除合集")"
            }
            let stateText = entry.kind == .task ? " · \(entry.state.title)" : ""
            let kindText = entry.kind.title + stateText
            let month = entry.location.month
                ?? JournalMonth(date: entry.createdAt, calendar: calendar)
            var searchParts = [entry.text, kindText, locationText]
            var eventSuffix = ""
            if entry.kind == .task,
               let eventID = entry.eventId,
               let parentEvent = self.entry(id: eventID),
               parentEvent.kind == .event {
                searchParts.append("归属事件 \(parentEvent.text)")
                eventSuffix = " · 归属事件：\(parentEvent.text)"
            }
            if let legacy = entry.legacyDetail {
                searchParts.append(legacy.source)
                searchParts.append(legacy.summary)
            }
            items.append(
                JournalIndexItem(
                    id: "entry-\(entry.id.uuidString)",
                    entryId: entry.id,
                    title: entry.text,
                    detail: "\(entry.kind.symbol) \(kindText) · \(locationText)\(eventSuffix)",
                    month: month,
                    timestamp: entry.updatedAt,
                    target: target,
                    isReflection: false,
                    searchText: searchParts.joined(separator: "\n")
                )
            )
        }
        for reflection in dailyReflections where !reflection.text.isEmpty {
            items.append(
                JournalIndexItem(
                    id: "daily-\(reflection.date.iso)",
                    entryId: nil,
                    title: reflection.text,
                    detail: "日反思 · \(reflection.date.iso)",
                    month: JournalMonth(date: reflection.date),
                    timestamp: reflection.updatedAt,
                    target: .daily(reflection.date),
                    isReflection: true,
                    searchText: "日反思 \(reflection.date.iso)\n\(reflection.text)"
                )
            )
        }
        for reflection in monthlyReflections where !reflection.review.isEmpty || !reflection.nextFocus.isEmpty {
            let joined = [reflection.review, reflection.nextFocus]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            items.append(
                JournalIndexItem(
                    id: "monthly-\(reflection.month.iso)",
                    entryId: nil,
                    title: joined,
                    detail: "月度反思 · \(reflection.month.title)",
                    month: reflection.month,
                    timestamp: reflection.updatedAt,
                    target: .monthly(reflection.month),
                    isReflection: true,
                    searchText: "月度反思 \(reflection.month.title)\n\(joined)"
                )
            )
        }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = needle.isEmpty
            ? items
            : items.filter { $0.searchText.lowercased().contains(needle) }
        return filtered.sorted { lhs, rhs in
            if lhs.month != rhs.month { return lhs.month > rhs.month }
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Entry mutations

    @discardableResult
    public func addEntry(
        kind: JournalEntryKind,
        text: String,
        location: JournalEntryLocation,
        collectionIds: [UUID] = [],
        eventId: UUID? = nil
    ) -> JournalEntry? {
        let normalized = JournalValidation.normalizeLine(text)
        guard !normalized.isEmpty else { return nil }
        if let eventId {
            guard kind == .task,
                  let parentEvent = entry(id: eventId),
                  parentEvent.kind == .event else {
                return nil
            }
        }
        var ownerCollectionID: UUID?
        if case .collection(let id) = location {
            guard let owner = collection(id: id) else { return nil }
            ownerCollectionID = owner.id
        }
        // Every optional reference must point to an active collection. The
        // owning collection is already implied by `location` and is not
        // duplicated in `collectionIds`.
        var references: [UUID] = []
        for id in collectionIds {
            guard let target = collection(id: id), !target.isArchived else { return nil }
            if id == ownerCollectionID || references.contains(id) { continue }
            references.append(id)
        }
        let timestamp = now()
        let entry = JournalEntry(
            kind: kind,
            state: .open,
            text: normalized,
            location: location,
            collectionIds: references,
            eventId: kind == .task ? eventId : nil,
            createdAt: timestamp
        )
        let before = snapshot()
        entries.append(entry)
        return commit(restoring: before) ? entry : nil
    }

    @discardableResult
    public func updateEntry(id: UUID, text: String? = nil, kind: JournalEntryKind? = nil) -> Bool {
        let normalized = text.map(JournalValidation.normalizeLine)
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        if let normalized, normalized.isEmpty { return false }
        let oldKind = entries[index].kind
        let nextText = normalized ?? entries[index].text
        let nextKind = kind ?? oldKind
        guard nextText != entries[index].text || nextKind != oldKind else {
            return false
        }
        let timestamp = now()
        var updated = entries[index]
        updated.text = nextText
        if nextKind != oldKind {
            updated.kind = nextKind
            if nextKind != .task || oldKind != .task {
                updated.state = .open
            }
            if nextKind != .task {
                updated.eventId = nil
            }
        }
        updated.updatedAt = timestamp
        let before = snapshot()
        if oldKind == .event && nextKind != .event {
            // Turning an event into a task/note detaches tasks that belonged to it.
            for i in entries.indices where i != index && entries[i].eventId == id {
                entries[i].eventId = nil
                entries[i].updatedAt = timestamp
            }
        }
        entries[index] = updated
        return commit(restoring: before)
    }

    /// Assigns a task to an existing event, or clears the assignment when
    /// `eventID` is nil. Only tasks can belong to an event.
    @discardableResult
    public func setTaskEvent(id: UUID, eventID: UUID?) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].kind == .task else {
            return false
        }
        if let eventID {
            guard let parentEvent = entry(id: eventID),
                  parentEvent.kind == .event else {
                return false
            }
        }
        guard entries[index].eventId != eventID else { return false }
        let before = snapshot()
        entries[index].eventId = eventID
        entries[index].updatedAt = now()
        return commit(restoring: before)
    }

    /// Completes an open task or reopens a completed one.
    @discardableResult
    public func toggleTaskCompletion(id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].kind == .task,
              entries[index].state == .open || entries[index].state == .completed else {
            return false
        }
        let before = snapshot()
        entries[index].state = entries[index].state == .completed ? .open : .completed
        entries[index].updatedAt = now()
        return commit(restoring: before)
    }

    @discardableResult
    public func setTaskState(id: UUID, state: JournalEntryState) -> Bool {
        guard state == .open || state == .completed || state == .cancelled else { return false }
        guard let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].kind == .task,
              entries[index].state != state else {
            return false
        }
        guard entries[index].state == .open
                || entries[index].state == .completed
                || entries[index].state == .cancelled else {
            return false
        }
        let before = snapshot()
        entries[index].state = state
        entries[index].updatedAt = now()
        return commit(restoring: before)
    }

    @discardableResult
    public func cancelEntry(id: UUID) -> Bool {
        guard entry(id: id)?.isOpenTask == true else { return false }
        return setTaskState(id: id, state: .cancelled)
    }

    @discardableResult
    public func reopenEntry(id: UUID) -> Bool {
        guard let current = entry(id: id),
              current.kind == .task,
              current.state == .completed || current.state == .cancelled else {
            return false
        }
        return setTaskState(id: id, state: .open)
    }

    @discardableResult
    public func deleteEntry(id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        let before = snapshot()
        let removedKind = entries[index].kind
        entries.remove(at: index)
        let timestamp = now()
        for i in entries.indices {
            if entries[i].migratedFromId == id { entries[i].migratedFromId = nil }
            if entries[i].migratedToId == id { entries[i].migratedToId = nil }
            if removedKind == .event && entries[i].eventId == id {
                entries[i].eventId = nil
                entries[i].updatedAt = timestamp
            }
        }
        return commit(restoring: before)
    }

    /// Migrates or schedules an open task into another log. The source entry
    /// is kept (marked migrated/scheduled) and linked to a new open copy at the
    /// destination; both changes are committed together.
    @discardableResult
    public func migrateEntry(
        id: UUID,
        to destination: JournalEntryLocation,
        at date: Date? = nil
    ) -> JournalEntry? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let source = entries[index]
        guard source.isOpenTask, source.location != destination else { return nil }
        if case .collection(let collectionID) = destination, collection(id: collectionID) == nil {
            return nil
        }
        let timestamp = date ?? now()
        let target = JournalEntry(
            kind: .task,
            state: .open,
            text: source.text,
            location: destination,
            collectionIds: source.collectionIds,
            eventId: source.kind == .task ? source.eventId : nil,
            createdAt: timestamp,
            updatedAt: timestamp,
            migratedFromId: source.id
        )
        let before = snapshot()
        entries[index].migratedToId = target.id
        entries[index].state = destination.isFuture ? .scheduled : .migrated
        entries[index].updatedAt = timestamp
        entries.append(target)
        return commit(restoring: before) ? target : nil
    }

    /// Moves an entry to a different log without duplicating it (for example
    /// pulling a Future Log item into today's log).
    @discardableResult
    public func moveEntry(id: UUID, to destination: JournalEntryLocation) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        guard entries[index].location != destination else { return false }
        if case .collection(let collectionID) = destination, collection(id: collectionID) == nil {
            return false
        }
        let before = snapshot()
        entries[index].location = destination
        if entries[index].kind == .task {
            if entries[index].state == .open && destination.isFuture {
                entries[index].state = .scheduled
            } else if entries[index].state == .scheduled && !destination.isFuture {
                entries[index].state = .open
            }
        }
        entries[index].updatedAt = now()
        return commit(restoring: before)
    }

    @discardableResult
    public func addEntryToCollection(entryID: UUID, collectionID: UUID) -> Bool {
        guard collection(id: collectionID) != nil,
              let index = entries.firstIndex(where: { $0.id == entryID }) else {
            return false
        }
        if entries[index].location == .collection(collectionID)
            || entries[index].collectionIds.contains(collectionID) {
            return false
        }
        let before = snapshot()
        entries[index].collectionIds.append(collectionID)
        entries[index].updatedAt = now()
        return commit(restoring: before)
    }

    @discardableResult
    public func removeEntryFromCollection(entryID: UUID, collectionID: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == entryID }),
              let memberIndex = entries[index].collectionIds.firstIndex(of: collectionID) else {
            return false
        }
        let before = snapshot()
        entries[index].collectionIds.remove(at: memberIndex)
        entries[index].updatedAt = now()
        return commit(restoring: before)
    }

    // MARK: - Collection mutations

    @discardableResult
    public func addCollection(name: String, colorHex: String? = nil) -> JournalCollection? {
        guard JournalValidation.collectionNameIssue(name, in: collections) == nil else { return nil }
        let timestamp = now()
        let collection = JournalCollection(
            name: JournalValidation.normalizeLine(name),
            colorHex: JournalValidation.normalizedColorHex(colorHex),
            createdAt: timestamp
        )
        let before = snapshot()
        collections.append(collection)
        return commit(restoring: before) ? collection : nil
    }

    @discardableResult
    public func updateCollection(id: UUID, name: String, colorHex: String? = nil) -> Bool {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return false }
        guard JournalValidation.collectionNameIssue(name, excluding: id, in: collections) == nil else {
            return false
        }
        let normalizedName = JournalValidation.normalizeLine(name)
        let normalizedColor = JournalValidation.normalizedColorHex(colorHex)
        guard normalizedName != collections[index].name || normalizedColor != collections[index].colorHex else {
            return false
        }
        let before = snapshot()
        collections[index].name = normalizedName
        collections[index].colorHex = normalizedColor
        collections[index].updatedAt = now()
        return commit(restoring: before)
    }

    @discardableResult
    public func archiveCollection(id: UUID, archived: Bool = true) -> Bool {
        guard let index = collections.firstIndex(where: { $0.id == id }),
              collections[index].isArchived != archived else {
            return false
        }
        let before = snapshot()
        collections[index].isArchived = archived
        collections[index].updatedAt = now()
        return commit(restoring: before)
    }

    /// Deletes a collection. Entries owned by the collection are preserved and
    /// moved to the daily log of their creation date; references from other
    /// logs/collections are removed.
    @discardableResult
    public func deleteCollection(id: UUID) -> Bool {
        guard let collectionIndex = collections.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let before = snapshot()
        collections.remove(at: collectionIndex)
        let timestamp = now()
        for index in entries.indices {
            if entries[index].location == .collection(id) {
                entries[index].location = .daily(LocalDate(date: entries[index].createdAt, calendar: calendar))
                entries[index].updatedAt = timestamp
            }
            entries[index].collectionIds.removeAll { $0 == id }
        }
        return commit(restoring: before)
    }

    // MARK: - Reflection mutations

    @discardableResult
    public func saveDailyReflection(date: LocalDate, text: String) -> JournalSaveOutcome {
        let normalized = JournalValidation.normalizeMultiline(text)
        let existingIndex = dailyReflections.firstIndex(where: { $0.date == date })
        let existingText = existingIndex.map { dailyReflections[$0].text } ?? ""
        guard normalized != existingText else { return .unchanged }
        let before = snapshot()
        if normalized.isEmpty {
            if let existingIndex { dailyReflections.remove(at: existingIndex) }
        } else if let existingIndex {
            dailyReflections[existingIndex].text = normalized
            dailyReflections[existingIndex].updatedAt = now()
        } else {
            dailyReflections.append(
                JournalDailyReflection(date: date, text: normalized, updatedAt: now())
            )
        }
        return commit(restoring: before)
            ? .saved
            : .failed(lastSaveError ?? "保存失败")
    }

    @discardableResult
    public func saveMonthlyReflection(
        month: JournalMonth,
        review: String,
        nextFocus: String
    ) -> JournalSaveOutcome {
        let normalizedReview = JournalValidation.normalizeMultiline(review)
        let normalizedNext = JournalValidation.normalizeMultiline(nextFocus)
        let existingIndex = monthlyReflections.firstIndex(where: { $0.month == month })
        let existingReview = existingIndex.map { monthlyReflections[$0].review } ?? ""
        let existingNext = existingIndex.map { monthlyReflections[$0].nextFocus } ?? ""
        guard normalizedReview != existingReview || normalizedNext != existingNext else {
            return .unchanged
        }
        let before = snapshot()
        if normalizedReview.isEmpty && normalizedNext.isEmpty {
            if let existingIndex { monthlyReflections.remove(at: existingIndex) }
        } else if let existingIndex {
            monthlyReflections[existingIndex].review = normalizedReview
            monthlyReflections[existingIndex].nextFocus = normalizedNext
            monthlyReflections[existingIndex].updatedAt = now()
        } else {
            monthlyReflections.append(
                JournalMonthlyReflection(
                    month: month,
                    review: normalizedReview,
                    nextFocus: normalizedNext,
                    updatedAt: now()
                )
            )
        }
        return commit(restoring: before)
            ? .saved
            : .failed(lastSaveError ?? "保存失败")
    }

    // MARK: - Migration install

    @discardableResult
    func installMigration(_ payload: JournalMigrationPayload) -> Bool {
        let before = snapshot()
        entries = payload.entries
        collections = payload.collections
        dailyReflections = payload.dailyReflections
        monthlyReflections = payload.monthlyReflections
        migrationState = payload.migrationState
        return commit(restoring: before)
    }
}
