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

/// 固定支出（訂閱、學貸…）：寫一次，每 `everyMonths` 個月的 `day` 號從罐子扣；`end` 之後停。
public nonisolated struct JarFixed: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var amount: Double
    /// 每月幾號扣（1–31；小月扣在月底）
    public var day: Int
    /// 每幾個月一次（1 = 每月、12 = 每年）
    public var everyMonths: Int
    /// 從哪天開始算（第一次扣款是這天以後第一個 `day` 號）
    public var start: Date
    /// 到期日（含當天，之後不再扣）；nil = 沒有到期
    public var end: Date?
    public var jar: JarKind
    /// 扣款日還沒到就先繳了的月份（`yyyy-MM`）：那一期提前算已扣
    public var paidEarly: [String]
    /// 扣款日過了、但其實還沒繳的月份（`yyyy-MM`）：那一期先不扣，等打勾
    public var notPaid: [String]

    public init(id: UUID = UUID(), name: String, amount: Double, day: Int, everyMonths: Int = 1,
                start: Date, end: Date? = nil, jar: JarKind = .need, paidEarly: [String] = [], notPaid: [String] = []) {
        self.id = id; self.name = name; self.amount = amount; self.day = day
        self.everyMonths = everyMonths; self.start = start; self.end = end; self.jar = jar
        self.paidEarly = paidEarly
        self.notPaid = notPaid
    }

    private enum CodingKeys: String, CodingKey { case id, name, amount, day, everyMonths, start, end, jar, paidEarly, notPaid }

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
        if !paidEarly.isEmpty { try c.encode(paidEarly, forKey: .paidEarly) }
        if !notPaid.isEmpty { try c.encode(notPaid, forKey: .notPaid) }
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
        paidEarly = try c.decodeIfPresent([String].self, forKey: .paidEarly) ?? []
        notPaid = try c.decodeIfPresent([String].self, forKey: .notPaid) ?? []
    }

    /// 某段時間內已經扣的款（含頭尾）。扣款日還沒到、但那個月標了「先繳了」的也算。
    public func charges(from: Date, through: Date, calendar: Calendar = .current) -> [Date] {
        let first = calendar.startOfDay(for: max(from, start))
        let throughDay = calendar.startOfDay(for: through)
        let endDay = end.map { calendar.startOfDay(for: $0) }
        let last = min(throughDay, endDay ?? throughDay)
        guard first <= last else { return [] }
        var result: [Date] = []
        // 從 start 那個月開始，每 everyMonths 個月一次
        var month = calendar.startOfMonth(for: start)
        while month <= last {
            if let date = Self.clampedDay(day, in: month, calendar: calendar), date >= first,
               endDay.map({ date <= $0 }) ?? true,
               !notPaid.contains(Self.periodKey(date, calendar: calendar)),
               date <= throughDay || paidEarly.contains(Self.periodKey(date, calendar: calendar)) {
                result.append(date)
            }
            guard let next = calendar.date(byAdding: .month, value: everyMonths, to: month) else { break }
            month = next
        }
        return result
    }

    /// 下一次還沒扣的款：今天以後、而且那個月沒有標「先繳了」；已到期就 nil
    public func nextCharge(after now: Date, calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        let horizon = calendar.date(byAdding: .month, value: everyMonths * 2 + 1, to: now) ?? now
        var unpaid = self
        unpaid.paidEarly = []
        unpaid.notPaid = []
        return unpaid.charges(from: now, through: horizon, calendar: calendar).first {
            $0 > today && !paidEarly.contains(Self.periodKey($0, calendar: calendar))
        }
    }

    /// 這個月的扣款日（這個月不用繳就 nil，例如每年一次的其他月份、還沒開始或已到期）
    public func chargeThisMonth(_ now: Date, calendar: Calendar = .current) -> Date? {
        let monthStart = calendar.startOfMonth(for: now)
        guard let monthEnd = calendar.date(byAdding: DateComponents(month: 1, day: -1), to: monthStart) else { return nil }
        var all = self
        all.paidEarly = []
        all.notPaid = []
        return all.charges(from: monthStart, through: monthEnd, calendar: calendar).first
    }

    /// 這個月那一期繳了沒：扣款日已過（沒被取消）或標了先繳；這個月不用繳 = nil
    public func isPaidThisMonth(_ now: Date, calendar: Calendar = .current) -> Bool? {
        guard let date = chargeThisMonth(now, calendar: calendar) else { return nil }
        let key = Self.periodKey(date, calendar: calendar)
        if notPaid.contains(key) { return false }
        return date <= calendar.startOfDay(for: now) || paidEarly.contains(key)
    }

    /// 扣款日已過、但標了還沒繳
    public func isOverdueThisMonth(_ now: Date, calendar: Calendar = .current) -> Bool {
        guard let date = chargeThisMonth(now, calendar: calendar) else { return false }
        return date <= calendar.startOfDay(for: now) && notPaid.contains(Self.periodKey(date, calendar: calendar))
    }

    /// 打勾／取消這個月那一期：扣款日前打勾 = 先繳；扣款日後取消 = 還沒繳（先不扣）
    public mutating func setPaidThisMonth(_ paid: Bool, now: Date, calendar: Calendar = .current) {
        guard let date = chargeThisMonth(now, calendar: calendar) else { return }
        let key = Self.periodKey(date, calendar: calendar)
        paidEarly.removeAll { $0 == key }
        notPaid.removeAll { $0 == key }
        let due = date <= calendar.startOfDay(for: now)
        if paid && !due { paidEarly.append(key) }
        if !paid && due { notPaid.append(key) }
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

    /// 某天（含）為止各罐的錢。`spends` 是日記的 @spend 條目。
    public func balances(asOf date: Date, spends: [LedgerEntry] = [], calendar: Calendar = .current) -> [JarKind: Double] {
        var b: [JarKind: Double] = [:]
        for k in JarKind.allCases { b[k] = opening[k] ?? 0 }
        let day = calendar.startOfDay(for: date)
        for income in incomes where calendar.startOfDay(for: income.date) <= day {
            for (k, v) in income.split { b[k, default: 0] += v }
        }
        for f in fixed {
            b[f.jar, default: 0] -= f.amount * Double(f.charges(from: startedAt, through: date, calendar: calendar).count)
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
