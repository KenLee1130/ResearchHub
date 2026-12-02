#if os(macOS)
import SwiftUI
import HubStore
import HubCore

/// 記帳分頁的「罐子」頁（docs/ARCHITECTURE.md 5.7）：先存後花。
/// 上：記一筆收入（照比例分或只放進一個罐子）。中：四個罐子。下：願望、固定支出、收入紀錄。
/// 資料在 `.hub/jars.json`（JarStore）；支出沿用日記的 `@spend`，依類別從罐子扣。
struct JarsView: View {
    @Environment(FileSystemStore.self) private var store
    @Environment(GeneralTodoStore.self) private var generalStore
    private var jars: JarStore { AppContainer.shared.jars }
    /// 截圖測試用：不包 ScrollView（ImageRenderer 畫不出捲動內容）
    var scrolls = true

    @State private var spends: [LedgerEntry] = []
    @State private var loadTask: Task<Void, Never>?
    @State private var amountText = ""
    @State private var noteText = ""
    @State private var onlyJar: JarKind?
    @State private var inputError: String?
    @State private var lastIncome: Double?
    @State private var lastOnly: JarKind?
    @State private var dropToken = 0
    @State private var sfxVisible = false
    @State private var editingFixed: JarFixed?
    @State private var showRatios = false
    @State private var showOpening = false
    /// 點了哪個罐子（開「花一筆／拿出來」的小視窗）
    @State private var spendingJar: JarKind?
    /// 點了哪個罐子上方的金額（開「現在有多少錢／階段目標」）
    @State private var editingJar: JarKind?
    /// 下方紀錄格看收入還是投資
    @AppStorage("jars.records") private var recordsTab = "income"
    @FocusState private var amountFocused: Bool

