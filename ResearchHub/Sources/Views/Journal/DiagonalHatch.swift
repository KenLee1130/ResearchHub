#if os(macOS)
import SwiftUI

/// 過去時間的斜線。整個區域只畫一張再裁成「過去」的形狀，線跨天才會連續。
struct DiagonalHatch: View {
    private static let spacing: CGFloat = 12

    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = 0
            while x < size.width + size.height {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x - size.height, y: size.height))
                x += Self.spacing
            }
            context.stroke(path, with: .color(JournalPalette.hatch), lineWidth: 1.5)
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
