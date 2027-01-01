#if os(macOS)
import SwiftUI
import AppKit
import HubCore
import HubStore
import UniformTypeIdentifiers

/// 日檢視左半邊的時間軸：小時數字、番茄藤、當天的色塊；過去的時間鋪斜線，藍色細線是現在。
/// 日記裡還沒排時段的待辦列在最上面，拖到軸上就排成事件（並把日記那一行搬進檔首規劃段）。
///
/// 範圍與座標全交給 `DayTimelineLayout`（HubCore，可測），色塊的樣子跟週檢視共用 `TimelineBlockView`。
struct DayTimelineView: View {
    /// 蕃茄鐘紀錄與正在跑的那段 → 番茄藤
    @Environment(PomodoroModel.self) private var pomodoro
    @AppStorage(PomodoroModel.SettingsKey.workMinutes) private var workMinutes = 25
    /// 預設範圍（設定可改）：沒有更早／更晚的事件時軸從幾點到幾點
    @AppStorage("timeline.startHour") private var defaultStartHour = 8
    @AppStorage("timeline.endHour") private var defaultEndHour = 22

    static let minWidth: CGFloat = 280

    let day: Date
    /// 當天的事件（重複的已展開）
    let events: [CalendarEvent]
    /// 當天日記裡的待辦行（正在編輯的用編輯器裡的文字）：挑出還沒排時段的給拖放
    let todoLines: [TodoLine]
    /// 色塊的顏色、圖示與做完了沒
    let style: (CalendarEvent) -> SessionStyle
    /// 點色塊 → 開事件編輯器
    let onOpen: (CalendarEvent) -> Void
    /// 待辦拖到軸上某個時刻（已對齊 15 分鐘）
    let onSchedule: (TodoLine, Date) -> Void
    /// 色塊拖到新時段（整塊平移或拉底邊，已對齊 15 分鐘）
    let onRetime: (CalendarEvent, Date, Date) -> Void
    /// 同一件事再排一段（按住 ⌥ 拖，或右鍵選單）
    let onCopy: (CalendarEvent, SessionCopy) -> Void

    /// 正在從清單拖的那一句（`.onDrag` 時記下，`performDrop` 就不必解 NSItemProvider）
    @State private var dragging: TodoLine?
    /// 拖曳經過軸時的落點預覽
    @State private var dropStart: Date?
    /// 點開詳情的那段專注（用開始時刻認，每分鐘重繪也不會跳掉）
    @State private var openFocus: Date?
    /// 正在拖的色塊：整塊平移或拉底邊，`dy` 是目前拖了幾點
    @State private var blockDrag: BlockDrag?

    private struct BlockDrag {
        enum Kind { case move, resize }
        let id: UUID
        let kind: Kind
        var dy: CGFloat
        /// 整塊拖的時候按著 ⌥：原本那段留著，放開多一段
        var isCopy = false
    }

    private let calendar = Calendar.current

    /// 小時數字＋藤的寬度，與藤攀的那條直線在哪
    private static let gutter: CGFloat = 66
    /// 小時數字的寬度；格線與斜線從這裡往右畫
    private static let hourWidth: CGFloat = 28
    private static let poleX: CGFloat = 45

    private var rules: DayTimelineLayout.Rules {
        DayTimelineLayout.Rules(defaultStartHour: defaultStartHour, defaultEndHour: defaultEndHour)
    }

    /// 還沒排時段、也還沒做完的待辦（帶層級；整組已排的不列，見 `TodoTree.unscheduled`）
    private var unscheduledRows: [(todo: TodoLine, depth: Int, childCount: Int)] {
        TodoTree.unscheduled(todoLines)
    }
    private var unscheduled: [TodoLine] { unscheduledRows.map(\.todo) }

