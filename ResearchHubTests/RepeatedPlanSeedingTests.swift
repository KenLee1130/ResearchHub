// 守「重複的規劃時段，輪到的那天也寫進日記」（FileSystemStore.seedingRepeatedPlans、LibraryScan.seedTodos）：
// 規劃排的每週時段在之後每一次都補一行；第一次那天、一般重複事件、已經有同標題行的都不補。
import XCTest
@testable import ResearchHub
@testable import HubStore
@testable import HubCore

final class RepeatedPlanSeedingTests: XCTestCase {
    private let calendar = Calendar.current

    private func day(_ offset: Int, _ h: Int = 0) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: .now))!
            .addingTimeInterval(Double(h) * 3600)
    }

    /// 規劃排的每週時段：第一次在 `first` 天的 h 點，兩小時
    private func weeklyPlan(_ title: String, first: Int, _ h: Int, until: Int? = nil) -> CalendarEvent {
        var e = CalendarEvent(title: title, isAllDay: false, start: day(first, h), end: day(first, h + 2),
                              planID: UUID(), planTitle: "古電")
        e.repeatRule = EventRepeat(frequency: .weekly, until: until.map { day($0) })
        return e
    }

    func testWeeklyPlanSessionGetsALineOnLaterOccurrences() {
        let e = weeklyPlan("古電 2/3", first: -7, 10)
        let out = FileSystemStore.seedingRepeatedPlans(on: day(0), events: [e], into: "整理 talk\n")
        XCTAssertEqual(out, "- [ ] 10:00–12:00 古電 2/3 @est(2h)\n\n---\n\n整理 talk\n")
        // 不是輪到的那天：不補
        XCTAssertNil(FileSystemStore.seedingRepeatedPlans(on: day(1), events: [e], into: ""))
    }

    func testSkipsFirstDayPlainRepeatsAllDayAndPastUntil() {
        // 第一次那天排規劃時就寫了，使用者刪掉也不再長回來
        XCTAssertNil(FileSystemStore.seedingRepeatedPlans(on: day(0), events: [weeklyPlan("A", first: 0, 10)], into: ""))
        // 一般的重複事件（不是規劃排的）
        var lesson = CalendarEvent(title: "上課", isAllDay: false, start: day(-7, 9), end: day(-7, 11))
        lesson.repeatRule = EventRepeat(frequency: .weekly)
        XCTAssertNil(FileSystemStore.seedingRepeatedPlans(on: day(0), events: [lesson], into: ""))
        // 全天
        var allDay = weeklyPlan("B", first: -7, 0)
        allDay.isAllDay = true
        XCTAssertNil(FileSystemStore.seedingRepeatedPlans(on: day(0), events: [allDay], into: ""))
        // 重複到目標日為止，過了就不補
        XCTAssertNil(FileSystemStore.seedingRepeatedPlans(on: day(0), events: [weeklyPlan("C", first: -14, 10, until: -3)], into: ""))
    }

    func testExistingLineWithSameTitleIsLeftAlone() {
        let e = weeklyPlan("古電 2/3", first: -7, 10)
        for existing in ["- [x] 10:00–12:00 古電 2/3 @est(2h) @pomo(2)",
                         "- [-] 10:00–12:00 古電 2/3 @est(2h)",
                         "- [ ] 14:00–16:00 古電 2/3 @est(2h)"] {   // 使用者改過時間
            XCTAssertNil(FileSystemStore.seedingRepeatedPlans(on: day(0), events: [e], into: existing + "\n\n---\n"), existing)
        }
    }

    func testJoinsAnExistingPlannedSectionInTimeOrder() {
        let e = weeklyPlan("古電 2/3", first: -7, 10)
        let content = "- [ ] 14:00–15:00 讀 paper @est(1h)\n\n---\n\n日記\n"
        XCTAssertEqual(FileSystemStore.seedingRepeatedPlans(on: day(0), events: [e], into: content),
                       "- [ ] 10:00–12:00 古電 2/3 @est(2h)\n- [ ] 14:00–15:00 讀 paper @est(1h)\n\n---\n\n日記\n")
    }

    /// 打開日記前的播種會讀根資料夾的 .hub/events.json 補上那一行；再播一次不會重複。
    func testSeedTodosWritesTheLineFromEventsJSON() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = root.appendingPathComponent("Journal")
        let hub = root.appendingPathComponent(".hub")
        try FileManager.default.createDirectory(at: hub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        struct Payload: Encodable { var tags: [EventTag] = []; var events: [CalendarEvent] }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Payload(events: [weeklyPlan("古電 2/3", first: -14, 10)]))
            .write(to: hub.appendingPathComponent("events.json"))

        LibraryScan.seedTodos(for: day(0), generalTexts: [], notes: nil, journal: journal)
        LibraryScan.seedTodos(for: day(0), generalTexts: [], notes: nil, journal: journal)
        let url = try XCTUnwrap(LibraryScan.journalURL(for: day(0), journal: journal))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "- [ ] 10:00–12:00 古電 2/3 @est(2h)\n\n---\n")

        // 過去的日子（上週那一次）不補
        LibraryScan.seedTodos(for: day(-7), generalTexts: [], notes: nil, journal: journal)
        let past = try XCTUnwrap(LibraryScan.journalURL(for: day(-7), journal: journal))
        XCTAssertFalse(FileManager.default.fileExists(atPath: past.path))
    }

    /// 補過一次的那天就不再補：使用者把那一行改掉、刪掉之後重新打開，不會又長回來。
    func testSeedsEachDayOnlyOnceEvenAfterTheLineIsEdited() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = root.appendingPathComponent("Journal")
        let hub = root.appendingPathComponent(".hub")
        try FileManager.default.createDirectory(at: hub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        struct Payload: Encodable { var tags: [EventTag] = []; var events: [CalendarEvent] }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let series = weeklyPlan("proposal 3/6", first: -7, 10)
        try encoder.encode(Payload(events: [series])).write(to: hub.appendingPathComponent("events.json"))

        LibraryScan.seedTodos(for: day(0), generalTexts: [], notes: nil, journal: journal)
        let url = try XCTUnwrap(LibraryScan.journalURL(for: day(0), journal: journal))
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("proposal 3/6"))
        // 使用者把那一行改成別的
        try "- [ ] 12:00–12:30 DCFT @est(2h)\n\n---\n".write(to: url, atomically: true, encoding: .utf8)
        LibraryScan.seedTodos(for: day(0), generalTexts: [], notes: nil, journal: journal)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "- [ ] 12:00–12:30 DCFT @est(2h)\n\n---\n")
        let record = try JSONDecoder().decode([String: [String]].self,
                                              from: Data(contentsOf: hub.appendingPathComponent("plan-seeded.json")))
        XCTAssertEqual(record.values.flatMap { $0 }, [series.id.uuidString])
    }
}
