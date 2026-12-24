import Foundation

/// 日記分頁「今天的時間軸」的版面：一天的事件 → 每一塊的位置與高度。
///
/// 純計算、不碰畫面。三件事在這裡決定，view 只負責畫：
///   1. **範圍自適應**：預設 08–22；有更早或更晚的事件就往外延伸到整點。
///   2. **壓縮不捲動**：軸的總高度固定＝給的高度，每小時的點數＝高度 ÷ 小時數；
///      壓到 `minPointsPerHour` 以下才改成可捲動（這時每小時固定用下限值）。
///   3. **重疊排欄**：時間重疊的事件並排成幾欄，不互相蓋住；沒重疊的那段時間填滿整個寬度（`Block.pieces`）。
///
/// 全天事件不進軸（月曆欄的清單已經列了）；跨日的實例只取落在當天的那一段。
public struct DayTimelineLayout: Equatable, Sendable {
    /// 軸上的一塊：一個事件（或它落在當天的那一段）。
    public struct Block: Identifiable, Equatable, Sendable {
        public var id: UUID { event.id }
        public let event: CalendarEvent
        /// 落在當天的實際區間（跨日的已裁到當天）
        public let start: Date
        public let end: Date
        /// 距軸頂的點數與高度
        public let y: Double
        public let height: Double
        /// 重疊時的欄位：第 `column` 欄，共 `columnCount` 欄
        public let column: Int
        public let columnCount: Int
        /// 色塊的實際形狀，由上到下：只有真的重疊的那段時間才變窄，其他時間往旁邊填滿
        public let pieces: [Piece]

        public var minutes: Int { Int(end.timeIntervalSince(start) / 60) }
    }

    /// 色塊的一段：這段時間裡左右各到哪（0…1，整個可用寬度的比例）。`top`／`bottom` 從色塊自己的頂端量起。
    public struct Piece: Equatable, Sendable {
        public var top: Double
        public var bottom: Double
        public var left: Double
        public var right: Double

        public init(top: Double, bottom: Double, left: Double, right: Double) {
            self.top = top; self.bottom = bottom; self.left = left; self.right = right
        }
    }

    /// 兩塊之間（或範圍兩端）的空檔，只列夠長的。
    public struct Gap: Equatable, Sendable {
        public let start: Date
        public let end: Date
        public let y: Double
        public let height: Double

        public var minutes: Int { Int(end.timeIntervalSince(start) / 60) }
    }

    /// 可調的規則；預設值就是設計稿上的數字。
    public struct Rules: Equatable, Sendable {
        /// 沒有更早的事件時，軸從幾點開始
        public var defaultStartHour: Int
        /// 沒有更晚的事件時，軸到幾點結束
        public var defaultEndHour: Int
        /// 每小時最少幾點；再壓就改捲動
        public var minPointsPerHour: Double
        /// 空檔至少幾分鐘才列出來
        public var minGapMinutes: Int

        public init(defaultStartHour: Int = 8, defaultEndHour: Int = 22,
                    minPointsPerHour: Double = 24, minGapMinutes: Int = 60) {
            self.defaultStartHour = min(max(defaultStartHour, 0), 23)
            self.defaultEndHour = min(max(defaultEndHour, self.defaultStartHour + 1), 24)
            self.minPointsPerHour = max(minPointsPerHour, 1)
            self.minGapMinutes = max(minGapMinutes, 1)
        }
    }

    /// 這一天（當天 00:00）
    public let day: Date
    /// 軸的範圍（整點；`endHour` 最大 24）
    public let startHour: Int
    public let endHour: Int
    /// 每小時幾點
    public let pointsPerHour: Double
    /// 壓到下限了，view 要用 ScrollView
    public let scrolls: Bool
    public let blocks: [Block]
    public let gaps: [Gap]

    private let calendar: Calendar

    public var totalHeight: Double { Double(endHour - startHour) * pointsPerHour }
    /// 每個整點（標籤用；24 代表午夜，顯示時取 `% 24`）
    public var hours: [Int] { Array(startHour..<endHour) }
    /// 已排進軸的總分鐘（重疊的不重複算）
    public var scheduledMinutes: Int {
        mergedIntervals(blocks).reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
    }

