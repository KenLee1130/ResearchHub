#if os(macOS)
import SwiftUI

/// 滑鼠一碰到就出現的提示。系統的 `.help` 要停一秒多才出來，月曆的小圖示要馬上看得懂是什麼。
///
/// 用法：外層加一次 `.hoverTipLayer()`，裡面的小圖加 `.hoverTip("…")`。
@Observable
final class HoverTipState {
    struct Tip: Equatable {
        let owner: UUID
        let text: String
        let location: CGPoint
    }
    var tip: Tip?
}

private let tipSpace = "hover-tip"

private struct HoverTipModifier: ViewModifier {
    @Environment(HoverTipState.self) private var state: HoverTipState?
    @State private var owner = UUID()
    let text: String

    func body(content: Content) -> some View {
        content
            .onContinuousHover(coordinateSpace: .named(tipSpace)) { phase in
                switch phase {
                case .active(let location):
                    // 停在同一個圖示上就不跟著滑鼠跑
                    if state?.tip?.owner != owner { state?.tip = .init(owner: owner, text: text, location: location) }
                case .ended:
                    if state?.tip?.owner == owner { state?.tip = nil }
                }
            }
            .onDisappear { if state?.tip?.owner == owner { state?.tip = nil } }
            .accessibilityLabel(Text(verbatim: text))
    }
}

private struct HoverTipLayer: ViewModifier {
    @State private var state = HoverTipState()
    @State private var size = CGSize.zero

    func body(content: Content) -> some View {
        content
            .environment(state)
            .overlay {
                GeometryReader { geo in
                    if let tip = state.tip {
                        Text(verbatim: tip.text)
                            .font(.callout)
                            .foregroundStyle(JournalPalette.grid)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.primary, in: JournalPalette.rounded(8))
                            .frame(maxWidth: 260)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                            .position(position(of: tip.location, in: geo.size))
                            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                    }
                }
                .allowsHitTesting(false)
            }
            .coordinateSpace(.named(tipSpace))
    }

    /// 放在滑鼠上方；上面放不下就放下方，左右不超出畫面
    private func position(of point: CGPoint, in bounds: CGSize) -> CGPoint {
        let half = size.width / 2 + 6
        let x = bounds.width > half * 2 ? min(max(point.x, half), bounds.width - half) : bounds.width / 2
        let above = point.y - size.height / 2 - 16
        return CGPoint(x: x, y: above - size.height / 2 > 4 ? above : point.y + size.height / 2 + 22)
    }
}

extension View {
    func hoverTip(_ text: String) -> some View { modifier(HoverTipModifier(text: text)) }
    func hoverTipLayer() -> some View { modifier(HoverTipLayer()) }
}
#endif
