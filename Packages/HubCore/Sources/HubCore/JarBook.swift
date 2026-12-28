import Foundation

/// 四個罐子的記帳（docs/ARCHITECTURE.md 5.7）：先存後花。
/// 每筆收入照比例分進四個罐子；投資、儲蓄一入帳就算搬走；固定支出每月從必要罐扣；
/// 日記的 `@spend` 依類別從某個罐子扣；玩樂罐累積的錢依序存願望。
/// 全部存在 `.hub/jars.json`（app 寫、Claude 可讀可改）。這裡只有資料型別與計算，不碰檔案。
public nonisolated enum JarKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case need, invest, save, fun
    public var id: String { rawValue }

    /// 罐子名稱（UI 與 Claude 共用的中文名）
    public var title: String {
        switch self {
        case .need: "必要"
        case .invest: "投資"
        case .save: "儲蓄"
        case .fun: "玩樂"
        }
    }

    /// 寫在 JSON 或日記類別對照裡的名字 → 罐子（英文鍵或中文名都認）
    public init?(name: String) {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        if let k = JarKind(rawValue: key) { self = k; return }
        guard let k = JarKind.allCases.first(where: { $0.title == key }) else { return nil }
        self = k
    }
}

/// 比例（加總應為 1；不是 1 時分配會依比例正規化）
public nonisolated struct JarRatios: Codable, Hashable, Sendable {
    public var need: Double
    public var invest: Double
    public var save: Double
    public var fun: Double

    public init(need: Double, invest: Double, save: Double, fun: Double) {
        self.need = need; self.invest = invest; self.save = save; self.fun = fun
    }

    public static let `default` = JarRatios(need: 0.5, invest: 0.2, save: 0.15, fun: 0.15)

    public subscript(_ k: JarKind) -> Double {
        switch k {
        case .need: need
        case .invest: invest
        case .save: save
        case .fun: fun
        }
    }

    public var total: Double { need + invest + save + fun }

    private enum CodingKeys: String, CodingKey { case need, invest, save, fun }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = JarRatios.default
        need = try c.decodeIfPresent(Double.self, forKey: .need) ?? d.need
        invest = try c.decodeIfPresent(Double.self, forKey: .invest) ?? d.invest
        save = try c.decodeIfPresent(Double.self, forKey: .save) ?? d.save
        fun = try c.decodeIfPresent(Double.self, forKey: .fun) ?? d.fun
    }

    /// 一筆收入照比例拆開。四捨五入到整數，零頭補給必要罐，加總一定等於原金額。
    public func split(_ amount: Double) -> [JarKind: Double] {
        let t = total > 0 ? total : 1
        var result: [JarKind: Double] = [:]
        var assigned = 0.0
        for k in JarKind.allCases where k != .need {
            let v = (amount * self[k] / t).rounded()
            result[k] = v
            assigned += v
        }
        result[.need] = amount - assigned
        return result
    }
}

/// 一筆收入。`split` 存的是入帳當下分進各罐的金額（之後改比例不會改到歷史）。
/// 「不分配」的入帳（報帳退款、朋友還錢）就是整筆只寫在一個罐子。
public nonisolated struct JarIncome: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var amount: Double
    public var note: String
    /// 罐子 → 金額（JSON 鍵用 need/invest/save/fun）
    public var split: [JarKind: Double]

    public init(id: UUID = UUID(), date: Date, amount: Double, note: String = "", split: [JarKind: Double]) {
        self.id = id; self.date = date; self.amount = amount; self.note = note; self.split = split
    }

    /// 有沒有照比例分（只放進一個罐子 = 沒分）
    public var isSplit: Bool { split.values.filter { $0 != 0 }.count > 1 }

    private enum CodingKeys: String, CodingKey { case id, date, amount, note, split }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try c.decode(Date.self, forKey: .date)
        amount = try c.decode(Double.self, forKey: .amount)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        split = JarBook.decodeJarMap(try c.decodeIfPresent([String: Double].self, forKey: .split) ?? [:])
        if split.isEmpty { split = JarRatios.default.split(amount) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(date, forKey: .date)
        try c.encode(amount, forKey: .amount)
        if !note.isEmpty { try c.encode(note, forKey: .note) }
        try c.encode(JarBook.encodeJarMap(split), forKey: .split)
    }
}

