import SwiftUI
import HubCore
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

// 罐子頁的漫畫風格零件（docs/ARCHITECTURE.md 5.7 ③）：低彩度配色、墨線、網點、對齊的分格。
// 只有畫圖，不碰資料。

// MARK: - 配色

extension JarKind {
    /// 罐子裡的顏色
    var fill: Color {
        switch self {
        case .need: Color(hex: "#8FA7BC")
        case .invest: Color(hex: "#9DB49A")
        case .save: Color(hex: "#D6BE8E")
        case .fun: Color(hex: "#D2A3A4")
        }
    }

    /// 蓋子、名牌字
    var deep: Color {
        switch self {
        case .need: Color(hex: "#6F879C")
        case .invest: Color(hex: "#7C9479")
        case .save: Color(hex: "#B49C6E")
        case .fun: Color(hex: "#B08283")
        }
    }

    /// 分格底色、表面
    var light: Color {
        switch self {
        case .need: Color(hex: "#C9D5DF")
        case .invest: Color(hex: "#D2DDD0")
        case .save: Color(hex: "#ECDFC4")
        case .fun: Color(hex: "#EAD2D2")
        }
    }

    /// 淺底上的文字
    var ink: Color {
        switch self {
        case .need: Color(hex: "#4E6578")
        case .invest: Color(hex: "#56704F")
        case .save: Color(hex: "#7E6838")
        case .fun: Color(hex: "#865A5B")
        }
    }
}

enum Manga {
    /// 墨線
    static let ink = Color.primary
    /// 紙（淺色是米白、深色是炭灰）
    static let paper: Color = {
        #if canImport(AppKit)
        Color(nsColor: NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1)
                : NSColor(srgbRed: 0.985, green: 0.972, blue: 0.953, alpha: 1)
        })
        #else
        Color(uiColor: UIColor { t in
            t.userInterfaceStyle == .dark
                ? UIColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1)
                : UIColor(red: 0.985, green: 0.972, blue: 0.953, alpha: 1)
        })
        #endif
    }()
    static let coin = Color(hex: "#E2C77F")
    static let coinEdge = Color(hex: "#9C7E3C")

    /// 罐子名稱的字（RocknRoll One；沒裝進 app 就退回系統圓體粗字）
    @MainActor static func title(_ size: CGFloat) -> Font {
        registerFont()
        return hasTitleFont ? .custom(titleFontName, size: size) : .system(size: size, weight: .heavy, design: .rounded)
    }

    static let titleFontName = "RocknRollOne-Regular"
    @MainActor private static var registered = false
    @MainActor private static var hasTitleFont = false

    @MainActor private static func registerFont() {
        guard !registered else { return }
        registered = true
        for ext in ["ttf", "otf"] {
            if let url = Bundle.main.url(forResource: titleFontName, withExtension: ext) {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        #if canImport(AppKit)
        hasTitleFont = NSFont(name: titleFontName, size: 12) != nil
        #else
        hasTitleFont = UIFont(name: titleFontName, size: 12) != nil
        #endif
    }
}

// MARK: - 分格

/// 漫畫的一格：墨線框、可選的底色。全部的格子用同一個框線寬，對齊靠外層的 Grid／HStack。
struct MangaPanel<Content: View>: View {
    var tint: Color? = nil
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                ZStack {
                    Manga.paper
                    if let tint { tint.opacity(0.3) }
                }
            }
            .overlay(Rectangle().strokeBorder(Manga.ink, lineWidth: 2))
    }
}

/// 格子左上角的小方框標題（「收入入帳」「願望」）
struct MangaCaption: View {
    let text: LocalizedStringKey
    var body: some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Manga.paper)
            .overlay(Rectangle().strokeBorder(Manga.ink, lineWidth: 1.2))
    }
}

// MARK: - 罐子

/// 罐身（不含蓋子）：窄的瓶口、圓肩、直身、圓底角
struct JarBodyShape: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        var p = Path()
        p.move(to: CGPoint(x: r.minX + 0.14 * w, y: r.minY))
        p.addCurve(to: CGPoint(x: r.minX, y: r.minY + 0.22 * h),
                   control1: CGPoint(x: r.minX + 0.14 * w, y: r.minY + 0.08 * h),
                   control2: CGPoint(x: r.minX, y: r.minY + 0.09 * h))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - 0.08 * h))
        p.addQuadCurve(to: CGPoint(x: r.minX + 0.12 * w, y: r.maxY), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - 0.12 * w, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY - 0.08 * h), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + 0.22 * h))
        p.addCurve(to: CGPoint(x: r.minX + 0.86 * w, y: r.minY),
                   control1: CGPoint(x: r.maxX, y: r.minY + 0.09 * h),
                   control2: CGPoint(x: r.minX + 0.86 * w, y: r.minY + 0.08 * h))
        p.closeSubpath()
        return p
    }
}

/// 右側較粗的陰影線（漫畫的線條粗細變化）
struct JarShadowEdge: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        var p = Path()
        p.move(to: CGPoint(x: r.maxX, y: r.minY + 0.30 * h))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - 0.08 * h))
        p.addQuadCurve(to: CGPoint(x: r.maxX - 0.12 * w, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        return p
    }
}

