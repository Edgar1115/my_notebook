import XCTest
@testable import DeskTodoCore

final class TodoStoreTests: XCTestCase {
    private var tempDirectory: URL!
    private var storeURL: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeskTodoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        storeURL = tempDirectory.appendingPathComponent("todos.json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    private func makeStore(now: @escaping () -> Date = Date.init) -> TodoStore {
        TodoStore(fileURL: storeURL, now: now)
    }

    func testMissingFileLoadsEmpty() {
        let store = makeStore()
        store.load()
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNil(store.lastLoadIssue)
        XCTAssertEqual(store.totalCount, 0)
    }

    func testAddTrimsWhitespaceAndInsertsNewestFirst() {
        var tick = Date(timeIntervalSince1970: 1_000)
        let store = makeStore { tick }
        store.load()

        let first = store.add(title: "  买咖啡豆  ")
        tick = Date(timeIntervalSince1970: 2_000)
        let second = store.add(title: "写\n周报")
        tick = Date(timeIntervalSince1970: 3_000)
        XCTAssertNil(store.add(title: "   \n\t "))
        XCTAssertNil(store.add(title: ""))

        XCTAssertEqual(store.items.map(\.title), ["写 周报", "买咖啡豆"])
        XCTAssertEqual(store.items.first?.id, second?.id)
        XCTAssertEqual(store.items.last?.id, first?.id)
        XCTAssertEqual(store.pendingCount, 2)
        XCTAssertEqual(store.completedCount, 0)
        XCTAssertFalse(store.items[0].isDone)
        XCTAssertNil(store.items[0].completedAt)
    }

    func testToggleMovesBetweenSectionsAndKeepsOrder() {
        var tick = Date(timeIntervalSince1970: 1_000)
        let store = makeStore { tick }
        store.load()

        let a = store.add(title: "A")!
        tick = Date(timeIntervalSince1970: 2_000)
        let b = store.add(title: "B")!
        tick = Date(timeIntervalSince1970: 3_000)
        let c = store.add(title: "C")!

        // Pending is newest first: C, B, A.
        XCTAssertEqual(store.pending.map(\.title), ["C", "B", "A"])

        tick = Date(timeIntervalSince1970: 10_000)
        XCTAssertTrue(store.toggle(id: b.id))
        XCTAssertEqual(store.pending.map(\.title), ["C", "A"])
        XCTAssertEqual(store.completed.map(\.title), ["B"])
        XCTAssertEqual(store.completed.first?.completedAt, Date(timeIntervalSince1970: 10_000))

        // Completing A later puts it above B in the completed section.
        tick = Date(timeIntervalSince1970: 20_000)
        XCTAssertTrue(store.toggle(id: a.id))
        XCTAssertEqual(store.completed.map(\.title), ["A", "B"])

        // Un-completing B returns it to its original slot in the stored list
        // (C, B, A), so among pending tasks it sits between C and A.
        tick = Date(timeIntervalSince1970: 30_000)
        XCTAssertTrue(store.toggle(id: b.id))
        XCTAssertEqual(store.pending.map(\.title), ["C", "B"])
        XCTAssertNil(store.items.first(where: { $0.id == b.id })?.completedAt)
        XCTAssertEqual(store.completed.map(\.title), ["A"])
        XCTAssertEqual(store.items.first(where: { $0.id == c.id })?.isDone, false)
        XCTAssertFalse(store.toggle(id: UUID()))
    }

    func testUpdateTitleRejectsBlankMissingAndUnchanged() {
        let store = makeStore()
        store.load()
        let item = store.add(title: "旧标题")!

        XCTAssertFalse(store.updateTitle(id: item.id, title: " \n "))
        XCTAssertEqual(store.items.first?.title, "旧标题")
        XCTAssertFalse(store.updateTitle(id: UUID(), title: "新标题"))
        XCTAssertTrue(store.updateTitle(id: item.id, title: "  新\n 标题  "))
        XCTAssertEqual(store.items.first?.title, "新 标题")
    }

    func testDeleteAndClearCompleted() {
        let store = makeStore()
        store.load()
        let a = store.add(title: "A")!
        let b = store.add(title: "B")!
        let c = store.add(title: "C")!

        XCTAssertTrue(store.toggle(id: b.id))
        XCTAssertTrue(store.delete(id: a.id))
        XCTAssertFalse(store.delete(id: a.id))
        XCTAssertEqual(store.items.map(\.title), ["C", "B"])

        XCTAssertEqual(store.clearCompleted(), 1)
        XCTAssertEqual(store.items.map(\.title), ["C"])
        XCTAssertEqual(store.clearCompleted(), 0)
        XCTAssertEqual(store.items.first?.id, c.id)
    }