    var body: some View {
        // 每分鐘重繪：現在線、斜線、空檔、正在長的藤都跟著走
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(spacing: 0) {
                if !unscheduled.isEmpty {
                    unscheduledList
                    Divider()
                }
                allDayRow
                GeometryReader { geo in
                    let layout = DayTimelineLayout.make(
                        day: day, events: events, availableHeight: geo.size.height - 16,
                        rules: rules, calendar: calendar)
                    ScrollView(.vertical) {
                        axis(layout, now: context.date, width: geo.size.width)
                            .padding(.vertical, 8)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .background(JournalPalette.grid)
        .hoverTipLayer()
    }

    @ViewBuilder private var allDayRow: some View {
        let allDay = events.filter(\.isAllDay)
        if !allDay.isEmpty {
            WrapLayout(spacing: 4) {
                ForEach(allDay) { event in
                    AllDayChip(event: event, style: style(event)) { onOpen(event) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
        }
    }

    // MARK: - 軸

    private func axis(_ layout: DayTimelineLayout, now: Date, width: CGFloat) -> some View {
        let isToday = calendar.isDateInToday(day)
        let isPast = layout.dayEnd <= now
        let blockLeft = Self.gutter
        let blockArea = max(width - blockLeft - 6, 10)
        let spans = pomodoro.focusSpans(on: day, now: now)

        return ZStack(alignment: .topLeading) {
            DiagonalHatch()
                .clipShape(PastRegion(columns: 1, fullColumns: isPast ? 1 : 0,
                                      todayHeight: isToday ? CGFloat(layout.y(for: now)) : nil))
                .padding(.leading, Self.hourWidth)
            hourMarks(layout, width: width)
            gaps(layout, now: now, isToday: isToday, isPast: isPast)

            TomatoVineView(
                plants: TomatoVine.plants(from: spans.map { .init(start: $0.start, end: $0.end, isLive: $0.live) }),
                layout: layout, poleX: Self.poleX)
            ForEach(spans, id: \.start) { focusSpot($0, layout: layout, now: now) }

            ForEach(layout.blocks) { block in
                blockView(block, layout: layout, width: blockArea)
                    .offset(x: blockLeft, y: block.y)
            }

            if let ghost = ghost(in: layout) {
                TimelineGhost(title: ghost.title, start: ghost.start, end: ghost.end, isCopy: blockDrag?.isCopy ?? false)
                    .frame(width: blockArea - 4, height: max(layout.y(for: ghost.end) - layout.y(for: ghost.start) - 2, 14))
                    .offset(x: blockLeft + 2, y: layout.y(for: ghost.start) + 1)
            }

            if isToday, now >= layout.date(at: 0), now <= layout.date(at: layout.totalHeight) {
                NowLine(now: now).offset(y: layout.y(for: now))
            }
        }
        .frame(width: width, height: layout.totalHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .onDrop(of: [.utf8PlainText, .plainText], delegate: TimelineDropDelegate(
            layout: layout,
            dropStart: $dropStart,
            performDrop: { start, providers in
                if let todo = dragging {
                    dragging = nil
                    onSchedule(todo, start)
                    return true
                }
                // 從日記編輯器直接拖一行（或選起來的字）進來：用文字對回當天還沒排時段的待辦
                guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) })
                else { return false }
                let candidates = unscheduled
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    guard let text = object as? String,
                          let todo = Self.matchTodo(text, in: candidates) else { return }
                    DispatchQueue.main.async { onSchedule(todo, start) }
                }
                return true
            }))
    }

    private func hourMarks(_ layout: DayTimelineLayout, width: CGFloat) -> some View {
        ForEach(layout.hours, id: \.self) { hour in
            let y = CGFloat(hour - layout.startHour) * layout.pointsPerHour
            JournalPalette.line.frame(width: width - Self.hourWidth, height: 1).offset(x: Self.hourWidth, y: y)
            // 數字置中在線上；第一條貼著上緣，往下挪一點
            Text(verbatim: "\(hour)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: Self.hourWidth - 5, height: 14, alignment: .trailing)
                .offset(y: hour == layout.startHour ? y - 1 : y - 7)
        }
    }

    @ViewBuilder private func gaps(_ layout: DayTimelineLayout, now: Date, isToday: Bool, isPast: Bool) -> some View {
        if !isPast {
            ForEach(Array(layout.gaps.enumerated()), id: \.offset) { _, gap in
                // 今天的空檔從現在起算
                let from = isToday ? max(now, gap.start) : gap.start
                let minutes = Int(gap.end.timeIntervalSince(from) / 60)
                if minutes >= 60 {
                    Text(L("空檔 \(JournalFormat.hours(minutes))"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .offset(x: Self.gutter + 6, y: (layout.y(for: from) + layout.y(for: gap.end)) / 2 - 7)
                }
            }
        }
    }

    // MARK: - 專注紀錄

    /// 藤本身是畫的，不能點；每段專注上面蓋一塊看不見的感應區：滑過說明、點一下看那段的內容。
    private func focusSpot(_ span: FocusSpan, layout: DayTimelineLayout, now: Date) -> some View {
        let top = layout.y(for: span.start)
        let height = max(layout.y(for: span.end) - top, 14)
        return Color.clear
            .frame(width: 38, height: height)
            .contentShape(Rectangle())
            .hoverTip(focusTip(span))
            .onTapGesture { openFocus = openFocus == span.start ? nil : span.start }
            .popover(isPresented: Binding(
                get: { openFocus == span.start },
                set: { if !$0, openFocus == span.start { openFocus = nil } }),
                     arrowEdge: .trailing) {
                FocusSpanDetailView(span: span,
                                    session: span.sessionID.flatMap { pomodoro.session(id: $0) },
                                    events: events, now: now)
            }
            .accessibilityAddTraits(.isButton)
            .offset(x: Self.poleX - 18, y: top)
    }

    private func focusTip(_ span: FocusSpan) -> String {
        let session = span.sessionID.flatMap { pomodoro.session(id: $0) }
        let minutes = Int(span.end.timeIntervalSince(span.start) / 60)
        let plan = (session?.plan ?? span.liveState?.plan ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let time = span.live
            ? L("正在專注，\(Self.timeText(span.start)) 開始，\(minutes) 分鐘")
            : L("專注 \(Self.rangeText(span.start, span.end))，\(minutes) 分鐘")
        return plan.isEmpty ? time : time + "\n" + plan
    }

    // MARK: - 色塊

    /// 跨日（被裁過）的色塊不能拖
    private func canDrag(_ block: DayTimelineLayout.Block) -> Bool {
        block.start == block.event.start && block.end == block.event.end
    }

    private func blockView(_ block: DayTimelineLayout.Block, layout: DayTimelineLayout, width: CGFloat) -> some View {
        let style = style(block.event)
        let draggable = canDrag(block)
        return TimelineBlockView(block: block, width: width, style: style, detail: pomodoroText(for: block))
            .opacity(blockDrag?.id == block.id && blockDrag?.isCopy == false ? 0.4 : 1)
            .hoverTip(JournalFormat.tip(block.event, status: style.status))
            .onTapGesture { onOpen(block.event) }
            .gesture(dragGesture(block, kind: .move, layout: layout), including: draggable ? .all : .subviews)
            .overlay(alignment: .bottomLeading) {
                if draggable {
                    ResizeHandle(piece: block.pieces.last, width: width)
                        .gesture(dragGesture(block, kind: .resize, layout: layout))
                }
            }
            .contextMenu { if draggable { SessionCopyMenu { onCopy(block.event, $0) } } }
            .accessibilityAction { onOpen(block.event) }
    }

    /// 拖整塊或拉底邊
    private func dragGesture(_ block: DayTimelineLayout.Block, kind: BlockDrag.Kind,
                             layout: DayTimelineLayout) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged {
                blockDrag = BlockDrag(id: block.id, kind: kind, dy: $0.translation.height,
                                      isCopy: kind == .move && NSEvent.modifierFlags.contains(.option))
            }
            .onEnded { value in
                // 是不是複製照最後畫出來的預覽，看到什麼就做什麼
                let isCopy = blockDrag?.isCopy ?? false
                let drag = BlockDrag(id: block.id, kind: kind, dy: value.translation.height, isCopy: isCopy)
                blockDrag = nil
                guard let result = target(of: drag, block: block, layout: layout) else { return }
                if isCopy {
                    onCopy(block.event, .at(start: result.start, end: result.end))
                } else {
                    onRetime(block.event, result.start, result.end)
                }
            }
    }

    /// 放開會變成什麼時段；沒動到回 nil
    private func target(of drag: BlockDrag, block: DayTimelineLayout.Block,
                        layout: DayTimelineLayout) -> (start: Date, end: Date)? {
        switch drag.kind {
        case .move: layout.moving(block, by: drag.dy)
        case .resize: layout.resizing(block, by: drag.dy)
        }
    }

    /// 落點預覽：正在拖的色塊，或從清單拖進來的待辦
    private func ghost(in layout: DayTimelineLayout) -> (title: String, start: Date, end: Date)? {
        if let drag = blockDrag, let block = layout.blocks.first(where: { $0.id == drag.id }) {
            let range = target(of: drag, block: block, layout: layout) ?? (block.start, block.end)
            return (block.event.title, range.start, range.end)
        }
        if let start = dropStart, let todo = dragging {
            let minutes = TodoTree.estimatedMinutes(of: todo, in: todoLines)
            return (todo.meta.cleanText, start, min(start.addingTimeInterval(Double(minutes) * 60), layout.dayEnd))
        }
        return nil
    }

    /// 「  🍅 1/5」：日記那一行記的已投入幾顆（`@pomo(n)`）／這段要幾顆（長度 ÷ 專注分鐘）。
    /// 沒記就不寫：旁邊的藤已經是實際專注的紀錄，寫 0 會以為沒做。
    private func pomodoroText(for block: DayTimelineLayout.Block) -> String {
        guard block.minutes > 0, workMinutes > 0 else { return "" }
        let total = Int((Double(block.minutes) / Double(workMinutes)).rounded(.up))
        let title = block.event.title.trimmingCharacters(in: .whitespaces)
        let exact = FileSystemStore.plannedCleanText(for: block.event)
        let line = todoLines.first { $0.meta.cleanText == exact } ?? todoLines.first {
            FileSystemStore.hasTimeRange($0.meta.cleanText) && $0.meta.cleanText.hasSuffix(" " + title)
        }
        guard let done = line?.meta.pomoDone, done > 0 else { return "" }
        return "  🍅 \(min(done, total))/\(total)"
    }

    // MARK: - 還沒排時段的待辦（拖進軸裡）

    private var unscheduledList: some View {
        let rows = unscheduledRows
        return VStack(alignment: .leading, spacing: 4) {
            Text("還沒排時段")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(rows, id: \.todo.lineIndex) { unscheduledRow($0.todo, depth: $0.depth, childCount: $0.childCount) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            // 有幾件就多高，最多四件半（看得出來還能捲）
            .frame(height: min(CGFloat(rows.count) * 28 - 4, 122))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func unscheduledRow(_ todo: TodoLine, depth: Int, childCount: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 9))
                .foregroundStyle(.quaternary)
            Text(verbatim: todo.meta.displayText)
                .font(.callout)
                .lineLimit(1)
            Spacer(minLength: 0)
            if childCount > 0 {
                // 母項：拖它＝整組排一塊
                Text("\(childCount) 項")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if childCount > 0 || todo.meta.estMinutes != nil {
                Text(verbatim: JournalFormat.hours(TodoTree.estimatedMinutes(of: todo, in: todoLines)))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.leading, CGFloat(min(depth, 3)) * 14)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(JournalPalette.side, in: JournalPalette.rounded())
        .contentShape(Rectangle())
        .help(childCount > 0
              ? "拖到下面的時間軸，整組排一塊（長度用 @est，沒有就子項加總）"
              : "拖到下面的時間軸排時段（長度用 @est，沒有就 1 小時）")
        .onDrag {
            dragging = todo
            return NSItemProvider(object: todo.meta.cleanText as NSString)
        }
    }

    /// 拖進來的文字（`- [ ] 整理 code`、或只選了「整理 code」）對回哪一個待辦
    nonisolated static func matchTodo(_ raw: String, in todos: [TodoLine]) -> TodoLine? {
        let line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? raw
        let text = line
            .replacingOccurrences(of: #"^\s*[-*+]\s*\[.\]\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return todos.first { $0.meta.cleanText == text }
            ?? todos.first { $0.meta.cleanText.hasPrefix(text) || text.hasPrefix($0.meta.cleanText) }
    }

    // MARK: - 文字

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    /// 09:30
    static func timeText(_ date: Date) -> String { clock.string(from: date) }

    static func rangeText(_ start: Date, _ end: Date) -> String {
        "\(clock.string(from: start))–\(clock.string(from: end))"
    }

    /// 90 → 1h30、120 → 2h、45 → 45m
    static func hoursText(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h\(String(format: "%02d", m))"
    }
}

/// 把拖曳位置換成時刻：經過時更新預覽，放開時交給 view 建事件。
/// 座標是 `.onDrop` 掛的那個 view（軸本身）的座標，所以 y 直接丟給 layout 換算。
private struct TimelineDropDelegate: DropDelegate {
    let layout: DayTimelineLayout
    @Binding var dropStart: Date?
    let performDrop: (Date, [NSItemProvider]) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.utf8PlainText, .plainText])
    }

    func dropEntered(info: DropInfo) {
        dropStart = layout.date(at: info.location.y)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        dropStart = layout.date(at: info.location.y)
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        dropStart = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let start = layout.date(at: info.location.y)
        dropStart = nil
        return performDrop(start, info.itemProviders(for: [.utf8PlainText, .plainText]))
    }
}
#endif
