#if os(macOS)
import SwiftUI
import HubCore

/// 月曆格子底部的番茄：每專注 25 分鐘一顆，沒滿的還沒全紅。
/// 格子放不下就稍微疊在一起；疊到數不出來就畫一顆、旁邊寫幾顆。
struct TomatoRow: View {
    let minutes: Int

    private var tomatoes: Double { Double(minutes) / TomatoVine.minutesPerTomato }
    private var count: Int { max(Int((tomatoes - 0.05).rounded(.up)), 1) }   // 差一分鐘不算多一顆

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(step: 13)
            row(step: 9.5)
            HStack(spacing: 3) {
                Canvas { context, size in
                    Self.draw(in: context, at: CGPoint(x: 7, y: size.height - 6.5), radius: 5.8, ripeness: 1)
                }
                .frame(width: 15, height: 16)
                Text(verbatim: "×\(count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    private func row(step: CGFloat) -> some View {
        Canvas { context, size in
            for i in 0..<count {
                let ripeness = min(max(tomatoes - Double(i) + 0.05, 0.3), 1)
                Self.draw(in: context, at: CGPoint(x: 7 + CGFloat(i) * step, y: size.height - 6.5), radius: 5.8, ripeness: ripeness)
            }
        }
        .frame(width: step * CGFloat(count - 1) + 15, height: 16)
    }

    private static func draw(in context: GraphicsContext, at center: CGPoint, radius: CGFloat, ripeness: Double) {
        let s = radius * (ripeness >= 1 ? 1 : 0.5 + 0.4 * ripeness)
        var context = context
        context.translateBy(x: center.x, y: center.y)
        context.fill(Path(ellipseIn: CGRect(x: -s, y: -s * 0.9, width: s * 2, height: s * 1.8)),
                     with: .color(JournalPalette.ripeness(ripeness)))
        context.fill(Path(ellipseIn: CGRect(x: -s * 0.6, y: -s * 0.42, width: s * 0.46, height: s * 0.3)),
                     with: .color(.white.opacity(0.45)))
        var leaf = Path()
        leaf.addLines([(0, -0.62), (-0.62, -0.95), (-0.2, -0.88), (0, -1.35), (0.2, -0.88), (0.62, -0.95)]
            .map { CGPoint(x: $0.0 * s, y: $0.1 * s) })
        leaf.closeSubpath()
        context.fill(leaf, with: .color(JournalPalette.leaf))
    }
}

/// 日檢視左欄：直線與纏著它長的番茄藤（圖騰版「彎刀捲鉤」）。長相在 `TomatoVine` 算好，這裡只畫。
struct TomatoVineView: View {
    let plants: [TomatoVine.Plant]
    let layout: DayTimelineLayout
    /// 直線在這個寬度裡的位置
    let poleX: CGFloat