/// 網點（screentone）
struct ScreenTone: View {
    var spacing: CGFloat = 5
    var radius: CGFloat = 0.9
    var color: Color = .black.opacity(0.22)

    var body: some View {
        Canvas { ctx, size in
            var y: CGFloat = spacing / 2
            var row = 0
            while y < size.height {
                var x: CGFloat = (row % 2 == 0 ? spacing / 2 : spacing)
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                             with: .color(color))
                    x += spacing
                }
                y += spacing * 0.87
                row += 1
            }
        }
        .allowsHitTesting(false)
    }
}

/// 斜線（蓋子用）
struct Hatch: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                p.move(to: CGPoint(x: x, y: size.height))
                p.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 4
            }
            ctx.stroke(p, with: .color(.black.opacity(0.3)), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

/// 一枚金幣（側看的橢圓）
struct CoinView: View {
    var width: CGFloat = 22
    var body: some View {
        Ellipse()
            .fill(Manga.coin)
            .overlay(Ellipse().strokeBorder(Manga.coinEdge, lineWidth: 1.2))
            .frame(width: width, height: width * 0.33)
    }
}

/// 一個罐子：玻璃罐身、照水位填色、網點陰影、表面幾枚金幣、蓋子、名牌。
/// `level` 0…1（超過 1 畫滿）；`dropToken` 每變一次就有一枚金幣掉進來、罐子輕輕彈一下。
struct JarGraphic: View {
    let kind: JarKind
    let level: Double
    var dropToken: Int = 0
    var dropDelay: Double = 0
    var size = CGSize(width: 116, height: 182)
    /// 投資罐分兩層：水裡從底部算起有多少比例是「已買」（不透明），其餘＝還沒買（半透明）。nil = 一層
    var solidFraction: Double? = nil
    /// 買超過撥入：罐身描警示色的邊
    var warn = false

    @State private var coinOffset: CGFloat = -140
    @State private var coinOpacity: Double = 0
    @State private var bob: CGFloat = 0
    @State private var shownLevel: Double = 0
    /// 金幣正在掉：這時水位等金幣落地才動
    @State private var dropping = false

    private var lidHeight: CGFloat { size.height * 0.11 }
    private var bodySize: CGSize { CGSize(width: size.width, height: size.height - lidHeight + 2) }

    var body: some View {
        let bw = bodySize.width, bh = bodySize.height
        let liquid = shownLevel <= 0 ? 0 : bh * (0.06 + 0.82 * min(shownLevel, 1))
        ZStack(alignment: .top) {
            // 地上的影子
            Ellipse()
                .fill(kind.deep.opacity(0.25))
                .frame(width: bw * 1.1, height: 9)
                .offset(y: size.height - 1)   // 整個在罐底下面：不能透過玻璃看到，空罐才不會像還剩一點

            // 罐身
            ZStack(alignment: .bottom) {
                JarBodyShape().fill(Manga.paper.opacity(0.6))
                // 空罐子整個不畫：表面那顆橢圓有固定高度，水位 0 時會留在罐底像還剩一點
                if liquid > 0 { ZStack(alignment: .top) {
                    if let solid = solidFraction {
                        let solidHeight = liquid * min(max(solid, 0), 1)
                        VStack(spacing: 0) {
                            Rectangle().fill(kind.fill.opacity(0.35))
                            Rectangle().fill(kind.fill).frame(height: solidHeight)
                                .overlay(alignment: .top) {
                                    // 分界線：已買／還沒買。深色罐色＋一條亮線，深色、淺色模式都看得到
                                    if solidHeight > 0, solidHeight < liquid - 1 {
                                        VStack(spacing: 0) {
                                            Rectangle().fill(Color.white.opacity(0.7)).frame(height: 1)
                                            Rectangle().fill(kind.deep).frame(height: 2)
                                        }
                                        .offset(y: -1)
                                    }
                                }
                        }
                    } else {
                        Rectangle().fill(kind.fill)
                    }
                    ScreenTone()
                        .frame(width: bw * 0.42)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    Ellipse()
                        // 上層是還沒買的錢（半透明）時，水面也跟著半透明，不然看起來還是一整塊
                        .fill(kind.light.opacity((solidFraction ?? 1) < 0.999 ? 0.45 : 1))
                        .frame(width: bw * 1.05, height: 11)
                        .offset(y: -5.5)
                    HStack(spacing: 6) { CoinView(); CoinView().offset(y: 2) }
                        .offset(x: -4, y: -6)
                        .opacity(liquid > 14 ? 1 : 0)
                }
                .frame(height: liquid)
                .transition(.opacity) }
            }
            .frame(width: bw, height: bh)
            .clipShape(JarBodyShape())
            .overlay(JarShape(bw: bw, bh: bh))
            .overlay { if warn { JarBodyShape().stroke(Color.orange, lineWidth: 3) } }
            .offset(y: lidHeight - 2)

            // 蓋子
            ZStack {
                RoundedRectangle(cornerRadius: 3).fill(kind.deep)
                Hatch().clipShape(RoundedRectangle(cornerRadius: 3))
                RoundedRectangle(cornerRadius: 3).strokeBorder(Manga.ink, lineWidth: 2)
            }
            .frame(width: bw * 0.84, height: lidHeight)

            // 名牌
            Text(kind.title)
                .font(Manga.title(17))
                .foregroundStyle(kind.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color(hex: "#FBF8F3"))
                .overlay(Rectangle().strokeBorder(Manga.ink, lineWidth: 1.5))
                .offset(y: lidHeight + bh * 0.48)

            // 掉下來的金幣
            CoinView()
                .opacity(coinOpacity)
                .offset(y: coinOffset)
        }
        .frame(width: size.width, height: size.height + 8, alignment: .top)
        .offset(y: bob)
        .onAppear { shownLevel = level }
        .onChange(of: level) { _, new in
            if !dropping { withAnimation(.easeInOut(duration: 0.8)) { shownLevel = new } }
        }
        .onChange(of: dropToken) { _, _ in dropCoin() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(kind.title))
    }

    private func dropCoin() {
        let landing = lidHeight + bodySize.height * (1 - 0.06 - 0.82 * min(max(level, 0), 1)) - 4
        coinOffset = -120
        coinOpacity = 0
        dropping = true
        DispatchQueue.main.asyncAfter(deadline: .now() + dropDelay) {
            withAnimation(.easeIn(duration: 0.12)) { coinOpacity = 1 }
            withAnimation(.timingCurve(0.5, 0, 0.8, 0.6, duration: 0.65)) { coinOffset = landing }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.62) {
                withAnimation(.easeOut(duration: 0.15)) { coinOpacity = 0 }
                withAnimation(.easeInOut(duration: 1.0)) { shownLevel = level }
                dropping = false
                withAnimation(.spring(response: 0.25, dampingFraction: 0.4)) { bob = -3 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.5)) { bob = 0 }
                }
            }
        }
    }
}

