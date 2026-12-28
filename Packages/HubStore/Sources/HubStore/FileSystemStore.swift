import Foundation
import OSLog
import HubCore
import Observation
import Combine

/// 管理 Research Hub 的根資料夾與目前瀏覽位置。
/// 筆記就是磁碟上的真實檔案：資料夾 = 目錄、筆記 = .md 檔。
@MainActor
@Observable
public final class FileSystemStore {
    // 這三個值型別搬到 HubStore 成頂層型別；留 typealias 讓既有呼叫處不用改
    public typealias TreeNode = LibraryTreeNode
    public typealias TodoItem = LibraryTodoItem

    public private(set) var rootURL: URL?
    /// 上次存的根資料夾書籤解析不出來（資料夾被刪、搬走或書籤壞了）：
    /// 選資料夾的畫面要說清楚是「授權失效、重選同一個就好」，而不是當成第一次開 app。
    public private(set) var rootRestoreFailed = false
    /// 從 Notes/ 開始的導航堆疊，最後一個是目前所在目錄。
    public private(set) var stack: [URL] = []
    public private(set) var items: [FileItem] = []
    public var errorMessage: String?

    // 跨分頁導航與全域搜尋
    public var requestedTab: AppTab?
    public var pendingOpenNote: URL?
    /// 全 app 搜尋點了某篇論文：論文頁出現時選它、然後清空
    public var requestedPaperKey: String?
    /// researchhub://journal?date=… 要求開啟的日記日（JournalView 消化後清空）
    public var pendingJournalDate: Date?

    private static let bookmarkKey = "researchHub.rootBookmark"
    private let fm = FileManager.default
    private var libraryObserver: AnyCancellable?
    /// [[筆記]] 引用索引：根資料夾換了要告訴它（由 composition root 注入）
    private let noteLinks: NoteLinkIndex

    private let librarySync: LibrarySync

    public init(noteLinks: NoteLinkIndex, librarySync: LibrarySync) {
        self.librarySync = librarySync
        self.noteLinks = noteLinks
        restoreRoot()
        // 另一台裝置新增／改名／刪除筆記 → 目前資料夾的清單要跟著變
        libraryObserver = librarySync.changes
            .receive(on: RunLoop.main)
            .sink { [weak self] change in
                guard let self, change.affectsNoteListing(notes: self.notesURL) else { return }
                self.refresh()
            }
    }

    // MARK: - Root folder

    public var notesURL: URL? {
        rootURL?.appendingPathComponent("Notes", isDirectory: true)
    }

    public var journalURL: URL? {
        rootURL?.appendingPathComponent("Journal", isDirectory: true)
    }

    public var currentURL: URL? { stack.last }

    /// 麵包屑：相對於 root 的路徑名稱。
    public var breadcrumb: [(name: String, index: Int)] {
        stack.enumerated().map { (i, url) in (url.lastPathComponent, i) }
    }

    public func setRoot(_ url: URL) {
        _ = url.startAccessingSecurityScopedResource()
        // 測試 host 就是正式 app（同一個 bundle id、同一份 UserDefaults）：
        // 測試裡的暫存資料夾絕不能寫成書籤，否則使用者下次開 app 會找不到自己的資料夾。
        guard !Self.isRunningTests else { adopt(root: url); return }
        do {
            let data = try RootBookmark.Resolver.system.mint(url)
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        } catch {
            errorMessage = "無法儲存資料夾權限：\(error.localizedDescription)"
        }
        adopt(root: url)
    }

