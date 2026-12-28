#if os(macOS)
import SwiftUI
import AppKit
import Combine
import HubCore
import HubStore

/// 正在拖的東西與目前的落點。
struct BoardDrag {
    enum Payload {
        /// 清單上的一件事
        case item(PlanListRow)
        /// 一段行程；`grab` 是抓在離頂端幾點的地方
        case session(BoardSession, grab: CGFloat)
        /// 拉底邊改長度
        case resize(BoardSession)
    }

    struct Ghost: Equatable {
        let title: String
        let start: Date
        let end: Date
        var isCopy = false
    }

    let payload: Payload
    var location: CGPoint
    /// 放開會變成這樣；nil = 目前的位置放不下
    var ghost: Ghost?
    /// 在左邊清單上放開＝收回去
    var isOverList = false
    /// 拖一段行程時按著 ⌥：原本那段留著，放開多一段
    var isCopy = false

    var title: String {
        switch payload {
        case .item(let row): row.title
        case .session(let session, _), .resize(let session): session.event.title
        }
    }

    var session: BoardSession? {
        switch payload {
        case .item: nil
        case .session(let session, _), .resize(let session): session
        }
    }
}

/// 畫面上各塊的位置（`PlanBoardView.space` 座標）。畫的時候寫進來、拖曳時拿來換算，
/// 不是要顯示的狀態，所以用一般的 class，寫入不會觸發重畫。
@MainActor
final class BoardGeometry {
    /// 看得到的範圍與裡面的內容（會捲動，所以分開記）
    var viewport = CGRect.zero
    var content = CGRect.zero
    /// 週檢視每天的時間軸
    var layouts: [DayTimelineLayout] = []
    /// 月檢視的格子
    var dates: [Date] = []

    private func isVisible(_ point: CGPoint) -> Bool { viewport.contains(point) && content.width > 0 }

    /// 週檢視：這個位置是哪一天、那天的時間軸上多高
    func timeline(at point: CGPoint) -> (layout: DayTimelineLayout, y: CGFloat)? {
        guard isVisible(point), !layouts.isEmpty else { return nil }
        let column = Int((point.x - content.minX) / content.width * CGFloat(layouts.count))
        guard layouts.indices.contains(column) else { return nil }
        return (layouts[column], point.y - content.minY)
    }

    private var rowCount: Int { max(dates.count / 7, 1) }

    /// 月檢視：這個位置是哪一天
    func date(at point: CGPoint) -> Date? {
        guard isVisible(point), content.height > 0 else { return nil }
        let column = Int((point.x - content.minX) / content.width * 7)
        let row = Int((point.y - content.minY) / content.height * CGFloat(rowCount))
        guard (0..<7).contains(column), dates.indices.contains(row * 7 + column) else { return nil }
        return dates[row * 7 + column]
    }

    /// 月檢視：那天的格子在哪
    func cell(of date: Date) -> CGRect? {
        guard let i = dates.firstIndex(where: { Calendar.current.isDate($0, inSameDayAs: date) }) else { return nil }
        let size = CGSize(width: content.width / 7, height: content.height / CGFloat(rowCount))
        return CGRect(origin: CGPoint(x: content.minX + CGFloat(i % 7) * size.width, y: content.minY + CGFloat(i / 7) * size.height),
                      size: size)
    }
}

/// 月／週檢視：左邊「要排的事」、右邊行事曆。拖曳、點選放置、預覽、復原都在這一層。
struct PlanBoardView: View {
    enum Scale { case month, week }

    static let space = "plan-board"
    static let chunkKey = "journal.placeMinutes"
    private static let listWidth: CGFloat = 250

    @Environment(EventStore.self) private var eventStore
    @Environment(FileSystemStore.self) private var store
    @Environment(PomodoroModel.self) private var pomodoro
    @AppStorage(chunkKey) private var chunkMinutes = 120

    let scale: Scale
    /// 顯示哪個月／哪一週
    @Binding var day: Date
    let actions: PlanBoardActions
    /// 日記檔變了就 +1
    let revision: Int
    let notes: [Date: [String]]
    let locale: Locale
    let onOpenEvent: (CalendarEvent) -> Void
    let onOpenDay: (Date) -> Void

    @State private var snapshot = BoardSnapshot()
    @State private var geometry = BoardGeometry()
    @State private var drag: BoardDrag?
    /// 清單上點過、等著點位置的那件事
    @State private var picked: UUID?
    @State private var previewDay: Date?
    /// 預覽卡實際多高：靠近底部的格子要往上挪才放得下
    @State private var previewHeight: CGFloat = 0

    private let calendar = Calendar.current

    private var dates: [Date] {
        scale == .month ? calendar.sundayMonthGrid(for: day) : calendar.sundayWeek(containing: day)
    }

