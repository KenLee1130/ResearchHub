// 日記月／週／日檢視的純計算：重疊色塊的形狀與排字、番茄藤、圖示、要排的事清單。
import XCTest
import AppKit
@testable import ResearchHub
@testable import HubCore

final class JournalBoardLayoutTests: XCTestCase {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return c
    }()

    private func at(_ h: Int, _ m: Int = 0, day: Int = 17) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }

    private func event(_ title: String, _ start: Date, _ end: Date, plan: UUID? = nil) -> CalendarEvent {
        CalendarEvent(title: title, isAllDay: false, start: start, end: end, planID: plan, planTitle: plan == nil ? nil : title)
    }

    private func layout(_ events: [CalendarEvent]) -> DayTimelineLayout {
        // 08–22 共 14 小時，一小時 40 點
        DayTimelineLayout.make(day: at(0), events: events, availableHeight: 560, calendar: calendar)
    }

    // MARK: - 重疊

    func testBlockWithoutOverlapFillsTheWholeWidth() {
        XCTAssertEqual(layout([event("讀書", at(9), at(11))]).blocks[0].pieces,
                       [.init(top: 0, bottom: 80, left: 0, right: 1)])
    }

    func testOverlappingBlocksNarrowOnlyWhileTheyOverlap() {
        let blocks = layout([event("長", at(9), at(13)), event("短", at(10), at(11))]).blocks
        XCTAssertEqual(blocks[0].pieces, [
            .init(top: 0, bottom: 40, left: 0, right: 1),
            .init(top: 40, bottom: 80, left: 0, right: 0.5),
            .init(top: 80, bottom: 160, left: 0, right: 1),
        ])
        XCTAssertEqual(blocks[1].pieces, [.init(top: 0, bottom: 40, left: 0.5, right: 1)])
    }

    /// 任何時刻，同時存在的色塊左右不相交
    func testPiecesNeverCoverEachOther() {
        let blocks = layout([
            event("a", at(9), at(12)), event("b", at(9, 30), at(10, 30)), event("c", at(10), at(14)),
            event("d", at(11), at(11, 30)), event("e", at(12), at(13)),
        ]).blocks
        for y in stride(from: 1.0, to: 560, by: 4) {
            let spans = blocks.flatMap { block in
                block.pieces.filter { block.y + $0.top <= y && y < block.y + $0.bottom }.map { ($0.left, $0.right) }
            }
            .sorted { $0.0 < $1.0 }
            for (left, right) in zip(spans, spans.dropFirst()) {
                XCTAssertLessThanOrEqual(left.1, right.0 + 1e-9, "y = \(y)")
            }
        }
    }

    func testWeekSharesOneHourScale() {
        let early = event("早課", at(6), at(7), plan: nil)
        let late = event("聚餐", at(22, day: 18), at(23, day: 18))
        let week = DayTimelineLayout.week(
            days: [at(0), at(0, day: 18)], events: { self.calendar.isDate($0, inSameDayAs: self.at(0)) ? [early] : [late] },
            availableHeight: 900, calendar: calendar)
        let hours = week.map { $0.segments.map { [$0.startHour, $0.endHour] } }
        XCTAssertEqual(hours, [[[6, 7], [8, 23]], [[6, 7], [8, 23]]], "任何一天有事的小時七天都顯示，7 點那格收起來")
        XCTAssertEqual(week[0].pointsPerHour, week[1].pointsPerHour)
    }

    func testSlotSnapsAndStaysInsideTheAxis() {
        let layout = layout([])
        XCTAssertEqual(layout.slot(at: 43, minutes: 120).start, at(9), "9:04 → 9:00")
        XCTAssertEqual(layout.slot(at: 555, minutes: 120).start, at(20), "放在最底下：整段往上推到 22:00 前結束")
        XCTAssertEqual(layout.slot(at: -30, minutes: 60).start, at(8))
    }

    // MARK: - 形狀與字

    func testOutlineOfStepShapeIsAClosedRightAngledPath() {
        let blocks = layout([event("長", at(9), at(13)), event("短", at(10), at(11))]).blocks
        let corners = TimelineBlockShape.outline(blocks[0].pieces, width: 100)
        XCTAssertEqual(corners.count, 8, "凹進去一塊的矩形有 8 個角")
        for (a, b) in zip(corners, corners.dropFirst() + corners.prefix(1)) {
            XCTAssertTrue(abs(a.x - b.x) < 1e-6 || abs(a.y - b.y) < 1e-6, "每條邊都是水平或垂直")
        }
    }

    private func text(_ pieces: [DayTimelineLayout.Piece], title: String = "讀論文", width: Double) -> TimelineBlockShape.TextPlacement? {
        TimelineBlockShape.text(title: title, range: "09:00–11:00", start: "09:00", pieces: pieces, width: width,
                                isShort: false, measure: { Double($0.count) * 12 })
    }

    func testTextStaysInsideTheBlock() throws {
        for width in stride(from: 24.0, through: 300, by: 12) {
            for height in stride(from: 12.0, through: 200, by: 8) {
                guard let placed = text([.init(top: 0, bottom: height, left: 0, right: 1)], width: width) else { continue }
                XCTAssertGreaterThanOrEqual(placed.frame.x, 0)
                XCTAssertGreaterThanOrEqual(placed.frame.y, 0)
                XCTAssertLessThanOrEqual(placed.frame.x + placed.frame.width, width + 0.001, "\(width)×\(height)")
                XCTAssertLessThanOrEqual(placed.frame.y + placed.frame.height, height + 0.001, "\(width)×\(height)")
            }
        }
    }

    func testNarrowTallBlockUsesUprightText() throws {
        let placed = try XCTUnwrap(text([.init(top: 0, bottom: 120, left: 0, right: 1)], width: 26))
        guard case .upright(let units) = placed.style else { return XCTFail("應該直排，實際是 \(placed.style)") }
        XCTAssertEqual(units.prefix(3), ["讀", "論", "文"])
    }

    // MARK: - 番茄藤

    private func stretch(_ start: Date, _ end: Date, live: Bool = false, flow: Bool = false) -> TomatoVine.Stretch {
        .init(start: start, end: end, isLive: live, isFlow: flow)
    }

    private func fruits(_ shape: TomatoVine.Shape) -> [TomatoVine.Fruit] { shape.trusses.flatMap(\.fruits) }

    /// 當天的藤，爬到最後一段專注結束的時候（或指定的 `until`）
    private func vine(_ plants: [TomatoVine.Plant], until: Date? = nil) -> TomatoVine.Shape {
        TomatoVine.grow(day: at(0), until: until ?? plants.last?.end ?? at(0), isGrowing: true, plants: plants,
                        pointsPerMinute: 0.7, calendar: calendar, y: { $0.timeIntervalSince(self.at(0)) / 60 * 0.7 })
    }

    func testVineClimbsToNowWithoutFocusButBearsNoFruit() {
        let shape = vine([], until: at(10, 30))
        XCTAssertEqual(shape.stem.last?.y ?? 0, 630 * 0.7, accuracy: 1)
        XCTAssertFalse(shape.leaves.isEmpty)
        XCTAssertTrue(shape.trusses.isEmpty)
    }

    /// 葉子不碰到左邊的小時數字、右邊的色塊
    func testLeavesStayInTheirColumn() {
        for day in 0..<30 {
            let start = calendar.date(byAdding: .day, value: day, to: at(0))!
            let shape = TomatoVine.grow(day: start, until: start.addingTimeInterval(86400), isGrowing: false, plants: [],
                                        pointsPerMinute: 1, calendar: calendar,
                                        y: { $0.timeIntervalSince(start) / 60 })
            for leaf in shape.leaves {
                XCTAssertGreaterThan(leaf.size, 0)
                XCTAssertLessThanOrEqual((leaf.pointsRight ? leaf.x : -leaf.x) + 1.6 + leaf.size, TomatoVine.maxReach + 0.001)
            }
        }
    }

    func testFruitsHangOnlyWhereThereIsFocus() {
        let plants = TomatoVine.plants(from: [stretch(at(9), at(9, 50)), stretch(at(14), at(14, 25))])
        let shape = vine(plants, until: at(18))
        let hours = fruits(shape).map { $0.y / 0.7 / 60 }
        XCTAssertEqual(hours.count, 3)
        for hour in hours { XCTAssertTrue((9...9.84).contains(hour) || (14...14.42).contains(hour), "\(hour) 點") }
        XCTAssertEqual(shape.height, 18 * 60 * 0.7, accuracy: 0.001)
    }

    func testVineKeepsItsShapeAsTheDayGoesOn() {
        XCTAssertEqual(vine([], until: at(9)).stem, Array(vine([], until: at(15)).stem.prefix(vine([], until: at(9)).stem.count)))
    }

    func testShortRestKeepsOnePlantAndLongRestStartsAnother() {
        XCTAssertEqual(TomatoVine.plants(from: [stretch(at(9), at(9, 25)), stretch(at(9, 35), at(10))]).count, 1)
        XCTAssertEqual(TomatoVine.plants(from: [stretch(at(9), at(9, 25)), stretch(at(10), at(10, 25))]).count, 2)
    }

    func testATomatoIsHalfAnHourIncludingTheBreak() {
        func red(_ stretches: [TomatoVine.Stretch]) -> Int {
            fruits(vine(TomatoVine.plants(from: stretches))).filter { $0.ripeness >= 1 }.count
        }
        XCTAssertEqual(red([stretch(at(9), at(11), flow: true)]), 4, "無限模式連續 2 小時")
        XCTAssertEqual(red([stretch(at(9), at(9, 25), flow: true)]), 0, "無限模式 25 分鐘還沒滿")
        XCTAssertEqual(red([stretch(at(9), at(9, 25))]), 1, "倒數一輪：休息沒記，25 分鐘就是一顆")
        XCTAssertEqual(red((0..<4).map { stretch(at(9, 30 * $0), at(9, 30 * $0 + 25)) }), 4, "四輪各休息 5 分鐘，佔 2 小時")
    }

    func testTomatoesAreCountedPerStretch() {
        let mixed = TomatoVine.plants(from: [stretch(at(9), at(9, 25)), stretch(at(9, 30), at(10, 30), flow: true)])
        XCTAssertEqual(mixed.count, 1)
        XCTAssertEqual(mixed[0].tomatoes, 3, accuracy: 0.001)
        XCTAssertEqual(mixed[0].minute(atTomato: 2), 60, accuracy: 0.001, "第二顆在 10:00 滿")
    }

    func testGrowingDoesNotRearrangeWhatIsAlreadyThere() {
        func grown(_ minute: Int) -> TomatoVine.Shape {
            let plants = TomatoVine.plants(from: [stretch(at(9), at(9).addingTimeInterval(Double(minute) * 60), live: true)])
            return vine(plants)
        }
        let before = fruits(grown(60)).filter { $0.ripeness >= 1 }, after = fruits(grown(90)).filter { $0.ripeness >= 1 }
        XCTAssertEqual(before.count, 2)
        XCTAssertEqual(before.map(\.x), after.prefix(2).map(\.x))
        XCTAssertEqual(before.map(\.y), after.prefix(2).map(\.y))
    }

    func testNothingHangsPastTheTip() {
        for hour in 0..<20 {
            for minute in stride(from: 8, through: 180, by: 4) {
                let plants = TomatoVine.plants(from: [stretch(at(hour), at(hour).addingTimeInterval(Double(minute) * 60), live: true)])
                let shape = vine(plants)
                let lowest = fruits(shape).map { $0.y + $0.radius }.max() ?? 0
                XCTAssertLessThanOrEqual(lowest, shape.height + 0.001, "\(hour) 點開始、第 \(minute) 分鐘")
            }
        }
    }

    func testTheTomatoBeingGrownShowsFromTheStart() {
        for hour in 0..<20 {
            let plants = TomatoVine.plants(from: [stretch(at(hour), at(hour, 3), live: true)])
            let shape = vine(plants)
            XCTAssertEqual(fruits(shape).count, 1, "\(hour) 點開始")
        }
    }

    func testNoFocusNoPlant() {
        XCTAssertTrue(TomatoVine.plants(from: []).isEmpty)
    }

    // MARK: - 圖示

    func testIconGuess() {
        XCTAssertEqual(PlanIcon.guess(from: "寫 proposal"), .symbol(.pen))
        XCTAssertEqual(PlanIcon.guess(from: "跑步"), .symbol(.run))
        XCTAssertEqual(PlanIcon.guess(from: "跑模擬"), .symbol(.code))
        XCTAssertEqual(PlanIcon.guess(from: "準備講稿"), .symbol(.slide))
        XCTAssertEqual(PlanIcon.guess(from: "家教"), .symbol(.people), "不是「家」的房子")
        XCTAssertEqual(PlanIcon.guess(from: "口試"), .symbol(.slide))
        XCTAssertEqual(PlanIcon.guess(from: "xyz"), .firstCharacter)
        XCTAssertEqual(PlanIcon.firstCharacter.text(for: "xyz"), "X")
    }

    func testIconRoundTripsThroughTheFile() {
        let icons: [PlanIcon] = [.firstCharacter, .custom("🧪"), .custom("👩‍🏫")] + PlanIcon.Symbol.allCases.map(PlanIcon.symbol)
        for icon in icons { XCTAssertEqual(PlanIcon(rawValue: icon.rawValue), icon) }
        XCTAssertNil(PlanIcon(rawValue: "  "))
    }

    @MainActor func testEverySymbolExistsInTheSystem() {
        for symbol in PlanIcon.Symbol.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: symbol.systemName, accessibilityDescription: nil), symbol.systemName)
        }
    }

    // MARK: - 要排的事

    private func rows(_ file: PlanItemsFile, _ events: [CalendarEvent], done: Set<UUID> = []) -> [PlanListRow] {
        PlanListRow.rows(file: file, events: events, shown: at(0, day: 13)...at(0, day: 19), today: at(12),
                         isDone: { done.contains($0.id) }, calendar: calendar)
    }

    func testHoursAreSummedFromThePlacedSessions() {
        var file = PlanItemsFile()
        let item = PlanItem(title: "proposal", colorHex: "#8B7CF6")
        file.items = [item]
        let monday = event("proposal", at(9, day: 14), at(11, day: 14), plan: item.id)
        let row = rows(file, [monday, event("proposal", at(14, day: 18), at(17, day: 18), plan: item.id),
                              event("proposal", at(9, day: 25), at(10, day: 25), plan: item.id)], done: [monday.id])[0]
        XCTAssertEqual(row.sessionCount, 3)
        XCTAssertEqual(row.totalMinutes, 360)
        XCTAssertEqual(row.shownMinutes, 300, "下週那段不算在這一週")
        XCTAssertEqual(row.doneMinutes, 120)
    }

    func testReturnedSessionsNoLongerCount() {
        var file = PlanItemsFile()
        let item = PlanItem(title: "proposal", colorHex: "#8B7CF6")
        let missed = event("proposal", at(9, day: 14), at(11, day: 14), plan: item.id)
        file.items = [item]
        file.returned = [missed.id]
        XCTAssertEqual(rows(file, [missed])[0].totalMinutes, 0)
    }

    func testPlansAppearUntilTheyAreOverOrHidden() {
        let plan = UUID()
        let upcoming = event("期中考", at(9, day: 18), at(10, day: 18), plan: plan)
        let over = event("舊的", at(9, day: 10), at(10, day: 10), plan: UUID())
        XCTAssertEqual(rows(PlanItemsFile(), [upcoming, over]).map(\.title), ["期中考"])
        var file = PlanItemsFile()
        file.hidden = [plan]
        XCTAssertTrue(rows(file, [upcoming]).isEmpty)
    }

    /// 日記裡打的段都有對應的那一行；`unlined` 是行事曆上另外加的，日記沒有
    private func typedRows(_ events: [CalendarEvent], file: PlanItemsFile = PlanItemsFile(),
                           todos: [(title: String, day: Date)] = [], done: Set<UUID> = [], unlined: Set<UUID> = []) -> [PlanListRow] {
        PlanListRow.rows(file: file, events: events, journal: .init(openTodos: todos, hasLine: { !unlined.contains($0.id) }),
                         shown: at(0, day: 13)...at(0, day: 19), today: at(12),
                         isDone: { done.contains($0.id) }, calendar: calendar)
    }

    func testSessionsTypedInTheJournalAreListedWithTheirHours() {
        let rows = typedRows([event("改作業", at(17), at(18)), event("準備講稿", at(9, day: 14), at(10, day: 14)),
                              event("準備講稿", at(12), at(13))])
        XCTAssertEqual(rows.map(\.title), ["準備講稿", "改作業"], "照下一段的時間排")
        XCTAssertEqual(rows.map(\.origin), [.journal, .journal])
        XCTAssertEqual(rows[0].sessionCount, 2)
        XCTAssertEqual(rows[0].totalMinutes, 120)
    }

    func testTypedSessionsLeaveTheListWhenDoneOrOver() {
        let doneToday = event("打掃", at(13), at(17))
        let yesterday = event("古電", at(9, day: 16), at(11, day: 16))
        let nextWeek = event("出國", at(9, day: 25), at(10, day: 25))
        XCTAssertTrue(typedRows([doneToday, yesterday, nextWeek], done: [doneToday.id]).isEmpty)
        XCTAssertEqual(typedRows([doneToday]).map(\.title), ["打掃"])
    }

    func testEventsThatAreNotJournalTodosStayOffTheList() {
        let meeting = event("週會", at(15), at(16))
        var habit = event("運動", at(18), at(19))
        habit.repeatRule = EventRepeat(frequency: .weekly)
        var holiday = event("放假", at(0), at(23))
        holiday.isAllDay = true
        XCTAssertTrue(typedRows([meeting, habit, holiday], unlined: [meeting.id]).isEmpty)
    }

    func testTypedSessionsJoinTheItemWithTheSameName() {
        var file = PlanItemsFile()
        let item = PlanItem(title: "proposal", colorHex: "#8B7CF6")
        file.items = [item]
        let rows = typedRows([event("proposal", at(9, day: 18), at(11, day: 18), plan: item.id),
                              event("proposal", at(13), at(14)), event("proposal：寫方法", at(15), at(16))],
                             file: file, todos: [("proposal", at(0, day: 19))])
        XCTAssertEqual(rows.map(\.id), [item.id], "同一件事只列一次")
        XCTAssertEqual(rows[0].totalMinutes, 240)
        XCTAssertEqual(rows[0].openTodoDay, at(0, day: 19))
    }

    func testTypedSessionsJoinThePlanWithTheSameName() {
        let plan = UUID()
        let rows = typedRows([event("期中考", at(9, day: 18), at(10, day: 18), plan: plan), event("期中考", at(13), at(14))])
        XCTAssertEqual(rows.map(\.id), [plan])
        XCTAssertEqual(rows[0].totalMinutes, 120)
    }

    func testUnscheduledTodosAreListedOnce() {
        let rows = typedRows([event("講稿", at(13), at(14))],
                             todos: [("買菜", at(0, day: 18)), ("買菜", at(0)), ("講稿", at(0, day: 18))])
        XCTAssertEqual(rows.map(\.title), ["買菜", "講稿"], "還沒排的在前")
        XCTAssertEqual(rows[0].sessionCount, 0)
        XCTAssertEqual(rows[0].openTodoDay, at(0), "最早的那一天")
        XCTAssertEqual(rows[1].sessionCount, 1)
    }

    func testHidingATypedTaskDoesNotHideWhatIsTypedLater() {
        let old = event("打掃", at(13), at(17))
        var file = PlanItemsFile()
        file.hidden = [old.id, PlanListRow.journalID("買菜")]
        XCTAssertTrue(typedRows([old], file: file, todos: [("買菜", at(0))]).isEmpty)
        XCTAssertEqual(typedRows([old, event("打掃", at(9, day: 19), at(10, day: 19))], file: file).map(\.totalMinutes), [60])
    }

    func testJournalIDsFollowTheTitle() {
        XCTAssertEqual(PlanListRow.journalID("買菜"), PlanListRow.journalID("買菜"))
        XCTAssertNotEqual(PlanListRow.journalID("買菜"), PlanListRow.journalID("買茶"))
    }

    func testPastedLinesBecomeItems() {
        XCTAssertEqual(PlanItemsFile.titles(from: "- [ ] proposal\n\n2. 讀 CFT 第 5 章\n• 3D 圖\n"), ["proposal", "讀 CFT 第 5 章", "3D 圖"])
    }

    func testFileToleratesMissingFields() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(PlanItemsFile.self, from: Data(#"{"items":[{"title":"讀書"}]}"#.utf8))
        XCTAssertEqual(file.items.map(\.title), ["讀書"])
        XCTAssertNil(file.items[0].icon)
        XCTAssertTrue(file.returned.isEmpty)
    }

    func testMonthDropTakesTheFirstFreeSlot() {
        let busy = [event("a", at(9), at(10)), event("b", at(10, 30), at(12))]
        XCTAssertEqual(PlanPlacement.firstFreeStart(on: at(0), minutes: 60, events: busy, calendar: calendar), at(12))
        XCTAssertEqual(PlanPlacement.firstFreeStart(on: at(0), minutes: 30, events: busy, calendar: calendar), at(10))
    }

    // MARK: - 週日開頭

    @MainActor func testWeekAndMonthStartOnSunday() {
        var calendar = calendar
        calendar.firstWeekday = 2   // 系統設成週一開頭也一樣
        let week = calendar.sundayWeek(containing: at(12))
        XCTAssertEqual(week.map { calendar.component(.weekday, from: $0) }, Array(1...7))
        XCTAssertEqual(week.first, at(0, day: 13))
        let month = calendar.sundayMonthGrid(for: at(12))
        XCTAssertEqual(month.count, 35)
        XCTAssertEqual(calendar.component(.weekday, from: month[0]), 1)
        XCTAssertTrue(month.contains(at(0, day: 31)))
    }
}