/// 罐身的玻璃：外框、右側粗線、兩道反光
private struct JarShape: View {
    let bw: CGFloat
    let bh: CGFloat
    var body: some View {
        ZStack(alignment: .topLeading) {
            JarBodyShape().stroke(Manga.ink, lineWidth: 2)
            JarShadowEdge().stroke(Manga.ink, style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
            Capsule().fill(.white.opacity(0.85))
                .frame(width: 4, height: bh * 0.34)
                .offset(x: bw * 0.11, y: bh * 0.30)
            Capsule().fill(.white.opacity(0.85))
                .frame(width: 2.6, height: bh * 0.11)
                .offset(x: bw * 0.2, y: bh * 0.33)
        }
        .frame(width: bw, height: bh)
    }
}

// MARK: - 進度條與印章

/// 細長的本月進度條（墨線框）
struct MonthBar: View {
    let fraction: Double
    let color: Color
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.25))
                Capsule().fill(color)
                    .frame(width: fraction > 0 ? max(6, geo.size.width * min(fraction, 1)) : 0)
                Capsule().strokeBorder(Manga.ink.opacity(0.7), lineWidth: 1)
            }
        }
        .frame(height: 7)
        .animation(.easeInOut(duration: 0.8), value: fraction)
    }
}

/// 階段目標的進度條：整條＝最後一階，每一階一顆圓點（達到就塗滿）
struct StageBar: View {
    let stages: [Double]
    let balance: Double
    let color: Color
    var body: some View {
        GeometryReader { geo in
            let top = max(stages.last ?? 1, 1)
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.25)).frame(height: 7)
                Capsule().fill(color)
                    .frame(width: balance > 0 ? max(6, w * min(balance / top, 1)) : 0, height: 7)
                Capsule().strokeBorder(Manga.ink.opacity(0.7), lineWidth: 1).frame(height: 7)
                ForEach(stages, id: \.self) { s in
                    let reached = balance >= s
                    Circle()
                        .fill(reached ? color : Manga.paper)
                        .overlay(Circle().strokeBorder(Manga.ink, lineWidth: 1.2))
                        .frame(width: 9, height: 9)
                        .position(x: min(max(w * s / top, 4.5), w - 4.5), y: 5.5)
                }
            }
        }
        .frame(height: 11)
        .animation(.easeInOut(duration: 0.8), value: balance)
    }
}

/// 「達成」印章（低彩度的朱紅、略斜）
struct AchievedStamp: View {
    private let red = Color(hex: "#B8615C")
    var body: some View {
        Text("達成")
            .font(Manga.title(15))
            .foregroundStyle(red)
            .padding(9)
            .background(Circle().fill(Manga.paper.opacity(0.85)))
            .overlay(Circle().strokeBorder(red, lineWidth: 2.2))
            .overlay(Circle().inset(by: 4).strokeBorder(red.opacity(0.6), lineWidth: 0.8))
            .rotationEffect(.degrees(-14))
            .accessibilityLabel(Text("本月投資目標達成"))
    }
}