    // MARK: - 建立

    public static func make(day: Date, events: [CalendarEvent], availableHeight: Double,
                            rules: Rules = Rules(), calendar: Calendar = .current) -> DayTimelineLayout {
        let dayStart = calendar.startOfDay(for: day)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)

        // 1. 裁到當天、丟掉全天與裁完沒長度的
        let clipped = clip(events, from: dayStart, to: dayEnd)

        // 2. 範圍：預設值往外撐到涵蓋最早／最晚的事件
        let range = hourRange(clipped.map { ($0.start, $0.end) }, dayStart: dayStart, rules: rules)
        let startHour = range.lowerBound, endHour = range.upperBound
        func hourFraction(_ date: Date) -> Double { date.timeIntervalSince(dayStart) / 3600 }

        // 3. 每小時幾點：高度 ÷ 小時數，壓到下限就改捲動
        let hours = Double(endHour - startHour)
        var pointsPerHour = max(availableHeight, 0) / hours
        var scrolls = false
        if pointsPerHour < rules.minPointsPerHour {
            pointsPerHour = rules.minPointsPerHour
            scrolls = true
        }
        func y(_ date: Date) -> Double { (hourFraction(date) - Double(startHour)) * pointsPerHour }

        // 4. 重疊排欄：同一群（區間連在一起）裡貪婪找第一個空的欄
        var blocks: [Block] = []
        var pending: [(event: CalendarEvent, start: Date, end: Date, column: Int)] = []
        var columnEnds: [Date] = []
        var clusterEnd: Date?
        func flush() {
            let count = max(columnEnds.count, 1)
            let spans = pending.map { ColumnSpan(top: y($0.start), bottom: y($0.end), column: $0.column) }
            for (p, span) in zip(pending, spans) {
                blocks.append(Block(event: p.event, start: p.start, end: p.end,
                                    y: span.top, height: span.bottom - span.top,
                                    column: p.column, columnCount: count,
                                    pieces: pieces(of: span, among: spans, columnCount: count)))
            }
            pending = []
            columnEnds = []
        }
        for item in clipped {
            if let end = clusterEnd, item.start >= end { flush(); clusterEnd = nil }
            let column = columnEnds.firstIndex { $0 <= item.start } ?? columnEnds.count
            if column == columnEnds.count { columnEnds.append(item.end) } else { columnEnds[column] = item.end }
            pending.append((item.event, item.start, item.end, column))
            clusterEnd = max(clusterEnd ?? item.end, item.end)
        }
        flush()

        // 5. 空檔：範圍頭尾與各群之間，夠長的才列
        let rangeStart = dayStart.addingTimeInterval(Double(startHour) * 3600)
        let rangeEnd = dayStart.addingTimeInterval(Double(endHour) * 3600)
        var gaps: [Gap] = []
        var cursor = rangeStart
        for busy in mergedIntervals(blocks) + [(start: rangeEnd, end: rangeEnd)] {
            let gapEnd = min(busy.start, rangeEnd)
            if gapEnd.timeIntervalSince(cursor) >= Double(rules.minGapMinutes) * 60 {
                gaps.append(Gap(start: cursor, end: gapEnd, y: y(cursor), height: y(gapEnd) - y(cursor)))
            }
            cursor = max(cursor, busy.end)
        }

