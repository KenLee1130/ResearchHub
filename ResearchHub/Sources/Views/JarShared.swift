import SwiftUI
import HubStore
import HubCore

// 罐子頁 Mac（JarsView）與 iPhone（MobileJarsView）共用的格式與罐子下方說明（docs/ARCHITECTURE.md 5.7）。

enum JarFormat {
    static func money(_ v: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = v.rounded() == v ? 0 : 2
        let s = f.string(from: NSNumber(value: abs(v))) ?? String(abs(v))
        return (v < 0 ? "−" : "") + "NT$ " + s
    }

    /// 「50 / 20 / 15 / 15」
    static func ratioText(_ r: JarRatios) -> String {
        JarKind.allCases.map { "\(Int((r[$0] / max(r.total, 0.0001) * 100).rounded()))" }.joined(separator: " / ")
    }

    /// 那個罐子佔每筆收入的幾 %
    static func percent(_ kind: JarKind, _ r: JarRatios) -> Int {
        Int((r[kind] / max(r.total, 0.0001) * 100).rounded())
    }

    /// 金額輸入：去千分位、去 NT$；不是正數 = nil
    static func amount(_ text: String) -> Double? {
        let v = Double(text.replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "NT$", with: "")
            .trimmingCharacters(in: .whitespaces))
        return (v ?? 0) > 0 ? v : nil
    }

    static func dayText(_ date: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy/MM/dd"
        return f.string(from: date)
    }

    /// 日期：今年的只寫月日，別年的帶年份
    static func shortDay(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(.dateTime.month().day())
            : date.formatted(.dateTime.year().month().day())
    }

    /// 還沒打勾的排前面，打了勾的沉到下面（同一組維持原本順序）
    static func fixedSorted(_ items: [JarFixed], now: Date) -> [JarFixed] {
        let paid = items.map { $0.currentPeriod(now)?.isPaid == true }
        return zip(items, paid).filter { !$0.1 }.map(\.0) + zip(items, paid).filter { $0.1 }.map(\.0)
    }

    /// 固定支出那一列的小字：多久一次・從哪罐・圓圈那一期的狀態・到期或下次
    static func fixedSchedule(_ f: JarFixed, now: Date) -> String {
        var parts: [String] = []
        switch f.everyMonths {
        case 1: parts.append(L("每月 \(f.day) 號"))
        case 12:
            let month = Calendar.current.component(.month, from: f.start)
            parts.append(L("每年 \(month)/\(f.day)"))
        default: parts.append(L("每 \(f.everyMonths) 個月的 \(f.day) 號"))
        }
        if f.jar != .need { parts.append(L("從\(f.jar.title)罐")) }
        let period = f.currentPeriod(now)
        if let period {
            let day = shortDay(period.date, now: now)
            if period.isPaid {
                let thisMonth = Calendar.current.isDate(period.date, equalTo: now, toGranularity: .month)
                parts.append(thisMonth ? L("本月已繳") : L("已先繳 \(day)"))
            } else if period.date <= now {
                parts.append(L("\(day)那期還沒打勾"))
            } else {
                parts.append(L("下次 \(day)"))
            }
        }
        if let end = f.end {
            parts.append(f.isActive(on: now) ? L("到 \(dayText(end))") : L("已到期"))
        } else if period?.isPaid == true, let next = f.nextCharge(after: now) {
            parts.append(L("下次 \(shortDay(next, now: now))"))
        }
        return parts.joined(separator: "・")
    }
}

/// 固定支出一列的罐子色：左邊一條罐子色、整列淡淡的同色底（劃掉的更淡）
struct JarRowTint: ViewModifier {
    let kind: JarKind
    var faded = false
    func body(content: Content) -> some View {
        content
            .padding(.leading, 6)
            .background(alignment: .leading) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5).fill(kind.fill.opacity(faded ? 0.08 : 0.2))
                    UnevenRoundedRectangle(topLeadingRadius: 5, bottomLeadingRadius: 5)
                        .fill(kind.fill.opacity(faded ? 0.45 : 1))
                        .frame(width: 4)
                }
            }
    }
}

extension View {
    func jarRowTint(_ kind: JarKind, faded: Bool = false) -> some View { modifier(JarRowTint(kind: kind, faded: faded)) }
}

/// 罐子下方的幾行說明：必要＝撐幾個月、投資＝本月已投／待投入、儲蓄＝預備金、玩樂＝存給哪個願望；
/// 有階段目標的加上「第幾階、還差多少」與 StageBar。
struct JarDetailLines: View {
    let kind: JarKind
    let book: JarBook
    let balance: Double
    let now: Date
    /// 日記裡的 @buy（投資罐的兩層、本月已投）
    var purchases: [JarPurchase] = []
    /// 必要罐變負的時候「從玩樂罐補」
    var onRefillNeed: (Double) -> Void = { _ in }

