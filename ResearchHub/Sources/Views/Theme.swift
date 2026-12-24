import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// App 外觀主題。
///
/// `.ambient` 是原本的流光紫（材質模糊 + 漸層背景）；
/// `.ink` 是黑底白字，用「深度階梯」分層：每一層之間差 4–6% 亮度，再加一條 hairline。
///
/// 黑色主題最容易踩的兩個雷，這裡都避開了：
///   1. 不用純黑 #000 當底、也不用純白當字——純白壓在純黑上會有光暈（halation），久看很累。
///   2. 編輯區跟周圍的面板不能同色。這裡讓**編輯區最深**（像一口井），
///      周圍的側邊欄、工具列、卡片一層層往上變亮，所以邊界看得出來。
enum AppTheme: String, CaseIterable, Identifiable {
    case ambient
    case ink

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ambient: "流光紫"
        case .ink: "墨黑"
        }
    }

    var summary: String {
        switch self {
        case .ambient: "半透明材質配紫色流光背景"
        case .ink: "黑底白字，分層靠亮度階梯"
        }
    }

    /// 目前選的主題（存在偏好設定，Mac 與 iPhone 各自記各自的）
    static let storageKey = "settings.theme"

    static var current: AppTheme {
        AppTheme(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .ambient
    }

    /// 墨黑主題強制深色（淺色的語意色壓在黑底上會看不見）
    var forcedColorScheme: ColorScheme? { self == .ink ? .dark : nil }
}

// MARK: - 面板層級

/// 由深到淺的五層。數字越大離使用者越「近」，顏色就越亮。
enum SurfaceLevel {
    /// 寫字的地方：整個 app 最深的一層
    case editor
    /// 視窗底色
    case canvas
    /// 側邊欄、工具列
    case chrome
    /// App 最左邊的導覽側欄（比 chrome 亮一點，跟內容區分得更開）
    case sidebar
    /// 卡片、清單區塊
    case panel
    /// popover、sheet
    case overlay
}

/// 墨黑主題的色票。
enum InkPalette {
    static let editor = Color(hex: 0x08080A)
    static let canvas = Color(hex: 0x0B0B0E)
    static let chrome = Color(hex: 0x121216)
    static let sidebar = Color(hex: 0x1D1D24)
    static let panel = Color(hex: 0x17171C)
    static let overlay = Color(hex: 0x1E1E24)

    /// 分層之間的細線。單靠亮度差在大面積上會看不清楚，補一條 8% 白。
    static let hairline = Color.white.opacity(0.08)
    static let hairlineStrong = Color(hex: 0x2A2A31)

    static let textPrimary = Color(hex: 0xECECF0)
    static let textSecondary = Color(hex: 0xA0A0AA)
    static let textTertiary = Color(hex: 0x6E6E78)

    /// 沿用 app 的紫色識別，但降彩度，免得在黑底上刺眼
    static let accent = Color(hex: 0x8B7CF6)
    static let accentSoft = Color(hex: 0x8B7CF6).opacity(0.18)

    static func color(_ level: SurfaceLevel) -> Color {
        switch level {
        case .editor: editor
        case .canvas: canvas
        case .chrome: chrome
        case .sidebar: sidebar
        case .panel: panel
        case .overlay: overlay
        }
    }

    /// 給 WKWebView 預覽與 NSTextView 用的十六進位字串
    static func hexString(_ level: SurfaceLevel) -> String {
        switch level {
        case .editor: "#08080A"
        case .canvas: "#0B0B0E"
        case .chrome: "#121216"
        case .sidebar: "#1D1D24"
        case .panel: "#17171C"
        case .overlay: "#1E1E24"
        }
    }
}

/// logo 的兩個顏色。深綠在深色底上太暗（對比約 2:1），所以深色模式只拿它當色塊，線條和字用米白。
enum BrandPalette {
    static let green = Color(hex: 0x14524C)
    static let cream = Color(hex: 0xF0EEE4)

    /// 立體字的漸層：同色系，上亮下暗。深色底用提亮的綠，淺色底以 logo 綠為中心。
    static func raised(_ scheme: ColorScheme) -> LinearGradient {
        let colors = scheme == .dark
            ? [Color(hex: 0xA6E6DA), Color(hex: 0x4FB3A5), Color(hex: 0x1F7A70)]
            : [Color(hex: 0x2E8C80), green, Color(hex: 0x0D3B36)]
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }
}