        return DayTimelineLayout(day: dayStart, startHour: startHour, endHour: endHour,
                                 pointsPerHour: pointsPerHour, scrolls: scrolls,
                                 blocks: blocks, gaps: gaps, calendar: calendar)
    }

    /// 一整週共用同一組小時刻度：範圍取七天裡最早到最晚的，每天各自排欄。
    public static func week(days: [Date], events: (Date) -> [CalendarEvent], availableHeight: Double,
                            rules: Rules = Rules(), calendar: Calendar = .current) -> [DayTimelineLayout] {
        let perDay = days.map { (day: $0, events: events($0)) }
        var shared = rules
        for (day, events) in perDay {
            let dayStart = calendar.startOfDay(for: day)
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
            let range = hourRange(clip(events, from: dayStart, to: dayEnd).map { ($0.start, $0.end) },
                                  dayStart: dayStart, rules: shared)
            shared.defaultStartHour = range.lowerBound
            shared.defaultEndHour = range.upperBound
        }
        return perDay.map {
            make(day: $0.day, events: $0.events, availableHeight: availableHeight, rules: shared, calendar: calendar)
        }
    }

    private static func clip(_ events: [CalendarEvent], from dayStart: Date,
                             to dayEnd: Date) -> [(event: CalendarEvent, start: Date, end: Date)] {
        events.compactMap { event -> (event: CalendarEvent, start: Date, end: Date)? in
            guard !event.isAllDay else { return nil }
            let s = max(event.start, dayStart), e = min(event.end, dayEnd)
            guard e > s else { return nil }
            return (event, s, e)
        }
        .sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            return a.end > b.end   // 同時開始的，長的排前面才能佔第一欄
        }
    }

    private static func hourRange(_ spans: [(start: Date, end: Date)], dayStart: Date, rules: Rules) -> ClosedRange<Int> {
        func hourFraction(_ date: Date) -> Double { date.timeIntervalSince(dayStart) / 3600 }
        var startHour = rules.defaultStartHour
        var endHour = rules.defaultEndHour
        if let earliest = spans.map(\.start).min() {
            startHour = min(startHour, Int(hourFraction(earliest).rounded(.down)))
        }
        if let latest = spans.map(\.end).max() {
            endHour = max(endHour, Int(hourFraction(latest).rounded(.up)))
        }
        startHour = max(startHour, 0)
        endHour = min(max(endHour, startHour + 1), 24)
        return startHour...endHour
    }

    private struct ColumnSpan {
        let top: Double
        let bottom: Double
        let column: Int
    }

    /// 每段固定待在自己的欄；某段時間裡旁邊的欄空著就往外填滿。寬度一樣的相鄰段合併。
    private static func pieces(of span: ColumnSpan, among group: [ColumnSpan], columnCount: Int) -> [Piece] {
        let cuts = Set(group.flatMap { [$0.top, $0.bottom] }).filter { $0 >= span.top && $0 <= span.bottom }.sorted()
        let count = Double(columnCount)
        var result: [Piece] = []
        for (top, bottom) in zip(cuts, cuts.dropFirst()) {
            let busy = group.filter { $0.top <= top && $0.bottom >= bottom }.map(\.column)
            let left = busy.contains { $0 < span.column } ? Double(span.column) / count : 0
            let right = busy.filter { $0 > span.column }.min().map { Double($0) / count } ?? 1
            if let last = result.last, last.left == left, last.right == right {
                result[result.count - 1].bottom = bottom - span.top
            } else {
                result.append(Piece(top: top - span.top, bottom: bottom - span.top, left: left, right: right))
            }
        }
        return result
    }

    // MARK: - 座標 ↔ 時間

    /// 某個時刻在軸上的位置（超出範圍就夾在兩端）。
    public func y(for date: Date) -> Double {
        let hours = date.timeIntervalSince(day) / 3600 - Double(startHour)
        return min(max(hours, 0), Double(endHour - startHour)) * pointsPerHour
    }

    // MARK: - 拖色塊

    /// 色塊整塊往下拖 `dy` 點（往上為負）之後的新時段：長度不變、開始時刻對齊 `snapMinutes`、
    /// 不跑出軸的範圍。跨日的事件（色塊被裁過）不能拖，回 nil；沒動到也回 nil。
    public func moving(_ block: Block, by dy: Double, snapMinutes: Int = 15) -> (start: Date, end: Date)? {
        guard block.start == block.event.start, block.end == block.event.end else { return nil }
        let duration = block.end.timeIntervalSince(block.start)
        let rangeStart = day.addingTimeInterval(Double(startHour) * 3600)
        let rangeEnd = day.addingTimeInterval(Double(endHour) * 3600)
        guard duration > 0, duration <= rangeEnd.timeIntervalSince(rangeStart) else { return nil }
        let raw = block.start.addingTimeInterval(dy / pointsPerHour * 3600)
        var start = snapped(raw, minutes: snapMinutes)
        start = min(max(start, rangeStart), rangeEnd.addingTimeInterval(-duration))
        guard start != block.start else { return nil }
        return (start, start.addingTimeInterval(duration))
    }

    /// 拉色塊底邊 `dy` 點之後的新時段：只改結束時刻（對齊 `snapMinutes`），至少留一格、不超出範圍。
    public func resizing(_ block: Block, by dy: Double, snapMinutes: Int = 15) -> (start: Date, end: Date)? {
        guard block.start == block.event.start, block.end == block.event.end else { return nil }
        let rangeEnd = day.addingTimeInterval(Double(endHour) * 3600)
        let raw = block.end.addingTimeInterval(dy / pointsPerHour * 3600)
        var end = snapped(raw, minutes: snapMinutes)
        end = min(max(end, block.start.addingTimeInterval(Double(max(snapMinutes, 1)) * 60)), max(rangeEnd, block.end))
        guard end != block.end else { return nil }
        return (block.start, end)
    }

    /// 把 `minutes` 長的一段放在 `y`（這段的頂端）：開始時刻對齊 `snapMinutes`，整段留在軸的範圍裡。
    /// 從清單拖一件事進來、或把色塊拖到別天時用。
    public func slot(at y: Double, minutes: Int, snapMinutes: Int = 15) -> (start: Date, end: Date) {
        let duration = Double(max(minutes, snapMinutes)) * 60
        let rangeStart = day.addingTimeInterval(Double(startHour) * 3600)
        let rangeEnd = day.addingTimeInterval(Double(endHour) * 3600)
        let raw = rangeStart.addingTimeInterval(y / pointsPerHour * 3600)
        let start = max(min(snapped(raw, minutes: snapMinutes), rangeEnd.addingTimeInterval(-duration)), rangeStart)
        return (start, start.addingTimeInterval(duration))
    }

    private func snapped(_ date: Date, minutes: Int) -> Date {
        let snap = Double(max(minutes, 1)) * 60
        let seconds = date.timeIntervalSince(day)
        return day.addingTimeInterval((seconds / snap).rounded() * snap)
    }

    /// 軸上某個位置對應的時刻，對齊到 `snapMinutes`（拖放用），夾在範圍內。
    public func date(at y: Double, snapMinutes: Int = 15) -> Date {
        let snap = Double(max(snapMinutes, 1)) * 60
        let seconds = (Double(startHour) + min(max(y, 0), totalHeight) / pointsPerHour) * 3600
        let snapped = (seconds / snap).rounded() * snap
        let clamped = min(max(snapped, Double(startHour) * 3600), Double(endHour) * 3600)
        return day.addingTimeInterval(clamped)
    }

    /// 這一天的結束（隔天 00:00），拖放時算結束時間不要超過它。
    public var dayEnd: Date {
        calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
    }

    // MARK: - Equatable（Calendar 不比）

    public static func == (lhs: DayTimelineLayout, rhs: DayTimelineLayout) -> Bool {
        lhs.day == rhs.day && lhs.startHour == rhs.startHour && lhs.endHour == rhs.endHour
            && lhs.pointsPerHour == rhs.pointsPerHour && lhs.scrolls == rhs.scrolls
            && lhs.blocks == rhs.blocks && lhs.gaps == rhs.gaps
    }
}

/// 把區間合併成不重疊的幾段（已依開始時間排序）。
private func mergedIntervals(_ blocks: [DayTimelineLayout.Block]) -> [(start: Date, end: Date)] {
    var result: [(start: Date, end: Date)] = []
    for b in blocks.sorted(by: { $0.start < $1.start }) {
        if let last = result.last, b.start <= last.end {
            result[result.count - 1].end = max(last.end, b.end)
        } else {
            result.append((b.start, b.end))
        }
    }
    return result
}
