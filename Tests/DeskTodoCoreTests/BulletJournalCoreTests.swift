import XCTest
@testable import DeskTodoCore

final class BulletJournalCoreTests: XCTestCase {
    private var directory: URL!
    private var fileURL: URL!
    private var calendar: Calendar!
    private var clock: Date!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("JournalCoreTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("journal.json")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        cal.firstWeekday = 2
        cal.minimumDaysInFirstWeek = 4
        calendar = cal
        clock = cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 12))!
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func makeStore() -> BulletJournalStore {
        BulletJournalStore(fileURL: fileURL, calendar: calendar) { [unowned self] in self.clock }
    }

    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("fixtures", isDirectory: true)
    }

    private func fixtureData(_ relativePath: String) throws -> Data {
        try Data(contentsOf: fixturesDirectory.appendingPathComponent(relativePath))
    }

    func testRapidLogParserSymbolsAndTypes() {
        XCTAssertEqual(RapidLogParser.parse("• 买牛奶"), RapidLogInput(kind: .task, text: "买牛奶"))
        XCTAssertEqual(RapidLogParser.parse("○ 开会"), RapidLogInput(kind: .event, text: "开会"))
        XCTAssertEqual(RapidLogParser.parse("– 一个想法"), RapidLogInput(kind: .note, text: "一个想法"))
        XCTAssertEqual(RapidLogParser.parse("普通任务"), RapidLogInput(kind: .task, text: "普通任务"))
        XCTAssertEqual(RapidLogParser.parse("普通笔记", defaultKind: .note), RapidLogInput(kind: .note, text: "普通笔记"))
        XCTAssertEqual(RapidLogParser.parse("任务:  多  空格 "), RapidLogInput(kind: .task, text: "多 空格"))
        XCTAssertNil(RapidLogParser.parse("   "))
        XCTAssertNil(RapidLogParser.parse("•   "))
    }

    func testJournalMonthArithmeticAndValidation() {
        let month = JournalMonth(year: 2026, month: 12)
        XCTAssertEqual(month.iso, "2026-12")
        XCTAssertEqual(month.adding(months: 1, calendar: calendar), JournalMonth(year: 2027, month: 1))
        XCTAssertEqual(month.adding(months: -11, calendar: calendar), JournalMonth(year: 2026, month: 1))
        XCTAssertEqual(month.dayCount(calendar: calendar), 31)
        XCTAssertEqual(JournalMonth(year: 2024, month: 2).dayCount(calendar: calendar), 29)
        XCTAssertEqual(JournalMonth(isoString: "2026-12"), month)
        XCTAssertNil(JournalMonth(isoString: "2026-13"))
    }

    func testEntriesStatesMigrationAndAtomicPersistence() throws {
        let store = makeStore()
        store.load()
        let day1 = LocalDate(year: 2026, month: 12, day: 23)
        let day2 = LocalDate(year: 2026, month: 12, day: 24)
        let month = JournalMonth(year: 2027, month: 1)
        let task = try XCTUnwrap(store.addEntry(kind: .task, text: " 写周报 ", location: .daily(day1)))
        let event = try XCTUnwrap(store.addEntry(kind: .event, text: "开会", location: .daily(day1)))
        let note = try XCTUnwrap(store.addEntry(kind: .note, text: "想法", location: .daily(day1)))
        XCTAssertEqual(store.dailyEntries(on: day1).map(\.id), [task.id, event.id, note.id])
        XCTAssertEqual(task.text, "写周报")
        XCTAssertNil(store.addEntry(kind: .task, text: "  ", location: .daily(day1)))

        XCTAssertTrue(store.toggleTaskCompletion(id: task.id))
        XCTAssertEqual(store.entry(id: task.id)?.state, .completed)
        XCTAssertTrue(store.toggleTaskCompletion(id: task.id))
        XCTAssertEqual(store.entry(id: task.id)?.state, .open)
        XCTAssertFalse(store.toggleTaskCompletion(id: event.id))
        XCTAssertFalse(store.cancelEntry(id: event.id))

        XCTAssertFalse(store.cancelEntry(id: note.id), "note cannot be cancelled as a task")
        XCTAssertTrue(store.cancelEntry(id: task.id))
        XCTAssertEqual(store.entry(id: task.id)?.state, .cancelled)
        XCTAssertTrue(store.reopenEntry(id: task.id))

        let migrated = try XCTUnwrap(store.migrateEntry(id: task.id, to: .daily(day2)))
        let source = try XCTUnwrap(store.entry(id: task.id))
        XCTAssertEqual(source.state, .migrated)
        XCTAssertEqual(source.migratedToId, migrated.id)
        XCTAssertEqual(migrated.migratedFromId, task.id)
        XCTAssertEqual(migrated.state, .open)
        XCTAssertEqual(store.dailyEntries(on: day2).map(\.id), [migrated.id])
        XCTAssertNil(store.migrateEntry(id: event.id, to: .daily(day2)), "events are not migrated tasks")

        let scheduled = try XCTUnwrap(store.migrateEntry(id: migrated.id, to: .future(month)))
        XCTAssertEqual(store.entry(id: migrated.id)?.state, .scheduled)
        XCTAssertEqual(store.futureEntries(in: month).map(\.id), [scheduled.id])
        XCTAssertTrue(store.moveEntry(id: scheduled.id, to: .monthly(month)))
        XCTAssertEqual(store.entry(id: scheduled.id)?.state, .open)
        XCTAssertEqual(store.monthlyEntries(in: month).map(\.id), [scheduled.id])
        XCTAssertTrue(store.moveEntry(id: scheduled.id, to: .daily(day2)))
        XCTAssertEqual(store.dailyEntries(on: day2).map(\.id), [migrated.id, scheduled.id])

        let reloaded = makeStore()
        reloaded.load()
        XCTAssertEqual(reloaded.entries.count, store.entries.count)
        XCTAssertEqual(reloaded.entries, store.entries)

        // Deleting a source clears links without touching the migrated target.
        XCTAssertTrue(store.deleteEntry(id: task.id))
        XCTAssertNil(store.entry(id: task.id))
        XCTAssertNil(store.entry(id: migrated.id)?.migratedFromId)
        XCTAssertEqual(store.dailyEntries(on: day2).count, 2)
    }

    func testCollectionsMembershipValidationAndDeletion() throws {
        let store = makeStore()
        store.load()
        let reading = try XCTUnwrap(store.addCollection(name: "  阅读 ", colorHex: "#b4690e"))
        XCTAssertEqual(reading.name, "阅读")
        XCTAssertEqual(reading.colorHex, "#B4690E")
        XCTAssertNil(store.addCollection(name: "  "))
        XCTAssertNil(store.addCollection(name: "阅读"))
        let project = try XCTUnwrap(store.addCollection(name: "项目"))
        XCTAssertTrue(store.updateCollection(id: project.id, name: "项目 A", colorHex: "#123456"))
        XCTAssertEqual(store.collection(id: project.id)?.colorHex, "#123456")
        XCTAssertFalse(store.updateCollection(id: project.id, name: "阅读"), "duplicate name rejected")

        let day = LocalDate(year: 2026, month: 12, day: 23)
        let task = try XCTUnwrap(store.addEntry(kind: .task, text: "读一章", location: .daily(day)))
        XCTAssertTrue(store.addEntryToCollection(entryID: task.id, collectionID: reading.id))
        XCTAssertFalse(store.addEntryToCollection(entryID: task.id, collectionID: reading.id))
        XCTAssertEqual(store.collectionEntries(id: reading.id).map(\.id), [task.id])
        let owned = try XCTUnwrap(store.addEntry(kind: .note, text: "合集内笔记", location: .collection(project.id)))
        XCTAssertEqual(store.collectionEntries(id: project.id).map(\.id), [owned.id])
        XCTAssertFalse(store.moveEntry(id: task.id, to: .collection(UUID())), "missing collection rejected")

        let before = store.entries
        XCTAssertTrue(store.archiveCollection(id: project.id))
        XCTAssertEqual(store.collection(id: project.id)?.isArchived, true)
        XCTAssertTrue(store.deleteCollection(id: project.id))
        XCTAssertNil(store.collection(id: project.id))
        XCTAssertEqual(store.entry(id: owned.id)?.location, .daily(day), "owned entry preserved on delete")
        XCTAssertEqual(store.entries.count, before.count)
        XCTAssertFalse(store.removeEntryFromCollection(entryID: task.id, collectionID: project.id))
        XCTAssertTrue(store.removeEntryFromCollection(entryID: task.id, collectionID: reading.id))
    }

    func testReflectionsSaveUnchangedAndDerivedIndex() throws {
        let store = makeStore()
        store.load()
        let day = LocalDate(year: 2026, month: 12, day: 23)
        XCTAssertEqual(store.saveDailyReflection(date: day, text: " 今天很专注 \n"), .saved)
        XCTAssertEqual(store.dailyReflection(on: day)?.text, "今天很专注")
        XCTAssertEqual(store.saveDailyReflection(date: day, text: "今天很专注"), .unchanged)
        let month = JournalMonth(year: 2026, month: 12)
        XCTAssertEqual(store.saveMonthlyReflection(month: month, review: "本月完成", nextFocus: "下月早起"), .saved)
        XCTAssertEqual(store.monthlyReflection(for: month)?.nextFocus, "下月早起")
        XCTAssertEqual(store.saveMonthlyReflection(month: month, review: " 本月完成 ", nextFocus: "下月早起"), .unchanged)

        let task = try XCTUnwrap(store.addEntry(kind: .task, text: "写年终总结", location: .daily(day)))
        _ = try XCTUnwrap(store.addEntry(kind: .event, text: "朋友生日", location: .daily(day)))
        _ = try XCTUnwrap(store.addEntry(kind: .note, text: "灵感", location: .daily(day)))
        let items = store.indexItems()
        XCTAssertTrue(items.contains { $0.entryId == task.id && $0.target == .daily(day) })
        XCTAssertTrue(items.contains { $0.isReflection && $0.target == .daily(day) && $0.title == "今天很专注" })
        XCTAssertTrue(items.contains { $0.isReflection && $0.target == .monthly(month) && $0.title.contains("下月早起") })
        let filtered = store.indexItems(matching: "年终")
        XCTAssertEqual(filtered.map(\.entryId), [task.id])
        XCTAssertTrue(store.indexItems(matching: "不存在的内容").isEmpty)
        XCTAssertEqual(store.saveDailyReflection(date: day, text: "  "), .saved)
        XCTAssertNil(store.dailyReflection(on: day))
    }

    func testFailedSaveRollsBackAndKeepsDraftSourceIntact() throws {
        // A directory where the journal file should be makes the atomic write fail.
        let blockedURL = directory.appendingPathComponent("blocked.json")
        try FileManager.default.createDirectory(at: blockedURL, withIntermediateDirectories: true)
        let store = BulletJournalStore(fileURL: blockedURL, calendar: calendar) { [unowned self] in self.clock }
        store.load()
        let day = LocalDate(year: 2026, month: 12, day: 23)
        XCTAssertNil(store.addEntry(kind: .task, text: "不会保存", location: .daily(day)))
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertNotNil(store.lastSaveError)
        XCTAssertEqual(
            store.saveDailyReflection(date: day, text: "保留的草稿"),
            .failed(store.lastSaveError ?? "")
        )
        XCTAssertNil(store.dailyReflection(on: day))
        XCTAssertTrue(store.collections.isEmpty)
    }

    func testTaskEventAssignmentValidationCascadesAndPersistence() throws {
        let store = makeStore()
        store.load()
        let day = LocalDate(year: 2026, month: 12, day: 23)
        let exam = try XCTUnwrap(store.addEntry(kind: .event, text: "英语六级考试", location: .daily(day)))
        let meeting = try XCTUnwrap(store.addEntry(kind: .event, text: "团队会议", location: .daily(day)))
        let note = try XCTUnwrap(store.addEntry(kind: .note, text: "复习资料", location: .daily(day)))
        let unassigned = try XCTUnwrap(store.addEntry(kind: .task, text: "报名考试", location: .daily(day)))
        XCTAssertNil(unassigned.eventId)

        let prep = try XCTUnwrap(
            store.addEntry(
                kind: .task,
                text: "复习两套真题",
                location: .daily(day),
                eventId: exam.id
            )
        )
        XCTAssertEqual(prep.eventId, exam.id)
        XCTAssertEqual(store.eventEntries().map(\.id), [exam.id, meeting.id])
        XCTAssertEqual(store.tasks(assignedToEvent: exam.id).map(\.id), [prep.id])
        XCTAssertNil(
            store.addEntry(kind: .event, text: "带事件的事件", location: .daily(day), eventId: exam.id),
            "events cannot belong to another event"
        )
        XCTAssertNil(
            store.addEntry(kind: .note, text: "带事件的笔记", location: .daily(day), eventId: exam.id)
        )
        XCTAssertNil(
            store.addEntry(kind: .task, text: "指向笔记", location: .daily(day), eventId: note.id),
            "eventId must point to an event"
        )
        XCTAssertNil(
            store.addEntry(kind: .task, text: "指向任务", location: .daily(day), eventId: unassigned.id)
        )
        XCTAssertNil(
            store.addEntry(kind: .task, text: "指向不存在", location: .daily(day), eventId: UUID())
        )

        XCTAssertTrue(store.setTaskEvent(id: unassigned.id, eventID: exam.id))
        XCTAssertEqual(store.entry(id: unassigned.id)?.eventId, exam.id)
        XCTAssertFalse(store.setTaskEvent(id: unassigned.id, eventID: exam.id), "same assignment is a no-op")
        XCTAssertTrue(store.setTaskEvent(id: unassigned.id, eventID: meeting.id))
        XCTAssertEqual(store.entry(id: unassigned.id)?.eventId, meeting.id)
        XCTAssertFalse(store.setTaskEvent(id: unassigned.id, eventID: note.id), "non-event target rejected")
        XCTAssertFalse(store.setTaskEvent(id: exam.id, eventID: meeting.id), "only tasks can belong to events")
        XCTAssertTrue(store.setTaskEvent(id: unassigned.id, eventID: nil))
        XCTAssertNil(store.entry(id: unassigned.id)?.eventId)

        // Migrating a task carries its event link to the new task while the
        // source history also keeps it.
        let migrated = try XCTUnwrap(store.migrateEntry(id: prep.id, to: .daily(LocalDate(year: 2026, month: 12, day: 24))))
        XCTAssertEqual(migrated.eventId, exam.id)
        XCTAssertEqual(store.entry(id: prep.id)?.eventId, exam.id)
        XCTAssertEqual(store.tasks(assignedToEvent: exam.id).map(\.id), [prep.id, migrated.id])

        // Editing kind clears links in both directions.
        XCTAssertTrue(store.updateEntry(id: unassigned.id, kind: .note))
        XCTAssertTrue(store.updateEntry(id: unassigned.id, kind: .task))
        XCTAssertTrue(store.setTaskEvent(id: unassigned.id, eventID: exam.id))
        XCTAssertTrue(store.updateEntry(id: unassigned.id, kind: .note))
        XCTAssertNil(store.entry(id: unassigned.id)?.eventId)
        XCTAssertTrue(store.updateEntry(id: unassigned.id, kind: .task))
        XCTAssertTrue(store.setTaskEvent(id: unassigned.id, eventID: exam.id))
        XCTAssertTrue(store.updateEntry(id: exam.id, text: "考试改笔记", kind: .note))
        XCTAssertNil(store.entry(id: prep.id)?.eventId, "event converted away detaches tasks")
        XCTAssertNil(store.entry(id: migrated.id)?.eventId)
        XCTAssertNil(store.entry(id: unassigned.id)?.eventId)

        // Deleting an event detaches its tasks without deleting them.
        let eventToDelete = try XCTUnwrap(store.addEntry(kind: .event, text: "临时事件", location: .daily(day)))
        let attached = try XCTUnwrap(
            store.addEntry(kind: .task, text: "临时任务", location: .daily(day), eventId: eventToDelete.id)
        )
        XCTAssertTrue(store.deleteEntry(id: eventToDelete.id))
        XCTAssertEqual(store.entry(id: attached.id)?.eventId, nil)
        XCTAssertNotNil(store.entry(id: attached.id))

        // Index detail/search exposes the event association and persistence
        // round-trips the optional field.
        let examTask = try XCTUnwrap(
            store.addEntry(kind: .task, text: "打印准考证", location: .daily(day), eventId: meeting.id)
        )
        XCTAssertTrue(store.indexItems().first(where: { $0.entryId == examTask.id })?.searchText.contains("团队会议") == true)
        XCTAssertTrue(store.indexItems().first(where: { $0.entryId == examTask.id })?.detail.contains("归属事件：团队会议") == true)
        let reloaded = makeStore()
        reloaded.load()
        XCTAssertEqual(reloaded.entry(id: examTask.id)?.eventId, meeting.id)
        XCTAssertNil(reloaded.entry(id: prep.id)?.eventId)
    }

    func testLegacyMigrationIsLosslessAndIdempotent() throws {
        let legacyEncoder = JSONEncoder()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        legacyEncoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(fractional.string(from: date))
        }
        let todos = [
            TodoItem(title: "旧待办一", createdAt: clock),
            TodoItem(title: "旧待办二", isDone: true, createdAt: clock.addingTimeInterval(-3600), completedAt: clock)
        ]
        let todosData = try legacyEncoder.encode(LegacyTodos(version: 1, items: todos))
        try todosData.write(to: directory.appendingPathComponent("todos.json"))
        let todosOriginal = try Data(contentsOf: directory.appendingPathComponent("todos.json"))

        let category = TaskCategory(id: UUID(), name: "阅读", colorHex: "#B4690E")
        let start = LocalDate(year: 2026, month: 12, day: 21)
        let execution = WeeklyTaskExecution(
            plannedStartMinute: 8 * 60,
            plannedDurationMinutes: 30,
            actualStartedAt: clock.addingTimeInterval(-7200),
            actualCompletedAt: clock.addingTimeInterval(-5400),
            pausedSeconds: 120,
            effectiveSeconds: 1680
        )
        let occurrence = WeeklyTaskOccurrence(
            id: UUID(),
            date: start,
            title: "读论文",
            categoryId: category.id,
            startMinute: 8 * 60,
            durationMinutes: 30,
            isDone: true,
            completedAt: clock.addingTimeInterval(-5400),
            actualMinutes: 28,
            manualActualMinutes: 5,
            executions: [execution],
            createdAt: clock.addingTimeInterval(-9000)
        )
        let template = WeeklyTaskTemplate(
            id: UUID(),
            title: "晨间阅读",
            categoryId: category.id,
            weekdays: [.monday, .wednesday],
            startMinute: 8 * 60,
            durationMinutes: 30,
            createdAt: clock.addingTimeInterval(-20000)
        )
        let review = WeeklyReview(review: "本周不错", nextWeekGoals: "继续阅读", updatedAt: clock)
        let week = WeeklyPlanWeek(
            weekStart: start,
            generatedAt: clock,
            occurrences: [occurrence],
            review: review,
            exceptions: [WeeklyTaskException(templateId: template.id, date: start, kind: .deleted)]
        )
        let weeklyData = try legacyEncoder.encode(
            LegacyWeekly(version: 1, categories: [category], templates: [template], weeks: [week])
        )
        try weeklyData.write(to: directory.appendingPathComponent("weekly-plans.json"))
        let weeklyOriginal = try Data(contentsOf: directory.appendingPathComponent("weekly-plans.json"))

        let store = makeStore()
        let report = JournalMigration.migrateIfNeeded(dataDirectory: directory, store: store, calendar: calendar) { [unowned self] in self.clock }
        XCTAssertNil(report.error)
        XCTAssertTrue(report.performed)
        XCTAssertEqual(report.importedTodos, 2)
        XCTAssertEqual(report.importedOccurrences, 1)
        XCTAssertEqual(report.importedTemplates, 1)
        XCTAssertEqual(report.importedReviews, 1)
        XCTAssertEqual(report.backups.count, 2)
        XCTAssertTrue(report.issues.isEmpty)
        for backup in report.backups {
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(backup).path))
        }
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("todos.json")), todosOriginal)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("weekly-plans.json")), weeklyOriginal)

        store.load()
        let collection = try XCTUnwrap(store.collections.first { $0.name == "阅读" })
        XCTAssertEqual(collection.id, category.id)
        XCTAssertEqual(collection.colorHex, "#B4690E")
        let migratedTodo = try XCTUnwrap(store.entries.first { $0.text == "旧待办一" })
        XCTAssertEqual(migratedTodo.kind, .task)
        XCTAssertEqual(migratedTodo.location, .daily(LocalDate(date: clock, calendar: calendar)))
        XCTAssertTrue(migratedTodo.legacyDetail?.rawJSON?.contains("旧待办一") == true)
        let migratedOccurrence = try XCTUnwrap(store.entries.first { $0.text == "读论文" })
        XCTAssertEqual(migratedOccurrence.location, .daily(start))
        XCTAssertEqual(migratedOccurrence.state, .completed)
        XCTAssertTrue(migratedOccurrence.collectionIds.contains(category.id))
        XCTAssertTrue(migratedOccurrence.legacyDetail?.summary.contains("计时执行记录 1 条") == true)
        XCTAssertTrue(migratedOccurrence.legacyDetail?.summary.contains("手动实际 5 分钟") == true)
        XCTAssertTrue(migratedOccurrence.legacyDetail?.rawJSON?.contains("effectiveSeconds") == true)
        let templatesCollection = try XCTUnwrap(store.collections.first { $0.name == "旧版周期模板" })
        XCTAssertTrue(store.collectionEntries(id: templatesCollection.id).contains { $0.text == "晨间阅读" })
        let month = JournalMonth(year: 2026, month: 12)
        let monthly = try XCTUnwrap(store.monthlyReflection(for: month))
        XCTAssertTrue(monthly.review.contains("本周不错"))
        XCTAssertTrue(monthly.nextFocus.contains("继续阅读"))
        XCTAssertTrue(monthly.legacyDetail?.rawJSON?.contains("exceptions") == true)
        XCTAssertTrue(store.indexItems(matching: "晨间阅读").count == 1)

        // Second run is a no-op and does not duplicate anything.
        let count = store.entries.count
        let again = JournalMigration.migrateIfNeeded(dataDirectory: directory, store: store, calendar: calendar) { [unowned self] in self.clock }
        XCTAssertFalse(again.performed)
        store.load()
        XCTAssertEqual(store.entries.count, count)
    }

    func testAddEntryOptionalCollectionReferences() throws {
        let store = makeStore()
        store.load()
        let day = LocalDate(year: 2026, month: 12, day: 23)
        let reading = try XCTUnwrap(store.addCollection(name: "阅读"))
        let project = try XCTUnwrap(store.addCollection(name: "项目"))

        let dailyNote = try XCTUnwrap(store.addEntry(
            kind: .note,
            text: "参考",
            location: .daily(day),
            collectionIds: [reading.id]
        ))
        XCTAssertEqual(dailyNote.collectionIds, [reading.id])
        XCTAssertTrue(store.collectionEntries(id: reading.id).contains { $0.id == dailyNote.id })

        // Owning collection is implied by location and must not be duplicated;
        // an additional referenced collection is kept.
        let owned = try XCTUnwrap(store.addEntry(
            kind: .task,
            text: "合集内任务",
            location: .collection(reading.id),
            collectionIds: [reading.id, project.id]
        ))
        XCTAssertEqual(owned.collectionIds, [project.id])
        XCTAssertTrue(store.collectionEntries(id: reading.id).contains { $0.id == owned.id })
        XCTAssertTrue(store.collectionEntries(id: project.id).contains { $0.id == owned.id })

        let count = store.entries.count
        XCTAssertNil(store.addEntry(kind: .task, text: "无效合集", location: .daily(day), collectionIds: [UUID()]))
        XCTAssertEqual(store.entries.count, count)

        XCTAssertTrue(store.archiveCollection(id: project.id))
        XCTAssertNil(store.addEntry(kind: .event, text: "归档合集", location: .daily(day), collectionIds: [project.id]))
        XCTAssertEqual(store.entries.count, count)

        let reloaded = makeStore()
        reloaded.load()
        XCTAssertEqual(reloaded.entry(id: dailyNote.id)?.collectionIds, [reading.id])
        XCTAssertEqual(reloaded.entry(id: owned.id)?.collectionIds, [project.id])
    }

    func testMigrationHandlesCorruptLegacyFileWithoutOverwritingIt() throws {
        let badURL = directory.appendingPathComponent("todos.json")
        let bad = Data("not-json".utf8)
        try bad.write(to: badURL)
        let store = makeStore()
        let report = JournalMigration.migrateIfNeeded(dataDirectory: directory, store: store, calendar: calendar) { [unowned self] in self.clock }
        XCTAssertNil(report.error)
        XCTAssertTrue(report.performed)
        XCTAssertFalse(report.issues.isEmpty)
        XCTAssertEqual(try Data(contentsOf: badURL), bad)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(report.backups[0]).path))
        store.load()
        XCTAssertNotNil(store.migrationState)
        XCTAssertFalse(store.migrationState?.issues.isEmpty ?? true)
    }

    func testMissingJournalIsNotCreatedByLoad() {
        let store = makeStore()
        XCTAssertEqual(store.loadState, .notLoaded)
        store.load()
        XCTAssertEqual(store.loadState, .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(store.isEmptyJournal)

        XCTAssertTrue(store.initializeEmptyJournalIfNeeded())
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertFalse(store.initializeEmptyJournalIfNeeded())

        let reloaded = makeStore()
        reloaded.load()
        XCTAssertEqual(reloaded.loadState, .loaded)
        XCTAssertTrue(reloaded.isEmptyJournal)
    }

    func testUnsupportedVersionAndUnknownFieldsProtectOriginalFile() throws {
        let unsupported = try fixtureData("journal/unsupported-v99.json")
        try unsupported.write(to: fileURL)
        let store = makeStore()
        store.load()
        XCTAssertEqual(store.loadState, .unsupportedVersion(99))
        XCTAssertEqual(store.writeProtection?.kind, .unsupportedVersion)
        XCTAssertFalse(store.isWritable)
        XCTAssertNil(store.addEntry(
            kind: .note,
            text: "不应写入",
            location: .daily(LocalDate(date: clock, calendar: calendar))
        ))
        XCTAssertEqual(try Data(contentsOf: fileURL), unsupported)
        let extras = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.contains("backup") || $0.contains("corrupt") }
        XCTAssertTrue(extras.isEmpty)

        let unknown = try fixtureData("journal/v1-unknown-field.json")
        try unknown.write(to: fileURL, options: .atomic)
        let unknownStore = makeStore()
        unknownStore.load()
        guard case .unknownField(let issue) = unknownStore.loadState else {
            return XCTFail("Expected unknownField, got \(unknownStore.loadState)")
        }
        XCTAssertTrue(issue.contains("futureMetadata"))
        XCTAssertEqual(unknownStore.writeProtection?.kind, .unknownField)
        XCTAssertFalse(unknownStore.isWritable)
        XCTAssertNil(unknownStore.addEntry(
            kind: .note,
            text: "不应写入",
            location: .daily(LocalDate(date: clock, calendar: calendar))
        ))
        XCTAssertEqual(try Data(contentsOf: fileURL), unknown)
        let unknownExtras = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.contains("backup") || $0.contains("corrupt") }
        XCTAssertTrue(unknownExtras.isEmpty)
    }

    func testUnknownEnumValuesUseCompatibilityWriteProtection() throws {
        let cases: [(path: String, expectedIssue: String)] = [
            ("journal/v1-unknown-kind.json", "kind = futureTask"),
            ("journal/v1-unknown-state.json", "state = paused"),
            ("journal/v1-unknown-location.json", "location.kind = weekly")
        ]
        let day = LocalDate(year: 2026, month: 12, day: 23)
        let month = JournalMonth(year: 2026, month: 12)
        for (path, expectedIssue) in cases {
            let fixture = try fixtureData(path)
            try fixture.write(to: fileURL, options: .atomic)
            let store = makeStore()
            store.load()
            guard case .unknownEnumValue(let issue) = store.loadState else {
                XCTFail("Expected unknownEnumValue for \(path), got \(store.loadState)")
                continue
            }
            XCTAssertTrue(issue.contains(expectedIssue), "\(path): \(issue)")
            XCTAssertEqual(store.writeProtection?.kind, .unknownEnumValue, path)
            XCTAssertEqual(store.writeProtection?.canRetryMigration, false, path)
            XCTAssertFalse(store.isWritable, path)
            XCTAssertFalse(store.initializeEmptyJournalIfNeeded(), path)

            XCTAssertNil(store.addEntry(kind: .note, text: "不应写入", location: .daily(day)), path)
            XCTAssertNil(store.addCollection(name: "不应创建"), path)
            if case .failed = store.saveDailyReflection(date: day, text: "不应保存") {
            } else {
                XCTFail("Expected daily reflection save to fail under protection: \(path)")
            }
            if case .failed = store.saveMonthlyReflection(month: month, review: "不应保存", nextFocus: "") {
            } else {
                XCTFail("Expected monthly reflection save to fail under protection: \(path)")
            }
            XCTAssertEqual(try Data(contentsOf: fileURL), fixture, "\(path) must stay byte-identical")
            let extras = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.contains("backup") || $0.contains("corrupt") }
            XCTAssertTrue(extras.isEmpty, "\(path) must not enter corrupt-file backup recovery")
        }
    }

    func testStructurallyIncompatibleJSONUsesWriteProtection() throws {
        let day = LocalDate(year: 2026, month: 12, day: 23)
        let month = JournalMonth(year: 2026, month: 12)
        let cases: [(path: String, expectedFragments: [String])] = [
            ("journal/v1-missing-field.json", ["缺少必要字段", "monthlyReflections"]),
            ("journal/v1-type-mismatch.json", ["字段类型不兼容", "entries"]),
            ("journal/v1-missing-entry-field.json", ["缺少必要字段", "text"])
        ]
        for (path, fragments) in cases {
            let fixture = try fixtureData(path)
            try fixture.write(to: fileURL, options: .atomic)
            let store = makeStore()
            store.load()
            guard case .incompatibleStructure(let issue) = store.loadState else {
                XCTFail("Expected incompatibleStructure for \(path), got \(store.loadState)")
                continue
            }
            for fragment in fragments {
                XCTAssertTrue(issue.contains(fragment), "\(path): \(issue) missing \(fragment)")
            }
            XCTAssertEqual(store.writeProtection?.kind, .incompatibleStructure, path)
            XCTAssertEqual(store.writeProtection?.canRetryMigration, false, path)
            XCTAssertFalse(store.isWritable, path)
            XCTAssertFalse(store.initializeEmptyJournalIfNeeded(), path)
            XCTAssertNil(store.addEntry(kind: .note, text: "不应写入", location: .daily(day)), path)
            XCTAssertNil(store.addCollection(name: "不应创建"), path)
            if case .failed = store.saveDailyReflection(date: day, text: "不应保存") {
            } else {
                XCTFail("Expected daily reflection save to fail under incompatible structure: \(path)")
            }
            if case .failed = store.saveMonthlyReflection(month: month, review: "不应保存", nextFocus: "") {
            } else {
                XCTFail("Expected monthly reflection save to fail under incompatible structure: \(path)")
            }
            XCTAssertEqual(try Data(contentsOf: fileURL), fixture, "\(path) must stay byte-identical")
            let extras = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.contains("backup") || $0.contains("corrupt") }
            XCTAssertTrue(extras.isEmpty, "\(path) must not create corruption backups")
        }

        let inlineCases: [(name: String, json: String, expectedFragment: String)] = [
            ("top-level array", "[1, 2, 3]", "根节点"),
            ("version wrong type", """
            {"version":"1","entries":[],"collections":[],"dailyReflections":[],"monthlyReflections":[]}
            """, "$.version"),
            ("non-string enum type", """
            {
              "version": 1,
              "entries": [{
                "id": "99999999-9999-4999-8999-999999999999",
                "kind": 42,
                "state": "open",
                "text": "字段类型错误",
                "location": {"kind": "daily", "date": "2026-12-23"},
                "collectionIds": [],
                "createdAt": "2026-12-23T08:00:00.000Z",
                "updatedAt": "2026-12-23T08:00:00.000Z"
              }],
              "collections": [],
              "dailyReflections": [],
              "monthlyReflections": []
            }
            """, "字段类型不兼容 $.entries")
        ]
        for item in inlineCases {
            let data = Data(item.json.utf8)
            try data.write(to: fileURL, options: .atomic)
            let store = makeStore()
            store.load()
            guard case .incompatibleStructure(let issue) = store.loadState else {
                XCTFail("Expected incompatibleStructure for \(item.name), got \(store.loadState)")
                continue
            }
            XCTAssertTrue(issue.contains(item.expectedFragment), "\(item.name): \(issue)")
            XCTAssertEqual(store.writeProtection?.kind, .incompatibleStructure, item.name)
            XCTAssertFalse(store.isWritable, item.name)
            XCTAssertEqual(try Data(contentsOf: fileURL), data, item.name)
            let extras = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.contains("backup") || $0.contains("corrupt") }
            XCTAssertTrue(extras.isEmpty, "\(item.name) must not create corruption backups")
        }
    }

    func testCorruptJournalBacksUpWithoutDeletingOlderBackup() throws {
        let corrupt = try fixtureData("journal/corrupt.json")
        try corrupt.write(to: fileURL)
        let stamp = Int(clock.timeIntervalSince1970)
        let olderBackup = directory.appendingPathComponent("journal.corrupt-\(stamp).json")
        let olderData = Data("older-backup".utf8)
        try olderData.write(to: olderBackup)

        let store = makeStore()
        store.load()
        let backupName = "journal.corrupt-\(stamp)-2.json"
        XCTAssertEqual(
            store.loadState,
            .recoveredFromCorruption(backupFileName: backupName, writesBlocked: false)
        )
        XCTAssertEqual(try Data(contentsOf: olderBackup), olderData)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(backupName)), corrupt)
        XCTAssertTrue(store.isEmptyJournal)
        XCTAssertNotNil(store.addEntry(
            kind: .note,
            text: "备份后新记录",
            location: .daily(LocalDate(date: clock, calendar: calendar))
        ))
        let reloaded = makeStore()
        reloaded.load()
        XCTAssertEqual(reloaded.loadState, .loaded)
        XCTAssertEqual(reloaded.entries.map(\.text), ["备份后新记录"])
    }

    func testMigrationBackupFailureLeavesNoEmptyJournalAndKeepsLegacy() throws {
        let todosData = try fixtureData("legacy/todos-v1.json")
        let todosURL = directory.appendingPathComponent("todos.json")
        try todosData.write(to: todosURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        let permissionsEnforced = !FileManager.default.isWritableFile(atPath: directory.path)
        guard permissionsEnforced else {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            throw XCTSkip("Directory permissions are not enforced for the current test user")
        }
        let store = makeStore()
        let report = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: store,
            calendar: calendar
        ) { [unowned self] in self.clock }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        XCTAssertNotNil(report.error)
        XCTAssertFalse(report.performed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(store.loadState, .missing)
        XCTAssertEqual(store.writeProtection?.kind, .legacyMigrationFailed)
        XCTAssertEqual(store.writeProtection?.canRetryMigration, true)
        XCTAssertFalse(store.isWritable)

        let day = LocalDate(year: 2026, month: 12, day: 23)
        let month = JournalMonth(year: 2026, month: 12)
        XCTAssertNil(store.addEntry(kind: .task, text: "迁移失败后不应写入", location: .daily(day)))
        XCTAssertNil(store.addCollection(name: "不应创建"))
        if case .failed = store.saveDailyReflection(date: day, text: "不应保存") {
        } else {
            XCTFail("Expected blocked daily reflection save after migration failure")
        }
        if case .failed = store.saveMonthlyReflection(month: month, review: "不应保存", nextFocus: "") {
        } else {
            XCTFail("Expected blocked monthly reflection save after migration failure")
        }
        XCTAssertFalse(store.initializeEmptyJournalIfNeeded())
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(try Data(contentsOf: todosURL), todosData)
        XCTAssertEqual(store.loadState, .missing)

        // Relaunch while migration still fails: protection must remain active
        // and ordinary edits must still not create an implicit journal.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        let relaunched = makeStore()
        relaunched.load()
        let failedAgain = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: relaunched,
            calendar: calendar
        ) { [unowned self] in self.clock.addingTimeInterval(10) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        XCTAssertNotNil(failedAgain.error)
        XCTAssertFalse(failedAgain.performed)
        XCTAssertEqual(relaunched.writeProtection?.kind, .legacyMigrationFailed)
        XCTAssertFalse(relaunched.isWritable)
        XCTAssertNil(relaunched.addEntry(kind: .note, text: "重启后仍不应写入", location: .daily(day)))
        XCTAssertFalse(relaunched.initializeEmptyJournalIfNeeded())
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(try Data(contentsOf: todosURL), todosData)

        // Explicit retry (the protection banner action) succeeds and unlocks writes.
        let retry = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: relaunched,
            calendar: calendar
        ) { [unowned self] in self.clock.addingTimeInterval(20) }
        XCTAssertNil(retry.error)
        XCTAssertTrue(retry.performed)
        XCTAssertEqual(retry.importedTodos, 2)
        XCTAssertTrue(relaunched.isWritable)
        XCTAssertNil(relaunched.writeProtection)
        XCTAssertEqual(relaunched.loadState, .loaded)
        XCTAssertEqual(relaunched.entries.count, 2)
        XCTAssertEqual(try Data(contentsOf: todosURL), todosData)

        let restarted = makeStore()
        restarted.load()
        XCTAssertEqual(restarted.loadState, .loaded)
        XCTAssertTrue(restarted.isWritable)
        XCTAssertEqual(restarted.entries.count, 2)
        XCTAssertNotNil(relaunched.addEntry(kind: .note, text: "迁移完成后可写入", location: .daily(day)))
        XCTAssertEqual(try Data(contentsOf: todosURL), todosData)
    }

    func testMigrationRetryReloadsRestoredJournalFromDiskBeforeWriting() throws {
        let todosData = try fixtureData("legacy/todos-v1.json")
        let todosURL = directory.appendingPathComponent("todos.json")
        try todosData.write(to: todosURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        let permissionsEnforced = !FileManager.default.isWritableFile(atPath: directory.path)
        guard permissionsEnforced else {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            throw XCTSkip("Directory permissions are not enforced for the current test user")
        }
        let store = makeStore()
        let failed = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: store,
            calendar: calendar
        ) { [unowned self] in self.clock }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        XCTAssertNotNil(failed.error)
        XCTAssertEqual(store.writeProtection?.kind, .legacyMigrationFailed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        // The user restores a journal file while the stale protected store is
        // still alive. Retrying migration must reload disk first and not
        // overwrite this newly restored data.
        let restoredData = try fixtureData("journal/v1-full.json")
        try restoredData.write(to: fileURL, options: .atomic)
        let retry = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: store,
            calendar: calendar
        ) { [unowned self] in self.clock.addingTimeInterval(30) }
        XCTAssertNil(retry.error)
        XCTAssertFalse(retry.performed)
        XCTAssertTrue(retry.backups.isEmpty)
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertTrue(store.isWritable)
        XCTAssertNil(store.writeProtection)
        XCTAssertEqual(store.entries.count, 7)
        XCTAssertFalse(store.entries.contains { $0.text == "旧版待办：整理书桌" })
        XCTAssertEqual(try Data(contentsOf: fileURL), restoredData)
        XCTAssertEqual(try Data(contentsOf: todosURL), todosData)
        let backupFiles = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.contains("backup") }
        XCTAssertTrue(backupFiles.isEmpty)
    }

    func testPartialMigrationMergesUserMonthlyReflectionAndRepeatedRetryIsIdempotent() throws {
        let todosData = try fixtureData("legacy/todos-v1.json")
        let todosURL = directory.appendingPathComponent("todos.json")
        try todosData.write(to: todosURL)
        let weeklyURL = directory.appendingPathComponent("weekly-plans.json")
        let badWeekly = try fixtureData("journal/corrupt.json")
        try badWeekly.write(to: weeklyURL)

        let initialStore = makeStore()
        let first = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: initialStore,
            calendar: calendar
        ) { [unowned self] in self.clock }
        XCTAssertNil(first.error)
        XCTAssertTrue(first.performed)
        XCTAssertEqual(first.importedTodos, 2)
        XCTAssertEqual(first.pendingSources, ["weekly-plans.json"])

        let month = JournalMonth(year: 2026, month: 12)
        XCTAssertEqual(
            initialStore.saveMonthlyReflection(
                month: month,
                review: "我自己的月度反思",
                nextFocus: "我的下月重点"
            ),
            .saved
        )

        // Fix the legacy weekly file and simulate a relaunch before retrying.
        let weeklyData = try fixtureData("legacy/weekly-plans-v1.json")
        try weeklyData.write(to: weeklyURL, options: .atomic)
        let store = makeStore()
        store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.migrationState?.pendingSources?.map(\.fileName), ["weekly-plans.json"])

        let retry = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: store,
            calendar: calendar
        ) { [unowned self] in self.clock.addingTimeInterval(60) }
        XCTAssertNil(retry.error)
        XCTAssertTrue(retry.performed)
        XCTAssertEqual(retry.importedTodos, 0)
        XCTAssertEqual(retry.importedOccurrences, 1)
        XCTAssertEqual(retry.importedTemplates, 1)
        XCTAssertEqual(retry.importedReviews, 1)
        XCTAssertEqual(retry.pendingSources, [])
        XCTAssertEqual(store.migrationState?.sources.map(\.fileName), ["todos.json", "weekly-plans.json"])
        XCTAssertNil(store.migrationState?.pendingSources)

        XCTAssertEqual(store.monthlyReflections.filter { $0.month == month }.count, 1)
        let merged = try XCTUnwrap(store.monthlyReflection(for: month))
        XCTAssertTrue(merged.review.hasPrefix("我自己的月度反思"))
        XCTAssertTrue(merged.review.contains("【旧版周复盘·迁移合并】"))
        XCTAssertTrue(merged.review.contains("2026-12-21 周复盘：\n本周不错"))
        XCTAssertTrue(merged.nextFocus.hasPrefix("我的下月重点"))
        XCTAssertTrue(merged.nextFocus.contains("【旧版周目标·迁移合并】"))
        XCTAssertTrue(merged.nextFocus.contains("2026-12-21 下周目标：\n继续阅读"))
        XCTAssertEqual(merged.legacyDetail?.source, "旧版周复盘")
        XCTAssertTrue(merged.legacyDetail?.summary.contains("已保留用户当前月度反思") == true)
        XCTAssertTrue(merged.legacyDetail?.rawJSON?.contains("weekAudit") == true)
        XCTAssertTrue(merged.legacyDetail?.rawJSON?.contains("timerAudit") == true)
        XCTAssertEqual(merged.review.components(separatedBy: "【旧版周复盘·迁移合并】").count - 1, 1)
        XCTAssertEqual(merged.review.components(separatedBy: "本周不错").count - 1, 1)
        XCTAssertEqual(merged.nextFocus.components(separatedBy: "【旧版周目标·迁移合并】").count - 1, 1)
        XCTAssertEqual(merged.nextFocus.components(separatedBy: "继续阅读").count - 1, 1)
        XCTAssertEqual(try Data(contentsOf: weeklyURL), weeklyData)

        // Re-running after success is a no-op and keeps exactly one reflection.
        let repeatNoop = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: store,
            calendar: calendar
        ) { [unowned self] in self.clock.addingTimeInterval(120) }
        XCTAssertFalse(repeatNoop.performed)
        XCTAssertEqual(store.monthlyReflections.count, 1)
        XCTAssertEqual(store.monthlyReflection(for: month)?.review, merged.review)
        XCTAssertEqual(store.monthlyReflection(for: month)?.nextFocus, merged.nextFocus)

        // Force the same weekly source to be attempted again against the
        // already-merged reflection to verify merge markers/content stay single.
        let journalData = try Data(contentsOf: fileURL)
        let root = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: journalData) as? [String: Any]
        )
        var rewrittenRoot = root
        if var reflections = rewrittenRoot["monthlyReflections"] as? [[String: Any]],
           let index = reflections.firstIndex(where: {
               guard let iso = $0["month"] as? [String: Any],
                     let year = iso["year"] as? Int,
                     let monthNumber = iso["month"] as? Int else { return false }
               return year == month.year && monthNumber == month.month
           }) {
            reflections[index].removeValue(forKey: "legacyDetail")
            rewrittenRoot["monthlyReflections"] = reflections
        }
        if var state = rewrittenRoot["migrationState"] as? [String: Any] {
            if var sources = state["sources"] as? [[String: Any]] {
                sources.removeAll { ($0["fileName"] as? String) == "weekly-plans.json" }
                state["sources"] = sources
            }
            state["pendingSources"] = [[
                "fileName": "weekly-plans.json",
                "lastError": "格式错误",
                "lastAttemptAt": "2026-12-23T12:00:00.000Z"
            ]]
            rewrittenRoot["migrationState"] = state
        }
        // Remove weekly-imported records so the retry only re-merges the
        // reflection against the existing user reflection, matching a retry
        // of a source whose non-reflection state was not persisted.
        if let entries = rewrittenRoot["entries"] as? [[String: Any]] {
            rewrittenRoot["entries"] = entries.filter { entry in
                guard let detail = entry["legacyDetail"] as? [String: Any],
                      let source = detail["source"] as? String else { return true }
                return source != "旧版周计划" && source != "旧版周期模板"
            }
        }
        if let collections = rewrittenRoot["collections"] as? [[String: Any]] {
            rewrittenRoot["collections"] = collections.filter { collection in
                let name = collection["name"] as? String ?? ""
                return !name.hasPrefix("旧版周期模板") && !name.hasPrefix("旧版周计划归档")
                    && name != "阅读"
            }
        }
        let rewritten = try JSONSerialization.data(
            withJSONObject: rewrittenRoot,
            options: [.prettyPrinted, .sortedKeys]
        )
        try rewritten.write(to: fileURL, options: .atomic)

        let retryStore = makeStore()
        retryStore.load()
        XCTAssertEqual(retryStore.loadState, .loaded)
        XCTAssertEqual(retryStore.monthlyReflections.count, 1)
        let forcedRetry = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: retryStore,
            calendar: calendar
        ) { [unowned self] in self.clock.addingTimeInterval(180) }
        XCTAssertNil(forcedRetry.error)
        XCTAssertTrue(forcedRetry.performed)
        XCTAssertEqual(forcedRetry.pendingSources, [])
        XCTAssertEqual(retryStore.monthlyReflections.count, 1)
        let afterForcedRetry = try XCTUnwrap(retryStore.monthlyReflection(for: month))
        XCTAssertEqual(afterForcedRetry.review, merged.review)
        XCTAssertEqual(afterForcedRetry.nextFocus, merged.nextFocus)
        XCTAssertEqual(afterForcedRetry.review.components(separatedBy: "【旧版周复盘·迁移合并】").count - 1, 1)
        XCTAssertEqual(afterForcedRetry.review.components(separatedBy: "本周不错").count - 1, 1)
        XCTAssertEqual(afterForcedRetry.nextFocus.components(separatedBy: "【旧版周目标·迁移合并】").count - 1, 1)
        XCTAssertEqual(afterForcedRetry.nextFocus.components(separatedBy: "继续阅读").count - 1, 1)
    }

    func testPartialLegacyMigrationRetriesOnlyFailedFileWithoutDuplicates() throws {
        let todosData = try fixtureData("legacy/todos-v1.json")
        let todosURL = directory.appendingPathComponent("todos.json")
        try todosData.write(to: todosURL)
        let weeklyURL = directory.appendingPathComponent("weekly-plans.json")
        let badWeekly = try fixtureData("journal/corrupt.json")
        try badWeekly.write(to: weeklyURL)

        let store = makeStore()
        let first = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: store,
            calendar: calendar
        ) { [unowned self] in self.clock }
        XCTAssertNil(first.error)
        XCTAssertTrue(first.performed)
        XCTAssertEqual(first.importedTodos, 2)
        XCTAssertEqual(first.pendingSources, ["weekly-plans.json"])
        XCTAssertFalse(first.issues.isEmpty)
        XCTAssertEqual(first.backups.count, 2)
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertEqual(store.migrationState?.sources.map(\.fileName), ["todos.json"])
        XCTAssertEqual(store.migrationState?.pendingSources?.map(\.fileName), ["weekly-plans.json"])
        XCTAssertEqual(try Data(contentsOf: todosURL), todosData)
        XCTAssertEqual(try Data(contentsOf: weeklyURL), badWeekly)
        let todoIDs = Set(store.entries.map(\.id))

        // Simulate relaunch with the failed legacy file fixed.
        let weeklyData = try fixtureData("legacy/weekly-plans-v1.json")
        try weeklyData.write(to: weeklyURL)
        let relaunched = makeStore()
        relaunched.load()
        XCTAssertEqual(relaunched.loadState, .loaded)
        XCTAssertEqual(relaunched.entries.count, 2)
        let second = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: relaunched,
            calendar: calendar
        ) { [unowned self] in self.clock.addingTimeInterval(60) }
        XCTAssertNil(second.error)
        XCTAssertTrue(second.performed)
        XCTAssertEqual(second.importedTodos, 0)
        XCTAssertEqual(second.importedOccurrences, 1)
        XCTAssertEqual(second.importedTemplates, 1)
        XCTAssertEqual(second.importedReviews, 1)
        XCTAssertEqual(second.pendingSources, [])
        XCTAssertTrue(second.issues.isEmpty)
        XCTAssertEqual(second.backups.count, 1)
        XCTAssertTrue(Set(relaunched.entries.map(\.id)).isSuperset(of: todoIDs))
        XCTAssertEqual(relaunched.entries.filter { $0.legacyDetail?.source == "旧版待办" }.count, 2)
        let occurrenceID = try XCTUnwrap(UUID(uuidString: "dddddddd-0000-4000-8000-000000000001"))
        XCTAssertEqual(relaunched.entries.filter { $0.id == occurrenceID }.count, 1)
        XCTAssertEqual(
            relaunched.migrationState?.sources.map(\.fileName),
            ["todos.json", "weekly-plans.json"]
        )
        XCTAssertNil(relaunched.migrationState?.pendingSources)
        XCTAssertEqual(relaunched.entries.count, 5)
        XCTAssertEqual(try Data(contentsOf: weeklyURL), weeklyData)

        let third = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: relaunched,
            calendar: calendar
        ) { [unowned self] in self.clock.addingTimeInterval(120) }
        XCTAssertFalse(third.performed)
        XCTAssertEqual(relaunched.entries.count, 5)
    }

    func testLegacyBuildEmptyPlaceholderStillRetriesMigration() throws {
        let placeholder = try JSONSerialization.data(
            withJSONObject: [
                "version": 1,
                "entries": [],
                "collections": [],
                "dailyReflections": [],
                "monthlyReflections": []
            ],
            options: [.prettyPrinted, .sortedKeys]
        )
        try placeholder.write(to: fileURL)
        let todosData = try fixtureData("legacy/todos-v1.json")
        try todosData.write(to: directory.appendingPathComponent("todos.json"))

        let store = makeStore()
        store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertTrue(store.isEmptyJournal)
        let report = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: store,
            calendar: calendar
        ) { [unowned self] in self.clock }
        XCTAssertNil(report.error)
        XCTAssertTrue(report.performed)
        XCTAssertEqual(report.importedTodos, 2)
        XCTAssertEqual(report.pendingSources, [])
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertEqual(store.migrationState?.sources.map(\.fileName), ["todos.json"])

        let again = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: store,
            calendar: calendar
        ) { [unowned self] in self.clock.addingTimeInterval(60) }
        XCTAssertFalse(again.performed)
        XCTAssertEqual(store.entries.count, 2)
    }

    func testSharedLegacyFixturesMigrateLosslessly() throws {
        let todosData = try fixtureData("legacy/todos-v1.json")
        let weeklyData = try fixtureData("legacy/weekly-plans-v1.json")
        let todosURL = directory.appendingPathComponent("todos.json")
        let weeklyURL = directory.appendingPathComponent("weekly-plans.json")
        try todosData.write(to: todosURL)
        try weeklyData.write(to: weeklyURL)

        let store = makeStore()
        let report = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: store,
            calendar: calendar
        ) { [unowned self] in self.clock }
        XCTAssertNil(report.error)
        XCTAssertTrue(report.performed)
        XCTAssertEqual(report.importedTodos, 2)
        XCTAssertEqual(report.importedOccurrences, 1)
        XCTAssertEqual(report.importedTemplates, 1)
        XCTAssertEqual(report.importedReviews, 1)
        XCTAssertEqual(report.backups.count, 2)
        XCTAssertEqual(report.pendingSources, [])
        XCTAssertTrue(report.issues.isEmpty)
        XCTAssertEqual(try Data(contentsOf: todosURL), todosData)
        XCTAssertEqual(try Data(contentsOf: weeklyURL), weeklyData)

        let categoryID = try XCTUnwrap(UUID(uuidString: "bbbbbbbb-0000-4000-8000-000000000001"))
        let occurrenceID = try XCTUnwrap(UUID(uuidString: "dddddddd-0000-4000-8000-000000000001"))
        XCTAssertEqual(store.entries.count, 5)
        XCTAssertEqual(store.collections.first { $0.name == "阅读" }?.id, categoryID)
        XCTAssertEqual(store.entries.filter { $0.legacyDetail?.source == "旧版待办" }.count, 2)
        let firstTodo = try XCTUnwrap(store.entries.first { $0.text == "旧版待办：整理书桌" })
        XCTAssertTrue(firstTodo.legacyDetail?.rawJSON?.contains("legacyExtra") == true)
        XCTAssertTrue(firstTodo.legacyDetail?.rawJSON?.contains("keep-me") == true)
        let occurrence = try XCTUnwrap(store.entry(id: occurrenceID))
        XCTAssertEqual(occurrence.location, .daily(LocalDate(year: 2026, month: 12, day: 21)))
        XCTAssertTrue(occurrence.collectionIds.contains(categoryID))
        XCTAssertTrue(occurrence.legacyDetail?.summary.contains("手动实际 5 分钟") == true)
        XCTAssertTrue(occurrence.legacyDetail?.rawJSON?.contains("effectiveSeconds") == true)
        XCTAssertTrue(occurrence.legacyDetail?.rawJSON?.contains("timerAudit") == true)
        let monthly = try XCTUnwrap(store.monthlyReflection(for: JournalMonth(year: 2026, month: 12)))
        XCTAssertTrue(monthly.review.contains("本周不错"))
        XCTAssertTrue(monthly.nextFocus.contains("继续阅读"))
        XCTAssertTrue(monthly.legacyDetail?.rawJSON?.contains("exceptions") == true)
        XCTAssertTrue(monthly.legacyDetail?.rawJSON?.contains("weekAudit") == true)
        XCTAssertTrue(store.collections.contains { $0.name == "旧版周期模板" })
        XCTAssertTrue(store.collections.contains { $0.name == "旧版周计划归档" })
    }

    func testSharedJournalFixturePreservesRelationshipsLegacyAndReflections() throws {
        let fixture = try fixtureData("journal/v1-full.json")
        try fixture.write(to: fileURL)
        let store = makeStore()
        store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.entries.count, 7)
        XCTAssertEqual(store.collections.count, 1)
        XCTAssertEqual(store.dailyReflections.count, 1)
        XCTAssertEqual(store.monthlyReflections.count, 1)

        let eventID = try XCTUnwrap(UUID(uuidString: "22222222-2222-4222-8222-222222222222"))
        let taskID = try XCTUnwrap(UUID(uuidString: "33333333-3333-4333-8333-333333333333"))
        let sourceID = try XCTUnwrap(UUID(uuidString: "55555555-5555-4555-8555-555555555555"))
        let targetID = try XCTUnwrap(UUID(uuidString: "66666666-6666-4666-8666-666666666666"))
        let legacyID = try XCTUnwrap(UUID(uuidString: "88888888-8888-4888-8888-888888888888"))
        let noteID = try XCTUnwrap(UUID(uuidString: "44444444-4444-4444-8444-444444444444"))

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let eventCreatedAt = try XCTUnwrap(fractional.date(from: "2026-12-21T01:00:00.000Z"))
        let eventUpdatedAt = try XCTUnwrap(fractional.date(from: "2026-12-21T01:00:00.000Z"))
        XCTAssertEqual(store.entry(id: eventID)?.createdAt, eventCreatedAt)
        XCTAssertEqual(store.entry(id: eventID)?.updatedAt, eventUpdatedAt)
        XCTAssertEqual(store.entry(id: taskID)?.eventId, eventID)
        XCTAssertEqual(store.entry(id: sourceID)?.state, .migrated)
        XCTAssertEqual(store.entry(id: sourceID)?.migratedToId, targetID)
        XCTAssertEqual(store.entry(id: targetID)?.migratedFromId, sourceID)
        XCTAssertEqual(store.entry(id: legacyID)?.state, .completed)
        XCTAssertTrue(store.entry(id: legacyID)?.legacyDetail?.rawJSON?.contains("\"effectiveSeconds\":1680") == true)
        XCTAssertEqual(store.dailyReflection(on: LocalDate(year: 2026, month: 12, day: 23))?.text, "今天推进顺利")
        XCTAssertEqual(
            store.monthlyReflection(for: JournalMonth(year: 2026, month: 12))?.review,
            "本月完成迁移准备"
        )

        XCTAssertTrue(store.updateEntry(id: noteID, text: "会议纪要要点（已核对）"))
        let reloaded = makeStore()
        reloaded.load()
        XCTAssertEqual(reloaded.loadState, .loaded)
        XCTAssertEqual(reloaded.entries.count, 7)
        XCTAssertEqual(reloaded.entry(id: noteID)?.text, "会议纪要要点（已核对）")
        XCTAssertEqual(reloaded.entry(id: eventID)?.createdAt, eventCreatedAt)
        XCTAssertEqual(reloaded.entry(id: eventID)?.updatedAt, eventUpdatedAt)
        XCTAssertEqual(reloaded.entry(id: taskID)?.eventId, eventID)
        XCTAssertEqual(reloaded.entry(id: sourceID)?.migratedToId, targetID)
        XCTAssertEqual(reloaded.entry(id: targetID)?.migratedFromId, sourceID)
        XCTAssertTrue(reloaded.entry(id: legacyID)?.legacyDetail?.rawJSON?.contains("\"effectiveSeconds\":1680") == true)
        XCTAssertEqual(reloaded.dailyReflections.count, 1)
        XCTAssertEqual(reloaded.monthlyReflections.count, 1)
    }

    func testSharedPendingMigrationFixtureResumesWeeklyImport() throws {
        let pendingData = try fixtureData("journal/v1-pending-migration.json")
        try pendingData.write(to: fileURL)
        let weeklyData = try fixtureData("legacy/weekly-plans-v1.json")
        try weeklyData.write(to: directory.appendingPathComponent("weekly-plans.json"))

        let store = makeStore()
        store.load()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.migrationState?.sources.map(\.fileName), ["todos.json"])
        XCTAssertEqual(store.migrationState?.pendingSources?.map(\.fileName), ["weekly-plans.json"])

        let report = JournalMigration.migrateIfNeeded(
            dataDirectory: directory,
            store: store,
            calendar: calendar
        ) { [unowned self] in self.clock }
        XCTAssertNil(report.error)
        XCTAssertTrue(report.performed)
        XCTAssertEqual(report.importedTodos, 0)
        XCTAssertEqual(report.importedOccurrences, 1)
        XCTAssertEqual(report.importedTemplates, 1)
        XCTAssertEqual(report.importedReviews, 1)
        XCTAssertEqual(report.pendingSources, [])
        XCTAssertEqual(store.entries.count, 4)
        XCTAssertEqual(
            store.migrationState?.sources.map(\.fileName),
            ["todos.json", "weekly-plans.json"]
        )
        XCTAssertNil(store.migrationState?.pendingSources)
        XCTAssertEqual(store.entries.filter { $0.legacyDetail?.source == "旧版待办" }.count, 1)
    }
}

private struct LegacyTodos: Encodable {
    var version: Int
    var items: [TodoItem]
}

private struct LegacyWeekly: Encodable {
    var version: Int
    var categories: [TaskCategory]
    var templates: [WeeklyTaskTemplate]
    var weeks: [WeeklyPlanWeek]
}
