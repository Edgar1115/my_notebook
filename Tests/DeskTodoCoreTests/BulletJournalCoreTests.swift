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
