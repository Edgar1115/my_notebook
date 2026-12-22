import XCTest
@testable import DeskTodoCore

final class WeeklyPlanStoreTests: XCTestCase {
    private var tempDirectory: URL!
    private var storeURL: URL!
    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }()

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeeklyPlanTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        storeURL = tempDirectory.appendingPathComponent("weekly-plans.json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    // MARK: - Helpers

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 10) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func makeStore(now: @escaping () -> Date) -> WeeklyPlanStore {
        let store = WeeklyPlanStore(fileURL: storeURL, calendar: utc, now: now)
        store.load()
        return store
    }

    private func dateTime(
        _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int, _ minute: Int, _ second: Int = 0
    ) -> Date {
        utc.date(from: DateComponents(
            year: year, month: month, day: day,
            hour: hour, minute: minute, second: second
        ))!
    }

    private func weekday(_ year: Int, _ month: Int, _ day: Int) -> Weekday {
        LocalDate(year: year, month: month, day: day).weekday(calendar: utc)
    }

    // MARK: - Dates

    func testLocalDateUsesMondayStartAcrossMonthAndYear() {
        // 2026-01-01 is a Thursday; the week starts on Monday 2025-12-29.
        let crossYear = LocalDate(year: 2026, month: 1, day: 1)
        XCTAssertEqual(crossYear.weekday(calendar: utc), .thursday)
        XCTAssertEqual(
            LocalDate.weekStart(for: crossYear, calendar: utc),
            LocalDate(year: 2025, month: 12, day: 29)
        )
        XCTAssertEqual(WeekFormat.compactRange(weekStart: LocalDate(year: 2025, month: 12, day: 29)),
                       "2025.12.29 – 2026.1.4")
        XCTAssertEqual(
            LocalDate(year: 2025, month: 12, day: 29).adding(days: 6, calendar: utc),
            LocalDate(year: 2026, month: 1, day: 4)
        )

        // 2026-12-31 is a Thursday; week ends 2027-01-03.
        let endOfYear = LocalDate(year: 2026, month: 12, day: 31)
        XCTAssertEqual(endOfYear.weekday(calendar: utc), .thursday)
        XCTAssertEqual(
            LocalDate.weekStart(for: endOfYear, calendar: utc),
            LocalDate(year: 2026, month: 12, day: 28)
        )
        XCTAssertEqual(WeekFormat.compactRange(weekStart: LocalDate(year: 2026, month: 12, day: 28)),
                       "2026.12.28 – 2027.1.3")
        XCTAssertEqual(WeekFormat.longRange(weekStart: LocalDate(year: 2026, month: 12, day: 21)),
                       "2026年12月21日 – 12月27日")

        // Month boundary inside a week: Mon 2026-03-30 … Sun 2026-04-05.
        let march = LocalDate(year: 2026, month: 3, day: 30)
        XCTAssertEqual(march.weekday(calendar: utc), .monday)
        XCTAssertEqual(march.adding(days: 6, calendar: utc), LocalDate(year: 2026, month: 4, day: 5))
        XCTAssertEqual(WeekFormat.compactRange(weekStart: march), "2026.3.30 – 4.5")
    }

    func testWeekdayMappingAndSummary() {
        XCTAssertEqual(weekday(2026, 1, 5), .monday)
        XCTAssertEqual(weekday(2026, 1, 6), .tuesday)
        XCTAssertEqual(weekday(2026, 1, 11), .sunday)
        XCTAssertEqual(Weekday.summary([.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday]), "每天")
        XCTAssertEqual(Weekday.summary([.friday, .monday, .wednesday]), "周一、三、五")
        XCTAssertEqual(Weekday.summary([.monday, .tuesday, .wednesday, .thursday, .friday]), "工作日")
    }

    func testTimeParsingAndFormatting() {
        XCTAssertEqual(PlanTime.parse("09:00"), 540)
        XCTAssertEqual(PlanTime.parse("9:05"), 545)
        XCTAssertEqual(PlanTime.parse("19：20"), 1160)
        XCTAssertNil(PlanTime.parse("24:00"))
        XCTAssertNil(PlanTime.parse("12:60"))
        XCTAssertNil(PlanTime.parse("abc"))
        XCTAssertEqual(PlanTime.format(minute: 540), "09:00")
        XCTAssertEqual(PlanTime.range(startMinute: 540, durationMinutes: 120), "09:00–11:00")
        XCTAssertEqual(PlanTime.range(startMinute: 23 * 60 + 30, durationMinutes: 60), "23:30–次日00:30")
        XCTAssertEqual(PlanTime.display(startMinute: nil, timeLabel: " 睡前 "), "睡前")
        XCTAssertEqual(PlanTime.display(startMinute: nil, timeLabel: "  "), "随时")
        XCTAssertEqual(PlanDuration.text(25), "25 分钟")
        XCTAssertEqual(PlanDuration.text(120), "2 小时")
        XCTAssertEqual(PlanDuration.text(90), "1 小时 30 分钟")
    }

    // MARK: - Loading & persistence

    func testMissingFileStartsWithDefaultCategories() {
        let store = makeStore { self.date(2026, 1, 7) }
        XCTAssertTrue(store.templates.isEmpty)
        XCTAssertTrue(store.weeks.isEmpty)
        XCTAssertNil(store.lastLoadIssue)
        XCTAssertEqual(store.categories.map(\.name), ["求职", "科研", "语言学习", "阅读", "练字", "健身", "其他"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path))
    }

    func testEnsureWeekGeneratesOnceAndPersistsWithStrictPermissions() throws {
        let store = makeStore { self.date(2026, 1, 7) }
        let template = try XCTUnwrap(store.addTemplate(
            title: "晨间阅读",
            categoryId: TaskCategory.readingID,
            weekdays: [.monday, .wednesday],
            startMinute: 9 * 60,
            durationMinutes: 30
        ))
        XCTAssertEqual(template.timeLabel, nil)

        let current = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5)))
        // Template was created on Wednesday, so Monday is not fabricated.
        XCTAssertEqual(current.occurrences.map(\.date), [LocalDate(year: 2026, month: 1, day: 7)])

        // Asking again never duplicates.
        let again = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 7)))
        XCTAssertEqual(again.occurrences.count, 1)

        // Next week gets both days.
        let next = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 12)))
        XCTAssertEqual(next.occurrences.map(\.date), [
            LocalDate(year: 2026, month: 1, day: 12),
            LocalDate(year: 2026, month: 1, day: 14)
        ])
        XCTAssertEqual(next.occurrences.map(\.title), ["晨间阅读", "晨间阅读"])

        // A week before the template existed stays empty instead of inventing history.
        let past = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2025, month: 12, day: 29)))
        XCTAssertTrue(past.occurrences.isEmpty)

        let raw = try Data(contentsOf: storeURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 1)
        let attrs = try FileManager.default.attributesOfItem(atPath: storeURL.path)
        let permissions = try XCTUnwrap(attrs[.posixPermissions] as? NSNumber)
        XCTAssertEqual(permissions.intValue & 0o777, 0o600)

        // Reloading keeps the generated weeks without regenerating duplicates.
        let reloaded = makeStore { self.date(2026, 1, 9) }
        XCTAssertNil(reloaded.lastLoadIssue)
        XCTAssertEqual(reloaded.templates.count, 1)
        let reloadedNext = try XCTUnwrap(reloaded.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 12)))
        XCTAssertEqual(reloadedNext.occurrences.count, 2)
        XCTAssertEqual(reloaded.weeks.count, 3)
    }

    func testPersistenceRoundTripKeepsTemplatesWeeksReviewsAndCategories() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let store = makeStore { tick }
        let category = try XCTUnwrap(store.addCategory(name: "写作", colorHex: "#B23A6B"))
        tick = date(2026, 1, 7, hour: 10)
        let template = try XCTUnwrap(store.addTemplate(
            title: "语法练习",
            categoryId: category.id,
            weekdays: [.monday, .wednesday, .friday],
            startMinute: 19 * 60,
            durationMinutes: 20,
            appliedInWeekStarting: LocalDate(year: 2026, month: 1, day: 5),
            from: LocalDate(year: 2026, month: 1, day: 7)
        ))
        let generated = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5))).occurrences
        XCTAssertEqual(generated.map(\.date), [
            LocalDate(year: 2026, month: 1, day: 7),
            LocalDate(year: 2026, month: 1, day: 9)
        ])
        let wednesday = try XCTUnwrap(generated.first(where: { $0.date == LocalDate(year: 2026, month: 1, day: 7) }))
        XCTAssertTrue(store.toggleOccurrence(id: wednesday.id))
        XCTAssertTrue(store.setActualMinutes(id: wednesday.id, minutes: 35))
        tick = date(2026, 1, 7, hour: 11)
        let oneOff = try XCTUnwrap(store.addOneOff(
            date: LocalDate(year: 2026, month: 1, day: 8),
            title: "整理笔记",
            categoryId: TaskCategory.researchID,
            startMinute: nil,
            timeLabel: "睡前",
            durationMinutes: 25
        ))
        tick = date(2026, 1, 7, hour: 12)
        XCTAssertTrue(store.setReview(
            weekStarting: LocalDate(year: 2026, month: 1, day: 5),
            review: "节奏不错",
            nextWeekGoals: "每天早起"
        ))

        let reloaded = makeStore { self.date(2026, 1, 7, hour: 13) }
        XCTAssertNil(reloaded.lastLoadIssue)
        XCTAssertEqual(reloaded.templates.map(\.id), [template.id])
        XCTAssertEqual(reloaded.templates.first?.weekdays, [.monday, .wednesday, .friday])
        XCTAssertEqual(reloaded.categories.last?.name, "写作")
        XCTAssertEqual(reloaded.categories.last?.colorHex, "#B23A6B")
        let week = try XCTUnwrap(reloaded.week(startingAt: LocalDate(year: 2026, month: 1, day: 5)))
        XCTAssertEqual(week.occurrences.count, 3)
        let wed = try XCTUnwrap(week.occurrences.first(where: { $0.id == wednesday.id }))
        XCTAssertTrue(wed.isDone)
        XCTAssertNotNil(wed.completedAt)
        XCTAssertEqual(wed.actualMinutes, 35)
        XCTAssertEqual(oneOff.timeLabel, "睡前")
        XCTAssertNil(oneOff.startMinute)
        XCTAssertEqual(reloaded.review(weekStarting: LocalDate(year: 2026, month: 1, day: 5))?.review, "节奏不错")
        XCTAssertEqual(reloaded.review(weekStarting: LocalDate(year: 2026, month: 1, day: 5))?.nextWeekGoals, "每天早起")
    }

    func testCorruptAndUnsupportedFilesAreBackedUp() throws {
        let garbage = Data("{ broken".utf8)
        try garbage.write(to: storeURL)
        var errors: [String] = []
        let store = WeeklyPlanStore(fileURL: storeURL, calendar: utc) { self.date(2026, 1, 7) }
        store.onError = { errors.append($0) }
        store.load()
        XCTAssertNotNil(store.lastLoadIssue)
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(store.categories.count, 7)
        let files = try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path)
        let backup = try XCTUnwrap(files.first(where: { $0.contains("weekly-plans.corrupt-") }))
        XCTAssertEqual(try Data(contentsOf: tempDirectory.appendingPathComponent(backup)), garbage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path))

        // Wrong version is treated the same way instead of silently overwriting.
        let newer = Data(#"{"version":99,"categories":[],"templates":[],"weeks":[]}"#.utf8)
        try newer.write(to: storeURL)
        var versionErrors: [String] = []
        let second = WeeklyPlanStore(fileURL: storeURL, calendar: utc) { self.date(2026, 1, 8) }
        second.onError = { versionErrors.append($0) }
        second.load()
        XCTAssertNotNil(second.lastLoadIssue)
        XCTAssertEqual(versionErrors.count, 1)
        XCTAssertTrue(second.templates.isEmpty)
        let filesAfter = try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path)
        XCTAssertEqual(filesAfter.filter { $0.contains(".corrupt-") }.count, 2)
        let bumped = try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path)
            .filter { $0.contains("corrupt-") }
            .compactMap { try? Data(contentsOf: tempDirectory.appendingPathComponent($0)) }
        XCTAssertTrue(bumped.contains(newer))
    }

    // MARK: - Templates & generation

    func testRecurringTemplateSupportsMultipleWeekdaysAndUntimedTasks() throws {
        let store = makeStore { self.date(2026, 1, 5, hour: 8) } // Monday
        XCTAssertNotNil(store.addTemplate(
            title: "法语听力",
            categoryId: TaskCategory.languageID,
            weekdays: [.monday, .wednesday, .friday],
            startMinute: 19 * 60,
            durationMinutes: 20
        ))
        XCTAssertNotNil(store.addTemplate(
            title: "睡前阅读",
            categoryId: TaskCategory.readingID,
            weekdays: Weekday.allCases,
            startMinute: nil,
            timeLabel: "睡前",
            durationMinutes: 25
        ))
        XCTAssertNil(store.addTemplate(
            title: "无效",
            categoryId: TaskCategory.readingID,
            weekdays: [],
            startMinute: 600,
            durationMinutes: 10
        ))
        XCTAssertNil(store.addTemplate(
            title: "无效时长",
            categoryId: TaskCategory.readingID,
            weekdays: [.monday],
            startMinute: 600,
            durationMinutes: 0
        ))
        XCTAssertNil(store.addTemplate(
            title: "无效时间",
            categoryId: TaskCategory.readingID,
            weekdays: [.monday],
            startMinute: 1500,
            durationMinutes: 10
        ))
        let template = try XCTUnwrap(store.templates.first)
        XCTAssertEqual(template.weekdays, [.monday, .wednesday, .friday])
        XCTAssertNil(template.timeLabel)

        // Monday created and selected: whole current week is materialized.
        let week = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5)))
        XCTAssertEqual(week.occurrences.filter { $0.templateId == template.id }.count, 3)
        XCTAssertEqual(week.occurrences.filter { $0.templateId != template.id }.count, 7)

        // Planned-time order: 19:00 tasks first, untimed last.
        let monday = store.occurrences(on: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(monday.map(\.title), ["法语听力", "睡前阅读"])
        XCTAssertEqual(monday.map(\.startMinute), [19 * 60, nil])
        let wednesday = store.occurrences(on: LocalDate(year: 2026, month: 1, day: 7))
        XCTAssertEqual(wednesday.map(\.title), ["法语听力", "睡前阅读"])
        XCTAssertEqual(wednesday.map(\.startMinute), [19 * 60, nil])
        XCTAssertEqual(wednesday.first?.timeLabel, nil)
        XCTAssertEqual(wednesday.last?.timeLabel, "睡前")
    }

    func testAddTemplateInjectsDisplayedWeekFromSelectedDateAndFutureWeeks() throws {
        var tick = date(2026, 1, 7, hour: 9) // Wednesday
        let store = makeStore { tick }
        // Future week already materialized before the template exists.
        let future = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 12)))
        XCTAssertTrue(future.occurrences.isEmpty)

        let template = try XCTUnwrap(store.addTemplate(
            title: "英语听力",
            categoryId: TaskCategory.languageID,
            weekdays: Weekday.allCases,
            startMinute: 11 * 60 + 15,
            durationMinutes: 30,
            appliedInWeekStarting: LocalDate(year: 2026, month: 1, day: 5),
            from: LocalDate(year: 2026, month: 1, day: 9) // selected Friday
        ))
        XCTAssertNotNil(template)

        // Current week: only Friday, Saturday, Sunday (not before selected date or creation day).
        let current = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 5))
            .filter { $0.templateId == template.id }
        XCTAssertEqual(current.map(\.date), [
            LocalDate(year: 2026, month: 1, day: 9),
            LocalDate(year: 2026, month: 1, day: 10),
            LocalDate(year: 2026, month: 1, day: 11)
        ])
        // Pre-existing future week receives the template on all seven days.
        let futureAfter = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 12))
            .filter { $0.templateId == template.id }
        XCTAssertEqual(futureAfter.count, 7)
        // A future week generated later also gets all seven days.
        tick = date(2026, 1, 8, hour: 9)
        let later = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 19)))
        XCTAssertEqual(later.occurrences.filter { $0.templateId == template.id }.count, 7)
    }

    func testUpdatingTemplateOnlyAffectsFutureWeeksAndPreservesCompletions() throws {
        var tick = date(2026, 1, 7, hour: 9) // Wednesday, current week Mon 2026-01-05
        let store = makeStore { tick }
        let template = try XCTUnwrap(store.addTemplate(
            title: "晨读",
            categoryId: TaskCategory.readingID,
            weekdays: [.monday, .wednesday],
            startMinute: 9 * 60,
            durationMinutes: 30
        ))
        _ = store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5))
        _ = store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 12))

        let currentBefore = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 5))
        let currentOccurrence = try XCTUnwrap(currentBefore.first(where: { $0.date == LocalDate(year: 2026, month: 1, day: 7) }))
        XCTAssertTrue(store.toggleOccurrence(id: currentOccurrence.id))

        // Materialized future week: keep the Wednesday done, leave Monday pending.
        let nextMonday = LocalDate(year: 2026, month: 1, day: 12)
        let nextWednesday = LocalDate(year: 2026, month: 1, day: 14)
        let futureBefore = store.occurrences(inWeekStarting: nextMonday)
        let wedDone = try XCTUnwrap(futureBefore.first(where: { $0.date == nextWednesday }))
        let monPending = try XCTUnwrap(futureBefore.first(where: { $0.date == nextMonday }))
        XCTAssertTrue(store.toggleOccurrence(id: wedDone.id))

        tick = date(2026, 1, 8, hour: 9)
        XCTAssertTrue(store.updateTemplate(
            id: template.id,
            title: "深度阅读",
            categoryId: TaskCategory.researchID,
            weekdays: [.monday, .friday],
            startMinute: 10 * 60,
            durationMinutes: 45
        ))
        // Unchanged input returns false.
        XCTAssertFalse(store.updateTemplate(
            id: template.id,
            title: "深度阅读",
            categoryId: TaskCategory.researchID,
            weekdays: [.monday, .friday],
            startMinute: 10 * 60,
            durationMinutes: 45
        ))

        // Current week snapshot is untouched.
        let currentAfter = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(currentAfter.first(where: { $0.id == currentOccurrence.id })?.title, "晨读")
        XCTAssertEqual(currentAfter.first(where: { $0.id == currentOccurrence.id })?.durationMinutes, 30)

        // Future week: Monday (pending, still matching) updated to new fields.
        let futureAfter = store.occurrences(inWeekStarting: nextMonday)
        let monAfter = try XCTUnwrap(futureAfter.first(where: { $0.id == monPending.id }))
        XCTAssertEqual(monAfter.title, "深度阅读")
        XCTAssertEqual(monAfter.categoryId, TaskCategory.researchID)
        XCTAssertEqual(monAfter.startMinute, 600)
        XCTAssertEqual(monAfter.durationMinutes, 45)
        // Wednesday was completed before the edit: kept as an archived record even
        // though Wednesday is no longer part of the template.
        let wedAfter = try XCTUnwrap(futureAfter.first(where: { $0.id == wedDone.id }))
        XCTAssertTrue(wedAfter.isDone)
        XCTAssertEqual(wedAfter.title, "晨读")
        XCTAssertEqual(wedAfter.durationMinutes, 30)
        // Friday is new in that week.
        let fridayAfter = futureAfter.first(where: { $0.date == LocalDate(year: 2026, month: 1, day: 16) })
        XCTAssertEqual(fridayAfter?.title, "深度阅读")
        XCTAssertEqual(futureAfter.filter { $0.templateId == template.id }.count, 3)

        // Weeks generated afterwards use the new template.
        tick = date(2026, 1, 19, hour: 9)
        let later = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 19)))
        XCTAssertEqual(later.occurrences.filter { $0.templateId == template.id }.map(\.date), [
            LocalDate(year: 2026, month: 1, day: 19),
            LocalDate(year: 2026, month: 1, day: 23)
        ])
    }

    func testArchivedWeekIsNeverChangedByLaterTemplateEdits() throws {
        var tick = date(2026, 1, 5, hour: 9) // Monday
        let store = makeStore { tick }
        let template = try XCTUnwrap(store.addTemplate(
            title: "旧任务",
            categoryId: TaskCategory.jobSearchID,
            weekdays: [.monday, .wednesday],
            startMinute: 9 * 60,
            durationMinutes: 60
        ))
        let oldWeek = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5)))
        let done = try XCTUnwrap(oldWeek.occurrences.first)
        XCTAssertTrue(store.toggleOccurrence(id: done.id))
        let snapshot = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 5))

        // Move to the following week; the old week is now archived.
        tick = date(2026, 1, 12, hour: 9)
        _ = store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 12))
        XCTAssertTrue(store.updateTemplate(
            id: template.id,
            title: "新任务",
            categoryId: TaskCategory.researchID,
            weekdays: [.friday],
            startMinute: 15 * 60,
            durationMinutes: 20
        ))
        XCTAssertTrue(store.deleteTemplate(id: template.id))

        let archived = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(archived, snapshot)
        XCTAssertEqual(archived.count, 2)
        XCTAssertEqual(archived.first(where: { $0.id == done.id })?.isDone, true)
    }

    func testDeleteTemplateKeepsCurrentWeekAndPreservesCompletedFutureRecords() throws {
        var tick = date(2026, 1, 5, hour: 9) // Monday
        let store = makeStore { tick }
        let template = try XCTUnwrap(store.addTemplate(
            title: "项目学习",
            categoryId: TaskCategory.jobSearchID,
            weekdays: [.monday, .tuesday],
            startMinute: 9 * 60,
            durationMinutes: 120
        ))
        _ = store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5))
        tick = date(2026, 1, 6, hour: 9)
        _ = store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 12))
        let next = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 12))
        let done = try XCTUnwrap(next.first)
        XCTAssertTrue(store.toggleOccurrence(id: done.id))

        XCTAssertTrue(store.deleteTemplate(id: template.id))
        XCTAssertTrue(store.templates.isEmpty)
        // Current week keeps both occurrences.
        XCTAssertEqual(store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 5)).count, 2)
        // Future week keeps only the completed record, detached from the template.
        let future = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 12))
        XCTAssertEqual(future.count, 1)
        XCTAssertEqual(future.first?.id, done.id)
        XCTAssertNil(future.first?.templateId)
        XCTAssertTrue(future.first?.isDone == true)
        // A brand new week gets nothing.
        let later = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 19)))
        XCTAssertTrue(later.occurrences.isEmpty)
    }

    // MARK: - Editing scopes

    func testEditOccurrenceOnlyDetachesWithoutChangingTemplateOrOtherDays() throws {
        var tick = date(2026, 1, 5, hour: 9) // Monday
        let store = makeStore { tick }
        let template = try XCTUnwrap(store.addTemplate(
            title: "英语听力",
            categoryId: TaskCategory.languageID,
            weekdays: [.monday, .wednesday],
            startMinute: 11 * 60 + 15,
            durationMinutes: 30
        ))
        let week = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5)))
        let monday = try XCTUnwrap(week.occurrences.first(where: { $0.date == LocalDate(year: 2026, month: 1, day: 5) }))
        let wednesday = try XCTUnwrap(week.occurrences.first(where: { $0.date == LocalDate(year: 2026, month: 1, day: 7) }))

        tick = date(2026, 1, 5, hour: 10)
        XCTAssertTrue(store.updateOccurrence(
            id: monday.id,
            title: "英语听力（加练）",
            categoryId: TaskCategory.languageID,
            startMinute: 14 * 60,
            durationMinutes: 50,
            actualMinutes: 40,
            scope: .occurrenceOnly
        ))
        let afterMonday = try XCTUnwrap(store.occurrence(id: monday.id))
        XCTAssertEqual(afterMonday.title, "英语听力（加练）")
        // Single-occurrence edits keep the original template id/date link and
        // are tracked by an exception instead of detaching the occurrence.
        XCTAssertEqual(afterMonday.templateId, template.id)
        XCTAssertTrue(store.week(startingAt: LocalDate(year: 2026, month: 1, day: 5))?.exceptions.contains {
            $0.templateId == template.id
                && $0.date == LocalDate(year: 2026, month: 1, day: 5)
                && $0.kind == .modified
        } == true)
        XCTAssertEqual(afterMonday.actualMinutes, 40)
        let afterWednesday = try XCTUnwrap(store.occurrence(id: wednesday.id))
        XCTAssertEqual(afterWednesday.title, "英语听力")
        XCTAssertEqual(afterWednesday.templateId, template.id)
        let templateAfter = try XCTUnwrap(store.templates.first)
        XCTAssertEqual(templateAfter.title, "英语听力")
        XCTAssertEqual(templateAfter.startMinute, 11 * 60 + 15)
        XCTAssertEqual(templateAfter.durationMinutes, 30)
        // Monday moved after Wednesday by planned time.
        let ordered = store.occurrences(on: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(ordered.map(\.title), ["英语听力（加练）"])

        // Later template edit must not touch the detached occurrence.
        tick = date(2026, 1, 6, hour: 9)
        XCTAssertTrue(store.updateTemplate(
            id: template.id,
            title: "英语精读",
            categoryId: TaskCategory.languageID,
            weekdays: [.monday, .wednesday],
            startMinute: 8 * 60,
            durationMinutes: 45
        ))
        // Current week stays unchanged either way; check a freshly generated future week.
        let next = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 12)))
        XCTAssertEqual(next.occurrences.map(\.title), ["英语精读", "英语精读"])
        XCTAssertEqual(next.occurrences.map(\.startMinute), [480, 480])
    }

    func testEditWithTemplateScopeUpdatesLaterOccurrencesButNotArchivedOrDone() throws {
        var tick = date(2026, 1, 7, hour: 9) // Wednesday, current week Mon 2026-01-05
        let store = makeStore { tick }
        let template = try XCTUnwrap(store.addTemplate(
            title: "项目复盘",
            categoryId: TaskCategory.jobSearchID,
            weekdays: [.wednesday, .friday],
            startMinute: 13 * 60 + 30,
            durationMinutes: 120
        ))
        // Current week gets Wednesday (creation day) and the later Friday.
        let current = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5)))
        XCTAssertEqual(current.occurrences.map(\.date), [
            LocalDate(year: 2026, month: 1, day: 7),
            LocalDate(year: 2026, month: 1, day: 9)
        ])
        let wednesday = try XCTUnwrap(current.occurrences.first(where: { $0.date == LocalDate(year: 2026, month: 1, day: 7) }))
        let currentFriday = try XCTUnwrap(current.occurrences.first(where: { $0.date == LocalDate(year: 2026, month: 1, day: 9) }))
        // Pre-materialize next week with two occurrences.
        let nextStart = LocalDate(year: 2026, month: 1, day: 12)
        let next = try XCTUnwrap(store.ensureWeek(startingAt: nextStart))
        let nextWednesday = try XCTUnwrap(next.occurrences.first(where: { $0.date == LocalDate(year: 2026, month: 1, day: 14) }))
        let nextFriday = try XCTUnwrap(next.occurrences.first(where: { $0.date == LocalDate(year: 2026, month: 1, day: 16) }))
        XCTAssertTrue(store.toggleOccurrence(id: nextFriday.id))

        tick = date(2026, 1, 7, hour: 10)
        XCTAssertTrue(store.updateOccurrence(
            id: wednesday.id,
            title: "项目复盘（晚间）",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 18 * 60,
            durationMinutes: 90,
            scope: .template
        ))
        // Edited occurrence and future pending occurrence follow the new definition.
        let edited = try XCTUnwrap(store.occurrence(id: wednesday.id))
        XCTAssertEqual(edited.title, "项目复盘（晚间）")
        XCTAssertEqual(edited.startMinute, 18 * 60)
        XCTAssertEqual(edited.durationMinutes, 90)
        XCTAssertEqual(edited.templateId, template.id)
        // The later Friday in the same (current) week also follows the template.
        let updatedCurrentFriday = try XCTUnwrap(store.occurrence(id: currentFriday.id))
        XCTAssertEqual(updatedCurrentFriday.title, "项目复盘（晚间）")
        XCTAssertEqual(updatedCurrentFriday.startMinute, 18 * 60)
        XCTAssertEqual(updatedCurrentFriday.durationMinutes, 90)
        let updatedFuture = try XCTUnwrap(store.occurrence(id: nextWednesday.id))
        XCTAssertEqual(updatedFuture.title, "项目复盘（晚间）")
        XCTAssertEqual(updatedFuture.startMinute, 18 * 60)
        XCTAssertEqual(updatedFuture.durationMinutes, 90)
        // Completed future occurrence is preserved as a record.
        let doneFuture = try XCTUnwrap(store.occurrence(id: nextFriday.id))
        XCTAssertEqual(doneFuture.title, "项目复盘")
        XCTAssertEqual(doneFuture.startMinute, 13 * 60 + 30)
        XCTAssertTrue(doneFuture.isDone)
        let templateAfter = try XCTUnwrap(store.templates.first)
        XCTAssertEqual(templateAfter.title, "项目复盘（晚间）")
        XCTAssertEqual(templateAfter.weekdays, [.wednesday, .friday])

        // Archived week (before current) stays as it was: simulate by moving the clock
        // to the following week and editing Monday's occurrence in the now-archived week.
        tick = date(2026, 1, 19, hour: 9)
        _ = store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 19))
        let archivedBefore = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertTrue(store.updateOccurrence(
            id: wednesday.id,
            title: "不该改动",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 7 * 60,
            durationMinutes: 10,
            scope: .template
        ))
        // The edited occurrence itself changes, but the archived week's other
        // occurrences and future weeks that are now archived remain untouched.
        let archivedAfter = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(archivedAfter.count, archivedBefore.count)
        XCTAssertEqual(archivedAfter.first(where: { $0.id == wednesday.id })?.title, "不该改动")
        // Next week (now archived) is not rewritten.
        let previousNext = store.occurrences(inWeekStarting: nextStart)
        XCTAssertEqual(previousNext.first(where: { $0.id == nextWednesday.id })?.title, "项目复盘（晚间）")
    }

    func testDeleteAndToggleOccurrencesAndActualMinutesStayIndependent() throws {
        let store = makeStore { self.date(2026, 1, 5, hour: 8) }
        _ = store.addTemplate(
            title: "深度工作",
            categoryId: TaskCategory.jobSearchID,
            weekdays: [.monday],
            startMinute: 9 * 60,
            durationMinutes: 120
        )
        let week = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5)))
        let recurrence = try XCTUnwrap(week.occurrences.first)
        let oneOff = try XCTUnwrap(store.addOneOff(
            date: LocalDate(year: 2026, month: 1, day: 5),
            title: "临时任务",
            categoryId: TaskCategory.otherID,
            startMinute: nil,
            timeLabel: nil,
            durationMinutes: 25
        ))
        XCTAssertEqual(store.occurrences(on: LocalDate(year: 2026, month: 1, day: 5)).map(\.title), ["深度工作", "临时任务"])

        // Toggling done never invents actual minutes.
        XCTAssertTrue(store.toggleOccurrence(id: recurrence.id))
        var afterToggle = try XCTUnwrap(store.occurrence(id: recurrence.id))
        XCTAssertTrue(afterToggle.isDone)
        XCTAssertNotNil(afterToggle.completedAt)
        XCTAssertNil(afterToggle.actualMinutes)
        var stats = store.dayStats(on: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(stats.plannedMinutes, 145)
        XCTAssertEqual(stats.completedPlannedMinutes, 120)
        XCTAssertEqual(stats.actualMinutes, 0)
        XCTAssertEqual(stats.actualRecordedCount, 0)

        // Recording actual time is explicit and independent of the check mark.
        XCTAssertTrue(store.setActualMinutes(id: recurrence.id, minutes: 95))
        stats = store.dayStats(on: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(stats.actualMinutes, 95)
        XCTAssertEqual(stats.actualRecordedCount, 1)
        XCTAssertFalse(store.setActualMinutes(id: recurrence.id, minutes: 95))
        XCTAssertFalse(store.setActualMinutes(id: recurrence.id, minutes: -1))

        // Un-completing keeps the recorded actual minutes.
        XCTAssertTrue(store.toggleOccurrence(id: recurrence.id))
        afterToggle = try XCTUnwrap(store.occurrence(id: recurrence.id))
        XCTAssertFalse(afterToggle.isDone)
        XCTAssertNil(afterToggle.completedAt)
        XCTAssertEqual(afterToggle.actualMinutes, 95)
        // Clearing actual minutes.
        XCTAssertTrue(store.setActualMinutes(id: recurrence.id, minutes: nil))
        XCTAssertNil(store.occurrence(id: recurrence.id)?.actualMinutes)

        // Deleting a single occurrence leaves the template intact for future weeks.
        XCTAssertTrue(store.deleteOccurrence(id: oneOff.id))
        XCTAssertFalse(store.deleteOccurrence(id: oneOff.id))
        XCTAssertEqual(store.occurrences(on: LocalDate(year: 2026, month: 1, day: 5)).map(\.id), [recurrence.id])
        XCTAssertEqual(store.templates.count, 1)
        let next = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 12)))
        XCTAssertEqual(next.occurrences.count, 1)
    }

    // MARK: - Statistics & review

    func testDailyWeeklyAndCategoryStatistics() throws {
        let store = makeStore { self.date(2026, 1, 5, hour: 8) } // Monday
        let reading = try XCTUnwrap(store.addTemplate(
            title: "阅读",
            categoryId: TaskCategory.readingID,
            weekdays: [.monday, .tuesday],
            startMinute: 9 * 60,
            durationMinutes: 50
        ))
        _ = store.addTemplate(
            title: "跑步",
            categoryId: TaskCategory.fitnessID,
            weekdays: [.monday],
            startMinute: 18 * 60,
            durationMinutes: 45
        )
        let week = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5)))
        let mondayReading = try XCTUnwrap(week.occurrences.first(where: { $0.title == "阅读" && $0.date == LocalDate(year: 2026, month: 1, day: 5) }))
        let mondayRun = try XCTUnwrap(week.occurrences.first(where: { $0.title == "跑步" }))
        let tuesdayReading = try XCTUnwrap(week.occurrences.first(where: { $0.title == "阅读" && $0.date == LocalDate(year: 2026, month: 1, day: 6) }))
        let oneOff = try XCTUnwrap(store.addOneOff(
            date: LocalDate(year: 2026, month: 1, day: 6),
            title: "临时复习",
            categoryId: TaskCategory.researchID,
            startMinute: 20 * 60,
            durationMinutes: 40
        ))

        XCTAssertTrue(store.toggleOccurrence(id: mondayReading.id))
        XCTAssertTrue(store.setActualMinutes(id: mondayReading.id, minutes: 35))
        XCTAssertTrue(store.toggleOccurrence(id: tuesdayReading.id))
        XCTAssertTrue(store.setActualMinutes(id: tuesdayReading.id, minutes: 60))
        _ = reading

        let monday = store.dayStats(on: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(monday.totalCount, 2)
        XCTAssertEqual(monday.completedCount, 1)
        XCTAssertEqual(monday.completionRate, 0.5, accuracy: 0.0001)
        XCTAssertEqual(monday.plannedMinutes, 95)
        XCTAssertEqual(monday.completedPlannedMinutes, 50)
        XCTAssertEqual(monday.actualMinutes, 35)
        XCTAssertEqual(monday.actualRecordedCount, 1)

        let tuesday = store.dayStats(on: LocalDate(year: 2026, month: 1, day: 6))
        XCTAssertEqual(tuesday.totalCount, 2)
        XCTAssertEqual(tuesday.completionRate, 0.5, accuracy: 0.0001)
        XCTAssertEqual(tuesday.plannedMinutes, 90)
        XCTAssertEqual(tuesday.completedPlannedMinutes, 50)
        XCTAssertEqual(tuesday.actualMinutes, 60)

        let emptyDay = store.dayStats(on: LocalDate(year: 2026, month: 1, day: 7))
        XCTAssertEqual(emptyDay.totalCount, 0)
        XCTAssertEqual(emptyDay.completionRate, 0)

        let stats = store.weekStats(weekStarting: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(stats.days.count, 7)
        XCTAssertEqual(stats.days.first?.date, LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(stats.days.last?.date, LocalDate(year: 2026, month: 1, day: 11))
        XCTAssertEqual(stats.totalCount, 4)
        XCTAssertEqual(stats.completedCount, 2)
        XCTAssertEqual(stats.completionRate, 0.5, accuracy: 0.0001)
        XCTAssertEqual(stats.plannedMinutes, 185)
        XCTAssertEqual(stats.completedPlannedMinutes, 100)
        XCTAssertEqual(stats.actualMinutes, 95)
        XCTAssertEqual(stats.actualRecordedCount, 2)
        XCTAssertEqual(stats.dayStats(on: LocalDate(year: 2026, month: 1, day: 6)).plannedMinutes, 90)

        let byCategory = Dictionary(uniqueKeysWithValues: stats.categoryDurations.map { ($0.categoryId, $0) })
        XCTAssertEqual(byCategory[TaskCategory.readingID]?.plannedMinutes, 100)
        XCTAssertEqual(byCategory[TaskCategory.readingID]?.completedPlannedMinutes, 100)
        XCTAssertEqual(byCategory[TaskCategory.readingID]?.actualMinutes, 95)
        XCTAssertEqual(byCategory[TaskCategory.fitnessID]?.plannedMinutes, 45)
        XCTAssertEqual(byCategory[TaskCategory.fitnessID]?.completedPlannedMinutes, 0)
        XCTAssertEqual(byCategory[TaskCategory.fitnessID]?.actualRecordedCount, 0)
        XCTAssertEqual(byCategory[TaskCategory.researchID]?.plannedMinutes, 40)
        XCTAssertEqual(byCategory[TaskCategory.researchID]?.completedPlannedMinutes, 0)
        XCTAssertEqual(byCategory[TaskCategory.otherID]?.plannedMinutes, 0)
        XCTAssertFalse(byCategory[TaskCategory.otherID]?.hasAnyValue ?? true)
        _ = (mondayRun, oneOff)
        // Completed planned time is never mixed into actual time.
        XCTAssertNotEqual(stats.actualMinutes, stats.completedPlannedMinutes)
    }

    func testReviewSavingAndClearing() {
        let store = makeStore { self.date(2026, 1, 7) }
        let weekStart = LocalDate(year: 2026, month: 1, day: 5)
        XCTAssertNil(store.review(weekStarting: weekStart))
        XCTAssertTrue(store.setReview(weekStarting: weekStart, review: "  完成得不错  ", nextWeekGoals: "多运动"))
        XCTAssertEqual(store.review(weekStarting: weekStart)?.review, "完成得不错")
        XCTAssertEqual(store.review(weekStarting: weekStart)?.nextWeekGoals, "多运动")
        // Same content is a no-op.
        XCTAssertFalse(store.setReview(weekStarting: weekStart, review: "完成得不错", nextWeekGoals: "多运动"))
        // Clearing both fields removes the review.
        XCTAssertTrue(store.setReview(weekStarting: weekStart, review: "  \n ", nextWeekGoals: ""))
        XCTAssertNil(store.review(weekStarting: weekStart))
        XCTAssertTrue(store.week(startingAt: weekStart) != nil)
    }

    // MARK: - Categories

    func testCategoryAddEditAndDeleteRules() {
        let store = makeStore { self.date(2026, 1, 5) }
        XCTAssertNil(store.addCategory(name: "  ", colorHex: "#123456"))
        XCTAssertNil(store.addCategory(name: "写作", colorHex: "not-a-color"))
        XCTAssertNil(store.addCategory(name: "求职", colorHex: "#123456"))
        let added = store.addCategory(name: "  写  作 ", colorHex: "b23a6b")
        XCTAssertEqual(added?.name, "写 作")
        XCTAssertEqual(added?.colorHex, "#B23A6B")
        XCTAssertEqual(store.categories.last?.id, added?.id)

        XCTAssertTrue(store.updateCategory(id: TaskCategory.readingID, name: "读书", colorHex: "#112233"))
        XCTAssertEqual(store.category(id: TaskCategory.readingID)?.name, "读书")
        XCTAssertEqual(store.category(id: TaskCategory.readingID)?.colorHex, "#112233")
        XCTAssertFalse(store.updateCategory(id: TaskCategory.readingID, name: "读书", colorHex: "#112233"))
        XCTAssertFalse(store.updateCategory(id: TaskCategory.readingID, name: "健身", colorHex: "#112233"))
        XCTAssertFalse(store.updateCategory(id: TaskCategory.readingID, name: "读书", colorHex: "#XYZXYZ"))

        // Unused custom category can be removed; used ones cannot.
        let unused = store.addCategory(name: "临时", colorHex: "#445566")!
        XCTAssertTrue(store.deleteCategory(id: unused.id))
        XCTAssertFalse(store.deleteCategory(id: unused.id))
        XCTAssertNotNil(store.addTemplate(
            title: "读书计划",
            categoryId: TaskCategory.readingID,
            weekdays: [.monday],
            startMinute: 600,
            durationMinutes: 30
        ))
        XCTAssertTrue(store.isCategoryInUse(id: TaskCategory.readingID))
        XCTAssertFalse(store.deleteCategory(id: TaskCategory.readingID))
    }

    // MARK: - Import

    func testImportParsingValidation() throws {
        let json = """
        {
          "version": 1,
          "categories": [
            {"name": "学习", "color": "#0f8b8d"},
            {"name": "健康", "color": "#2f8f5b"}
          ],
          "templates": [
            {"title": "晨读", "category": "学习", "start": "08:00", "durationMinutes": 30, "weekdays": ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]},
            {"title": "睡前整理", "category": "其他", "timeLabel": "睡前", "durationMinutes": 10, "weekdays": [1, 2, 3, 4, 5, 6, 7]},
            {"title": "跑步", "category": "健康", "start": "18:30", "durationMinutes": 45, "weekdays": ["一", "三", "五"], "color": "#aa5500"}
          ]
        }
        """
        let plan = try WeeklyPlanImport.parse(data: Data(json.utf8))
        XCTAssertEqual(plan.categories.map(\.name), ["学习", "健康"])
        XCTAssertEqual(plan.categories.first?.colorHex, "#0F8B8D")
        XCTAssertEqual(plan.templates.count, 3)
        XCTAssertEqual(plan.templates[0].weekdays, Weekday.allCases)
        XCTAssertEqual(plan.templates[0].startMinute, 480)
        XCTAssertNil(plan.templates[1].startMinute)
        XCTAssertEqual(plan.templates[1].timeLabel, "睡前")
        XCTAssertEqual(plan.templates[2].weekdays, [.monday, .wednesday, .friday])
        XCTAssertEqual(plan.templates[2].colorHex, "#AA5500")

        XCTAssertThrowsError(try WeeklyPlanImport.parse(data: Data("not json".utf8)))
        let badWeekday = #"{"templates":[{"title":"x","category":"其他","durationMinutes":10,"weekdays":["funday"]}]}"#
        XCTAssertThrowsError(try WeeklyPlanImport.parse(data: Data(badWeekday.utf8)))
        let zeroDuration = #"{"templates":[{"title":"x","category":"其他","durationMinutes":0,"weekdays":[1]}]}"#
        XCTAssertThrowsError(try WeeklyPlanImport.parse(data: Data(zeroDuration.utf8)))
        let badVersion = #"{"version":2,"templates":[]}"#
        XCTAssertThrowsError(try WeeklyPlanImport.parse(data: Data(badVersion.utf8)))
        let badColor = #"{"categories":[{"name":"x","color":"red"}],"templates":[]}"#
        XCTAssertThrowsError(try WeeklyPlanImport.parse(data: Data(badColor.utf8)))

        // `category` is optional and defaults to 其他, matching the README.
        let omittedCategory = #"{"version":1,"templates":[{"title":"整理","durationMinutes":10,"weekdays":[1]}]}"#
        let parsedOmitted = try WeeklyPlanImport.parse(data: Data(omittedCategory.utf8))
        XCTAssertEqual(parsedOmitted.templates.first?.categoryName, "其他")
        let blankCategory = #"{"templates":[{"title":"整理","category":"   ","durationMinutes":10,"weekdays":[1]}]}"#
        let parsedBlank = try WeeklyPlanImport.parse(data: Data(blankCategory.utf8))
        XCTAssertEqual(parsedBlank.templates.first?.categoryName, "其他")
        let badCategoryType = #"{"templates":[{"title":"整理","category":123,"durationMinutes":10,"weekdays":[1]}]}"#
        XCTAssertThrowsError(try WeeklyPlanImport.parse(data: Data(badCategoryType.utf8)))
    }

    func testImportPlanIsIdempotentPreservesCompletedAndDoesNotTouchArchivedWeeks() throws {
        var tick = date(2026, 1, 12, hour: 8) // Monday, week of 2026-01-12
        let store = makeStore { tick }
        // An archived week with content that must stay untouched.
        tick = date(2026, 1, 5, hour: 8)
        let oldTemplate = try XCTUnwrap(store.addTemplate(
            title: "晨读",
            categoryId: TaskCategory.readingID,
            weekdays: [.monday],
            startMinute: 8 * 60,
            durationMinutes: 20
        ))
        _ = oldTemplate
        let archivedWeek = try XCTUnwrap(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5)))
        let archivedSnapshot = archivedWeek.occurrences

        tick = date(2026, 1, 12, hour: 8)
        let plan = WeeklyPlanImport(
            categories: [.init(name: "学习", colorHex: "#123456")],
            templates: [
                .init(title: "晨读", categoryName: "学习", weekdays: Weekday.allCases, startMinute: 8 * 60, durationMinutes: 30),
                .init(title: "睡前整理", categoryName: "其他", weekdays: Weekday.allCases, startMinute: nil, timeLabel: "睡前", durationMinutes: 10)
            ]
        )
        let first = try store.importPlan(plan)
        XCTAssertEqual(first.categoriesAdded, 1)
        XCTAssertEqual(first.templatesAdded, 1) // 晨读 existed and was updated
        XCTAssertEqual(first.templatesUpdated, 1)
        XCTAssertEqual(first.weekStart, LocalDate(year: 2026, month: 1, day: 12))
        XCTAssertEqual(first.currentWeekOccurrences, 14)

        let current = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 12))
        XCTAssertEqual(current.count, 14)
        XCTAssertEqual(current.filter { $0.title == "晨读" }.count, 7)
        XCTAssertEqual(current.first(where: { $0.title == "晨读" })?.categoryId,
                       store.categories.first(where: { $0.name == "学习" })?.id)

        // Complete one task, then import the same plan again: no duplicates and
        // the completed occurrence is preserved.
        let doneCandidate = try XCTUnwrap(current.first(where: { $0.title == "晨读" && $0.date == LocalDate(year: 2026, month: 1, day: 14) }))
        XCTAssertTrue(store.toggleOccurrence(id: doneCandidate.id))
        let second = try store.importPlan(plan)
        XCTAssertEqual(second.categoriesAdded, 0)
        XCTAssertEqual(second.categoriesUpdated, 0)
        XCTAssertEqual(second.templatesAdded, 0)
        XCTAssertEqual(second.templatesUpdated, 0)
        XCTAssertEqual(second.currentWeekOccurrences, 14)
        let doneAfter = try XCTUnwrap(store.occurrence(id: doneCandidate.id))
        XCTAssertTrue(doneAfter.isDone)
        XCTAssertNotNil(doneAfter.completedAt)
        XCTAssertEqual(store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 12)).count, 14)

        // Updating the import (weekdays + duration) updates pending linked tasks
        // and adds missing days, without touching the completed record.
        let revised = WeeklyPlanImport(
            categories: [.init(name: "学习", colorHex: "#654321")],
            templates: [
                .init(title: "晨读", categoryName: "学习", weekdays: [.monday, .wednesday, .friday], startMinute: 8 * 60, durationMinutes: 45),
                .init(title: "睡前整理", categoryName: "其他", weekdays: Weekday.allCases, startMinute: nil, timeLabel: "睡前", durationMinutes: 10)
            ]
        )
        let third = try store.importPlan(revised)
        XCTAssertEqual(third.categoriesUpdated, 1)
        XCTAssertEqual(third.templatesUpdated, 1)
        XCTAssertEqual(store.categories.first(where: { $0.name == "学习" })?.colorHex, "#654321")
        let weekAfter = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 12))
        let readingAfter = weekAfter.filter { $0.title == "晨读" }
        // Monday + Wednesday (completed) + Friday.
        XCTAssertEqual(readingAfter.map(\.date), [
            LocalDate(year: 2026, month: 1, day: 12),
            LocalDate(year: 2026, month: 1, day: 14),
            LocalDate(year: 2026, month: 1, day: 16)
        ])
        XCTAssertEqual(readingAfter.first(where: { $0.date == LocalDate(year: 2026, month: 1, day: 12) })?.durationMinutes, 45)
        let doneAfterRevise = try XCTUnwrap(store.occurrence(id: doneCandidate.id))
        XCTAssertTrue(doneAfterRevise.isDone)
        XCTAssertEqual(doneAfterRevise.durationMinutes, 30) // completed record untouched
        XCTAssertEqual(weekAfter.filter { $0.title == "睡前整理" }.count, 7)

        // Archived week is identical to its snapshot.
        XCTAssertEqual(store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 5)), archivedSnapshot)
    }

    // MARK: - Regression tests

    func testSingleEditThenTemplateUpdateDoesNotDuplicateAndSurvivesReload() throws {
        var tick = date(2026, 1, 7, hour: 9) // Wednesday, current week Mon 2026-01-05
        let store = makeStore { tick }
        let template = try XCTUnwrap(store.addTemplate(
            title: "复盘",
            categoryId: TaskCategory.jobSearchID,
            weekdays: [.monday, .wednesday],
            startMinute: 13 * 60,
            durationMinutes: 60,
            appliedInWeekStarting: LocalDate(year: 2026, month: 1, day: 5),
            from: LocalDate(year: 2026, month: 1, day: 7)
        ))
        let nextStart = LocalDate(year: 2026, month: 1, day: 12)
        _ = store.ensureWeek(startingAt: nextStart)
        let nextMonday = try XCTUnwrap(
            store.occurrences(inWeekStarting: nextStart).first { $0.date == LocalDate(year: 2026, month: 1, day: 12) }
        )

        tick = date(2026, 1, 7, hour: 10)
        XCTAssertTrue(store.updateOccurrence(
            id: nextMonday.id,
            title: "仅本次复盘",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 14 * 60,
            durationMinutes: 30,
            scope: .occurrenceOnly
        ))
        let edited = try XCTUnwrap(store.occurrence(id: nextMonday.id))
        XCTAssertEqual(edited.templateId, template.id)
        XCTAssertEqual(edited.title, "仅本次复盘")

        // Reload proves the original template id and exception persisted.
        let reloaded = makeStore { tick }
        let reloadedEdited = try XCTUnwrap(reloaded.occurrence(id: nextMonday.id))
        XCTAssertEqual(reloadedEdited.templateId, template.id)
        XCTAssertEqual(reloadedEdited.date, LocalDate(year: 2026, month: 1, day: 12))
        XCTAssertTrue(reloaded.week(startingAt: nextStart)?.exceptions.contains {
            $0.templateId == template.id
                && $0.date == LocalDate(year: 2026, month: 1, day: 12)
                && $0.kind == .modified
        } == true)

        // Updating the template reconciles the future week: the single-edited
        // occurrence stays, other pending occurrences update, no duplicate appears.
        tick = date(2026, 1, 8, hour: 9)
        XCTAssertTrue(reloaded.updateTemplate(
            id: template.id,
            title: "新复盘",
            categoryId: TaskCategory.jobSearchID,
            weekdays: [.monday, .wednesday],
            startMinute: 15 * 60,
            durationMinutes: 45
        ))
        let nextOccurrences = reloaded.occurrences(inWeekStarting: nextStart)
        XCTAssertEqual(nextOccurrences.count, 2)
        let stillEdited = try XCTUnwrap(
            nextOccurrences.first { $0.date == LocalDate(year: 2026, month: 1, day: 12) }
        )
        XCTAssertEqual(stillEdited.id, nextMonday.id)
        XCTAssertEqual(stillEdited.title, "仅本次复盘")
        XCTAssertEqual(stillEdited.durationMinutes, 30)
        XCTAssertEqual(stillEdited.templateId, template.id)
        let wednesday = try XCTUnwrap(
            nextOccurrences.first { $0.date == LocalDate(year: 2026, month: 1, day: 14) }
        )
        XCTAssertEqual(wednesday.title, "新复盘")
        XCTAssertEqual(wednesday.durationMinutes, 45)
        XCTAssertEqual(wednesday.templateId, template.id)

        // Re-importing the updated template must not regenerate the edited date.
        tick = date(2026, 1, 8, hour: 10)
        let plan = WeeklyPlanImport(templates: [
            .init(
                title: "新复盘",
                categoryName: "求职",
                weekdays: [.monday, .wednesday],
                startMinute: 15 * 60,
                durationMinutes: 45
            )
        ])
        _ = try reloaded.importPlan(plan)
        let afterImport = reloaded.occurrences(inWeekStarting: nextStart)
        XCTAssertEqual(afterImport.count, 2)
        XCTAssertEqual(afterImport.filter { $0.date == LocalDate(year: 2026, month: 1, day: 12) }.count, 1)
        XCTAssertEqual(
            afterImport.first { $0.date == LocalDate(year: 2026, month: 1, day: 12) }?.title,
            "仅本次复盘"
        )
    }

    func testSingleDeleteThenReimportDoesNotRegenerate() throws {
        var tick = date(2026, 1, 7, hour: 9) // Wednesday, current week Mon 2026-01-05
        let store = makeStore { tick }
        let template = try XCTUnwrap(store.addTemplate(
            title: "晨练",
            categoryId: TaskCategory.fitnessID,
            weekdays: [.monday, .wednesday, .friday],
            startMinute: 7 * 60,
            durationMinutes: 30,
            appliedInWeekStarting: LocalDate(year: 2026, month: 1, day: 5),
            from: LocalDate(year: 2026, month: 1, day: 7)
        ))
        let currentWeekStart = LocalDate(year: 2026, month: 1, day: 5)
        let nextStart = LocalDate(year: 2026, month: 1, day: 12)
        _ = store.ensureWeek(startingAt: nextStart)
        let currentWednesday = try XCTUnwrap(
            store.occurrences(inWeekStarting: currentWeekStart).first {
                $0.date == LocalDate(year: 2026, month: 1, day: 7)
            }
        )
        let nextMonday = try XCTUnwrap(
            store.occurrences(inWeekStarting: nextStart).first {
                $0.date == LocalDate(year: 2026, month: 1, day: 12)
            }
        )

        XCTAssertTrue(store.deleteOccurrence(id: currentWednesday.id))
        XCTAssertTrue(store.deleteOccurrence(id: nextMonday.id))
        XCTAssertTrue(store.week(startingAt: currentWeekStart)?.exceptions.contains {
            $0.templateId == template.id
                && $0.date == LocalDate(year: 2026, month: 1, day: 7)
                && $0.kind == .deleted
        } == true)
        XCTAssertTrue(store.week(startingAt: nextStart)?.exceptions.contains {
            $0.templateId == template.id
                && $0.date == LocalDate(year: 2026, month: 1, day: 12)
                && $0.kind == .deleted
        } == true)

        tick = date(2026, 1, 7, hour: 10)
        let plan = WeeklyPlanImport(templates: [
            .init(
                title: "晨练",
                categoryName: "健身",
                weekdays: [.monday, .wednesday, .friday],
                startMinute: 7 * 60,
                durationMinutes: 30
            )
        ])
        _ = try store.importPlan(plan)

        // Current week: Wednesday stays deleted; Friday remains; Monday was
        // before the template's creation day and is not fabricated.
        let currentAfter = store.occurrences(inWeekStarting: currentWeekStart)
        XCTAssertEqual(currentAfter.map(\.date), [LocalDate(year: 2026, month: 1, day: 9)])
        // Future week: deleted Monday is not regenerated; Wednesday + Friday remain.
        let futureAfter = store.occurrences(inWeekStarting: nextStart)
        XCTAssertEqual(futureAfter.map(\.date), [
            LocalDate(year: 2026, month: 1, day: 14),
            LocalDate(year: 2026, month: 1, day: 16)
        ])
        XCTAssertFalse(futureAfter.contains { $0.date == LocalDate(year: 2026, month: 1, day: 12) })
        XCTAssertEqual(store.templates.count, 1)
    }

    func testRecordedActualMinutesSurviveTemplateUpdateAndDeleteWithoutCheckmark() throws {
        var tick = date(2026, 1, 7, hour: 9) // Wednesday, current week Mon 2026-01-05
        let store = makeStore { tick }
        let template = try XCTUnwrap(store.addTemplate(
            title: "深度工作",
            categoryId: TaskCategory.jobSearchID,
            weekdays: Weekday.allCases,
            startMinute: 9 * 60,
            durationMinutes: 60,
            appliedInWeekStarting: LocalDate(year: 2026, month: 1, day: 5),
            from: LocalDate(year: 2026, month: 1, day: 7)
        ))
        let nextStart = LocalDate(year: 2026, month: 1, day: 12)
        _ = store.ensureWeek(startingAt: nextStart)
        let nextOccurrences = store.occurrences(inWeekStarting: nextStart)
        let monday = try XCTUnwrap(
            nextOccurrences.first { $0.date == LocalDate(year: 2026, month: 1, day: 12) }
        )
        let tuesday = try XCTUnwrap(
            nextOccurrences.first { $0.date == LocalDate(year: 2026, month: 1, day: 13) }
        )

        // Recording actual time alone must not detach the recurrence.
        XCTAssertTrue(store.setActualMinutes(id: monday.id, minutes: 40))
        XCTAssertTrue(store.setActualMinutes(id: tuesday.id, minutes: 25))
        let mondayAfterActual = try XCTUnwrap(store.occurrence(id: monday.id))
        XCTAssertEqual(mondayAfterActual.templateId, template.id)
        XCTAssertFalse(mondayAfterActual.isDone)
        XCTAssertNil(mondayAfterActual.completedAt)
        XCTAssertEqual(mondayAfterActual.actualMinutes, 40)
        XCTAssertTrue(store.week(startingAt: nextStart)?.exceptions.isEmpty == true)

        // Template update: Monday still follows the template and keeps actual
        // time; Tuesday is no longer planned but keeps its recorded actual time.
        tick = date(2026, 1, 8, hour: 9)
        XCTAssertTrue(store.updateTemplate(
            id: template.id,
            title: "深度工作新版",
            categoryId: TaskCategory.researchID,
            weekdays: [.monday],
            startMinute: 10 * 60,
            durationMinutes: 45
        ))
        let updatedWeek = store.occurrences(inWeekStarting: nextStart)
        XCTAssertEqual(updatedWeek.count, 2)
        let mondayAfterUpdate = try XCTUnwrap(updatedWeek.first { $0.id == monday.id })
        XCTAssertEqual(mondayAfterUpdate.title, "深度工作新版")
        XCTAssertEqual(mondayAfterUpdate.durationMinutes, 45)
        XCTAssertEqual(mondayAfterUpdate.actualMinutes, 40)
        XCTAssertEqual(mondayAfterUpdate.templateId, template.id)
        XCTAssertFalse(mondayAfterUpdate.isDone)
        let tuesdayAfterUpdate = try XCTUnwrap(updatedWeek.first { $0.id == tuesday.id })
        XCTAssertEqual(tuesdayAfterUpdate.actualMinutes, 25)
        XCTAssertEqual(tuesdayAfterUpdate.templateId, template.id)
        XCTAssertFalse(tuesdayAfterUpdate.isDone)

        // Deleting the template must not lose either uncompleted actual record.
        XCTAssertTrue(store.deleteTemplate(id: template.id))
        let afterDelete = store.occurrences(inWeekStarting: nextStart)
        XCTAssertEqual(afterDelete.count, 2)
        let mondayAfterDelete = try XCTUnwrap(afterDelete.first { $0.id == monday.id })
        XCTAssertEqual(mondayAfterDelete.actualMinutes, 40)
        XCTAssertFalse(mondayAfterDelete.isDone)
        XCTAssertNil(mondayAfterDelete.templateId)
        let tuesdayAfterDelete = try XCTUnwrap(afterDelete.first { $0.id == tuesday.id })
        XCTAssertEqual(tuesdayAfterDelete.actualMinutes, 25)
        XCTAssertFalse(tuesdayAfterDelete.isDone)
        XCTAssertNil(tuesdayAfterDelete.templateId)

        let stats = store.weekStats(weekStarting: nextStart)
        XCTAssertEqual(stats.actualMinutes, 65)
        XCTAssertEqual(stats.actualRecordedCount, 2)
        XCTAssertEqual(stats.completedCount, 0)
        XCTAssertEqual(stats.completedPlannedMinutes, 0)
    }

    func testSaveFailureRollsBackMutationsAndImportThrows() throws {
        let blocker = tempDirectory.appendingPathComponent("not-a-directory")
        try Data("x".utf8).write(to: blocker)
        let blockedURL = blocker.appendingPathComponent("weekly-plans.json")
        let store = WeeklyPlanStore(fileURL: blockedURL, calendar: utc) { self.date(2026, 1, 5) }
        var errors: [String] = []
        var changes = 0
        store.onError = { errors.append($0) }
        store.onChange = { changes += 1 }
        store.load()
        XCTAssertNil(store.lastLoadIssue)

        XCTAssertNil(store.addCategory(name: "写作", colorHex: "#123456"))
        XCTAssertEqual(store.categories.count, 7)
        XCTAssertNotNil(store.lastSaveError)
        XCTAssertTrue(store.lastSaveError?.contains("保存周计划失败") == true)
        XCTAssertEqual(errors.count, 1)

        XCTAssertNil(store.addTemplate(
            title: "晨读",
            categoryId: TaskCategory.readingID,
            weekdays: [.monday],
            startMinute: 8 * 60,
            durationMinutes: 30
        ))
        XCTAssertTrue(store.templates.isEmpty)
        XCTAssertNil(store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5)))
        XCTAssertTrue(store.weeks.isEmpty)

        let plan = WeeklyPlanImport(
            categories: [.init(name: "学习", colorHex: "#123456")],
            templates: [
                .init(
                    title: "晨读",
                    categoryName: "学习",
                    weekdays: Weekday.allCases,
                    startMinute: 8 * 60,
                    durationMinutes: 30
                )
            ]
        )
        XCTAssertThrowsError(try store.importPlan(plan)) { error in
            guard case WeeklyPlanImportError.saveFailed(let reason) = error else {
                XCTFail("导入保存失败应抛出 saveFailed，实际为 \(error)")
                return
            }
            XCTAssertFalse(reason.isEmpty)
        }
        XCTAssertEqual(store.categories.count, 7)
        XCTAssertTrue(store.templates.isEmpty)
        XCTAssertTrue(store.weeks.isEmpty)
        XCTAssertNotNil(store.lastSaveError)
        XCTAssertEqual(errors.count, 4)
        XCTAssertEqual(changes, 0)
    }

    func testCorruptFileBackupFailureBlocksAllWritesAndKeepsOriginal() throws {
        let garbage = Data("{ broken".utf8)
        try garbage.write(to: storeURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: tempDirectory.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: tempDirectory.path
            )
        }

        var errors: [String] = []
        let store = WeeklyPlanStore(fileURL: storeURL, calendar: utc) { self.date(2026, 1, 7) }
        store.onError = { errors.append($0) }
        store.load()
        XCTAssertNotNil(store.lastLoadIssue)
        XCTAssertTrue(store.lastLoadIssue?.contains("备份失败") == true)
        XCTAssertEqual(errors.count, 1)

        // Saving is refused, so the corrupt original is never overwritten.
        XCTAssertNil(store.addCategory(name: "写作", colorHex: "#123456"))
        XCTAssertNil(store.addTemplate(
            title: "晨读",
            categoryId: TaskCategory.readingID,
            weekdays: [.monday],
            startMinute: 8 * 60,
            durationMinutes: 30
        ))
        XCTAssertTrue(store.templates.isEmpty)
        XCTAssertNotNil(store.lastSaveError)
        XCTAssertTrue(store.lastSaveError?.contains("禁止覆盖原文件") == true)
        XCTAssertEqual(try Data(contentsOf: storeURL), garbage)
        let files = try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path)
        XCTAssertFalse(files.contains { $0.contains(".corrupt-") })
    }

    func testImportCurrentWeekStartsOnImportDayAndDefaultsCategory() throws {
        let json = #"{"version":1,"templates":[{"title":"晨读","weekdays":[1,2,3,4,5,6,7],"start":"08:00","durationMinutes":30}]}"#
        let plan = try WeeklyPlanImport.parse(data: Data(json.utf8))
        XCTAssertEqual(plan.templates.count, 1)
        XCTAssertEqual(plan.templates[0].categoryName, "其他")

        var tick = date(2026, 1, 14, hour: 10) // Wednesday, current week Mon 2026-01-12
        let store = makeStore { tick }
        let first = try store.importPlan(plan)
        XCTAssertEqual(first.weekStart, LocalDate(year: 2026, month: 1, day: 12))
        XCTAssertEqual(first.currentWeekOccurrences, 5)
        let template = try XCTUnwrap(store.templates.first)
        XCTAssertEqual(LocalDate(date: template.createdAt, calendar: utc), LocalDate(year: 2026, month: 1, day: 14))
        XCTAssertEqual(template.categoryId, TaskCategory.otherID)

        let currentDates = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 12))
            .filter { $0.title == "晨读" }
            .map(\.date)
        XCTAssertEqual(currentDates, [
            LocalDate(year: 2026, month: 1, day: 14),
            LocalDate(year: 2026, month: 1, day: 15),
            LocalDate(year: 2026, month: 1, day: 16),
            LocalDate(year: 2026, month: 1, day: 17),
            LocalDate(year: 2026, month: 1, day: 18)
        ])
        let nextStart = LocalDate(year: 2026, month: 1, day: 19)
        _ = store.ensureWeek(startingAt: nextStart)
        XCTAssertEqual(
            store.occurrences(inWeekStarting: nextStart).filter { $0.title == "晨读" }.count,
            7
        )

        // Re-importing on Thursday updates from Thursday onward and leaves
        // Wednesday's existing record untouched.
        let wednesdayBefore = try XCTUnwrap(
            store.occurrences(on: LocalDate(year: 2026, month: 1, day: 14)).first { $0.title == "晨读" }
        )
        tick = date(2026, 1, 15, hour: 9)
        let revised = WeeklyPlanImport(templates: [
            .init(
                title: "晨读",
                categoryName: "",
                weekdays: Weekday.allCases,
                startMinute: 8 * 60,
                durationMinutes: 45
            )
        ])
        let second = try store.importPlan(revised)
        XCTAssertEqual(second.currentWeekOccurrences, 5)
        let currentAfter = store.occurrences(inWeekStarting: LocalDate(year: 2026, month: 1, day: 12))
            .filter { $0.title == "晨读" }
        XCTAssertEqual(currentAfter.count, 5)
        let wednesdayAfter = try XCTUnwrap(
            currentAfter.first { $0.date == LocalDate(year: 2026, month: 1, day: 14) }
        )
        XCTAssertEqual(wednesdayAfter.id, wednesdayBefore.id)
        XCTAssertEqual(wednesdayAfter.durationMinutes, 30)
        XCTAssertEqual(
            currentAfter.first { $0.date == LocalDate(year: 2026, month: 1, day: 15) }?.durationMinutes,
            45
        )
        XCTAssertTrue(
            store.occurrences(inWeekStarting: nextStart)
                .filter { $0.title == "晨读" }
                .allSatisfy { $0.durationMinutes == 45 }
        )
    }

    func testEnsureCurrentWeekAdvancesWithoutRestartAcrossYearBoundary() throws {
        var tick = date(2025, 12, 29, hour: 8) // Monday, week of 2025-12-29
        let store = makeStore { tick }
        let template = try XCTUnwrap(store.addTemplate(
            title: "晨读",
            categoryId: TaskCategory.readingID,
            weekdays: [.monday, .friday],
            startMinute: 8 * 60,
            durationMinutes: 30
        ))
        let first = try XCTUnwrap(store.ensureCurrentWeek())
        XCTAssertEqual(first.weekStart, LocalDate(year: 2025, month: 12, day: 29))
        XCTAssertEqual(first.occurrences.map(\.date), [
            LocalDate(year: 2025, month: 12, day: 29),
            LocalDate(year: 2026, month: 1, day: 2)
        ])
        let firstSnapshot = first.occurrences

        // Monday arrives while the same store instance stays alive.
        tick = date(2026, 1, 5, hour: 8)
        let second = try XCTUnwrap(store.ensureCurrentWeek())
        XCTAssertEqual(second.weekStart, LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(second.occurrences.map(\.date), [
            LocalDate(year: 2026, month: 1, day: 5),
            LocalDate(year: 2026, month: 1, day: 9)
        ])
        XCTAssertEqual(second.occurrences.filter { $0.templateId == template.id }.count, 2)
        XCTAssertEqual(
            store.occurrences(inWeekStarting: LocalDate(year: 2025, month: 12, day: 29)),
            firstSnapshot
        )
        XCTAssertEqual(store.weeks.map(\.weekStart), [
            LocalDate(year: 2025, month: 12, day: 29),
            LocalDate(year: 2026, month: 1, day: 5)
        ])

        let again = try XCTUnwrap(store.ensureCurrentWeek())
        XCTAssertEqual(again.occurrences.count, 2)
        XCTAssertEqual(store.weeks.count, 2)
    }

    func testLegacyWeekWithoutExceptionsDecodesAsEmpty() throws {
        let json = """
        {
          "version": 1,
          "categories": [],
          "templates": [],
          "weeks": [
            {
              "weekStart": "2026-01-05",
              "generatedAt": "2026-01-05T08:00:00Z",
              "occurrences": [],
              "review": null
            }
          ]
        }
        """
        try Data(json.utf8).write(to: storeURL)
        let store = makeStore { self.date(2026, 1, 7) }
        XCTAssertNil(store.lastLoadIssue)
        let week = try XCTUnwrap(store.week(startingAt: LocalDate(year: 2026, month: 1, day: 5)))
        XCTAssertTrue(week.exceptions.isEmpty)
    }

    // MARK: - Task timer / pomodoro

    func testTaskTimerManualStartAndOvertimeStatusWithoutAutoStart() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let store = makeStore { tick }
        let today = LocalDate(year: 2026, month: 1, day: 7)
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "番茄计时",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 9 * 60,
            durationMinutes: 120
        ))

        // Reaching planned time or generating weeks never starts a timer.
        tick = date(2026, 1, 7, hour: 11)
        _ = store.ensureCurrentWeek()
        XCTAssertNil(store.occurrence(id: occurrence.id)?.timer)
        XCTAssertNil(store.activeTimerOccurrence())

        let startedAt = dateTime(2026, 1, 7, 9, 0)
        XCTAssertTrue(store.startTimer(id: occurrence.id, at: startedAt))
        let started = try XCTUnwrap(store.occurrence(id: occurrence.id))
        let timer = try XCTUnwrap(started.timer)
        XCTAssertEqual(timer.state, .running)
        XCTAssertEqual(timer.startedAt, startedAt)
        XCTAssertEqual(timer.plannedStartMinute, 9 * 60)
        XCTAssertEqual(timer.plannedDurationMinutes, 120)
        XCTAssertEqual(started.startMinute, 9 * 60)
        XCTAssertFalse(started.isDone)
        XCTAssertNil(started.execution)
        XCTAssertNil(started.actualMinutes)

        let running = try XCTUnwrap(store.activeTimerStatus(at: dateTime(2026, 1, 7, 10, 30)))
        XCTAssertEqual(running.occurrence.id, occurrence.id)
        XCTAssertEqual(running.status.phase, .running)
        XCTAssertEqual(running.status.remainingSeconds, 1800, accuracy: 0.001)
        XCTAssertFalse(running.status.isOvertime)

        let boundary = try XCTUnwrap(store.timerStatus(
            forOccurrenceId: occurrence.id,
            at: dateTime(2026, 1, 7, 11, 0)
        ))
        XCTAssertEqual(boundary.phase, .overtime)
        XCTAssertEqual(boundary.overtimeSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(boundary.remainingSeconds, 0, accuracy: 0.001)

        let overtimeAt = dateTime(2026, 1, 7, 11, 15, 32)
        let overtime = try XCTUnwrap(store.timerStatus(forOccurrenceId: occurrence.id, at: overtimeAt))
        XCTAssertEqual(overtime.phase, .overtime)
        XCTAssertEqual(overtime.overtimeSeconds, 15 * 60 + 32, accuracy: 0.001)
        // Countdown reaching zero never stops or completes the task.
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.timer?.state, .running)
        XCTAssertFalse(try XCTUnwrap(store.occurrence(id: occurrence.id)).isDone)
        XCTAssertNil(store.occurrence(id: occurrence.id)?.completedAt)
    }

    func testTaskTimerEarlyOnTimeAndOvertimeCompletionRecords() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let store = makeStore { tick }
        let today = LocalDate(year: 2026, month: 1, day: 7)

        func makeTask(_ title: String) throws -> UUID {
            try XCTUnwrap(store.addOneOff(
                date: today,
                title: title,
                categoryId: TaskCategory.readingID,
                startMinute: 9 * 60,
                durationMinutes: 60
            )).id
        }

        // Early completion: 45 of 60 minutes.
        let earlyId = try makeTask("提前")
        XCTAssertTrue(store.startTimer(id: earlyId, at: dateTime(2026, 1, 7, 9, 0)))
        XCTAssertTrue(store.completeTimedTask(id: earlyId, at: dateTime(2026, 1, 7, 9, 45)))
        let early = try XCTUnwrap(store.occurrence(id: earlyId))
        let earlyRecord = try XCTUnwrap(early.execution)
        XCTAssertTrue(early.isDone)
        XCTAssertEqual(early.completedAt, dateTime(2026, 1, 7, 9, 45))
        XCTAssertEqual(early.actualMinutes, 45)
        XCTAssertNil(early.timer)
        XCTAssertEqual(earlyRecord.actualStartedAt, dateTime(2026, 1, 7, 9, 0))
        XCTAssertEqual(earlyRecord.actualCompletedAt, dateTime(2026, 1, 7, 9, 45))
        XCTAssertEqual(earlyRecord.effectiveSeconds, 2700, accuracy: 0.001)
        XCTAssertEqual(earlyRecord.pausedSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(earlyRecord.differenceMinutes, -15)
        XCTAssertEqual(earlyRecord.timing, .early)
        XCTAssertEqual(earlyRecord.plannedStartMinute, 9 * 60)
        XCTAssertEqual(earlyRecord.plannedDurationMinutes, 60)

        // On-time completion: exactly 60 minutes.
        let onTimeId = try makeTask("准时")
        XCTAssertTrue(store.startTimer(id: onTimeId, at: dateTime(2026, 1, 7, 10, 0)))
        XCTAssertTrue(store.completeTimedTask(id: onTimeId, at: dateTime(2026, 1, 7, 11, 0)))
        let onTimeRecord = try XCTUnwrap(store.occurrence(id: onTimeId)?.execution)
        XCTAssertEqual(onTimeRecord.effectiveMinutes, 60)
        XCTAssertEqual(onTimeRecord.differenceMinutes, 0)
        XCTAssertEqual(onTimeRecord.timing, .onTime)
        XCTAssertEqual(store.occurrence(id: onTimeId)?.actualMinutes, 60)

        // Overtime completion after countdown reached zero, continuing manually.
        let overtimeId = try makeTask("超时")
        XCTAssertTrue(store.startTimer(id: overtimeId, at: dateTime(2026, 1, 7, 11, 0)))
        XCTAssertTrue(store.completeTimedTask(id: overtimeId, at: dateTime(2026, 1, 7, 12, 17)))
        let overtimeRecord = try XCTUnwrap(store.occurrence(id: overtimeId)?.execution)
        XCTAssertEqual(overtimeRecord.effectiveSeconds, 77 * 60, accuracy: 0.001)
        XCTAssertEqual(overtimeRecord.effectiveMinutes, 77)
        XCTAssertEqual(overtimeRecord.differenceMinutes, 17)
        XCTAssertEqual(overtimeRecord.timing, .overtime)
        XCTAssertEqual(store.occurrence(id: overtimeId)?.actualMinutes, 77)
        XCTAssertEqual(store.occurrence(id: overtimeId)?.isDone, true)
    }

    func testTaskTimerRejectsDuplicatesAndOnlyAllowsOneActiveTimer() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let store = makeStore { tick }
        let today = LocalDate(year: 2026, month: 1, day: 7)
        let first = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "任务一",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 9 * 60,
            durationMinutes: 30
        ))
        let second = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "任务二",
            categoryId: TaskCategory.readingID,
            startMinute: 10 * 60,
            durationMinutes: 30
        ))

        XCTAssertTrue(store.startTimer(id: first.id, at: dateTime(2026, 1, 7, 9, 0)))
        // Repeated start is a no-op and does not reset the first start timestamp.
        XCTAssertFalse(store.startTimer(id: first.id, at: dateTime(2026, 1, 7, 9, 5)))
        XCTAssertNil(store.lastTimerError)
        XCTAssertEqual(store.occurrence(id: first.id)?.timer?.startedAt, dateTime(2026, 1, 7, 9, 0))

        // A second task cannot start while the first session exists.
        XCTAssertFalse(store.startTimer(id: second.id, at: dateTime(2026, 1, 7, 9, 6)))
        XCTAssertTrue(store.lastTimerError?.contains("已有任务") == true)
        XCTAssertNil(store.occurrence(id: second.id)?.timer)

        XCTAssertTrue(store.pauseTimer(id: first.id, at: dateTime(2026, 1, 7, 9, 10)))
        XCTAssertFalse(store.pauseTimer(id: first.id, at: dateTime(2026, 1, 7, 9, 11)))
        XCTAssertEqual(store.occurrence(id: first.id)?.timer?.accumulatedSeconds ?? -1, 600, accuracy: 0.001)
        XCTAssertFalse(store.startTimer(id: second.id, at: dateTime(2026, 1, 7, 9, 12)))
        XCTAssertNil(store.occurrence(id: second.id)?.timer)

        XCTAssertTrue(store.resumeTimer(id: first.id, at: dateTime(2026, 1, 7, 9, 20)))
        XCTAssertFalse(store.resumeTimer(id: first.id, at: dateTime(2026, 1, 7, 9, 21)))
        XCTAssertEqual(store.occurrence(id: first.id)?.timer?.startedAt, dateTime(2026, 1, 7, 9, 0))
        XCTAssertTrue(store.completeTimedTask(id: first.id, at: dateTime(2026, 1, 7, 9, 30)))
        let record = try XCTUnwrap(store.occurrence(id: first.id)?.execution)
        XCTAssertEqual(record.effectiveSeconds, 1200, accuracy: 0.001)
        XCTAssertEqual(record.effectiveMinutes, 20)
        XCTAssertEqual(store.occurrence(id: first.id)?.actualMinutes, 20)

        // Repeated complete after success cannot add the time twice.
        XCTAssertFalse(store.completeTimedTask(id: first.id, at: dateTime(2026, 1, 7, 9, 31)))
        XCTAssertEqual(store.occurrence(id: first.id)?.actualMinutes, 20)
        XCTAssertEqual(store.occurrence(id: first.id)?.execution?.effectiveSeconds ?? -1, 1200, accuracy: 0.001)

        // Once the first timer is resolved, the second task can start.
        XCTAssertTrue(store.startTimer(id: second.id, at: dateTime(2026, 1, 7, 10, 0)))
        XCTAssertEqual(store.occurrence(id: second.id)?.timer?.state, .running)
    }

    func testTaskTimerCrossesMidnightAndAccumulatesMultiplePauses() throws {
        var tick = date(2026, 1, 7, hour: 23)
        let store = makeStore { tick }
        let day = LocalDate(year: 2026, month: 1, day: 7)
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: day,
            title: "跨午夜",
            categoryId: TaskCategory.researchID,
            startMinute: 23 * 60 + 30,
            durationMinutes: 120
        ))
        let startedAt = dateTime(2026, 1, 7, 23, 30)
        XCTAssertTrue(store.startTimer(id: occurrence.id, at: startedAt))
        XCTAssertTrue(store.pauseTimer(id: occurrence.id, at: dateTime(2026, 1, 7, 23, 50)))
        XCTAssertTrue(store.resumeTimer(id: occurrence.id, at: dateTime(2026, 1, 8, 0, 0)))
        XCTAssertTrue(store.pauseTimer(id: occurrence.id, at: dateTime(2026, 1, 8, 0, 20)))
        XCTAssertTrue(store.resumeTimer(id: occurrence.id, at: dateTime(2026, 1, 8, 0, 30)))
        let completedAt = dateTime(2026, 1, 8, 1, 15)
        XCTAssertTrue(store.completeTimedTask(id: occurrence.id, at: completedAt))

        let saved = try XCTUnwrap(store.occurrence(id: occurrence.id))
        let record = try XCTUnwrap(saved.execution)
        XCTAssertEqual(record.actualStartedAt, startedAt)
        XCTAssertEqual(record.actualCompletedAt, completedAt)
        XCTAssertEqual(record.effectiveSeconds, 85 * 60, accuracy: 0.001)
        XCTAssertEqual(record.pausedSeconds, 20 * 60, accuracy: 0.001)
        // Pausing/resuming never resets the original start timestamp.
        XCTAssertEqual(saved.completedAt, completedAt)
        XCTAssertEqual(saved.actualMinutes, 85)
        XCTAssertTrue(saved.isDone)
        XCTAssertEqual(
            WeeklyTimerFormat.actualRange(
                startedAt: record.actualStartedAt,
                completedAt: record.actualCompletedAt,
                calendar: utc
            ),
            "01/07 23:30–01/08 01:15"
        )
    }

    func testTaskTimerPreservesManualRecordsAndSurvivesTemplateChanges() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let store = makeStore { tick }
        let template = try XCTUnwrap(store.addTemplate(
            title: "模板计时",
            categoryId: TaskCategory.readingID,
            weekdays: Weekday.allCases,
            startMinute: 9 * 60,
            durationMinutes: 60,
            appliedInWeekStarting: LocalDate(year: 2026, month: 1, day: 5),
            from: LocalDate(year: 2026, month: 1, day: 7)
        ))
        let nextStart = LocalDate(year: 2026, month: 1, day: 12)
        _ = store.ensureWeek(startingAt: nextStart)
        let future = try XCTUnwrap(
            store.occurrences(inWeekStarting: nextStart).first { $0.date == LocalDate(year: 2026, month: 1, day: 12) }
        )

        // Manual actual time already on the occurrence is kept as a baseline.
        XCTAssertTrue(store.setActualMinutes(id: future.id, minutes: 20))
        XCTAssertTrue(store.startTimer(id: future.id, at: dateTime(2026, 1, 12, 9, 0)))

        // Editing the template while timing must not change the active timer's
        // captured countdown or the occurrence's timing state.
        tick = date(2026, 1, 8, hour: 9)
        XCTAssertTrue(store.updateTemplate(
            id: template.id,
            title: "模板计时改",
            categoryId: TaskCategory.researchID,
            weekdays: [.monday],
            startMinute: 10 * 60,
            durationMinutes: 30
        ))
        let during = try XCTUnwrap(store.occurrence(id: future.id))
        XCTAssertEqual(during.timer?.plannedDurationMinutes, 60)
        XCTAssertEqual(during.timer?.plannedStartMinute, 9 * 60)
        XCTAssertEqual(during.templateId, template.id)

        XCTAssertTrue(store.completeTimedTask(id: future.id, at: dateTime(2026, 1, 12, 9, 30)))
        let completed = try XCTUnwrap(store.occurrence(id: future.id))
        let record = try XCTUnwrap(completed.execution)
        XCTAssertEqual(record.plannedDurationMinutes, 60)
        XCTAssertEqual(record.plannedStartMinute, 9 * 60)
        XCTAssertEqual(record.effectiveMinutes, 30)
        // Existing manual actual minutes are preserved and timer adds once.
        XCTAssertEqual(completed.actualMinutes, 50)

        // Further template edits and deletion never touch the saved record.
        XCTAssertTrue(store.updateTemplate(
            id: template.id,
            title: "再改",
            categoryId: TaskCategory.jobSearchID,
            weekdays: [.monday, .friday],
            startMinute: 8 * 60,
            durationMinutes: 45
        ))
        XCTAssertEqual(store.occurrence(id: future.id)?.execution, record)
        XCTAssertEqual(store.occurrence(id: future.id)?.actualMinutes, 50)
        XCTAssertTrue(store.deleteTemplate(id: template.id))
        let afterDelete = try XCTUnwrap(store.occurrence(id: future.id))
        XCTAssertEqual(afterDelete.execution, record)
        XCTAssertEqual(afterDelete.actualMinutes, 50)
        XCTAssertTrue(afterDelete.isDone)
        XCTAssertNil(afterDelete.templateId)
    }

    func testTaskTimerDeleteToggleAndCancelRules() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let store = makeStore { tick }
        let today = LocalDate(year: 2026, month: 1, day: 7)
        let manual = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "手动记录",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 9 * 60,
            durationMinutes: 30
        ))
        XCTAssertTrue(store.setActualMinutes(id: manual.id, minutes: 15))
        XCTAssertTrue(store.startTimer(id: manual.id, at: dateTime(2026, 1, 7, 9, 0)))

        XCTAssertFalse(store.toggleOccurrence(id: manual.id))
        XCTAssertTrue(store.lastTimerError?.contains("计时") == true)
        XCTAssertFalse(store.deleteOccurrence(id: manual.id))
        XCTAssertTrue(store.occurrence(id: manual.id) != nil)
        XCTAssertTrue(store.lastTimerError?.contains("计时") == true)

        XCTAssertTrue(store.cancelTimer(id: manual.id))
        let afterCancel = try XCTUnwrap(store.occurrence(id: manual.id))
        XCTAssertNil(afterCancel.timer)
        XCTAssertNil(afterCancel.execution)
        XCTAssertFalse(afterCancel.isDone)
        XCTAssertEqual(afterCancel.actualMinutes, 15)
        XCTAssertTrue(store.deleteOccurrence(id: manual.id))

        // Cancel never removes a previously valid execution record.
        let timed = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "已有记录",
            categoryId: TaskCategory.readingID,
            startMinute: 10 * 60,
            durationMinutes: 30
        ))
        XCTAssertTrue(store.startTimer(id: timed.id, at: dateTime(2026, 1, 7, 10, 0)))
        XCTAssertTrue(store.completeTimedTask(id: timed.id, at: dateTime(2026, 1, 7, 10, 20)))
        let firstRecord = try XCTUnwrap(store.occurrence(id: timed.id)?.execution)
        XCTAssertEqual(store.occurrence(id: timed.id)?.actualMinutes, 20)
        XCTAssertTrue(store.toggleOccurrence(id: timed.id))
        XCTAssertTrue(store.startTimer(id: timed.id, at: dateTime(2026, 1, 7, 11, 0)))
        XCTAssertTrue(store.cancelTimer(id: timed.id))
        let preserved = try XCTUnwrap(store.occurrence(id: timed.id))
        XCTAssertEqual(preserved.execution, firstRecord)
        XCTAssertEqual(preserved.actualMinutes, 20)
        XCTAssertFalse(preserved.isDone)
    }

    func testTaskTimerSaveFailureKeepsPendingStateAndRetryPersists() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let store = makeStore { tick }
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: LocalDate(year: 2026, month: 1, day: 7),
            title: "保存失败计时",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 9 * 60,
            durationMinutes: 30
        ))
        let snapshotBefore = try Data(contentsOf: storeURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: tempDirectory.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: tempDirectory.path
            )
        }

        let started = store.startTimer(id: occurrence.id, at: dateTime(2026, 1, 7, 9, 0))
        XCTAssertTrue(started)
        XCTAssertTrue(store.hasPendingTimerSave)
        XCTAssertNotNil(store.lastSaveError)
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.timer?.state, .running)
        XCTAssertEqual(try Data(contentsOf: storeURL), snapshotBefore)

        // Reloading the existing week must not clear the pending error.
        _ = store.ensureWeek(startingAt: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertNotNil(store.lastSaveError)

        XCTAssertTrue(store.pauseTimer(id: occurrence.id, at: dateTime(2026, 1, 7, 9, 10)))
        XCTAssertTrue(store.hasPendingTimerSave)
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.timer?.state, .paused)
        XCTAssertEqual(
            store.occurrence(id: occurrence.id)?.timer?.accumulatedSeconds ?? -1,
            10 * 60,
            accuracy: 0.001
        )
        XCTAssertFalse(store.retryPendingSave())
        XCTAssertTrue(store.hasPendingTimerSave)

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: tempDirectory.path
        )
        XCTAssertTrue(store.retryPendingSave())
        XCTAssertFalse(store.hasPendingTimerSave)
        XCTAssertNil(store.lastSaveError)

        let reloaded = makeStore { self.dateTime(2026, 1, 7, 10, 0) }
        let saved = try XCTUnwrap(reloaded.occurrence(id: occurrence.id))
        XCTAssertEqual(saved.timer?.state, .paused)
        XCTAssertEqual(saved.timer?.accumulatedSeconds ?? -1, 10 * 60, accuracy: 0.001)
        XCTAssertNil(reloaded.timerRecoveryNotice)
    }

    func testTaskTimerLifecyclePausePersistsAndDoesNotAutoResumeOnLoad() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let store = makeStore { tick }
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: LocalDate(year: 2026, month: 1, day: 7),
            title: "休眠暂停",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 9 * 60,
            durationMinutes: 40
        ))
        XCTAssertTrue(store.startTimer(id: occurrence.id, at: dateTime(2026, 1, 7, 9, 0)))
        // Normal termination / sleep pauses and writes confirmed progress.
        XCTAssertTrue(store.pauseActiveTimerForLifecycle(at: dateTime(2026, 1, 7, 9, 25)))
        let paused = try XCTUnwrap(store.occurrence(id: occurrence.id)?.timer)
        XCTAssertEqual(paused.state, .paused)
        XCTAssertEqual(paused.accumulatedSeconds, 25 * 60, accuracy: 0.001)
        XCTAssertEqual(paused.startedAt, dateTime(2026, 1, 7, 9, 0))

        // Restart restores paused state for manual resume, never auto-running.
        let restarted = makeStore { self.dateTime(2026, 1, 7, 10, 0) }
        XCTAssertNil(restarted.timerRecoveryNotice)
        let restored = try XCTUnwrap(restarted.occurrence(id: occurrence.id)?.timer)
        XCTAssertEqual(restored.state, .paused)
        XCTAssertEqual(restored.accumulatedSeconds, 25 * 60, accuracy: 0.001)
        let status = try XCTUnwrap(restarted.timerStatus(
            forOccurrenceId: occurrence.id,
            at: dateTime(2026, 1, 7, 10, 30)
        ))
        XCTAssertEqual(status.phase, .paused)
        XCTAssertEqual(status.activeSeconds, 25 * 60, accuracy: 0.001)

        XCTAssertTrue(restarted.resumeTimer(id: occurrence.id, at: dateTime(2026, 1, 7, 10, 30)))
        XCTAssertTrue(restarted.completeTimedTask(id: occurrence.id, at: dateTime(2026, 1, 7, 10, 45)))
        let record = try XCTUnwrap(restarted.occurrence(id: occurrence.id)?.execution)
        XCTAssertEqual(record.actualStartedAt, dateTime(2026, 1, 7, 9, 0))
        XCTAssertEqual(record.effectiveSeconds, 40 * 60, accuracy: 0.001)
        // 09:25–10:30 was paused (65 minutes) before the user resumed manually.
        XCTAssertEqual(record.pausedSeconds, 65 * 60, accuracy: 0.001)
    }

    func testTaskTimerUnexpectedExitRequiresRecoveryAndDropsOfflineTime() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let store = makeStore { tick }
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: LocalDate(year: 2026, month: 1, day: 7),
            title: "异常退出",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 9 * 60,
            durationMinutes: 60
        ))
        XCTAssertTrue(store.startTimer(id: occurrence.id, at: dateTime(2026, 1, 7, 9, 0)))
        XCTAssertTrue(store.pauseTimer(id: occurrence.id, at: dateTime(2026, 1, 7, 9, 10)))
        XCTAssertTrue(store.resumeTimer(id: occurrence.id, at: dateTime(2026, 1, 7, 9, 20)))
        // Simulate a crash: the file still says running with segmentStartedAt 09:20.

        let recovered = makeStore { self.dateTime(2026, 1, 7, 11, 0) }
        let notice = try XCTUnwrap(recovered.timerRecoveryNotice)
        XCTAssertEqual(notice.occurrenceId, occurrence.id)
        XCTAssertEqual(notice.title, "异常退出")
        XCTAssertEqual(notice.confirmedSeconds, 10 * 60, accuracy: 0.001)
        let recoveredOccurrence = try XCTUnwrap(recovered.occurrence(id: occurrence.id))
        let timer = try XCTUnwrap(recoveredOccurrence.timer)
        XCTAssertEqual(timer.state, .paused)
        XCTAssertNil(timer.segmentStartedAt)
        XCTAssertTrue(timer.needsRecoveryConfirmation)
        // Only the confirmed 10 minutes remain; the offline 09:20–11:00 segment is dropped.
        XCTAssertEqual(timer.accumulatedSeconds, 10 * 60, accuracy: 0.001)
        XCTAssertFalse(recoveredOccurrence.isDone)

        XCTAssertFalse(recovered.resumeTimer(id: occurrence.id, at: dateTime(2026, 1, 7, 11, 5)))
        XCTAssertTrue(recovered.lastTimerError?.contains("恢复") == true)
        XCTAssertFalse(recovered.completeTimedTask(id: occurrence.id, at: dateTime(2026, 1, 7, 11, 5)))
        XCTAssertNil(recovered.occurrence(id: occurrence.id)?.execution)
        XCTAssertEqual(recovered.occurrence(id: occurrence.id)?.timer?.accumulatedSeconds ?? -1, 600, accuracy: 0.001)

        XCTAssertTrue(recovered.confirmTimerRecovery())
        XCTAssertNil(recovered.timerRecoveryNotice)
        XCTAssertEqual(recovered.occurrence(id: occurrence.id)?.timer?.needsRecoveryConfirmation, false)
        XCTAssertTrue(recovered.resumeTimer(id: occurrence.id, at: dateTime(2026, 1, 7, 11, 5)))
        XCTAssertTrue(recovered.completeTimedTask(id: occurrence.id, at: dateTime(2026, 1, 7, 11, 20)))
        let record = try XCTUnwrap(recovered.occurrence(id: occurrence.id)?.execution)
        XCTAssertEqual(record.effectiveSeconds, 25 * 60, accuracy: 0.001)
        XCTAssertEqual(record.actualStartedAt, dateTime(2026, 1, 7, 9, 0))

        let finalLoad = makeStore { self.dateTime(2026, 1, 7, 12, 0) }
        XCTAssertNil(finalLoad.timerRecoveryNotice)
        XCTAssertFalse(finalLoad.occurrence(id: occurrence.id)?.isDone == false)
    }

    func testTaskTimerMultipleExecutionsKeepHistoryAndManualActualTime() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let store = makeStore { tick }
        let today = LocalDate(year: 2026, month: 1, day: 7)
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "多次计时",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 9 * 60,
            durationMinutes: 30
        ))
        XCTAssertTrue(store.setActualMinutes(id: occurrence.id, minutes: 15))
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.actualMinutes, 15)
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.manualActualMinutes, 15)

        // First timing session: 30 minutes.
        XCTAssertTrue(store.startTimer(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 9, 0),
            monotonicNow: 1000
        ))
        XCTAssertTrue(store.completeTimedTask(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 9, 30),
            monotonicNow: 2800
        ))
        let firstRecords = try XCTUnwrap(store.occurrence(id: occurrence.id)?.executions)
        XCTAssertEqual(firstRecords.count, 1)
        XCTAssertEqual(firstRecords[0].effectiveSeconds, 1800, accuracy: 0.001)
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.actualMinutes, 45)
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.manualActualMinutes, 15)

        // Marking it incomplete keeps the historical record and manual time.
        XCTAssertTrue(store.toggleOccurrence(id: occurrence.id))
        let reopened = try XCTUnwrap(store.occurrence(id: occurrence.id))
        XCTAssertFalse(reopened.isDone)
        XCTAssertEqual(reopened.executions, firstRecords)
        XCTAssertEqual(reopened.actualMinutes, 45)
        XCTAssertEqual(reopened.manualActualMinutes, 15)

        // Second timing session appends instead of replacing the first.
        XCTAssertTrue(store.startTimer(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 10, 0),
            monotonicNow: 3000
        ))
        XCTAssertTrue(store.completeTimedTask(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 10, 20),
            monotonicNow: 4200
        ))
        let twice = try XCTUnwrap(store.occurrence(id: occurrence.id))
        XCTAssertEqual(twice.executions.count, 2)
        XCTAssertEqual(twice.executions[0], firstRecords[0])
        XCTAssertEqual(twice.executions[1].effectiveSeconds, 1200, accuracy: 0.001)
        XCTAssertEqual(twice.execution, twice.executions[1])
        XCTAssertEqual(twice.manualActualMinutes, 15)
        XCTAssertEqual(twice.actualMinutes, 65)

        // Editing manual time only changes the manual baseline.
        XCTAssertTrue(store.setActualMinutes(id: occurrence.id, minutes: 25))
        let edited = try XCTUnwrap(store.occurrence(id: occurrence.id))
        XCTAssertEqual(edited.executions, twice.executions)
        XCTAssertEqual(edited.manualActualMinutes, 25)
        XCTAssertEqual(edited.actualMinutes, 75)

        tick = date(2026, 1, 7, hour: 12)
        let reloaded = makeStore { tick }
        let saved = try XCTUnwrap(reloaded.occurrence(id: occurrence.id))
        XCTAssertEqual(saved.executions.count, 2)
        XCTAssertEqual(saved.executions[0], firstRecords[0])
        XCTAssertEqual(saved.executions[1].effectiveSeconds, 1200, accuracy: 0.001)
        XCTAssertEqual(saved.manualActualMinutes, 25)
        XCTAssertEqual(saved.actualMinutes, 75)
        let stats = reloaded.dayStats(on: today)
        XCTAssertEqual(stats.actualMinutes, 75)
        XCTAssertEqual(stats.actualRecordedCount, 1)
    }

    func testTaskTimerLegacySingleExecutionMigratesWithoutDoubleCount() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let writer = makeStore { tick }
        let today = LocalDate(year: 2026, month: 1, day: 7)
        let occurrence = try XCTUnwrap(writer.addOneOff(
            date: today,
            title: "旧版记录迁移",
            categoryId: TaskCategory.readingID,
            startMinute: 9 * 60,
            durationMinutes: 60
        ))
        XCTAssertTrue(writer.setActualMinutes(id: occurrence.id, minutes: 20))
        XCTAssertTrue(writer.startTimer(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 9, 0),
            monotonicNow: 0
        ))
        XCTAssertTrue(writer.completeTimedTask(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 9, 30),
            monotonicNow: 1800
        ))

        // Rewrite the file into the previous format: one `execution` field,
        // no `executions` array and no `manualActualMinutes` split.
        let original = try Data(contentsOf: storeURL)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var weeks = try XCTUnwrap(root["weeks"] as? [[String: Any]])
        var occurrences = try XCTUnwrap(weeks[0]["occurrences"] as? [[String: Any]])
        var legacy = try XCTUnwrap(occurrences.first)
        legacy.removeValue(forKey: "executions")
        legacy.removeValue(forKey: "manualActualMinutes")
        legacy["actualMinutes"] = 50
        occurrences[0] = legacy
        weeks[0]["occurrences"] = occurrences
        root["weeks"] = weeks
        let legacyData = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys]
        )
        try legacyData.write(to: storeURL)

        let migrated = makeStore { self.date(2026, 1, 7, hour: 12) }
        XCTAssertNil(migrated.lastLoadIssue)
        let loaded = try XCTUnwrap(migrated.occurrence(id: occurrence.id))
        XCTAssertEqual(loaded.executions.count, 1)
        XCTAssertEqual(loaded.executions[0].effectiveSeconds, 1800, accuracy: 0.001)
        XCTAssertEqual(loaded.manualActualMinutes, 20)
        XCTAssertEqual(loaded.actualMinutes, 50)
        XCTAssertEqual(migrated.dayStats(on: today).actualMinutes, 50)

        // A new timing session appends to the migrated history; stats count
        // manual 20 + old 30 + new 10 = 60, never the legacy mirror twice.
        XCTAssertTrue(migrated.toggleOccurrence(id: occurrence.id))
        XCTAssertTrue(migrated.startTimer(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 11, 0),
            monotonicNow: 100
        ))
        XCTAssertTrue(migrated.completeTimedTask(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 11, 10),
            monotonicNow: 700
        ))
        let afterSecond = try XCTUnwrap(migrated.occurrence(id: occurrence.id))
        XCTAssertEqual(afterSecond.executions.count, 2)
        XCTAssertEqual(afterSecond.executions[0], loaded.executions[0])
        XCTAssertEqual(afterSecond.executions[1].effectiveSeconds, 600, accuracy: 0.001)
        XCTAssertEqual(afterSecond.manualActualMinutes, 20)
        XCTAssertEqual(afterSecond.actualMinutes, 60)

        let reloaded = makeStore { self.date(2026, 1, 7, hour: 13) }
        let final = try XCTUnwrap(reloaded.occurrence(id: occurrence.id))
        XCTAssertEqual(final.executions.count, 2)
        XCTAssertEqual(final.actualMinutes, 60)
        XCTAssertEqual(reloaded.dayStats(on: today).actualMinutes, 60)
        let savedData = try Data(contentsOf: storeURL)
        let savedJSON = String(decoding: savedData, as: UTF8.self)
        XCTAssertTrue(savedJSON.contains("\"executions\""))
        XCTAssertTrue(savedJSON.contains("\"execution\""))
        XCTAssertTrue(savedJSON.contains("\"manualActualMinutes\""))
    }

    func testTaskTimerTerminationSaveGuardHandlesFailureCancelRetryAndDiscard() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let store = makeStore { tick }
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: LocalDate(year: 2026, month: 1, day: 7),
            title: "退出保护",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 9 * 60,
            durationMinutes: 30
        ))
        XCTAssertTrue(store.startTimer(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 9, 0),
            monotonicNow: 0
        ))
        let beforeLock = try Data(contentsOf: storeURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: tempDirectory.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: tempDirectory.path
            )
        }

        var prompts: [String?] = []
        let cancelled = WeeklyTerminationGuard.prepareForTermination(
            store: store,
            at: dateTime(2026, 1, 7, 9, 10),
            monotonicNow: 600
        ) { error in
            prompts.append(error)
            // First attempt: retry (still fails). Second prompt: cancel quit.
            return prompts.count == 1 ? .retry : .cancel
        }
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertEqual(prompts.count, 2)
        XCTAssertTrue(prompts.allSatisfy { $0 != nil })
        // The mutation return value is true even on write failure, so the
        // guard must inspect hasPendingTimerSave (which triggered the prompt).
        XCTAssertTrue(store.hasPendingTimerSave)
        let pendingTimer = try XCTUnwrap(store.occurrence(id: occurrence.id)?.timer)
        XCTAssertEqual(pendingTimer.state, .paused)
        XCTAssertEqual(pendingTimer.accumulatedSeconds, 600, accuracy: 0.001)
        XCTAssertEqual(try Data(contentsOf: storeURL), beforeLock)

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: tempDirectory.path
        )
        var unexpectedPrompt = false
        let retried = WeeklyTerminationGuard.prepareForTermination(
            store: store,
            at: dateTime(2026, 1, 7, 9, 15),
            monotonicNow: 900
        ) { _ in
            unexpectedPrompt = true
            return .cancel
        }
        XCTAssertEqual(retried, .readyToTerminate)
        XCTAssertFalse(unexpectedPrompt)
        XCTAssertFalse(store.hasPendingTimerSave)
        let reloaded = makeStore { self.date(2026, 1, 7, hour: 10) }
        let savedTimer = try XCTUnwrap(reloaded.occurrence(id: occurrence.id)?.timer)
        XCTAssertEqual(savedTimer.state, .paused)
        XCTAssertEqual(savedTimer.accumulatedSeconds, 600, accuracy: 0.001)

        // Explicit discard is the only path that leaves pending data unsaved.
        XCTAssertTrue(store.cancelTimer(id: occurrence.id))
        XCTAssertTrue(store.startTimer(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 10, 0),
            monotonicNow: 1000
        ))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: tempDirectory.path
        )
        var discardPrompts = 0
        let discarded = WeeklyTerminationGuard.prepareForTermination(
            store: store,
            at: dateTime(2026, 1, 7, 10, 5),
            monotonicNow: 1300
        ) { _ in
            discardPrompts += 1
            return .discard
        }
        XCTAssertEqual(discarded, .readyToTerminate)
        XCTAssertEqual(discardPrompts, 1)
        XCTAssertTrue(store.hasPendingTimerSave)
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.timer?.state, .paused)
        XCTAssertEqual(
            store.occurrence(id: occurrence.id)?.timer?.accumulatedSeconds ?? -1,
            300,
            accuracy: 0.001
        )
    }

    func testTaskTimerCheckpointRecoversConfirmedProgressAfterCrash() throws {
        var wall = dateTime(2026, 1, 7, 9, 0)
        var monotonic: TimeInterval = 1000
        let store = makeStore { wall }
        let today = LocalDate(year: 2026, month: 1, day: 7)
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "检查点恢复",
            categoryId: TaskCategory.researchID,
            startMinute: 9 * 60,
            durationMinutes: 60
        ))
        XCTAssertTrue(store.startTimer(id: occurrence.id, at: wall, monotonicNow: monotonic))
        let afterStart = try Data(contentsOf: storeURL)

        // Ticker-frequency calls before 30s do not write to disk.
        monotonic += 29
        wall = dateTime(2026, 1, 7, 9, 0, 29)
        XCTAssertFalse(store.checkpointActiveTimerIfNeeded(
            interval: 30,
            at: wall,
            monotonicNow: monotonic
        ))
        XCTAssertEqual(try Data(contentsOf: storeURL), afterStart)
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.timer?.accumulatedSeconds ?? -1, 0, accuracy: 0.001)

        // First checkpoint confirms 30 seconds while remaining running.
        monotonic += 1
        wall = dateTime(2026, 1, 7, 9, 0, 30)
        XCTAssertTrue(store.checkpointActiveTimerIfNeeded(
            interval: 30,
            at: wall,
            monotonicNow: monotonic
        ))
        let firstCheckpoint = try XCTUnwrap(store.occurrence(id: occurrence.id)?.timer)
        XCTAssertEqual(firstCheckpoint.state, .running)
        XCTAssertEqual(firstCheckpoint.accumulatedSeconds, 30, accuracy: 0.001)
        XCTAssertNotNil(firstCheckpoint.checkpointedAt)

        // Later checkpoint adds only the new segment, never the old one again.
        monotonic += 300
        wall = dateTime(2026, 1, 7, 9, 5, 30)
        XCTAssertTrue(store.checkpointActiveTimerIfNeeded(
            interval: 30,
            at: wall,
            monotonicNow: monotonic
        ))
        let secondCheckpoint = try XCTUnwrap(store.occurrence(id: occurrence.id)?.timer)
        XCTAssertEqual(secondCheckpoint.accumulatedSeconds, 330, accuracy: 0.001)

        // Simulate an abnormal exit: the file still says running. Recovery
        // keeps the last checkpoint (5m30s), drops the unconfirmed offline
        // segment, and stays paused until the user explicitly resumes.
        let recovered = makeStore { self.dateTime(2026, 1, 7, 11, 0) }
        let notice = try XCTUnwrap(recovered.timerRecoveryNotice)
        XCTAssertEqual(notice.confirmedSeconds, 330, accuracy: 0.001)
        let recoveredTimer = try XCTUnwrap(recovered.occurrence(id: occurrence.id)?.timer)
        XCTAssertEqual(recoveredTimer.state, .paused)
        XCTAssertNil(recoveredTimer.segmentStartedAt)
        XCTAssertTrue(recoveredTimer.needsRecoveryConfirmation)
        XCTAssertEqual(recoveredTimer.accumulatedSeconds, 330, accuracy: 0.001)
        XCTAssertFalse(recovered.resumeTimer(id: occurrence.id, at: dateTime(2026, 1, 7, 11, 1)))
        XCTAssertTrue(recovered.lastTimerError?.contains("恢复") == true)

        XCTAssertTrue(recovered.confirmTimerRecovery())
        XCTAssertTrue(recovered.resumeTimer(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 11, 5),
            monotonicNow: 5000
        ))
        XCTAssertTrue(recovered.completeTimedTask(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 11, 10),
            monotonicNow: 5270
        ))
        let record = try XCTUnwrap(recovered.occurrence(id: occurrence.id)?.execution)
        // 330s checkpoint + 270s manual resume = 600s; offline 09:05:30–11:05 excluded.
        XCTAssertEqual(record.effectiveSeconds, 600, accuracy: 0.001)
        XCTAssertEqual(record.effectiveMinutes, 10)
        XCTAssertEqual(record.actualStartedAt, dateTime(2026, 1, 7, 9, 0))
        XCTAssertEqual(record.actualCompletedAt, dateTime(2026, 1, 7, 11, 10))
        XCTAssertEqual(recovered.occurrence(id: occurrence.id)?.actualMinutes, 10)
    }

    func testTaskTimerMonotonicClockIgnoresSystemClockAdjustments() throws {
        var wall = dateTime(2026, 1, 7, 9, 0)
        let store = makeStore { wall }
        let today = LocalDate(year: 2026, month: 1, day: 7)
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "时钟调整",
            categoryId: TaskCategory.readingID,
            startMinute: 9 * 60,
            durationMinutes: 60
        ))
        XCTAssertTrue(store.startTimer(id: occurrence.id, at: wall, monotonicNow: 100))

        // Wall clock jumps forward one hour; only 60 monotonic seconds elapsed.
        wall = dateTime(2026, 1, 7, 10, 0)
        let afterForwardJump = try XCTUnwrap(store.timerStatus(
            forOccurrenceId: occurrence.id,
            at: wall,
            monotonicNow: 160
        ))
        XCTAssertEqual(afterForwardJump.activeSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(afterForwardJump.remainingSeconds, 60 * 60 - 60, accuracy: 0.001)
        XCTAssertFalse(afterForwardJump.isOvertime)

        // Pause, jump the wall clock backwards, then resume. Effective and
        // paused durations both follow the monotonic clock.
        XCTAssertTrue(store.pauseTimer(id: occurrence.id, at: wall, monotonicNow: 160))
        wall = dateTime(2026, 1, 7, 8, 0)
        let pausedStatus = try XCTUnwrap(store.timerStatus(
            forOccurrenceId: occurrence.id,
            at: wall,
            monotonicNow: 200
        ))
        XCTAssertEqual(pausedStatus.activeSeconds, 60, accuracy: 0.001)
        XCTAssertTrue(store.resumeTimer(id: occurrence.id, at: wall, monotonicNow: 200))

        // Wall clock jumps forward again; 50 more monotonic seconds count.
        wall = dateTime(2026, 1, 7, 11, 0)
        let beforeComplete = try XCTUnwrap(store.timerStatus(
            forOccurrenceId: occurrence.id,
            at: wall,
            monotonicNow: 250
        ))
        XCTAssertEqual(beforeComplete.activeSeconds, 110, accuracy: 0.001)
        XCTAssertTrue(store.completeTimedTask(id: occurrence.id, at: wall, monotonicNow: 250))
        let record = try XCTUnwrap(store.occurrence(id: occurrence.id)?.execution)
        XCTAssertEqual(record.effectiveSeconds, 110, accuracy: 0.001)
        XCTAssertEqual(record.pausedSeconds, 40, accuracy: 0.001)
        XCTAssertEqual(record.actualStartedAt, dateTime(2026, 1, 7, 9, 0))
        XCTAssertEqual(record.actualCompletedAt, dateTime(2026, 1, 7, 11, 0))
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.actualMinutes, 2)
    }

    func testTaskTimerLivePausedDurationMatchesFinalAcrossClockJumps() throws {
        var wall = dateTime(2026, 1, 7, 9, 0)
        let store = makeStore { wall }
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: LocalDate(year: 2026, month: 1, day: 7),
            title: "暂停时长统一",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 9 * 60,
            durationMinutes: 30
        ))
        XCTAssertTrue(store.startTimer(id: occurrence.id, at: wall, monotonicNow: 100))
        wall = dateTime(2026, 1, 7, 10, 0)
        let running = try XCTUnwrap(store.timerStatus(
            forOccurrenceId: occurrence.id,
            at: wall,
            monotonicNow: 160
        ))
        XCTAssertEqual(running.activeSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(running.pausedSeconds, 0, accuracy: 0.001)

        // Pause, then jump the wall clock backwards. Live paused duration and
        // the final execution record must both use the same monotonic pause.
        XCTAssertTrue(store.pauseTimer(id: occurrence.id, at: wall, monotonicNow: 160))
        wall = dateTime(2026, 1, 7, 8, 0)
        let paused = try XCTUnwrap(store.timerStatus(
            forOccurrenceId: occurrence.id,
            at: wall,
            monotonicNow: 230
        ))
        XCTAssertEqual(paused.activeSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(paused.pausedSeconds, 70, accuracy: 0.001)
        XCTAssertTrue(store.completeTimedTask(id: occurrence.id, at: wall, monotonicNow: 230))
        let record = try XCTUnwrap(store.occurrence(id: occurrence.id)?.execution)
        XCTAssertEqual(record.effectiveSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(record.pausedSeconds, 70, accuracy: 0.001)
        XCTAssertEqual(record.pausedSeconds, paused.pausedSeconds, accuracy: 0.001)
        XCTAssertEqual(record.effectiveSeconds, paused.activeSeconds, accuracy: 0.001)
    }

    func testTaskTimerSleepWakePausedDurationAndResume() throws {
        var wall = dateTime(2026, 1, 7, 23, 50)
        let store = makeStore { wall }
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: LocalDate(year: 2026, month: 1, day: 7),
            title: "休眠暂停",
            categoryId: TaskCategory.researchID,
            startMinute: 23 * 60 + 50,
            durationMinutes: 30
        ))
        XCTAssertTrue(store.startTimer(id: occurrence.id, at: wall, monotonicNow: 1000))

        // One minute of focus, then the system sleeps: lifecycle pause saves it.
        wall = dateTime(2026, 1, 7, 23, 51)
        XCTAssertTrue(store.pauseActiveTimerForLifecycle(at: wall, monotonicNow: 1060))
        let sleepPaused = try XCTUnwrap(store.occurrence(id: occurrence.id)?.timer)
        XCTAssertEqual(sleepPaused.state, .paused)
        XCTAssertEqual(sleepPaused.accumulatedSeconds, 60, accuracy: 0.001)

        // Eight hours asleep. The continuous monotonic clock advances while
        // paused, so live paused time includes the sleep interval.
        wall = dateTime(2026, 1, 8, 7, 51)
        let wakeMonotonic = TimeInterval(1060 + 8 * 3600)
        let atWake = try XCTUnwrap(store.timerStatus(
            forOccurrenceId: occurrence.id,
            at: wall,
            monotonicNow: wakeMonotonic
        ))
        XCTAssertEqual(atWake.activeSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(atWake.pausedSeconds, 8 * 3600, accuracy: 0.001)
        XCTAssertEqual(atWake.state, .paused)

        // Only an explicit resume starts a new segment; wall dates crossed
        // midnight without resetting the first actual start.
        XCTAssertTrue(store.resumeTimer(id: occurrence.id, at: wall, monotonicNow: wakeMonotonic))
        let resumeStart = try XCTUnwrap(store.occurrence(id: occurrence.id)?.timer)
        XCTAssertEqual(resumeStart.startedAt, dateTime(2026, 1, 7, 23, 50))
        wall = dateTime(2026, 1, 8, 8, 21)
        let wakeMonotonicEnd = wakeMonotonic + 30 * 60
        let beforeComplete = try XCTUnwrap(store.timerStatus(
            forOccurrenceId: occurrence.id,
            at: wall,
            monotonicNow: wakeMonotonicEnd
        ))
        XCTAssertEqual(beforeComplete.activeSeconds, 31 * 60, accuracy: 0.001)
        XCTAssertEqual(beforeComplete.pausedSeconds, 8 * 3600, accuracy: 0.001)

        XCTAssertTrue(store.completeTimedTask(
            id: occurrence.id,
            at: wall,
            monotonicNow: wakeMonotonicEnd
        ))
        let record = try XCTUnwrap(store.occurrence(id: occurrence.id)?.execution)
        XCTAssertEqual(record.effectiveSeconds, 31 * 60, accuracy: 0.001)
        XCTAssertEqual(record.pausedSeconds, 8 * 3600, accuracy: 0.001)
        XCTAssertEqual(record.actualStartedAt, dateTime(2026, 1, 7, 23, 50))
        XCTAssertEqual(record.actualCompletedAt, dateTime(2026, 1, 8, 8, 21))
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.actualMinutes, 31)
    }

    func testTaskTimerRecoveryPausedDurationMatchesFinal() throws {
        var wall = dateTime(2026, 1, 7, 9, 0)
        let store = makeStore { wall }
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: LocalDate(year: 2026, month: 1, day: 7),
            title: "恢复暂停时长",
            categoryId: TaskCategory.readingID,
            startMinute: 9 * 60,
            durationMinutes: 30
        ))
        XCTAssertTrue(store.startTimer(id: occurrence.id, at: wall, monotonicNow: 100))
        wall = dateTime(2026, 1, 7, 9, 1)
        XCTAssertTrue(store.pauseTimer(id: occurrence.id, at: wall, monotonicNow: 160))
        wall = dateTime(2026, 1, 7, 9, 3)
        XCTAssertTrue(store.resumeTimer(id: occurrence.id, at: wall, monotonicNow: 280))
        wall = dateTime(2026, 1, 7, 9, 4)
        XCTAssertTrue(store.checkpointActiveTimer(at: wall, monotonicNow: 340))
        let beforeCrash = try XCTUnwrap(store.occurrence(id: occurrence.id)?.timer)
        XCTAssertEqual(beforeCrash.accumulatedSeconds, 120, accuracy: 0.001)
        XCTAssertEqual(beforeCrash.accumulatedPausedSeconds, 120, accuracy: 0.001)

        // Crash while running. Recovery freezes at the checkpoint and pauses
        // from the recovery load time; only later confirmed pauses count.
        let recovered = makeStore { self.dateTime(2026, 1, 7, 11, 0) }
        XCTAssertNotNil(recovered.timerRecoveryNotice)
        wall = dateTime(2026, 1, 7, 11, 5)
        let recoveredLive = try XCTUnwrap(recovered.timerStatus(
            forOccurrenceId: occurrence.id,
            at: wall,
            monotonicNow: 9000
        ))
        XCTAssertEqual(recoveredLive.activeSeconds, 120, accuracy: 0.001)
        // 120s confirmed before crash + 5m paused after recovery load.
        XCTAssertEqual(recoveredLive.pausedSeconds, 420, accuracy: 0.001)

        XCTAssertTrue(recovered.confirmTimerRecovery())
        XCTAssertTrue(recovered.resumeTimer(id: occurrence.id, at: wall, monotonicNow: 5000))
        wall = dateTime(2026, 1, 7, 11, 7)
        let resumedLive = try XCTUnwrap(recovered.timerStatus(
            forOccurrenceId: occurrence.id,
            at: wall,
            monotonicNow: 5120
        ))
        XCTAssertEqual(resumedLive.activeSeconds, 240, accuracy: 0.001)
        XCTAssertEqual(resumedLive.pausedSeconds, 420, accuracy: 0.001)
        XCTAssertTrue(recovered.completeTimedTask(id: occurrence.id, at: wall, monotonicNow: 5120))
        let record = try XCTUnwrap(recovered.occurrence(id: occurrence.id)?.execution)
        XCTAssertEqual(record.effectiveSeconds, resumedLive.activeSeconds, accuracy: 0.001)
        XCTAssertEqual(record.pausedSeconds, resumedLive.pausedSeconds, accuracy: 0.001)
        XCTAssertEqual(record.effectiveSeconds, 240, accuracy: 0.001)
        XCTAssertEqual(record.pausedSeconds, 420, accuracy: 0.001)
        XCTAssertEqual(record.actualStartedAt, dateTime(2026, 1, 7, 9, 0))
        XCTAssertEqual(recovered.occurrence(id: occurrence.id)?.actualMinutes, 4)
    }

    func testTaskTimerLegacyMismatchedOrClearedActualMinutesPreserveHistory() throws {
        var tick = date(2026, 1, 7, hour: 9)
        let writer = makeStore { tick }
        let today = LocalDate(year: 2026, month: 1, day: 7)
        let lowerTotal = try XCTUnwrap(writer.addOneOff(
            date: today,
            title: "旧版低于计时",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 9 * 60,
            durationMinutes: 30
        ))
        let clearedTotal = try XCTUnwrap(writer.addOneOff(
            date: today,
            title: "旧版手动清空",
            categoryId: TaskCategory.readingID,
            startMinute: 10 * 60,
            durationMinutes: 20
        ))
        XCTAssertTrue(writer.startTimer(
            id: lowerTotal.id,
            at: dateTime(2026, 1, 7, 9, 0),
            monotonicNow: 0
        ))
        XCTAssertTrue(writer.completeTimedTask(
            id: lowerTotal.id,
            at: dateTime(2026, 1, 7, 9, 30),
            monotonicNow: 1800
        ))
        XCTAssertTrue(writer.startTimer(
            id: clearedTotal.id,
            at: dateTime(2026, 1, 7, 10, 0),
            monotonicNow: 2000
        ))
        XCTAssertTrue(writer.completeTimedTask(
            id: clearedTotal.id,
            at: dateTime(2026, 1, 7, 10, 20),
            monotonicNow: 3200
        ))

        // Rewrite to the legacy shape. A's actualMinutes is smaller than its
        // 30-minute execution; B's actualMinutes was manually cleared (nil).
        let original = try Data(contentsOf: storeURL)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var weeks = try XCTUnwrap(root["weeks"] as? [[String: Any]])
        var occurrences = try XCTUnwrap(weeks[0]["occurrences"] as? [[String: Any]])
        for index in occurrences.indices {
            var occurrence = occurrences[index]
            occurrence.removeValue(forKey: "executions")
            occurrence.removeValue(forKey: "manualActualMinutes")
            occurrence.removeValue(forKey: "actualMinutesMigration")
            if occurrence["title"] as? String == "旧版低于计时" {
                occurrence["actualMinutes"] = 10
            } else {
                occurrence.removeValue(forKey: "actualMinutes")
            }
            occurrences[index] = occurrence
        }
        weeks[0]["occurrences"] = occurrences
        root["weeks"] = weeks
        try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys]
        ).write(to: storeURL)

        let migrated = makeStore { self.date(2026, 1, 7, hour: 12) }
        let lower = try XCTUnwrap(migrated.occurrence(id: lowerTotal.id))
        XCTAssertEqual(lower.executions.count, 1)
        XCTAssertEqual(lower.executions[0].effectiveSeconds, 1800, accuracy: 0.001)
        XCTAssertNil(lower.manualActualMinutes)
        XCTAssertEqual(lower.actualMinutes, 10)
        let lowerMigration = try XCTUnwrap(lower.actualMinutesMigration)
        XCTAssertEqual(lowerMigration.originalActualMinutes, 10)
        XCTAssertEqual(lowerMigration.includedExecutionCount, 1)

        let cleared = try XCTUnwrap(migrated.occurrence(id: clearedTotal.id))
        XCTAssertEqual(cleared.executions.count, 1)
        XCTAssertEqual(cleared.executions[0].effectiveSeconds, 1200, accuracy: 0.001)
        XCTAssertNil(cleared.manualActualMinutes)
        XCTAssertNil(cleared.actualMinutes)
        let clearedMigration = try XCTUnwrap(cleared.actualMinutesMigration)
        XCTAssertNil(clearedMigration.originalActualMinutes)
        XCTAssertEqual(clearedMigration.includedExecutionCount, 1)

        // Historical statistics are not silently changed at migration time.
        let migratedStats = migrated.dayStats(on: today)
        XCTAssertEqual(migratedStats.actualMinutes, 10)
        XCTAssertEqual(migratedStats.actualRecordedCount, 1)

        // Future timer completions add only the new raw execution seconds;
        // migrated historical executions stay in history but are not counted
        // again.
        XCTAssertTrue(migrated.toggleOccurrence(id: lowerTotal.id))
        XCTAssertTrue(migrated.startTimer(
            id: lowerTotal.id,
            at: dateTime(2026, 1, 7, 11, 0),
            monotonicNow: 4000
        ))
        XCTAssertTrue(migrated.completeTimedTask(
            id: lowerTotal.id,
            at: dateTime(2026, 1, 7, 11, 5),
            monotonicNow: 4300
        ))
        let lowerAfter = try XCTUnwrap(migrated.occurrence(id: lowerTotal.id))
        XCTAssertEqual(lowerAfter.executions.count, 2)
        XCTAssertEqual(lowerAfter.executions[0].effectiveSeconds, 1800, accuracy: 0.001)
        XCTAssertEqual(lowerAfter.actualMinutes, 15)
        XCTAssertEqual(lowerAfter.actualMinutesMigration, lowerMigration)

        // A manual entry on a cleared legacy record starts from the preserved
        // nil base, and new timing adds on top of the manual entry.
        XCTAssertTrue(migrated.setActualMinutes(id: clearedTotal.id, minutes: 7))
        XCTAssertEqual(migrated.occurrence(id: clearedTotal.id)?.actualMinutes, 7)
        XCTAssertTrue(migrated.toggleOccurrence(id: clearedTotal.id))
        XCTAssertTrue(migrated.startTimer(
            id: clearedTotal.id,
            at: dateTime(2026, 1, 7, 11, 10),
            monotonicNow: 5000
        ))
        XCTAssertTrue(migrated.completeTimedTask(
            id: clearedTotal.id,
            at: dateTime(2026, 1, 7, 11, 11),
            monotonicNow: 5060
        ))
        let clearedAfter = try XCTUnwrap(migrated.occurrence(id: clearedTotal.id))
        XCTAssertEqual(clearedAfter.executions.count, 2)
        XCTAssertEqual(clearedAfter.manualActualMinutes, 7)
        XCTAssertEqual(clearedAfter.actualMinutes, 8)
        XCTAssertEqual(clearedAfter.actualMinutesMigration, clearedMigration)

        let reloaded = makeStore { self.date(2026, 1, 7, hour: 12) }
        XCTAssertEqual(reloaded.occurrence(id: lowerTotal.id)?.actualMinutes, 15)
        XCTAssertEqual(reloaded.occurrence(id: clearedTotal.id)?.actualMinutes, 8)
        XCTAssertEqual(reloaded.occurrence(id: lowerTotal.id)?.executions.count, 2)
        XCTAssertEqual(reloaded.occurrence(id: clearedTotal.id)?.executions.count, 2)
        let finalStats = reloaded.dayStats(on: today)
        XCTAssertEqual(finalStats.actualMinutes, 23)
        XCTAssertEqual(finalStats.actualRecordedCount, 2)
    }

    func testTaskTimerStatisticsAccumulateRawSecondsBeforeRounding() throws {
        let store = makeStore { self.date(2026, 1, 7, hour: 12) }
        let today = LocalDate(year: 2026, month: 1, day: 7)
        let occurrence = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "秒数统一换算",
            categoryId: TaskCategory.readingID,
            startMinute: 9 * 60,
            durationMinutes: 1
        ))
        XCTAssertTrue(store.startTimer(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 9, 0),
            monotonicNow: 100
        ))
        XCTAssertTrue(store.completeTimedTask(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 9, 0, 30),
            monotonicNow: 130
        ))
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.executions.count, 1)
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.actualMinutes, 1)

        XCTAssertTrue(store.toggleOccurrence(id: occurrence.id))
        XCTAssertTrue(store.startTimer(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 9, 1),
            monotonicNow: 200
        ))
        XCTAssertTrue(store.completeTimedTask(
            id: occurrence.id,
            at: dateTime(2026, 1, 7, 9, 1, 30),
            monotonicNow: 230
        ))
        let twice = try XCTUnwrap(store.occurrence(id: occurrence.id))
        XCTAssertEqual(twice.executions.count, 2)
        XCTAssertEqual(twice.executions[0].effectiveSeconds, 30, accuracy: 0.001)
        XCTAssertEqual(twice.executions[1].effectiveSeconds, 30, accuracy: 0.001)
        // Each 30s record rounds to 1 minute individually, but statistics must
        // sum 60 raw seconds first and convert once: 60s = 1 minute, not 2.
        XCTAssertEqual(twice.executions[0].effectiveMinutes, 1)
        XCTAssertEqual(twice.executions[1].effectiveMinutes, 1)
        XCTAssertEqual(twice.actualMinutes, 1)
        let stats = store.dayStats(on: today)
        XCTAssertEqual(stats.actualMinutes, 1)
        XCTAssertEqual(stats.actualRecordedCount, 1)

        XCTAssertTrue(store.setActualMinutes(id: occurrence.id, minutes: 1))
        XCTAssertEqual(store.occurrence(id: occurrence.id)?.actualMinutes, 2)
    }

    func testTaskStatisticsAggregateRawSecondsAcrossTasksAndCategories() throws {
        let store = makeStore { self.date(2026, 1, 7, hour: 12) }
        let today = LocalDate(year: 2026, month: 1, day: 7)
        let readingOne = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "阅读一",
            categoryId: TaskCategory.readingID,
            startMinute: 9 * 60,
            durationMinutes: 1
        ))
        let readingTwo = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "阅读二",
            categoryId: TaskCategory.readingID,
            startMinute: 9 * 60 + 10,
            durationMinutes: 1
        ))
        let job = try XCTUnwrap(store.addOneOff(
            date: today,
            title: "求职一",
            categoryId: TaskCategory.jobSearchID,
            startMinute: 9 * 60 + 20,
            durationMinutes: 1
        ))

        func completeThirtySeconds(_ id: UUID, minuteOffset: Int, monotonic: TimeInterval) {
            let start = dateTime(2026, 1, 7, 9, minuteOffset)
            XCTAssertTrue(store.startTimer(id: id, at: start, monotonicNow: monotonic))
            XCTAssertTrue(store.completeTimedTask(
                id: id,
                at: start.addingTimeInterval(30),
                monotonicNow: monotonic + 30
            ))
        }
        completeThirtySeconds(readingOne.id, minuteOffset: 0, monotonic: 100)
        completeThirtySeconds(readingTwo.id, minuteOffset: 2, monotonic: 200)
        completeThirtySeconds(job.id, minuteOffset: 4, monotonic: 300)

        // Each task's cached value rounds 30s up to 1 minute.
        XCTAssertEqual(store.occurrence(id: readingOne.id)?.actualMinutes, 1)
        XCTAssertEqual(store.occurrence(id: readingTwo.id)?.actualMinutes, 1)
        XCTAssertEqual(store.occurrence(id: job.id)?.actualMinutes, 1)

        // Daily and weekly statistics first aggregate 90 raw seconds, then
        // convert once: 90s -> 2 minutes, not 1 + 1 + 1 = 3.
        let day = store.dayStats(on: today)
        XCTAssertEqual(day.actualMinutes, 2)
        XCTAssertEqual(day.actualRecordedCount, 3)
        let week = store.weekStats(weekStarting: LocalDate(year: 2026, month: 1, day: 5))
        XCTAssertEqual(week.actualMinutes, 2)
        XCTAssertEqual(week.actualRecordedCount, 3)
        XCTAssertEqual(week.dayStats(on: today).actualMinutes, 2)

        // Category statistics also aggregate across tasks in that category:
        // two reading tasks = 60 raw seconds -> 1 minute, job = 30s -> 1 minute.
        let reading = try XCTUnwrap(week.categoryDurations.first {
            $0.categoryId == TaskCategory.readingID
        })
        XCTAssertEqual(reading.actualMinutes, 1)
        XCTAssertEqual(reading.actualRecordedCount, 2)
        let jobCategory = try XCTUnwrap(week.categoryDurations.first {
            $0.categoryId == TaskCategory.jobSearchID
        })
        XCTAssertEqual(jobCategory.actualMinutes, 1)
        XCTAssertEqual(jobCategory.actualRecordedCount, 1)
    }

    func testTerminationDialogOnlyExplicitThirdButtonDiscards() {
        XCTAssertEqual(WeeklyTerminationSaveChoice(alertButtonIndex: 0), .retry)
        XCTAssertEqual(WeeklyTerminationSaveChoice(alertButtonIndex: 1), .cancel)
        XCTAssertEqual(WeeklyTerminationSaveChoice(alertButtonIndex: 2), .discard)
        XCTAssertEqual(WeeklyTerminationSaveChoice(alertButtonIndex: 3), .cancel)
        XCTAssertEqual(WeeklyTerminationSaveChoice(alertButtonIndex: -1), .cancel)
        XCTAssertEqual(WeeklyTerminationSaveChoice(alertButtonIndex: 999), .cancel)
    }

    func testLegacyOccurrenceWithoutTimerFieldsStillLoads() throws {
        let json = """
        {
          "version": 1,
          "categories": [{"id":"00000000-0000-4000-8000-000000000007","name":"其他","colorHex":"#6B7280"}],
          "templates": [],
          "weeks": [
            {
              "weekStart": "2026-01-05",
              "generatedAt": "2026-01-05T08:00:00Z",
              "occurrences": [
                {
                  "id": "11111111-1111-4111-8111-111111111111",
                  "date": "2026-01-07",
                  "title": "旧版任务",
                  "categoryId": "00000000-0000-4000-8000-000000000007",
                  "durationMinutes": 30,
                  "isDone": false,
                  "createdAt": "2026-01-05T08:00:00Z"
                }
              ],
              "review": null
            }
          ]
        }
        """
        try Data(json.utf8).write(to: storeURL)
        let store = makeStore { self.date(2026, 1, 7) }
        XCTAssertNil(store.lastLoadIssue)
        let occurrence = try XCTUnwrap(store.occurrences(on: LocalDate(year: 2026, month: 1, day: 7)).first)
        XCTAssertEqual(occurrence.title, "旧版任务")
        XCTAssertNil(occurrence.timer)
        XCTAssertNil(occurrence.execution)
        XCTAssertNil(store.activeTimerOccurrence())
        XCTAssertNil(store.timerRecoveryNotice)
    }
}