/// 固定支出（訂閱、學貸…）：每 `everyMonths` 個月的 `day` 號提醒一次，打勾才從罐子扣。
///
/// 一期用它的月份 `yyyy-MM` 表示。扣款日只決定「提醒哪一期」，不會自己扣款。
/// 2026-12-28 以前是「扣款日一到就自動扣」，舊資料由 `recordingAutomaticCharges` 補成打勾紀錄。
public nonisolated struct JarFixed: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var amount: Double
    /// 幾號扣（1–31；小月扣在月底）
    public var day: Int
    /// 每幾個月一次（1 = 每月、12 = 每年）
    public var everyMonths: Int
    /// 從哪天開始算（決定輪到哪幾個月）
    public var start: Date
    /// 到期日（含當天，之後不再提醒）；nil = 沒有到期
    public var end: Date?
    public var jar: JarKind
    /// 打了勾（已繳、已從罐子扣）的月份。JSON 鍵沿用 `paidEarly`，舊版 app 才不會把它丟掉
    public var ticked: [String]
    /// 扣款日過了、使用者取消打勾的月份：之後會一直提醒到打勾為止
    public var notPaid: [String]
    /// 從哪天起沒打勾就算逾期（更早的不追）；nil = 還沒轉換的舊資料
    public var tickedSince: Date?

    public init(id: UUID = UUID(), name: String, amount: Double, day: Int, everyMonths: Int = 1,
                start: Date, end: Date? = nil, jar: JarKind = .need,
                ticked: [String] = [], notPaid: [String] = [], tickedSince: Date? = nil) {
        self.id = id; self.name = name; self.amount = amount; self.day = day
        self.everyMonths = everyMonths; self.start = start; self.end = end; self.jar = jar
        self.ticked = ticked; self.notPaid = notPaid; self.tickedSince = tickedSince
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, amount, day, everyMonths, start, end, jar, notPaid, tickedSince
        case ticked = "paidEarly"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(amount, forKey: .amount)
        try c.encode(day, forKey: .day)
        try c.encode(everyMonths, forKey: .everyMonths)
        try c.encode(start, forKey: .start)
        try c.encodeIfPresent(end, forKey: .end)
        try c.encode(jar.rawValue, forKey: .jar)
        if !ticked.isEmpty { try c.encode(ticked, forKey: .ticked) }
        if !notPaid.isEmpty { try c.encode(notPaid, forKey: .notPaid) }
        try c.encodeIfPresent(tickedSince, forKey: .tickedSince)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        amount = try c.decode(Double.self, forKey: .amount)
        day = min(max(try c.decodeIfPresent(Int.self, forKey: .day) ?? 1, 1), 31)
        everyMonths = max(try c.decodeIfPresent(Int.self, forKey: .everyMonths) ?? 1, 1)
        start = try c.decodeIfPresent(Date.self, forKey: .start) ?? .distantPast
        end = try c.decodeIfPresent(Date.self, forKey: .end)
        jar = (try c.decodeIfPresent(String.self, forKey: .jar)).flatMap(JarKind.init(name:)) ?? .need
        ticked = try c.decodeIfPresent([String].self, forKey: .ticked) ?? []
        notPaid = try c.decodeIfPresent([String].self, forKey: .notPaid) ?? []
        tickedSince = try c.decodeIfPresent(Date.self, forKey: .tickedSince)
    }

    // MARK: 這一列的圓圈代表哪一期

    /// 圓圈對應的那一期
    public struct Period: Hashable, Sendable {
        /// 這一期的扣款日
        public let date: Date
        public let isPaid: Bool
        /// 扣款日到了還沒打勾（列上標紅字）
        public let isLate: Bool
    }

    /// 現在該打勾的那一期：先補最早一期逾期的，再來是這個月的，都沒有就是下一期（先繳）。
    /// 已到期、沒有下一期 = nil。
    public func currentPeriod(_ now: Date, calendar: Calendar = .current) -> Period? {
        let late = lateDates(now, calendar: calendar)
        guard let date = late.first
                ?? dateThisMonth(now, calendar: calendar)
                ?? upcomingDates(after: now, calendar: calendar).first else { return nil }
        return Period(date: date, isPaid: isTicked(date, calendar: calendar), isLate: late.contains(date))
    }

    /// 下一個還沒打勾的扣款日（今天以後）
    public func nextCharge(after now: Date, calendar: Calendar = .current) -> Date? {
        upcomingDates(after: now, calendar: calendar).first { !isTicked($0, calendar: calendar) }
    }

    /// 最近一期打過勾的扣款日（給「取消打勾」用）
    public func lastTickedDate(calendar: Calendar = .current) -> Date? {
        ticked.compactMap { chargeDate(forKey: $0, calendar: calendar) }.max()
    }

    /// 打勾或取消某一期。取消一期已經到了扣款日的，會記進 `notPaid` 繼續提醒。
    public mutating func setPaid(_ paid: Bool, period date: Date, now: Date, calendar: Calendar = .current) {
        let key = Self.periodKey(date, calendar: calendar)
        ticked.removeAll { $0 == key }
        notPaid.removeAll { $0 == key }
        if paid {
            ticked.append(key)
        } else if date <= calendar.startOfDay(for: now), date >= calendar.startOfDay(for: start) {
            notPaid.append(key)
        }
    }

    /// 打了勾、扣款日在 `from`（含）以後的款。先繳的也算：打勾當下錢就離開罐子了。
    /// 只看打勾紀錄，所以之後改開始日、到期日不會動到已經扣掉的錢。
    public func paidCharges(from: Date, calendar: Calendar = .current) -> [Date] {
        let first = calendar.startOfDay(for: from)
        return Set(ticked).compactMap { chargeDate(forKey: $0, calendar: calendar) }
            .filter { $0 >= first }
            .sorted()
    }

    // MARK: 舊資料轉換

    /// 改成手動打勾的那一天：這天以前到期的，舊版已經自動扣了
    static func handTickingBegan(_ calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 29)) ?? .distantPast
    }

    /// 把舊版自動扣掉的每一期補成打勾紀錄，罐子餘額才不會變。已轉換過的原樣返回。
    /// `since` = 開始用罐子的日子，更早的本來就不從罐子扣。
    func recordingAutomaticCharges(since: Date, calendar: Calendar = .current) -> JarFixed {
        guard tickedSince == nil else { return self }
        let began = Self.handTickingBegan(calendar)
        let startDay = calendar.startOfDay(for: start)
        let beganMonth = Self.periodKey(began, calendar: calendar)
        let automatic = cycleDates(from: max(since, start), through: began, calendar: calendar)
            .filter { $0 >= startDay && $0 < began }
            .map { Self.periodKey($0, calendar: calendar) }
            .filter { !notPaid.contains($0) }
        // 使用者自己先勾的（轉換那個月起）照留
        let byHand = ticked.filter { $0 >= beganMonth && !automatic.contains($0) }
        var converted = self
        converted.ticked = automatic + byHand
        converted.tickedSince = began
        return converted
    }

    // MARK: 日期計算

    /// 輪到的扣款日，從 `from` 那個月到 `through` 當天，不超過到期日。
    /// 開始那個月也算，即使扣款日比開始日早（例如 12/28 才新增每年 12/20 的保險）。
    private func cycleDates(from: Date, through: Date, calendar: Calendar) -> [Date] {
        let step = max(everyMonths, 1)
        let last = min(calendar.startOfDay(for: through), end.map { calendar.startOfDay(for: $0) } ?? .distantFuture)
        let firstMonth = calendar.startOfMonth(for: from)
        var month = calendar.startOfMonth(for: start)
        // 直接跳到 from 附近，不用從很久以前一個月一個月數
        if month < firstMonth, let gap = calendar.dateComponents([.month], from: month, to: firstMonth).month,
           let jumped = calendar.date(byAdding: .month, value: (gap + step - 1) / step * step, to: month) {
            month = jumped
        }
        var result: [Date] = []
        while month <= last {
            if let date = Self.clampedDay(day, in: month, calendar: calendar), date <= last { result.append(date) }
            guard let next = calendar.date(byAdding: .month, value: step, to: month) else { break }
            month = next
        }
        return result
    }

    private func dateThisMonth(_ now: Date, calendar: Calendar) -> Date? {
        let monthStart = calendar.startOfMonth(for: now)
        guard let monthEnd = calendar.date(byAdding: DateComponents(month: 1, day: -1), to: monthStart) else { return nil }
        return cycleDates(from: monthStart, through: monthEnd, calendar: calendar).first
    }

    /// 扣款日到了還沒打勾的，舊的在前
    private func lateDates(_ now: Date, calendar: Calendar) -> [Date] {
        let since = tickedSince ?? Self.handTickingBegan(calendar)
        let reopened = notPaid.compactMap { chargeDate(forKey: $0, calendar: calendar) }
        let from = reopened.reduce(since) { min($0, $1) }
        let startDay = calendar.startOfDay(for: start)
        let sinceDay = calendar.startOfDay(for: since)
        return cycleDates(from: from, through: now, calendar: calendar).filter { date in
            date >= startDay && !isTicked(date, calendar: calendar)
                && (date >= sinceDay || notPaid.contains(Self.periodKey(date, calendar: calendar)))
        }
    }

    /// 今天以後的扣款日（兩輪份）
    private func upcomingDates(after now: Date, calendar: Calendar) -> [Date] {
        let today = calendar.startOfDay(for: now)
        let startDay = calendar.startOfDay(for: start)
        let base = max(today, startDay)
        let horizon = calendar.date(byAdding: .month, value: max(everyMonths, 1) * 2 + 1, to: base) ?? base
        return cycleDates(from: base, through: horizon, calendar: calendar).filter { $0 > today && $0 >= startDay }
    }

    private func isTicked(_ date: Date, calendar: Calendar) -> Bool {
        ticked.contains(Self.periodKey(date, calendar: calendar))
    }

    /// `yyyy-MM` → 那個月的扣款日
    private func chargeDate(forKey key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, (1...12).contains(parts[1]),
              let month = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)) else { return nil }
        return Self.clampedDay(day, in: month, calendar: calendar)
    }

    public static func periodKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    /// 換算成每月金額（每年一次的 → ÷12）
    public var monthlyAmount: Double { amount / Double(everyMonths) }

    public func isActive(on date: Date, calendar: Calendar = .current) -> Bool {
        guard let end else { return true }
        return calendar.startOfDay(for: date) <= calendar.startOfDay(for: end)
    }

    static func clampedDay(_ day: Int, in month: Date, calendar: Calendar) -> Date? {
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 28
        return calendar.date(byAdding: .day, value: min(day, count) - 1, to: month)
    }
}

