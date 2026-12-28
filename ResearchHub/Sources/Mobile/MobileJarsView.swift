#if os(iOS)
import SwiftUI
import HubStore
import HubCore

/// iPhone 的「記帳」分頁：四個罐子（docs/ARCHITECTURE.md 5.7），跟 Mac 的 JarsView 同一份 `.hub/jars.json`。
/// 由上而下：收入入帳 → 2×2 罐子 → 願望 → 固定支出 → 收入／投資紀錄。
/// 點罐子＝花一筆／記投資／挪錢；點罐子上方金額＝直接改現在有多少、設階段目標。編輯一律走底部表單。
struct MobileJarsView: View {
    @Environment(FileSystemStore.self) private var store
    @Environment(GeneralTodoStore.self) private var generalStore
    private var jars: JarStore { AppContainer.shared.jars }

    @State private var spends: [LedgerEntry] = []
    /// 日記裡的 @buy（投資罐的兩層、購買明細）
    @State private var purchases: [JarPurchase] = []
    @Environment(MobileNavigation.self) private var nav
    @State private var loadTask: Task<Void, Never>?
    @State private var sheet: SheetKind?
    @State private var dropToken = 0
    @State private var lastOnly: JarKind?
    @AppStorage("jars.records") private var recordsTab = "income"

    enum SheetKind: Identifiable {
        case income, ratios
        case action(JarKind)
        case amount(JarKind)
        case fixed(JarFixed, isNew: Bool)
        case goal(JarGoal?)

