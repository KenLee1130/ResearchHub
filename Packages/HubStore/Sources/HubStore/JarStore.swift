import Foundation
import HubCore
import Observation
import Combine

/// 四個罐子（`.hub/jars.json`，docs/ARCHITECTURE.md 5.7）。
/// 跟 GeneralTodoStore 同一套規矩：檔案還沒從 iCloud 下載完不寫（免得蓋掉另一台的）；
/// 每次修改前先重讀，以 id 合併；另一台或 Claude 改了檔就重讀。
@MainActor
@Observable
public final class JarStore {
    private let librarySync: LibrarySync

    public init(librarySync: LibrarySync) { self.librarySync = librarySync }

    /// nil = 還沒開始用罐子（檔案不存在）
    public private(set) var book: JarBook?
    /// 檔案已確實讀到（或確定不存在）
    public private(set) var ready = false

    private var fileURL: URL?
    private var observer: AnyCancellable?

    public func configure(rootURL: URL?) {
        guard let rootURL else {
            fileURL = nil
            book = nil
            ready = false
            observer = nil
            return
        }
        let url = rootURL.appendingPathComponent(".hub/jars.json")
        guard url.path != fileURL?.path else { return }
        fileURL = url
        reload()
        observer = librarySync.changes
            .receive(on: RunLoop.main)
            .sink { [weak self] change in
                guard let self, change.affects(self.fileURL) else { return }
                self.reload()
            }
    }

    public func reload() {
        guard let fileURL else { return }
        switch LibraryFileRead.read(fileURL) {
        case .data(let data):
            if let loaded = Self.decode(data) {
                if loaded != book { book = loaded }
                ready = true
            }
            // 讀到一半或壞檔：保留目前內容、不標 ready（不會寫回去蓋掉）
        case .missing:
            book = nil
            ready = true
        case .notDownloaded:
            ready = false
        }
    }

    // MARK: - 修改（全部先重讀再改，改完存檔）

    /// 開始用罐子：寫一份新的 jars.json
    public func start(opening: [JarKind: Double] = [:], ratios: JarRatios = .default, now: Date = .now) {
        reload()
        guard ready, book == nil else { return }
        book = JarBook(startedAt: Calendar.current.startOfDay(for: now), ratios: ratios, opening: opening)
        save()
    }

    /// 記一筆收入。`only` 有值 = 不分配，整筆放進那個罐子。回傳實際分配結果。
    @discardableResult
    public func addIncome(_ amount: Double, note: String = "", date: Date = .now, only: JarKind? = nil) -> [JarKind: Double]? {
        guard amount > 0 else { return nil }
        var split: [JarKind: Double] = [:]
        mutate { book in
            split = only.map { [$0: amount] } ?? book.ratios.split(amount)
            book.incomes.append(JarIncome(date: date, amount: amount,
                                          note: note.trimmingCharacters(in: .whitespaces), split: split))
        }
        return split
    }

    public func deleteIncome(_ id: UUID) { mutate { $0.incomes.removeAll { $0.id == id } } }

    public func upsertFixed(_ item: JarFixed) {
        mutate { book in
            if let i = book.fixed.firstIndex(where: { $0.id == item.id }) { book.fixed[i] = item }
            else {
                var new = item
                new.tickedSince = new.tickedSince ?? .now   // 新增以前的期數不追著要打勾
                book.fixed.append(new)
            }
        }
    }

    /// 切換圓圈那一期（`JarFixed.currentPeriod`）的打勾：打勾從罐子扣，取消就加回去
    public func togglePaid(_ id: UUID, now: Date = .now) {
        mutate { book in
            guard let i = book.fixed.firstIndex(where: { $0.id == id }),
                  let period = book.fixed[i].currentPeriod(now) else { return }
            book.fixed[i].setPaid(!period.isPaid, period: period.date, now: now)
        }
    }

    /// 取消某一期的打勾（圓圈已經換到下一期、但發現勾錯時）
    public func untick(_ id: UUID, period: Date, now: Date = .now) {
        mutate { book in
            guard let i = book.fixed.firstIndex(where: { $0.id == id }) else { return }
            book.fixed[i].setPaid(false, period: period, now: now)
        }
    }

    public func deleteFixed(_ id: UUID) { mutate { $0.fixed.removeAll { $0.id == id } } }

    public func upsertGoal(_ goal: JarGoal) {
        mutate { book in
            if let i = book.goals.firstIndex(where: { $0.id == goal.id }) { book.goals[i] = goal }
            else { book.goals.append(goal) }
        }
    }

    public func deleteGoal(_ id: UUID) { mutate { $0.goals.removeAll { $0.id == id } } }

    /// 願望往前／往後移一格（只在還沒買的之間移）
    public func moveGoal(_ id: UUID, by delta: Int) {
        mutate { book in
            guard let i = book.goals.firstIndex(where: { $0.id == id }) else { return }
            let j = i + delta
            guard book.goals.indices.contains(j) else { return }
            book.goals.swapAt(i, j)
        }
    }

    public func markGoalBought(_ id: UUID, at date: Date? = .now) {
        mutate { book in
            guard let i = book.goals.firstIndex(where: { $0.id == id }) else { return }
            book.goals[i].boughtAt = date
        }
    }

    public func addMove(from: JarKind, to: JarKind, amount: Double, note: String = "", date: Date = .now) {
        guard amount > 0, from != to else { return }
        mutate { $0.moves.append(JarMove(date: date, from: from, to: to, amount: amount, note: note)) }
    }

    public func addInvestment(name: String, amount: Double, note: String = "", date: Date = .now) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard amount > 0, !n.isEmpty else { return }
        mutate { $0.investments.append(JarInvestment(date: date, name: n, amount: amount,
                                                     note: note.trimmingCharacters(in: .whitespaces))) }
    }

    public func deleteInvestment(_ id: UUID) { mutate { $0.investments.removeAll { $0.id == id } } }

    /// nil = 跟著這個月分到投資罐的錢
    public func setInvestMonthlyTarget(_ target: Double?) {
        mutate { $0.investMonthlyTarget = (target ?? 0) > 0 ? target : nil }
    }

    public func setRatios(_ ratios: JarRatios) { mutate { $0.ratios = ratios } }

    public func setOpening(_ opening: [JarKind: Double]) { mutate { $0.opening = opening } }

    /// 直接輸入「罐子裡現在有多少」：差額記在起始金額上（`current` 是畫面上算出來的餘額，含日記支出）
    public func setBalance(_ kind: JarKind, to value: Double, current: Double) {
        let delta = value - current
        guard abs(delta) >= 0.005 else { return }
        mutate { book in
            let v = (book.opening[kind] ?? 0) + delta
            book.opening[kind] = abs(v) < 0.005 ? nil : v
        }
    }

    /// 階段目標（空陣列 = 清掉，回到內建目標）
    public func setStages(_ kind: JarKind, _ stages: [Double]) {
        let clean = Array(Set(stages.filter { $0 > 0 })).sorted()
        mutate { book in
            if clean.isEmpty { book.targets[kind] = nil } else { book.targets[kind] = clean }
        }
    }

    private func mutate(_ change: (inout JarBook) -> Void) {
        reload()
        guard ready, var current = book else {
            librarySync.syncNow()
            return
        }
        change(&current)
        book = current
        save()
    }

    private func save() {
        guard let fileURL, ready, let book else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let data = Self.encode(book) { try? data.write(to: fileURL, options: .atomic) }
    }

    // MARK: - JSON

    public nonisolated static func decode(_ data: Data) -> JarBook? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in
            let c = try d.singleValueContainer()
            let s = try c.decode(String.self)
            if let date = ISO8601DateFormatter().date(from: s) { return date }
            // Claude 手寫的純日期 "2026-12-02"
            let f = DateFormatter()
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = .current
            f.dateFormat = "yyyy-MM-dd"
            if let date = f.date(from: s) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "bad date \(s)")
        }
        return (try? decoder.decode(JarBook.self, from: data))?.recordingAutomaticCharges()
    }

    public nonisolated static func encode(_ book: JarBook) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(book)
    }
}
