import Foundation

public struct JournalMigrationReport: Equatable {
    public var performed: Bool = false
    public var importedTodos: Int = 0
    public var importedOccurrences: Int = 0
    public var importedTemplates: Int = 0
    public var importedReviews: Int = 0
    public var backups: [String] = []
    public var issues: [String] = []
    public var error: String?

    public init() {}
}

/// One-time, idempotent import of the old `todos.json` and
/// `weekly-plans.json` into `journal.json`. The legacy files are never
/// modified; timestamped copies are made before the new journal is written.
public enum JournalMigration {
    private struct LegacyTodosEnvelope: Codable {
        var version: Int
        var items: [TodoItem]
    }

    private struct LegacyWeeklyEnvelope: Codable {
        var version: Int
        var categories: [TaskCategory]
        var templates: [WeeklyTaskTemplate]
        var weeks: [WeeklyPlanWeek]
    }

    private struct LegacyMonthlyBundle: Encodable {
        var month: JournalMonth
        var weeks: [WeeklyPlanWeek]
    }

    private enum MigrationError: Error, CustomStringConvertible {
        case unsupportedVersion(String, Int)
        case unreadable(String)

        var description: String {
            switch self {
            case .unsupportedVersion(let file, let version):
                return "\(file) 版本不受支持（v\(version)）"
            case .unreadable(let file):
                return "\(file) 无法读取"
            }
        }
    }

    private static func makeDecoder() -> JSONDecoder {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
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
        return decoder
    }

