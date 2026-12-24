import SwiftUI

/// 圖騰番茄：一顆圓章。藤上結的、日記各處的番茄都是這一顆；編輯器的徽章在 editor.html 有同一個圖案（TOMATO_SVG）。
struct TomatoMark: View {
    var size: CGFloat = 15
    /// 熟度 0…1：1 是滿的紅章
    var ripeness = 1.0

    var body: some View {
        Canvas { context, canvas in
            TomatoSeal.draw(ripeness: ripeness, radius: size / 2 - 1,
                            at: CGPoint(x: canvas.width / 2, y: canvas.height / 2), in: context)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 圓章的畫法：花苞 → 照進度填、由綠到黃到紅 → 滿了是紅章
enum TomatoSeal {
    static func draw(ripeness: Double, radius r: Double, at center: CGPoint, in context: GraphicsContext) {
        var context = context
        context.translateBy(x: center.x, y: center.y)
        let color = JournalPalette.ripeness(ripeness)
        func circle(_ radius: Double) -> Path { Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)) }
        func polygon(_ points: [(Double, Double)]) -> Path {
            var path = Path()
            path.addLines(points.map { CGPoint(x: $0.0 * r, y: $0.1 * r) })
            path.closeSubpath()
            return path
        }
        if ripeness <= 0 {
            let bud = polygon([(0, -0.62), (0.62, 0), (0, 0.62), (-0.62, 0)])
            context.fill(bud, with: .color(JournalPalette.grid))
            context.stroke(bud, with: .color(JournalPalette.vine), lineWidth: 0.9)
        } else if ripeness < 1 {
            context.fill(circle(r), with: .color(JournalPalette.grid))
            context.stroke(circle(r), with: .color(color), lineWidth: 1)
            var wedge = Path()
            wedge.move(to: .zero)
            wedge.addArc(center: .zero, radius: r * 0.66, startAngle: .degrees(-90),
                         endAngle: .degrees(-90 + 360 * ripeness), clockwise: false)
            wedge.closeSubpath()
            context.fill(wedge, with: .color(color))
        } else {
            context.fill(circle(r + 0.9), with: .color(JournalPalette.grid))   // 描一圈底色，疊在一起也分得出一顆一顆
            context.fill(circle(r), with: .color(color))
            context.stroke(circle(r * 0.62), with: .color(JournalPalette.grid), lineWidth: 0.8)
            context.fill(polygon([(0, -0.42), (0.13, -0.13), (0.42, 0), (0.13, 0.13),
                                  (0, 0.42), (-0.13, 0.13), (-0.42, 0), (-0.13, -0.13)]),
                         with: .color(JournalPalette.grid))
        }
    }
}
