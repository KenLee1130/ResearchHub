#if os(macOS)
import SwiftUI
import AppKit
import HubCore

/// 色塊的外框。沒重疊就是一般的圓角矩形；重疊時照 `TimelineBlockShape` 的角繞一圈、每個角修圓。
nonisolated struct TimelineBlockOutline: Shape {
    let pieces: [DayTimelineLayout.Piece]

    func path(in rect: CGRect) -> Path {
        if pieces.count == 1, let piece = pieces.first {
            let frame = CGRect(x: piece.left * rect.width + 2, y: 1,
                               width: max((piece.right - piece.left) * rect.width - 4, 2), height: max(rect.height - 2, 2))
            return JournalPalette.rounded(min(JournalPalette.blockRadius, frame.height / 2)).path(in: frame)
        }
        let corners = TimelineBlockShape.outline(pieces, width: rect.width).map { CGPoint(x: $0.x, y: $0.y) }
        guard corners.count > 2, let last = corners.last else { return Path() }
        var path = Path()
        path.move(to: midpoint(last, corners[0]))
        for (i, corner) in corners.enumerated() {
            let before = corners[(i + corners.count - 1) % corners.count], after = corners[(i + 1) % corners.count]
            let radius = min(JournalPalette.blockRadius, distance(before, corner) / 2, distance(corner, after) / 2)
            path.addArc(tangent1End: corner, tangent2End: after, radius: radius)
        }
        path.closeSubpath()
        return path
    }

    private func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}

/// 時間軸上的一塊（週、日共用）：照形狀填色，字排在最好讀的位置。只管畫，點擊與拖曳由外面加。
struct TimelineBlockView: View {
    let block: DayTimelineLayout.Block
    /// 這一天那一欄的寬
    let width: CGFloat
    let style: SessionStyle
    /// 已經過去的部分；做完的整塊變淡，不看它
    let elapsed: [DayTimelineLayout.ElapsedPart]
    /// 接在時間後面的番茄數，如「1/5」（只有日檢視有）
    var tomatoes: String?
    @State private var hovering = false

    var body: some View {
        let outline = TimelineBlockOutline(pieces: block.pieces)
        ZStack(alignment: .topLeading) {
            outline.fill(style.fill(hovering: hovering))
            if style.status != .done {
                ForEach(elapsed, id: \.top) { elapsedPart($0, outline: outline) }
            }
            text
        }
        .frame(width: width, height: max(block.height, 4), alignment: .topLeading)
        .contentShape(outline)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: JournalFormat.tip(block.event, status: style.status)))
        .accessibilityAddTraits(.isButton)
    }

    /// 已經過去的一段：有番茄鐘變淡，沒有變虛線框
    private func elapsedPart(_ part: DayTimelineLayout.ElapsedPart, outline: TimelineBlockOutline) -> some View {
        ZStack {
            outline.fill(style.elapsedFill(hasFocus: part.hasFocus, hovering: hovering))
            if !part.hasFocus { outline.stroke(style.color, style: SessionStyle.dashedStroke) }
        }
        .mask(alignment: .top) {
            Rectangle().frame(height: part.bottom - part.top).offset(y: part.top)
        }
    }

    // MARK: - 字

    @ViewBuilder private var text: some View {
        let start = DayTimelineView.timeText(block.start)
        let range = DayTimelineView.rangeText(block.start, block.end)
        if let placed = TimelineBlockShape.text(
            title: block.event.title, range: range + (tomatoes.map { "  \u{3000}\($0)" } ?? ""), start: start,
            pieces: block.pieces, width: width, isShort: block.minutes < 30, measure: { TextWidth.of($0) }) {
            Group {
                switch placed.style {
                case .oneLine(let showsStart):
                    let size: CGFloat = placed.frame.height < 14 ? 10 : 12
                    HStack(spacing: 5) {
                        title.font(.system(size: size, weight: .semibold))
                        if showsStart { Text(verbatim: start).font(.system(size: size)).fixedSize() }
                    }
                    .lineLimit(1)
                case .wrapped(let lines, let time):
                    VStack(alignment: .leading, spacing: 1) {
                        title.font(.system(size: 12, weight: .semibold)).lineLimit(lines)
                        if time != .none {
                            HStack(spacing: 3) {
                                Text(verbatim: time == .range ? range : start)
                                if time == .range, let tomatoes {
                                    TomatoMark(size: 13).padding(.leading, 3)
                                    Text(verbatim: tomatoes)
                                }
                            }
                            .font(.system(size: 11)).lineLimit(1)
                        }
                    }
                case .upright(let units):
                    VStack(spacing: 0) {
                        ForEach(Array(units.enumerated()), id: \.offset) { _, unit in uprightUnit(unit) }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .frame(maxWidth: .infinity)
                }
            }
            .foregroundStyle(style.status == .done ? Color.secondary : Color.primary)
            .frame(width: placed.frame.width, height: placed.frame.height, alignment: .topLeading)
            .clipped()
            .offset(x: placed.frame.x, y: placed.frame.y)
            .allowsHitTesting(false)
        }
    }

    private var title: Text { Text(verbatim: block.event.title).strikethrough(style.status == .done) }

    /// 直排的一個單位：中文一個字，英文整個字轉 90 度
    @ViewBuilder private func uprightUnit(_ unit: String) -> some View {
        if TimelineBlockShape.isCJK(unit) || unit == "…" {
            Text(verbatim: unit).frame(height: 15)
        } else {
            Text(verbatim: unit).fixedSize().rotationEffect(.degrees(90))
                .frame(width: 15, height: TextWidth.of(unit) + 5)
        }
    }
}

/// 量標題字寬（12 pt 半粗）。同一個字串在拖曳時會問很多次，記起來。
@MainActor
enum TextWidth {
    private static var cache: [String: Double] = [:]
    private static let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]

    static func of(_ text: String) -> Double {
        if let known = cache[text] { return known }
        if cache.count > 4000 { cache.removeAll() }
        let width = Double((text as NSString).size(withAttributes: attributes).width)
        cache[text] = width
        return width
    }
}

/// 拖曳時的落點預覽
struct TimelineGhost: View {
    let title: String
    let start: Date
    let end: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: DayTimelineView.rangeText(start, end)).font(.system(size: 11)).monospacedDigit()
            Text(verbatim: title).font(.system(size: 12, weight: .semibold))
        }
        .lineLimit(1)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(JournalPalette.grid.mix(with: .accentColor, by: 0.3), in: JournalPalette.rounded())
        .overlay { JournalPalette.rounded().strokeBorder(Color.accentColor, lineWidth: 2) }
        .clipShape(JournalPalette.rounded())
        .allowsHitTesting(false)
    }
}
#endif
