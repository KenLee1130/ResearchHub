import Foundation

/// 堆疊條（多色分段條）下面的明細：一列一段，順序與條上的段一致。
/// 同一項出現多筆就合併成一列（金額加總、`count` 記筆數，畫面在名稱後標「×n」）；金額 0 或負的段條上不畫，這裡也不列。
public nonisolated struct BreakdownLine<Key: Hashable & Sendable>: Equatable, Sendable {
    public let key: Key
    public let amount: Double
    public let count: Int

    public init(key: Key, amount: Double, count: Int = 1) {
        self.key = key; self.amount = amount; self.count = count
    }
}

public nonisolated enum StackBreakdown {
    /// 明細先顯示幾列；超過的收在「顯示全部 (n)」後面
    public static let previewLimit = 5

    /// 依第一次出現的順序合併同一項。
    public static func lines<Key: Hashable & Sendable>(_ items: [(key: Key, amount: Double)]) -> [BreakdownLine<Key>] {
        var order: [Key] = []
        var sums: [Key: (amount: Double, count: Int)] = [:]
        for item in items where item.amount > 0 {
            if let s = sums[item.key] {
                sums[item.key] = (s.amount + item.amount, s.count + 1)
            } else {
                order.append(item.key)
                sums[item.key] = (item.amount, 1)
            }
        }
        return order.map { BreakdownLine(key: $0, amount: sums[$0]!.amount, count: sums[$0]!.count) }
    }

    /// 要顯示的列：沒展開時只取前 `previewLimit` 列；`hidden` 是收起來的列數（0 = 不必顯示「顯示全部」）。
    public static func visible<Key>(_ lines: [BreakdownLine<Key>], expanded: Bool) -> (lines: [BreakdownLine<Key>], hidden: Int) {
        guard !expanded, lines.count > previewLimit else { return (lines, 0) }
        return (Array(lines.prefix(previewLimit)), lines.count - previewLimit)
    }
}

extension JarIncome {
    /// 收入紀錄那條堆疊條的明細：照罐子順序（必要、投資、儲蓄、玩樂），跟條上的段一致。
    public var splitLines: [BreakdownLine<JarKind>] {
        StackBreakdown.lines(JarKind.allCases.map { (key: $0, amount: split[$0] ?? 0) })
    }
}