    private static func makeEncoder() -> JSONEncoder {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(fractional.string(from: date))
        }
        return encoder
    }

    private static func rawJSON<T: Encodable>(_ value: T, encoder: JSONEncoder) -> String? {
        guard let data = try? encoder.encode(value) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func backupExistingFile(
        _ url: URL,
        stamp: Int,
        fileManager: FileManager
    ) throws -> String {
        let directory = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "json" : url.pathExtension
        var candidate = directory.appendingPathComponent("\(base).backup-\(stamp).\(ext)")
        if fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent(
                "\(base).backup-\(stamp)-\(UUID().uuidString.prefix(6)).\(ext)"
            )
        }
        try fileManager.copyItem(at: url, to: candidate)
        return candidate.lastPathComponent
    }

    public static func migrateIfNeeded(
        dataDirectory: URL,
        store: BulletJournalStore,
        calendar: Calendar = .weeklyPlan(),
        fileManager: FileManager = .default,
        now: @escaping () -> Date = Date.init
    ) -> JournalMigrationReport {
        var report = JournalMigrationReport()
        guard !fileManager.fileExists(atPath: store.fileURL.path) else {
            return report
        }
        let todosURL = dataDirectory.appendingPathComponent("todos.json")
        let weeklyURL = dataDirectory.appendingPathComponent("weekly-plans.json")
        let todosExists = fileManager.fileExists(atPath: todosURL.path)
        let weeklyExists = fileManager.fileExists(atPath: weeklyURL.path)
        guard todosExists || weeklyExists else { return report }

        let timestamp = now()
        let stamp = Int(timestamp.timeIntervalSince1970)
        var issues: [String] = []
        var backups: [String] = []

        // Back up every legacy file before writing anything new. If a backup
        // cannot be made, abort without creating journal.json so the next
        // launch can retry instead of silently skipping migration forever.
        do {
            if todosExists {
                backups.append(try backupExistingFile(todosURL, stamp: stamp, fileManager: fileManager))
            }
            if weeklyExists {
                backups.append(try backupExistingFile(weeklyURL, stamp: stamp, fileManager: fileManager))
            }
        } catch {
            report.error = "旧版数据备份失败，已保留原文件且未开始迁移：\(error.localizedDescription)"
            report.issues = [report.error!]
            return report
        }

        let decoder = makeDecoder()
        let encoder = makeEncoder()

        var entries: [JournalEntry] = []
        var collections: [JournalCollection] = []
        let dailyReflections: [JournalDailyReflection] = []
        var monthlyReflections: [JournalMonthlyReflection] = []
        var migrationSources: [JournalMigrationSource] = []
        var usedEntryIDs = Set<UUID>()
        var usedCollectionNames = Set<String>()

        func uniqueEntryID(_ preferred: UUID) -> UUID {
            if usedEntryIDs.insert(preferred).inserted { return preferred }
            var fresh = UUID()
            while !usedEntryIDs.insert(fresh).inserted { fresh = UUID() }
            return fresh
        }

        func uniqueCollectionName(_ raw: String) -> String {
            let base = JournalValidation.normalizeLine(raw)
            let fallback = base.isEmpty ? "未命名合集" : base
            var candidate = fallback
            var suffix = 2
            while usedCollectionNames.contains(candidate.lowercased()) {
                candidate = "\(fallback) (\(suffix))"
                suffix += 1
            }
            usedCollectionNames.insert(candidate.lowercased())
            return candidate
        }

        // MARK: todos.json
        if todosExists {
            do {
                let data = try Data(contentsOf: todosURL)
                let envelope = try decoder.decode(LegacyTodosEnvelope.self, from: data)
                guard envelope.version == 1 else {
                    throw MigrationError.unsupportedVersion("todos.json", envelope.version)
                }
                var imported = 0
                for item in envelope.items {
                    let title = JournalValidation.normalizeLine(item.title)
                    guard !title.isEmpty else {
                        issues.append("待办中有空白标题记录，原文件与备份已保留")
                        continue
                    }
                    let created = LocalDate(date: item.createdAt, calendar: calendar)
                    let raw = rawJSON(item, encoder: encoder)
                    var summary = "旧版待办 · 创建于 \(created.iso)"
                    if item.isDone {
                        if let completedAt = item.completedAt {
                            summary += " · 完成于 \(LocalDate(date: completedAt, calendar: calendar).iso)"
                        } else {
                            summary += " · 已完成"
                        }
                    }
                    let entry = JournalEntry(
                        id: uniqueEntryID(item.id),
                        kind: .task,
                        state: item.isDone ? .completed : .open,
                        text: title,
                        location: .daily(created),
                        createdAt: item.createdAt,
                        updatedAt: item.completedAt ?? item.createdAt,
                        legacyDetail: JournalLegacyDetail(
                            source: "旧版待办",
                            summary: summary,
                            rawJSON: raw
                        )
                    )
                    entries.append(entry)
                    imported += 1
                }
                report.importedTodos = imported
                migrationSources.append(
                    JournalMigrationSource(
                        fileName: "todos.json",
                        backupFileName: backups.first ?? "",
                        itemCount: imported
                    )
                )
            } catch {
                issues.append("todos.json 迁移失败：\((error as? MigrationError)?.description ?? "格式错误")；原文件与备份未改动")
            }
        }

        // MARK: weekly-plans.json
        if weeklyExists {
            do {
                let data = try Data(contentsOf: weeklyURL)
                let envelope = try decoder.decode(LegacyWeeklyEnvelope.self, from: data)
                guard envelope.version == 1 else {
                    throw MigrationError.unsupportedVersion("weekly-plans.json", envelope.version)
                }

                // Categories become collections (and keep their colors so
                // migrated tasks preserve category grouping).
                var categoryCollectionIDs: [UUID: UUID] = [:]
                var categoryNames: [UUID: String] = [:]
                for (index, category) in envelope.categories.enumerated() {
                    let baseName = JournalValidation.normalizeLine(category.name)
                    let name = uniqueCollectionName(baseName.isEmpty ? "未命名分类" : baseName)
                    let color = JournalValidation.normalizedColorHex(category.colorHex)
                        ?? TaskCategory.fallbackColors[index % TaskCategory.fallbackColors.count]
                    let collection = JournalCollection(
                        id: category.id,
                        name: name,
                        colorHex: color,
                        createdAt: timestamp,
                        updatedAt: timestamp
                    )
                    collections.append(collection)
                    categoryCollectionIDs[category.id] = collection.id
                    categoryNames[category.id] = name
                }

                // Occurrences become dated tasks in their daily logs.
                var importedOccurrences = 0
                var reviewedWeeksByMonth: [JournalMonth: [WeeklyPlanWeek]] = [:]
                var archiveCollection: JournalCollection?
                for week in envelope.weeks {
                    if week.review != nil {
                        let month = JournalMonth(date: week.weekStart)
                        reviewedWeeksByMonth[month, default: []].append(week)
                    } else if !week.exceptions.isEmpty {
                        if archiveCollection == nil {
                            let collection = JournalCollection(
                                name: uniqueCollectionName("旧版周计划归档"),
                                colorHex: "#6B7280",
                                createdAt: timestamp,
                                updatedAt: timestamp
                            )
                            collections.append(collection)
                            archiveCollection = collection
                        }
                        if let collection = archiveCollection {
                            entries.append(
                                JournalEntry(
                                    id: uniqueEntryID(UUID()),
                                    kind: .note,
                                    state: .open,
                                    text: "周计划归档 · \(week.weekStart.iso) 起",
                                    location: .collection(collection.id),
                                    createdAt: week.generatedAt,
                                    updatedAt: week.generatedAt,
                                    legacyDetail: JournalLegacyDetail(
                                        source: "旧版周计划",
                                        summary: "该周含 \(week.exceptions.count) 条例外记录，原始周计划完整保留",
                                        rawJSON: rawJSON(week, encoder: encoder)
                                    )
                                )
                            )
                        }
                    }

                    for occurrence in week.occurrences {
                        let title = JournalValidation.normalizeLine(occurrence.title)
                        guard !title.isEmpty else {
                            issues.append("旧版周计划中存在空白任务标题，原始记录已在备份中保留")
                            continue
                        }
                        let categoryName = categoryNames[occurrence.categoryId] ?? "其他"
                        var summaryParts: [String] = ["旧版周计划", "分类：\(categoryName)"]
                        if let start = occurrence.startMinute {
                            summaryParts.append("计划 \(PlanTime.format(minute: start)) · \(occurrence.durationMinutes) 分钟")
                        } else if let label = occurrence.timeLabel, !label.isEmpty {
                            summaryParts.append("计划 \(label) · \(occurrence.durationMinutes) 分钟")
                        } else {
                            summaryParts.append("计划随时 · \(occurrence.durationMinutes) 分钟")
                        }
                        if let manual = occurrence.manualActualMinutes {
                            summaryParts.append("手动实际 \(manual) 分钟")
                        }
                        if let actual = occurrence.actualMinutes {
                            summaryParts.append("旧版实际 \(actual) 分钟")
                        }
                        if occurrence.actualMinutesMigration != nil {
                            summaryParts.append("含旧版实际时长迁移记录")
                        }
                        if !occurrence.executions.isEmpty {
                            summaryParts.append("计时执行记录 \(occurrence.executions.count) 条")
                        }
                        if occurrence.timer != nil {
                            summaryParts.append("保留旧计时快照（不继续运行）")
                        }
                        var collectionIDs: [UUID] = []
                        if let collectionID = categoryCollectionIDs[occurrence.categoryId] {
                            collectionIDs.append(collectionID)
                        }
                        let entry = JournalEntry(
                            id: uniqueEntryID(occurrence.id),
                            kind: .task,
                            state: occurrence.isDone ? .completed : .open,
                            text: title,
                            location: .daily(occurrence.date),
                            collectionIds: collectionIDs,
                            createdAt: occurrence.createdAt,
                            updatedAt: occurrence.completedAt ?? occurrence.createdAt,
                            legacyDetail: JournalLegacyDetail(
                                source: "旧版周计划",
                                summary: summaryParts.joined(separator: " · "),
                                rawJSON: rawJSON(occurrence, encoder: encoder)
                            )
                        )
                        entries.append(entry)
                        importedOccurrences += 1
                    }
                }
                report.importedOccurrences = importedOccurrences

                // Recurring templates are archived (not resumed as a timer or
                // scheduler) in a dedicated collection.
                if !envelope.templates.isEmpty {
                    let collection = JournalCollection(
                        name: uniqueCollectionName("旧版周期模板"),
                        colorHex: "#1F44E6",
                        createdAt: timestamp,
                        updatedAt: timestamp
                    )
                    collections.append(collection)
                    for template in envelope.templates {
                        let title = JournalValidation.normalizeLine(template.title)
                        guard !title.isEmpty else {
                            issues.append("旧版周期模板中存在空白标题，原始记录已在备份中保留")
                            continue
                        }
                        var summaryParts: [String] = [
                            "旧版周期任务",
                            "分类：\(categoryNames[template.categoryId] ?? "其他")",
                            Weekday.summary(template.weekdays)
                        ]
                        if let start = template.startMinute {
                            summaryParts.append("开始 \(PlanTime.format(minute: start))")
                        } else if let label = template.timeLabel, !label.isEmpty {
                            summaryParts.append("时间 \(label)")
                        }
                        summaryParts.append("预计 \(template.durationMinutes) 分钟")
                        var collectionIDs: [UUID] = []
                        if let categoryID = categoryCollectionIDs[template.categoryId] {
                            collectionIDs.append(categoryID)
                        }
                        entries.append(
                            JournalEntry(
                                id: uniqueEntryID(template.id),
                                kind: .note,
                                state: .open,
                                text: title,
                                location: .collection(collection.id),
                                collectionIds: collectionIDs,
                                createdAt: template.createdAt,
                                updatedAt: template.updatedAt,
                                legacyDetail: JournalLegacyDetail(
                                    source: "旧版周期模板",
                                    summary: summaryParts.joined(separator: " · "),
                                    rawJSON: rawJSON(template, encoder: encoder)
                                )
                            )
                        )
                        report.importedTemplates += 1
                    }
                }

                // Weekly reviews from the same month are combined into that
                // month's legacy reflection; the full original week JSON is
                // retained as read-only provenance.
                for (month, weeks) in reviewedWeeksByMonth.sorted(by: { $0.key < $1.key }) {
                    let sortedWeeks = weeks.sorted { $0.weekStart < $1.weekStart }
                    let reviews = sortedWeeks.compactMap { week -> (LocalDate, WeeklyReview)? in
                        guard let review = week.review else { return nil }
                        return (week.weekStart, review)
                    }
                    guard !reviews.isEmpty else { continue }
                    let reviewText = reviews.map { weekStart, review in
                        let text = JournalValidation.normalizeMultiline(review.review)
                        return "\(weekStart.iso) 周复盘：\n\(text.isEmpty ? "（未填写）" : text)"
                    }.joined(separator: "\n\n")
                    let goalsText = reviews.map { weekStart, review in
                        let text = JournalValidation.normalizeMultiline(review.nextWeekGoals)
                        return "\(weekStart.iso) 下周目标：\n\(text.isEmpty ? "（未填写）" : text)"
                    }.joined(separator: "\n\n")
                    let latest = reviews.map { $0.1.updatedAt }.max() ?? timestamp
                    let bundle = LegacyMonthlyBundle(month: month, weeks: sortedWeeks)
                    monthlyReflections.append(
                        JournalMonthlyReflection(
                            month: month,
                            review: reviewText,
                            nextFocus: goalsText,
                            updatedAt: latest,
                            legacyDetail: JournalLegacyDetail(
                                source: "旧版周复盘",
                                summary: "由旧版周计划中 \(reviews.count) 次周复盘合并，原始数据完整保留",
                                rawJSON: rawJSON(bundle, encoder: encoder)
                            )
                        )
                    )
                    report.importedReviews += reviews.count
                }
                _ = archiveCollection

                let sourceFile = "weekly-plans.json"
                let backupName = backups.count > 1 ? backups[1] : (backups.first ?? "")
                migrationSources.append(
                    JournalMigrationSource(
                        fileName: sourceFile,
                        backupFileName: backupName,
                        itemCount: importedOccurrences + report.importedTemplates + report.importedReviews
                    )
                )
            } catch {
                issues.append("weekly-plans.json 迁移失败：\((error as? MigrationError)?.description ?? "格式错误")；原文件与备份未改动")
            }
        }

        let state = JournalMigrationState(
            migratedAt: timestamp,
            sources: migrationSources,
            issues: issues
        )
        let payload = JournalMigrationPayload(
            entries: entries,
            collections: collections,
            dailyReflections: dailyReflections,
            monthlyReflections: monthlyReflections,
            migrationState: state
        )
        guard store.installMigration(payload) else {
            let message = store.lastSaveError ?? "写入新日志文件失败"
            report.error = "无法写入 journal.json：\(message)；旧版文件与备份均保留"
            report.issues = issues + [report.error!]
            return report
        }
        report.performed = true
        report.backups = backups
        report.issues = issues
        return report
    }
}
