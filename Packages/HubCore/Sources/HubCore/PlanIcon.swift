import Foundation

/// 一件事的小圖示（月曆格子、「要排的事」清單）。
///
/// 決定順序：自己挑過的 → 名稱裡的關鍵字 → 都對不上就用名稱的第一個字。
/// 存檔的字串是 `rawValue`：十二個圖示的名字、`text`（第一個字），或任何一個 emoji／字。
public enum PlanIcon: Equatable, Hashable, Sendable {
    case symbol(Symbol)
    /// 名稱的第一個字
    case firstCharacter
    /// 自己打的一個 emoji 或字
    case custom(String)

    public enum Symbol: String, CaseIterable, Sendable {
        case pen, book, slide, check, code, chart, mail, people, run, cart, cup, home

        /// 名稱裡出現這些字就用這個圖示
        var pattern: String {
            switch self {
            case .pen: "proposal|寫|稿|論文|draft|paper|report|報告|日記"
            case .book: "讀|看書|複習|念|read|study|書"
            case .slide: "口試|講稿|投影片|簡報|演講|試講|報告上台|slide|talk|seminar"
            case .check: "作業|改考卷|批改|習題|考試|homework|exam|grading"
            case .code: "程式|跑|code|coding|debug|train|訓練|模型|模擬"
            case .chart: "結果|資料|數據|畫圖|分析|plot|data|計算|推導"
            case .mail: "信|郵件|回覆|mail|審稿|referee"
            case .people: "家教|會|討論|meeting|見面|聚|面談"
            case .run: "運動|健身|跑步|球|瑜珈|gym|游泳"
            case .cart: "買|採購|領|寄|繳|shop"
            case .cup: "吃|飯|餐|咖啡|coffee|lunch|dinner"
            case .home: "家|打掃|洗|倒垃圾|整理房"
            }
        }

        /// 比較特定的先比對（「跑步」要先於「跑」、「講稿」先於「稿」）
        static let matchingOrder: [Symbol] = [
            .run, .slide, .check, .mail, .people, .chart, .code, .book, .cart, .cup, .home, .pen
        ]
    }

    public init?(rawValue: String) {
        let text = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = text.first else { return nil }
        if text == "text" { self = .firstCharacter }
        else if let symbol = Symbol(rawValue: text) { self = .symbol(symbol) }
        else { self = .custom(String(first)) }
    }

    public var rawValue: String {
        switch self {
        case .symbol(let symbol): symbol.rawValue
        case .firstCharacter: "text"
        case .custom(let text): text
        }
    }

    /// 沒自己挑過時，照名稱猜
    public static func guess(from name: String) -> PlanIcon {
        let match = Symbol.matchingOrder.first {
            name.range(of: $0.pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        return match.map(PlanIcon.symbol) ?? .firstCharacter
    }

    /// 要顯示成字的圖示：第一個字（英文大寫）或自己打的那個字；畫成圖的回 nil
    public func text(for name: String) -> String? {
        switch self {
        case .symbol: nil
        case .firstCharacter: name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
        case .custom(let text): text
        }
    }
}
