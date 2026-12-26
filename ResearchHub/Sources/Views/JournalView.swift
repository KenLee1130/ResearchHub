#if os(macOS)
import SwiftUI
import HubEditor
import HubStore
import HubCore
import AppKit
import UniformTypeIdentifiers

/// 日記分頁：月／週／日三種檢視，按一個就跳到那個。
///   • 月、週：左邊「要排的事」、右邊行事曆（`PlanBoardView`），日記不開在編輯器裡，改日記直接寫檔。
///   • 日：上面一條本週的日期，下面左邊時間軸、右邊日記編輯器。
/// 日記檔存於 Journal/yyyy/MM/yyyy-MM-dd.md，首次輸入內容時自動建檔。
///
/// 換檢視、換天一律走 `show(_:day:)`：離開的那天先收尾（對齊行事曆、存檔），新的那天先播種再打開。
struct JournalView: View {
    enum Page: String, CaseIterable, Identifiable {
        case month, week, day
        var id: String { rawValue }
        /// 「月／週／日」；key 不直接用「月」，那個字在別處翻成 months
        var label: LocalizedStringKey {
            switch self {
            case .month: "journal.page.month"
            case .week: "journal.page.week"
            case .day: "journal.page.day"
            }
        }
    }

    @Environment(FileSystemStore.self) private var store
    @Environment(EventStore.self) private var eventStore
    @Environment(GeneralTodoStore.self) private var generalStore
    @Environment(PomodoroModel.self) private var pomodoro
    @Environment(\.locale) private var locale

    @AppStorage("journal.page") private var savedPage = Page.week.rawValue
    @State private var page = Page.week
    /// 日檢視打開的那天；月、週檢視顯示它所在的月／週
    @State private var selectedDay: Date = Calendar.current.startOfDay(for: .now)
    @State private var mode: EditorMode = .blocks
    @State private var editor = EditorHandle()
    @State private var commands = ClosureCommandHandler()
    /// 日記欄的 NSView：尋找列貼在它右上角（換天時編輯器會重建，不能拿編輯器當錨點）
    @State private var journalPaneView: NSView?
    /// 在月、週檢視按了 ⌘F：等日記欄出現就打開尋找列
    @State private var findWhenReady = false
    /// 每天更新過的筆記名稱
    @State private var noteUpdates: [Date: [String]] = [:]
    /// 事件編輯 sheet
    @State private var eventSheet: EventSheetConfig?
    /// 月／週檢視的「復原」
    @State private var history = UndoHistory()
    /// 日記檔變動的計數：讓月曆、時間軸上的狀態（勾掉的規劃待辦）跟著更新
    @State private var journalRevision = 0
    /// 編輯器裡「還沒存檔」的日記文字（打勾當下就有），給時間軸與時間條用，不等 0.8 秒的自動存檔
    @State private var liveJournal: (day: Date, text: String)?
    /// 日記 → 行事曆對齊（JournalEventSync）：這次打開這天以來，跟日記某一行對上過的事件。
    /// 只有它們會被改名或（離開這天時）刪除——跟日記無關的事件不碰。
    @State private var syncLinks: Set<UUID> = []
    /// 對上的那幾行底下現在寫了什麼：折疊內容在日記裡被改了，事件的備註才跟著改
    @State private var syncDetails: [UUID: String] = [:]
    /// 過去的日子：打開時就已經在的時段行。沒被動過就不建事件、不改時間。
    @State private var syncUntouched: Set<String> = []
    /// 打字停下來一會兒才對齊，免得每個字都改一次事件
    @State private var syncTask: Task<Void, Never>?
    /// /list 任務總覽（開著時暫時卸下編輯器：先存檔，讓總覽能安全改檔案）
    @State private var showTaskManager = false
    /// 回顧頁（5.2）：開著時佔用編輯器的位置
    @State private var showReview = false

    struct EventSheetConfig: Identifiable {
        let id = UUID()
        var draft: CalendarEvent
        var isNew: Bool
    }

    @AppStorage("settings.language") private var language = AppLanguage.system.rawValue
    private let calendar = Calendar.current
    private var planItems: PlanItemStore { AppContainer.shared.planItems }

    /// 目前 App 語系對應的 Locale（供日曆星期/月份/日期文字跟著語言切換）。
    private var appLocale: Locale {
        AppLanguage(rawValue: language)?.locale ?? .autoupdatingCurrent
    }

