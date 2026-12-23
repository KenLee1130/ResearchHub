// 守堆疊條明細（HubCore StackBreakdown、JarIncome.splitLines）：順序跟條上的段一致、0 的不列、
// 同一項多筆合併並記筆數、超過 5 列先收起來。
import XCTest
@testable import HubCore

final class StackBreakdownTests: XCTestCase {
    func testIncomeSplitLinesFollowTheBarOrder() {
        let income = JarIncome(date: .now, amount: 19_500,
                               split: [.fun: 2_925, .invest: 3_900, .need: 9_750, .save: 2_925])
        XCTAssertEqual(income.splitLines.map(\.key), [.need, .invest, .save, .fun])
        XCTAssertEqual(income.splitLines.map(\.amount), [9_750, 3_900, 2_925, 2_925])
        XCTAssertEqual(income.splitLines.map(\.amount).reduce(0, +), income.amount)

        // 只放進一個罐子（沒分配）：只有一列
        let refund = JarIncome(date: .now, amount: 500, split: [.need: 500, .fun: 0])
        XCTAssertEqual(refund.splitLines, [BreakdownLine(key: .need, amount: 500)])
    }

    func testSameItemIsMergedWithACount() {
        let lines = StackBreakdown.lines([(key: "午餐", amount: 120), (key: "書", amount: 450),
                                          (key: "午餐", amount: 80), (key: "空的", amount: 0)])
        XCTAssertEqual(lines, [BreakdownLine(key: "午餐", amount: 200, count: 2),
                               BreakdownLine(key: "書", amount: 450)])
    }

    func testMoreThanFiveLinesCollapse() {
        let lines = StackBreakdown.lines((1...7).map { (key: $0, amount: Double($0)) })
        let folded = StackBreakdown.visible(lines, expanded: false)
        XCTAssertEqual(folded.lines.map(\.key), [1, 2, 3, 4, 5])
        XCTAssertEqual(folded.hidden, 2)
        XCTAssertEqual(StackBreakdown.visible(lines, expanded: true).lines.count, 7)
        XCTAssertEqual(StackBreakdown.visible(Array(lines.prefix(5)), expanded: false).hidden, 0)
    }
}
