#if os(macOS)
import SwiftUI
import AppKit
import HubCore

/// 週檢視：七天並排的時間軸。過去的時間鋪一整張斜線，重疊的行程只在重疊的那段時間變窄。
struct WeekBoardView: View {
    let days: [BoardDay]
    let locale: Locale
    let geometry: BoardGeometry
    /// 拖曳中的落點
    let ghost: BoardDrag.Ghost?
    let onOpen: (CalendarEvent) -> Void
    /// 點空白處（`geometry` 座標空間裡的位置）
    let onTapBoard: (CGPoint) -> Void
    /// 拖色塊：抓在離頂端幾點的地方
    let onMove: (BoardSession, CGFloat, CGPoint) -> Void
    let onResize: (BoardSession, CGPoint) -> Void
    let onDrop: () -> Void
    let onCopy: (BoardSession, SessionCopy) -> Void

    @AppStorage("timeline.startHour") private var defaultStartHour = 8
    @AppStorage("timeline.endHour") private var defaultEndHour = 22
    private static let hourColumn: CGFloat = 40
    private let calendar = Calendar.current

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(spacing: 0) {
                header
                Divider()
                GeometryReader { geo in
                    let layouts = DayTimelineLayout.week(
                        days: days.map(\.date), events: { date in
                            days.first { $0.date == date }?.sessions.map(\.event) ?? []
                        },
                        availableHeight: geo.size.height - 16,
                        rules: .init(defaultStartHour: defaultStartHour, defaultEndHour: defaultEndHour, minPointsPerHour: 36))
                    ScrollView(.vertical) {
                        HStack(alignment: .top, spacing: 0) {
                            hourLabels(layouts.first).frame(width: Self.hourColumn)
                            columns(layouts, width: (geo.size.width - Self.hourColumn) / 7, now: context.date)
                        }
                        .padding(.vertical, 8)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PlanBoardView.space)) } action: {
                        geometry.viewport = $0
                    }
                    .onChange(of: layouts, initial: true) { _, new in geometry.layouts = new }
                }
            }
        }
        .background(JournalPalette.grid)
    }

    // MARK: - 日期列

    private var header: some View {
        HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: Self.hourColumn, height: 1)
            ForEach(Array(zip(days, JournalFormat.weekdaySymbols(locale))), id: \.0.date) { day, symbol in
                VStack(spacing: 2) {
                    DayBadge(symbol: symbol, date: day.date)
                    Text(verbatim: day.plannedMinutes > 0 ? JournalFormat.hours(day.plannedMinutes) : L("空"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(day.sessions.filter(\.event.isAllDay)) { session in
                        AllDayChip(event: session.event, style: session.style) { onOpen(session.event) }
                    }
                }
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: - 時間軸

    @ViewBuilder private func hourLabels(_ layout: DayTimelineLayout?) -> some View {
        if let layout {
            ZStack(alignment: .topTrailing) {
                Color.clear
                ForEach(layout.hours, id: \.self) { hour in
                    Text(verbatim: "\(hour)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(height: 14)
                        .offset(x: -6, y: CGFloat(hour - layout.startHour) * layout.pointsPerHour - (hour == layout.startHour ? 1 : 7))
                }
            }
            .frame(height: layout.totalHeight)
        }
    }

    private func columns(_ layouts: [DayTimelineLayout], width: CGFloat, now: Date) -> some View {
        let height = CGFloat(layouts.first?.totalHeight ?? 0)
        let today = calendar.startOfDay(for: now)
        let todayIndex = days.firstIndex { calendar.isDate($0.date, inSameDayAs: today) }
        return ZStack(alignment: .topLeading) {
            grid(layouts.first, width: width, height: height)
            DiagonalHatch()
                .clipShape(PastRegion(columns: 7, fullColumns: days.count(where: { $0.date < today }),
                                      todayHeight: todayIndex.map { CGFloat(layouts[$0].y(for: now)) }))
            ForEach(Array(zip(days, layouts).enumerated()), id: \.element.0.date) { i, pair in
                dayColumn(pair.0, layout: pair.1, width: width)
                    .offset(x: CGFloat(i) * width)
            }
            if let i = todayIndex, now >= layouts[i].date(at: 0), now <= layouts[i].date(at: layouts[i].totalHeight) {
                NowLine(now: now)
                    .frame(width: width)
                    .offset(x: CGFloat(i) * width, y: layouts[i].y(for: now))
            }
            if let ghost, let i = days.firstIndex(where: { calendar.isDate($0.date, inSameDayAs: ghost.start) }) {
                let top = layouts[i].y(for: ghost.start)
                TimelineGhost(title: ghost.title, start: ghost.start, end: ghost.end, isCopy: ghost.isCopy)
                    .frame(width: width - 4, height: max(layouts[i].y(for: ghost.end) - top - 2, 14))
                    .offset(x: CGFloat(i) * width + 2, y: top + 1)
            }
        }
        .frame(width: width * 7, height: height, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture(coordinateSpace: .named(PlanBoardView.space)).onEnded { onTapBoard($0.location) })
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PlanBoardView.space)) } action: { geometry.content = $0 }
    }

    private func grid(_ layout: DayTimelineLayout?, width: CGFloat, height: CGFloat) -> some View {
        Canvas { context, size in
            guard let layout else { return }
            var lines = Path()
            for i in 0...(layout.endHour - layout.startHour) {
                let y = CGFloat(i) * layout.pointsPerHour
                lines.move(to: CGPoint(x: 0, y: y))
                lines.addLine(to: CGPoint(x: size.width, y: y))
            }
            for i in 0..<7 {
                lines.move(to: CGPoint(x: CGFloat(i) * width, y: 0))
                lines.addLine(to: CGPoint(x: CGFloat(i) * width, y: size.height))
            }
            context.stroke(lines, with: .color(JournalPalette.line), lineWidth: 1)
        }
        .frame(height: height)
        .allowsHitTesting(false)
    }

    private func dayColumn(_ day: BoardDay, layout: DayTimelineLayout, width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.blocks) { block in
                if let session = day.sessions.first(where: { $0.event.id == block.event.id }) {
                    SessionBlock(block: block, session: session, width: width,
                                 onOpen: { onOpen(session.event) },
                                 onMove: { onMove(session, $0, $1) },
                                 onResize: { onResize(session, $0) }, onDrop: onDrop,
                                 onCopy: { onCopy(session, $0) })
                        .offset(y: block.y)
                }
            }
        }
        .frame(width: width, height: layout.totalHeight, alignment: .topLeading)
    }
}