/// 願望：玩樂罐的錢照順序先存第一個。`boughtAt` 有值 = 已經買了，那筆錢從玩樂罐扣掉。
public nonisolated struct JarGoal: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var amount: Double
    public var boughtAt: Date?

    public init(id: UUID = UUID(), name: String, amount: Double, boughtAt: Date? = nil) {
        self.id = id; self.name = name; self.amount = amount; self.boughtAt = boughtAt
    }

    private enum CodingKeys: String, CodingKey { case id, name, amount, boughtAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        amount = try c.decode(Double.self, forKey: .amount)
        boughtAt = try c.decodeIfPresent(Date.self, forKey: .boughtAt)
    }
}

/// 罐子之間挪錢（例：必要罐不夠付，從玩樂罐借）
public nonisolated struct JarMove: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var from: JarKind
    public var to: JarKind
    public var amount: Double
    public var note: String

    public init(id: UUID = UUID(), date: Date, from: JarKind, to: JarKind, amount: Double, note: String = "") {
        self.id = id; self.date = date; self.from = from; self.to = to; self.amount = amount; self.note = note
    }

    private enum CodingKeys: String, CodingKey { case id, date, from, to, amount, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try c.decode(Date.self, forKey: .date)
        guard let f = JarKind(name: try c.decode(String.self, forKey: .from)),
              let t = JarKind(name: try c.decode(String.self, forKey: .to)) else {
            throw DecodingError.dataCorruptedError(forKey: .from, in: c, debugDescription: "unknown jar")
        }
        from = f; to = t
        amount = try c.decode(Double.self, forKey: .amount)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

/// 一筆實際的投資（買了什麼）。只是紀錄：不改投資罐的水位，用來算「本月已投」與「待投入」。
public nonisolated struct JarInvestment: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    /// 標的（例：0050、VOO、定存）
    public var name: String
    public var amount: Double
    public var note: String

    public init(id: UUID = UUID(), date: Date, name: String, amount: Double, note: String = "") {
        self.id = id; self.date = date; self.name = name; self.amount = amount; self.note = note
    }

    private enum CodingKeys: String, CodingKey { case id, date, name, amount, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try c.decode(Date.self, forKey: .date)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        amount = try c.decode(Double.self, forKey: .amount)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(date, forKey: .date)
        try c.encode(name, forKey: .name)
        try c.encode(amount, forKey: .amount)
        if !note.isEmpty { try c.encode(note, forKey: .note) }
    }
}

