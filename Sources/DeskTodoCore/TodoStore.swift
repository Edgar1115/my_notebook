import Foundation

/// JSON-backed todo storage. All access is expected on the main thread.
///
/// Every mutation is persisted synchronously with an atomic write, so the
/// process can be stopped at any moment (Ctrl+C, terminal closed) without
/// losing completed edits.
public final class TodoStore {
    private struct FileEnvelope: Codable {
        var version: Int
        var items: [TodoItem]
    }

    public let fileURL: URL
    public private(set) var items: [TodoItem] = []
    public private(set) var lastLoadIssue: String?
    public private(set) var lastSaveError: String?

    /// Called after every successful mutation (and after a failed save, so the
    /// UI can reflect the in-memory state and show an error).
    public var onChange: (() -> Void)?
    public var onError: ((String) -> Void)?

    private let fileManager: FileManager
    private let now: () -> Date
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        fileURL: URL,
        fileManager: FileManager = .default,
        now: @escaping () -> Date = Date.init
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.now = now

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plainFormatter = ISO8601DateFormatter()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(isoFormatter.string(from: date))
        }
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = isoFormatter.date(from: raw) ?? plainFormatter.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date: \(raw)"
            )
        }
        self.decoder = decoder
    }

    // MARK: - Queries

    public var pending: [TodoItem] {
        items.filter { !$0.isDone }
    }

    /// Completed tasks, most recently completed first. Ties keep list order.
    public var completed: [TodoItem] {
        items.enumerated()
            .filter { $0.element.isDone }
            .sorted { lhs, rhs in
                let l = lhs.element.completedAt ?? .distantPast
                let r = rhs.element.completedAt ?? .distantPast
                if l != r { return l > r }
                return lhs.offset < rhs.offset
            }
            .map { $0.element }
    }

    public var totalCount: Int { items.count }
    public var pendingCount: Int { items.reduce(0) { $0 + ($1.isDone ? 0 : 1) } }
    public var completedCount: Int { items.reduce(0) { $0 + ($1.isDone ? 1 : 0) } }

    // MARK: - Loading

    /// Loads tasks from disk. Missing files are treated as an empty list.
    /// A corrupt file is moved aside so it is never silently overwritten.
    public func load() {
        lastLoadIssue = nil
        guard fileManager.fileExists(atPath: fileURL.path) else {
            items = []
            return
        }

        do {
            let data = try Data(contentsOf: fileURL)
            let envelope = try decoder.decode(FileEnvelope.self, from: data)
            let cleaned: [TodoItem] = envelope.items.compactMap { stored in
                let title = Self.normalizeTitle(stored.title)
                guard !title.isEmpty else { return nil }
                var item = stored
                item.title = title
                if item.isDone && item.completedAt == nil {
                    item.completedAt = item.createdAt
                }
                return item
            }
            items = cleaned
        } catch {
            let backupURL = makeBackupURL()
            do {
                if let backupURL {
                    try fileManager.moveItem(at: fileURL, to: backupURL)
                    lastLoadIssue = "待办文件无法读取，已备份为 \(backupURL.lastPathComponent)"
                } else {
                    lastLoadIssue = "待办文件无法读取，已从空列表开始"
                }
            } catch {
                lastLoadIssue = "待办文件无法读取，且备份失败：\(error.localizedDescription)"
            }
            items = []
            if let issue = lastLoadIssue {
                onError?(issue)
            }
        }
    }

    // MARK: - Mutations

    /// Adds a task at the top of the pending list. Blank titles are ignored.
    @discardableResult
    public func add(title: String) -> TodoItem? {
        let normalized = Self.normalizeTitle(title)
        guard !normalized.isEmpty else { return nil }
        let item = TodoItem(title: normalized, createdAt: now())
        items.insert(item, at: 0)
        commit()
        return item
    }

    /// Toggles completion. The task keeps its list slot, so un-completing it
    /// returns it to its original position among the pending tasks.
    @discardableResult
    public func toggle(id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        items[index].isDone.toggle()
        items[index].completedAt = items[index].isDone ? now() : nil
        commit()
        return true
    }

    /// Replaces a task title. Returns false for blank or unchanged titles.
    @discardableResult
    public func updateTitle(id: UUID, title: String) -> Bool {
        let normalized = Self.normalizeTitle(title)
        guard !normalized.isEmpty,
              let index = items.firstIndex(where: { $0.id == id }),
              items[index].title != normalized else {
            return false
        }
        items[index].title = normalized
        commit()
        return true
    }

    @discardableResult
    public func delete(id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        items.remove(at: index)
        commit()
        return true
    }

    /// Removes every completed task. Returns how many were removed.
    @discardableResult
    public func clearCompleted() -> Int {
        let remaining = items.filter { !$0.isDone }
        let removed = items.count - remaining.count
        guard removed > 0 else { return 0 }
        items = remaining
        commit()
        return removed
    }

    /// Collapses all whitespace (including newlines) and trims the ends.
    public static func normalizeTitle(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    // MARK: - Persistence

    private func commit() {
        do {
            try persist()
            lastSaveError = nil
        } catch {
            let message = "保存失败：\(error.localizedDescription)"
            lastSaveError = message
            onError?(message)
        }
        onChange?()
    }

    private func persist() throws {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let envelope = FileEnvelope(version: 1, items: items)
        let data = try encoder.encode(envelope)
        try data.write(to: fileURL, options: [.atomic])
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func makeBackupURL() -> URL? {
        let directory = fileURL.deletingLastPathComponent()
        let stamp = Int(now().timeIntervalSince1970)
        let base = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension.isEmpty ? "json" : fileURL.pathExtension
        let candidate = directory.appendingPathComponent("\(base).corrupt-\(stamp).\(ext)")
        return fileManager.fileExists(atPath: candidate.path)
            ? directory.appendingPathComponent("\(base).corrupt-\(stamp)-\(UUID().uuidString.prefix(6)).\(ext)")
            : candidate
    }
}