/// 可以點、可以拖的色塊。底邊拉長度，其他地方拖整塊。
private struct SessionBlock: View {
    let block: DayTimelineLayout.Block
    let session: BoardSession
    let width: CGFloat
    let onOpen: () -> Void
    let onMove: (CGFloat, CGPoint) -> Void
    let onResize: (CGPoint) -> Void
    let onDrop: () -> Void
    let onCopy: (SessionCopy) -> Void
    /// 色塊頂端在板子座標裡的位置：算抓在離頂端多遠的地方
    @State private var top: CGFloat = 0

    /// 跨日（被裁過）的只能點，不能拖
    private var draggable: Bool { block.start == block.event.start && block.end == block.event.end }

    var body: some View {
        TimelineBlockView(block: block, width: width, style: session.style)
            .hoverTip(JournalFormat.tip(block.event, status: session.style.status))
            .onTapGesture(perform: onOpen)
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(PlanBoardView.space))
                .onChanged { onMove($0.startLocation.y - top, $0.location) }
                .onEnded { _ in onDrop() }, including: draggable ? .all : .subviews)
            .overlay(alignment: .bottomLeading) {
                if draggable {
                    ResizeHandle(piece: block.pieces.last, width: width)
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named(PlanBoardView.space))
                            .onChanged { onResize($0.location) }
                            .onEnded { _ in onDrop() })
                }
            }
            .contextMenu { if draggable { SessionCopyMenu(onCopy: onCopy) } }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(PlanBoardView.space)).minY } action: { top = $0 }
    }
}

/// 色塊底邊的把手：游標變上下箭頭
struct ResizeHandle: View {
    let piece: DayTimelineLayout.Piece?
    let width: CGFloat

    var body: some View {
        if let piece {
            Color.clear
                .frame(width: max((piece.right - piece.left) * width - 4, 8), height: 7)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                }
                .offset(x: piece.left * width + 2)
        }
    }
}

/// 全天行程：時間軸上面的小條（週、日共用）
struct AllDayChip: View {
    let event: CalendarEvent
    let style: SessionStyle
    let onOpen: () -> Void

    var body: some View {
        let shape = JournalPalette.rounded(5)
        Button(action: onOpen) {
            Text(verbatim: event.title)
                .font(.system(size: 11, weight: .semibold))
                .strikethrough(style.status == .done)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                .background(style.fill(), in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .hoverTip(JournalFormat.tip(event, status: style.status))
    }
}

/// 「現在」的細線，時間寫在右上（跟番茄不同顏色）
struct NowLine: View {
    let now: Date

    var body: some View {
        Rectangle().fill(JournalPalette.now).frame(height: 1)
            .overlay(alignment: .bottomTrailing) {
                Text("現在 \(DayTimelineView.timeText(now))")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(JournalPalette.now)
                    .fixedSize()
                    .padding(.trailing, 3)
                    .offset(y: -2)
            }
            .allowsHitTesting(false)
    }
}

/// 「三 24」：今天的數字有底色
struct DayBadge: View {
    let symbol: String
    let date: Date

    var body: some View {
        let isToday = Calendar.current.isDateInToday(date)
        HStack(spacing: 4) {
            Text(verbatim: symbol)
            Text(verbatim: "\(Calendar.current.component(.day, from: date))")
                .monospacedDigit()
                .foregroundStyle(isToday ? Color.white : Color.primary)
                .padding(.horizontal, isToday ? 6 : 0)
                .background { if isToday { Capsule().fill(Color.accentColor) } }
        }
        .font(.callout.weight(.semibold))
    }
}
#endif