/// `.hub/jars.json` 的全部內容
public nonisolated struct JarBook: Codable, Hashable, Sendable {
    /// 開始用罐子的日子：這天以前的日記 @spend 不算（舊帳不會把罐子扣成負的）
    public var startedAt: Date
    public var ratios: JarRatios
    /// 開始時各罐已經有的錢
    public var opening: [JarKind: Double]
    public var incomes: [JarIncome]
    public var fixed: [JarFixed]
    public var goals: [JarGoal]
    public var moves: [JarMove]
    /// 實際投了什麼（只是紀錄，不改水位）
    public var investments: [JarInvestment]
    /// 每月要投多少；nil = 跟著「這個月收入分到投資罐的錢」
    public var investMonthlyTarget: Double?
    /// 日記 @spend 類別 → 從哪個罐子扣；沒列的類別從必要罐扣
    public var categoryJars: [String: JarKind]
    /// 各罐的階段目標（由小到大，例如儲蓄 3 萬 → 5 萬 → 10 萬）；水位畫到「下一階」。
    /// 沒寫就用內建的（見 `target(for:)`）。JSON 可寫單一數字或陣列。
    public var targets: [JarKind: [Double]]

    public init(startedAt: Date, ratios: JarRatios = .default, opening: [JarKind: Double] = [:],
                incomes: [JarIncome] = [], fixed: [JarFixed] = [], goals: [JarGoal] = [],
                moves: [JarMove] = [], investments: [JarInvestment] = [], investMonthlyTarget: Double? = nil,
                categoryJars: [String: JarKind] = JarBook.defaultCategoryJars,
                targets: [JarKind: [Double]] = [:]) {
        self.startedAt = startedAt; self.ratios = ratios; self.opening = opening
        self.incomes = incomes; self.fixed = fixed; self.goals = goals; self.moves = moves
        self.categoryJars = categoryJars; self.targets = targets
        self.investments = investments; self.investMonthlyTarget = investMonthlyTarget
    }

    public static let defaultCategoryJars: [String: JarKind] = ["娛樂": .fun]

    // MARK: 計算

    /// 舊版（扣款日一到自動扣）的固定支出補成打勾紀錄；讀檔後呼叫，餘額不變
    public func recordingAutomaticCharges(calendar: Calendar = .current) -> JarBook {
        var book = self
        book.fixed = fixed.map { $0.recordingAutomaticCharges(since: startedAt, calendar: calendar) }
        return book
    }

    /// 某天（含）為止各罐的錢。`spends` 是日記的 @spend 條目。固定支出算打過勾的每一期。
    public func balances(asOf date: Date, spends: [LedgerEntry] = [], calendar: Calendar = .current) -> [JarKind: Double] {
        var b: [JarKind: Double] = [:]
        for k in JarKind.allCases { b[k] = opening[k] ?? 0 }
        let day = calendar.startOfDay(for: date)
        for income in incomes where calendar.startOfDay(for: income.date) <= day {
            for (k, v) in income.split { b[k, default: 0] += v }
        }
        for f in fixed {
            b[f.jar, default: 0] -= f.amount * Double(f.paidCharges(from: startedAt, calendar: calendar).count)
        }
        let start = calendar.startOfDay(for: startedAt)
        for s in spends where s.day >= start && s.day <= day {
            b[jar(forCategory: s.category), default: 0] -= s.amount
        }
        for g in goals {
            if let bought = g.boughtAt, calendar.startOfDay(for: bought) <= day { b[.fun, default: 0] -= g.amount }
        }
        for m in moves where calendar.startOfDay(for: m.date) <= day {
            b[m.from, default: 0] -= m.amount
            b[m.to, default: 0] += m.amount
        }
        return b
    }

    public func jar(forCategory category: String) -> JarKind {
        let key = category.trimmingCharacters(in: .whitespaces).lowercased()
        return categoryJars.first { $0.key.trimmingCharacters(in: .whitespaces).lowercased() == key }?.value ?? .need
    }

    /// 每月固定支出合計（只算還沒到期的；每年一次的攤成每月）
    public func monthlyFixed(jar: JarKind = .need, on date: Date, calendar: Calendar = .current) -> Double {
        fixed.filter { $0.jar == jar && $0.isActive(on: date, calendar: calendar) }.map(\.monthlyAmount).reduce(0, +)
    }

    /// 必要罐還撐得了幾個月的固定支出（沒有固定支出 = nil）
    public func monthsCovered(balance: Double, on date: Date, calendar: Calendar = .current) -> Double? {
        let m = monthlyFixed(on: date, calendar: calendar)
        guard m > 0 else { return nil }
        return max(balance, 0) / m
    }

    /// 願望進度：玩樂罐的錢依序先填第一個沒買的願望
    public struct GoalProgress: Hashable, Sendable {
        public let goal: JarGoal
        public let saved: Double
        public var fraction: Double { goal.amount > 0 ? min(saved / goal.amount, 1) : 1 }
        public var remaining: Double { max(goal.amount - saved, 0) }
    }

    public func goalProgress(funBalance: Double) -> [GoalProgress] {
        var left = max(funBalance, 0)
        return goals.filter { $0.boughtAt == nil }.map { g in
            let got = min(left, g.amount)
            left -= got
            return GoalProgress(goal: g, saved: got)
        }
    }

    /// 那個罐子的階段目標（去掉 ≤ 0、重複，由小到大）
    public func stages(for k: JarKind) -> [Double] {
        Array(Set((targets[k] ?? []).filter { $0 > 0 })).sorted()
    }

    /// 階段目標進度：過了幾階、下一階是多少、離下一階還差多少
    public struct StageProgress: Hashable, Sendable {
        public let stages: [Double]
        public let balance: Double
        /// 已經達到幾階
        public var reached: Int { stages.filter { balance >= $0 }.count }
        /// 下一階（全部達成 = nil）
        public var next: Double? { stages.first { balance < $0 } }
        public var allReached: Bool { next == nil }
        public var remaining: Double { next.map { max($0 - balance, 0) } ?? 0 }
    }

    public func stageProgress(for k: JarKind, balance: Double) -> StageProgress? {
        let s = stages(for: k)
        return s.isEmpty ? nil : StageProgress(stages: s, balance: balance)
    }

    /// 水位的「滿」：有階段目標就是下一階（全達成＝最後一階）；否則必要 = 3 個月固定支出、
    /// 儲蓄 = 6 個月、玩樂 = 第一個願望、投資 = 下一個里程碑
    public func target(for k: JarKind, balance: Double, on date: Date, calendar: Calendar = .current) -> Double {
        if let p = stageProgress(for: k, balance: balance) { return p.next ?? p.stages.last ?? 0 }
        let monthly = monthlyFixed(on: date, calendar: calendar)
        switch k {
        case .need: return max(monthly * 3, 10_000)
        case .save: return max(monthly * 6, 30_000)
        case .fun: return goals.first { $0.boughtAt == nil }?.amount ?? max(balance, 10_000)
        case .invest: return Self.nextMilestone(after: balance)
        }
    }

    static let milestones: [Double] = [10_000, 30_000, 50_000, 100_000, 200_000, 300_000, 500_000, 1_000_000]

    public static func nextMilestone(after value: Double) -> Double {
        if let m = milestones.first(where: { $0 > value }) { return m }
        return (value / 1_000_000).rounded(.up) * 1_000_000 + 1_000_000
    }

    // MARK: 投資紀錄

    private func sameMonth(_ a: Date, _ b: Date, _ calendar: Calendar) -> Bool {
        calendar.isDate(a, equalTo: b, toGranularity: .month)
    }

    /// 那個月實際投了多少（`journal` = 日記裡的 @buy）
    public func invested(inMonthOf date: Date, journal: [JarPurchase] = [], calendar: Calendar = .current) -> Double {
        purchases(journal: journal).filter { sameMonth($0.date, date, calendar) }.map(\.amount).reduce(0, +)
    }

    /// 那個月收入分到投資罐的錢
    public func investAllocated(inMonthOf date: Date, calendar: Calendar = .current) -> Double {
        incomes.filter { sameMonth($0.date, date, calendar) }.map { $0.split[.invest] ?? 0 }.reduce(0, +)
    }

    /// 那個月的投資目標：有設固定金額用它，否則＝那個月分到投資罐的錢；兩者都沒有 = nil
    public func investTarget(forMonthOf date: Date, calendar: Calendar = .current) -> Double? {
        if let t = investMonthlyTarget, t > 0 { return t }
        let a = investAllocated(inMonthOf: date, calendar: calendar)
        return a > 0 ? a : nil
    }

    /// 某天（含）為止記過的投資總額
    public func investedTotal(asOf date: Date, journal: [JarPurchase] = [], calendar: Calendar = .current) -> Double {
        let day = calendar.startOfDay(for: date)
        return purchases(journal: journal).filter { $0.date <= day }.map(\.amount).reduce(0, +)
    }

    /// 全部的購買紀錄：`jars.json` 的 `investments` ＋ 日記的 @buy，新的在上（同一天：日記照行號、舊記法殿後）
    public func purchases(journal: [JarPurchase], calendar: Calendar = .current) -> [JarPurchase] {
        let book = investments.map {
            JarPurchase(date: calendar.startOfDay(for: $0.date), name: $0.name, amount: $0.amount,
                        note: $0.note, source: .book($0.id))
        }
        func line(_ p: JarPurchase) -> Int {
            if case .journal(_, let l) = p.source { return l }
            return Int.max
        }
        return (journal + book).sorted { a, b in
            if a.date != b.date { return a.date > b.date }
            if a.journalDay != b.journalDay { return (a.journalDay ?? .distantPast) > (b.journalDay ?? .distantPast) }
            return line(a) < line(b)
        }
    }

    /// 這筆購買算不算進投資罐的兩層（跟 @spend 一樣：`startedAt` 以前的不算，那時的錢已經在期初裡）
    public func counts(_ p: JarPurchase, asOf date: Date, calendar: Calendar = .current) -> Bool {
        p.date >= calendar.startOfDay(for: startedAt) && p.date <= calendar.startOfDay(for: date)
    }

    /// 投資罐水位分兩層：下層＝已買的商品，上層＝撥進來還沒買成東西的錢。總水位（`funded`）不變。
    public struct InvestLayers: Hashable, Sendable {
        /// 罐子裡的錢（balances 算出來的投資罐水位）
        public let funded: Double
        /// 已買總額
        public let bought: Double
        /// 下層：已買（最多到總水位）
        public var boughtShown: Double { max(min(bought, funded), 0) }
        /// 上層：還沒買的錢
        public var unbought: Double { max(funded - bought, 0) }
        /// 買超過撥入的部分（> 0 時上層消失、畫面用警示色）
        public var over: Double { max(bought - max(funded, 0), 0) }
        public var isOver: Bool { over > 0 }
        /// 下層佔總水位的比例（0…1）
        public var boughtFraction: Double { funded > 0 ? boughtShown / funded : (bought > 0 ? 1 : 0) }
    }

    public func investLayers(funded: Double, journal: [JarPurchase], asOf date: Date,
                             calendar: Calendar = .current) -> InvestLayers {
        let bought = purchases(journal: journal, calendar: calendar)
            .filter { counts($0, asOf: date, calendar: calendar) }
            .map(\.amount).reduce(0, +)
        return InvestLayers(funded: funded, bought: bought)
    }

    /// 各標的累計（名稱去頭尾空白、不分大小寫合併；金額大到小）
    public struct Holding: Hashable, Sendable {
        public let name: String
        public let total: Double
        public let count: Int
    }

    public func holdings(journal: [JarPurchase] = []) -> [Holding] {
        var order: [String] = []
        var names: [String: String] = [:]
        var totals: [String: (Double, Int)] = [:]
        for i in purchases(journal: journal) where !i.name.trimmingCharacters(in: .whitespaces).isEmpty {
            let display = i.name.trimmingCharacters(in: .whitespaces)
            let key = display.lowercased()
            if names[key] == nil { names[key] = display; order.append(key) }
            let t = totals[key] ?? (0, 0)
            totals[key] = (t.0 + i.amount, t.1 + 1)
        }
        return order.map { Holding(name: names[$0] ?? $0, total: totals[$0]?.0 ?? 0, count: totals[$0]?.1 ?? 0) }
            .sorted { $0.total > $1.total }
    }

    // MARK: JSON（鍵用 need/invest/save/fun；Claude 手改容忍缺欄位與中文罐名）

    private enum CodingKeys: String, CodingKey {
        case startedAt, ratios, opening, incomes, fixed, goals, moves, investments, investMonthlyTarget, categoryJars, targets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? .distantPast
        ratios = try c.decodeIfPresent(JarRatios.self, forKey: .ratios) ?? .default
        opening = Self.decodeJarMap(try c.decodeIfPresent([String: Double].self, forKey: .opening) ?? [:])
        incomes = (try? c.decodeIfPresent([Lossy<JarIncome>].self, forKey: .incomes))??.compactMap(\.value) ?? []
        fixed = (try? c.decodeIfPresent([Lossy<JarFixed>].self, forKey: .fixed))??.compactMap(\.value) ?? []
        goals = (try? c.decodeIfPresent([Lossy<JarGoal>].self, forKey: .goals))??.compactMap(\.value) ?? []
        moves = (try? c.decodeIfPresent([Lossy<JarMove>].self, forKey: .moves))??.compactMap(\.value) ?? []
        investments = (try? c.decodeIfPresent([Lossy<JarInvestment>].self, forKey: .investments))??.compactMap(\.value) ?? []
        investMonthlyTarget = try c.decodeIfPresent(Double.self, forKey: .investMonthlyTarget)
        if let raw = try c.decodeIfPresent([String: String].self, forKey: .categoryJars) {
            categoryJars = raw.compactMapValues(JarKind.init(name:))
        } else {
            categoryJars = Self.defaultCategoryJars
        }
        var stages: [JarKind: [Double]] = [:]
        for (key, value) in (try? c.decodeIfPresent([String: OneOrMany].self, forKey: .targets)) ?? [:] {
            if let k = JarKind(name: key) { stages[k, default: []] += value.values }
        }
        targets = stages.filter { !$0.value.isEmpty }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(ratios, forKey: .ratios)
        try c.encode(Self.encodeJarMap(opening), forKey: .opening)
        try c.encode(incomes, forKey: .incomes)
        try c.encode(fixed, forKey: .fixed)
        try c.encode(goals, forKey: .goals)
        try c.encode(moves, forKey: .moves)
        if !investments.isEmpty { try c.encode(investments, forKey: .investments) }
        try c.encodeIfPresent(investMonthlyTarget, forKey: .investMonthlyTarget)
        try c.encode(categoryJars.mapValues(\.rawValue), forKey: .categoryJars)
        let stages = targets.filter { !$0.value.isEmpty }
        if !stages.isEmpty {
            try c.encode(Dictionary(uniqueKeysWithValues: stages.map { ($0.key.rawValue, $0.value) }), forKey: .targets)
        }
    }

    static func decodeJarMap(_ raw: [String: Double]) -> [JarKind: Double] {
        var r: [JarKind: Double] = [:]
        for (k, v) in raw { if let j = JarKind(name: k) { r[j, default: 0] += v } }
        return r
    }

    static func encodeJarMap(_ map: [JarKind: Double]) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: map.map { ($0.key.rawValue, $0.value) })
    }
}

/// `targets` 的值：Claude 手寫單一數字也收（= 只有一階）
private nonisolated struct OneOrMany: Decodable {
    let values: [Double]
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let one = try? c.decode(Double.self) { values = [one] }
        else { values = (try? c.decode([Double].self)) ?? [] }
    }
}

/// 陣列裡壞掉的一筆跳過，不讓整個檔讀不起來（Claude 手改時打錯一筆的情況）
private nonisolated struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
