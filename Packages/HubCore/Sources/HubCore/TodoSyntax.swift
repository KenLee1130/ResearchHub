import Foundation

/// 待辦的輕量標記語法（筆記、日記、一般待辦通用），全部可選：
///   - [ ] 讀 CFT @from(7/15) @due(7/25) @est(3h) !high @line(A)
/// 支援（白名單制，其餘 @ 開頭的內容一律當普通文字，不會誤傷信箱等）：
///   !high / !low            優先級（沒寫 = normal）
///   @due(7/10)              到期日：每天在日記自動出現獨立副本，直到到期日（含）
///   @from(7/5)              開始日：@due 副本從這天才開始出現；單獨用 = 只在那天出現一次
///   @every(mon,thu)         循環：每逢那幾天出現（mon/tue/wed/thu/fri/sat/sun）
///   @on(7/10,7/14)          指定日期：只在列出的那幾天出現（不連續工作用）
///   @remind(7/20 09:00)     提醒：到時推播通知（也接受 M/d＝當天 09:00、HH:mm＝今天）
///   @est(3h / 45m / 90)     預估時長（純數字 = 分鐘），排時段時參考；日記裡渲染成蕃茄進度條
///   @pomo(2)                任務自己的進度（已投入幾顆），進度條 ＋/− 改的就是它，不動蕃茄鐘統計
///   @line(名字)             主線歸屬（如 A、B），週檢討分線統計用
///   @spend(120, 餐費)       記帳（LedgerParser 負責解析；這裡只從顯示文字拿掉）
/// 日期可以寫年份（2027/7/10）；只寫 M/d 時，年份由這行字寫下的那天推出來（見 `MarkerDate`）。
public nonisolated enum TodoPriority: Int, Comparable, Hashable, Sendable {
    case low = 0, normal = 1, high = 2
    public static func < (a: TodoPriority, b: TodoPriority) -> Bool { a.rawValue < b.rawValue }
}

