// 守罐子記帳的契約（docs/ARCHITECTURE.md 5.7；JarBook.swift、JarStore.swift）：
// 收入照比例拆、固定支出每月扣與到期、日記 @spend 依類別扣、願望依序存、jars.json 容錯解碼。
import XCTest
@testable import ResearchHub
@testable import HubStore
@testable import HubCore

final class JarBookTests: XCTestCase {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return c
    }()

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    // MARK: 拆收入

    func testDefaultSplitIs50_20_15_15AndSumsToAmount() {
        let s = JarRatios.default.split(30_000)
        XCTAssertEqual(s[.need], 15_000)
        XCTAssertEqual(s[.invest], 6_000)
        XCTAssertEqual(s[.save], 4_500)
        XCTAssertEqual(s[.fun], 4_500)
    }

    func testOddAmountRemainderGoesToNeedJar() {
        let s = JarRatios.default.split(1_003)
        XCTAssertEqual(s.values.reduce(0, +), 1_003, accuracy: 0.0001)
        XCTAssertEqual(s[.invest], 201)   // 200.6 → 201
        XCTAssertEqual(s[.save], 150)     // 150.45 → 150
        XCTAssertEqual(s[.fun], 150)
        XCTAssertEqual(s[.need], 502)
    }

    func testRatiosThatDoNotSumToOneAreNormalised() {
        let s = JarRatios(need: 5, invest: 2, save: 1.5, fun: 1.5).split(10_000)
        XCTAssertEqual(s[.need], 5_000)
        XCTAssertEqual(s[.invest], 2_000)
    }

    // MARK: 固定支出

    /// 新規則的固定支出（已轉換過，不會再補自動扣款）
    private func fixed(_ name: String, _ amount: Double, day d: Int, every: Int = 1, start: Date, end: Date? = nil,
                       since: Date) -> JarFixed {
        JarFixed(name: name, amount: amount, day: d, everyMonths: every, start: start, end: end, tickedSince: since)
    }

    func testDueDateIsOnlyAReminderAndTickingDeducts() throws {
        var book = JarBook(startedAt: day(2027, 1, 1), opening: [.need: 1_000])
        book.fixed = [fixed("Spotify", 200, day: 10, start: day(2027, 1, 1), since: day(2027, 1, 1))]
        let now = day(2027, 1, 12)
        // 過了扣款日也不會自己打勾、不會自己扣
        let due = try XCTUnwrap(book.fixed[0].currentPeriod(now, calendar: calendar))
        XCTAssertEqual(due, .init(date: day(2027, 1, 10), isPaid: false, isLate: true))
        XCTAssertEqual(book.balances(asOf: now, calendar: calendar)[.need], 1_000)
        book.fixed[0].setPaid(true, period: due.date, now: now, calendar: calendar)
        XCTAssertEqual(book.fixed[0].currentPeriod(now, calendar: calendar)?.isPaid, true)
        XCTAssertEqual(book.balances(asOf: now, calendar: calendar)[.need], 800)
        book.fixed[0].setPaid(false, period: due.date, now: now, calendar: calendar)
        XCTAssertEqual(book.balances(asOf: now, calendar: calendar)[.need], 1_000)
        XCTAssertEqual(book.fixed[0].notPaid, ["2027-01"])
    }

    /// 使用者回報的兩筆：12/28 才新增，扣款日 12/10、12/20 已過，圓圈要能勾這一期
    func testItemAddedAfterItsDayThisMonthCanStillBeTicked() throws {
        let now = day(2026, 12, 28)
        for (d, every, next) in [(10, 6, day(2027, 6, 10)), (20, 12, day(2027, 12, 20))] {
            var f = fixed("保險", 41_000, day: d, every: every, start: now, since: now)
            let p = try XCTUnwrap(f.currentPeriod(now, calendar: calendar))
            XCTAssertEqual(p, .init(date: day(2026, 12, d), isPaid: false, isLate: false))
            f.setPaid(true, period: p.date, now: now, calendar: calendar)
            XCTAssertEqual(f.paidCharges(from: day(2026, 12, 1), calendar: calendar), [day(2026, 12, d)])
            XCTAssertEqual(f.nextCharge(after: now, calendar: calendar), next)
            // 沒勾也不追：下個月圓圈換成下一期
            f.setPaid(false, period: p.date, now: now, calendar: calendar)
            XCTAssertEqual(f.currentPeriod(day(2027, 1, 5), calendar: calendar)?.date, next)
        }
    }

    func testOffMonthTickPaysTheNextPeriodEarlyAndDeductsNow() throws {
        var book = JarBook(startedAt: day(2026, 12, 1))
        book.fixed = [fixed("保險", 9_600, day: 15, every: 12, start: day(2026, 3, 1), since: day(2026, 12, 1))]
        let now = day(2026, 12, 2)
        let p = try XCTUnwrap(book.fixed[0].currentPeriod(now, calendar: calendar))
        XCTAssertEqual(p, .init(date: day(2027, 3, 15), isPaid: false, isLate: false))
        book.fixed[0].setPaid(true, period: p.date, now: now, calendar: calendar)
        XCTAssertEqual(book.balances(asOf: now, calendar: calendar)[.need], -9_600)
        XCTAssertEqual(book.fixed[0].currentPeriod(now, calendar: calendar)?.isPaid, true)
        // 到了那個月還是已繳；過了就換下一年
        XCTAssertEqual(book.fixed[0].currentPeriod(day(2027, 3, 20), calendar: calendar)?.isPaid, true)
        XCTAssertEqual(book.fixed[0].currentPeriod(day(2027, 4, 1), calendar: calendar)?.date, day(2028, 3, 15))
    }

    func testUntickedPeriodStaysUntilTickedThenMovesOn() {
        var f = fixed("學貸", 3_000, day: 5, start: day(2027, 1, 1), since: day(2027, 1, 1))
        let now = day(2027, 2, 6)
        XCTAssertEqual(f.currentPeriod(now, calendar: calendar)?.date, day(2027, 1, 5))
        f.setPaid(true, period: day(2027, 1, 5), now: now, calendar: calendar)
        XCTAssertEqual(f.currentPeriod(now, calendar: calendar)?.date, day(2027, 2, 5))
        // 勾錯：取消最近一期，圓圈回到那一期
        XCTAssertEqual(f.lastTickedDate(calendar: calendar), day(2027, 1, 5))
        f.setPaid(false, period: day(2027, 1, 5), now: now, calendar: calendar)
        XCTAssertEqual(f.currentPeriod(now, calendar: calendar)?.date, day(2027, 1, 5))
    }

    func testBackdatedStartDoesNotAskForOldPeriods() {
        let f = fixed("學貸", 3_000, day: 5, start: day(2026, 1, 1), since: day(2027, 3, 10))
        XCTAssertEqual(f.currentPeriod(day(2027, 3, 10), calendar: calendar),
                       .init(date: day(2027, 3, 5), isPaid: false, isLate: false))
    }

    func testDay31FallsOnMonthEndAndEndedItemHasNoPeriod() {
        let f = fixed("房租", 8_000, day: 31, start: day(2027, 1, 1), end: day(2027, 3, 31), since: day(2027, 1, 1))
        XCTAssertEqual(f.currentPeriod(day(2027, 2, 1), calendar: calendar)?.date, day(2027, 1, 31))
        var paid = f
        for d in [day(2027, 1, 31), day(2027, 2, 28), day(2027, 3, 31)] {
            paid.setPaid(true, period: d, now: d, calendar: calendar)
        }
        XCTAssertEqual(paid.paidCharges(from: day(2027, 1, 1), calendar: calendar),
                       [day(2027, 1, 31), day(2027, 2, 28), day(2027, 3, 31)])
        XCTAssertNil(paid.currentPeriod(day(2027, 4, 1), calendar: calendar))
        XCTAssertFalse(paid.isActive(on: day(2027, 4, 1), calendar: calendar))
    }

    func testChangingStartOrEndKeepsWhatWasAlreadyDeducted() {
        var f = fixed("筆電", 4_466, day: 15, start: day(2026, 10, 1), since: day(2026, 10, 1))
        f.setPaid(true, period: day(2026, 12, 15), now: day(2026, 12, 15), calendar: calendar)
        f.start = day(2027, 1, 1)
        f.end = day(2027, 6, 30)
        XCTAssertEqual(f.paidCharges(from: day(2026, 12, 1), calendar: calendar), [day(2026, 12, 15)])
    }

    // MARK: 固定支出：舊資料（自動扣）轉換

    func testAutomaticChargesBecomeTicksSoBalancesDoNotShift() {
        var book = JarBook(startedAt: day(2026, 11, 1))
        book.fixed = [
            JarFixed(name: "筆電", amount: 100, day: 15, start: day(2026, 10, 1)),                        // 11/15、12/15
            JarFixed(name: "取消過", amount: 10, day: 2, start: day(2026, 11, 1), notPaid: ["2026-12"]),   // 11/2
            JarFixed(name: "先繳", amount: 1, day: 30, start: day(2026, 12, 1), ticked: ["2026-12"]),      // 12/30 已先勾
            JarFixed(name: "還沒到", amount: 1_000, day: 31, start: day(2026, 12, 1)),                    // 12/31 不補
            JarFixed(name: "過了才新增", amount: 5_000, day: 20, everyMonths: 12, start: day(2026, 12, 28)),
        ]
        let converted = book.recordingAutomaticCharges(calendar: calendar)
        XCTAssertEqual(converted.fixed.map(\.ticked), [["2026-11", "2026-12"], ["2026-11"], ["2026-12"], [], []])
        XCTAssertEqual(converted.balances(asOf: day(2026, 12, 28), calendar: calendar)[.need], -(200 + 10 + 1))
        // 再讀一次、過了很久再讀，都不會多補
        XCTAssertEqual(converted.recordingAutomaticCharges(calendar: calendar), converted)
        XCTAssertEqual(converted.balances(asOf: day(2027, 5, 1), calendar: calendar)[.need], -(200 + 10 + 1))
        // 取消過的那期仍然是逾期
        XCTAssertEqual(converted.fixed[1].currentPeriod(day(2026, 12, 28), calendar: calendar),
                       .init(date: day(2026, 12, 2), isPaid: false, isLate: true))
    }

    func testTicksSurviveTheStoreEncodingUnderTheOldKey() throws {
        var book = JarBook(startedAt: day(2027, 1, 1))
        book.fixed = [fixed("A", 1, day: 1, start: day(2027, 1, 1), since: day(2027, 1, 1))]
        var json = String(data: try XCTUnwrap(JarStore.encode(book)), encoding: .utf8)!
        XCTAssertFalse(json.contains("paidEarly"))
        book.fixed[0].ticked = ["2027-01"]
        let data = try XCTUnwrap(JarStore.encode(book))
        json = String(data: data, encoding: .utf8)!
        XCTAssertTrue(json.contains("paidEarly"))
        XCTAssertEqual(JarStore.decode(data), book)
    }

    // MARK: 投資紀錄

    func testInvestmentsTrackMonthlyTargetAndUninvestedWithoutChangingBalance() throws {
        var book = JarBook(startedAt: day(2026, 12, 1))
        book.incomes = [JarIncome(date: day(2026, 12, 2), amount: 30_000, split: JarRatios.default.split(30_000)),
                        JarIncome(date: day(2026, 11, 20), amount: 10_000, split: JarRatios.default.split(10_000))]
        book.investments = [JarInvestment(date: day(2026, 12, 3), name: "0050", amount: 4_000),
                            JarInvestment(date: day(2026, 12, 5), name: " 0050 ", amount: 1_000, note: "定期定額"),
                            JarInvestment(date: day(2026, 11, 25), name: "VOO", amount: 2_000)]
        // 目標預設 = 這個月分到投資罐的錢（30,000 × 20%）
        XCTAssertEqual(book.investAllocated(inMonthOf: day(2026, 12, 9), calendar: calendar), 6_000)
        XCTAssertEqual(book.investTarget(forMonthOf: day(2026, 12, 9), calendar: calendar), 6_000)
        XCTAssertEqual(book.invested(inMonthOf: day(2026, 12, 9), calendar: calendar), 5_000)
        book.investMonthlyTarget = 5_000
        XCTAssertEqual(book.investTarget(forMonthOf: day(2026, 12, 9), calendar: calendar), 5_000)
        // 水位不動：投資罐還是累計分到的錢；待投入 = 水位 − 記過的投資
        let b = book.balances(asOf: day(2026, 12, 9), calendar: calendar)
        XCTAssertEqual(b[.invest], 8_000)
        XCTAssertEqual(book.investedTotal(asOf: day(2026, 12, 9), calendar: calendar), 7_000)
        XCTAssertEqual(book.holdings().map(\.name), ["0050", "VOO"])
        XCTAssertEqual(book.holdings().first?.total, 5_000)
        XCTAssertEqual(book.holdings().first?.count, 2)
        // 沒收入也沒設目標的月份沒有目標
        XCTAssertNil(JarBook(startedAt: .now).investTarget(forMonthOf: .now))
        // 檔案來回
        let data = try XCTUnwrap(JarStore.encode(book))
        XCTAssertEqual(JarStore.decode(data), book)
    }

    // MARK: 記一筆花費

    func testSpendLineRoundTripsThroughParser() {
        let line = LedgerParser.line(amount: 120, category: "餐費", note: "午餐")
        XCTAssertEqual(line, "- 午餐 @spend(120, 餐費)")
        XCTAssertEqual(LedgerParser.line(amount: 80.5, category: nil, note: " "), "- @spend(80.5)")
        let odd = LedgerParser.line(amount: 300, category: "書,雜(誌)", note: "")
        let parsed = LedgerParser.entries(in: odd, day: day(2026, 12, 2))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed.first?.amount, 300)
        XCTAssertEqual(parsed.first?.category, "書 雜（誌）")
    }

    func testAppendJournalLineKeepsExistingContentAndAddsPlainLine() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jar-append-\(UUID().uuidString)")
        let url = dir.appendingPathComponent("2026/12/2026-12-02.md")
        LibraryScan.appendJournalLine("- 午餐 @spend(120, 餐費)", existingContent: "", to: url)
        LibraryScan.appendJournalLine("- 咖啡 @spend(60, 餐費)",
                                      existingContent: try String(contentsOf: url, encoding: .utf8), to: url)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "- 午餐 @spend(120, 餐費)\n- 咖啡 @spend(60, 餐費)\n")
        LibraryScan.appendJournalLine("- 書 @spend(450, 書籍)", existingContent: "# 今天\n沒有換行結尾", to: url)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# 今天\n沒有換行結尾\n- 書 @spend(450, 書籍)\n")
    }

    // MARK: 餘額

    func testBalancesCombineOpeningIncomesFixedSpendsGoalsAndMoves() {
        var book = JarBook(startedAt: day(2027, 1, 1), opening: [.need: 1_000, .fun: 500])
        book.incomes = [JarIncome(date: day(2027, 1, 2), amount: 30_000, split: JarRatios.default.split(30_000)),
                        JarIncome(date: day(2027, 1, 20), amount: 2_000, note: "報帳", split: [.need: 2_000])]
        book.fixed = [JarFixed(name: "Spotify", amount: 150, day: 10, start: day(2027, 1, 1), ticked: ["2027-01"])]
        book.goals = [JarGoal(name: "耳機", amount: 3_000, boughtAt: day(2027, 1, 25))]
        book.moves = [JarMove(date: day(2027, 1, 26), from: .fun, to: .need, amount: 200)]
        let spends = [
            LedgerEntry(day: day(2026, 12, 31), amount: 999, category: "餐費", note: "", lineIndex: 0),   // 開始前：不算
            LedgerEntry(day: day(2027, 1, 3), amount: 120, category: "餐費", note: "", lineIndex: 0),
            LedgerEntry(day: day(2027, 1, 4), amount: 300, category: "娛樂", note: "", lineIndex: 0),
        ]
        let b = book.balances(asOf: day(2027, 1, 31), spends: spends, calendar: calendar)
        XCTAssertEqual(b[.need], 1_000 + 15_000 + 2_000 - 150 - 120 + 200)
        XCTAssertEqual(b[.invest], 6_000)
        XCTAssertEqual(b[.save], 4_500)
        XCTAssertEqual(b[.fun], 500 + 4_500 - 300 - 3_000 - 200)

        // 1/15 那天：第二筆收入、買耳機、挪錢都還沒發生
        let mid = book.balances(asOf: day(2027, 1, 15), spends: spends, calendar: calendar)
        XCTAssertEqual(mid[.need], 1_000 + 15_000 - 150 - 120)
        XCTAssertEqual(mid[.fun], 500 + 4_500 - 300)
    }

    func testCategoryMappingIsCaseInsensitiveAndDefaultsToNeed() {
        let book = JarBook(startedAt: day(2027, 1, 1), categoryJars: ["Fun": .fun, "存錢": .save])
        XCTAssertEqual(book.jar(forCategory: "fun"), .fun)
        XCTAssertEqual(book.jar(forCategory: " 存錢 "), .save)
        XCTAssertEqual(book.jar(forCategory: "餐費"), .need)
    }

    func testMonthsCoveredUsesActiveFixedOnly() {
        var book = JarBook(startedAt: day(2027, 1, 1))
        book.fixed = [JarFixed(name: "A", amount: 1_000, day: 1, start: day(2027, 1, 1)),
                      JarFixed(name: "舊", amount: 5_000, day: 1, start: day(2025, 1, 1), end: day(2026, 6, 1)),
                      JarFixed(name: "年費", amount: 12_000, day: 1, everyMonths: 12, start: day(2027, 1, 1))]
        XCTAssertEqual(book.monthlyFixed(on: day(2027, 2, 1), calendar: calendar), 2_000)
        XCTAssertEqual(book.monthsCovered(balance: 5_000, on: day(2027, 2, 1), calendar: calendar), 2.5)
        XCTAssertEqual(book.monthsCovered(balance: -10, on: day(2027, 2, 1), calendar: calendar), 0)
        XCTAssertNil(JarBook(startedAt: .now).monthsCovered(balance: 100, on: .now))
    }

    // MARK: 願望

    func testGoalsFillInOrderAndSkipBoughtOnes() {
        var book = JarBook(startedAt: day(2027, 1, 1))
        book.goals = [JarGoal(name: "已買", amount: 999, boughtAt: day(2027, 1, 2)),
                      JarGoal(name: "相機", amount: 30_000),
                      JarGoal(name: "旅行", amount: 60_000)]
        let p = book.goalProgress(funBalance: 40_000)
        XCTAssertEqual(p.map(\.goal.name), ["相機", "旅行"])
        XCTAssertEqual(p[0].saved, 30_000)
        XCTAssertEqual(p[0].fraction, 1)
        XCTAssertEqual(p[1].saved, 10_000)
        XCTAssertEqual(p[1].remaining, 50_000)
        XCTAssertEqual(book.goalProgress(funBalance: -500).first?.saved, 0)
    }

    func testTargetsDefaultsAndOverrides() {
        var book = JarBook(startedAt: day(2027, 1, 1))
        XCTAssertEqual(book.target(for: .need, balance: 0, on: day(2027, 1, 1), calendar: calendar), 10_000)
        book.fixed = [JarFixed(name: "房租", amount: 8_000, day: 1, start: day(2027, 1, 1))]
        XCTAssertEqual(book.target(for: .need, balance: 0, on: day(2027, 1, 1), calendar: calendar), 24_000)
        XCTAssertEqual(book.target(for: .save, balance: 0, on: day(2027, 1, 1), calendar: calendar), 48_000)
        XCTAssertEqual(book.target(for: .invest, balance: 12_000, on: day(2027, 1, 1), calendar: calendar), 30_000)
        XCTAssertEqual(JarBook.nextMilestone(after: 1_000_000), 2_000_000)
        book.targets = [.save: [100_000]]
        XCTAssertEqual(book.target(for: .save, balance: 0, on: day(2027, 1, 1), calendar: calendar), 100_000)
    }

    func testStagedTargetsFillToTheNextStage() throws {
        var book = JarBook(startedAt: day(2027, 1, 1))
        book.targets = [.save: [100_000, 30_000, 50_000, 30_000, -1]]
        XCTAssertEqual(book.stages(for: .save), [30_000, 50_000, 100_000])
        let p = try XCTUnwrap(book.stageProgress(for: .save, balance: 40_000))
        XCTAssertEqual(p.reached, 1)
        XCTAssertEqual(p.next, 50_000)
        XCTAssertEqual(p.remaining, 10_000)
        XCTAssertEqual(book.target(for: .save, balance: 40_000, on: day(2027, 1, 1), calendar: calendar), 50_000)
        XCTAssertEqual(book.target(for: .save, balance: 50_000, on: day(2027, 1, 1), calendar: calendar), 100_000)
        // 全部達成：水位以最後一階為滿
        let done = try XCTUnwrap(book.stageProgress(for: .save, balance: 120_000))
        XCTAssertTrue(done.allReached)
        XCTAssertEqual(book.target(for: .save, balance: 120_000, on: day(2027, 1, 1), calendar: calendar), 100_000)
        XCTAssertNil(book.stageProgress(for: .need, balance: 0))
    }

    func testStagesRoundTripAndHandWrittenSingleNumber() throws {
        var book = JarBook(startedAt: day(2027, 1, 1))
        book.targets = [.save: [30_000, 50_000], .invest: [100_000]]
        let data = try XCTUnwrap(JarStore.encode(book))
        XCTAssertEqual(JarStore.decode(data), book)
        let json = #"{ "startedAt": "2027-01-01", "targets": { "儲蓄": 80000, "invest": [10000, 30000] } }"#
        let hand = try XCTUnwrap(JarStore.decode(Data(json.utf8)))
        XCTAssertEqual(hand.stages(for: .save), [80_000])
        XCTAssertEqual(hand.stages(for: .invest), [10_000, 30_000])
    }

    // MARK: jars.json

    func testRoundTripThroughStoreEncoding() throws {
        var book = JarBook(startedAt: day(2027, 1, 1), opening: [.save: 20_000])
        book.incomes = [JarIncome(date: day(2027, 1, 2), amount: 1_000, note: "家教", split: JarRatios.default.split(1_000))]
        book.fixed = [JarFixed(name: "學貸", amount: 3_000, day: 5, start: day(2027, 1, 1), end: day(2030, 6, 5), tickedSince: day(2027, 1, 1))]
        book.goals = [JarGoal(name: "相機", amount: 30_000)]
        let data = try XCTUnwrap(JarStore.encode(book))
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains(#""need" : 500"#), json)
        XCTAssertEqual(JarStore.decode(data), book)
    }

    func testHandWrittenFileWithChineseJarNamesPlainDatesAndOneBrokenEntry() throws {
        let json = """
        {
          "startedAt": "2027-01-01",
          "opening": { "玩樂": 800 },
          "incomes": [
            { "date": "2027-01-03", "amount": 10000 },
            { "date": "2027-01-04", "amount": 500, "split": { "儲蓄": 500 } },
            { "amount": "壞掉的一筆" }
          ],
          "fixed": [ { "name": "Netflix", "amount": 390, "day": 40, "jar": "玩樂" } ],
          "categoryJars": { "娛樂": "fun", "旅行": "玩樂", "亂寫": "不存在" }
        }
        """
        let book = try XCTUnwrap(JarStore.decode(Data(json.utf8)))
        XCTAssertEqual(book.ratios, .default)
        XCTAssertEqual(book.opening[.fun], 800)
        XCTAssertEqual(book.incomes.count, 2)
        XCTAssertEqual(book.incomes[0].split, JarRatios.default.split(10_000))   // 沒寫 split → 照預設比例
        XCTAssertFalse(book.incomes[1].isSplit)
        XCTAssertEqual(book.fixed.first?.day, 31)
        XCTAssertEqual(book.fixed.first?.jar, .fun)
        XCTAssertEqual(book.categoryJars, ["娛樂": .fun, "旅行": .fun])
    }
}
