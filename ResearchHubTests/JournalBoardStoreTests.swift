// 日記月／週檢視改檔案的部分：清單檔 `.hub/plan-items.json`、一天日記的整理、打勾與收回。
import XCTest
@testable import ResearchHub
@testable import HubCore
@testable import HubStore

@MainActor
final class JournalBoardStoreTests: XCTestCase {
    private let calendar = Calendar.current

    private func at(_ h: Int, _ m: Int = 0, day: Int = 17) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }

    private func event(_ title: String, _ start: Date, _ end: Date, plan: UUID? = nil) -> CalendarEvent {
        CalendarEvent(title: title, isAllDay: false, start: start, end: end, planID: plan, planTitle: plan == nil ? nil : title)
    }

    // MARK: - 清單檔

    private func makeItems(_ root: URL) -> PlanItemStore {
        let store = PlanItemStore(librarySync: LibrarySync())
        store.configure(rootURL: root)
        return store
    }

    func testItemsSurviveReload() throws {
        let root = try TestFixtures.makeTempDir()
        let store = makeItems(root)
        let added = store.add(titles: ["proposal", "讀 CFT"])
        store.setIcon(.custom("🧪"), itemID: added[0].id, name: "proposal")
        store.setIcon(.symbol(.home), itemID: nil, name: "倒垃圾")
        XCTAssertNotEqual(added[0].colorHex, added[1].colorHex)

        let file = makeItems(root).file
        XCTAssertEqual(file.items.map(\.title), ["proposal", "讀 CFT"])
        XCTAssertEqual(file.items[0].icon, "🧪")
        XCTAssertEqual(file.icons["倒垃圾"], "home")
    }

    func testOpeningALibraryDoesNotCreateTheFile() throws {
        let root = try TestFixtures.makeTempDir()
        _ = makeItems(root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".hub/plan-items.json").path))
    }

    func testBrokenFileIsNeverOverwritten() throws {
        let root = try TestFixtures.makeTempDir()
        let url = root.appendingPathComponent(".hub/plan-items.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{ 壞掉".write(to: url, atomically: true, encoding: .utf8)
        makeItems(root).add(titles: ["x"])
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{ 壞掉")
    }

    func testReturnAndRescheduleCountsRedo() throws {
        let store = makeItems(try TestFixtures.makeTempDir())
        let item = store.add(titles: ["proposal"])[0]
        let missed = UUID()
        store.markReturned([missed], itemID: item.id)
        store.markReturned([missed], itemID: item.id)
        XCTAssertEqual(store.file.item(item.id)?.redo, 1, "同一段退兩次只算一次")
        store.consumeRedo(item.id)
        XCTAssertEqual(store.file.item(item.id)?.redo, 0)
        XCTAssertEqual(store.file.returned, [missed])
    }

    func testRemovedPlanStaysOffTheListUntilUsedAgain() throws {
        let store = makeItems(try TestFixtures.makeTempDir())
        let id = UUID()
        store.adopt(id: id, title: "期中考", colorHex: nil)
        store.remove(id, title: "期中考")
        XCTAssertNil(store.file.item(id))
        XCTAssertEqual(store.file.hidden, [id, PlanListRow.journalID("期中考")], "日記裡同名的待辦也一起")
        store.adopt(id: id, title: "期中考", colorHex: nil)
        XCTAssertTrue(store.file.hidden.isEmpty)
    }

    // MARK: - 一天的日記

    private let twoSessions = """
    - [x] 09:00–11:00 proposal @est(2h)

    - [ ] 14:00–16:00 proposal @est(2h)

    ---

    - [ ] 買菜
    - [x] 回信
    """

    func testSameTitleTwiceIsMatchedByTime() {
        let digest = JournalDayDigest(text: twoSessions)
        let morning = event("proposal", at(9), at(11)), afternoon = event("proposal", at(14), at(16))
        XCTAssertEqual(digest.status(of: morning, now: at(20)), .done)
        XCTAssertEqual(digest.status(of: afternoon, now: at(20)), .missed)
        XCTAssertEqual(digest.status(of: afternoon, now: at(12)), .upcoming)
        XCTAssertEqual(digest.status(of: event("家教", at(9), at(10)), now: at(20)), .past, "日記沒有這一行：看不出有沒有做")
    }

    func testLoggedPomodorosBelongToTheMatchingLine() {
        let digest = JournalDayDigest(text: "- [ ] 09:00–11:00 proposal @pomo(2)\n- [ ] 14:00–16:00 proposal\n")
        XCTAssertTrue(digest.hasLoggedPomodoros(event("proposal", at(9), at(11))))
        XCTAssertFalse(digest.hasLoggedPomodoros(event("proposal", at(14), at(16))))
        XCTAssertFalse(digest.hasLoggedPomodoros(event("家教", at(9), at(10))))
    }

    private func stretches(_ spans: [(Date, Date)], now: Date) -> [DateInterval] {
        focusStretches(spans.map { FocusSpan(start: $0.0, end: $0.1, live: false) }, from: at(10), to: at(12, 30), now: now)
    }

    func testFocusStretchesFollowWhatHappenedMidway() {
        XCTAssertEqual(stretches([(at(10, 45), at(11, 30))], now: at(11, 30)), [DateInterval(start: at(10, 45), end: at(11, 30))],
                       "中途才開始：前面沒有")
        XCTAssertEqual(stretches([(at(10), at(10, 48))], now: at(11, 30)), [DateInterval(start: at(10), end: at(10, 48))],
                       "中途停下來：停下之後沒有")
        XCTAssertEqual(stretches([(at(10), at(10, 40)), (at(10, 50), at(11, 30))], now: at(11, 30)),
                       [DateInterval(start: at(10), end: at(11, 30))], "休息 10 分鐘不切開")
        XCTAssertEqual(stretches([(at(10), at(10, 40)), (at(11), at(11, 30))], now: at(11, 30)).count, 2, "休息 20 分鐘就分兩段")
    }

    @MainActor
    func testUncheckedPastSessionIsDashedEvenWithFocus() {
        let morning = event("proposal", at(9), at(11))
        let focus = [DateInterval(start: at(9), end: at(10))]
        func style(_ status: PlanSessionStatus) -> SessionStyle {
            SessionStyle(event: morning, status: status, focus: focus, items: PlanItemsFile(), tag: nil)
        }
        XCTAssertEqual(style(.upcoming).focus, focus, "還在進行：跑過的那段變淡")
        XCTAssertTrue(style(.missed).tileIsDashed)
        XCTAssertEqual(style(.missed).focus, [])
    }

    func testFocusStretchesIgnoreShortEdges() {
        XCTAssertEqual(stretches([(at(10, 3), at(10, 50))], now: at(11)), [DateInterval(start: at(10), end: at(11))],
                       "晚 3 分鐘開始、剛停 10 分鐘都不切開")
        XCTAssertEqual(stretches([(at(9), at(10, 3))], now: at(12)), [], "上一件事晚 3 分鐘收尾不算")
        XCTAssertEqual(stretches([], now: at(12)), [])
    }

    func testCheckedUntimedLineWithTheSameTitleCounts() {
        let digest = JournalDayDigest(text: "- [ ] 14:00–16:00 proposal\n- [x] proposal\n")
        XCTAssertEqual(digest.state(of: event("proposal", at(14), at(16))), .done)
    }

    func testLooseTodosListOpenOnesFirstAndSkipSessions() {
        XCTAssertEqual(JournalDayDigest(text: twoSessions).looseTodos.map(\.meta.cleanText), ["買菜", "回信"])
    }

    // MARK: - 改日記的那一行

    func testCheckingASessionTouchesOnlyItsOwnLine() {
        let updated = FileSystemStore.settingPlannedEvent(event("proposal", at(14), at(16)), done: true, in: twoSessions)
        XCTAssertEqual(updated, twoSessions.replacingOccurrences(of: "- [ ] 14:00", with: "- [x] 14:00"))
        XCTAssertEqual(FileSystemStore.settingPlannedEvent(event("proposal", at(14), at(16)), done: false, in: updated), twoSessions)
    }

    func testCheckingASessionTheDiaryDoesNotMentionAddsIt() {
        let updated = FileSystemStore.settingPlannedEvent(event("家教", at(18), at(19)), done: true, in: "今天很累\n")
        XCTAssertTrue(updated.contains("- [x] 18:00–19:00 家教"), updated)
        XCTAssertTrue(updated.contains("今天很累"))
    }

    func testRemovingASessionKeepsTheRest() throws {
        let updated = try XCTUnwrap(FileSystemStore.removingPlannedLine(for: event("proposal", at(14), at(16)), in: twoSessions))
        XCTAssertTrue(updated.contains("- [x] 09:00–11:00 proposal"))
        XCTAssertFalse(updated.contains("14:00"))
        XCTAssertTrue(updated.contains("- [ ] 買菜"))
        XCTAssertNil(FileSystemStore.removingPlannedLine(for: event("沒有的", at(1), at(2)), in: twoSessions))
    }

    func testRemovingASessionWithNotesKeepsTheNotes() throws {
        let text = "- [ ] 09:00–11:00 proposal\n  - [ ] 寫方法\n"
        let updated = try XCTUnwrap(FileSystemStore.removingPlannedLine(for: event("proposal", at(9), at(11)), in: text))
        XCTAssertTrue(updated.contains("- [ ] proposal"), updated)
        XCTAssertTrue(updated.contains("寫方法"))
    }

    func testCheckingATodoRefusesWhenTheFileMoved() throws {
        let todo = try XCTUnwrap(JournalDayDigest(text: twoSessions).looseTodos.first)
        XCTAssertEqual(FileSystemStore.settingTodo(todo, done: true, in: twoSessions),
                       twoSessions.replacingOccurrences(of: "- [ ] 買菜", with: "- [x] 買菜"))
        XCTAssertNil(FileSystemStore.settingTodo(todo, done: true, in: "- [ ] 別的\n" + twoSessions))
    }

    // MARK: - 從行事曆動一段（事件、日記、清單一起）

    private struct Board {
        let events: EventStore
        let store: FileSystemStore
        let actions: PlanBoardActions
        let root: URL

        func journal(_ day: Date) -> String {
            store.journalURL(for: day).flatMap { FileSystemStore.safeRead($0) } ?? ""
        }
    }

    private func makeBoard() throws -> Board {
        let root = try TestFixtures.makeTempDir()
        let sync = LibrarySync()
        let store = FileSystemStore(noteLinks: NoteLinkIndex(), librarySync: sync)
        store.setRoot(root)
        let events = EventStore(librarySync: sync)
        events.configure(rootURL: root)
        let items = PlanItemStore(librarySync: sync)
        items.configure(rootURL: root)
        let actions = PlanBoardActions(events: events, store: store, items: items, history: UndoHistory(),
                                       editJournal: { store.rewriteJournal(on: $0, $1) })
        return Board(events: events, store: store, actions: actions, root: root)
    }

    /// 測試用的未來日子：日記的規劃行只對今天以後生效
    private func future(_ hour: Int, plusDays: Int = 3) -> Date {
        let day = calendar.date(byAdding: .day, value: plusDays, to: calendar.startOfDay(for: .now))!
        return calendar.date(byAdding: .hour, value: hour, to: day)!
    }

    private func firstRow(_ board: Board) throws -> PlanListRow {
        try XCTUnwrap(PlanListRow.rows(file: board.actions.items.file, events: board.events.events,
                                       shown: future(0)...future(0, plusDays: 9), today: .now, isDone: { _ in false }).first)
    }

    func testPlaceMoveAndUndo() throws {
        let board = try makeBoard()
        board.actions.addItems("proposal")
        board.actions.place(try firstRow(board), start: future(9), end: future(11))
        XCTAssertTrue(board.journal(future(0)).contains("- [ ] 09:00–11:00 proposal"), board.journal(future(0)))
        XCTAssertEqual(try firstRow(board).totalMinutes, 120)

        let placed = try XCTUnwrap(board.events.events.first)
        board.actions.move(placed, start: future(13, plusDays: 4), end: future(16, plusDays: 4))
        XCTAssertFalse(board.journal(future(0)).contains("proposal"))
        XCTAssertTrue(board.journal(future(0, plusDays: 4)).contains("13:00–16:00 proposal"))
        XCTAssertEqual(try firstRow(board).totalMinutes, 180)

        board.actions.history.undo()   // 移動
        XCTAssertTrue(board.journal(future(0)).contains("09:00–11:00 proposal"))
        board.actions.history.undo()   // 放進去
        XCTAssertTrue(board.events.events.isEmpty)
        XCTAssertFalse(board.journal(future(0)).contains("proposal"))
        XCTAssertEqual(try firstRow(board).title, "proposal", "清單上還在")
    }

    private func session(_ event: CalendarEvent, _ board: Board, now: Date) -> BoardSession {
        let status = board.store.dayDigest(on: event.start).status(of: event, now: now)
        return BoardSession(event: event, style: SessionStyle(event: event, status: status, focus: [], items: board.actions.items.file, tag: nil),
                            isReturned: false)
    }

    func testReturningAnUpcomingSessionTakesItOffTheCalendar() throws {
        let board = try makeBoard()
        board.actions.addItems("proposal")
        board.actions.place(try firstRow(board), start: future(9), end: future(11))
        let placed = try XCTUnwrap(board.events.events.first)
        board.actions.returnToList([session(placed, board, now: .now)])
        XCTAssertTrue(board.events.events.isEmpty)
        XCTAssertFalse(board.journal(future(0)).contains("proposal"))
        XCTAssertEqual(try firstRow(board).totalMinutes, 0)
    }

    func testReturningAMissedSessionKeepsTheRecordAndAsksToRedo() throws {
        let board = try makeBoard()
        board.actions.addItems("proposal")
        board.actions.place(try firstRow(board), start: future(9), end: future(11))
        let placed = try XCTUnwrap(board.events.events.first)
        let missed = session(placed, board, now: future(12))
        XCTAssertEqual(missed.style.status, .missed)
        board.actions.returnToList([missed])
        XCTAssertEqual(board.events.events.count, 1, "過去的時段留著，執行率才算得到它")
        XCTAssertEqual(try firstRow(board).redo, 1)
        XCTAssertEqual(try firstRow(board).totalMinutes, 0)
    }

    // MARK: - 日記裡打的事在清單上

    private func rows(_ board: Board) -> [PlanListRow] {
        let shown = future(0)...future(0, plusDays: 9)
        let digest = { board.store.dayDigest(on: $0) }
        return PlanListRow.rows(
            file: board.actions.items.file, events: board.events.events,
            journal: .init(openTodos: BoardSnapshot.openTodos(until: shown.upperBound, now: .now, digest: digest),
                           hasLine: { digest($0.start).state(of: $0) != .absent }),
            shown: shown, today: .now, isDone: { digest($0.start).state(of: $0) == .done })
    }

    func testTodosToScheduleSkipHabitsDoneAndTimedOnes() {
        let digest = JournalDayDigest(text: """
        - [ ] 10:00–11:00 講稿
          - [ ] 找圖
        - [ ] 買菜 !high
          - [ ] 蛋
        - [ ] 運動 @every(mon)
        - [x] 寄信
        - [-] 不做了
        """)
        XCTAssertEqual(digest.todosToSchedule.map(\.meta.cleanText), ["買菜"])
    }

    func testPlacingATodoOnItsOwnDaySchedulesThatLine() throws {
        let board = try makeBoard()
        let text = "今天要記得\n\n- [ ] 買菜 !high\n  - 蛋、牛奶\n"
        board.store.rewriteJournal(on: future(0)) { _ in text }
        let row = try XCTUnwrap(rows(board).first)
        XCTAssertEqual(row.title, "買菜")

        board.actions.place(row, start: future(9), end: future(10))
        let journal = board.journal(future(0))
        XCTAssertTrue(journal.contains("- [ ] 09:00–10:00 買菜"), journal)
        XCTAssertTrue(journal.contains("!high"), journal)
        XCTAssertTrue(journal.contains("  - 蛋、牛奶"), journal)
        XCTAssertEqual(journal.components(separatedBy: "買菜").count, 2, "不會多寫一行")
        XCTAssertEqual(rows(board).map(\.totalMinutes), [60])
        XCTAssertTrue(board.actions.items.file.items.isEmpty, "不用收進清單檔")

        board.actions.history.undo()
        XCTAssertEqual(board.journal(future(0)), text)
        XCTAssertTrue(board.events.events.isEmpty)
    }

    func testPlacingATodoOnAnotherDayMovesItThere() throws {
        let board = try makeBoard()
        let text = "- [ ] 買菜\n  - 蛋、牛奶\n- [ ] 寄信\n"
        board.store.rewriteJournal(on: future(0)) { _ in text }
        board.actions.place(try XCTUnwrap(rows(board).first { $0.title == "買菜" }),
                            start: future(9, plusDays: 5), end: future(10, plusDays: 5))
        XCTAssertFalse(board.journal(future(0)).contains("買菜"))
        XCTAssertTrue(board.journal(future(0)).contains("- [ ] 寄信"))
        let journal = board.journal(future(0, plusDays: 5))
        XCTAssertTrue(journal.contains("- [ ] 09:00–10:00 買菜"), journal)
        XCTAssertTrue(journal.contains("  - 蛋、牛奶"), journal)

        board.actions.history.undo()
        XCTAssertEqual(board.journal(future(0)), text)
        XCTAssertFalse(board.journal(future(0, plusDays: 5)).contains("買菜"))
    }

    func testUndoAfterFurtherEditsKeepsTheTodo() throws {
        let board = try makeBoard()
        board.store.rewriteJournal(on: future(0)) { _ in "- [ ] 買菜\n" }
        board.actions.place(try XCTUnwrap(rows(board).first), start: future(9), end: future(10))
        board.store.rewriteJournal(on: future(0)) { $0 + "\n後來又寫了一句\n" }
        board.actions.history.undo()
        XCTAssertTrue(board.journal(future(0)).contains("- [ ] 買菜"), board.journal(future(0)))
        XCTAssertTrue(board.journal(future(0)).contains("後來又寫了一句"))
    }

    func testDatedTodosStayWhereTheyAre() {
        XCTAssertNil(FileSystemStore.takingTodo(titled: "交報告", from: "- [ ] 交報告 @due(12/30)\n"))
        XCTAssertNotNil(FileSystemStore.takingTodo(titled: "交報告", from: "- [ ] 交報告 !high\n"))
    }

    func testRemovingATypedTaskHidesItButKeepsTheCalendar() throws {
        let board = try makeBoard()
        board.actions.addTodo("09:00-10:00 打掃", on: future(0))
        let row = try XCTUnwrap(rows(board).first)
        XCTAssertEqual(board.actions.upcomingSessions(of: row).count, 1)
        board.actions.removeItem(row, upcoming: [])
        XCTAssertTrue(rows(board).isEmpty)
        XCTAssertEqual(board.events.events.count, 1)

        board.actions.addTodo("09:00-10:00 打掃", on: future(0, plusDays: 7))
        XCTAssertEqual(rows(board).map(\.title), ["打掃"], "之後再打的照樣會列")
    }

    func testCheckingOrDeletingTheLineTakesTheRowOff() throws {
        let board = try makeBoard()
        board.actions.addTodo("09:00-10:00 打掃", on: future(0))
        let session = try XCTUnwrap(board.events.events.first)
        board.actions.setDone(session, true)
        XCTAssertTrue(rows(board).isEmpty)
        board.actions.setDone(session, false)
        XCTAssertEqual(rows(board).count, 1)
        board.actions.removeItem(rows(board)[0], upcoming: [session])
        XCTAssertTrue(rows(board).isEmpty)
        XCTAssertFalse(board.journal(future(0)).contains("打掃"))
    }

    func testTypingATimedTodoInThePreviewSchedulesIt() throws {
        let board = try makeBoard()
        board.actions.addItems("讀論文")
        board.actions.addTodo("16:00-18:00 讀論文", on: future(0))
        board.actions.addTodo("買菜", on: future(0))
        XCTAssertEqual(board.events.events.map(\.title), ["讀論文"])
        XCTAssertEqual(board.events.events[0].planID, board.actions.items.file.items[0].id)
        let journal = board.journal(future(0))
        XCTAssertTrue(journal.contains("- [ ] 16:00–18:00 讀論文"), journal)
        XCTAssertTrue(journal.contains("- [ ] 買菜"), journal)
    }
}