public nonisolated struct TodoMeta: Hashable, Sendable {
    /// 去掉標記後的文字（顯示與比對用）
    public let cleanText: String
    public let priority: TodoPriority
    public let due: Date?
    /// 開始日（@from）：@due 副本從這天才開始出現
    public let from: Date?
    /// 循環（@every）：Calendar.weekday 集合（1 = Sun … 7 = Sat）
    public let everyWeekdays: Set<Int>?
    /// 指定日期（@on）：只在這些天出現（startOfDay）
    public let onDates: Set<Date>?
    /// 提醒時刻（@remind）
    public let remind: Date?
    /// 預估時長（分鐘）
    public let estMinutes: Int?
    /// 任務自身已投入的蕃茄顆數（@pomo）
    public let pomoDone: Int?
    /// 主線歸屬（@line(A) → "A"），沒標 = nil
    public let line: String?

    /// 播種去重／任務總覽歸組用的比對鍵：去掉 markdown 強調符號與多餘空白，
    /// 讓「**A @due(x)**」「**A**@due(x)」等寫法變體視為同一任務（否則會重複播種）。
    public var dedupKey: String {
        cleanText
            .replacingOccurrences(of: #"[*_`]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// 給人看的文字（見 `displayText(of:)`）。只用來顯示；跟日記那一行、事件標題比對時要用 `cleanText`。
    public var displayText: String { Self.displayText(of: cleanText) }

    /// 拿掉 markdown 強調符號，還原編輯器存檔時轉掉的 `<`、`>`、`&`。
    public static func displayText(of cleanText: String) -> String {
        cleanText
            .replacingOccurrences(of: #"\*\*|~~|`"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")   // 放最後：「&amp;lt;」是使用者打的「&lt;」
            .trimmingCharacters(in: .whitespaces)
    }

    /// 已過期（到期日在今天之前）
    public var isOverdue: Bool {
        guard let due else { return false }
        return due < Calendar.current.startOfDay(for: .now)
    }

    /// - Parameter writtenOn: 這行字是哪天寫的（日記＝那天）。沒寫年份的日期靠它決定是哪一年，
    ///   所以讀舊日記時一定要給；不給就當成今天寫的。
    public static func parse(_ raw: String, writtenOn: Date = .now, calendar: Calendar = .current) -> TodoMeta {
        var text = raw
        var priority: TodoPriority = .normal
        var due: Date?
        var from: Date?
        var everyWeekdays: Set<Int>?
        var onDates: Set<Date>?
        var remind: Date?
        var estMinutes: Int?
        var pomoDone: Int?
        var line: String?

        // !high / !low（不分大小寫、允許前後空白）
        if let r = text.range(of: #"(?i)!high\b"#, options: .regularExpression) {
            priority = .high
            text.removeSubrange(r)
        } else if let r = text.range(of: #"(?i)!low\b"#, options: .regularExpression) {
            priority = .low
            text.removeSubrange(r)
        }

        // @due(…)：M/d 或 yyyy-M-d
        if let r = text.range(of: #"(?i)@due\(([^)]*)\)"#, options: .regularExpression) {
            let inner = String(text[r])
                .replacingOccurrences(of: #"(?i)@due\("#, with: "", options: .regularExpression)
                .dropLast()
            due = MarkerDate(String(inner))?.resolved(writtenOn: writtenOn, calendar: calendar)
            text.removeSubrange(r)
        }

        // @from(…)：開始日
        if let r = text.range(of: #"(?i)@from\(([^)]*)\)"#, options: .regularExpression) {
            let inner = String(text[r])
                .replacingOccurrences(of: #"(?i)@from\("#, with: "", options: .regularExpression)
                .dropLast()
            let start = MarkerDate(String(inner))
            from = due.flatMap { start?.resolved(notAfter: $0, calendar: calendar) }
                ?? start?.resolved(writtenOn: writtenOn, calendar: calendar)
            text.removeSubrange(r)
        }

        // @est(…)：預估時長
        if let r = text.range(of: #"(?i)@est\(([^)]*)\)"#, options: .regularExpression) {
            let inner = String(text[r])
                .replacingOccurrences(of: #"(?i)@est\("#, with: "", options: .regularExpression)
                .dropLast()
            estMinutes = Self.parseDuration(String(inner))
            text.removeSubrange(r)
        }

        // @every(…)：循環（週幾縮寫，逗號分隔）
        if let r = text.range(of: #"(?i)@every\(([^)]*)\)"#, options: .regularExpression) {
            let inner = String(text[r])
                .replacingOccurrences(of: #"(?i)@every\("#, with: "", options: .regularExpression)
                .dropLast()
            everyWeekdays = Self.parseWeekdays(String(inner))
            text.removeSubrange(r)
        }

        // @on(…)：指定日期（逗號分隔，不連續工作用）
        if let r = text.range(of: #"(?i)@on\(([^)]*)\)"#, options: .regularExpression) {
            let inner = String(text[r])
                .replacingOccurrences(of: #"(?i)@on\("#, with: "", options: .regularExpression)
                .dropLast()
            let dates = String(inner).split(separator: ",").compactMap {
                MarkerDate(String($0))?.resolved(writtenOn: writtenOn, calendar: calendar)
                    .map { calendar.startOfDay(for: $0) }
            }
            onDates = dates.isEmpty ? nil : Set(dates)
            text.removeSubrange(r)
        }

        // @remind(…)：提醒時刻
        if let r = text.range(of: #"(?i)@remind\(([^)]*)\)"#, options: .regularExpression) {
            let inner = String(text[r])
                .replacingOccurrences(of: #"(?i)@remind\("#, with: "", options: .regularExpression)
                .dropLast()
            remind = Self.parseDateTime(String(inner), writtenOn: writtenOn, calendar: calendar)
            text.removeSubrange(r)
        }

        // @pomo(…)：任務自身進度
        if let r = text.range(of: #"(?i)@pomo\(([^)]*)\)"#, options: .regularExpression) {
            let inner = String(text[r])
                .replacingOccurrences(of: #"(?i)@pomo\("#, with: "", options: .regularExpression)
                .dropLast()
            pomoDone = Int(inner.trimmingCharacters(in: .whitespaces))
            text.removeSubrange(r)
        }

        // @line(…)：主線歸屬
        if let r = text.range(of: #"(?i)@line\(([^)]*)\)"#, options: .regularExpression) {
            let inner = String(text[r])
                .replacingOccurrences(of: #"(?i)@line\("#, with: "", options: .regularExpression)
                .dropLast()
                .trimmingCharacters(in: .whitespaces)
            line = inner.isEmpty ? nil : inner
            text.removeSubrange(r)
        }

        // @spend(…)：記帳標記，金額由 LedgerParser 彙總；待辦顯示文字不帶它
        text = LedgerParser.strippingSpends(text)

        let clean = text
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return TodoMeta(cleanText: clean, priority: priority, due: due,
                        from: from, everyWeekdays: everyWeekdays, onDates: onDates,
                        remind: remind, estMinutes: estMinutes, pomoDone: pomoDone, line: line)
    }

    /// "mon,thu" → Calendar.weekday 集合（1 = Sun … 7 = Sat）。認不得的略過。
    private static func parseWeekdays(_ s: String) -> Set<Int>? {
        let map: [String: Int] = [
            "sun": 1, "mon": 2, "tue": 3, "wed": 4, "thu": 5, "fri": 6, "sat": 7,
        ]
        var result = Set<Int>()
        for part in s.lowercased().components(separatedBy: ",") {
            let key = String(part.trimmingCharacters(in: .whitespaces).prefix(3))
            if let d = map[key] { result.insert(d) }
        }
        return result.isEmpty ? nil : result
    }

    /// 提醒時刻："M/d HH:mm"、"yyyy-M-d HH:mm"、"M/d"（當天 09:00）、"HH:mm"（今天）。
    private static func parseDateTime(_ s: String, writtenOn: Date, calendar: Calendar) -> Date? {
        let t = s.trimmingCharacters(in: .whitespaces)
        let parts = t.split(separator: " ", maxSplits: 1).map(String.init)

        func time(_ s: String) -> (h: Int, m: Int)? {
            let c = s.components(separatedBy: ":")
            guard c.count == 2, let h = Int(c[0]), let m = Int(c[1]),
                  (0...23).contains(h), (0...59).contains(m) else { return nil }
            return (h, m)
        }

        if parts.count == 2,
           let day = MarkerDate(parts[0])?.resolved(writtenOn: writtenOn, calendar: calendar),
           let hm = time(parts[1]) {
            return calendar.date(bySettingHour: hm.h, minute: hm.m, second: 0, of: day)
        }
        if parts.count == 1 {
            if let hm = time(parts[0]) {   // 只有時間 = 今天
                return calendar.date(
                    bySettingHour: hm.h, minute: hm.m, second: 0,
                    of: calendar.startOfDay(for: .now))
            }
            // 只有日期 = 當天 09:00
            if let day = MarkerDate(parts[0])?.resolved(writtenOn: writtenOn, calendar: calendar) {
                return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)
            }
        }
        return nil
    }

    /// "2h" / "1.5hr" / "45m" / "30min" / "90"（純數字 = 分鐘）→ 分鐘數。任務總覽的 est 直接輸入也用它解析。
    public static func parseDuration(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        func number(dropping units: [String]) -> Double? {
            for u in units where t.hasSuffix(u) {
                return Double(t.dropLast(u.count).trimmingCharacters(in: .whitespaces))
            }
            return nil
        }
        if let v = number(dropping: ["hrs", "hr", "h"]) { return Int(v * 60) }
        if let v = number(dropping: ["mins", "min", "m"]) { return Int(v) }
        if let v = Double(t) { return Int(v) }
        return nil
    }

    /// "M/d"（今年）或 "yyyy-M-d" → 日期。日記命令列的 /go 跳日用它；
    /// 待辦標記裡的日期要看是哪天寫的，走 `MarkerDate`。
    public static func parseDate(_ s: String, calendar: Calendar) -> Date? {
        guard let marker = MarkerDate(s) else { return nil }
        return marker.date(in: marker.year ?? calendar.component(.year, from: .now), calendar: calendar)
    }
}

/// 標記裡的日期。只寫 `8/16` 時年份沒寫明，要由「哪天寫的」推出來：
///   - 平常就是寫下那天的年份，所以 2026 年夏天的 `@due(8/16)` 到了 2027 年還是過期的。
///   - 已經過去半年以上 → 指的是下一年（12 月寫 `@due(1/10)`）。
///   - 還要十個月以上才到 → 指的是上一年（1 月的日記裡、去年 12 月留下來的 `@due(12/28)`）。
/// 編輯器的徽章（editor.html 的 `parseDateArg`）是同一套規則，要改就兩邊一起改。
nonisolated struct MarkerDate {
    static let monthsPastUntilNextYear = 6
    static let monthsAheadUntilLastYear = 10

    /// 沒寫年份是 nil
    let year: Int?
    let month: Int
    let day: Int

    /// "M/d"、"M-d"、"yyyy/M/d"、"yyyy-M-d"；其他寫法是 nil。
    init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespaces)
            .components(separatedBy: CharacterSet(charactersIn: "-/"))
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count else { return nil }
        switch numbers.count {
        case 3 where numbers[0] > 2000: (year, month, day) = (numbers[0], numbers[1], numbers[2])
        case 2: (year, month, day) = (nil, numbers[0], numbers[1])
        default: return nil
        }
    }

    func date(in year: Int, calendar: Calendar) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    func resolved(writtenOn: Date, calendar: Calendar) -> Date? {
        if let year { return date(in: year, calendar: calendar) }
        let written = calendar.startOfDay(for: writtenOn)
        let writtenYear = calendar.component(.year, from: written)
        guard let sameYear = date(in: writtenYear, calendar: calendar),
              let longPast = calendar.date(byAdding: .month, value: -Self.monthsPastUntilNextYear, to: written),
              let farAhead = calendar.date(byAdding: .month, value: Self.monthsAheadUntilLastYear, to: written)
        else { return nil }
        if sameYear < longPast { return date(in: writtenYear + 1, calendar: calendar) }
        if sameYear > farAhead { return date(in: writtenYear - 1, calendar: calendar) }
        return sameYear
    }

    /// 開始日跟著到期日走：`@from(12/20) @due(1/10)` 的 12/20 是到期日之前最近的那一個。
    func resolved(notAfter end: Date, calendar: Calendar) -> Date? {
        if let year { return date(in: year, calendar: calendar) }
        let endYear = calendar.component(.year, from: end)
        guard let sameYear = date(in: endYear, calendar: calendar) else { return nil }
        return sameYear <= end ? sameYear : date(in: endYear - 1, calendar: calendar)
    }
}
