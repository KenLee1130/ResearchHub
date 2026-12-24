import Foundation

/// 色塊的外框與字要放哪裡。
///
/// 重疊的色塊只在重疊的那段時間變窄，所以形狀可能是 L 形、凸字形。這裡從 `Block.pieces` 算出：
///   • `outline`：外框的角（依序繞一圈），view 把每個角修圓就是色塊；
///   • `text`：試每一個放得下的長方形，挑標題最好讀的那一個。
/// 量字寬要靠畫面的字型，由呼叫端傳 `measure` 進來，這裡維持純計算。
public enum TimelineBlockShape {
    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    }

    public struct Frame: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
    }

    // MARK: - 外框

    /// 外框的角，從右上開始順時針。四周各留一點縫，相鄰色塊才分得開。
    public static func outline(_ pieces: [DayTimelineLayout.Piece], width: Double,
                               sideInset: Double = 2, endInset: Double = 1) -> [Point] {
        guard !pieces.isEmpty else { return [] }
        let rows = pieces.map { (left: $0.left * width + sideInset, right: $0.right * width - sideInset,
                                 top: $0.top, bottom: $0.bottom) }
        var rightSide: [Point] = [], leftSide: [Point] = []
        for (i, row) in rows.enumerated() {
            let above = i > 0 ? rows[i - 1] : nil
            let below = i < rows.count - 1 ? rows[i + 1] : nil
            // 變寬的那一段才讓出縫：寬的往內縮，窄的往外補，兩段接起來不會斷
            let rightTop = above.map { row.top + (row.right > $0.right ? endInset : -endInset) } ?? row.top + endInset
            let rightBottom = below.map { row.bottom + ($0.right > row.right ? endInset : -endInset) } ?? row.bottom - endInset
            let leftTop = above.map { row.top + (row.left < $0.left ? endInset : -endInset) } ?? row.top + endInset
            let leftBottom = below.map { row.bottom + ($0.left < row.left ? endInset : -endInset) } ?? row.bottom - endInset
            rightSide += [Point(row.right, rightTop), Point(row.right, rightBottom)]
            leftSide += [Point(row.left, leftTop), Point(row.left, leftBottom)]
        }
        return simplified(rightSide + leftSide.reversed())
    }

    /// 去掉重複的點與落在直線中間的點。
    private static func simplified(_ points: [Point]) -> [Point] {
        let distinct = points.indices.filter { points[$0] != points[($0 + points.count - 1) % points.count] }.map { points[$0] }
        let n = distinct.count
        guard n > 2 else { return distinct }
        return distinct.indices.filter { i in
            let before = distinct[(i + n - 1) % n], here = distinct[i], after = distinct[(i + 1) % n]
            let vertical = before.x == here.x && here.x == after.x
            let horizontal = before.y == here.y && here.y == after.y
            return !vertical && !horizontal
        }
        .map { distinct[$0] }
    }

    // MARK: - 字

    public enum TextStyle: Equatable, Sendable {
        /// 一行：標題，後面放得下就加開始時間
        case oneLine(showsStart: Bool)
        /// 折成幾行，下面放得下就加時間
        case wrapped(lines: Int, time: TimeLabel)
        /// 太窄：中文一字一行、英文整個字轉向。每個元素是一行
        case upright([String])
    }

    public enum TimeLabel: Equatable, Sendable { case none, start, range }

    public struct TextPlacement: Equatable, Sendable {
        public let style: TextStyle
        public let frame: Frame
    }

    /// 色塊裡的字。全部是點數；行高 16、直排中文一字 15。
    /// - Parameters:
    ///   - title: 標題
    ///   - range: 「10:00–12:00」那行（可帶番茄數）；`start` 是「10:00」
    ///   - measure: 這段字畫出來多寬
    public static func text(title: String, range: String, start: String,
                            pieces: [DayTimelineLayout.Piece], width: Double, isShort: Bool,
                            measure: (String) -> Double) -> TextPlacement? {
        let titleWidth = measure(title)
        let startWidth = measure(start)
        let rangeWidth = measure(range)
        let longestWord = unbreakableUnits(title).map(measure).max() ?? titleWidth
        let upright = uprightUnits(title)

        var best: (placement: TextPlacement, score: Double)?
        for first in pieces.indices {
            var left = 0.0, right = 1.0
            for last in first..<pieces.count {
                // 這個長方形橫跨第 first…last 段，所以只能用它們共同的寬度
                left = max(left, pieces[last].left)
                right = min(right, pieces[last].right)
                let padding = (right - left) * width < 30 ? 3.0 : 7.0
                let x = left * width + padding
                let w = right * width - padding + 1 - x
                let y = isShort ? 1 : pieces[first].top + (first > 0 ? 4 : 3)
                let h = pieces[last].bottom - (isShort ? 1 : 3) - y
                guard w >= 11, h >= 9 else { continue }

                let style: TextStyle
                var score: Double
                if h < 30 {
                    let showsStart = titleWidth + 6 + startWidth <= w
                    style = .oneLine(showsStart: showsStart)
                    score = showsStart ? 88 : titleWidth <= w ? 73 : 15 + 30 * w / titleWidth
                } else if longestWord <= w {
                    let needed = max(Int((titleWidth / w * 1.1).rounded(.up)), 1)
                    let time: TimeLabel = rangeWidth <= w ? .range : startWidth <= w ? .start : .none
                    let room = Int(h / 16) - (time == .none ? 0 : 1)
                    let lines = max(1, min(needed, room))
                    style = .wrapped(lines: lines, time: time)
                    score = needed <= lines ? 80 : 45 * Double(lines) / Double(needed)
                    score += time == .range ? 12 : time == .start ? 6 : 0
                    score -= Double(min(needed, 6)) * 3
                } else {
                    func height(_ unit: String) -> Double { isCJK(unit) ? 15 : measure(unit) + 5 }
                    let total = upright.reduce(0) { $0 + height($1) }
                    let limit = h - (total > h ? 12 : 0)
                    var used = 0.0
                    var shown: [String] = []
                    for unit in upright {
                        if used + height(unit) > limit { break }
                        used += height(unit)
                        shown.append(unit)
                    }
                    if total > h { shown.append("…") }
                    style = .upright(shown)
                    score = min(1, used / max(total, 1)) * 55
                }
                score -= y / 8   // 一樣好讀時，越上面越好
                if best == nil || score > best!.score + 0.01 {
                    best = (TextPlacement(style: style, frame: Frame(x: x, y: y, width: w, height: h)), score)
                }
            }
        }
        return best?.placement
    }

    /// 中日韓文字與全形標點
    public static func isCJK(_ unit: String) -> Bool {
        (unit.unicodeScalars.first?.value ?? 0) >= 0x2E80
    }

    /// 折行時不能拆開的單位：英文一個字、中文最多兩個字（一行只剩一個字很難讀）。
    static func unbreakableUnits(_ text: String) -> [String] { split(text, cjkRun: 2) }

    /// 直排時的單位：中文一個字、英文一個字。
    static func uprightUnits(_ text: String) -> [String] { split(text, cjkRun: 1) }

    private static func split(_ text: String, cjkRun: Int) -> [String] {
        var units: [String] = []
        var current = ""
        var currentIsCJK = false
        func flush() { if !current.isEmpty { units.append(current); current = "" } }
        for character in text {
            if character.isWhitespace { flush(); continue }
            let cjk = isCJK(String(character))
            if cjk != currentIsCJK || (cjk && current.count >= cjkRun) { flush() }
            currentIsCJK = cjk
            current.append(character)
        }
        flush()
        return units.isEmpty ? [text] : units
    }
}
