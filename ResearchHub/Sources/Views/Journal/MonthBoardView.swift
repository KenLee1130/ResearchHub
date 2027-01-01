#if os(macOS)
import SwiftUI
import HubCore
import HubStore

/// 月檢視：格子裡只放圖——每段行程一個圖示、每件待辦一個圓圈、每專注 25 分鐘一顆番茄、筆記更新一張紙。
/// 滑鼠碰到哪個圖就說那是什麼；點一天打開預覽。
struct MonthBoardView: View {
    let days: [BoardDay]
    let month: Date
    let locale: Locale
    let geometry: BoardGeometry
    /// 打開預覽的那天、拖曳經過的那天
    let highlighted: Date?
    let onTapDay: (Date) -> Void
    let onDragSession: (BoardSession, CGPoint) -> Void
    let onDrop: () -> Void
    let onCopy: (BoardSession, SessionCopy) -> Void

    private static let minRowHeight: CGFloat = 112
    private let calendar = Calendar.current

    private var weeks: [[BoardDay]] {
        stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(JournalFormat.weekdaySymbols(locale).enumerated()), id: \.offset) { _, symbol in
                    Text(verbatim: symbol).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 5)
            Divider()
            GeometryReader { geo in
                let rowHeight = max(Self.minRowHeight, geo.size.height / CGFloat(max(weeks.count, 1)))
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(weeks, id: \.first?.date) { week in
                            HStack(spacing: 0) {
                                ForEach(week) { day in
                                    cell(day).frame(width: geo.size.width / 7, height: rowHeight)
                                }
                            }
                        }
                    }
                    .background { DiagonalHatch() }   // 過去的格子是透明的，露出底下這一整張斜線
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PlanBoardView.space)) } action: {
                        geometry.content = $0
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PlanBoardView.space)) } action: {
                    geometry.viewport = $0
                }
            }
        }
        .background(JournalPalette.grid)
        .onChange(of: days.map(\.date), initial: true) { _, dates in geometry.dates = dates }
    }

    // MARK: - 一天

    private func cell(_ day: BoardDay) -> some View {
        let isPast = day.date < calendar.startOfDay(for: .now)
        let isOutside = !calendar.isDate(day.date, equalTo: month, toGranularity: .month)
        let isHighlighted = highlighted.map { calendar.isDate($0, inSameDayAs: day.date) } ?? false
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                dayNumber(day.date)
                Spacer(minLength: 0)
                if !day.notes.isEmpty {
                    Image(systemName: "doc.text")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .hoverTip(L("當日筆記更新：\(day.notes.joined(separator: "、"))"))
                }
            }
            if !day.sessions.isEmpty {
                WrapLayout(spacing: 4) {
                    ForEach(day.sessions) { session in
                        PlanIconTile(style: session.style)
                            .hoverTip(JournalFormat.tip(session.event, status: session.style.status))
                            .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named(PlanBoardView.space))
                                .onChanged { onDragSession(session, $0.location) }
                                .onEnded { _ in onDrop() })
                            .contextMenu { if session.event.isWithinOneDay { SessionCopyMenu { onCopy(session, $0) } } }
                    }
                }
            }
            Spacer(minLength: 0)
            if !day.todos.isEmpty { TodoRings(todos: day.todos) }
            if day.focusMinutes > 0 {
                TomatoRow(minutes: day.focusMinutes)
                    .hoverTip(focusTip(day.focusMinutes))
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(isOutside ? 0.5 : 1)
        .clipped()
        .background(isPast ? Color.clear : JournalPalette.grid)
        .overlay(alignment: .trailing) { JournalPalette.line.frame(width: 1) }
        .overlay(alignment: .bottom) { JournalPalette.line.frame(height: 1) }
        .overlay { if isHighlighted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2) } }
        .contentShape(Rectangle())
        .onTapGesture { onTapDay(day.date) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: JournalFormat.monthDay(day.date)))
        .accessibilityAction { onTapDay(day.date) }
    }

    private func dayNumber(_ date: Date) -> some View {
        let isToday = calendar.isDateInToday(date)
        return Text(verbatim: "\(calendar.component(.day, from: date))")
            .font(.callout.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(isToday ? Color.white : Color.primary)
            .padding(.horizontal, 5)
            .frame(minWidth: 24, minHeight: 22)
            // 底下可能是斜線：墊一塊底色，數字才清楚
            .background(isToday ? Color.accentColor : JournalPalette.grid.opacity(0.8), in: Capsule())
    }

    private func focusTip(_ minutes: Int) -> String {
        let count = (Double(minutes) / TomatoVine.minutesPerTomato).formatted(.number.precision(.fractionLength(0...1)))
        return L("專注 \(JournalFormat.hours(minutes))，約 \(count) 顆番茄（一顆 25 分鐘）")
    }
}

/// 待辦的圓圈：空心是還沒做，實心打勾是做完。最多兩排，其餘收成「⋯」。
private struct TodoRings: View {
    let todos: [TodoLine]
    private static let limit = 12

    var body: some View {
        let shown = todos.count > Self.limit ? Array(todos.prefix(Self.limit - 1)) : todos
        let rest = todos.dropFirst(shown.count)
        WrapLayout(spacing: 4) {
            ForEach(shown, id: \.lineIndex) { todo in
                ring(done: todo.done)
                    .hoverTip((todo.done ? L("做完的待辦：") : L("待辦：")) + todo.meta.displayText)
            }
            if !rest.isEmpty {
                Image(systemName: "ellipsis")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(width: 13, height: 13)
                    .hoverTip(L("還有 \(rest.count) 件：") + "\n" + rest.map(\.meta.displayText).joined(separator: "\n"))
            }
        }
    }

    private func ring(done: Bool) -> some View {
        ZStack {
            if done {
                Circle().fill(Color.secondary)
                Image(systemName: "checkmark").font(.system(size: 7, weight: .bold)).foregroundStyle(JournalPalette.grid)
            } else {
                Circle().fill(JournalPalette.grid)
                Circle().strokeBorder(Color.primary, lineWidth: 1.4)
            }
        }
        .frame(width: 12, height: 12)
        .padding(.trailing, 1)
        .contentShape(Rectangle())
    }
}

/// 由左到右排，放不下就換行。
struct WrapLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, origin) in zip(subviews, arrange(subviews, width: bounds.width).origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width + 0.5 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return (origins, CGSize(width: widest, height: y + rowHeight))
    }
}
#endif