    /// 清單上「這個月／這一週」算的範圍
    private var shownRange: ClosedRange<Date> {
        let dates = scale == .month ? dates.filter { calendar.isDate($0, equalTo: day, toGranularity: .month) } : dates
        let first = dates.first ?? calendar.startOfDay(for: day)
        return first...max(dates.last ?? first, first)
    }

    var body: some View {
        HStack(spacing: 0) {
            PlanItemListView(
                rows: snapshot.rows, actions: actions,
                periodLabel: scale == .month ? L("這個月") : L("這一週"),
                selection: $picked, isDropTarget: drag?.isOverList ?? false,
                onDrag: { row, location in update(.item(row), at: location) }, onDrop: drop)
                .frame(width: Self.listWidth)
            Divider()
            VStack(spacing: 0) {
                if scale == .week { missedBanner }
                board
            }
        }
        .overlay { flyingLabel }
        .overlay { preview }
        .coordinateSpace(.named(Self.space))
        .hoverTipLayer()
        .onExitCommand { drag = nil; picked = nil; previewDay = nil }
        .onAppear(perform: reload)
        .onChange(of: scale) { picked = nil; previewDay = nil; reload() }
        .onChange(of: day) { reload() }
        .onChange(of: revision) { reload() }
        .onChange(of: notes) { reload() }
        .onChange(of: eventStore.events) { reload() }
        .onChange(of: eventStore.tags) { reload() }
        .onChange(of: actions.items.file) { reload() }
        .onChange(of: pomodoro.sessions) { reload() }
        // 過了時間就變成「沒做」、正在跑的番茄繼續長
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in if drag == nil { reload() } }
    }

    @ViewBuilder private var board: some View {
        switch scale {
        case .month:
            MonthBoardView(
                days: snapshot.days, month: day, locale: locale, geometry: geometry,
                highlighted: drag?.ghost.map(\.start) ?? previewDay,
                onTapDay: tapDay,
                onDragSession: { session, location in update(.session(session, grab: 0), at: location) },
                onDrop: drop, onCopy: { actions.duplicate($0.event, to: $1) })
        case .week:
            WeekBoardView(
                days: snapshot.days, locale: locale, geometry: geometry, ghost: drag?.ghost,
                onOpen: onOpenEvent, onTapBoard: tapTimeline,
                onMove: { session, grab, location in update(.session(session, grab: grab), at: location) },
                onResize: { session, location in update(.resize(session), at: location) },
                onDrop: drop, onCopy: { actions.duplicate($0.event, to: $1) })
        }
    }

    private func reload() {
        snapshot = BoardSnapshot.make(dates: dates, shown: shownRange, events: eventStore, store: store,
                                      items: actions.items, pomodoro: pomodoro, notes: notes, now: .now)
        if let picked, !snapshot.rows.contains(where: { $0.id == picked }) { self.picked = nil }
    }

    // MARK: - 過了沒做的

    @ViewBuilder private var missedBanner: some View {
        let missed = snapshot.days.flatMap { day in
            // 跨日的行程只算開始那天
            day.sessions.filter { calendar.isDate($0.event.start, inSameDayAs: day.date) }
        }
        .filter { $0.style.status == .missed && !$0.isReturned && actions.canReturn($0) }
        if !missed.isEmpty {
            let minutes = missed.reduce(0) { $0 + Int($1.event.end.timeIntervalSince($1.event.start) / 60) }
            HStack {
                Text("這一週有 \(missed.count) 段過了還沒做（虛線），共 \(JournalFormat.hours(minutes))")
                    .font(.callout)
                Spacer()
                Button("全部退回左邊") { actions.returnToList(missed) }
                    .help("把這些事標成要重排；行事曆上原本的時段會留著")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(JournalPalette.side)
            Divider()
        }
    }

    // MARK: - 點選

    private func tapDay(_ date: Date) {
        if let row = pickedRow {
            let start = PlanPlacement.firstFreeStart(on: date, minutes: chunkMinutes, events: eventStore.events(on: date))
            place(row, start: start, end: start.addingTimeInterval(Double(chunkMinutes) * 60))
        } else {
            previewDay = previewDay == date ? nil : date
        }
    }

    private func tapTimeline(_ point: CGPoint) {
        guard let row = pickedRow, let hit = geometry.timeline(at: point) else { return }
        let slot = hit.layout.slot(at: hit.y, minutes: chunkMinutes)
        place(row, start: slot.start, end: slot.end)
    }

    private var pickedRow: PlanListRow? { snapshot.rows.first { $0.id == picked } }

    private func place(_ row: PlanListRow, start: Date, end: Date) {
        actions.place(row, start: start, end: end)
        picked = nil
    }

    // MARK: - 拖曳

    private func update(_ payload: BoardDrag.Payload, at location: CGPoint) {
        previewDay = nil
        var next = BoardDrag(payload: payload, location: location)
        if case .session(let session, _) = payload {
            next.isCopy = session.event.isWithinOneDay && NSEvent.modifierFlags.contains(.option)
        }
        next.ghost = ghost(for: payload, title: next.title, at: location, isCopy: next.isCopy)
        next.ghost?.isCopy = next.isCopy
        if next.ghost == nil, !next.isCopy, case .session(let session, _) = payload, location.x < Self.listWidth {
            next.isOverList = actions.canReturn(session)
        }
        drag = next
    }

    /// 在這裡放開會排在什麼時候
    private func ghost(for payload: BoardDrag.Payload, title: String, at location: CGPoint, isCopy: Bool) -> BoardDrag.Ghost? {
        switch payload {
        case .item:
            if scale == .week {
                return geometry.timeline(at: location).map {
                    let slot = $0.layout.slot(at: $0.y, minutes: chunkMinutes)
                    return .init(title: title, start: slot.start, end: slot.end)
                }
            }
            return geometry.date(at: location).map { date in
                let start = PlanPlacement.firstFreeStart(on: date, minutes: chunkMinutes, events: eventStore.events(on: date))
                return .init(title: title, start: start, end: start.addingTimeInterval(Double(chunkMinutes) * 60))
            }
        case .session(let session, let grab):
            let event = session.event
            let duration = event.end.timeIntervalSince(event.start)
            if scale == .week {
                guard let hit = geometry.timeline(at: location) else { return nil }
                // 重複的行程只能改時刻，不能搬到別天：留在自己那一欄（複製的是單獨一段，不受限）
                let layout = event.repeatRule == nil || isCopy ? hit.layout
                    : geometry.layouts.first { calendar.isDate($0.day, inSameDayAs: event.start) } ?? hit.layout
                let slot = layout.slot(at: hit.y - grab, minutes: Int(duration / 60))
                return .init(title: title, start: slot.start, end: slot.end)
            }
            guard event.repeatRule == nil || isCopy, let date = geometry.date(at: location) else { return nil }
            let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: event.start), to: date).day ?? 0
            guard let start = calendar.date(byAdding: .day, value: offset, to: event.start) else { return nil }
            return .init(title: title, start: start, end: start.addingTimeInterval(duration))
        case .resize(let session):
            let event = session.event
            guard let layout = geometry.layouts.first(where: { calendar.isDate($0.day, inSameDayAs: event.start) }) else { return nil }
            let end = max(layout.date(at: location.y - geometry.content.minY), event.start.addingTimeInterval(15 * 60))
            return .init(title: title, start: event.start, end: end)
        }
    }

    private func drop() {
        guard let done = drag else { return }
        drag = nil
        if done.isOverList, let session = done.session { return actions.returnToList([session]) }
        guard let ghost = done.ghost else { return }
        switch done.payload {
        case .item(let row): place(row, start: ghost.start, end: ghost.end)
        case .session(let session, _) where done.isCopy:
            actions.duplicate(session.event, to: .at(start: ghost.start, end: ghost.end))
        case .session(let session, _), .resize(let session): actions.move(session.event, start: ghost.start, end: ghost.end)
        }
    }

    /// 跟著滑鼠的小標籤（週檢視已經有落點預覽就不用）
    @ViewBuilder private var flyingLabel: some View {
        if let drag, scale == .month || drag.ghost == nil {
            HStack(spacing: 4) {
                if drag.isCopy { Image(systemName: "plus.square.on.square").accessibilityLabel(Text("複製")) }
                Text(verbatim: drag.title)
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.accentColor, in: JournalPalette.rounded(7))
            .frame(maxWidth: 220)
            .fixedSize()
            .position(x: drag.location.x + 40, y: drag.location.y + 22)
            .allowsHitTesting(false)
        }
    }

    // MARK: - 預覽

    @ViewBuilder private var preview: some View {
        if scale == .month, let previewDay, let data = snapshot.day(previewDay), let cell = geometry.cell(of: previewDay) {
            GeometryReader { geo in
                let size = CGSize(width: 310, height: min(430, geo.size.height - 24))
                let right = cell.maxX + 8 + size.width < geo.size.width
                let x = right ? cell.maxX + 8 : max(cell.minX - 8 - size.width, 8)
                DayPreviewCard(
                    day: data, locale: locale, actions: actions,
                    journalText: store.journalURL(for: previewDay).flatMap { FileSystemStore.safeRead($0) } ?? "",
                    onShift: { shiftPreview($0) },
                    onOpenEvent: onOpenEvent,
                    onOpenDay: { onOpenDay(previewDay) },
                    onClose: { self.previewDay = nil })
                    .frame(width: size.width)
                    .frame(maxHeight: size.height)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                    .offset(x: x, y: max(min(cell.minY, geo.size.height - previewHeight - 12), 12))
            }
        }
    }

    private func shiftPreview(_ delta: Int) {
        guard let current = previewDay, let next = calendar.date(byAdding: .day, value: delta, to: current) else { return }
        // 走出這個月的格子就跟著翻頁
        if !dates.contains(where: { calendar.isDate($0, inSameDayAs: next) }) { day = next; reload() }
        previewDay = next
    }
}
#endif