    var body: some View {
        Group {
            if store.rootURL == nil {
                Text("請先在「筆記」分頁選擇根資料夾")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    pageHeader
                    if page != .day { Divider() }
                    switch page {
                    case .month, .week: board
                    case .day: dayPage
                    }
                }
            }
        }
        .navigationTitle("日記")
        .onAppear(perform: open)
        .onDisappear(perform: leaveDay)
        .onChange(of: store.pendingJournalDate) { consumePendingDate() }
        // 編輯器卸下（任務總覽／回顧）期間檔案可能被別處改：別再用卸下前那份即時文字
        .onChange(of: showTaskManager) { leaveDay(); journalRevision += 1 }
        .onChange(of: showReview) { leaveDay(); journalRevision += 1 }
        // 手機寫的日記同步進來、這台直接改了日記檔 → 各檢視跟著更新
        .onReceive(AppContainer.shared.librarySync.changes) { change in
            if change.affects(store.journalURL) { journalRevision += 1 }
            if change.affects(store.notesURL) { noteUpdates = scanNoteUpdates() }
        }
        .sheet(item: $eventSheet) { config in
            EventEditorSheet(draft: config.draft, isNew: config.isNew,
                             saveLine: { saveLine(from: config.draft, to: $0) }, unscheduleLine: unscheduleLine,
                             plan: config.isNew ? nil : planControls(for: config.draft))
        }
        .pageCommands(commands) { cmd in
            guard cmd == .find else { return false }
            // 尋找列貼在日記欄上：從月、週檢視按就先切到日檢視，那一欄出現時再開
            guard page == .day else {
                findWhenReady = true
                show(.day)
                return true
            }
            return showFinder()
        }
        .sheet(isPresented: $showTaskManager) {
            TaskManagerSheet()
        }
    }

    /// ⌘F：時間軸模式——跨所有日記找，上下鍵在天與天之間跳（第 4 節）
    private func showFinder() -> Bool {
        guard let anchor = journalPaneView ?? editor.findTarget() else { return false }
        let engine = JournalTimelineFindEngine(
            root: store.rootURL,
            jump: { day in
                show(.day, day: day)
                showReview = false
            },
            innerTarget: { editor.findTarget() },
            isReflective: { [journal = store.journalURL, meta = generalStore.journalMeta] day in
                guard let url = LibraryScan.journalURL(for: day, journal: journal) else { return false }
                return LibraryScan.journalKind(url: url, day: day, meta: meta) == .reflective
            })
        AppContainer.shared.pageFinder.show(in: anchor, engine: engine)
        return true
    }

    private func journalPaneAppeared(_ view: NSView) {
        journalPaneView = view
        guard findWhenReady else { return }
        findWhenReady = false
        DispatchQueue.main.async { _ = showFinder() }   // 等它進視窗
    }

    // MARK: - 換檢視、換天

    /// 切到某個檢視、某一天。`day` 省略 = 留在目前這天。
    private func show(_ newPage: Page, day: Date? = nil) {
        let newDay = calendar.startOfDay(for: day ?? selectedDay)
        guard newPage != page || newDay != selectedDay else { return }
        if page == .day { leaveDay() }
        if newPage == .day { history.clear() }
        // 播種要在編輯器打開檔案之前，免得跟自動存檔打架
        if newPage == .day { seedBeforeShowing(newDay) }
        page = newPage
        savedPage = newPage.rawValue
        selectedDay = newDay
        if newPage == .day { beginJournalSync(for: newDay) }
    }

    /// 進日記分頁
    private func open() {
        noteUpdates = scanNoteUpdates()
        page = Page(rawValue: savedPage) ?? .week
        consumePendingDate()
        if page == .day { beginJournalSync(for: selectedDay) }
    }

    /// 日記要從編輯器卸下了：最後對齊一次行事曆，把還沒存的寫出去。
    private func leaveDay() {
        guard page == .day else { return }
        finishJournalSync(for: selectedDay)
        editor.saveNow?()
        liveJournal = nil
    }

    /// ‹ › 一次走一個月／一週／一天
    private func shift(_ delta: Int) {
        let unit: Calendar.Component = switch page {
        case .month: .month
        case .week: .weekOfYear
        case .day: .day
        }
        guard let day = calendar.date(byAdding: unit, value: delta, to: selectedDay) else { return }
        show(page, day: day)
    }

    // MARK: - 最上面一列

    private var pageHeader: some View {
        HStack(spacing: 12) {
            Picker("檢視", selection: Binding(get: { page }, set: { show($0) })) {
                ForEach(Page.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            HStack(spacing: 2) {
                stepButton("chevron.left", help: "往前（⌘⌥←）") { shift(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("今天") { show(page, day: .now) }
                stepButton("chevron.right", help: "往後（⌘⌥→）") { shift(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            }

            Text(verbatim: pageTitle).font(.headline).lineLimit(1)
            Spacer(minLength: 8)

            if page != .day {
                Button("復原", action: undo)
                    .disabled(history.isEmpty)
                    .keyboardShortcut("z", modifiers: .command)
                    .help("取消上一個動作（⌘Z）")
            }
            moreMenu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// ⌘Z 時游標正在輸入框裡，就復原剛打的字
    private func undo() {
        if NSApp.currentEvent?.type == .keyDown,
           let field = NSApp.keyWindow?.firstResponder as? NSTextView, field.undoManager?.canUndo == true {
            field.undoManager?.undo()
        } else {
            history.undo()
        }
    }

    private func stepButton(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).padding(6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
    }

    private var pageTitle: String {
        switch page {
        case .month: return JournalFormat.string(selectedDay, template: "yMMMM", locale: appLocale)
        case .week:
            let week = calendar.sundayWeek(containing: selectedDay)
            guard let first = week.first, let last = week.last else { return "" }
            return "\(JournalFormat.monthDay(first)) – \(JournalFormat.monthDay(last))"
        case .day: return JournalFormat.string(selectedDay, template: "MMMMdEEEE", locale: appLocale)
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("規劃一個目標…") {
                AppContainer.shared.planWindow.show(
                    draft: PlanDraft.initial(near: selectedDay, tag: eventStore.tags.first),
                    eventStore: eventStore, store: store, pomodoro: pomodoro,
                    locale: locale, over: NSApp.keyWindow)
            }
            Button("任務總覽") { showTaskManager = true }
            Button("回顧") { show(.day); showReview = true }
            Divider()
            Button("匯出全部事件（.ics）…", action: exportICS)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多")
    }

    // MARK: - 月、週

    private var board: some View {
        PlanBoardView(
            scale: page == .month ? .month : .week,
            day: Binding(get: { selectedDay }, set: { show(page, day: $0) }),
            actions: boardActions, revision: journalRevision, notes: noteUpdates, locale: appLocale,
            onOpenEvent: openEvent,
            onOpenDay: { show(.day, day: $0) })
    }

    private var boardActions: PlanBoardActions {
        PlanBoardActions(events: eventStore, store: store, items: planItems, history: history, editJournal: editJournal)
    }

    /// 改某天的日記：正開在編輯器裡就換編輯器的文字（不跟它的自動存檔搶檔案），否則直接寫檔。
    private func editJournal(_ day: Date, _ edit: (String) -> String?) {
        if let live = liveJournal, calendar.isDate(live.day, inSameDayAs: day), let replaceText = editor.replaceText {
            if let updated = edit(live.text), updated != live.text { replaceText(updated) }
        } else {
            store.rewriteJournal(on: day, edit)   // 寫完會發 librarySync.changes，上面收到就更新
        }
    }

    /// 打開行程視窗；「內容」放的是日記那一行底下現在的內容
    private func openEvent(_ event: CalendarEvent) {
        var draft = event
        if let live = liveJournal, calendar.isDate(live.day, inSameDayAs: event.start) {
            draft.notes = FileSystemStore.editableNotes(of: event, in: live.text)
        } else {
            draft.notes = store.editableNotes(of: event)
        }
        eventSheet = EventSheetConfig(draft: draft, isNew: false)
    }

    /// 行程視窗按了儲存 → 日記那一行。那天正開在編輯器裡就改編輯器的文字（跟 scheduleTodo 同理）。
    private func saveLine(from old: CalendarEvent, to new: CalendarEvent) {
        if let live = liveJournal, calendar.isDate(live.day, inSameDayAs: old.start),
           calendar.isDate(old.start, inSameDayAs: new.start), let replaceText = editor.replaceText {
            if let updated = FileSystemStore.applyingEventEdit(from: old, to: new, in: live.text) { replaceText(updated) }
            return
        }
        store.saveEventEdit(from: old, to: new)
    }

    /// 編輯視窗裡「做完了／退回清單／換圖示」要用的東西
    private func planControls(for event: CalendarEvent) -> EventEditorSheet.PlanControls {
        let style = sessionStyle(of: event, digest: digest(of: event))
        let session = BoardSession(event: event, style: style, isReturned: planItems.file.returned.contains(event.id))
        let actions = boardActions
        return .init(
            style: style,
            chosenIcon: planItems.file.chosenIcon(for: event),
            setIcon: { [planItems] in planItems.setIcon($0, itemID: event.planID, name: style.name) },
            setDone: { actions.setDone(event, $0) },
            returnToList: actions.canReturn(session) && !session.isReturned ? { actions.returnToList([session]) } : nil)
    }

    private func digest(of event: CalendarEvent) -> JournalDayDigest {
        if let live = liveJournal, calendar.isDate(live.day, inSameDayAs: event.start) {
            return JournalDayDigest(text: live.text)
        }
        return store.dayDigest(on: event.start)
    }

    private func sessionStyle(of event: CalendarEvent, digest: JournalDayDigest) -> SessionStyle {
        SessionStyle(event: event, status: digest.status(of: event, now: .now),
                     focus: SessionStyle.focus(of: event, digest: digest, pomodoro: pomodoro, now: .now),
                     items: planItems.file, tag: eventStore.tag(for: event.tagID))
    }

    // MARK: - 日

    private var dayPage: some View {
        VStack(spacing: 0) {
            WeekStripView(days: stripDays, selected: selectedDay, locale: appLocale) { show(.day, day: $0) }
            Divider()
            // 分隔線跟筆記／論文一樣用 PersistentSplitView：記得位置、好抓
            PersistentSplitView(autosaveName: "JournalDayPanes", panes: [
                .init(id: "timeline", minWidth: DayTimelineView.minWidth, initialWidth: 380,
                      holdingPriority: .init(260), content: hosted(timelinePane)),
                .init(id: "journal", minWidth: 360,
                      content: hosted(journalPane.background(ViewProbe(onView: journalPaneAppeared)))),
            ])
        }
    }

    private var stripDays: [WeekStripView.Day] {
        _ = journalRevision   // 日記變了要重算剩幾件
        return calendar.sundayWeek(containing: selectedDay).map { date in
            let todos = calendar.isDate(date, inSameDayAs: selectedDay)
                ? JournalDayDigest(dayTodoLines) : store.dayDigest(on: date)
            let planned = eventStore.events(on: date).filter { !$0.isAllDay }
                .reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
            return .init(date: date, plannedMinutes: planned, openTodos: todos.looseTodos.count(where: { !$0.done }))
        }
    }

    /// 分隔視圖的子畫面是各自的 NSHostingView，環境要自己再注入一次
    private func hosted<V: View>(_ view: V) -> AnyView {
        AnyView(view
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(store)
            .environment(eventStore)
            .environment(generalStore)
            .environment(pomodoro)
            .environment(\.locale, locale))
    }

    /// 當天的時間軸：事件色塊、番茄藤、空檔；日記裡還沒排時段的待辦可拖進來排。
    private var timelinePane: some View {
        let todos = dayTodoLines
        let digest = JournalDayDigest(todos)
        return DayTimelineView(
            day: selectedDay,
            events: eventStore.events(on: selectedDay),
            todoLines: todos,
            style: { sessionStyle(of: $0, digest: digest) },
            onOpen: openEvent,
            onSchedule: scheduleTodo,
            onRetime: retimeEvent)
    }

    /// 時間軸上拖色塊改了時段：事件改時間，日記裡對應的規劃行跟著改（不然日記 → 行事曆的對齊會把它拉回去）。
    /// 那天正開在編輯器裡就改編輯器文字，跟 scheduleTodo 同理不跟它的存檔搶檔案。
    /// 重複事件跟編輯器一樣：改的是整個系列每天的時刻。
    private func retimeEvent(_ occurrence: CalendarEvent, start: Date, end: Date) {
        guard let old = eventStore.events.first(where: { $0.id == occurrence.id }) else { return }
        var draft = occurrence
        draft.start = start
        draft.end = end
        let fixed = eventStore.applyingSeriesDates(draft)
        eventStore.update(fixed)
        guard old.repeatRule == nil else { return }
        if let live = liveJournal, calendar.isDate(live.day, inSameDayAs: start),
           let replaceText = editor.replaceText {
            if let updated = FileSystemStore.retimingPlannedLine(from: old, to: fixed, in: live.text) {
                replaceText(updated)
            }
            return
        }
        store.syncPlannedLine(from: old, to: fixed)
    }

    /// 選中那天日記的待辦行：正在編輯的那天用編輯器裡的文字（零延遲），其他天讀檔。
    private var dayTodoLines: [TodoLine] {
        _ = journalRevision   // 日記存檔就重算
        if let live = liveJournal, calendar.isDate(live.day, inSameDayAs: selectedDay) {
            return LibraryIndex.parse(live.text)
        }
        guard let url = journalURL(for: selectedDay) else { return [] }
        return LibraryIndex.shared.todoLines(in: url) ?? []
    }

    /// 待辦拖到時間軸：建事件（長度用 @est，沒有就 1 小時、不跨過午夜），
    /// 日記那一行搬進檔首規劃段換成「HH:MM–HH:MM …」格式，跟「規劃」寫進日記的規則一致。
    ///
    /// 那天正開在編輯器裡（平常都是）：直接改編輯器的文字，由它自己的自動存檔寫出去。
    /// 以前是「叫編輯器存檔 → store 立刻讀檔改寫」，但編輯器的存檔是非同步的，晚一步落地就把
    /// store 寫的蓋掉：事件建了、待辦卻還留在「還沒排時段」，再拖一次就多一個重複的事件。
    /// 那一行找不到（剛被改掉）就不建事件。
    private func scheduleTodo(_ todo: TodoLine, at start: Date) {
        // 母項整組排：自己的 @est，沒有就子項加總
        let minutes = TodoTree.estimatedMinutes(of: todo, in: dayTodoLines)
        let dayStart = calendar.startOfDay(for: selectedDay)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
        let end = min(start.addingTimeInterval(Double(minutes) * 60), dayEnd)
        guard end > start else { return }
        let event = CalendarEvent(title: todo.meta.cleanText, isAllDay: false,
                                  start: start, end: end, tagID: eventStore.tags.first?.id)

        if let live = liveJournal, calendar.isDate(live.day, inSameDayAs: selectedDay),
           let replaceText = editor.replaceText {
            guard let updated = FileSystemStore.schedulingTodo(todo, as: event, in: live.text) else { return }
            eventStore.add(event)
            replaceText(updated)   // onTextChanged 會更新 liveJournal 與 journalRevision
            return
        }
        // 編輯器沒掛著（任務總覽／回顧佔著位置，卸下前已存檔）：store 直接改檔
        guard store.scheduleTodo(todo, as: event, on: selectedDay) else { return }
        eventStore.add(event)
        journalRevision += 1
    }

    // MARK: - 日記 → 行事曆

    /// 打開一天：從檔案對齊一次。今天與之後的日子，帶時段卻沒有事件的行會建事件、時間不同的改時間；
    /// 過去的日子只記下「哪些行本來就在」，之後被動過的行才同步（翻舊日記不會把當時刪掉的事件變回來）。
    private func beginJournalSync(for day: Date) {
        syncTask?.cancel()
        syncLinks = []
        syncDetails = [:]
        let text = journalURL(for: day).flatMap { FileSystemStore.safeRead($0) } ?? ""
        let isPast = calendar.startOfDay(for: day) < calendar.startOfDay(for: .now)
        syncUntouched = isPast ? Set(JournalEventSync.timedLines(in: text).map(\.key)) : []
        applyJournalSync(day: day, text: text, removeOrphans: false)
    }

    /// 編輯器的文字變了（打字、勾選、外部同步進來）：停 0.8 秒後對齊。不刪事件——
    /// 時間改到一半時那一行暫時不是合法時段，這時刪掉事件會連它的標籤、備註一起丟。
    private func scheduleJournalSync() {
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let live = liveJournal,
                  calendar.isDate(live.day, inSameDayAs: selectedDay) else { return }
            applyJournalSync(day: live.day, text: live.text, removeOrphans: false)
        }
    }

    /// 離開這一天（換天、開任務總覽／回顧、離開日記分頁）：用編輯器最後的文字再對齊一次，
    /// 這次把「對上過、現在日記裡已經沒有那一行」的事件刪掉（行被刪了，或時段被拿掉）。
    /// 文字整份是空的就不刪——那比較像還沒載入，不像使用者把整天清空。
    private func finishJournalSync(for day: Date) {
        syncTask?.cancel()
        guard let live = liveJournal, calendar.isDate(live.day, inSameDayAs: day),
              !live.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        applyJournalSync(day: day, text: live.text, removeOrphans: true)
    }

    private func applyJournalSync(day: Date, text: String, removeOrphans: Bool) {
        let result = JournalEventSync.plan(
            day: day, text: text, events: eventStore.events, linked: syncLinks,
            untouched: syncUntouched, removeOrphans: removeOrphans, calendar: calendar)
        for op in result.ops {
            switch op {
            case .create(var event):
                if event.tagID == nil { event.tagID = eventStore.tags.first?.id }
                // 日記裡打的「16:00-18:00 proposal」：清單上有這件事就算進它的時數
                if let item = planItems.file.item(matching: event.title) {
                    event.planID = item.id
                    event.planTitle = item.title
                }
                eventStore.add(event)
            case .retime(let id, let start, let end):
                guard var event = eventStore.events.first(where: { $0.id == id }) else { continue }
                event.start = start
                event.end = end
                eventStore.update(event)
            case .rename(let id, let title):
                guard var event = eventStore.events.first(where: { $0.id == id }) else { continue }
                event.title = title
                eventStore.update(event)
            case .delete(let id):
                guard let event = eventStore.events.first(where: { $0.id == id }) else { continue }
                eventStore.delete(event)
            case .skipOccurrence(let id, let day):
                guard var event = eventStore.events.first(where: { $0.id == id }),
                      var rule = event.repeatRule, !rule.skips(day, calendar: calendar) else { continue }
                rule.skip.append(day)
                event.repeatRule = rule
                eventStore.update(event)
            }
        }
        syncLinks = result.linked

        let linked = eventStore.events.filter { result.linked.contains($0.id) }
        let details = JournalEventSync.detailChanges(in: text, events: linked, seen: syncDetails)
        for var event in linked {
            guard let notes = details.notes[event.id] else { continue }
            event.notes = notes
            eventStore.update(event)
        }
        syncDetails = details.seen
    }

    /// 事件被刪掉 → 日記那一行拿掉時段（不然上面的對齊會把事件建回來）。
    /// 那天正開在編輯器裡就改編輯器的文字（跟 scheduleTodo 同理，不跟它的存檔搶檔案）。
    private func unscheduleLine(for event: CalendarEvent) {
        if !event.isAllDay, event.repeatRule == nil,
           let live = liveJournal, calendar.isDate(live.day, inSameDayAs: event.start),
           let replaceText = editor.replaceText {
            if let updated = JournalEventSync.unscheduling(event, in: live.text) { replaceText(updated) }
            return
        }
        store.unscheduleLine(for: event)
    }

    // MARK: - Journal pane

    private var journalPane: some View {
        VStack(spacing: 0) {
            // 放得下：時間收支整組跟標題同一列；放不下：折到第二列靠右
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    journalHeaderLeading
                    Spacer(minLength: 12)
                    timeBudgetBar
                    reviewToggle
                    EditorModePicker(mode: $mode, available: [.blocks, .source])
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        journalHeaderLeading
                        Spacer(minLength: 12)
                        reviewToggle
                        EditorModePicker(mode: $mode, available: [.blocks, .source])
                    }
                    HStack {
                        Spacer()
                        timeBudgetBar
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider()

            if showTaskManager {
                // 總覽開著：編輯器卸下（onDisappear 會先存檔），總覽可安全改日記檔
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if showReview {
                JournalReviewView(
                    onOpenDay: { day in
                        showReview = false
                        show(.day, day: day)
                    },
                    onClose: { showReview = false })
            } else if let url = journalURL(for: selectedDay) {
                EditorCore(
                    fileURL: url, mode: $mode,
                    onSaved: { journalRevision += 1 },   // 存檔後其他讀檔的地方（首頁等）也跟上
                    onTextChanged: { [day = selectedDay] text in
                        guard page == .day, day == selectedDay else { return }   // 換天後晚到的
                        liveJournal = (day, text)
                        journalRevision += 1
                        scheduleJournalSync()
                    },
                    quickCmdBar: true,
                    onJournalCommand: handleQuickAction,
                    handle: editor)
                    .id(url)
            }
        }
    }

    /// 回顧頁開關（往年的今天、每月心得精選、心情時間軸）
    private var reviewToggle: some View {
        Button {
            showReview.toggle()
        } label: {
            Label("回顧", systemImage: "clock.arrow.circlepath")
                .labelStyle(.iconOnly)
                .foregroundStyle(showReview ? Color.accentColor : .secondary)
        }
        .buttonStyle(.plain)
        .help(showReview ? "回到日記" : "回顧：往年的今天、每月心得、心情時間軸（/review）")
    }

    /// 標題列左半：這天更新過的筆記（日期與切換在最上面那一列）
    @ViewBuilder private var journalHeaderLeading: some View {
        if let names = noteUpdates[selectedDay] {
            Text("當日筆記更新：\(names.joined(separator: "、"))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: 260, alignment: .leading)
        }
    }

    // MARK: - 今日時間收支（標題列右側）

    private struct DayBudget {
        var estTotal = 0        // 全部待辦 @est 加總（分）
        var estRemaining = 0    // 未打勾的 @est 加總（分）
        var ranMinutes = 0      // 今天蕃茄鐘實際跑的分鐘
        var leftMinutes = 0     // 現在到午夜（分）
    }

    /// 只在「今天」且日記裡有帶 @est 的待辦時顯示。
    /// 打勾一項 → estRemaining 立刻少掉那項的估時，可對照番茄鐘實跑。
    @ViewBuilder private var timeBudgetBar: some View {
        // 日記存檔（journalRevision 變）就重建，不用等每分鐘的定時重繪
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let _ = journalRevision
            if let b = todayBudget() {
                let h = { (m: Int) in Int((Double(m) / 60).rounded()) }
                let overloaded = b.estRemaining > b.leftMinutes
                let total = max(1, b.ranMinutes + max(b.leftMinutes, b.estRemaining))
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        TomatoMark()
                        Text("\(h(b.ranMinutes))h ・ 還需 \(h(b.estRemaining))h / 剩 \(h(b.leftMinutes))h")
                    }
                    .font(.caption)
                    .foregroundStyle(overloaded ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .fixedSize()
                    Capsule()
                        .fill(.quaternary)
                        .frame(width: 150, height: 8)
                        .overlay(alignment: .leading) {
                            HStack(spacing: 0) {
                                Rectangle()
                                    .fill(.green)
                                    .frame(width: 150 * CGFloat(b.ranMinutes) / CGFloat(total))
                                Rectangle()
                                    .fill(overloaded ? Color.red : .orange)
                                    .frame(width: 150 * CGFloat(min(b.estRemaining, total - b.ranMinutes)) / CGFloat(total))
                            }
                            .clipShape(Capsule())
                        }
                }
                .help("總需 \(h(b.estTotal))h・已完成 \(h(b.estTotal - b.estRemaining))h・已跑 \(h(b.ranMinutes))h・緩衝 \(h(b.leftMinutes - b.estRemaining))h")
            }
        }
    }

    /// 讀檔＋解析 @est 的快取（key = 路徑＋修改時間）。timeBudgetBar 是定時重繪的，
    /// 每次都同步讀 iCloud 檔案會在打字時卡主執行緒。
    @MainActor private static var estCache: (key: String, total: Int, remaining: Int)?

    /// 從日記檔算出 @est 總量與未完成量；檔案沒變就用快取。
    private func estMinutes(in url: URL) -> (total: Int, remaining: Int)? {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate)?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(mtime)"
        if let c = Self.estCache, c.key == key {
            return c.total > 0 ? (c.total, c.remaining) : nil
        }
        guard let content = FileSystemStore.safeRead(url) else { return nil }
        let result = Self.estMinutes(parsing: content)
        Self.estCache = (key, result?.total ?? 0, result?.remaining ?? 0)
        return result
    }

    /// 編輯器裡的文字直接算（不經快取）。
    private func estMinutes(inText text: String) -> (total: Int, remaining: Int)? {
        Self.estMinutes(parsing: text)
    }

    private static func estMinutes(parsing content: String) -> (total: Int, remaining: Int)? {
        var total = 0, remaining = 0
        for line in content.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let done: Bool
            if trimmed.hasPrefix("- [ ]") { done = false }
            else if trimmed.lowercased().hasPrefix("- [x]") { done = true }
            else { continue }
            let text = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            guard let est = TodoMeta.parse(text).estMinutes else { continue }
            total += est
            if !done { remaining += est }
        }
        return total > 0 ? (total, remaining) : nil
    }

    private func todayBudget() -> DayBudget? {
        guard calendar.isDateInToday(selectedDay),
              let url = journalURL(for: selectedDay),
              let est = (liveJournal.flatMap { calendar.isDateInToday($0.day) ? estMinutes(inText: $0.text) : nil }
                         ?? estMinutes(in: url))
        else { return nil }
        var b = DayBudget()
        b.estTotal = est.total
        b.estRemaining = est.remaining
        b.ranMinutes = pomodoro.sessions
            .filter { calendar.isDateInToday($0.date) }
            .reduce(0) { $0 + $1.minutes }
        let midnight = calendar.startOfDay(for: .now).addingTimeInterval(86_400)
        b.leftMinutes = max(0, Int(midnight.timeIntervalSinceNow / 60))
        return b
    }

    // MARK: - 底部命令列的日記層級動作（/go /list）

    private func handleQuickAction(_ action: JournalQuickAction) -> Bool {
        switch action {
        case .list:
            showTaskManager = true
            return true
        case .review:
            showReview = true
            return true
        case .go(let arg):
            guard let day = parseGoTarget(arg) else { return false }
            show(.day, day: day)
            return true
        }
    }

    /// /go 的目標：空/today/今天、tomorrow/明天、yesterday/昨天、±n（相對目前顯示的那天）、
    /// M/d 或 yyyy-M-d（與 @due 同格式）。
    private func parseGoTarget(_ s: String) -> Date? {
        let t = s.lowercased()
        if t.isEmpty || t == "today" || t == "今天" { return .now }
        if t == "tomorrow" || t == "明天" {
            return calendar.date(byAdding: .day, value: 1, to: .now)
        }
        if t == "yesterday" || t == "昨天" {
            return calendar.date(byAdding: .day, value: -1, to: .now)
        }
        if t.range(of: #"^[+-]\d+$"#, options: .regularExpression) != nil, let n = Int(t) {
            return calendar.date(byAdding: .day, value: n, to: selectedDay)
        }
        return TodoMeta.parseDate(s, calendar: calendar)
    }

    // MARK: - 打開某一天

    /// 消化 researchhub://journal?date=… 的跳轉請求。
    private func consumePendingDate() {
        guard let date = store.pendingJournalDate else { return }
        store.pendingJournalDate = nil
        show(.day, day: date)
    }

    /// 開某一天的日記之前，先把該天該出現的 @due/@every 副本補齊
    /// （今天以後才播；一定要在編輯器換檔前呼叫，避免和 autosave 打架）。
    private func seedBeforeShowing(_ date: Date) {
        store.seedTodos(
            for: date,
            generalTexts: generalStore.todos.filter { !$0.done }.map(\.text))
    }

    /// 匯出全部事件為 .ics 檔。
    private func exportICS() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "ics") ?? .data]
        panel.nameFieldStringValue = "ResearchHub.ics"
        let ics = eventStore.icsString()
        FilePanel.present(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            try? ics.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func journalURL(for date: Date) -> URL? {
        guard let base = store.journalURL else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let name = f.string(from: date)
        let comps = calendar.dateComponents([.year, .month], from: date)
        let y = String(format: "%04d", comps.year ?? 0)
        let m = String(format: "%02d", comps.month ?? 0)
        return base
            .appendingPathComponent(y, isDirectory: true)
            .appendingPathComponent(m, isDirectory: true)
            .appendingPathComponent("\(name).md")
    }

    /// 每天更新過的筆記名稱（照檔案修改時間）
    private func scanNoteUpdates() -> [Date: [String]] {
        guard let notes = store.notesURL,
              let files = FileManager.default.enumerator(
                at: notes, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        else { return [:] }
        var result: [Date: [String]] = [:]
        for case let url as URL in files {
            guard url.pathExtension.lowercased() == "md",
                  url.deletingLastPathComponent().lastPathComponent != "assets",
                  let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { continue }
            result[calendar.startOfDay(for: modified), default: []].append(url.deletingPathExtension().lastPathComponent)
        }
        return result
    }
}
#endif
