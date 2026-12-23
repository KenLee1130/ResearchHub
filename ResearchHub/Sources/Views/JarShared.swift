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

    /// 固定支出那一列的小字：每月 n 號・從哪罐・本月已繳／還沒繳・到期或下次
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
        if f.isPaidThisMonth(now) == true { parts.append(L("本月已繳")) }
        if f.isOverdueThisMonth(now) { parts.append(L("已過扣款日，還沒繳")) }
        if let end = f.end {
            parts.append(f.isActive(on: now) ? L("到 \(dayText(end))") : L("已到期"))
        } else if let next = f.nextCharge(after: now) {
            parts.append(L("下次 \(next.formatted(.dateTime.month().day()))"))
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
                let done = book.invested(inMonthOf: now)
                if let goal = book.investTarget(forMonthOf: now) {
                    line(done >= goal ? "本月目標達成！\(JarFormat.money(done))" : "本月已投 \(JarFormat.money(done)) / \(JarFormat.money(goal))")
                    MonthBar(fraction: done / goal, color: kind.fill)
                } else {
                    line("本月已投 \(JarFormat.money(done))")
                }
                line("待投入 \(JarFormat.money(balance - book.investedTotal(asOf: now)))")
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

/// 收入紀錄每一筆的堆疊條下面列出各段是多少錢（Mac、iPhone 共用；手機沒有 hover，所以直接列出來）。
/// 一列一段：顏色點、罐子名（同一項多筆標「×n」）、金額；超過 5 列先收起來，按「顯示全部 (n)」展開。
struct SplitBreakdownList: View {
    let lines: [BreakdownLine<JarKind>]
    @State private var expanded = false

    var body: some View {
        let shown = StackBreakdown.visible(lines, expanded: expanded)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(shown.lines, id: \.key) { line in
                HStack(spacing: 6) {
                    Circle().fill(line.key.fill).frame(width: 7, height: 7)
                    Text(verbatim: line.count > 1 ? "\(line.key.title) ×\(line.count)" : line.key.title)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    // 金額不換行：卡片窄的時候寧可縮名稱
                    Text(verbatim: JarFormat.money(line.amount)).monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            if shown.hidden > 0 {
                Button("顯示全部 (\(lines.count))") { expanded = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
