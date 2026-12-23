import Foundation

/// 投資罐的「買了什麼」：寫在日記任一行的 `@buy(金額, 商品, 日期?)` 標記（docs/ARCHITECTURE.md 5.7）。
///   - 買 0050 @buy(5000, 0050)            買入日＝那篇日記的日期
///   - 補登 @buy(5000, 0050, 12/20)        第三個參數指定買入日（M/d、yyyy-MM-dd、yyyy/M/d）
/// 金額是純數字（不要千分位逗號）；一行可以有多個 @buy，各算一筆。
/// 跟 `jars.json` 的 `investments`（舊的記法）一樣只是紀錄：不改投資罐的水位，
/// 只把水位分成「已買」與「還沒買」兩層（`JarBook.investLayers`）。
public nonisolated struct JarPurchase: Hashable, Sendable, Identifiable {
    public enum Source: Hashable, Sendable {
        /// 日記那天的第幾行（點一筆跳到那天的日記）
        case journal(day: Date, line: Int)
        /// `jars.json` 的 `investments`
        case book(UUID)
    }

    /// 買入日（startOfDay）
    public let date: Date
    /// 商品（例：0050）；沒寫 = 空字串
    public let name: String
    public let amount: Double
    /// 這一行去掉 @buy 與前綴後的文字；`investments` 的 note
    public let note: String
    public let source: Source

    public init(date: Date, name: String, amount: Double, note: String = "", source: Source) {
        self.date = date; self.name = name; self.amount = amount; self.note = note; self.source = source
    }

    public var id: String {
        switch source {
        case .journal(let day, let line): "j\(day.timeIntervalSince1970)#\(line)#\(name)#\(amount)#\(date.timeIntervalSince1970)"
        case .book(let id): "b\(id.uuidString)"
        }
    }

    /// 寫在哪一天的日記（`investments` 來的 = nil）
    public var journalDay: Date? {
        if case .journal(let day, _) = source { return day }
        return nil
    }
}

public nonisolated enum BuyParser {
    /// 日記裡還沒換算成日期的一筆（快取用：同一份檔換一天解讀時，M/d 的年份才會跟著變）
    public struct Raw: Hashable, Sendable {
        public let lineIndex: Int
        public let amount: Double
        public let name: String
        public let dateText: String?
        public let note: String
    }

    private static let pattern = try! NSRegularExpression(
        pattern: #"@buy\(\s*(\d+(?:\.\d+)?)\s*(?:,\s*([^,)]*?)\s*(?:,\s*([^,)]*?)\s*)?)?\)"#,
        options: [.caseInsensitive])

    /// 一行裡的所有 @buy。金額不是數字的寫法整個略過（照舊當普通文字）。
    public static func buys(inLine line: String) -> [(amount: Double, name: String, dateText: String?)] {
        let ns = line as NSString
        return pattern.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let amount = Double(ns.substring(with: m.range(at: 1))), amount > 0 else { return nil }
            func group(_ i: Int) -> String? {
                guard m.range(at: i).location != NSNotFound else { return nil }
                let s = ns.substring(with: m.range(at: i)).trimmingCharacters(in: .whitespaces)
                return s.isEmpty ? nil : s
            }
            return (amount, group(2) ?? "", group(3))
        }
    }

    /// 把 @buy(...) 從文字裡拿掉（待辦顯示用；TodoMeta.parse 也靠它）
    public static func strippingBuys(_ text: String) -> String {
        let ns = text as NSString
        return pattern.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }

    /// 整份日記 → 還沒換算日期的條目
    public static func raw(in content: String) -> [Raw] {
        var result: [Raw] = []
        for (i, line) in content.components(separatedBy: "\n").enumerated() {
            guard line.localizedCaseInsensitiveContains("@buy(") else { continue }
            let buys = buys(inLine: line)
            guard !buys.isEmpty else { continue }
            let note = LedgerParser.displayNote(LedgerParser.strippingSpends(strippingBuys(line)))
            for b in buys {
                result.append(Raw(lineIndex: i, amount: b.amount, name: b.name, dateText: b.dateText, note: note))
            }
        }
        return result
    }

    /// 換算成那天日記的購買紀錄：沒寫日期＝日記那天；日期認不得也當日記那天（錢不丟）。
    public static func purchases(_ raw: [Raw], day: Date, calendar: Calendar = .current) -> [JarPurchase] {
        let journalDay = calendar.startOfDay(for: day)
        return raw.map { r in
            let date = r.dateText.flatMap { date(from: $0, journalDay: journalDay, calendar: calendar) } ?? journalDay
            return JarPurchase(date: date, name: r.name, amount: r.amount, note: r.note,
                               source: .journal(day: journalDay, line: r.lineIndex))
        }
    }

    public static func purchases(in content: String, day: Date, calendar: Calendar = .current) -> [JarPurchase] {
        purchases(raw(in: content), day: day, calendar: calendar)
    }

    /// `12/20`、`2026-12-20`、`2026/12/20`。只寫月日時取日記那年；那天比日記還晚就是去年（補登的是過去的事）。
    public static func date(from text: String, journalDay: Date, calendar: Calendar = .current) -> Date? {
        let parts = text.split(whereSeparator: { $0 == "/" || $0 == "-" || $0 == "." })
            .map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard !parts.contains(nil) else { return nil }
        let n = parts.compactMap { $0 }
        var c = DateComponents()
        switch n.count {
        case 2:
            c.year = calendar.component(.year, from: journalDay); c.month = n[0]; c.day = n[1]
        case 3 where n[0] >= 1000:
            c.year = n[0]; c.month = n[1]; c.day = n[2]
        default:
            return nil
        }
        guard let m = c.month, (1...12).contains(m), let d = c.day, (1...31).contains(d),
              var result = calendar.date(from: c),
              calendar.component(.day, from: result) == d else { return nil }
        if n.count == 2, result > journalDay,
           let lastYear = calendar.date(byAdding: .year, value: -1, to: result) {
            result = lastYear
        }
        return calendar.startOfDay(for: result)
    }

    /// 一筆購買寫成日記的一行：`- 買 0050 @buy(5000, 0050)`；買入日不是 `on` 那天才寫第三個參數（M/d）。
    public static func line(amount: Double, name: String, date: Date? = nil, note: String = "",
                            on day: Date, calendar: Calendar = .current) -> String {
        let a = amount.rounded() == amount ? String(Int(amount)) : String(amount)
        // 商品名裡的逗號、括號會讓標記讀不回來
        let n = name.replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "(", with: "（").replacingOccurrences(of: ")", with: "）")
            .trimmingCharacters(in: .whitespaces)
        var args = [a, n]
        if let date, !calendar.isDate(date, inSameDayAs: day) {
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            let sameYear = c.year == calendar.component(.year, from: day) && date <= day
            args.append(sameYear ? "\(c.month!)/\(c.day!)"
                                 : String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!))
        }
        let marker = "@buy(\(args.joined(separator: ", ")))"
        let text = note.trimmingCharacters(in: .whitespaces)
        let prefix = text.isEmpty ? (n.isEmpty ? "" : "買 \(n)") : text
        return prefix.isEmpty ? "- \(marker)" : "- \(prefix) \(marker)"
    }
}