        var id: String {
            switch self {
            case .income: "income"
            case .ratios: "ratios"
            case .action(let k): "action-\(k.rawValue)"
            case .amount(let k): "amount-\(k.rawValue)"
            case .fixed(let f, _): "fixed-\(f.id)"
            case .goal(let g): "goal-\(g?.id.uuidString ?? "new")"
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let book = jars.book {
                    page(book)
                } else if jars.ready {
                    onboarding
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("記帳")
            .toolbar {
                if jars.book != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { sheet = .ratios } label: { Label("分配比例", systemImage: "chart.pie") }
                            Button {
                                sheet = .fixed(JarFixed(name: "", amount: 0,
                                                        day: Calendar.current.component(.day, from: .now),
                                                        start: Calendar.current.startOfDay(for: .now)), isNew: true)
                            } label: { Label("新增固定支出", systemImage: "repeat") }
                            Button { sheet = .goal(nil) } label: { Label("新增願望", systemImage: "gift") }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
        }
        .onAppear {
            jars.configure(rootURL: store.rootURL)
            reloadSpends()
        }
        .onReceive(AppContainer.shared.librarySync.changes) { change in
            if change.urls.isEmpty || change.urls.contains(where: { $0.pathExtension.lowercased() == "md" }) {
                reloadSpends()
            }
        }
        .sheet(item: $sheet) { kind in
            sheetView(kind)
        }
    }

    // MARK: - 版面

    private func page(_ book: JarBook) -> some View {
        let now = Date.now
        let balances = book.balances(asOf: now, spends: spends)
        return ScrollView {
            VStack(spacing: 10) {
                incomeCard(book)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(Array(JarKind.allCases.enumerated()), id: \.element) { i, kind in
                        jarCard(kind, index: i, book: book, balance: balances[kind] ?? 0, now: now)
                    }
                }
                goalsCard(book, funBalance: balances[.fun] ?? 0)
                fixedCard(book, now: now)
                recordsCard(book)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
        }
        .refreshable {
            AppContainer.shared.librarySync.syncNow()
            jars.reload()
            reloadSpends()
        }
    }

    // MARK: 收入

    private func incomeCard(_ book: JarBook) -> some View {
        MangaPanel(tint: Color(hex: "#E8DFD2")) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    MangaCaption(text: "收入入帳")
                    Text(verbatim: JarFormat.ratioText(book.ratios))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    sheet = .income
                } label: {
                    Label("記一筆收入", systemImage: "plus")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: "#8C7A5B"))
            }
            .padding(10)
        }
    }

    // MARK: 罐子

    private func jarCard(_ kind: JarKind, index: Int, book: JarBook, balance: Double, now: Date) -> some View {
        let target = book.target(for: kind, balance: balance, on: now)
        let level = target > 0 ? balance / target : 0
        let layers = kind == .invest ? book.investLayers(funded: balance, journal: purchases, asOf: now) : nil
        let receives = lastOnly == nil || lastOnly == kind
        return MangaPanel(tint: kind.light) {
            VStack(spacing: 8) {
                Button {
                    sheet = .amount(kind)
                } label: {
                    Text(verbatim: "\(JarFormat.percent(kind, book.ratios))%　\(JarFormat.money(balance))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(balance < 0 ? .red : (layers?.isOver == true ? .orange : .primary))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(Manga.paper)
                        .overlay(Rectangle().strokeBorder(Manga.ink, lineWidth: 1.2))
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.5), value: balance)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("直接輸入現在有多少錢、設階段目標"))

                Button {
                    sheet = .action(kind)
                } label: {
                    JarGraphic(kind: kind, level: level,
                               dropToken: receives ? dropToken : 0,
                               dropDelay: Double(index) * 0.14,
                               size: CGSize(width: 84, height: 132),
                               solidFraction: layers?.boughtFraction,
                               warn: layers?.isOver == true)
                        .overlay(alignment: .topTrailing) {
                            if kind == .invest, let goal = book.investTarget(forMonthOf: now),
                               book.invested(inMonthOf: now, journal: purchases) >= goal {
                                AchievedStamp().scaleEffect(0.8).offset(x: 18, y: 14)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
                .accessibilityLabel(Text(kind.title))
                .accessibilityHint(Text(kind == .need || kind == .fun ? "記一筆花費"
                                        : (kind == .invest ? "記一筆投資" : "把錢挪到別的罐子")))

                JarDetailLines(kind: kind, book: book, balance: balance, now: now, purchases: purchases) { amount in
                    jars.addMove(from: .fun, to: .need, amount: amount, note: L("補必要罐"))
                }
                // 固定高度：同一排兩張卡的外框對齊，投資罐多幾行字也不會把卡撐歪
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: 78, alignment: .topLeading)
                .clipped()
            }
            .padding(8)
        }
    }

    // MARK: 願望

    private func goalsCard(_ book: JarBook, funBalance: Double) -> some View {
        let progress = book.goalProgress(funBalance: funBalance)
        let bought = book.goals.filter { $0.boughtAt != nil }
        return MangaPanel {
            VStack(alignment: .leading, spacing: 8) {
                header("願望") { sheet = .goal(nil) }
                if progress.isEmpty {
                    Text("玩樂罐存的錢會照順序先給第一個願望。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(progress.enumerated()), id: \.element.goal.id) { i, p in
                    Button {
                        sheet = .goal(p.goal)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(verbatim: "\(i + 1). \(p.goal.name)").font(.callout).lineLimit(1)
                                Spacer()
                                Text(verbatim: "\(JarFormat.money(p.saved)) / \(JarFormat.money(p.goal.amount))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(JarKind.fun.light.opacity(0.7))
                                    Capsule().fill(JarKind.fun.fill)
                                        .frame(width: p.saved > 0 ? max(10, geo.size.width * p.fraction) : 0)
                                    Capsule().strokeBorder(Manga.ink, lineWidth: 1.2)
                                }
                            }
                            .frame(height: 12)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("往前移", systemImage: "arrow.up") { jars.moveGoal(p.goal.id, by: -1) }
                            .disabled(i == 0)
                        Button("往後移", systemImage: "arrow.down") { jars.moveGoal(p.goal.id, by: 1) }
                            .disabled(i == progress.count - 1)
                        Button("買了（從玩樂罐扣）", systemImage: "bag") { jars.markGoalBought(p.goal.id) }
                        Button("刪除", systemImage: "trash", role: .destructive) { jars.deleteGoal(p.goal.id) }
                    }
                }
                if !bought.isEmpty {
                    Text("已經買了：\(bought.map(\.name).joined(separator: "、"))")
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(2)
                }
            }
            .padding(10)
        }
    }

    // MARK: 固定支出

    private func fixedCard(_ book: JarBook, now: Date) -> some View {
        MangaPanel {
            VStack(alignment: .leading, spacing: 6) {
                header("固定支出") {
                    sheet = .fixed(JarFixed(name: "", amount: 0,
                                            day: Calendar.current.component(.day, from: now),
                                            start: Calendar.current.startOfDay(for: now)), isNew: true)
                }
                if book.fixed.isEmpty {
                    Text("訂閱、學貸這種每月固定扣的，寫一次就好；到期日可以不填。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("每月合計 \(JarFormat.money(book.monthlyFixed(on: now)))（必要罐）")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(book.fixed.sorted { ($0.isPaidThisMonth(now) == true ? 1 : 0) < ($1.isPaidThisMonth(now) == true ? 1 : 0) }) { f in
                        fixedRow(f, now: now)
                    }
                }
            }
            .padding(10)
        }
    }

    private func fixedRow(_ f: JarFixed, now: Date) -> some View {
        let active = f.isActive(on: now)
        let paid = f.isPaidThisMonth(now)
        let overdue = f.isOverdueThisMonth(now)
        let struck = paid == true
        return HStack(spacing: 10) {
            if let paid {
                Button {
                    jars.togglePaidThisMonth(f.id, now: now)
                } label: {
                    Image(systemName: paid ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(paid ? AnyShapeStyle(f.jar.deep) : AnyShapeStyle(f.jar.deep.opacity(0.7)))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(paid ? "本月已繳" : "本月還沒繳"))
            } else {
                Image(systemName: "circle.dashed")
                    .font(.title3)
                    .foregroundStyle(.quaternary)
                    .frame(width: 32, height: 32)
                    .accessibilityLabel(Text("這個月不用繳"))
            }
            Button {
                sheet = .fixed(f, isNew: false)
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.name.isEmpty ? L("（沒有名稱）") : f.name)
                            .font(.callout)
                            .strikethrough(struck)
                            .foregroundStyle(active && !struck ? .primary : .tertiary)
                            .lineLimit(1)
                        Text(JarFormat.fixedSchedule(f, now: now))
                            .font(.caption2)
                            .foregroundStyle(overdue ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(JarFormat.money(f.amount))
                        .font(.callout.monospacedDigit())
                        .strikethrough(struck)
                        .foregroundStyle(active && !struck ? .primary : .tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.trailing, 6)
        .padding(.vertical, 2)
        .jarRowTint(f.jar, faded: struck || !active)
        .animation(.easeOut(duration: 0.2), value: struck)
    }

    // MARK: 紀錄

    private func recordsCard(_ book: JarBook) -> some View {
        MangaPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    MangaCaption(text: recordsTab == "invest" ? "投資紀錄" : "收入紀錄")
                    Spacer()
                    Picker("", selection: $recordsTab) {
                        Text("收入").tag("income")
                        Text("投資").tag("invest")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if recordsTab == "invest" {
                    investmentsList(book)
                } else if book.incomes.isEmpty {
                    Text("還沒有收入。按上面的「記一筆收入」。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(book.incomes.sorted { $0.date > $1.date }) { income in
                        incomeRow(income)
                    }
                    Text("長按一筆可以刪除。").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .padding(10)
        }
    }

    @ViewBuilder
    private func investmentsList(_ book: JarBook) -> some View {
        if book.purchases(journal: purchases).isEmpty {
            Text("還沒有購買紀錄。點投資罐「記一筆投資」，或在日記寫 @buy(金額, 商品)。")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text(book.holdings(journal: purchases).prefix(4).map { "\($0.name) \(JarFormat.money($0.total))" }.joined(separator: "・"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            PurchaseList(book: book, purchases: purchases, limit: 8,
                         onOpen: { nav.showDay($0) },
                         onDeleteBookEntry: { jars.deleteInvestment($0) })
            Text("點一筆打開那天的日記。").font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func incomeRow(_ income: JarIncome) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: income.date.formatted(.dateTime.month().day()))
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(income.note.isEmpty ? L("收入") : income.note).font(.callout).lineLimit(1)
                }
                MobileSplitBar(split: income.split).frame(height: 5)
            }
            Spacer()
            Text(JarFormat.money(income.amount)).font(.callout.monospacedDigit())
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .contextMenu {
            Button("刪除這筆收入", systemImage: "trash", role: .destructive) { jars.deleteIncome(income.id) }
        }
    }

    private func header(_ title: LocalizedStringKey, onAdd: @escaping () -> Void) -> some View {
        HStack {
            MangaCaption(text: title)
            Spacer()
            Button(action: onAdd) { Image(systemName: "plus.circle").font(.title3) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("新增"))
        }
    }

    // MARK: 第一次用

    private var onboarding: some View {
        VStack(spacing: 14) {
            JarGraphic(kind: .save, level: 0.35, size: CGSize(width: 90, height: 140))
            Text("先存後花：收入一進來就分進四個罐子").font(.headline).multilineTextAlignment(.center)
            Text("必要 50%・投資 20%・儲蓄 15%・玩樂 15%（之後可以改）")
                .font(.caption).foregroundStyle(.secondary)
            Button("開始用罐子") { jars.start() }
                .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 表單

    @ViewBuilder
    private func sheetView(_ kind: SheetKind) -> some View {
        if let book = jars.book {
            switch kind {
            case .income:
                MobileIncomeSheet(ratios: book.ratios) { amount, note, only in
                    jars.addIncome(amount, note: note, only: only)
                    lastOnly = only
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { dropToken += 1 }
                }
            case .ratios:
                MobileRatiosSheet(ratios: book.ratios) { jars.setRatios($0) }
            case .action(let k):
                MobileJarActionSheet(kind: k, book: book, purchases: purchases,
                                     categories: generalStore.ledgerCategories.categories) { amount, category, note in
                    store.appendJournalLine(LedgerParser.line(amount: amount, category: category, note: note), on: .now)
                    reloadSpends()
                } onMove: { to, amount, note in
                    jars.addMove(from: k, to: to, amount: amount, note: note)
                } onInvest: { name, amount, note, date in
                    store.appendJournalLine(BuyParser.line(amount: amount, name: name, date: date,
                                                           note: note, on: .now), on: .now)
                    recordsTab = "invest"   // 剛記的那筆馬上看得到
                    reloadSpends()
                } onSetInvestTarget: { jars.setInvestMonthlyTarget($0) }
                onOpenJournal: { nav.showDay($0) }
                onDeleteInvestment: { jars.deleteInvestment($0) }
            case .amount(let k):
                let balance = book.balances(asOf: .now, spends: spends)[k] ?? 0
                MobileJarAmountSheet(kind: k, balance: balance, stages: book.stages(for: k)) { value in
                    jars.setBalance(k, to: value, current: balance)
                } onSetStages: { jars.setStages(k, $0) }
            case .fixed(let f, let isNew):
                MobileFixedSheet(item: f, isNew: isNew) { jars.upsertFixed($0) } onDelete: { jars.deleteFixed($0) }
            case .goal(let g):
                MobileGoalSheet(goal: g) { jars.upsertGoal($0) } onDelete: { jars.deleteGoal($0) }
                    onBought: { jars.markGoalBought($0) }
            }
        }
    }

    // MARK: 資料

    private func reloadSpends() {
        let journal = store.journalURL
        loadTask?.cancel()
        loadTask = Task {
            let (result, buys) = await Task.detached(priority: .userInitiated) {
                (LibraryScan.ledgerEntries(journal: journal), LibraryScan.purchases(journal: journal))
            }.value
            guard !Task.isCancelled else { return }
            if spends != result { spends = result }
            if purchases != buys { purchases = buys }
        }
    }
}

// MARK: - 一筆收入分到哪幾罐

private struct MobileSplitBar: View {
    let split: [JarKind: Double]
    var body: some View {
        GeometryReader { geo in
            let total = max(split.values.reduce(0, +), 1)
            HStack(spacing: 1) {
                ForEach(JarKind.allCases) { k in
                    let v = split[k] ?? 0
                    if v > 0 {
                        Rectangle().fill(k.fill).frame(width: max(2, (geo.size.width - 3) * v / total))
                    }
                }
            }
        }
        .clipShape(Capsule())
    }
}

// MARK: - 記一筆收入

private struct MobileIncomeSheet: View {
    let ratios: JarRatios
    let onSave: (Double, String, JarKind?) -> Void
    @State private var amountText = ""
    @State private var note = ""
    @State private var only: JarKind?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var amount: Double? { JarFormat.amount(amountText) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("金額", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.title2.monospacedDigit())
                        .focused($focused)
                    TextField("說明（可省略，例：家教、助教薪水）", text: $note)
                }
                Section {
                    Picker("怎麼分", selection: $only) {
                        Text("照比例分（\(JarFormat.ratioText(ratios))）").tag(JarKind?.none)
                        ForEach(JarKind.allCases) { k in
                            Text("只放進\(k.title)（不分配）").tag(Optional(k))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("怎麼分")
                } footer: {
                    Text("報帳退款這種不算收入的，選「只放進」某一罐。")
                }
                if let amount {
                    Section("會分成") {
                        let split = only.map { [$0: amount] } ?? ratios.split(amount)
                        ForEach(JarKind.allCases) { k in
                            if let v = split[k], v > 0 {
                                LabeledContent(k.title, value: JarFormat.money(v))
                            }
                        }
                    }
                }
            }
            .navigationTitle("記一筆收入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存入") {
                        guard let amount else { return }
                        onSave(amount, note, only)
                        dismiss()
                    }
                    .disabled(amount == nil)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.large])
    }
}

// MARK: - 比例

private struct MobileRatiosSheet: View {
    let onSave: (JarRatios) -> Void
    @State private var values: [JarKind: String]
    @Environment(\.dismiss) private var dismiss

    init(ratios: JarRatios, onSave: @escaping (JarRatios) -> Void) {
        var v: [JarKind: String] = [:]
        for k in JarKind.allCases { v[k] = String(JarFormat.percent(k, ratios)) }
        _values = State(initialValue: v)
        self.onSave = onSave
    }

    private var numbers: [JarKind: Double] {
        values.compactMapValues { Double($0.trimmingCharacters(in: .whitespaces)) }
    }
    private var sum: Double { numbers.values.reduce(0, +) }
    private var valid: Bool { abs(sum - 100) <= 0.01 && numbers.count == 4 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(JarKind.allCases) { k in
                        LabeledContent(k.title) {
                            HStack(spacing: 4) {
                                TextField("0", text: Binding(get: { values[k] ?? "" }, set: { values[k] = $0 }))
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 60)
                                Text(verbatim: "%")
                            }
                        }
                    }
                } footer: {
                    Text("合計 \(Int(sum.rounded()))%。只影響之後的收入；已經分好的不會改。")
                        .foregroundStyle(valid ? Color.secondary : Color.red)
                }
            }
            .navigationTitle("每筆收入怎麼分")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("套用") {
                        let n = numbers
                        onSave(JarRatios(need: (n[.need] ?? 0) / 100, invest: (n[.invest] ?? 0) / 100,
                                         save: (n[.save] ?? 0) / 100, fun: (n[.fun] ?? 0) / 100))
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 點罐子：花一筆／記投資／挪錢

private struct MobileJarActionSheet: View {
    let kind: JarKind
    let book: JarBook
    var purchases: [JarPurchase] = []
    let categories: [String]
    let onSpend: (Double, String?, String) -> Void
    let onMove: (JarKind, Double, String) -> Void
    let onInvest: (String, Double, String, Date) -> Void
    let onSetInvestTarget: (Double?) -> Void
    let onOpenJournal: (Date) -> Void
    let onDeleteInvestment: (UUID) -> Void

    private enum Mode: Hashable { case spend, invest, move }

    @State private var mode: Mode = .move
    @State private var amountText = ""
    @State private var note = ""
    @State private var category = ""
    @State private var moveTo: JarKind = .need
    @State private var assetName = ""
    @State private var investDate = Calendar.current.startOfDay(for: .now)
    @State private var targetText = ""
    @State private var error: String?
    @FocusState private var amountFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var orderedCategories: [String] {
        let mine = categories.filter { book.jar(forCategory: $0) == kind }
        return mine + categories.filter { book.jar(forCategory: $0) != kind }
    }

    private var title: String {
        switch mode {
        case .spend: L("從\(kind.title)罐花一筆")
        case .invest: L("記一筆投資")
        case .move: L("從\(kind.title)罐拿錢出來")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if kind == .invest {
                    Picker("", selection: $mode) {
                        Text("記一筆投資").tag(Mode.invest)
                        Text("挪到別的罐子").tag(Mode.move)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                switch mode {
                case .spend: spendFields
                case .invest: investFields
                case .move: moveFields
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                if mode == .invest { investTargetSection }
                if kind == .invest { investHistorySection }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode == .move ? "挪過去" : "記下", action: commit)
                }
            }
            .onAppear {
                mode = (kind == .need || kind == .fun) ? .spend : (kind == .invest ? .invest : .move)
                if category.isEmpty { category = orderedCategories.first ?? "" }
                if let t = book.investMonthlyTarget { targetText = String(format: "%g", t) }
                amountFocused = mode != .invest
            }
        }
        .presentationDetents([.large])
    }

    private var amountField: some View {
        TextField("金額", text: $amountText)
            .keyboardType(.decimalPad)
            .font(.title3.monospacedDigit())
            .focused($amountFocused)
            .onChange(of: amountText) { error = nil }
    }

    @ViewBuilder
    private var spendFields: some View {
        Section {
            amountField
            TextField("買了什麼（可省略）", text: $note)
            Picker("類別", selection: $category) {
                ForEach(orderedCategories, id: \.self) { c in
                    let j = book.jar(forCategory: c)
                    Text(j == kind ? c : "\(c)（從\(j.title)罐扣）").tag(c)
                }
            }
        } footer: {
            Text("會寫一行到今天的日記，跟 /spend 一樣。")
        }
    }

    @ViewBuilder
    private var moveFields: some View {
        Section {
            amountField
            TextField("原因（可省略）", text: $note)
            Picker("挪到", selection: $moveTo) {
                ForEach(JarKind.allCases.filter { $0 != kind }) { Text("\($0.title)罐").tag($0) }
            }
        } footer: {
            Text(kind == .save ? "緊急時才動用；挪到必要罐就能拿去付帳。" : "要拿回來用就挪到別的罐子。")
        }
    }

    @ViewBuilder
    private var investFields: some View {
        Section {
            HStack {
                TextField("標的（例：0050）", text: $assetName)
                let names = book.holdings(journal: purchases).map(\.name)
                if !names.isEmpty {
                    Menu {
                        ForEach(names, id: \.self) { n in Button(n) { assetName = n } }
                    } label: { Image(systemName: "clock.arrow.circlepath") }
                        .accessibilityLabel(Text("以前投過的標的"))
                }
            }
            amountField
            DatePicker("日期", selection: $investDate, displayedComponents: .date)
            TextField("備註（可省略）", text: $note)
        } footer: {
            Text("會寫一行 @buy 到今天的日記（跟 /buy 一樣）。水位不變，只分成已買、還沒買兩層。")
        }
    }

    private var investTargetSection: some View {
        let now = Date.now
        let done = book.invested(inMonthOf: now, journal: purchases)
        let target = book.investTarget(forMonthOf: now)
        return Section {
            if let target {
                LabeledContent("本月已投", value: "\(JarFormat.money(done)) / \(JarFormat.money(target))")
            } else {
                LabeledContent("本月已投", value: JarFormat.money(done))
            }
            HStack {
                TextField("每月目標（空白＝跟著本月分到的錢）", text: $targetText)
                    .keyboardType(.numberPad)
                Button("套用") {
                    onSetInvestTarget(JarFormat.amount(targetText))
                }
                .buttonStyle(.borderless)
            }
        } header: {
            Text("每月目標")
        } footer: {
            Text("空白＝每個月的目標就是那個月收入分到投資罐的錢。")
        }
    }

    /// 買過什麼：新的在上；點一筆關掉表單、打開那天的日記
    @ViewBuilder
    private var investHistorySection: some View {
        if !book.purchases(journal: purchases).isEmpty {
            Section("投資紀錄") {
                PurchaseList(book: book, purchases: purchases, limit: 5, onOpen: { day in
                    dismiss()
                    onOpenJournal(day)
                }, onDeleteBookEntry: onDeleteInvestment)
            }
        }
    }

    private func commit() {
        guard let amount = JarFormat.amount(amountText) else {
            error = L("先輸入一個正數金額")
            return
        }
        switch mode {
        case .spend: onSpend(amount, category.isEmpty ? nil : category, note)
        case .move: onMove(moveTo, amount, note)
        case .invest:
            let name = assetName.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else {
                error = L("填一下投了什麼")
                return
            }
            onInvest(name, amount, note, investDate)
        }
        dismiss()
    }
}

// MARK: - 罐子金額與階段目標

private struct MobileJarAmountSheet: View {
    let kind: JarKind
    let balance: Double
    let onSetBalance: (Double) -> Void
    let onSetStages: ([Double]) -> Void
    private let originalStages: [Double]
    @State private var amountText: String
    @State private var stageTexts: [String]
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(kind: JarKind, balance: Double, stages: [Double],
         onSetBalance: @escaping (Double) -> Void, onSetStages: @escaping ([Double]) -> Void) {
        self.kind = kind
        self.balance = balance
        self.onSetBalance = onSetBalance
        self.onSetStages = onSetStages
        originalStages = stages
        _amountText = State(initialValue: Self.text(balance))
        _stageTexts = State(initialValue: stages.isEmpty && kind != .fun ? [""] : stages.map(Self.text))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("0", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.title2.monospacedDigit())
                } header: {
                    Text("現在有多少錢")
                } footer: {
                    Text("差額記在起始金額上，不算收入、不照比例分。")
                }
                if kind == .fun {
                    Section {
                        Text("玩樂罐的目標就是「願望」清單，照順序一個一個存。")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(stageTexts.indices, id: \.self) { i in
                            LabeledContent("第 \(i + 1) 階") {
                                TextField("金額", text: $stageTexts[i])
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                        .onDelete { stageTexts.remove(atOffsets: $0) }
                        Button {
                            stageTexts.append("")
                        } label: {
                            Label("加一階", systemImage: "plus")
                        }
                    } header: {
                        Text("階段目標")
                    } footer: {
                        Text("會自動由小到大排；罐子水位畫到下一階。往左滑可刪掉一階。都不填＝\(builtIn)。")
                    }
                }
                if let error {
                    Text(verbatim: error).foregroundStyle(.red)
                }
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("儲存", action: save) }
            }
        }
        .presentationDetents([.large])
    }

    private var builtIn: String {
        switch kind {
        case .need: L("3 個月固定支出")
        case .save: L("6 個月固定支出")
        case .invest: L("1 萬、3 萬、5 萬、10 萬…一路往上")
        case .fun: ""
        }
    }

    private func save() {
        let cleaned = amountText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned) else {
            error = L("金額看不懂")
            return
        }
        var stages: [Double] = []
        for t in stageTexts where !t.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let v = JarFormat.amount(t) else {
                error = L("階段目標要是大於 0 的數字")
                return
            }
            stages.append(v)
        }
        if abs(value - balance) >= 0.005 { onSetBalance(value) }
        if kind != .fun, Array(Set(stages)).sorted() != originalStages { onSetStages(stages) }
        dismiss()
    }

    static func text(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }
}