    var body: some View {
        let target = book.target(for: kind, balance: balance, on: now)
        let stages = kind == .fun ? nil : book.stageProgress(for: kind, balance: balance)
        VStack(alignment: .leading, spacing: 3) {
            switch kind {
            case .need:
                let monthly = book.monthlyFixed(on: now)
                if balance < 0 {
                    Text("不夠付固定支出了").font(.caption.weight(.semibold)).foregroundStyle(.red)
                    Button("從玩樂罐補 \(JarFormat.money(-balance))") { onRefillNeed(-balance) }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        .help("願望進度會跟著倒退")
                } else {
                    if monthly > 0, let months = book.monthsCovered(balance: balance, on: now) {
                        if stages == nil { line("固定支出每月 \(JarFormat.money(monthly))") }
                        line("還撐得了 \(String(format: "%.1f", months)) 個月", strong: months < 1)
                    } else if stages == nil {
                        line("還沒有固定支出")
                    }
                    if let stages { stageLines(stages) }
                }
            case .invest:
                let done = book.invested(inMonthOf: now, journal: purchases)
                let layers = book.investLayers(funded: balance, journal: purchases, asOf: now)
                if let goal = book.investTarget(forMonthOf: now) {
                    line(done >= goal ? "本月目標達成！\(JarFormat.money(done))" : "本月已投 \(JarFormat.money(done)) / \(JarFormat.money(goal))")
                    MonthBar(fraction: done / goal, color: kind.fill)
                } else {
                    line("本月已投 \(JarFormat.money(done))")
                }
                if layers.isOver {
                    Text("已買超過撥入 \(JarFormat.money(layers.over))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else {
                    line("已買 \(JarFormat.money(layers.bought))・還沒買 \(JarFormat.money(layers.unbought))")
                }
                if let stages { stageLines(stages, compact: true) }
            case .save:
                if let stages {
                    stageLines(stages)
                } else {
                    line("緊急預備金目標 \(JarFormat.money(target))")
                    line("已達成 \(Int((max(balance, 0) / max(target, 1) * 100).rounded()))%")
                }
            case .fun:
                if let first = book.goalProgress(funBalance: balance).first {
                    line("存給：\(first.goal.name)")
                    line(first.remaining > 0 ? "還差 \(JarFormat.money(first.remaining))" : "已經存夠了！")
                } else {
                    line("還沒有願望")
                }
            }
        }
    }

    @ViewBuilder
    private func stageLines(_ p: JarBook.StageProgress, compact: Bool = false) -> some View {
        if let next = p.next {
            if compact {
                line("第 \(p.reached + 1)/\(p.stages.count) 階 \(JarFormat.money(next))，還差 \(JarFormat.money(p.remaining))")
            } else {
                line("第 \(p.reached + 1)/\(p.stages.count) 階目標 \(JarFormat.money(next))")
                line("還差 \(JarFormat.money(p.remaining))")
            }
        } else {
            line("\(p.stages.count) 階目標全部達成！")
        }
        StageBar(stages: p.stages, balance: p.balance, color: kind.fill)
    }

    private func line(_ text: LocalizedStringKey, strong: Bool = false) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(strong ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

/// 投資罐的購買明細（日記 @buy ＋ jars.json 舊的 investments），新的在上；點一筆跳到那天的日記。
/// Mac、iPhone 共用。`limit` 有值時先顯示幾筆，其餘收在「顯示全部 (n)」。
struct PurchaseList: View {
    let book: JarBook
    let purchases: [JarPurchase]
    var limit: Int?
    var now: Date = .now
    let onOpen: (Date) -> Void
    /// 只有 jars.json 舊記法的可以在這裡刪（日記的到日記改）
    var onDeleteBookEntry: (UUID) -> Void = { _ in }
    @State private var expanded = false

    var body: some View {
        let all = book.purchases(journal: purchases)
        let shown = (expanded || limit == nil) ? all : Array(all.prefix(limit!))
        VStack(alignment: .leading, spacing: 2) {
            ForEach(shown) { p in row(p) }
            if shown.count < all.count {
                Button("顯示全部 (\(all.count))") { expanded = true }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.tint)
                    .padding(.top, 2)
            }
        }
    }

    private func row(_ p: JarPurchase) -> some View {
        let counted = book.counts(p, asOf: now)
        return Button {
            onOpen(p.journalDay ?? p.date)
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: p.date.formatted(.dateTime.month().day()))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 40, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: p.name.isEmpty ? L("（沒寫商品）") : p.name)
                        .font(.callout)
                        .lineLimit(1)
                    let sub = [p.note == L("買 \(p.name)") ? "" : p.note,
                               counted ? "" : L("開始記帳前，不計入罐子")]
                        .filter { !$0.isEmpty }.joined(separator: "・")
                    if !sub.isEmpty {
                        Text(verbatim: sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                Text(verbatim: JarFormat.money(p.amount))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(counted ? .primary : .secondary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("打開那天的日記", systemImage: "book") { onOpen(p.journalDay ?? p.date) }
            if case .book(let id) = p.source {
                Button("刪除這筆投資", systemImage: "trash", role: .destructive) { onDeleteBookEntry(id) }
            }
        }
    }
}