    var body: some View {
        Group {
            if let book = jars.book {
                page(book)
            } else if jars.ready {
                JarsOnboarding { opening in jars.start(opening: opening) }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { reloadSpends() }
        .onReceive(AppContainer.shared.librarySync.changes) { change in
            if change.urls.isEmpty || change.urls.contains(where: { $0.pathExtension.lowercased() == "md" }) {
                reloadSpends()
            }
        }
        .sheet(item: $editingFixed) { item in
            FixedEditorSheet(item: item, isNew: !(jars.book?.fixed.contains { $0.id == item.id } ?? false)) { saved in
                jars.upsertFixed(saved)
            } onDelete: { id in
                jars.deleteFixed(id)
            }
        }
    }

    // MARK: - 版面

    private func page(_ book: JarBook) -> some View {
        let now = Date.now
        let balances = book.balances(asOf: now, spends: spends)
        let content = VStack(spacing: 8) {
                incomePanel(book)
                    .frame(height: 128)
                HStack(spacing: 8) {
                    ForEach(Array(JarKind.allCases.enumerated()), id: \.element) { i, kind in
                        jarPanel(kind, index: i, book: book, balance: balances[kind] ?? 0, now: now)
                    }
                }
                .frame(height: 316)
                HStack(spacing: 8) {
                    goalsPanel(book, funBalance: balances[.fun] ?? 0)
                    fixedPanel(book, now: now)
                    incomesPanel(book)
                }
                .frame(height: 290)
            }
            .padding(12)
        return Group {
            if scrolls { ScrollView { content } } else { content }
        }
    }

    // MARK: - 收入

    private func incomePanel(_ book: JarBook) -> some View {
        MangaPanel(tint: Color(hex: "#E8DFD2")) {
            ZStack(alignment: .topLeading) {
                MangaCaption(text: "收入入帳").padding(10)
                HStack(alignment: .center, spacing: 18) {
                    VStack(spacing: 4) {
                        Text(lastIncome.map { "+" + Self.money($0) } ?? Self.money(0))
                            .font(.system(size: 30, weight: .semibold).monospacedDigit())
                            .contentTransition(.numericText())
                        Text(lastIncomeSubtitle(book))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .topTrailing) {
                        Text(verbatim: "チャリン")
                            .font(Manga.title(17))
                            .foregroundStyle(Color(hex: "#B98A5E"))
                            .opacity(sfxVisible ? 1 : 0)
                            .offset(x: 10, y: sfxVisible ? -14 : -8)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            TextField("金額", text: $amountText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 110)
                                .focused($amountFocused)
                                .onSubmit(deposit)
                                .onChange(of: amountText) { inputError = nil }
                            TextField("說明（可省略）", text: $noteText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 150)
                                .onSubmit(deposit)
                            Button("存入", action: deposit)
                                .keyboardShortcut(.defaultAction)
                        }
                        HStack(spacing: 8) {
                            Picker("", selection: $onlyJar) {
                                Text("照比例分").tag(JarKind?.none)
                                Divider()
                                ForEach(JarKind.allCases) { k in
                                    Text("只放進\(k.title)（不分配）").tag(Optional(k))
                                }
                            }
                            .labelsHidden()
                            .frame(width: 190)
                            Button {
                                showRatios = true
                            } label: {
                                Text(verbatim: ratioText(book.ratios))
                                    .font(.caption.monospacedDigit())
                            }
                            .buttonStyle(.link)
                            .help("調整分配比例")
                            .popover(isPresented: $showRatios, arrowEdge: .bottom) {
                                RatiosEditor(ratios: book.ratios) { jars.setRatios($0) }
                            }
                            Button("起始金額") { showOpening = true }
                                .font(.caption)
                                .buttonStyle(.link)
                                .help("開始用罐子時各罐已經有的錢")
                                .popover(isPresented: $showOpening, arrowEdge: .bottom) {
                                    OpeningEditor(opening: book.opening) { jars.setOpening($0) }
                                }
                        }
                        if let inputError {
                            Text(inputError).font(.caption).foregroundStyle(.red)
                        }
                    }
                    .padding(.trailing, 14)
                }
                .padding(.top, 22)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func lastIncomeSubtitle(_ book: JarBook) -> String {
        guard lastIncome != nil else { return L("輸入一筆收入，自動分進四個罐子") }
        if let lastOnly { return L("整筆放進\(lastOnly.title)罐，沒有分配") }
        return L("已照 \(ratioText(book.ratios)) 分進四個罐子")
    }

    private func ratioText(_ r: JarRatios) -> String {
        JarKind.allCases.map { "\(Int((r[$0] / max(r.total, 0.0001) * 100).rounded()))" }.joined(separator: " / ")
    }

    private func deposit() {
        let cleaned = amountText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        guard let amount = Double(cleaned), amount > 0 else {
            inputError = L("先輸入一個正數金額")
            return
        }
        jars.addIncome(amount, note: noteText, only: onlyJar)
        withAnimation(.easeOut(duration: 0.4)) { lastIncome = amount }
        lastOnly = onlyJar
        amountText = ""
        noteText = ""
        dropToken += 1
        sfxVisible = false
        withAnimation(.easeOut(duration: 0.5)) { sfxVisible = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            withAnimation(.easeIn(duration: 0.6)) { sfxVisible = false }
        }
    }

    // MARK: - 四個罐子

    private func jarPanel(_ kind: JarKind, index: Int, book: JarBook, balance: Double, now: Date) -> some View {
        let target = book.target(for: kind, balance: balance, on: now)
        let level = target > 0 ? balance / target : 0
        let pct = Int((book.ratios[kind] / max(book.ratios.total, 0.0001) * 100).rounded())
        let receives = lastOnly == nil || lastOnly == kind
        return MangaPanel(tint: kind.light) {
            VStack(spacing: 10) {
                Button {
                    editingJar = kind
                } label: {
                    Text(verbatim: "\(pct)%　\(Self.money(balance))")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(balance < 0 ? .red : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(Manga.paper)
                        .overlay(Rectangle().strokeBorder(Manga.ink, lineWidth: 1.2))
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.5), value: balance)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("點一下直接輸入罐子裡現在有多少錢、設階段目標")
                .popover(isPresented: Binding(get: { editingJar == kind },
                                              set: { if !$0 { editingJar = nil } }),
                         arrowEdge: .bottom) {
                    JarAmountEditor(kind: kind, balance: balance, stages: book.stages(for: kind)) { value in
                        jars.setBalance(kind, to: value, current: balance)
                    } onSetStages: { stages in
                        jars.setStages(kind, stages)
                    }
                }
                Button {
                    spendingJar = kind
                } label: {
                    JarGraphic(kind: kind, level: level,
                               dropToken: receives ? dropToken : 0,
                               dropDelay: Double(index) * 0.14)
                        .overlay(alignment: .topTrailing) {
                            if kind == .invest, let goal = book.investTarget(forMonthOf: now),
                               book.invested(inMonthOf: now) >= goal {
                                AchievedStamp().offset(x: 18, y: 24).transition(.scale(scale: 1.6).combined(with: .opacity))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
                .help(kind == .need || kind == .fun ? "點罐子記一筆花費"
                      : (kind == .invest ? "點罐子記一筆投資" : "點罐子把錢挪到別的罐子"))
                .popover(isPresented: Binding(get: { spendingJar == kind },
                                              set: { if !$0 { spendingJar = nil } }),
                         arrowEdge: .bottom) {
                    JarSpendPopover(kind: kind, book: book, categories: generalStore.ledgerCategories.categories) { amount, category, note in
                        store.appendJournalLine(LedgerParser.line(amount: amount, category: category, note: note), on: .now)
                        reloadSpends()
                    } onMove: { to, amount, note in
                        jars.addMove(from: kind, to: to, amount: amount, note: note)
                    } onInvest: { name, amount, note, date in
                        jars.addInvestment(name: name, amount: amount, note: note, date: date)
                    } onSetInvestTarget: { target in
                        jars.setInvestMonthlyTarget(target)
                    }
                }
                Spacer(minLength: 0)
                jarDetail(kind, book: book, balance: balance, target: target, now: now)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
        }
    }

    @ViewBuilder
    private func jarDetail(_ kind: JarKind, book: JarBook, balance: Double, target: Double, now: Date) -> some View {
        let stages = kind == .fun ? nil : book.stageProgress(for: kind, balance: balance)
        VStack(alignment: .leading, spacing: 3) {
            switch kind {
            case .need:
                let monthly = book.monthlyFixed(on: now)
                if balance < 0 {
                    Text("不夠付固定支出了").font(.caption.weight(.semibold)).foregroundStyle(.red)
                    Button("從玩樂罐補 \(Self.money(-balance))") {
                        jars.addMove(from: .fun, to: .need, amount: -balance, note: L("補必要罐"))
                    }
                    .font(.caption)
                    .buttonStyle(.link)
                    .help("願望進度會跟著倒退")
                } else {
                    if monthly > 0, let months = book.monthsCovered(balance: balance, on: now) {
                        if stages == nil { detailLine("固定支出每月 \(Self.money(monthly))") }
                        detailLine("還撐得了 \(String(format: "%.1f", months)) 個月", strong: months < 1)
                    } else if stages == nil {
                        detailLine("還沒有固定支出")
                    }
                    if let stages { stageLines(stages, color: kind.fill) }
                }
            case .invest:
                let done = book.invested(inMonthOf: now)
                if let goal = book.investTarget(forMonthOf: now) {
                    detailLine(done >= goal ? "本月目標達成！\(Self.money(done))" : "本月已投 \(Self.money(done)) / \(Self.money(goal))")
                    MonthBar(fraction: done / goal, color: kind.fill)
                } else {
                    detailLine("本月已投 \(Self.money(done))")
                }
                detailLine("待投入 \(Self.money(balance - book.investedTotal(asOf: now)))")
                if let stages { stageLines(stages, color: kind.fill, compact: true) }
            case .save:
                if let stages {
                    stageLines(stages, color: kind.fill)
                } else {
                    detailLine("緊急預備金目標 \(Self.money(target))")
                    detailLine("已達成 \(Int((max(balance, 0) / max(target, 1) * 100).rounded()))%")
                }
            case .fun:
                if let first = book.goalProgress(funBalance: balance).first {
                    detailLine("存給：\(first.goal.name)")
                    detailLine(first.remaining > 0 ? "還差 \(Self.money(first.remaining))" : "已經存夠了！")
                } else {
                    detailLine("還沒有願望")
                }
            }
        }
    }

    /// 階段目標：第幾階、還差多少、一條標了各階的進度條
    @ViewBuilder
    private func stageLines(_ p: JarBook.StageProgress, color: Color, compact: Bool = false) -> some View {
        if let next = p.next {
            if compact {
                detailLine("第 \(p.reached + 1)/\(p.stages.count) 階 \(Self.money(next))，還差 \(Self.money(p.remaining))")
            } else {
                detailLine("第 \(p.reached + 1)/\(p.stages.count) 階目標 \(Self.money(next))")
                detailLine("還差 \(Self.money(p.remaining))")
            }
        } else {
            detailLine("\(p.stages.count) 階目標全部達成！")
        }
        StageBar(stages: p.stages, balance: p.balance, color: color)
    }

    private func detailLine(_ text: LocalizedStringKey, strong: Bool = false) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(strong ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    // MARK: - 願望

    private func goalsPanel(_ book: JarBook, funBalance: Double) -> some View {
        MangaPanel {
            VStack(alignment: .leading, spacing: 8) {
                MangaCaption(text: "願望")
                GoalsList(book: book, funBalance: funBalance, jars: jars)
            }
            .padding(10)
        }
    }

    // MARK: - 固定支出

    private func fixedPanel(_ book: JarBook, now: Date) -> some View {
        MangaPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    MangaCaption(text: "固定支出")
                    Spacer()
                    Button {
                        editingFixed = JarFixed(name: "", amount: 0,
                                                day: Calendar.current.component(.day, from: now),
                                                start: Calendar.current.startOfDay(for: now))
                    } label: { Label("新增", systemImage: "plus") }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                if book.fixed.isEmpty {
                    Text("訂閱、學貸這種每月固定扣的，寫一次就好；到期日可以不填。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(spacing: 2) {
                            // 這個月還沒繳的排前面，繳了的（劃掉）沉到下面
                            ForEach(book.fixed.sorted { ($0.isPaidThisMonth(now) == true ? 1 : 0) < ($1.isPaidThisMonth(now) == true ? 1 : 0) }) { f in
                                fixedRow(f, now: now)
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    private func fixedRow(_ f: JarFixed, now: Date) -> some View {
        let active = f.isActive(on: now)
        let paid = f.isPaidThisMonth(now)        // nil = 這個月不用繳
        let overdue = f.isOverdueThisMonth(now)  // 扣款日過了但取消了打勾
        let struck = paid == true
        return HStack(spacing: 8) {
            if let paid {
                Button {
                    jars.togglePaidThisMonth(f.id, now: now)
                } label: {
                    Image(systemName: paid ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundStyle(paid ? AnyShapeStyle(JarKind.need.deep) : AnyShapeStyle(.secondary))
                }
                .buttonStyle(.plain)
                .help(paid ? "取消打勾：這個月其實還沒繳（先不從罐子扣）"
                           : (overdue ? "繳了就打勾（從罐子扣）" : "這個月已經先繳了（從罐子扣）"))
            } else {
                Image(systemName: "circle.dashed")
                    .font(.system(size: 15))
                    .foregroundStyle(.quaternary)
                    .help("這個月不用繳")
            }
            Button {
                editingFixed = f
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.name.isEmpty ? L("（沒有名稱）") : f.name)
                            .font(.callout)
                            .strikethrough(struck)
                            .foregroundStyle(active && !struck ? .primary : .tertiary)
                            .lineLimit(1)
                        Text(Self.fixedSchedule(f, now: now))
                            .font(.caption2)
                            .foregroundStyle(overdue ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(Self.money(f.amount))
                        .font(.callout.monospacedDigit())
                        .strikethrough(struck)
                        .foregroundStyle(active && !struck ? .primary : .tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("點一下編輯")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .modifier(HoverRow())
        .animation(.easeOut(duration: 0.2), value: struck)
    }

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
            parts.append(f.isActive(on: now) ? L("到 \(PlanTimeInput.dayText(end))") : L("已到期"))
        } else if let next = f.nextCharge(after: now) {
            parts.append(L("下次 \(next.formatted(.dateTime.month().day()))"))
        }
        return parts.joined(separator: "・")
    }

    // MARK: - 收入紀錄

    private func incomesPanel(_ book: JarBook) -> some View {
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
                    .controlSize(.small)
                }
                if recordsTab == "invest" {
                    investmentsList(book)
                } else if book.incomes.isEmpty {
                    Text("還沒有收入。上面輸入金額按「存入」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(book.incomes.sorted { $0.date > $1.date }) { income in
                                incomeRow(income)
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    @ViewBuilder
    private func investmentsList(_ book: JarBook) -> some View {
        if book.investments.isEmpty {
            Text("還沒有投資紀錄。點投資罐「記一筆投資」。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            let holdings = book.holdings()
            Text(holdings.prefix(4).map { "\($0.name) \(Self.money($0.total))" }.joined(separator: "・"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(book.investments.sorted { $0.date > $1.date }) { inv in
                        HStack(spacing: 8) {
                            Text(verbatim: inv.date.formatted(.dateTime.month().day()))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(inv.name).font(.callout).lineLimit(1)
                                if !inv.note.isEmpty {
                                    Text(inv.note).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            Text(Self.money(inv.amount)).font(.callout.monospacedDigit())
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .modifier(HoverRow())
                        .contextMenu {
                            Button("刪除這筆投資", role: .destructive) { jars.deleteInvestment(inv.id) }
                        }
                    }
                }
            }
        }
    }

    private func incomeRow(_ income: JarIncome) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: income.date.formatted(.dateTime.month().day()))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(income.note.isEmpty ? L("收入") : income.note)
                        .font(.callout)
                        .lineLimit(1)
                }
                SplitBar(split: income.split)
                    .frame(height: 5)
            }
            Spacer()
            Text(Self.money(income.amount))
                .font(.callout.monospacedDigit())
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .modifier(HoverRow())
        .contextMenu {
            Button("刪除這筆收入", role: .destructive) { jars.deleteIncome(income.id) }
        }
        .help(income.isSplit
              ? JarKind.allCases.map { "\($0.title) \(Self.money(income.split[$0] ?? 0))" }.joined(separator: "、")
              : L("沒有分配"))
    }

    // MARK: - 資料

    private func reloadSpends() {
        let journal = store.journalURL
        loadTask?.cancel()
        loadTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                LibraryScan.ledgerEntries(journal: journal)
            }.value
            guard !Task.isCancelled else { return }
            if spends != result { spends = result }
        }
    }

    static func money(_ v: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = v.rounded() == v ? 0 : 2
        let s = f.string(from: NSNumber(value: abs(v))) ?? String(abs(v))
        return (v < 0 ? "−" : "") + "NT$ " + s
    }
}

// MARK: - 一筆收入分到哪幾罐（細長色條）

private struct SplitBar: View {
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

// MARK: - 願望清單

private struct GoalsList: View {
    let book: JarBook
    let funBalance: Double
    let jars: JarStore
    @State private var newName = ""
    @State private var newAmount = ""
    @State private var editing: UUID?
    @State private var editName = ""
    @State private var editAmount = ""

    var body: some View {
        let progress = book.goalProgress(funBalance: funBalance)
        VStack(alignment: .leading, spacing: 6) {
            if progress.isEmpty {
                Text("玩樂罐存的錢會照順序先給第一個願望。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Array(progress.enumerated()), id: \.element.goal.id) { i, p in
                        row(p, index: i, count: progress.count)
                    }
                }
            }
            HStack(spacing: 6) {
                TextField("新願望", text: $newName)
                    .textFieldStyle(.roundedBorder)
                TextField("金額", text: $newAmount)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                    .onSubmit(add)
                Button("加入", action: add)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || Self.amount(newAmount) == nil)
            }
            let bought = book.goals.filter { $0.boughtAt != nil }
            if !bought.isEmpty {
                Text("已經買了：\(bought.map(\.name).joined(separator: "、"))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func row(_ p: JarBook.GoalProgress, index: Int, count: Int) -> some View {
        if editing == p.goal.id {
            HStack(spacing: 6) {
                TextField("名稱", text: $editName).textFieldStyle(.roundedBorder)
                TextField("金額", text: $editAmount).textFieldStyle(.roundedBorder).frame(width: 80)
                    .onSubmit { commitEdit(p.goal) }
                Button("完成") { commitEdit(p.goal) }
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(verbatim: "\(index + 1). \(p.goal.name)")
                        .font(.callout)
                        .lineLimit(1)
                    Spacer()
                    Text(verbatim: "\(JarsView.money(p.saved)) / \(JarsView.money(p.goal.amount))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Menu {
                        Button("編輯") {
                            editName = p.goal.name
                            editAmount = String(Int(p.goal.amount))
                            editing = p.goal.id
                        }
                        Button("往前移") { jars.moveGoal(p.goal.id, by: -1) }.disabled(index == 0)
                        Button("往後移") { jars.moveGoal(p.goal.id, by: 1) }.disabled(index == count - 1)
                        Divider()
                        Button("買了（從玩樂罐扣 \(JarsView.money(p.goal.amount))）") { jars.markGoalBought(p.goal.id) }
                        Button("刪除", role: .destructive) { jars.deleteGoal(p.goal.id) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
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
                .animation(.easeInOut(duration: 1.0), value: p.fraction)
            }
            .padding(.vertical, 2)
        }
    }

    private func add() {
        guard let amount = Self.amount(newAmount) else { return }
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        jars.upsertGoal(JarGoal(name: name, amount: amount))
        newName = ""
        newAmount = ""
    }

    private func commitEdit(_ goal: JarGoal) {
        var g = goal
        let name = editName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { g.name = name }
        if let a = Self.amount(editAmount) { g.amount = a }
        jars.upsertGoal(g)
        editing = nil
    }

    static func amount(_ text: String) -> Double? {
        let v = Double(text.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
        return (v ?? 0) > 0 ? v : nil
    }
}

// MARK: - 比例

private struct RatiosEditor: View {
    @State private var values: [JarKind: String]
    let onSave: (JarRatios) -> Void
    @Environment(\.dismiss) private var dismiss

    init(ratios: JarRatios, onSave: @escaping (JarRatios) -> Void) {
        var v: [JarKind: String] = [:]
        for k in JarKind.allCases { v[k] = String(Int((ratios[k] / max(ratios.total, 0.0001) * 100).rounded())) }
        _values = State(initialValue: v)
        self.onSave = onSave
    }

    private var numbers: [JarKind: Double] {
        values.compactMapValues { Double($0.trimmingCharacters(in: .whitespaces)) }
    }

    private var sum: Double { numbers.values.reduce(0, +) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("每筆收入怎麼分").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                ForEach(JarKind.allCases) { k in
                    GridRow {
                        Text(k.title).foregroundStyle(k.ink)
                        TextField("", text: Binding(get: { values[k] ?? "" }, set: { values[k] = $0 }))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 56)
                        Text(verbatim: "%")
                    }
                }
            }
            HStack {
                Text("合計 \(Int(sum.rounded()))%")
                    .font(.caption)
                    .foregroundStyle(abs(sum - 100) < 0.01 ? Color.secondary : Color.red)
                Spacer()
                Button("套用") {
                    let n = numbers
                    onSave(JarRatios(need: (n[.need] ?? 0) / 100, invest: (n[.invest] ?? 0) / 100,
                                     save: (n[.save] ?? 0) / 100, fun: (n[.fun] ?? 0) / 100))
                    dismiss()
                }
                .disabled(abs(sum - 100) > 0.01 || numbers.count < 4)
                .keyboardShortcut(.defaultAction)
            }
            Text("只影響之後的收入；已經分好的不會改。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(width: 240)
    }
}

// MARK: - 固定支出編輯

private struct FixedEditorSheet: View {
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

    private var amount: Double? {
        let v = Double(amountText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
        return (v ?? 0) > 0 ? v : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "新增固定支出" : "編輯固定支出").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("名稱")
                    TextField("例：Spotify、學貸", text: $item.name).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("金額")
                    TextField("每次扣多少", text: $amountText).textFieldStyle(.roundedBorder).frame(width: 120)
                }
                GridRow {
                    Text("多久一次")
                    Picker("", selection: $item.everyMonths) {
                        Text("每月").tag(1)
                        Text("每 2 個月").tag(2)
                        Text("每 3 個月").tag(3)
                        Text("每半年").tag(6)
                        Text("每年").tag(12)
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }
                GridRow {
                    Text("幾號扣")
                    HStack {
                        TextField("", value: $item.day, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 50)
                        Stepper("", value: $item.day, in: 1...31).labelsHidden()
                        Text("號（小月扣在月底）").font(.caption).foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text("從哪天開始")
                    DayTextField(date: $item.start)
                }
                GridRow {
                    Text("到期日")
                    HStack {
                        Toggle("有到期日", isOn: $hasEnd)
                        if hasEnd { DayTextField(date: $endDate) }
                    }
                }
                GridRow {
                    Text("從哪個罐子扣")
                    Picker("", selection: $item.jar) {
                        ForEach(JarKind.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }
            }
            HStack {
                if !isNew {
                    Button("刪除", role: .destructive) {
                        onDelete(item.id)
                        dismiss()
                    }
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("儲存") {
                    var saved = item
                    saved.amount = amount ?? 0
                    saved.day = min(max(saved.day, 1), 31)
                    saved.end = hasEnd ? endDate : nil
                    saved.name = saved.name.trimmingCharacters(in: .whitespaces)
                    onSave(saved)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(amount == nil || item.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

// MARK: - 點罐子：花一筆（必要、玩樂）／記投資（投資）／挪出去（投資、儲蓄）

private struct JarSpendPopover: View {
    let kind: JarKind
    let book: JarBook
    let categories: [String]
    let onSpend: (Double, String?, String) -> Void
    let onMove: (JarKind, Double, String) -> Void
    var onInvest: (String, Double, String, Date) -> Void = { _, _, _, _ in }
    var onSetInvestTarget: (Double?) -> Void = { _ in }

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
    @Environment(\.dismiss) private var dismiss

    /// 先列從這個罐子扣的類別，其他的放後面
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
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(Manga.title(15))
                .foregroundStyle(.primary)
            if kind == .invest {
                Picker("", selection: $mode) {
                    Text("記一筆投資").tag(Mode.invest)
                    Text("挪到別的罐子").tag(Mode.move)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            switch mode {
            case .invest: investFields
            default: spendOrMoveFields
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(mode == .move ? "挪過去" : "記下", action: commit).keyboardShortcut(.defaultAction)
            }
            if mode == .invest { investTargetSection }
        }
        .padding(14)
        .frame(width: 320)
        .onAppear {
            mode = (kind == .need || kind == .fun) ? .spend : (kind == .invest ? .invest : .move)
            if category.isEmpty { category = orderedCategories.first ?? "" }
            if let t = book.investMonthlyTarget { targetText = String(format: "%g", t) }
        }
    }

    @ViewBuilder
    private var spendOrMoveFields: some View {
        HStack(spacing: 6) {
            amountField
            TextField(mode == .spend ? "買了什麼（可省略）" : "原因（可省略）", text: $note)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commit)
        }
        if mode == .spend {
            Picker("類別", selection: $category) {
                ForEach(orderedCategories, id: \.self) { c in
                    let j = book.jar(forCategory: c)
                    Text(j == kind ? c : "\(c)（從\(j.title)罐扣）").tag(c)
                }
            }
            Text("會寫一行到今天的日記，跟 /spend 一樣。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else {
            Picker("挪到", selection: $moveTo) {
                ForEach(JarKind.allCases.filter { $0 != kind }) { Text("\($0.title)罐").tag($0) }
            }
            .frame(width: 200)
            Text(kind == .save ? "緊急時才動用；挪到必要罐就能拿去付帳。" : "要拿回來用就挪到別的罐子。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var investFields: some View {
        HStack(spacing: 6) {
            TextField("標的（例：0050）", text: $assetName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commit)
            let names = book.holdings().map(\.name)
            if !names.isEmpty {
                Menu {
                    ForEach(names, id: \.self) { n in Button(n) { assetName = n } }
                } label: { Image(systemName: "clock.arrow.circlepath") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("以前投過的標的")
            }
        }
        HStack(spacing: 6) {
            amountField
            DayTextField(date: $investDate)
        }
        TextField("備註（可省略）", text: $note)
            .textFieldStyle(.roundedBorder)
            .onSubmit(commit)
        Text("只是紀錄：不會改投資罐的水位，用來算「本月已投」和「待投入」。")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    private var investTargetSection: some View {
        let now = Date.now
        let done = book.invested(inMonthOf: now)
        let target = book.investTarget(forMonthOf: now)
        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            if let target {
                Text("本月已投 \(JarsView.money(done)) / \(JarsView.money(target))")
                    .font(.caption.monospacedDigit())
            } else {
                Text("本月已投 \(JarsView.money(done))").font(.caption.monospacedDigit())
            }
            HStack(spacing: 6) {
                Text("每月目標").font(.caption)
                TextField("跟著本月分到的錢", text: $targetText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 130)
                Button("套用") {
                    let v = Double(targetText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
                    onSetInvestTarget(v)
                }
                .font(.caption)
            }
            Text("空白＝每個月的目標就是那個月收入分到投資罐的錢。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var amountField: some View {
        TextField("金額", text: $amountText)
            .textFieldStyle(.roundedBorder)
            .frame(width: 90)
            .onSubmit(commit)
            .onChange(of: amountText) { error = nil }
    }

    private func commit() {
        let v = Double(amountText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
        guard let amount = v, amount > 0 else {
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

/// 點罐子上方的金額：直接輸入現在有多少（差額記在起始金額）、設階段目標
private struct JarAmountEditor: View {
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
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: kind.title).font(Manga.title(18)).foregroundStyle(.primary)
            VStack(alignment: .leading, spacing: 4) {
                Text("現在有多少錢").font(.subheadline.weight(.semibold))
                TextField("0", text: $amountText)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospacedDigit())
                    .frame(width: 150)
                Text("差額記在起始金額上，不算收入、不照比例分。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Divider()
            if kind == .fun {
                Text("玩樂罐的目標就是「願望」清單，照順序一個一個存。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("階段目標").font(.subheadline.weight(.semibold))
                    ForEach(stageTexts.indices, id: \.self) { i in
                        HStack(spacing: 6) {
                            Text("第 \(i + 1) 階").font(.caption).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                            TextField("金額", text: $stageTexts[i])
                                .textFieldStyle(.roundedBorder)
                                .font(.body.monospacedDigit())
                                .frame(width: 120)
                            Button {
                                stageTexts.remove(at: i)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("刪掉這一階")
                        }
                    }
                    Button {
                        stageTexts.append("")
                    } label: {
                        Label("加一階", systemImage: "plus")
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    Text("會自動由小到大排；罐子水位畫到下一階。都不填＝\(builtIn)。")
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error {
                Text(verbatim: error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("儲存") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 260)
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
        guard let value = Self.parse(amountText) else {
            error = L("金額看不懂")
            return
        }
        var stages: [Double] = []
        for t in stageTexts where !t.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let v = Self.parse(t), v > 0 else {
                error = L("階段目標要是大於 0 的數字")
                return
            }
            stages.append(v)
        }
        if abs(value - balance) >= 0.005 { onSetBalance(value) }
        if kind != .fun, Array(Set(stages)).sorted() != originalStages { onSetStages(stages) }
        dismiss()
    }

    static func parse(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "NT$", with: "")
            .trimmingCharacters(in: .whitespaces))
    }

    static func text(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }
}

// MARK: - 起始金額

private struct OpeningEditor: View {
    @State private var values: [JarKind: String]
    let onSave: ([JarKind: Double]) -> Void
    @Environment(\.dismiss) private var dismiss

    init(opening: [JarKind: Double], onSave: @escaping ([JarKind: Double]) -> Void) {
        var v: [JarKind: String] = [:]
        for k in JarKind.allCases { if let x = opening[k], x != 0 { v[k] = String(format: "%g", x) } }
        _values = State(initialValue: v)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("開始用罐子時各罐已經有的錢").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                ForEach(JarKind.allCases) { k in
                    GridRow {
                        Text(k.title).foregroundStyle(k.ink)
                        TextField("0", text: Binding(get: { values[k] ?? "" }, set: { values[k] = $0 }))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)
                    }
                }
            }
            HStack {
                Spacer()
                Button("套用") {
                    onSave(values.compactMapValues {
                        Double($0.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
                    }.filter { $0.value != 0 })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            Text("不是收入、不會照比例分；直接加在那個罐子上。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(width: 240)
    }
}

// MARK: - 第一次用

private struct JarsOnboarding: View {
    let onStart: ([JarKind: Double]) -> Void
    @State private var opening: [JarKind: String] = [:]

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 18) {
                ForEach(JarKind.allCases) { k in
                    JarGraphic(kind: k, level: 0.35, size: CGSize(width: 80, height: 126))
                }
            }
            Text("先存後花：每筆收入一進來就分進四個罐子")
                .font(Manga.title(20))
            Text("必要 50%、投資 20%、儲蓄 15%、玩樂 15%（之後可以改）。投資和儲蓄一入帳就算搬走；固定支出每月從必要罐扣；玩樂罐的錢依序存你的願望。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            VStack(alignment: .leading, spacing: 6) {
                Text("各罐現在已經有多少錢？（沒有就留空）").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(JarKind.allCases) { k in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(k.title).font(.caption).foregroundStyle(k.ink)
                            TextField("0", text: Binding(get: { opening[k] ?? "" }, set: { opening[k] = $0 }))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 100)
                        }
                    }
                }
            }
            Button("開始用罐子") {
                onStart(opening.compactMapValues {
                    Double($0.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
                })
            }
            .keyboardShortcut(.defaultAction)
            .controlSize(.large)
            Text("資料會存在 .hub/jars.json；日記裡的 @spend 從今天起依類別從罐子扣（娛樂 → 玩樂罐，其他 → 必要罐）。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