    var body: some View {
        Canvas { context, size in
            let grown = plants.map { plant in
                (y: CGFloat(layout.y(for: plant.start)),
                 shape: TomatoVine.grow(plant, pointsPerMinute: layout.pointsPerHour / 60))
            }
            // 由後往前：繞到後面的莖 → 直線 → 葉、前面的莖、果
            for (y, shape) in grown {
                stroke(visibleStem(shape), front: false, in: moved(context, y), color: JournalPalette.vine, width: 2.6)
            }
            var pole = Path()
            pole.move(to: CGPoint(x: poleX, y: 0))
            pole.addLine(to: CGPoint(x: poleX, y: size.height))
            context.stroke(pole, with: .color(JournalPalette.grid), lineWidth: 3.6)
            context.stroke(pole, with: .color(JournalPalette.vine), lineWidth: 1.4)
            for (y, shape) in grown { drawFront(shape, in: moved(context, y)) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func moved(_ context: GraphicsContext, _ y: CGFloat) -> GraphicsContext {
        var context = context
        context.translateBy(x: poleX, y: y)
        return context
    }

    private func drawFront(_ shape: TomatoVine.Shape, in context: GraphicsContext) {
        for leaf in shape.leaves { context.fill(path(of: leaf), with: .color(JournalPalette.vine)) }
        let stem = visibleStem(shape)
        if shape.isLive, let tip = stem.last {
            context.fill(growingTip(at: tip, scale: min(shape.height / Self.tipLength, 1)), with: .color(JournalPalette.vine))
        }
        // 先描一圈底色，前面的莖才像壓在直線上
        stroke(stem, front: true, in: context, color: JournalPalette.grid, width: 4.8, cap: .butt)
        stroke(stem, front: true, in: context, color: JournalPalette.vine, width: 2.6)
        for truss in shape.trusses {
            for fruit in truss.fruits {
                var stalk = Path()
                stalk.move(to: CGPoint(x: truss.x, y: truss.y))
                stalk.addQuadCurve(to: CGPoint(x: fruit.x, y: fruit.y), control: CGPoint(x: fruit.x, y: truss.y - 2))
                context.stroke(stalk, with: .color(JournalPalette.vine), lineWidth: 1)
            }
            for fruit in truss.fruits { draw(fruit, in: context) }
        }
    }

    /// 捲鬚多長
    private static let tipLength = 8.0

    /// 正在長的藤，最後一截留給捲鬚，尾端才剛好停在「現在」
    private func visibleStem(_ shape: TomatoVine.Shape) -> [TomatoVine.StemPoint] {
        shape.isLive ? shape.stem.filter { $0.y <= max(shape.height - Self.tipLength, 0) } : shape.stem
    }

    /// 莖在直線前面（或後面）的每一小段
    private func stroke(_ stem: [TomatoVine.StemPoint], front: Bool, in context: GraphicsContext,
                        color: Color, width: CGFloat, cap: CGLineCap = .round) {
        var path = Path()
        var drawing = false
        for point in stem {
            let position = CGPoint(x: point.x, y: point.y)
            if point.isFront == front {
                if drawing { path.addLine(to: position) } else { path.move(to: position) }
                drawing = true
            } else {
                if drawing { path.addLine(to: position) }
                drawing = false
            }
        }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: cap, lineJoin: .round))
    }

    // MARK: - 圖案

    private func path(of leaf: TomatoVine.Leaf) -> Path {
        let side: CGFloat = leaf.pointsRight ? 1 : -1
        let transform = CGAffineTransform(translationX: leaf.x + side * 1.6, y: leaf.y)
            .scaledBy(x: side * leaf.size, y: leaf.size)
            .rotated(by: leaf.turn * .pi / 180)
        return VineLeafShapes.path(leaf.kind).applying(transform)
    }

    /// 正在長的尾端：一個小捲鬚；剛發芽還沒那麼長就縮小
    private func growingTip(at tip: TomatoVine.StemPoint, scale: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: -1.3, y: 0))
        path.addQuadCurve(to: CGPoint(x: 1.2, y: 8), control: CGPoint(x: -2.8, y: 6))
        path.addQuadCurve(to: CGPoint(x: 5.7, y: 5.2), control: CGPoint(x: 5.7, y: 9))
        path.addQuadCurve(to: CGPoint(x: 2.1, y: 3.8), control: CGPoint(x: 4.7, y: 2.2))
        path.addQuadCurve(to: CGPoint(x: 3.3, y: 5.8), control: CGPoint(x: 3.9, y: 4.2))
        path.addQuadCurve(to: CGPoint(x: 1.3, y: 0), control: CGPoint(x: 1.1, y: 6.4))
        path.closeSubpath()
        return path.applying(CGAffineTransform(translationX: tip.x, y: tip.y).scaledBy(x: scale, y: scale))
    }