/// 日記三種檢視（月／週／日）共用的顏色與圓角。只在這裡定義，換 app 主題時改這一段就好。
enum JournalPalette {
    /// 月曆格子與時間軸的底。圖案描邊、色塊都壓在它上面，所以要是不透明的實色
    static let grid = Color(light: 0xFFFFFF, dark: 0x08080A)
    /// 清單、日期列的底
    static let side = Color(light: 0xF4F3F7, dark: 0x121216)
    static let line = Color(light: 0xE2DEEF, dark: 0x2A2A31)
    /// 過去時間的斜線
    static let hatch = Color(light: 0x1B1726, dark: 0xFFFFFF, lightOpacity: 0.14, darkOpacity: 0.19)
    /// 「現在」那條橫線（跟番茄的顏色分開）
    static let now = Color(light: 0x1F6FD6, dark: 0x6CB2FF)
    /// 番茄藤與它攀的直線：logo 的綠
    static let vine = Color(hex: 0x14524C)
    /// 圖騰番茄的蒂頭：logo 的綠；深色底用提亮的同色系，小小一顆才看得到（editor.html 的 --tomato-leaf 同一組）
    static let leaf = Color(light: 0x14524C, dark: 0x4FB3A5)
    /// 過了沒做的提醒
    static let missed = Color(light: 0xD02F4B, dark: 0xFF6B81)

    private static let unripe = Color(light: 0x4F9E3A, dark: 0x8FD14F)
    private static let turning = Color(light: 0xD9A013, dark: 0xFFD23F)
    private static let ripe = Color(light: 0xDC3B36, dark: 0xF2544C)

    /// 番茄進度的顏色：綠 → 黃 → 紅，`progress` 是 0…1
    static func ripeness(_ progress: Double) -> Color {
        let p = min(max(progress, 0), 1)
        return p < 0.5 ? unripe.mix(with: turning, by: p * 2) : turning.mix(with: ripe, by: p * 2 - 1)
    }

    nonisolated static let blockRadius: CGFloat = 7

    /// Apple 原生的連續圓角矩形
    nonisolated static func rounded(_ radius: CGFloat = blockRadius) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}

extension Color {
    /// 淺色／深色外觀各一個顏色
    init(light: UInt32, dark: UInt32, lightOpacity: Double = 1, darkOpacity: Double = 1) {
        #if canImport(AppKit)
        let lightColor = NSColor(Color(hex: light).opacity(lightOpacity))
        let darkColor = NSColor(Color(hex: dark).opacity(darkOpacity))
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor
        })
        #else
        let lightColor = UIColor(Color(hex: light).opacity(lightOpacity))
        let darkColor = UIColor(Color(hex: dark).opacity(darkOpacity))
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? darkColor : lightColor })
        #endif
    }
}

// MARK: - 套用

private struct SurfaceModifier: ViewModifier {
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.ambient.rawValue
    let level: SurfaceLevel
    /// 流光紫主題要用的材質（保持原本的外觀不動）
    let material: Material

    func body(content: Content) -> some View {
        let theme = AppTheme(rawValue: themeRaw) ?? .ambient
        if theme == .ink {
            content.background(InkPalette.color(level))
        } else {
            content.background(material)
        }
    }
}

private struct InkOnlyModifier: ViewModifier {
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.ambient.rawValue
    let level: SurfaceLevel

    func body(content: Content) -> some View {
        if AppTheme(rawValue: themeRaw) == .ink {
            content.background(InkPalette.color(level))
        } else {
            content
        }
    }
}

extension View {
    /// 依主題上背景：流光紫走材質、墨黑走實色階梯。
    func surface(_ level: SurfaceLevel, ambient material: Material = .regularMaterial) -> some View {
        modifier(SurfaceModifier(level: level, material: material))
    }

    /// 只有墨黑主題才上色，流光紫維持原本的系統外觀（例如側邊欄的原生材質）。
    func inkSurface(_ level: SurfaceLevel) -> some View {
        modifier(InkOnlyModifier(level: level))
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1)
    }
}