// MARK: - 固定支出

private struct MobileFixedSheet: View {
    @State private var item: JarFixed
    @State private var amountText: String
    @State private var hasEnd: Bool
    @State private var endDate: Date
    let isNew: Bool
    let onSave: (JarFixed) -> Void
    let onDelete: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss

    init(item: JarFixed, isNew: Bool, onSave: @escaping (JarFixed) -> Void, onDelete: @escaping (UUID) -> Void) {
        _item = State(initialValue: item)
        _amountText = State(initialValue: item.amount > 0 ? String(format: "%g", item.amount) : "")
        _hasEnd = State(initialValue: item.end != nil)
        _endDate = State(initialValue: item.end
            ?? Calendar.current.date(byAdding: .year, value: 1, to: item.start) ?? item.start)
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
    }

    private var amount: Double? { JarFormat.amount(amountText) }
    private var valid: Bool { amount != nil && !item.name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名稱（例：Spotify、學貸）", text: $item.name)
                    TextField("每次扣多少", text: $amountText).keyboardType(.decimalPad)
                }
                Section {
                    Picker("多久一次", selection: $item.everyMonths) {
                        Text("每月").tag(1)
                        Text("每 2 個月").tag(2)
                        Text("每 3 個月").tag(3)
                        Text("每半年").tag(6)
                        Text("每年").tag(12)
                    }
                    Stepper(value: $item.day, in: 1...31) {
                        LabeledContent("幾號扣", value: L("\(item.day) 號"))
                    }
                    DatePicker("從哪天開始", selection: $item.start, displayedComponents: .date)
                    Toggle("有到期日", isOn: $hasEnd)
                    if hasEnd {
                        DatePicker("到期日", selection: $endDate, displayedComponents: .date)
                    }
                    Picker("從哪個罐子扣", selection: $item.jar) {
                        ForEach(JarKind.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text("小月沒有那一天就扣在月底。")
                }
                if !isNew {
                    Section {
                        Button("刪除這筆固定支出", role: .destructive) {
                            onDelete(item.id)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "新增固定支出" : "編輯固定支出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        var saved = item
                        saved.amount = amount ?? 0
                        saved.day = min(max(saved.day, 1), 31)
                        saved.end = hasEnd ? endDate : nil
                        saved.name = saved.name.trimmingCharacters(in: .whitespaces)
                        onSave(saved)
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
        }
    }
}

// MARK: - 願望

private struct MobileGoalSheet: View {
    let original: JarGoal?
    let onSave: (JarGoal) -> Void
    let onDelete: (UUID) -> Void
    let onBought: (UUID) -> Void
    @State private var name: String
    @State private var amountText: String
    @Environment(\.dismiss) private var dismiss

    init(goal: JarGoal?, onSave: @escaping (JarGoal) -> Void, onDelete: @escaping (UUID) -> Void,
         onBought: @escaping (UUID) -> Void) {
        original = goal
        self.onSave = onSave
        self.onDelete = onDelete
        self.onBought = onBought
        _name = State(initialValue: goal?.name ?? "")
        _amountText = State(initialValue: goal.map { String(format: "%g", $0.amount) } ?? "")
    }

    private var amount: Double? { JarFormat.amount(amountText) }
    private var valid: Bool { amount != nil && !name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("想買什麼", text: $name)
                    TextField("金額", text: $amountText).keyboardType(.decimalPad)
                } footer: {
                    Text("玩樂罐的錢照順序先存給排前面的願望；長按願望可以調順序。")
                }
                if let original {
                    Section {
                        Button("買了（從玩樂罐扣 \(JarFormat.money(original.amount))）") {
                            onBought(original.id)
                            dismiss()
                        }
                        Button("刪除這個願望", role: .destructive) {
                            onDelete(original.id)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(original == nil ? "新增願望" : "編輯願望")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        guard let amount else { return }
                        var g = original ?? JarGoal(name: "", amount: 0)
                        g.name = name.trimmingCharacters(in: .whitespaces)
                        g.amount = amount
                        onSave(g)
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif
