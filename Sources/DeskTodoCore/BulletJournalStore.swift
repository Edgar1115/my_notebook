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

public struct JournalMigrationPendingSource: Codable, Equatable {
    public var fileName: String
    public var lastError: String
    public var lastAttemptAt: Date

    public init(fileName: String, lastError: String, lastAttemptAt: Date = Date()) {
        self.fileName = fileName
        self.lastError = lastError
        self.lastAttemptAt = lastAttemptAt
    }
}

public struct JournalMigrationState: Codable, Equatable {
    public var migratedAt: Date
    public var sources: [JournalMigrationSource]
    public var issues: [String]
    /// Legacy files that still need a retry. `nil` (older state files) means
    /// retry eligibility is inferred from files not present in `sources`.
    public var pendingSources: [JournalMigrationPendingSource]?

    public init(
        migratedAt: Date = Date(),
        sources: [JournalMigrationSource] = [],
        issues: [String] = [],
        pendingSources: [JournalMigrationPendingSource]? = nil
    ) {
        self.migratedAt = migratedAt
        self.sources = sources
        self.issues = issues
        self.pendingSources = pendingSources
    }
}

public enum JournalLoadState: Equatable {
    /// `load()` has not been called yet.
    case notLoaded
    /// No `journal.json` exists. Loading never creates an empty file; callers
    /// must explicitly initialize a fresh journal when appropriate.
    case missing
    /// The current-version journal was read normally.
    case loaded
    /// Unreadable JSON/format was copied to a backup before starting empty.
    /// `writesBlocked` is true when even that backup copy failed.
    case recoveredFromCorruption(backupFileName: String?, writesBlocked: Bool)
    /// A well-formed file declared a different schema version. The original
    /// file is never backed up, replaced, or overwritten.
    case unsupportedVersion(Int)
    /// A current-version file contains fields this build does not understand.
    /// Refusing writes avoids silently dropping data on the next save.
    case unknownField(String)
    /// A current-version file contains a valid JSON string for an enum field
    /// (entry kind/state or location kind) that this build does not know.
    case unknownEnumValue(String)
    /// The file is syntactically valid JSON, but required fields are missing
    /// or field types do not match the current schema. The original file is
    /// protected exactly like other compatibility mismatches.
    case incompatibleStructure(String)
}

/// Explains why journal mutations are currently refused. Read-only access,
/// window controls, navigation and appearance settings remain available.
public struct JournalWriteProtection: Equatable {
    public enum Kind: Equatable {
        case legacyMigrationFailed
        case unsupportedVersion
        case unknownField
        case unknownEnumValue
        case incompatibleStructure
        case corruptBackupFailed
    }

    public let kind: Kind
    public let title: String
    public let message: String
    public let canRetryMigration: Bool

    public init(kind: Kind, title: String, message: String, canRetryMigration: Bool) {
        self.kind = kind
        self.title = title
        self.message = message
        self.canRetryMigration = canRetryMigration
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
        let migrationFailureMessage: String?
    }

    private enum StoreError: Error, CustomStringConvertible {
        case writesBlocked

        var description: String {
            switch self {
            case .writesBlocked:
                return "数据文件处于写保护状态，已禁止覆盖原文件"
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
    public private(set) var loadState: JournalLoadState = .notLoaded
    public private(set) var lastLoadIssue: String?
    public private(set) var lastSaveError: String?

    public var onChange: (() -> Void)?
    public var onError: ((String) -> Void)?

    private let fileManager: FileManager
    private let now: () -> Date
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var writesBlocked = false
    private var migrationFailureMessage: String?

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

    /// True only when there is no user content and no migration bookkeeping.
    public var isEmptyJournal: Bool {
        entries.isEmpty
            && collections.isEmpty
            && dailyReflections.isEmpty
            && monthlyReflections.isEmpty
            && migrationState == nil
    }

    /// Current write protection, if any. When non-nil ordinary business
    /// mutations are refused and the UI must remain in read-only protection
    /// mode while exposing retry/reload or migration retry.
    public var writeProtection: JournalWriteProtection? {
        if let migrationFailureMessage {
            return JournalWriteProtection(
                kind: .legacyMigrationFailed,
                title: "旧版数据迁移未完成",
                message: migrationFailureMessage,
                canRetryMigration: true
            )
        }
        switch loadState {
        case .unsupportedVersion(let version):
            return JournalWriteProtection(
                kind: .unsupportedVersion,
                title: "日志数据版本不兼容",
                message: lastLoadIssue ?? "当前应用不支持日志版本 v\(version)，已保护原文件。",
                canRetryMigration: false
            )
        case .unknownField(let issue):
            return JournalWriteProtection(
                kind: .unknownField,
                title: "日志包含未知字段",
                message: lastLoadIssue ?? "无法识别字段 \(issue)，已保护原文件。",
                canRetryMigration: false
            )
        case .unknownEnumValue(let issue):
            return JournalWriteProtection(
                kind: .unknownEnumValue,
                title: "日志包含未知类型",
                message: lastLoadIssue ?? "无法识别类型值 \(issue)，已保护原文件。",
                canRetryMigration: false
            )
        case .incompatibleStructure(let issue):
            return JournalWriteProtection(
                kind: .incompatibleStructure,
                title: "日志数据结构不兼容",
                message: lastLoadIssue ?? "数据结构与当前版本不兼容（\(issue)），已保护原文件。",
                canRetryMigration: false
            )
        case .recoveredFromCorruption(_, let blocked) where blocked:
            return JournalWriteProtection(
                kind: .corruptBackupFailed,
                title: "日志损坏且备份失败",
                message: lastLoadIssue ?? "无法备份损坏的日志文件，已禁止写入以保护原文件。",
                canRetryMigration: false
            )
        case .notLoaded, .missing, .loaded, .recoveredFromCorruption:
            break
        }
        if writesBlocked {
            return JournalWriteProtection(
                kind: .corruptBackupFailed,
                title: "日志受写保护",
                message: lastLoadIssue ?? "数据文件处于写保护状态，已禁止覆盖原文件。",
                canRetryMigration: false
            )
        }
        return nil
    }

    public var isWritable: Bool {
        writeProtection == nil
    }

    /// Migration imports mutate the journal and therefore must not run against
    /// an unreadable or unsupported file or a store whose writes are blocked.
    var canRunLegacyMigration: Bool {
        switch loadState {
        case .notLoaded, .missing, .loaded:
            return true
        case .recoveredFromCorruption(_, let writesBlocked):
            return !writesBlocked
        case .unsupportedVersion, .unknownField, .unknownEnumValue, .incompatibleStructure:
            return false
        }
    }

    /// Blocks all ordinary journal mutations when the first legacy migration
    /// could not establish a journal/migration state. Retrying migration is
    /// still allowed through `installMigration`/`migrateIfNeeded`.
    func blockWritesForMigrationFailure(_ reason: String) {
        guard migrationFailureMessage != reason else { return }
        migrationFailureMessage = reason
        onChange?()
    }

    /// Re-reads `journal.json` when it now exists on disk. Used before a
    /// migration retry so stale in-memory state never overwrites a file the
    /// user restored while protection was active.
    @discardableResult
    public func reloadJournalFromDiskIfPresent() -> Bool {
        guard fileManager.fileExists(atPath: fileURL.path) else { return false }
        load()
        return true
    }

    public func load() {
        lastLoadIssue = nil
        lastSaveError = nil
        writesBlocked = false
        migrationFailureMessage = nil
        entries = []
        collections = []
        dailyReflections = []
        monthlyReflections = []
        migrationState = nil
        guard fileManager.fileExists(atPath: fileURL.path) else {
            loadState = .missing
            return
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            recoverFromCorruptFile(reason: "无法读取文件")
            return
        }
        // JSON syntax errors take the corruption-backup recovery path. Once
        // JSON syntax is valid, any incompatibility (wrong top-level shape,
        // missing fields, wrong types, unknown fields/enums, dates or UUIDs)
        // is protected as valid data this build cannot safely rewrite.
        let rootObject: Any
        do {
            rootObject = try JSONSerialization.jsonObject(
                with: data,
                options: [.fragmentsAllowed]
            )
        } catch {
            recoverFromCorruptFile(reason: "格式错误")
            return
        }
        guard let root = rootObject as? [String: Any] else {
            enterIncompatibleStructure("根节点必须是 JSON 对象")
            return
        }
        guard let versionRaw = root["version"] else {
            enterIncompatibleStructure("缺少必要字段 $.version")
            return
        }
        guard let version = Self.integerValue(versionRaw) else {
            enterIncompatibleStructure("字段 $.version 类型不兼容，期望整数")
            return
        }
        guard version == Self.currentVersion else {
            loadState = .unsupportedVersion(version)
            writesBlocked = true
            lastLoadIssue = "日志数据版本不受支持（v\(version)，当前支持 v\(Self.currentVersion)），已禁止写入以保护原文件"
            return
        }
        if let issue = Self.unknownKeyIssue(in: root) {
            loadState = .unknownField(issue)
            writesBlocked = true
            lastLoadIssue = "日志包含当前版本无法识别的数据字段（\(issue)），已禁止写入以保护原文件"
            return
        }
        if let issue = Self.unknownEnumIssue(in: root) {
            loadState = .unknownEnumValue(issue)
            writesBlocked = true
            lastLoadIssue = "日志包含当前版本无法识别的类型值（\(issue)），已禁止写入以保护原文件"
            return
        }
        do {
            let envelope = try decoder.decode(FileEnvelope.self, from: data)
            entries = envelope.entries
            collections = envelope.collections
            dailyReflections = envelope.dailyReflections
            monthlyReflections = envelope.monthlyReflections
            migrationState = envelope.migrationState
            loadState = .loaded
        } catch let error as DecodingError {
            enterIncompatibleStructure(Self.decodingIssueDescription(error))
        } catch {
            enterIncompatibleStructure("数据结构无法解码")
        }
    }

    private func enterIncompatibleStructure(_ issue: String) {
        loadState = .incompatibleStructure(issue)
        writesBlocked = true
        lastLoadIssue = "日志数据结构与当前版本不兼容（\(issue)），已禁止写入以保护原文件"
    }

    /// Creates the initial empty journal only for a genuinely fresh data
    /// directory. Missing files are never created implicitly by `load()`.
    @discardableResult
    public func initializeEmptyJournalIfNeeded() -> Bool {
        guard loadState == .missing,
              writeProtection == nil,
              !fileManager.fileExists(atPath: fileURL.path) else {
            return false
        }
        do {
            try persist()
            loadState = .loaded
            lastLoadIssue = nil
            lastSaveError = nil
            return true
        } catch {
            lastSaveError = "初始化日志失败：\(error.localizedDescription)"
            onError?(lastSaveError!)
            return false
        }
    }

    private static func firstUnknownKey(
        in dictionary: [String: Any],
        allowed: Set<String>,
        path: String
    ) -> String? {
        dictionary.keys.sorted().first { !allowed.contains($0) }.map { "\(path).\($0)" }
    }

    private static func integerValue(_ value: Any) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        let objCType = String(cString: number.objCType)
        // JSONSerialization represents booleans as NSNumber with objCType "c";
        // JSON integer numbers use integer NSNumber encodings.
        let integerTypes: Set<String> = ["q", "i", "l", "s", "Q", "I", "L", "S"]
        guard integerTypes.contains(objCType) else { return nil }
        let double = number.doubleValue
        guard double.isFinite,
              double >= Double(Int.min),
              double <= Double(Int.max),
              double.rounded(.towardZero) == double else {
            return nil
        }
        return number.intValue
    }

    private static func codingPathDescription(_ path: [CodingKey]) -> String {
        var result = "$"
        for key in path {
            if let index = key.intValue {
                result += "[\(index)]"
            } else {
                result += ".\(key.stringValue)"
            }
        }
        return result
    }

    private static func decodingIssueDescription(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, let context):
            let path = codingPathDescription(context.codingPath + [key])
            return "缺少必要字段 \(path)"
        case .typeMismatch(_, let context):
            return "字段类型不兼容 \(codingPathDescription(context.codingPath))"
        case .valueNotFound(_, let context):
            return "必要字段为空 \(codingPathDescription(context.codingPath))"
        case .dataCorrupted(let context):
            let path = codingPathDescription(context.codingPath)
            if context.debugDescription.isEmpty {
                return "字段值不合法 \(path)"
            }
            return "字段值不合法 \(path)：\(context.debugDescription)"
        @unknown default:
            return "数据结构无法解码"
        }
    }

    /// Rejects unknown keys in a v1 journal instead of letting synthesized
    /// Codable silently discard them on the next save.
    private static func unknownKeyIssue(in root: [String: Any]) -> String? {
        if let key = firstUnknownKey(
            in: root,
            allowed: ["version", "entries", "collections", "dailyReflections", "monthlyReflections", "migrationState"],
            path: "$"
        ) { return key }

        let legacyKeys: Set<String> = ["source", "summary", "rawJSON"]
        let monthKeys: Set<String> = ["year", "month"]

        if let entries = root["entries"] as? [[String: Any]] {
            for (index, entry) in entries.enumerated() {
                let path = "$.entries[\(index)]"
                if let key = firstUnknownKey(
                    in: entry,
                    allowed: [
                        "id", "kind", "state", "text", "location", "collectionIds",
                        "eventId", "createdAt", "updatedAt", "migratedFromId",
                        "migratedToId", "legacyDetail"
                    ],
                    path: path
                ) { return key }
                if let location = entry["location"] as? [String: Any] {
                    if let key = firstUnknownKey(
                        in: location,
                        allowed: ["kind", "date", "month", "collectionId"],
                        path: "\(path).location"
                    ) { return key }
                    if let month = location["month"] as? [String: Any],
                       let key = firstUnknownKey(in: month, allowed: monthKeys, path: "\(path).location.month") {
                        return key
                    }
                }
                if let legacy = entry["legacyDetail"] as? [String: Any],
                   let key = firstUnknownKey(in: legacy, allowed: legacyKeys, path: "\(path).legacyDetail") {
                    return key
                }
            }
        }
        if let collections = root["collections"] as? [[String: Any]] {
            for (index, collection) in collections.enumerated() {
                if let key = firstUnknownKey(
                    in: collection,
                    allowed: ["id", "name", "colorHex", "isArchived", "createdAt", "updatedAt"],
                    path: "$.collections[\(index)]"
                ) { return key }
            }
        }
        if let daily = root["dailyReflections"] as? [[String: Any]] {
            for (index, reflection) in daily.enumerated() {
                if let key = firstUnknownKey(
                    in: reflection,
                    allowed: ["date", "text", "updatedAt"],
                    path: "$.dailyReflections[\(index)]"
                ) { return key }
            }
        }
        if let monthly = root["monthlyReflections"] as? [[String: Any]] {
            for (index, reflection) in monthly.enumerated() {
                let path = "$.monthlyReflections[\(index)]"
                if let key = firstUnknownKey(
                    in: reflection,
                    allowed: ["month", "review", "nextFocus", "updatedAt", "legacyDetail"],
                    path: path
                ) { return key }
                if let month = reflection["month"] as? [String: Any],
                   let key = firstUnknownKey(in: month, allowed: monthKeys, path: "\(path).month") {
                    return key
                }
                if let legacy = reflection["legacyDetail"] as? [String: Any],
                   let key = firstUnknownKey(in: legacy, allowed: legacyKeys, path: "\(path).legacyDetail") {
                    return key
                }
            }
        }
        if let migration = root["migrationState"] as? [String: Any] {
            if let key = firstUnknownKey(
                in: migration,
                allowed: ["migratedAt", "sources", "issues", "pendingSources"],
                path: "$.migrationState"
            ) { return key }
            if let sources = migration["sources"] as? [[String: Any]] {
                for (index, source) in sources.enumerated() {
                    if let key = firstUnknownKey(
                        in: source,
                        allowed: ["fileName", "backupFileName", "itemCount"],
                        path: "$.migrationState.sources[\(index)]"
                    ) { return key }
                }
            }
            if let pending = migration["pendingSources"] as? [[String: Any]] {
                for (index, source) in pending.enumerated() {
                    if let key = firstUnknownKey(
                        in: source,
                        allowed: ["fileName", "lastError", "lastAttemptAt"],
                        path: "$.migrationState.pendingSources[\(index)]"
                    ) { return key }
                }
            }
        }
        return nil
    }

    /// Detects syntactically valid JSON holding enum strings this build does
    /// not recognize. Non-string enum values fall through to schema decoding
    /// and are classified as incompatible structure. This is compatibility
    /// protection, not corruption recovery, so the original file is never
    /// backed up or overwritten.
    private static func unknownEnumIssue(in root: [String: Any]) -> String? {
        guard let entries = root["entries"] as? [[String: Any]] else {
            return nil
        }
        let kinds: Set<String> = ["task", "event", "note"]
        let states: Set<String> = ["open", "completed", "cancelled", "migrated", "scheduled"]
        let locationKinds: Set<String> = ["daily", "monthly", "future", "collection"]
        for (index, entry) in entries.enumerated() {
            let path = "$.entries[\(index)]"
            if let kind = entry["kind"] as? String, !kinds.contains(kind) {
                return "\(path).kind = \(kind)"
            }
            if let state = entry["state"] as? String, !states.contains(state) {
                return "\(path).state = \(state)"
            }
            if let location = entry["location"] as? [String: Any],
               let kind = location["kind"] as? String,
               !locationKinds.contains(kind) {
                return "\(path).location.kind = \(kind)"
            }
        }
        return nil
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
        let directory = fileURL.deletingLastPathComponent()
        var backupURL = directory.appendingPathComponent("\(base).corrupt-\(stamp).\(ext)")
        var suffix = 2
        while fileManager.fileExists(atPath: backupURL.path) {
            backupURL = directory.appendingPathComponent("\(base).corrupt-\(stamp)-\(suffix).\(ext)")
            suffix += 1
        }
        do {
            try fileManager.copyItem(at: fileURL, to: backupURL)
            loadState = .recoveredFromCorruption(
                backupFileName: backupURL.lastPathComponent,
                writesBlocked: false
            )
            lastLoadIssue = "日志文件损坏（\(reason)），已备份为 \(backupURL.lastPathComponent) 并重新开始"
        } catch {
            writesBlocked = true
            loadState = .recoveredFromCorruption(backupFileName: nil, writesBlocked: true)
            lastLoadIssue = "日志文件损坏（\(reason)），且备份失败，已禁止写入以保护原文件"
        }
    }

    private func snapshot() -> Snapshot {
        Snapshot(
            entries: entries,
            collections: collections,
            dailyReflections: dailyReflections,
            monthlyReflections: monthlyReflections,
            migrationState: migrationState,
            migrationFailureMessage: migrationFailureMessage
        )
    }

    private func restore(_ snapshot: Snapshot) {
        entries = snapshot.entries
        collections = snapshot.collections
        dailyReflections = snapshot.dailyReflections
        monthlyReflections = snapshot.monthlyReflections
        migrationState = snapshot.migrationState
        migrationFailureMessage = snapshot.migrationFailureMessage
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
    private func commit(restoring previous: Snapshot, allowsMigrationWrite: Bool = false) -> Bool {
        if !allowsMigrationWrite, let protection = writeProtection {
            restore(previous)
            let message = "保存失败：\(protection.title) — \(protection.message)"
            lastSaveError = message
            onError?(message)
            onChange?()
            return false
        }
        do {
            try persist()
            if loadState == .missing {
                loadState = .loaded
            }
            if allowsMigrationWrite {
                migrationFailureMessage = nil
            }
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
        return commit(restoring: before, allowsMigrationWrite: true)
    }
}
