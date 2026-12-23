// 守投資罐的購買紀錄（HubCore BuyParser、JarBook.purchases／investLayers）：
// 日記 @buy 的解析（補登日期、同一行多筆）、兩層金額（已買／還沒買、買超過）、跟 jars.json 舊的 investments 合併。
import XCTest
@testable import HubCore

final class JarBuyTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return c
    }()

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    func testParsesBuyLinesWithJournalDateByDefault() {
        let text = """
        - 買 0050 @buy(5000, 0050)
        - [x] 定期定額 @buy(3000, VOO) @buy(2000, 0056)
        - 午餐 @spend(120, 餐費)
        - 壞掉的 @buy(五千, 0050)
        """
        let p = BuyParser.purchases(in: text, day: day(2026, 12, 22), calendar: calendar)
        XCTAssertEqual(p.map(\.name), ["0050", "VOO", "0056"])
        XCTAssertEqual(p.map(\.amount), [5000, 3000, 2000])
        XCTAssertEqual(Set(p.map(\.date)), [day(2026, 12, 22)])
        XCTAssertEqual(p.map(\.note), ["買 0050", "定期定額", "定期定額"])
        XCTAssertEqual(p[1].source, .journal(day: day(2026, 12, 22), line: 1))
        XCTAssertEqual(TodoMeta.parse("定期定額 @buy(3000, VOO) @spend(5)").cleanText, "定期定額")
    }

    func testBackfillDate() {
        let journal = day(2026, 12, 22)
        func date(_ s: String) -> Date? {
            BuyParser.purchases(in: "- @buy(100, X, \(s))", day: journal, calendar: calendar).first?.date
        }
        XCTAssertEqual(date("12/20"), day(2026, 12, 20))
        XCTAssertEqual(date("2026-11-03"), day(2026, 11, 3))
        XCTAssertEqual(date("2025/7/1"), day(2025, 7, 1))
        // 只寫月日、比日記還晚 → 去年（補登的是過去）
        XCTAssertEqual(BuyParser.purchases(in: "- @buy(100, X, 12/30)", day: day(2027, 1, 2), calendar: calendar)
            .first?.date, day(2026, 12, 30))
        // 認不得的日期：當日記那天，錢不丟
        XCTAssertEqual(date("13/40"), journal)
        XCTAssertEqual(date("下週"), journal)
    }

    func testLineRoundTrips() {
        let today = day(2026, 12, 22)
        XCTAssertEqual(BuyParser.line(amount: 5000, name: "0050", on: today, calendar: calendar),
                       "- 買 0050 @buy(5000, 0050)")
        let back = BuyParser.line(amount: 5000, name: "0050", date: day(2026, 12, 20), on: today, calendar: calendar)
        XCTAssertEqual(back, "- 買 0050 @buy(5000, 0050, 12/20)")
        XCTAssertEqual(BuyParser.purchases(in: back, day: today, calendar: calendar).first?.date, day(2026, 12, 20))
        let lastYear = BuyParser.line(amount: 1.5, name: "A,(B)", date: day(2025, 3, 4), note: "補登",
                                      on: today, calendar: calendar)
        XCTAssertEqual(lastYear, "- 補登 @buy(1.5, A （B）, 2025-03-04)")
        XCTAssertEqual(BuyParser.purchases(in: lastYear, day: today, calendar: calendar).first?.date, day(2025, 3, 4))
    }

    func testLayersSplitTheSameWaterLevel() {
        let book = JarBook(startedAt: day(2026, 12, 2),
                           investments: [JarInvestment(date: day(2026, 12, 2), name: "0050", amount: 20_000)])
        let journal = BuyParser.purchases(in: "- @buy(1000, VOO)\n- @buy(500, VOO)", day: day(2026, 12, 22),
                                          calendar: calendar)
        let l = book.investLayers(funded: 23_900, journal: journal, asOf: day(2026, 12, 23), calendar: calendar)
        XCTAssertEqual(l.bought, 21_500)
        XCTAssertEqual(l.boughtShown, 21_500)
        XCTAssertEqual(l.unbought, 2_400)
        XCTAssertEqual(l.boughtShown + l.unbought, l.funded)
        XCTAssertFalse(l.isOver)
        // 同一天多筆都算、新的在上（同一天照行號），舊記法殿後
        XCTAssertEqual(book.purchases(journal: journal, calendar: calendar).map(\.amount), [1000, 500, 20_000])
        XCTAssertEqual(book.holdings(journal: journal).map(\.name), ["0050", "VOO"])
        XCTAssertEqual(book.invested(inMonthOf: day(2026, 12, 1), journal: journal, calendar: calendar), 21_500)
    }

    func testBoughtMoreThanFunded() {
        let book = JarBook(startedAt: day(2026, 12, 1))
        let journal = BuyParser.purchases(in: "- @buy(8000, 0050)", day: day(2026, 12, 10), calendar: calendar)
        let l = book.investLayers(funded: 5_000, journal: journal, asOf: day(2026, 12, 10), calendar: calendar)
        XCTAssertTrue(l.isOver)
        XCTAssertEqual(l.over, 3_000)
        XCTAssertEqual(l.unbought, 0)
        XCTAssertEqual(l.boughtShown, 5_000)
        XCTAssertEqual(l.boughtFraction, 1)
    }

    func testOnlyCountsFromStartedAtThroughToday() {
        let book = JarBook(startedAt: day(2026, 12, 2))
        let journal = BuyParser.purchases(in: "- @buy(100, A, 11/30)\n- @buy(200, B)\n- @buy(400, C, 12/31)",
                                          day: day(2026, 12, 10), calendar: calendar)
        // 12/31 比日記晚 → 解成去年的 12/31，在 startedAt 之前；11/30 也是
        let l = book.investLayers(funded: 1_000, journal: journal, asOf: day(2026, 12, 23), calendar: calendar)
        XCTAssertEqual(l.bought, 200)
        let future = BuyParser.purchases(in: "- @buy(300, D)", day: day(2026, 12, 30), calendar: calendar)
        XCTAssertEqual(book.investLayers(funded: 1_000, journal: future, asOf: day(2026, 12, 23),
                                         calendar: calendar).bought, 0)
    }
}