    func testPersistenceRoundTrip() throws {
        var tick = Date(timeIntervalSince1970: 1_700_000_000.123)
        let store = makeStore { tick }
        store.load()
        let a = store.add(title: "第一条")!
        tick = Date(timeIntervalSince1970: 1_700_000_100.456)
        let b = store.add(title: "第二条 / with slash")!
        tick = Date(timeIntervalSince1970: 1_700_000_200.789)
        store.toggle(id: b.id)

        let raw = try Data(contentsOf: storeURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertEqual((json["items"] as? [[String: Any]])?.count, 2)
        let attrs = try FileManager.default.attributesOfItem(atPath: storeURL.path)
        let permissions = try XCTUnwrap(attrs[.posixPermissions] as? NSNumber)
        XCTAssertEqual(permissions.intValue & 0o777, 0o600)

        let reloaded = makeStore()
        reloaded.load()
        XCTAssertNil(reloaded.lastLoadIssue)
        XCTAssertEqual(reloaded.items.map(\.id), [b.id, a.id])
        XCTAssertEqual(reloaded.pending.map(\.title), ["第一条"])
        XCTAssertEqual(reloaded.completed.map(\.title), ["第二条 / with slash"])
        XCTAssertEqual(
            reloaded.completed.first?.completedAt?.timeIntervalSince1970 ?? 0,
            1_700_000_200.789,
            accuracy: 0.002
        )
        XCTAssertEqual(reloaded.pending.first?.createdAt, a.createdAt)
    }

    func testLoadNormalizesLegacyWhitespaceAndBackfillsCompletionDate() throws {
        let iso = ISO8601DateFormatter()
        let created = iso.string(from: Date(timeIntervalSince1970: 1_000))
        let payload: [String: Any] = [
            "version": 1,
            "items": [
                [
                    "id": UUID().uuidString,
                    "title": "  多余\n空白  ",
                    "isDone": true,
                    "createdAt": created
                ],
                [
                    "id": UUID().uuidString,
                    "title": "   ",
                    "isDone": false,
                    "createdAt": created
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        try data.write(to: storeURL)

        let store = makeStore()
        store.load()
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items.first?.title, "多余 空白")
        XCTAssertEqual(store.items.first?.completedAt, Date(timeIntervalSince1970: 1_000))
    }

    func testCorruptFileIsBackedUpAndReported() throws {
        let garbage = Data("{ not valid json".utf8)
        try garbage.write(to: storeURL)

        var errors: [String] = []
        let store = makeStore()
        store.onError = { errors.append($0) }
        store.load()

        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNotNil(store.lastLoadIssue)
        XCTAssertEqual(errors.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path))
        let files = try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path)
        let backup = try XCTUnwrap(files.first(where: { $0.contains(".corrupt-") }))
        XCTAssertEqual(try Data(contentsOf: tempDirectory.appendingPathComponent(backup)), garbage)

        // The store remains usable after recovering from corruption.
        XCTAssertNotNil(store.add(title: "恢复后新增"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeURL.path))
    }

    func testOnChangeFiresForMutationsOnly() {
        let store = makeStore()
        store.load()
        var changes = 0
        store.onChange = { changes += 1 }

        let item = store.add(title: "A")!
        XCTAssertEqual(changes, 1)
        XCTAssertNil(store.add(title: " "))
        XCTAssertEqual(changes, 1)
        store.toggle(id: item.id)
        XCTAssertEqual(changes, 2)
        XCTAssertFalse(store.updateTitle(id: item.id, title: "A"))
        XCTAssertEqual(changes, 2)
        XCTAssertTrue(store.updateTitle(id: item.id, title: "B"))
        XCTAssertEqual(changes, 3)
        store.clearCompleted()
        XCTAssertEqual(changes, 4)
        store.clearCompleted()
        XCTAssertEqual(changes, 4)
    }

    func testNormalizeTitle() {
        XCTAssertEqual(TodoStore.normalizeTitle("  a \n\t b  "), "a b")
        XCTAssertEqual(TodoStore.normalizeTitle("中文\u{3000}全角空格"), "中文 全角空格")
        XCTAssertEqual(TodoStore.normalizeTitle("\n \t"), "")
    }
}