    /// 一顆圓章：花苞 → 照進度填、由綠到黃到紅 → 滿了是紅章
    private func draw(_ fruit: TomatoVine.Fruit, in context: GraphicsContext) {
        var context = context
        context.translateBy(x: fruit.x, y: fruit.y)
        let r = fruit.radius
        let color = JournalPalette.ripeness(fruit.ripeness)
        func circle(_ radius: Double) -> Path { Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)) }
        func polygon(_ points: [(Double, Double)]) -> Path {
            var path = Path()
            path.addLines(points.map { CGPoint(x: $0.0 * r, y: $0.1 * r) })
            path.closeSubpath()
            return path
        }
        if fruit.ripeness <= 0 {
            let bud = polygon([(0, -0.62), (0.62, 0), (0, 0.62), (-0.62, 0)])
            context.fill(bud, with: .color(JournalPalette.grid))
            context.stroke(bud, with: .color(JournalPalette.vine), lineWidth: 0.9)
        } else if fruit.ripeness < 1 {
            context.fill(circle(r), with: .color(JournalPalette.grid))
            context.stroke(circle(r), with: .color(color), lineWidth: 1)
            var wedge = Path()
            wedge.move(to: .zero)
            wedge.addArc(center: .zero, radius: r * 0.66, startAngle: .degrees(-90),
                         endAngle: .degrees(-90 + 360 * fruit.ripeness), clockwise: false)
            wedge.closeSubpath()
            context.fill(wedge, with: .color(color))
        } else {
            context.fill(circle(r + 0.9), with: .color(JournalPalette.grid))
            context.fill(circle(r), with: .color(color))
            context.stroke(circle(r * 0.62), with: .color(JournalPalette.grid), lineWidth: 0.8)
            context.fill(polygon([(0, -0.42), (0.13, -0.13), (0.42, 0), (0.13, 0.13),
                                  (0, 0.42), (-0.13, 0.13), (-0.42, 0), (-0.13, -0.13)]),
                         with: .color(JournalPalette.grid))
        }
    }
}

/// 三種葉形，長度 1、從原點往右長。
private enum VineLeafShapes {
    static func path(_ kind: TomatoVine.Leaf.Kind) -> Path {
        switch kind {
        case .blade: blade
        case .hook: hook
        case .trident: trident
        }
    }

    /// 彎刀
    private static let blade = curves([
        .curve(0.25, -0.5, 0.75, -0.55, 1, -0.05), .curve(0.7, -0.22, 0.45, -0.12, 0.3, 0.12),
        .curve(0.2, 0.2, 0.08, 0.16, 0, 0),
    ])
    /// 捲鉤
    private static let hook = curves([
        .curve(0.1, -0.45, 0.6, -0.66, 0.86, -0.34), .curve(1.04, -0.08, 0.84, 0.2, 0.6, 0.12),
        .curve(0.42, 0.05, 0.46, -0.18, 0.62, -0.16), .curve(0.56, -0.06, 0.7, 0.02, 0.74, -0.12),
        .curve(0.76, -0.32, 0.5, -0.36, 0.34, -0.12), .curve(0.26, 0.04, 0.1, 0.12, 0, 0),
    ])
    /// 三叉
    private static let trident = curves([
        .curve(0.15, -0.34, 0.4, -0.5, 0.62, -0.52), .line(0.56, -0.34), .curve(0.7, -0.36, 0.84, -0.3, 0.96, -0.2),
        .line(0.74, -0.13), .curve(0.84, -0.06, 0.9, 0.04, 0.92, 0.16), .curve(0.6, 0.02, 0.25, 0.24, 0, 0),
    ])

    private enum Segment {
        case curve(Double, Double, Double, Double, Double, Double)
        case line(Double, Double)
    }

    private static func curves(_ segments: [Segment]) -> Path {
        var path = Path()
        path.move(to: .zero)
        for segment in segments {
            switch segment {
            case let .curve(x1, y1, x2, y2, x, y):
                path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
            case let .line(x, y):
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        path.closeSubpath()
        return path
    }
}
#endif
