#if os(macOS)
import SwiftUI

/// 時間軸收起沒事的深夜的地方：蓋掉斜線，畫一條波浪線。日、週檢視共用。
struct AxisFold: View {
    let height: CGFloat

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(x: 0, y: 1, width: size.width, height: size.height - 1)), with: .color(JournalPalette.grid))
            var wave = Path()
            wave.move(to: CGPoint(x: 0, y: size.height / 2))
            for x in stride(from: 0, to: size.width, by: 12) {
                wave.addCurve(to: CGPoint(x: x + 12, y: size.height / 2),
                              control1: CGPoint(x: x + 4, y: size.height / 2 - 5),
                              control2: CGPoint(x: x + 8, y: size.height / 2 + 5))
            }
            context.stroke(wave, with: .color(.secondary.opacity(0.6)), lineWidth: 1)
        }
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
