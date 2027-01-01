// 守每天的播種（LibraryScan.seedTodos）裡跟年份、時段有關的規則：
// 去年的 @due(M/d) 不會在今年復活；同一件事排了時段也只補一份；今年重新寫的同名任務照常補。
import XCTest
@testable import ResearchHub
@testable import HubStore
@testable import HubCore

final class TodoSeedingTests: XCTestCase {
    private let calendar = Calendar.current
    private var journal: URL!

    override func setUpWithError() throws {
        journal = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("Journal")
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: journal.deletingLastPathComponent())
    }

    private var today: Date { calendar.startOfDay(for: .now) }

    private func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today)! }

    /// `@due` 裡的 M/d
    private func monthDay(_ date: Date) -> String {
        "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date))"
    }

    private func write(_ text: String, on date: Date) throws {
        let url = try XCTUnwrap(LibraryScan.journalURL(for: date, journal: journal))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// 播種後那天日記裡的待辦（去掉標記）
    private func seeded(_ date: Date, generals: [GeneralTodo] = []) throws -> [String] {
        LibraryScan.seedTodos(for: date, generals: generals, notes: nil, journal: journal)
        let url = try XCTUnwrap(LibraryScan.journalURL(for: date, journal: journal))
        return (LibraryIndex.shared.todoLines(in: url) ?? []).map(\.meta.cleanText)
    }

    /// 一年前寫的、到期日的月日在一個月後：沒寫年份也要當成去年的。
    func testLastYearsDeadlineDoesNotComeBack() throws {
        let lastYear = calendar.date(byAdding: .year, value: -1, to: today)!
        let due = calendar.date(byAdding: .month, value: 1, to: lastYear)!
        try write("- [x] SOP code @est(3h) @pomo(6) @due(\(monthDay(due)))\n", on: lastYear)
        XCTAssertEqual(try seeded(today), [])
        XCTAssertEqual(try seeded(day(1)), [])
    }

    func testSameTaskWrittenAgainThisYearIsStillSeeded() throws {
        let lastYear = calendar.date(byAdding: .year, value: -1, to: today)!
        let marker = "@due(\(monthDay(day(5))))"
        try write("- [x] 報稅 \(marker)\n", on: lastYear)
        try write("- [ ] 報稅 \(marker)\n", on: today)
        XCTAssertEqual(try seeded(day(1)), ["報稅"])
        XCTAssertEqual(try seeded(day(6)), [], "過了到期日就不再出現")
    }

    /// 昨天排了時段、前天還沒排：明天只補一份，用沒有時段的那份。
    func testScheduledCopyIsNotSeededAsASecondTask() throws {
        let marker = "@due(\(monthDay(day(5))))"
        try write("- [ ] SOP code \(marker)\n", on: day(-1))
        try write("- [ ] 13:00–16:00 SOP code \(marker)\n\n---\n", on: today)
        XCTAssertEqual(try seeded(today), ["13:00–16:00 SOP code"])
        XCTAssertEqual(try seeded(day(1)), ["SOP code"])
    }

    func testGeneralTodoUsesItsCreationDate() throws {
        let lastYear = calendar.date(byAdding: .year, value: -1, to: today)!
        let text = "買機票 @due(\(monthDay(day(5))))"
        XCTAssertEqual(try seeded(day(1), generals: [GeneralTodo(text: text, createdAt: lastYear)]), [])
        XCTAssertEqual(try seeded(day(1), generals: [GeneralTodo(text: text)]), ["買機票"])
    }
}
