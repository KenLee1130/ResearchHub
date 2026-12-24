import Foundation

/// 日記分頁「今天的時間軸」的版面：一天的事件 → 每一塊的位置與高度。
///
/// 純計算、不碰畫面。三件事在這裡決定，view 只負責畫：
///   1. **範圍自適應**：08–22 固定顯示；其他時間只顯示有事件或專注的那幾個小時，沒事的收起來（`segments`）。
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

    /// 色塊裡已經過去的一段。`top`／`bottom` 從色塊自己的頂端量起。
    public struct ElapsedPart: Equatable, Sendable {
        public let top: Double
        public let bottom: Double
        /// 這段時間有番茄鐘
        public let hasFocus: Bool
    }

    /// 兩塊之間（或範圍兩端）的空檔，只列夠長的。
    public struct Gap: Equatable, Sendable {
        public let start: Date
        public let end: Date
        public let y: Double
        public let height: Double

        public var minutes: Int { Int(end.timeIntervalSince(start) / 60) }
    }

    /// 軸上連續顯示的一段小時；兩段之間是收起來的時間。
    public struct Segment: Equatable, Sendable {
        public let startHour: Int
        public let endHour: Int
        /// 這段頂端距軸頂的點數
        public let y: Double
    }

    /// 一條整點線
    public struct HourMark: Equatable, Sendable {
        public let hour: Int
        public let y: Double
    }

    /// 可調的規則；預設值就是設計稿上的數字。
    public struct Rules: Equatable, Sendable {
        /// 固定顯示的範圍從幾點開始
        public var defaultStartHour: Int
        /// 固定顯示的範圍到幾點結束
        public var defaultEndHour: Int
        /// 每小時最少幾點；再壓就改捲動
        public var minPointsPerHour: Double
        /// 空檔至少幾分鐘才列出來
        public var minGapMinutes: Int
        /// 收起來的一段時間在軸上佔幾點高（放得下上下兩個小時數字）
        public var foldHeight: Double

        public init(defaultStartHour: Int = 8, defaultEndHour: Int = 22,
                    minPointsPerHour: Double = 24, minGapMinutes: Int = 60, foldHeight: Double = 18) {
            self.defaultStartHour = min(max(defaultStartHour, 0), 23)
            self.defaultEndHour = min(max(defaultEndHour, self.defaultStartHour + 1), 24)
            self.minPointsPerHour = max(minPointsPerHour, 1)
            self.minGapMinutes = max(minGapMinutes, 1)
            self.foldHeight = max(foldHeight, 0)
        }
    }

    /// 這一天（當天 00:00）
    public let day: Date
    /// 顯示出來的時間，由早到晚，至少一段
    public let segments: [Segment]
    /// 收起來的一段佔幾點高
    public let foldHeight: Double
    /// 每小時幾點
    public let pointsPerHour: Double
    /// 壓到下限了，view 要用 ScrollView
    public let scrolls: Bool
    public let blocks: [Block]
    public let gaps: [Gap]

    private let calendar: Calendar

    /// 軸的頭尾（整點；`endHour` 最大 24）
    public var startHour: Int { segments[0].startHour }
    public var endHour: Int { segments[segments.count - 1].endHour }
    public var totalHeight: Double { bottom(of: segments[segments.count - 1]) }
    /// 每條整點線，收起來的地方上下各一條；軸的最底下不算
    public var hourMarks: [HourMark] {
        segments.flatMap { segment in
            (segment.startHour...segment.endHour).map {
                HourMark(hour: $0, y: segment.y + Double($0 - segment.startHour) * pointsPerHour)
            }
        }.dropLast()
    }
    /// 每個收起來的地方，頂端距軸頂的點數
    public var folds: [Double] { segments.dropLast().map(bottom(of:)) }

    private func bottom(of segment: Segment) -> Double {
        segment.y + Double(segment.endHour - segment.startHour) * pointsPerHour
    }
    /// 已排進軸的總分鐘（重疊的不重複算）
    public var scheduledMinutes: Int {
        mergedIntervals(blocks).reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
    }

    // MARK: - 建立

    /// `focus` 是當天的專注紀錄：固定範圍以外，有專注的時段也要顯示。
    public static func make(day: Date, events: [CalendarEvent], focus: [DateInterval] = [], availableHeight: Double,
                            rules: Rules = Rules(), calendar: Calendar = .current) -> DayTimelineLayout {
        make(day: day, events: events, hours: shownHours(day: day, events: events, focus: focus, rules: rules, calendar: calendar),
             availableHeight: availableHeight, rules: rules, calendar: calendar)
    }

    private static func make(day: Date, events: [CalendarEvent], hours: Set<Int>, availableHeight: Double,
                             rules: Rules, calendar: Calendar) -> DayTimelineLayout {
        let (dayStart, dayEnd) = bounds(of: day, calendar: calendar)

        // 1. 裁到當天、丟掉全天與裁完沒長度的
        let clipped = clip(events, from: dayStart, to: dayEnd)

        // 2. 每小時幾點：扣掉收起來的地方，剩下的高度 ÷ 顯示的小時數，壓到下限就改捲動
        let runs = contiguousRuns(hours)
        var pointsPerHour = max(availableHeight - Double(runs.count - 1) * rules.foldHeight, 0) / Double(hours.count)
        var scrolls = false
        if pointsPerHour < rules.minPointsPerHour {
            pointsPerHour = rules.minPointsPerHour
            scrolls = true
        }

        // 3. 每段連續的小時放在哪
        var segments: [Segment] = []
        var top = 0.0
        for run in runs {
            segments.append(Segment(startHour: run.lowerBound, endHour: run.upperBound, y: top))
            top += Double(run.count) * pointsPerHour + rules.foldHeight
        }
        func y(_ date: Date) -> Double {
            position(of: date.timeIntervalSince(dayStart) / 3600, in: segments, pointsPerHour: pointsPerHour)
        }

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

        // 5. 空檔：每段顯示的時間裡，頭尾與各群之間夠長的才列（收起來的時間不算）
        let busy = mergedIntervals(blocks)
        var gaps: [Gap] = []
        for segment in segments {
            let segmentEnd = dayStart.addingTimeInterval(Double(segment.endHour) * 3600)
            var cursor = dayStart.addingTimeInterval(Double(segment.startHour) * 3600)
            for interval in busy.filter({ $0.end > cursor && $0.start < segmentEnd }) + [(start: segmentEnd, end: segmentEnd)] {
                if interval.start.timeIntervalSince(cursor) >= Double(rules.minGapMinutes) * 60 {
                    gaps.append(Gap(start: cursor, end: interval.start, y: y(cursor), height: y(interval.start) - y(cursor)))
                }
                cursor = max(cursor, interval.end)
            }
        }

        return DayTimelineLayout(day: dayStart, segments: segments, foldHeight: rules.foldHeight,
                                 pointsPerHour: pointsPerHour, scrolls: scrolls,
                                 blocks: blocks, gaps: gaps, calendar: calendar)
    }

    /// 一整週共用同一組小時刻度：七天裡任何一天有事件的小時都顯示，每天各自排欄。
    public static func week(days: [Date], events: (Date) -> [CalendarEvent], availableHeight: Double,
                            rules: Rules = Rules(), calendar: Calendar = .current) -> [DayTimelineLayout] {
        let perDay = days.map { (day: $0, events: events($0)) }
        let shared = perDay.reduce(into: Set<Int>()) {
            $0.formUnion(shownHours(day: $1.day, events: $1.events, focus: [], rules: rules, calendar: calendar))
        }
        return perDay.map {
            make(day: $0.day, events: $0.events, hours: shared, availableHeight: availableHeight, rules: rules, calendar: calendar)
        }
    }

    private static func bounds(of day: Date, calendar: Calendar) -> (start: Date, end: Date) {
        let start = calendar.startOfDay(for: day)
        return (start, calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400))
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

    /// 要顯示哪幾個小時（9 代表 9:00–10:00）：固定範圍，加上事件與專注碰到的每個小時。
    private static func shownHours(day: Date, events: [CalendarEvent], focus: [DateInterval], rules: Rules,
                                   calendar: Calendar) -> Set<Int> {
        let (dayStart, dayEnd) = bounds(of: day, calendar: calendar)
        let spans = clip(events, from: dayStart, to: dayEnd).map { ($0.start, $0.end) } + focus.map { ($0.start, $0.end) }
        var hours = Set(rules.defaultStartHour..<rules.defaultEndHour)
        for (start, end) in spans {
            let first = max(Int((start.timeIntervalSince(dayStart) / 3600).rounded(.down)), 0)
            let last = min(Int((end.timeIntervalSince(dayStart) / 3600).rounded(.up)), 24)
            if first < last { hours.formUnion(first..<last) }
        }
        return hours
    }

    private static func contiguousRuns(_ hours: Set<Int>) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        for hour in hours.sorted() {
            if let last = runs.last, last.upperBound == hour {
                runs[runs.count - 1] = last.lowerBound..<hour + 1
            } else {
                runs.append(hour..<hour + 1)
            }
        }
        return runs
    }

    /// 當天第 `hour` 小時（可小數）在軸上的位置；收起來的時刻落在那個摺處的頂端，超出軸就夾在兩端。
    private static func position(of hour: Double, in segments: [Segment], pointsPerHour: Double) -> Double {
        var result = 0.0
        for segment in segments where hour >= Double(segment.startHour) {
            result = segment.y + (min(hour, Double(segment.endHour)) - Double(segment.startHour)) * pointsPerHour
        }
        return result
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

    /// 某個時刻在軸上的位置（收起來的時刻落在摺處頂端，超出範圍就夾在兩端）。
    public func y(for date: Date) -> Double {
        Self.position(of: date.timeIntervalSince(day) / 3600, in: segments, pointsPerHour: pointsPerHour)
    }

    /// 色塊已經過去的部分，照有沒有番茄鐘切成一段一段；還沒到的不列。`focus` 由早到晚、不重疊。
    public func elapsedParts(of block: Block, focus: [DateInterval], now: Date) -> [ElapsedPart] {
        let limit = min(now, block.end)
        var parts: [ElapsedPart] = []
        var cursor = block.start
        func add(until end: Date, hasFocus: Bool) {
            guard end > cursor else { return }
            parts.append(ElapsedPart(top: y(for: cursor) - block.y, bottom: y(for: end) - block.y, hasFocus: hasFocus))
            cursor = end
        }
        for stretch in focus {
            add(until: min(stretch.start, limit), hasFocus: false)
            add(until: min(stretch.end, limit), hasFocus: true)
        }
        add(until: limit, hasFocus: false)
        return parts
    }

    /// 軸上這個位置屬於哪一段；落在摺處就給比較近的那段。
    private func segment(at y: Double) -> Segment {
        segments.first { y <= bottom(of: $0) + foldHeight / 2 } ?? segments[segments.count - 1]
    }

    /// 某一段的頭尾時刻
    private func range(of segment: Segment) -> (start: Date, end: Date) {
        (day.addingTimeInterval(Double(segment.startHour) * 3600), day.addingTimeInterval(Double(segment.endHour) * 3600))
    }

    // MARK: - 拖色塊

    /// 色塊整塊往下拖 `dy` 點（往上為負）之後的新時段：長度不變、開始時刻對齊 `snapMinutes`、
    /// 不跑出軸的範圍，也不跨進收起來的時間。跨日的事件（色塊被裁過）不能拖，回 nil；沒動到也回 nil。
    public func moving(_ block: Block, by dy: Double, snapMinutes: Int = 15) -> (start: Date, end: Date)? {
        guard block.start == block.event.start, block.end == block.event.end else { return nil }
        let start = self.start(at: block.y + dy, duration: block.end.timeIntervalSince(block.start), snapMinutes: snapMinutes)
        guard start != block.start else { return nil }
        return (start, start.addingTimeInterval(block.end.timeIntervalSince(block.start)))
    }

    /// 拉色塊底邊 `dy` 點之後的新時段：只改結束時刻（對齊 `snapMinutes`），至少留一格、不超出範圍。
    public func resizing(_ block: Block, by dy: Double, snapMinutes: Int = 15) -> (start: Date, end: Date)? {
        guard block.start == block.event.start, block.end == block.event.end else { return nil }
        let end = max(date(at: block.y + block.height + dy, snapMinutes: snapMinutes),
                      block.start.addingTimeInterval(Double(max(snapMinutes, 1)) * 60))
        guard end != block.end else { return nil }
        return (block.start, end)
    }

    /// 把 `minutes` 長的一段放在 `y`（這段的頂端）：開始時刻對齊 `snapMinutes`，整段留在軸的範圍裡。
    /// 從清單拖一件事進來、或把色塊拖到別天時用。
    public func slot(at y: Double, minutes: Int, snapMinutes: Int = 15) -> (start: Date, end: Date) {
        let duration = Double(max(minutes, snapMinutes)) * 60
        let start = self.start(at: y, duration: duration, snapMinutes: snapMinutes)
        return (start, start.addingTimeInterval(duration))
    }

    /// 頂端放在 `y` 的一段從幾點開始：整段留在那一段顯示的時間裡；比它還長就從頭放起，但不超過半夜。
    private func start(at y: Double, duration: TimeInterval, snapMinutes: Int) -> Date {
        let segment = self.segment(at: y)
        let (first, last) = range(of: segment)
        let raw = first.addingTimeInterval((y - segment.y) / pointsPerHour * 3600)
        let start = max(min(snapped(raw, minutes: snapMinutes), last.addingTimeInterval(-duration)), first)
        return max(min(start, day.addingTimeInterval(86_400 - duration)), day)
    }

    private func snapped(_ date: Date, minutes: Int) -> Date {
        let snap = Double(max(minutes, 1)) * 60
        let seconds = date.timeIntervalSince(day)
        return day.addingTimeInterval((seconds / snap).rounded() * snap)
    }

    /// 軸上某個位置對應的時刻，對齊到 `snapMinutes`（拖放用），夾在顯示的時間裡。
    public func date(at y: Double, snapMinutes: Int = 15) -> Date {
        let segment = self.segment(at: y)
        let (first, last) = range(of: segment)
        let raw = first.addingTimeInterval((y - segment.y) / pointsPerHour * 3600)
        return min(max(snapped(raw, minutes: snapMinutes), first), last)
    }

    /// 這一天的結束（隔天 00:00），拖放時算結束時間不要超過它。
    public var dayEnd: Date {
        calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
    }

    // MARK: - Equatable（Calendar 不比）

    public static func == (lhs: DayTimelineLayout, rhs: DayTimelineLayout) -> Bool {
        lhs.day == rhs.day && lhs.segments == rhs.segments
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
