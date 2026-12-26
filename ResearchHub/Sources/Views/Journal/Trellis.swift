#if os(macOS)
import SwiftUI

/// 時間軸的底：稀疏的交叉斜線像爬藤的網子，經過的時間是綠的。整個區域只畫一張，線跨天才會連續。
struct Trellis: View {
    /// 已經過去的範圍；nil = 整張都是過去
    var past: PastRegion?
    private static let spacing: CGFloat = 30

    var body: some View {
        Canvas { context, size in
            var net = Path()
            for x in stride(from: 0, to: size.width + size.height, by: Self.spacing) {
                net.move(to: CGPoint(x: x, y: 0))
                net.addLine(to: CGPoint(x: x - size.height, y: size.height))
                net.move(to: CGPoint(x: size.width - x, y: 0))
                net.addLine(to: CGPoint(x: size.width - x + size.height, y: size.height))
            }
            let area = CGRect(origin: .zero, size: size)
            let elapsed = past?.path(in: area) ?? Path(area)
            var ahead = context, behind = context
            ahead.clip(to: elapsed, options: .inverse)
            ahead.stroke(net, with: .color(JournalPalette.trellis), lineWidth: 1)
            behind.clip(to: elapsed)
            behind.stroke(net, with: .color(JournalPalette.trellisPast), lineWidth: 1.2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 週／日檢視裡已經過去的範圍：前面幾天整欄，加上今天到現在為止。
nonisolated struct PastRegion: Shape {
    /// 總共幾欄、整欄都過去的有幾欄
    let columns: Int
    let fullColumns: Int
    /// 今天那一欄過去到多高；nil = 今天不在畫面上
    let todayHeight: CGFloat?

    func path(in rect: CGRect) -> Path {
        let column = rect.width / CGFloat(max(columns, 1))
        var path = Path(CGRect(x: rect.minX, y: rect.minY, width: column * CGFloat(fullColumns), height: rect.height))
        if let todayHeight {
            path.addRect(CGRect(x: rect.minX + column * CGFloat(fullColumns), y: rect.minY,
                                width: column, height: min(max(todayHeight, 0), rect.height)))
        }
        return path
    }
}
#endif