    /// 單元測試跑在 app 裡（test host）：不要還原使用者的資料夾，測試只用自建的暫存 fixture。
    public nonisolated static let isRunningTests: Bool =
        NSClassFromString("XCTestCase") != nil
        || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    private func restoreRoot() {
        guard !Self.isRunningTests else { return }
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        restoreRoot(from: data, using: .system) { fresh in
            UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey)
        }
    }

    /// 開 app 時從書籤還原根資料夾。解析器與「新書籤存去哪」可注入，測試從這裡進。
    ///
    /// 以前 stale 就直接放棄：iPhone 對 iCloud 雲碟資料夾的書籤動不動就被標 stale，
    /// 使用者開 app 就被打回「選擇資料夾」，看起來像被登出。stale 的 URL 其實仍然有效，
    /// 照用並換成新書籤即可；只有真的解不出 URL 才要求重選。
    func restoreRoot(from data: Data, using resolver: RootBookmark.Resolver,
                     saveBookmark: (Data) -> Void) {
        switch RootBookmark.classify(data, using: resolver) {
        case .ready(let url):
            _ = url.startAccessingSecurityScopedResource()
            adopt(root: url)
        case .stale(let url):
            // 先取得存取權再重製書籤：iOS 沒開 security scope 時 bookmarkData 會失敗
            _ = url.startAccessingSecurityScopedResource()
            do {
                saveBookmark(try resolver.mint(url))
                StoreLog.sync.notice("root bookmark was stale; replaced with a fresh one")
            } catch {
                // 這次照用舊的，下次開 app 再試一次
                StoreLog.sync.warning("root bookmark stale and could not be re-minted: \(error.localizedDescription, privacy: .public)")
            }
            adopt(root: url)
        case .lost(let reason):
            StoreLog.sync.error("root bookmark could not be resolved: \(reason, privacy: .public)")
            rootRestoreFailed = true
        }
    }

    /// 採用根資料夾但不存書籤（測試用；app 內請走 setRoot）
    func adopt(root url: URL) {
        rootURL = url
        rootRestoreFailed = false
        ensureLayout()
        // 讓 [[...]] 筆記引用知道要從哪裡掃描筆記
        noteLinks.notesRoot = notesURL
        if let notes = notesURL {
            stack = [notes]
        }
        let (notes, journal) = (notesURL, journalURL)
        Task.detached(priority: .utility) { LibraryScan.warm(notes: notes, journal: journal) }
        refresh()
    }

    /// 確保 Notes/ 與 Journal/ 存在，並讓 .hub/ 自帶資料契約文件與版本。
    private func ensureLayout() {
        for url in [notesURL, journalURL].compactMap({ $0 }) {
            if !fm.fileExists(atPath: url.path) {
                try? fm.createDirectory(at: url, withIntermediateDirectories: true)
            }
        }
        writeHubContractIfNeeded()
        checkContractVersion()
    }

    /// .hub/contract-version：沒有就寫這版的；比這版 app 新就警告（照開，見 DataContract）。
    private func checkContractVersion() {
        guard let root = rootURL else { return }
        let file = root.appendingPathComponent(".hub/contract-version")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            try? "\(DataContract.current)\n".write(to: file, atomically: true, encoding: .utf8)
            return
        }
        if let problem = DataContract.problem(with: text) {
            StoreLog.sync.warning("contract-version: \(problem, privacy: .public)")
            errorMessage = problem
        }
    }

    /// .hub/README.md：機器可讀資料的接口說明。跟著資料夾走，
    /// 任何外部工具（AI agent、腳本、自動化）打開資料夾就知道怎麼整合，
    /// 不依賴特定機器上的文件。已存在就不覆寫（使用者可自行增修）。
    private func writeHubContractIfNeeded() {
        guard let root = rootURL else { return }
        let hub = root.appendingPathComponent(".hub", isDirectory: true)
        try? fm.createDirectory(at: hub, withIntermediateDirectories: true)
        let readme = hub.appendingPathComponent("README.md")
        guard !fm.fileExists(atPath: readme.path) else { return }
        try? Self.hubContract.write(to: readme, atomically: true, encoding: .utf8)
    }

    private static let hubContract = """
    # ResearchHub Data Contract

    This folder is the machine-readable interface of a ResearchHub library.
    External tools (AI agents, scripts, automations) may read and write these
    files directly — the app reloads them whenever its views refresh.
    All dates are ISO 8601. Missing JSON fields are tolerated.

    ## Files

    | Path | Contents |
    |---|---|
    | `events.json` | Calendar events + tags: `{tags: [{id,name,colorHex}], events: [{id,title,notes,isAllDay,start,end,tagID,planID?,planTitle?,repeat?}]}`. `repeat` is optional: `{frequency: "daily"|"weekly"|"monthly"|"yearly", interval?: 1, until?: date}` — the stored `start`/`end` are the first occurrence and the app expands the rest (a monthly event on the 31st skips shorter months; `until` is inclusive). `planID`/`planTitle` are optional and only present on events created by the app's "Plan" feature (one goal such as an exam split into several timed sessions): every session of the same goal shares a `planID`, and `planTitle` is the goal name. Agents may create plans the same way — pick one UUID, give each session a title like `期中考 複習 1/5`, and avoid existing events. Deleting a plan removes every event with that `planID`. |
    | `todos.json` | Inbox tasks + trash: `{todos: [{id,text,createdAt,done,completedAt}], trash: [{id,text,occurrences,trashedAt,reason}]}` |
    | `claude/insights.json` | AI-written note shown on the home screen: `{updatedAt, message, schedule}`. `schedule` lines in the form `HH:MM–HH:MM task` can be turned into calendar events by the user with one click. |
    | `journal-meta.json` | Per-day journal annotations written by AI agents, keyed by `yyyy-MM-dd`: `{"2026-10-11": {kind: "log" | "reflective", mood: -2..2, themes: [..]}}`. The app classifies days itself (todo-heavy = log, prose with feelings = reflective); a `kind` here overrides it. `mood`/`themes` only come from this file — fill them in while writing `claude/insights.json`. The app never writes this file. |
    | `ledger-categories.json` | Spending categories: `{categories: ["餐費", …]}`. The app writes a default list once; edit freely. Journal `@spend` categories are matched against it case-insensitively; unknown ones are still counted under their own name. |
    | `jars.json` | Pay-yourself-first budget ("four jars": `need`, `invest`, `save`, `fun`), written by the app's Ledger tab: `{startedAt, ratios: {need: 0.5, invest: 0.2, save: 0.15, fun: 0.15}, opening: {jar: amount}, incomes: [{id, date, amount, note?, split: {jar: amount}}], fixed: [{id, name, amount, day, everyMonths, start, end?, jar}], goals: [{id, name, amount, boughtAt?}], moves: [{id, date, from, to, amount, note?}], investments?: [{id, date, name, amount, note?}], investMonthlyTarget?: number, categoryJars: {"娛樂": "fun"}, targets?: {jar: [amount, …]}}`. Each income's `split` records how it was divided when entered (a single-jar split = not divided, e.g. a reimbursement). `fixed` items fall due on `day` (clamped to month end) every `everyMonths` months from `start` through `end` (inclusive), but the date is only a reminder: a charge is deducted when the user ticks it. `paidEarly` (optional, `["yyyy-MM"]`) lists the ticked (paid, deducted) months; `notPaid` (optional) lists due months the user unticked; `tickedSince` is the date from which unticked months count as late (write today when adding an item; without it, months due through 2026-12-28 are treated as ticked). Do not tick on the user's behalf. Journal `@spend` lines dated on/after `startedAt` are deducted from the jar their category maps to in `categoryJars` (default `need`). The `fun` jar's balance fills `goals` in list order; a goal with `boughtAt` is deducted from `fun`. Jar balance = opening + income splits − ticked fixed charges − mapped spends − bought goals ± moves. `investments` record what was actually bought with the invest jar (an older form of the journal's `@buy`; both are a log only and do not change any balance: the app draws the invest jar in two layers, bought (opaque, purchases dated on/after `startedAt`) and not yet bought (translucent, invest balance − bought), and warns when bought exceeds the balance); the monthly invest goal is `investMonthlyTarget`, or else that month's income splits to `invest`. `targets` are staged goals per jar (ascending; a single number is also accepted): the jar fills toward the next unreached stage. Jar names may also be written in Chinese (必要/投資/儲蓄/玩樂) and dates as `yyyy-MM-dd`. |
    | `claude/reading_gate.json` | Question bank for the iPhone reading gate: `{updatedAt, papers: [{id, title, authors, year, abstract, zoteroKey, questions: [{q, options, answer, explain}]}]}`. `answer` is the 0-based index of the correct option — vary its position across questions. Generate from the user's Zotero library; refresh when it runs low. |
    | `claude/reading_gate_log.json` | Written by the app: `{passedAt: {paperID: date}, totalPasses}`. Used to rotate papers (least-recently-passed first). Read-only for Claude. |
    | `focus_state.json` | Written by the Mac app's pomodoro: `{pomodoroActive, phase, phaseEndAt, manualGate, plan, pomoIndex, pomoTotal, updatedAt}`. The iPhone reads it to decide whether the reading gate is armed, and shows `plan` so the user is reminded what this pomodoro was for. Read-only for Claude. |
    | `../Journal/yyyy/MM/yyyy-MM-dd.md` | Daily journal. Todos: `- [ ]` open, `- [x]` done, `- [-]` dropped. Items with `@due`/`@every` are seeded as an independent copy into each applicable day's journal — checking one day only records that day. Markers: `!high`/`!low`, `@due(M/d)`, `@from(M/d)`, `@every(mon,thu)`, `@on(M/d,M/d)` (exact dates only), `@remind(M/d HH:mm)`, `@est(3h)`, `@line(name)`. Spending: any line may carry `@spend(amount, category)` (category optional; amount is a plain number without thousands separators; several per line allowed) — the home screen sums them per month and category. Investment purchases: `@buy(amount, item)` records what the invest jar actually bought, dated that journal's day; add a third argument to backfill another date (`@buy(5000, 0050, 12/20)`, `M/d` or `yyyy-MM-dd`; a `M/d` later than the journal day means last year). Several per line allowed; it does not change any jar balance. A todo that starts with a time range (`- [ ] 16:00-18:00 Read paper`) is that day's scheduled block: the Mac app keeps a same-titled, non-repeating event in `events.json` in step with it (creates it, follows time edits, removes it when the line or its time range goes away). |
    | `../Notes/**/*.md` | Notes (plain Markdown, `[[wikilinks]]`, `$…$` math, `\\cite{…}` Zotero keys). `assets/` folders hold images. |
    | `../Pomodoro/pomodoro.json` | Focus sessions: `[{date,minutes,plan,done,startedAt?,kind?,awaySpans?,tracks?}]`. Legacy entries have no `startedAt`, empty plan/done, and a 12:00:00 timestamp — exclude them from time-of-day analytics. `kind:"flow"` = endless (count-up) mode: `minutes` is work time only, `awaySpans` (`[{start,end}]`) are the stretches spent away from the timer or paused. `tracks` = songs played during the session (`"Title — Artist"`, from Spotify). |
    | `../Pomodoro/live-<device>.json` | What each device is focusing on right now (`{device,active,kind,startedAt,awaySpans,awaySince,phaseEndAt,updatedAt}`); the journal timeline draws it as a live red line. Written by the app only — read-only for tools. |

    ## Conventions for AI agents

    - A task line appearing unchecked in journals on 2+ days is "repeated";
      after 3 unfinished appearances the app suggests dropping it to trash.
    - Do not rewrite historical journal entries; append or edit today/tomorrow only.
    - Write `claude/insights.json` in the user's interface language.
    - Spending (`@spend`) is summed from journals; mention unusual spending in
      `claude/insights.json` if useful, but never edit the amounts.

    ## URL scheme

    - `researchhub://note?path=<path relative to Notes/>` — open a note
    - `researchhub://journal?date=YYYY-MM-DD` — open a journal day (omit date for today)
    """

    // MARK: - Listing & navigation

    public func refresh() {
        // 筆記檔可能有增刪改名 → 讓 [[...]] 引用索引下次取用時重掃。
        noteLinks.invalidate()
        guard let current = currentURL else {
            items = []
            return
        }
        do {
            let urls = try fm.contentsOfDirectory(
                at: current,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
            let listing: [FileItem] = urls.compactMap { url in
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                let isFolder = values?.isDirectory ?? false
                if !isFolder && url.pathExtension.lowercased() != "md" { return nil }
                // 貼圖附件資料夾不顯示在網格中
                if isFolder && url.lastPathComponent == "assets" { return nil }
                return FileItem(
                    url: url,
                    isFolder: isFolder,
                    modified: values?.contentModificationDate ?? .distantPast,
                    isProject: isFolder && LatexProject.isProject(url)
                )
            }
            .sorted { a, b in
                // 一般資料夾 → LaTeX 專案 → 筆記，各自照名稱
                if a.rank != b.rank { return a.rank < b.rank }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            // 沒變就不要重設：一設，所有用到清單的畫面都會重畫
            if listing != items { items = listing }
        } catch {
            errorMessage = error.localizedDescription
            items = []
        }
    }

    public func open(_ folder: FileItem) {
        guard folder.isFolder else { return }
        stack.append(folder.url)
        refresh()
    }

    public func navigate(toBreadcrumbIndex index: Int) {
        guard index < stack.count else { return }
        stack = Array(stack.prefix(index + 1))
        refresh()
    }

    // MARK: - File operations

    /// 建立後回傳路徑，讓瀏覽器馬上進入改名狀態。
    /// directory 沒給就建在目前瀏覽的資料夾（側欄右鍵選單會指定資料夾）
    @discardableResult
    public func createFolder(named name: String, in directory: URL? = nil) -> URL? {
        guard let current = directory ?? currentURL else { return nil }
        let url = uniqueURL(in: current, baseName: name.isEmpty ? "新資料夾" : name, ext: nil)
        do {
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            refresh()
            return url
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func createNote(named name: String, in directory: URL? = nil) -> URL? {
        guard let current = directory ?? currentURL else { return nil }
        let base = name.isEmpty ? "未命名筆記" : name
        let url = uniqueURL(in: current, baseName: base, ext: "md")
        let content = "# \(base)\n\n"
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            refresh()
            return url
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// 改名；回傳新路徑（沒改或失敗回 nil）。
    @discardableResult
    public func rename(_ item: FileItem, to newName: String) -> URL? {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != item.name else { return nil }
        let dir = item.url.deletingLastPathComponent()
        let dest = item.isFolder
            ? dir.appendingPathComponent(trimmed, isDirectory: true)
            : dir.appendingPathComponent(trimmed).appendingPathExtension(item.url.pathExtension)
        do {
            try fm.moveItem(at: item.url, to: dest)
            // 剛建立、內容還是預設標題的筆記：標題跟著改名
            if !item.isFolder, dest.pathExtension == "md",
               let body = try? String(contentsOf: dest, encoding: .utf8),
               body == "# \(item.name)\n\n" {
                try? "# \(trimmed)\n\n".write(to: dest, atomically: true, encoding: .utf8)
            }
            refresh()
            return dest
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func trash(_ item: FileItem) {
        do {
            try fm.trashItem(at: item.url, resultingItemURL: nil)
            refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 把外部檔案／資料夾複製進 directory（同名自動加編號）。回傳複製成功的新路徑。
    @discardableResult
    public func importItems(_ urls: [URL], into directory: URL) -> [URL] {
        var copied: [URL] = []
        for src in urls {
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            let ext = src.pathExtension
            let base = ext.isEmpty ? src.lastPathComponent : src.deletingPathExtension().lastPathComponent
            let dest = uniqueURL(in: directory, baseName: base, ext: ext.isEmpty ? nil : ext)
            do {
                try fm.copyItem(at: src, to: dest)
                copied.append(dest)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        refresh()
        return copied
    }

    /// 拖拉移動：把 sourceURL 移進 folder。
    public func move(_ sourceURL: URL, into folder: FileItem) {
        guard folder.isFolder else { return }
        move(sourceURL, intoDirectory: folder.url)
    }

    /// 拖拉移動：把 sourceURL 移進任意目錄（資料夾圖示或麵包屑）。
    public func move(_ sourceURL: URL, intoDirectory dir: URL) {
        guard sourceURL != dir else { return }
        // 不允許把資料夾移進自己的子目錄，也不需要移到原地
        if dir.path.hasPrefix(sourceURL.path + "/") { return }
        if sourceURL.deletingLastPathComponent().path == dir.path { return }
        let dest = dir.appendingPathComponent(sourceURL.lastPathComponent)
        guard !fm.fileExists(atPath: dest.path) else {
            errorMessage = "「\(dir.lastPathComponent)」內已有同名項目"
            return
        }
        do {
            try fm.moveItem(at: sourceURL, to: dest)
            refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - 跨分頁開啟筆記

    /// 切到筆記分頁並導航到指定目錄。
    public func reveal(directory: URL) {
        if let notes = notesURL {
            var chain: [URL] = [notes]
            if directory.path != notes.path, directory.path.hasPrefix(notes.path + "/") {
                var current = notes
                for comp in directory.path.dropFirst(notes.path.count + 1).split(separator: "/") {
                    current = current.appendingPathComponent(String(comp), isDirectory: true)
                    chain.append(current)
                }
            }
            stack = chain
            refresh()
        }
        requestedTab = .notes
    }

    /// 從任何分頁開啟筆記：切到筆記分頁、導航到所在資料夾、打開編輯器。
    public func openNote(_ url: URL) {
        reveal(directory: url.deletingLastPathComponent())
        pendingOpenNote = url
    }

    // MARK: - 側欄檔案樹


    /// Notes/ 的完整樹狀結構（資料夾在前、排除 assets）
    public func noteTree() -> [TreeNode] {
        LibraryScan.noteTree(notes: notesURL)
    }

    // MARK: - 全域掃描（首頁 / 搜尋用）

    /// 所有筆記檔（排除 assets/）
    public func allNoteURLs() -> [URL] {
        LibraryScan.noteURLs(notes: notesURL)
    }

    /// 最近修改的筆記
    public func recentNotes(limit: Int = 5) -> [FileItem] {
        LibraryScan.recentNotes(notes: notesURL, limit: limit)
    }


    /// 安全讀檔：iCloud 佔位檔（尚未下載到本機）同步讀取會阻塞到下載完成，
    /// 在 iOS 主執行緒上會被 watchdog 砍掉（0x8BADF00D 黑畫面閃退）。
    /// 尚未下載的檔案改成觸發背景下載、本次視為讀不到，下次掃描自然補上。
    public nonisolated static func safeRead(_ url: URL) -> String? { ICloudFile.safeRead(url) }

    /// 彙整所有筆記中的 - [ ] / - [x]，依優先級（高→低）、到期日（近→遠）排序。
    public func scanTodos(includeDone: Bool = false) -> [TodoItem] {
        LibraryScan.noteTodos(notes: notesURL, includeDone: includeDone)
    }

    /// 在原檔打勾 / 取消打勾
    /// 自己寫了日記檔 → 廣播出去。協調寫入與 NSFilePresenter 都不會通知回自己，
    /// 不廣播的話月曆上的刪除線、首頁待辦等要等下一次外部變動或定時重繪才更新。
    private func noteLocalWrite(_ url: URL) {
        librarySync.changes.send(LibraryChange(urls: [url]))
    }

    public func toggleTodo(_ item: TodoItem) {
        guard let content = Self.safeRead(item.noteURL) else { return }
        var lines = content.components(separatedBy: "\n")
        guard item.lineIndex < lines.count else { return }
        let line = lines[item.lineIndex]
        if item.done {
            lines[item.lineIndex] = line
                .replacingOccurrences(of: "- [x]", with: "- [ ]")
                .replacingOccurrences(of: "- [X]", with: "- [ ]")
        } else {
            lines[item.lineIndex] = line.replacingOccurrences(of: "- [ ]", with: "- [x]")
        }
        // 子項全勾 → 母項跟著勾（反過來也是）
        lines = TodoTree.syncingParentChecks(lines, changed: item.lineIndex)
        try? lines.joined(separator: "\n")
            .write(to: item.noteURL, atomically: true, encoding: .utf8)
        noteLocalWrite(item.noteURL)
    }

    /// 放棄一行待辦（只動這一行）：「- [ ]」→「- [-]」（已放棄，不再列入待辦與重複統計）。
    /// iPhone 的待辦列滑動「放棄」用；要連同其他天的副本一起放棄用 discardJournalTodos(matching:)。
    @discardableResult
    public func abandonTodo(_ item: TodoItem) -> Bool {
        guard let content = Self.safeRead(item.noteURL) else { return false }
        var lines = content.components(separatedBy: "\n")
        guard item.lineIndex < lines.count,
              let range = lines[item.lineIndex].range(of: "- [ ]") else { return false }
        lines[item.lineIndex].replaceSubrange(range, with: "- [-]")
        try? lines.joined(separator: "\n").write(to: item.noteURL, atomically: true, encoding: .utf8)
        noteLocalWrite(item.noteURL)
        return true
    }

    // MARK: - 每日播種：@due/@from/@every 的獨立日副本 + @remind 通知

    /// 冪等播種：把「這一天該出現」的待辦以獨立副本補進該天的日記（只限今天以後）。
    /// 每天的副本互相獨立——勾掉只代表那一天，隔天照樣出現，直到條件結束：
    ///   @due(D)         → 每天出現，直到 D（含）；搭配 @from(F) 則從 F 才開始
    ///   @from(F) 單獨用 → 只在 F 那天出現一次
    ///   @every(mon,…)   → 每逢指定星期幾出現
    /// 提前不想再出現：把該行的標記拿掉或刪掉該行。
    /// 母本來源：所有日記行（含已勾）、筆記未完成待辦、一般待辦（generalTexts）。
    /// 內容比對冪等，可重複呼叫；今天的呼叫順便為 @remind 排程推播。
    /// ⚠️ 必須在該天的日記編輯器載入之前呼叫（切換日期的動作裡、或編輯器開啟前）。
    public func seedTodos(for date: Date, generalTexts: [String] = []) {
        LibraryScan.seedTodos(for: date, generalTexts: generalTexts,
                              notes: notesURL, journal: journalURL)
    }

    private func appendTodoLines(_ raws: [String], existingContent: String, to url: URL) {
        LibraryScan.appendTodoLines(raws, existingContent: existingContent, to: url)
        noteLocalWrite(url)
    }

    // MARK: - 任務總覽（/list）

    /// 帶日期類標記（due/from/every/remind/est）的待辦（日記＋筆記），依到期日排序。
    /// includeDone = true 時連同已完成副本一起回傳（任務總覽用來顯示各天完成度）。
    public func markerTodos(includeDone: Bool = false) -> [TodoItem] {
        LibraryScan.markerTodos(notes: notesURL, journal: journalURL, includeDone: includeDone)
    }

    /// 關鍵字搜尋：全文掃描日記＋筆記的待辦行（含已完成、含無標記的）。
    /// 任務總覽用它回答「這個條目哪幾天做完了」。
    public func searchTodos(keyword: String) -> [TodoItem] {
        LibraryScan.searchTodos(keyword: keyword, notes: notesURL, journal: journalURL)
    }

    /// 歸檔：把同一任務的所有每日副本（含各自的縮排子項目）彙整成
    /// Notes/Archive/<任務>.md。非破壞性——日記保持原樣，重複執行整份重新生成。
    @discardableResult
    public func archiveTask(named cleanText: String, copies: [TodoItem]) -> URL? {
        guard let notes = notesURL else { return nil }
        let dir = notes.appendingPathComponent("Archive", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = cleanText
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        let fileURL = dir.appendingPathComponent("\(safe.isEmpty ? "任務" : safe).md")

        var sections: [String] = []
        for copy in copies.sorted(by: { $0.noteName < $1.noteName }) {
            guard let content = Self.safeRead(copy.noteURL)
            else { continue }
            let lines = content.components(separatedBy: "\n")
            guard copy.lineIndex < lines.count else { continue }
            var block = [lines[copy.lineIndex]]
            // 緊接在後、縮排更深的行（子項目）一起帶走
            let baseIndent = lines[copy.lineIndex].prefix(while: { $0 == " " || $0 == "\t" }).count
            var j = copy.lineIndex + 1
            while j < lines.count {
                let l = lines[j]
                guard !l.trimmingCharacters(in: .whitespaces).isEmpty,
                      l.prefix(while: { $0 == " " || $0 == "\t" }).count > baseIndent
                else { break }
                block.append(l)
                j += 1
            }
            sections.append("""
            ## \(copy.noteName) \(copy.done ? "✓" : "—")

            \(block.joined(separator: "\n"))

            [開啟日記](researchhub://journal?date=\(copy.noteName))
            """)
        }
        let doc = """
        # \(cleanText)

        > 自動生成的任務歸檔（/list → 歸檔）。日記為原始紀錄，本檔可隨時重新生成。


        """ + sections.joined(separator: "\n\n") + "\n"
        try? doc.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    /// 任務總覽的列編輯：改寫（newText）或刪除（nil／空字串）一行待辦。
    /// 行內容已和掃描時不同就不動，避免蓋錯。呼叫端需確定該檔的編輯器沒開著。
    @discardableResult
    public func updateTodoLine(_ item: TodoItem, newText: String?) -> Bool {
        guard let content = Self.safeRead(item.noteURL) else { return false }
        var lines = content.components(separatedBy: "\n")
        guard item.lineIndex < lines.count else { return false }
        let line = lines[item.lineIndex]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // 已完成副本（- [x]）也允許改寫/刪除：任務總覽的編輯要套用到所有每日副本
        let low = trimmed.lowercased()
        guard low.hasPrefix("- [ ]") || low.hasPrefix("- [x]"),
              String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces) == item.text
        else { return false }
        let clean = newText?.trimmingCharacters(in: .whitespaces) ?? ""
        if clean.isEmpty {
            lines.remove(at: item.lineIndex)
        } else if let range = line.range(of: item.text) {
            lines[item.lineIndex] = line.replacingCharacters(in: range, with: clean)
        } else {
            return false
        }
        try? lines.joined(separator: "\n").write(to: item.noteURL, atomically: true, encoding: .utf8)
        return true
    }

    /// 把一行待辦加到某天的日記（任務總覽「新增」用；呼叫端需確定該天編輯器沒開著）。
    // MARK: - 規劃時段 → 日記最上面

    /// 把規劃好的時段寫進各天日記的最上面（一段待辦，用 `---` 跟下面隔開）：
    /// `- [ ] 10:00–12:00 期中考 複習 1/5 @est(2h)`。已經有這一段就接在它後面；同一行已存在就不重複。
    /// 重複事件只寫第一次那天（之後每天的副本由使用者自己決定要不要再排）。
    public func addPlannedEvents(_ events: [CalendarEvent], calendar: Calendar = .current) {
        let byDay = Dictionary(grouping: events) { calendar.startOfDay(for: $0.start) }
        for (day, items) in byDay {
            guard let url = journalURL(for: day) else { continue }
            let lines = items.sorted { $0.start < $1.start }.map { Self.plannedLine(for: $0) }
            let content = Self.safeRead(url) ?? ""
            let updated = Self.insertingPlannedLines(lines, into: content)
            guard updated != content else { continue }
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? updated.write(to: url, atomically: true, encoding: .utf8)
            noteLocalWrite(url)
        }
    }

    /// 時間軸拖放：日記裡一句還沒排時段的待辦變成事件後，那一行搬進檔首的規劃段，
    /// 換成「HH:MM–HH:MM 文字 @est」格式；`!high`、`@line` 等其他標記保留，
    /// 原本的 `@est` 由事件長度重算。找不到那一行（使用者剛改掉了）就什麼都不做。
    /// 回傳有沒有改到檔案；false 時呼叫端不該建事件（不然會多出一個對不上日記的事件）。
    /// 這條直接寫檔，只給「那天沒有開在編輯器裡」時用；開著的話改編輯器的文字（見 JournalView.scheduleTodo）。
    @discardableResult
    public func scheduleTodo(_ todo: TodoLine, as event: CalendarEvent, on day: Date) -> Bool {
        guard let url = journalURL(for: day), let content = Self.safeRead(url),
              let updated = Self.schedulingTodo(todo, as: event, in: content),
              (try? updated.write(to: url, atomically: true, encoding: .utf8)) != nil else { return false }
        noteLocalWrite(url)
        return true
    }

    /// `scheduleTodo` 的純文字版（可測）：回傳改好的整份內容，找不到那一行回 nil。
    /// 先看 `todo.lineIndex` 那一行是不是它（編輯器的行號通常準），不是就用文字找。
    public static func schedulingTodo(_ todo: TodoLine, as event: CalendarEvent, in content: String) -> String? {
        var lines = content.components(separatedBy: "\n")
        func matches(_ line: String) -> Bool {
            guard let body = todoBody(of: line.trimmingCharacters(in: .whitespaces)),
                  line.trimmingCharacters(in: .whitespaces).hasPrefix("- [ ]") else { return false }
            return TodoMeta.parse(body).cleanText == todo.meta.cleanText
        }
        let index: Int
        if todo.lineIndex < lines.count, matches(lines[todo.lineIndex]) {
            index = todo.lineIndex
        } else if let i = lines.firstIndex(where: matches) {
            index = i
        } else {
            return nil
        }
        // 子項（有縮排）：原地加時段（規則 2）；母項底下的直屬子項因此全排了 → 整組搬（規則 3）
        if TodoTree.indent(lines[index]) > 0 {
            lines[index] = retimedPlannedLine(lines[index], to: event)
            return normalizingPlan(lines).joined(separator: "\n")
        }
        // 頂層：連同底下的子項整組搬進規劃段（規則 1）
        let end = TodoTree.subtreeEnd(of: index, in: lines)
        var block = Array(lines[index...end])
        block[0] = retimedPlannedLine(lines[index], to: event)
        lines = TodoTree.removing(index...end, from: lines)
        return insertingPlannedLines(block, into: lines.joined(separator: "\n"))
    }

    /// 這句待辦已經排了時段（「10:00–12:00 …」開頭）。時間軸用來挑出還沒排的。
    public static func hasTimeRange(_ cleanText: String) -> Bool {
        strippingTimeRange(cleanText) != cleanText.trimmingCharacters(in: .whitespaces)
    }

    /// 一個時段在日記裡的那一行。
    public static func plannedLine(for event: CalendarEvent) -> String {
        if event.isAllDay { return "- [ ] \(event.title)" }
        let minutes = Int(event.end.timeIntervalSince(event.start) / 60)
        let est = minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes)m"
        return "- [ ] \(plannedCleanText(for: event)) @est(\(est))"
    }

    /// 規劃行去掉 `- [ ]` 與標記後的文字（「10:00–12:00 標題」）：拿來跟日記裡勾掉的待辦比對。
    public static func plannedCleanText(for event: CalendarEvent) -> String {
        if event.isAllDay { return event.title }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return "\(f.string(from: event.start))–\(f.string(from: event.end)) \(event.title)"
    }

    /// 某天日記裡已勾掉（`- [x]`）的待辦，去掉標記後的文字。
    public func doneTodoTexts(on day: Date) -> Set<String> {
        guard let url = journalURL(for: day), let lines = LibraryIndex.shared.todoLines(in: url) else { return [] }
        return Set(lines.filter(\.done).map { $0.meta.cleanText })
    }

    /// 從一段日記文字（例如編輯器裡還沒存檔的內容）取已勾掉的待辦，去掉標記後的文字。
    public static func doneTodoTexts(inJournalText text: String) -> Set<String> {
        var result = Set<String>()
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("- [x]"), let body = todoBody(of: trimmed) else { continue }
            result.insert(TodoMeta.parse(body).cleanText)
        }
        return result
    }

    /// 這組已勾掉的待辦文字裡，有沒有對應這個事件的（剝掉時間前綴後標題相同）。
    public static func isEventDone(_ event: CalendarEvent, doneTexts: Set<String>) -> Bool {
        let title = event.title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, !doneTexts.isEmpty else { return false }
        return doneTexts.contains { strippingTimeRange($0) == title }
    }

    /// 這個事件（含重複事件的實例）在當天日記裡對應的待辦是否已勾掉 → 行事曆上畫刪除線。
    /// 比對的是標題：待辦前面若有「HH:mm–HH:mm 」時間範圍先剝掉（規劃寫進去的那行就是這格式；
    /// 事件時間後來改了也還認得），剩下的文字等於事件標題就算。
    public func isPlannedEventDone(_ event: CalendarEvent, calendar: Calendar = .current) -> Bool {
        Self.isEventDone(event, doneTexts: doneTodoTexts(on: calendar.startOfDay(for: event.start)))
    }

    /// 改了事件（時間、標題、換天）→ 日記裡對應的規劃行跟著改：勾選狀態與其他標記保留，
    /// 時間與標題換成新的、@est 重算；換到別天就從舊的那天拿掉、寫進新的那天。
    /// 找不到對應的行（不是規劃排的、或使用者刪了）就什麼都不做；重複事件不動。
    public func syncPlannedLine(from old: CalendarEvent, to new: CalendarEvent, calendar: Calendar = .current) {
        guard old.repeatRule == nil, new.repeatRule == nil else { return }
        let oldDay = calendar.startOfDay(for: old.start)
        let newDay = calendar.startOfDay(for: new.start)
        guard let oldURL = journalURL(for: oldDay), let content = Self.safeRead(oldURL) else { return }
        var lines = content.components(separatedBy: "\n")
        guard let i = Self.plannedLineIndex(title: old.title, in: lines) else { return }
        let oldLine = lines[i]
        let newLine = Self.retimedPlannedLine(oldLine, to: new)
        guard newLine != oldLine || oldDay != newDay else { return }

        if oldDay == newDay {
            lines[i] = newLine
            lines = Self.normalizingPlan(lines)
            try? lines.joined(separator: "\n").write(to: oldURL, atomically: true, encoding: .utf8)
            noteLocalWrite(oldURL)
            return
        }
        // 換天：舊的那天拿掉（規劃段空了就連 --- 一起收掉），新的那天插進規劃段。
        // 頂層的母項連子項整組搬；子項換天就只搬它自己（變成那天的一般時段行）
        let isChild = TodoTree.indent(oldLine) > 0
        let end = isChild ? i : TodoTree.subtreeEnd(of: i, in: lines)
        var block = Array(lines[i...end])
        block[0] = isChild ? newLine.trimmingCharacters(in: .whitespaces) : newLine
        lines = TodoTree.removing(i...end, from: lines)
        try? Self.removingEmptyPlannedSection(lines).joined(separator: "\n")
            .write(to: oldURL, atomically: true, encoding: .utf8)
        guard let newURL = journalURL(for: newDay) else { return }
        let target = Self.safeRead(newURL) ?? ""
        let updated = Self.insertingPlannedLines(block, into: target)
        try? fm.createDirectory(at: newURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? updated.write(to: newURL, atomically: true, encoding: .utf8)
        noteLocalWrite(oldURL)
        noteLocalWrite(newURL)
    }

    /// 同一天改時段（時間軸上拖色塊）：日記文字裡對應的規劃行換成新時間——勾選與其他標記保留、@est 重算。
    /// 給正開在編輯器裡的那天用（改編輯器文字，不跟它的自動存檔搶檔案）。找不到、沒變、換天或重複事件回 nil。
    public static func retimingPlannedLine(from old: CalendarEvent, to new: CalendarEvent, in text: String,
                                           calendar: Calendar = .current) -> String? {
        guard old.repeatRule == nil, new.repeatRule == nil,
              calendar.isDate(old.start, inSameDayAs: new.start) else { return nil }
        var lines = text.components(separatedBy: "\n")
        guard let i = plannedLineIndex(title: old.title, in: lines) else { return nil }
        let newLine = retimedPlannedLine(lines[i], to: new)
        guard newLine != lines[i] else { return nil }
        lines[i] = newLine
        return normalizingPlan(lines).joined(separator: "\n")
    }

    /// 標題（剝掉前面的時段後）等於事件標題的那一行待辦
    private static func plannedLineIndex(title: String, in lines: [String]) -> Int? {
        let title = title.trimmingCharacters(in: .whitespaces)
        return lines.firstIndex { line in
            guard let body = todoBody(of: line.trimmingCharacters(in: .whitespaces)) else { return false }
            return strippingTimeRange(TodoMeta.parse(body).cleanText) == title
        }
    }

    /// 原本的勾選狀態 + 新時間與標題 + 重算的 @est + 原本其他標記
    /// 子項保留原本的縮排。
    private static func retimedPlannedLine(_ oldLine: String, to event: CalendarEvent) -> String {
        let lead = String(oldLine.prefix(while: { $0 == " " || $0 == "\t" }))
        let trimmed = String(oldLine.dropFirst(lead.count))
        let checkbox = String(trimmed.prefix(6))                      // "- [x] "
        let extras = todoBody(of: trimmed).map { markers(in: $0, excluding: "est") } ?? []
        var newLine = lead + plannedLine(for: event).replacingOccurrences(of: "- [ ] ", with: checkbox)
        if !extras.isEmpty { newLine += " " + extras.joined(separator: " ") }
        return newLine
    }

    /// 刪掉事件 → 當天日記裡對應的那一行拿掉時段（退回「還沒排時段」的待辦）。
    /// 日記 → 行事曆的對齊（`JournalEventSync`）看到帶時段卻沒有事件的行會建事件，
    /// 那一行不退回去的話，刪掉的事件下次就被建回來。過去的日子不動（那邊沒被動過的行本來就不會建事件）；
    /// 重複事件與全天事件在日記裡沒有對應的時段行，也不動。回傳有沒有改到檔案。
    @discardableResult
    public func unscheduleLine(for event: CalendarEvent, calendar: Calendar = .current) -> Bool {
        guard !event.isAllDay, event.repeatRule == nil,
              calendar.startOfDay(for: event.start) >= calendar.startOfDay(for: .now),
              let url = journalURL(for: event.start), let content = Self.safeRead(url),
              let updated = JournalEventSync.unscheduling(title: event.title, in: content),
              (try? updated.write(to: url, atomically: true, encoding: .utf8)) != nil else { return false }
        noteLocalWrite(url)
        return true
    }

    /// `- [ ] 文字`／`- [x] 文字`／`- [-] 文字` → 文字；不是待辦行回 nil。
    static func todoBody(of line: String) -> String? {
        guard line.count >= 6, line.hasPrefix("- ["), line.dropFirst(4).hasPrefix("] ") else { return nil }
        return String(line.dropFirst(6))
    }

    /// 待辦文字裡的 `@xxx(...)`／`@xxx`／`!xxx` 標記（排除 `excluding` 那一種）。
    static func markers(in body: String, excluding: String) -> [String] {
        let pattern = #"(?:@[A-Za-z]+(?:\([^)]*\))?|![A-Za-z]+)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = body as NSString
        return re.matches(in: body, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
            .filter { !$0.lowercased().hasPrefix("@\(excluding.lowercased())") }
    }

    /// 檔首的規劃段已經沒有待辦行 → 把那段（含 `---` 與空行）收掉。
    static func removingEmptyPlannedSection(_ lines: [String]) -> [String] {
        guard let rule = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }),
              lines[..<rule].allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return lines }
        var rest = Array(lines[(rule + 1)...])
        while let first = rest.first, first.trimmingCharacters(in: .whitespaces).isEmpty { rest.removeFirst() }
        return rest
    }

    /// 「10:00–12:00 跟老爸約」→「跟老爸約」；沒有時間前綴就原樣回傳。
    static func strippingTimeRange(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let r = t.range(of: #"^\d{1,2}:\d{2}\s*[–\-~]\s*\d{1,2}:\d{2}\s+"#, options: .regularExpression) else { return t }
        return String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    /// 日記最上面的「規劃」段：檔首到第一條 `---`，第一個非空行是待辦，
    /// 其餘是待辦行、縮排的子行（待辦底下的補充說明）或空行。回傳那條 `---` 的行號，沒有這一段回 nil。
    static func plannedSectionRule(in all: [String]) -> Int? {
        guard let rule = all.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return nil }
        let head = all[..<rule]
        guard let first = head.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              first.hasPrefix("- ["),
              head.allSatisfy({ $0.hasPrefix("- [") || $0.first?.isWhitespace == true
                  || $0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        return rule
    }

    /// 有規劃段就把新行接進去（再照時間排好）；沒有就在檔首建一段並用 `---` 隔開。同一行已存在就不重複
    /// （只比頂層那行；子項的文字重複是正常的）。
    static func insertingPlannedLines(_ lines: [String], into content: String) -> String {
        let all = content.components(separatedBy: "\n")
        guard let inserted = insertingBlock(lines, into: all) else { return content }
        return normalizingPlan(inserted).joined(separator: "\n")
    }

    /// 把一段行接到規劃段最後（不排序）；沒有新東西回 nil。
    private static func insertingBlock(_ lines: [String], into all: [String]) -> [String]? {
        if let rule = plannedSectionRule(in: all) {
            let existing = Set(all[..<rule])
            let fresh = lines.filter { !$0.hasPrefix("- [") || !existing.contains($0) }
            guard fresh.contains(where: { $0.hasPrefix("- [") }) else { return nil }
            var out = all
            var insertAt = rule
            while insertAt > 0, TodoTree.isBlank(out[insertAt - 1]) { insertAt -= 1 }
            // 規劃段是「每行之間空一行」的寫法：新的一組前面也空一行
            out.insert(contentsOf: (isSpaced(Array(all[..<insertAt])) ? [""] : []) + fresh, at: insertAt)
            return out
        }
        let rest = all.drop(while: TodoTree.isBlank)
        let body = rest.allSatisfy(TodoTree.isBlank) ? [] : [""] + Array(rest)
        return lines + ["", "---"] + (body.isEmpty ? [""] : body)
    }

    /// 規劃段外面、符合規則 1／3 的待辦組（有子項，且母項排了時段或直屬子項全排了）搬進規劃段，再照時間排。
    /// 沒有子項的單行時段待辦照舊留在原地（日記任何地方都能打時段）。
    static func normalizingPlan(_ lines: [String]) -> [String] {
        var all = lines
        var guardCount = 0
        while guardCount < 50 {
            guardCount += 1
            let sectionEnd = plannedSectionRule(in: all) ?? -1
            guard let i = all.indices.first(where: { i in
                i > sectionEnd && all[i].hasPrefix("- [") && !all[i].hasPrefix("- [-]") && {
                    let kids = TodoTree.children(of: i, in: all)
                    return !kids.isEmpty && (TodoTree.isTimed(all[i]) || kids.allSatisfy { TodoTree.isTimed(all[$0]) })
                }()
            }) else { break }
            let end = TodoTree.subtreeEnd(of: i, in: all)
            let block = Array(all[i...end])
            let rest = TodoTree.removing(i...end, from: all)
            guard let moved = insertingBlock(block, into: rest) else { break }
            all = moved
        }
        return sortingPlannedSection(all)
    }

    /// 這段待辦行之間有空行（使用者的寫法是每行之間空一行）
    private static func isSpaced(_ lines: [String]) -> Bool {
        guard let first = lines.firstIndex(where: { !TodoTree.isBlank($0) }),
              let last = lines.lastIndex(where: { !TodoTree.isBlank($0) }), first < last else { return false }
        return lines[first...last].contains(where: TodoTree.isBlank)
    }

    /// 規劃段照開始時間排（沒有時段的全天項目排最前，彼此保持原順序）。
    /// 每一項帶著它底下縮排的子行一起搬；項目之間原本有空行就每項隔一個空行。已經排好就原樣回傳。
    static func sortingPlannedSection(_ all: [String]) -> [String] {
        guard let rule = plannedSectionRule(in: all) else { return all }
        let head = Array(all[..<rule])
        guard let firstTodo = head.firstIndex(where: { $0.hasPrefix("- [") }) else { return all }
        var lastContent = rule - 1
        while lastContent > firstTodo, head[lastContent].trimmingCharacters(in: .whitespaces).isEmpty { lastContent -= 1 }

        // 切成一項一項：待辦行 + 底下直到下一個待辦行的內容
        var units: [[String]] = []
        for line in head[firstTodo...lastContent] {
            if line.hasPrefix("- [") { units.append([line]) } else { units[units.count - 1].append(line) }
        }
        func isBlank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).isEmpty }
        let spaced = isSpaced(Array(head[firstTodo...lastContent]))
        let trimmedUnits = units.map { unit -> [String] in
            var u = unit
            while u.count > 1, let last = u.last, isBlank(last) { u.removeLast() }
            return u
        }
        func lineStart(_ line: String) -> Int? {
            guard let body = todoBody(of: line.trimmingCharacters(in: .whitespaces)) else { return nil }
            let text = TodoMeta.parse(body).cleanText.trimmingCharacters(in: .whitespaces)
            guard let r = text.range(of: #"^\d{1,2}:\d{2}"#, options: .regularExpression) else { return nil }
            let parts = text[r].split(separator: ":")
            return (Int(parts[0]) ?? 0) * 60 + (Int(parts[1]) ?? 0)
        }
        /// 母項自己的時段；母項沒排就看最早的子項（規則 3 的整組）；都沒有排最前
        func startMinutes(_ unit: [String]) -> Int {
            lineStart(unit[0]) ?? unit.dropFirst().compactMap(lineStart).min() ?? -1
        }
        let keyed = trimmedUnits.enumerated().map { (offset: $0.offset, key: startMinutes($0.element), unit: $0.element) }
        let sorted = keyed.sorted { ($0.key, $0.offset) < ($1.key, $1.offset) }
        guard sorted.map(\.offset) != keyed.map(\.offset) else { return all }

        var body: [String] = []
        for (i, item) in sorted.enumerated() {
            if i > 0, spaced { body.append("") }
            body.append(contentsOf: item.unit)
        }
        return Array(head[..<firstTodo]) + body + Array(head[(lastContent + 1)...]) + Array(all[rule...])
    }

    public func appendTodoLine(_ text: String, on date: Date) {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let url = journalURL(for: date) else { return }
        let content = Self.safeRead(url) ?? ""
        appendTodoLines([t], existingContent: content, to: url)
    }

    /// 在那天的日記最後接一行原樣的文字（例：`- 午餐 @spend(120, 餐費)`）
    public func appendJournalLine(_ line: String, on date: Date) {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let url = journalURL(for: date) else { return }
        LibraryScan.appendJournalLine(t, existingContent: Self.safeRead(url) ?? "", to: url)
        noteLocalWrite(url)
    }

    // MARK: - 日記重複待辦

    /// 同一句待辦在多天日記重複出現（且都沒完成）的彙整。

    /// 掃描 Journal/ 中重複出現的未完成待辦：
    /// 同一句「- [ ] 文字」出現在 minCount 天以上的日記 → 回報次數。
    /// 比對時剝掉 !high / @due 標記，同一件事加不加標記都算同一件。
    public func scanRepeatedJournalTodos(minCount: Int = 2) -> [RepeatedTodo] {
        LibraryScan.repeatedJournalTodos(journal: journalURL, minCount: minCount)
    }

    /// 放棄一句日記待辦：把所有日記中相同文字的「- [ ]」改成「- [-]」（已放棄，
    /// 之後不再列入待辦與重複統計），回傳改動的檔案數。
    @discardableResult
    public func discardJournalTodos(matching text: String) -> Int {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        var changed = 0

        for (url, _) in journalFiles(dateFormatter: df) {
            guard let content = Self.safeRead(url) else { continue }
            var lines = content.components(separatedBy: "\n")
            var dirty = false
            for i in lines.indices {
                let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("- [ ]") else { continue }
                let raw = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                guard TodoMeta.parse(raw).cleanText == text else { continue }
                if let range = lines[i].range(of: "- [ ]") {
                    lines[i].replaceSubrange(range, with: "- [-]")
                    dirty = true
                }
            }
            if dirty {
                try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
                changed += 1
            }
        }
        return changed
    }

    /// 某天日記裡還沒完成的待辦（原始文字，含標記），給規劃儀式搬移用。
    public func unfinishedJournalTodos(on date: Date) -> [String] {
        guard let url = journalURL(for: date),
              let content = Self.safeRead(url) else { return [] }
        var result: [String] = []
        for line in content.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- [ ]") else { continue }
            let text = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { result.append(text) }
        }
        return result
    }

    /// 所有日記檔與其日期（檔名 yyyy-MM-dd.md）。
    private func journalFiles(dateFormatter df: DateFormatter) -> [(URL, Date)] {
        LibraryScan.journalFiles(journal: journalURL)
    }

    /// 某日的日記檔路徑
    public func journalURL(for date: Date) -> URL? {
        LibraryScan.journalURL(for: date, journal: journalURL)
    }

    // MARK: - Helpers

    private func uniqueURL(in dir: URL, baseName: String, ext: String?) -> URL {
        func candidate(_ n: Int) -> URL {
            let name = n == 0 ? baseName : "\(baseName) \(n)"
            var url = dir.appendingPathComponent(name, isDirectory: ext == nil)
            if let ext { url = url.appendingPathExtension(ext) }
            return url
        }
        var n = 0
        while fm.fileExists(atPath: candidate(n).path) { n += 1 }
        return candidate(n)
    }
}
