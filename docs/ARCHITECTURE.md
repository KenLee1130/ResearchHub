# ResearchHub 架構

> 定稿日期：2026-10-23。這份文件是之後每個 PR 的對照表：改動歸哪個套件、
> 能不能 import 這個框架、快捷鍵該走哪條路、新功能要填哪四格。
> 資料契約（檔案格式、Claude 接口）仍在根目錄 `CLAUDE.md` 與資料夾的 `.hub/README.md`，
> 本文件只管程式碼的結構。

## 0. 為什麼要整理（2026-10-23 的診斷）

- 112 個 commit、26k 行 Swift、68 個檔案、**零測試**。
- 13 個「修正」commit 幾乎全在 AppKit／SwiftUI 橋接層：NSTextView 焦點與第一個按鍵、
  ⌘Z 閃退、分隔欄寬度、全螢幕多分頁跳桌面、PDFView 跳頁、LaTeX 主檔路徑與底線跳脫。
- 三個巨檔是狀態「同時住在三個地方」的典型：
  `Views/BlockEditorView.swift`（2624 行，WKWebView 橋接＋JS 訊息＋檔案讀寫）、
  `Views/SourceTextView.swift`（2024 行，一個 NSTextView 子類佔 1200 行）、
  `Views/PapersView.swift`（View＋PDF controller＋下載 watcher＋NSViewRepresentable）。
- 狀態散在 @Environment store、12 個 singleton、NSView 子類的 ivar，彼此靠 7 個
  `Notification.Name` 字串匯流排同步。
- iOS 目標只共用 9 個檔案，其餘在 `Mobile/` 另寫一份。

結論：**不拆成獨立部署的服務**（資料層早已獨立：iCloud 資料夾的純文字檔＋契約；
拆 process 只會多一層 IPC 讓 bug 更難追）。要做的是在**一個 Xcode 專案內**
用 SwiftPM 套件把邊界交給編譯器守。

## 1. 套件分層

```
ResearchHub/
  Packages/
    HubCore/      Package.swift  Sources/HubCore   Tests/HubCoreTests
    HubStore/     Package.swift  Sources/HubStore  Tests/HubStoreTests
    HubEditor/    Package.swift  Sources/HubEditor Tests/HubEditorTests
  Apps/
    ResearchHub/        macOS target：只有 SwiftUI view 與 composition root
    ResearchHubMobile/  iOS target：只有 SwiftUI view 與 composition root
  EditorWeb/            網頁編輯器（獨立建置，產出帶 version.json 的 bundle）
  scripts/              install-mac.sh、test.sh
  docs/                 本文件
```

| 套件 | 放什麼 | 允許 import | 禁止 import | 依賴 |
|---|---|---|---|---|
| **HubCore** | 純邏輯：`TodoSyntax`、`NotePreprocessor`、`LatexProject`／`LatexProjectIndex`、`LatexBibliography`、搜尋引擎、`AppCommand`、Zotero 與 PaperChat 的 client（純 URLSession）、記帳／回顧的 parser | Foundation | **AppKit、UIKit、SwiftUI、WebKit、PDFKit** | 無 |
| **HubStore** | 持久化與索引：`FileSystemStore`、`FileWatcher`、`LibraryIndex`、`LibrarySync`、`LatexHistory`、`LatexStaging`、`.hub/*.json` 的讀寫、快取 | Foundation、Combine／Observation | AppKit、UIKit、SwiftUI、WebKit | HubCore |
| **HubEditor** | 所有 AppKit／WebKit／PDFKit 橋接：`SourceTextView` 的 NSTextView 子類、`BlockEditorHost`、`PDFViewerController`、`PageFind` 的尋找列、`PersistentSplitView`、`WindowAccessor` | AppKit、WebKit、PDFKit、SwiftUI（僅 Representable 外殼） | — | HubCore、HubStore |
| **App targets** | SwiftUI 頁面、composition root（唯一允許建立 singleton 的地方）、選單與 `.commands` | 全部 | — | 三個套件 |

守則：

1. **HubCore 不碰檔案系統**。它收 `String`／`Data` 回傳結構；路徑由 HubStore 管。
   這讓 HubCore 的測試不需要 fixture 目錄，`swift test` 一秒內跑完。
2. **HubEditor 是唯一允許 AppKit 的非 view 套件**。橋接 bug 的搜尋範圍就是這個套件。
3. **singleton 只剩 composition root**。`static let shared` 全部收進 App target 的
   `AppContainer`，套件內一律用建構子注入。
4. **`Notification.Name` 匯流排歸零**，改走第 3 節的命令路由。
5. iOS 直接 link HubCore 與 HubStore，`Mobile/` 裡與 mac 重複的邏輯合併後刪除。

## 2. 部署與維護分離

單一 app 做不到只重新部署一個套件，但「一個 bug 對應一個單位、改一個單位不用驗整個 app」
做得到：

- **每套件一組測試、一個 CI job。** `scripts/test.sh` 依序跑
  `swift test --package-path Packages/HubCore` 等三個，不開 Xcode；App target 的
  xcodebuild 另一個 job。bug 進來先依症狀歸位：

  | 症狀 | 單位 |
  |---|---|
  | 字串、解析、路徑跳脫、排程計算錯 | HubCore |
  | 檔案沒同步、watcher 漏事件、索引過期、JSON 解碼 | HubStore |
  | 焦點、按鍵、尋找列、分隔欄、PDF 捲動、全螢幕分頁 | HubEditor |
  | 排版、顏色、頁面狀態 | App |

- **每套件一個 OSLog subsystem**：`hub.core`、`hub.store`、`hub.editor`、`hub.app`。
  Console.app 依 subsystem 過濾就是「target to the bug」最便宜的工具。
- **三個真正可分開部署的產物各帶版本，邊界做相容檢查，不相容就明確報錯：**

  | 產物 | 版本放哪 | 誰檢查 |
  |---|---|---|
  | Swift app | `CFBundleShortVersionString` | — |
  | EditorWeb bundle | `EditorWeb/version.json` | `BlockEditorHost` 載入時比對支援區間 |
  | 資料契約（`.hub/README.md`、JSON 格式） | `.hub/contract-version` | HubStore 開啟資料夾時比對；Claude／外部工具讀 README 得知 |

- **歷史跟著單位走**：`git log -- Packages/HubStore` 就是該單位的履歷。

## 3. 命令路由（快捷鍵）

現況：`PageFinder` 走 NSResponder chain，猜不到就挑「畫面上面積最大的那塊」；
7 個 `Notification.Name` 廣播，誰接收看不出來。用幾何猜焦點是橋接 bug 的根源。

新規則：**頁面主動宣告它接手哪些命令**。

```swift
// HubCore
public enum AppCommand: Sendable {
    case find, findNext, findPrevious, globalSearch
    case save, compile, newTab, closeTab
    case toggleSidebar, insertCitation
}

@MainActor public protocol CommandHandler: AnyObject {
    /// 回傳 false 代表不接手，App 走退路
    func handle(_ command: AppCommand) -> Bool
}
```

- 每個頁面（首頁、日記、筆記、LaTeX、論文）用 `.focusedSceneValue(\.commandHandler, self)`
  登記。SwiftUI 跟著 key window 走，全螢幕多分頁自動選對視窗，不碰 `NSApp.keyWindow`。
- 頁面用 `@FocusState var focusedPane` 記錄哪個面板有焦點，`handle` 依此轉交：
  LaTeX 頁原始碼有焦點 → 尋找列，否則 → PDF；論文頁 → PDF；首頁 → 回傳 false。
- App 的 `.commands` 只剩：讀 `@FocusedValue(\.commandHandler)`，呼叫 `handle`，
  回傳 false 或 nil 時走退路（⌘F 的退路是 ⌘K 全 app 搜尋）。
- **唯一的回呼**：焦點進 NSTextView 時 SwiftUI 的 `@FocusState` 不會自動更新，
  HubEditor 的 representable 在 `becomeFirstResponder` 時透過 binding 回報頁面。
- `performKeyEquivalent` 覆寫只留純文字編輯鍵（自動補括號、⌘/ 註解），
  不再攔 app 層級快捷鍵。
- 可測性：給定 `focusedPane == .pdf`，斷言 `handle(.find)` 送到 PDF finder。

落地（2026-10-23）與上面的差異：
- 一個視窗一個 `CommandRouter`（HubCore），根畫面用 `.focusedSceneValue(\.commandRouter)` 登記；
  頁面與 sheet 進場 `push` 自己、退場 `pop`（`pageCommands`），最上面的先接，不接走
  `windowFallback`（新分頁、收側欄、⌘K），⌘F 沒人接退成 ⌘K。選單在 `AppCommands`，只讀路由。
- 焦點不用 `@FocusState`，用 `EditorHandle`：頁面持有，各 representable 建好 NSView 時回報
  （`onTextViewReady`／`onWebViewReady`／`onPDFViewReady`），`findTarget()` 挑「firstResponder
  所在的那塊，否則看得到的第一塊（原始碼 > PDF > 預覽 > 區塊編輯器）」——只看頁面自己的 view，
  不再掃整個視窗。`PageFinder` 只剩呈現尋找列。
- 7 個 `Notification.Name` 歸零：`newTab`／`search` → 路由；`collapseSidebar` → 環境值閉包；
  `EditorCore.saveNow`／`append` → `EditorHandle`；`rhEditorCommand` → `BlockEditorView.onCommand`；
  `rhLibraryDidChange` → `LibrarySync.shared.changes`（型別化 `PassthroughSubject<LibraryChange>`）。
- 尋找列是 NSPanel（非 SwiftUI scene），它是 key 時路由為 nil，⌘F 只把焦點放回尋找列。

## 4. 搜尋

⌘F 的語意是**以頁面為範圍的跨文件搜尋**，不是「在目前這一頁找字」。⌘K 是範圍＝全部。
同一個引擎、四種範圍、三種呈現。

```swift
// HubCore
public enum SearchScope { case journal, papersAndNotes, notes, all }

public struct SearchHit: Identifiable, Hashable, Sendable {
    public enum Field { case fileName, title, body }
    public let kind: Kind            // journal / note / latex / paper / todo
    public let target: Target        // 要點過去的地方
    public let field: Field          // 命中檔名、標題還是內文
    public let line: Int             // 第幾行（0-based）
    public let range: Range<Int>     // 該行內的字元範圍
    public let snippet: String
}
```

與現有 `GlobalSearch` 的差異：多 `field`／`line`／`range`，日記範圍**不設每類 30 筆上限**。
比對規則不變：不分大小寫、空白分開的關鍵字全部出現（AND）、
檔案內容依「路徑＋修改時間」快取。

| 頁面 | scope | 呈現 |
|---|---|---|
| 日記 | `.journal` | **時間軸模式**：命中序列依日期排序，右上角「第 n 個／共 N 個」，上下鍵在天與天之間跳，跳到的那天自動打開並反白該字。預設最新在最上、往下是往舊；可切換。需要日記頁提供 `jump(to: Date, line: Int)`。 |
| 論文 | `.papersAndNotes` | **兩段式列表**：先論文、再筆記，各自可收合。論文搜標題／作者／摘要／標籤，書目沒中再搜 PDF 全文（文字用 Zotero 自己的索引，不另外抽）。 |
| 筆記 | `.notes` | **合併列表**：檔名命中排前、內文命中排後，每筆標「檔名」或「內文」；同篇兩者都中合併成一筆、兩個標籤。 |
| 首頁／⌘K | `.all` | 現有的 palette。 |

落地（2026-10-28）：
- 引擎：`SearchEngine`（HubCore，取代 `GlobalSearch`）；`Hit` 多 `field`／`fields`／`line`／`range`／`date`，
  `bodyMatch` 回報第一個關鍵字的行號與行內 UTF-16 範圍。`.journal` 不設上限、新到舊；`.notes` 檔名命中排前、
  同篇兩者都中合併成一筆；`.all` 保留 ⌘K 舊行為（每類 30 筆）。
- 日記時間軸：`JournalTimelineFindEngine`（app）實作既有的 `FindEngine`，所以用現成的尋找列呈現
  「第 n 個／共 N 個」；上下鍵跳天，跳到的那天由 JournalView 切換，再用那天編輯器自己的找字
  （原始碼 NSTextView／區塊 WKWebView）反白。尋找列「…」選單可切「最舊在上」（`FindOption`，記在偏好）。
- 筆記合併列表：筆記頁沒開著筆記時 ⌘F → `SearchPaletteView(scope: .notes)`，每筆標「檔名」／「內文」
  （兩者都中就兩個）；`.notes` 範圍也包含 LaTeX 專案裡的 .tex／.bib（另一組「LaTeX 專案」，排在筆記後面，
  點了打開專案）。開著筆記或專案時 ⌘F 仍是在檔案裡找。
- 論文兩段式列表：論文頁清單的搜尋框有字時，清單變「論文（n）」「筆記（n）」兩段，各自可收合
  （收合狀態記在偏好）；筆記那段點了切到筆記分頁打開。
- 論文全文搜尋：文字來源是 **Zotero 自己的全文索引**（`storage/<附件>/.zotero-ft-cache`，沒授權資料夾就問本地 API
  `/items/<附件>/fulltext`），不自己跑 PDFKit 抽字；`ZoteroItem.pdfAttachmentKey` 從 `links.attachment` 直接拿附件 key，
  免抓 children。`PaperFulltextIndex`（HubStore）存在 Caches 目錄、以項目的 `changeStamp`（dateModified；沒同步的
  文獻庫 version 永遠 0）判斷要不要重抓；論文頁載入與 ⌘K 開啟時補索引，索引中清單顯示「全文索引建立中 n/N」，
  建完自動重搜。排序：標題／作者命中 → 其他書目欄位 → 全文（`Hit.Field.fullText`，列表標「全文」＋命中片段）。

## 5. 擴充功能模板

每個新功能填四格；前三格必填，第四格可選。

| 格 | 內容 | 歸屬 |
|---|---|---|
| ① 資料契約 | 日記內的標記語法，或 `.hub/<name>.json`；寫進 `.hub/README.md` 與 `CLAUDE.md` | 契約 |
| ② 模組 | parser／彙總，純 Swift，附測試 | HubCore |
| ③ 呈現 | 首頁卡片或獨立分頁；若需命令，實作 `CommandHandler` | App |
| ④ Claude 旁路 | Claude 透過檔案契約讀寫的部分（分類、摘要、建議） | 契約 |

原則：**不改歷史日記內文**（既有規則），衍生資料一律放旁車檔。

### 5.1 記帳

- ① 寫在日記裡，沿用 `@` 標記家族：`- 午餐 @spend(120, 餐費)`。
  編輯器 /command 多一個 `/spend`。不另開 `ledger.json`（多一個要打開的地方，且脫離 ⌘F）。
- ② `LedgerParser`：掃日記 → 依月份、類別彙總；類別白名單放 `.hub/ledger-categories.json`。
- ③ 先做首頁一張卡（本月支出、前三類別、月趨勢）；資料格式定好後再決定要不要獨立分頁。
- ④ Claude 可在 insights 裡提醒異常支出；不自動改數字。

落地（2026-10-29）：
- ① `@spend(金額, 類別)` 日記任一行、一行可多個；類別省略＝「未分類」；金額不含千分位逗號
  （逗號是分隔符）。`TodoMeta.parse` 只把它從顯示文字剝掉，不解析。契約版本不升（純新增標記，
  舊版 app 當普通文字）。`.hub/ledger-categories.json` 由 `GeneralTodoStore` 讀，沒有就寫預設清單。
- ② `LedgerParser`（行→條目）、`LedgerCategories`（白名單、大小寫不分比對，對不上保留原名）、
  `LedgerStats.summarize`（本月總額／筆數／類別排行／上月比／N 個月趨勢／清單外類別）。
  `LibraryIndex` 跟待辦共用同一次讀檔快取（`ledgerEntries(in:day:)`），`HomeSnapshot.ledger` 帶全部條目。
- ③ 首頁左欄「本月支出」卡；`QuickCommandBar` 多 `/spend 金額 類別 說明`。
  **獨立分頁**（2026-10-29 定案）：`AppTab.ledger`／`LedgerView`——按月切換、總額／筆數／上月比／日均、
  類別排行（點了過濾明細）、12 個月趨勢（點了切月）、明細依天分組（點了跳到那天的日記）。
  這頁只讀不寫檔；首頁卡保留並連到分頁。

### 5.2 日記回顧

- ① 旁車檔 `.hub/journal-meta.json`，每天一筆：
  `{ "2026-10-11": { "kind": "log" | "reflective", "mood": -2..2, "themes": [...] } }`。
- ② `JournalClassifier` 第一層本地啟發式：待辦行佔比高且短 → `log`；
  散文多、有第一人稱情緒詞 → `reflective`。結果可被 ④ 覆寫。
- ③ 回顧頁：「一年前的今天」、每月心得精選、心情時間軸；日記 ⌘F 多「只搜心得日」開關。
- ④ Claude 的 insights 流程順手補 `themes`／`mood`，寫回同一個檔。

落地（2026-10-29）：
- ① 旁車檔 **app 只讀不寫**：分類結果即時算（快取在 `LibraryIndex`，跟待辦同一次讀檔），
  檔裡的 `kind` 覆寫它；`mood`／`themes` 只來自檔案。這樣 Claude 的覆寫不會被 app 重算蓋掉。
  `GeneralTodoStore.journalMeta` 讀檔並跟著 iCloud 變動重讀。
- ② `JournalClassifier.analyze`：清單行比例、散文字數、中英情緒詞／第一人稱命中數；
  `reflective` ＝ 散文 ≥ 120 字 且（有情緒詞 或 散文 ≥ 400 字）且 清單行 < 70%。`excerpt` 給回顧頁摘錄。
- ③ `JournalReviewView` 佔日記分頁編輯器的位置（標題列「回顧」鈕或 `/review`）：往年的今天、
  心情時間軸（最近 90 筆有 mood 的天）、每月心得精選（最近 12 個月、每月 ≤ 3 天，Claude 標過的優先）；
  資料由 `LibraryScan.journalReview` 背景算。⌘F 尋找列多「只搜心得日」（`JournalTimelineFindEngine`）。

### 5.3 行事曆規劃（一個目標拆成多段時段）

痛點：TimeTree／Apple 行事曆一次只能丟一個事件，沒辦法「提前規劃」——期中考要在考前排好幾段複習、
約會要預先把時間空下來。

- ① `events.json` 的事件多兩個**可選**欄位：`planID`（同一目標排出的時段共用一個 UUID）與
  `planTitle`（目標名，如「期中考」；事件改名後仍看得出歸屬）。一般事件沒有這兩個欄位，
  nil 時不寫進檔案，所以沒用到規劃的 events.json 跟舊版一模一樣；解碼容錯，`DataContract` 不升。
  資料型別 `CalendarEvent`／`EventTag` 從 HubStore 搬到 HubCore（`CalendarEvent.swift`），
  因為排程器要直接產出事件；HubStore 的 `EventStore` 只管讀寫。
- ② `PlanScheduler`（HubCore，Foundation only）：`PlanRequest`（目標、每段稱呼、首日／末日、總分鐘、
  每段分鐘）＋ `PlanRules`（08:00–23:00、每天上限、偏好開始時刻、15 分鐘緩衝與對齊、全天事件不擋）
  → `PlanResult`（事件清單＋排不進去的段數）。做法：先算每天的空檔（扣掉既有事件、夜間、今天已過的
  時間），同一天裡挑離偏好時刻最近的開始；再把 n 段分到有空的日子——段數 ≤ 天數就等距挑（頭尾各一段），
  段數 > 天數就每天輪流加一段，多的先堆在靠近目標日那幾天（`distribute`）。標題「期中考 複習 1/5」、
  `notes` 寫第幾段／共幾段／合計時數。偏好時刻由呼叫端給
  `PomodoroModel.productivityProfile(days: 60).peakWindowStart`，樣本不足（< 10 顆）是 nil → 取最早可用。
  `EventStore` 多 `add(contentsOf:)`（一次存檔）、`events(inPlan:)`、`deletePlan(_:)`。
  測試在 `ResearchHubTests/PlanSchedulerTests.swift`。
- ③ 表單與預覽列共用 `Views/PlanFormFields.swift`（`PlanDraft`：目標日、是否含目標日、總時數、每段長度、
  每天上限、偏好時段 自動／上午／下午／晚上／越早越好；`PlanSessionRow` 可調開始時間、顯示與既有事件的重疊；
  刪掉一段後 `renumber` 重編「i/n」）。外殼：Mac `Views/PlanSheet.swift`（日記分頁 calendarPane「＋」旁的「規劃」）、
  iPhone `Mobile/MobilePlanSheet.swift`（行事曆分頁工具列的 `calendar.badge.clock`，預覽推成第二頁、左滑刪除）。
  事件列上帶 `PlanBadge`「規劃 · 期中考」小標；事件編輯器多「刪除整個規劃（n 段）」。
- ④ Claude 可直接照同一格式代排：自取一個 `planID`、每段標題「目標 i/n」、避開既有事件與夜間
  （`CLAUDE.md`、`.hub/README.md` 已寫）。
- 排法（2026-10-29 補）：`PlanRequest.spacing` 多 `.everyDays(n)`（每隔 n 天一段，那天沒空就順延、
  不越過下一個節拍）；表單「排法」三選一：自動分配／每隔幾天一段／自己指定。「自己指定」不跑排程，
  預覽從一段開始、用「加一段」逐段加（`PlanDraft.newSession`：前一段的隔天第一個空檔，
  `PlanScheduler.firstSlot`）。每段可填「要做什麼」，寫進行事曆時放在 `notes` 第一行、
  自動的「第 i 段，共 n 段」那行留在後面（`PlanDraft.finalize`）。

- 重複事件（2026-10-29 補）：`CalendarEvent.repeatRule`（檔案鍵 `repeat`：`frequency` daily/weekly/monthly/yearly、
  `interval`、`until`），檔案只存第一次，`occurrence(on:)`／`occurrences(from:to:)` 展開實例（id 相同、時間平移；
  31 號的每月在小月跳過；`until` 含當天）。`EventStore.events(on:)`、`occurrences(from:to:)` 都已展開，月曆標記、
  首頁執行率照用。編輯某一次的實例存回去走 `applyingSeriesDates`：沿用系列第一天、只套用新時間與長度；
  刪除刪整個系列。事件表單多「重複」區；規劃預覽每段可各自設重複；.ics 寫 RRULE。

- iPhone 月檢視（2026-10-29 補，TimeTree 式）：`MobileCalendarView` 改成整頁月格——每週一列撐滿高度，
  事件標題直接畫成標籤色的色塊，跨日事件連成橫跨多格的一條（`WeekLayout` 依週分 lane：先排開始早、跨得長的；
  超過格高放不下的記成「+N」），重複事件用 `occurrences(from:to:)` 展開。點一天開 `MobileDaySheet`
  （事件、待辦數、新增），右下角「＋」新增、工具列「規劃」與 .ics 分享照舊。

### 5.4 日記分頁的時間軸（2026-11-17）

痛點：月曆欄只列當天事件的清單，看不出一天的形狀——哪裡滿、哪裡空、現在走到哪。

- ① 不新增契約。拖放排出的事件照 `events.json` 既有格式；日記那一行搬進檔首規劃段、
  換成「規劃寫進日記」同一種行（`- [ ] 10:30–11:30 文字 @est(1h)`），其他標記保留。
- ② `DayTimelineLayout`（HubCore，Foundation only）：一天的事件 → 每塊的 y／高度／欄位。
  範圍＝min(預設 08, 最早事件) 到 max(預設 22, 最晚事件) 取整點；每小時點數＝高度 ÷ 小時數，
  低於 24 才改捲動；重疊的事件同一群內貪婪排欄；夠長（≥ 60 分）的空檔列出來；`date(at:)` 把拖放的
  y 換成對齊 15 分鐘的時刻。`FileSystemStore.schedulingTodo` 是寫回日記的純文字版。
  測試在 `ResearchHubTests/DayTimelineTests.swift`。
- ③ `Views/DayTimelineView.swift`：`JournalView` 的第三欄（月曆｜時間軸｜日記），
  **跟月曆共用 `journal.showCalendar` 開關**，任一欄拖到底兩欄一起收。
  跟 `MacMonthGrid` 一樣隨欄寬連續變化：≥ 200 標題＋時間＋蕃茄格＋空檔＋「還沒排時段」清單；
  72–200 只留標題；≤ 72 只剩色塊與現在線。拖放用 SwiftUI `onDrag`／`onDrop`，
  在同一欄裡完成（從 WKWebView 的區塊編輯器拖出來要另外接 bridge，先不做）。
  預設範圍在設定「一般」頁（`timeline.startHour`／`timeline.endHour`）。
- ④ Claude 代排的事件（`events.json`）會直接出現在軸上，不需額外動作。

### 5.5 日記 → 行事曆（2026-11-18）

痛點：只有「事件 → 日記」會同步（規劃、改事件時間）。使用者直接在日記打 `16:00-18:00 讀 QIC CP`
或把既有那行的時段改掉，時間軸與月曆都不會動。

- ① 不新增契約、不在事件上加欄位。`JournalEventSync`（HubStore，純計算）吃日記文字＋當天事件，
  吐出 `create／retime／rename／delete`；比對以**標題**為準（跟 `isEventDone` 同口徑），
  只看「當天開始、有時間、不重複」的事件。測試在 `ResearchHubTests/JournalEventSyncTests.swift`。
- ② 保守的地方（都是為了不誤動資料）：
  - 改名與刪除只對「這次打開這天以來跟日記某一行對上過」的事件（`linked`，只存在記憶體）——
    行事曆上跟日記無關的事件，時段一模一樣也不會被動。
  - 刪除只在**離開那一天**時做（換天、開任務總覽／回顧、離開分頁），打字途中不刪：
    時間改到一半時那一行暫時不是合法時段。編輯器文字整份是空的也不刪。
  - 過去的日子：打開時就在的行（`untouched`）不建事件也不改時間，被動過才同步。
- ③ 接線在 `JournalView`：打開一天從檔案對齊一次（`beginJournalSync`）、編輯器文字變動後停 0.8 秒
  對齊（`scheduleJournalSync`）、離開時收尾（`finishJournalSync`）。**只有 Mac**；iPhone 打的時段行
  等 Mac 打開那天時補事件（兩台同時建會重複，所以先不在 iPhone 做）。
- ④ 刪事件（Mac／iPhone 的事件編輯）會把日記那一行的時段拿掉（`unscheduleLine`），
  不然對齊會把事件建回來；那天開在編輯器裡時走 `EditorHandle.replaceText`。

### 5.6 蕃茄鐘：無限模式、時間軸紅線、計時動畫、Spotify（2026-11-19）

- ① 契約（都向下相容，舊紀錄照讀）：`PomodoroSession` 多 `kind`（`"flow"`）、`awaySpans`、`tracks`；
  新檔 `Pomodoro/live-<iphone|mac>.json`（一台一個檔，不互蓋）放「現在有沒有在專注」。`.hub/README.md`、`CLAUDE.md` 已寫。
- ② `HubStore/PomodoroFlow.swift`（純值、可測）：`FlowTimer` 以時刻記帳——畫面離開蕃茄鐘（`offScreen`）或暫停
  （`paused`）任一成立就開一段非工作時段，兩者都解除才收；`PomodoroLiveState` 是 live 檔；
  `pomodoroFocusSpans(day:sessions:live:now:)` 算某天的紅線（完成的紀錄扣掉非工作時段＋各台進行中那段，
  殘留狀態——倒數早該結束、無限模式超過 16 小時——不畫）。`PomodoroModel` 多 `mode`、`flow`、
  `startFlow`／`setFlowOffScreen`／`stopFlow`（工作滿 1 分鐘才寫紀錄）、`flowSummary`、`focusSpans(on:)`、
  `attachTracks`。計時器快照（UserDefaults）多存 `flow`，重啟續跑。
  `HubCore/SpotifyListening.swift`：「最近播放／正在播放」回應 → 某段時間的歌（純解析）。
  測試在 `PomodoroFlowTests.swift`、`SpotifyListeningTests.swift`。
- ③ iPhone `Mobile/MobilePomodoroView.swift`：待命版面同舊版＋模式切換；計時中用 matchedGeometryEffect
  把數字移到頂端、操作移到底部，中間 `PomodoroSceneView`（`Mobile/PomodoroScenes.swift`，Canvas 即時畫的
  五個場景：散步、lofi 讀書、雨夜窗、營火、午睡的貓；隨機、點一下換下一個、工具列可固定或關掉）。
  「離開畫面」由 `MobileRootView` 判斷：分頁不是蕃茄鐘或 scenePhase 不是 active。
  Spotify：`Services/SpotifyService.swift`（PKCE、refresh token 存鑰匙圈、使用者自己的 Client ID），
  無限模式總結與一般完成小卡顯示那段的歌並寫回紀錄。Mac `DayTimelineView` 在軸左側畫紅線（任一台裝置）。
- ④ Claude 可用 `tracks`／`awaySpans` 做分析（例：非工作時間佔比、哪種音樂時段完成度高）。

### 5.7 記帳：四個罐子（先存後花，2026-12-02）

痛點：5.1 只記支出、按月彙總，看不出「這筆收入該怎麼分」「還能花多少」；收入不固定，月預算不適用。
使用者的模型：每筆收入照 50/20/15/15 分進「必要（固定支出＋生活費）／投資／儲蓄／玩樂」四個罐子，
投資與儲蓄一入帳就算搬走（先存後花），固定支出寫一次、繳了打勾就扣，玩樂罐累積的錢依序存願望。

- ① `.hub/jars.json`（契約見 `.hub/README.md`、`CLAUDE.md`）。純新增檔案，契約版本不升。
  收入存入帳當下的 `split`（之後改比例不改歷史）；「不分配」的入帳（報帳、還錢）＝ split 只有一個罐子。
  支出不另記：沿用日記 `@spend`，`categoryJars` 決定從哪罐扣（預設 娛樂 → 玩樂，其他 → 必要），
  `startedAt` 以前的 @spend 不算（舊帳不會把罐子扣成負的）。
- ② `JarBook`（HubCore）：`JarRatios.split`（四捨五入到整數、零頭給必要罐）、`JarFixed.paidCharges`
  （打過勾的每一期；31 號在小月算月底、`end` 含當天）、`balances(asOf:spends:)`（期初＋收入−固定−@spend−已買願望±挪用）、
  `monthsCovered`（必要罐撐幾個月固定支出）、`goalProgress`（依序填）、`target`（水位的「滿」：必要 3 個月固定支出、
  儲蓄 6 個月、玩樂＝第一個願望、投資＝下一個里程碑；`targets` 可覆寫）。解碼容錯：中文罐名、`yyyy-MM-dd`、
  陣列裡壞掉的一筆跳過。`JarStore`（HubStore）讀寫檔，規矩同 `GeneralTodoStore`（沒下載完不寫、改前先重讀）。
  測試在 `ResearchHubTests/JarBookTests.swift`。
  投資罐買了什麼（`BuyParser.swift`）：日記任一行的 `@buy(金額, 商品, 日期?)`，買入日預設＝那篇日記那天，
  第三個參數補登（M/d 比日記晚＝去年）；`LibraryIndex` 快取還沒換算日期的 `BuyParser.Raw`，`LibraryScan.purchases`
  回全部日記的 `JarPurchase`。`JarBook.purchases(journal:)` 把它和 `jars.json` 舊的 `investments` 合併（新的在上），
  `investLayers` 把投資罐水位分成「已買」（不透明，`startedAt`～今天的購買）與「還沒買」（半透明，水位−已買），
  已買超過水位時 `over` > 0（罐身描橘邊、數字變橘、標超出多少；不擋使用者記）。點投資罐「記一筆投資」與 `/buy` 都寫 `@buy` 到今天的日記。
  畫面：`JarGraphic(solidFraction:warn:)`、`JarShared.swift` 的 `PurchaseList`（點一筆跳到那天的日記）。
  測試在 `ResearchHubTests/JarBuyTests.swift`。
- ③ 記帳分頁上方切「罐子｜支出明細」（`LedgerView`，記在 `ledger.page`）。`JarsView`（Mac）：
  漫畫分格版面（墨線框、對齊的格子、低彩度配色、網點陰影），上格記收入（照比例或只放進一罐、比例可調），
  中間四個罐子（`JarArt.swift` 的 `JarGraphic`：SwiftUI 畫的玻璃罐、水位動畫、存入時金幣依序掉進去、
  「チャリン」效果字），下面願望（排序、買了、編輯）、固定支出（表單編輯，到期日可省略）、收入紀錄（右鍵刪除）。
  必要罐變負時給「從玩樂罐補」按鈕（寫一筆 `moves`，願望進度跟著倒退）。罐子名稱的字是 RocknRoll One
  （`Resources/Fonts/RocknRollOne-Regular.ttf`，SIL OFL，授權檔同資料夾；`Manga.title` 執行時註冊，找不到時退回系統圓體粗字）。
- 補（2026-12-02）：
  - 點罐子記帳：必要／玩樂罐開「花一筆」（金額、說明、類別；先列從這罐扣的類別），寫一行
    `LedgerParser.line` 到當天日記最後（`FileSystemStore.appendJournalLine`，不加 `- [ ]`）——
    支出的唯一來源仍是日記。投資／儲蓄罐開「拿錢出來」，寫一筆 `moves` 挪到別的罐子。
  - 固定支出一律手動打勾（2026-12-28 起；之前是扣款日一到自動扣）：扣款日只是提醒，打勾才從罐子扣。
    圓圈代表 `JarFixed.currentPeriod`：最早一期逾期的 → 這個月的 → 下一期（先繳），所以沒到期的每一筆都能勾。
    紀錄存 `yyyy-MM`：打勾在 `ticked`（JSON 鍵沿用 `paidEarly`，還沒更新的裝置才不會丟掉它），
    扣款日後取消的在 `notPaid`（紅字、一直提醒到打勾）；`tickedSince` 以前的不追。扣掉的錢只看打勾紀錄，
    改開始日、到期日不會動到餘額。舊資料在 `JarStore.decode` 補成打勾紀錄（`recordingAutomaticCharges`，
    12/28 為止自動扣過的都補，餘額不變）。勾錯而圓圈已換到下一期時，在那列按右鍵取消最近一期。
  - 投資紀錄：點投資罐「記一筆投資」（標的、金額、日期、備註；以前的標的可直接選），存在 `investments`，
    只是紀錄、不改水位。罐子下方「本月已投 x / 目標」＋進度條、「待投入」＝水位 − 記過的投資；
    目標＝`investMonthlyTarget`，沒設就是那個月收入分到投資罐的錢（先存後花：分進來的就該投出去）。
    達成時罐子蓋「達成」印章。下方紀錄格可切「收入｜投資」，投資那頁上面列各標的累計（`holdings`）。
  - 「起始金額」可在收入格裡改（`setOpening`）；空罐子的影子移到罐底外，不再透過玻璃像剩一點。
  - 點罐子上方的金額開 `JarAmountEditor`：直接輸入「現在有多少」（`setBalance`，差額加在 `opening` 上，
    不算收入）＋階段目標（`setStages` → `targets: {jar: [金額…]}`，由小到大）。有階段時水位的「滿」＝下一階
    （全達成＝最後一階），罐子下方顯示「第 n/m 階目標」「還差」和 `StageBar`（每階一顆圓點）；
    玩樂罐不設階段，目標就是願望清單。
  - iPhone（`Mobile/MobileJarsView.swift`，2026-12-02）：分頁列「記帳」（筆記、設定收進系統的「更多」）。
    由上而下：收入卡（按鈕開表單）→ 2×2 罐子 → 願望 → 固定支出 → 收入／投資紀錄；所有編輯走底部 `Form` 表單
    （記收入、花一筆／記投資／挪錢、金額與階段目標、固定支出、願望、比例），刪除用長按選單。
    跟 Mac 共用 `Views/JarShared.swift`（`JarFormat` 金額／排程字串、`JarDetailLines` 罐子下方說明）與 `JarArt.swift`。
    手機不做「支出明細」（Mac 才有）。
- ④ Claude 可代記收入（照 `ratios` 算好 `split` 寫入）、補固定支出與願望；insights 可提醒必要罐快不夠付。

## 6. 遷移順序

每一步可單獨 ship；**搬家與改行為分開 commit**；用舊 worktree 的 diff 驗證輸出不變；
**先找「同一份邏輯幾份拷貝」再分堆**。

1. **加 test target。** 把 13 個已修 bug 中能寫成純邏輯測試的補成回歸測試
   （主檔偵測、底線跳脫、PDF 隱藏旗標、todo 語法）。不動架構。
2. **抽出 HubCore。** `TodoSyntax`、`NotePreprocessor`、`LatexProject*`、`GlobalSearch`
   （改名 `SearchEngine`，加 scope／hit 欄位）、Zotero 與 PaperChat client。
   - 第一批（已搬，2026-10-23）：`TodoSyntax`、`LatexCommandCatalog`、`LatexFormat`、
     `LatexProject`、`LatexProjectIndex`、`GlobalSearch`，加上從 `FileSystemStore` 抽出的
     `ICloudFile.safeRead` 與 `JournalLayout.journalFiles`（原處保留轉呼叫）。只搬家＋加 `public`，
     沒改行為；`LatexProject`／`GlobalSearch` 仍直接讀檔，守則 1 留到第 4 步再收。
   - 第二批（已搬，2026-10-23）：`NotePreprocessor`、`LatexBibliography`，連同資料型別
     `ZoteroItem`（從 `Models/Zotero.swift` 切出，`ZoteroStore` 留在 app）與 `NoteLink`＋
     `NoteLinkResolver`（從 `NoteLinkIndex` 切出，原處保留轉呼叫）。
     `LatexBibliography.cite` 不再自己找 `ZoteroStore.shared`，改收 `exportedBibtex:`，
     由呼叫端先向 ZoteroStore 要——這是本批唯一的簽名變動。
   - 第三批（已拆，2026-10-23）：這批是「拆分」不是搬家。`ZoteroClient`（純 URLSession：
     抓文獻、BibTeX、附件）搬進 HubCore，`ZoteroStore` 留在 app 只管狀態、port 設定與
     資料夾書籤，請求全部轉呼叫 client。PaperChat 拆成 HubCore 的 `PaperChatModels`
     （資料模型＋ISO8601 的 JSON coder）、`PaperText`（引文正規化與核對；PDF 抽字的
     `pages(from:)` 用 PDFKit，以 extension 留在 app）、`PaperChatStream`（小幫手 JSONL 解析）、
     `PaperPrompt`（system prompt 與每輪提示詞）；`PaperChatSession`／`PaperModelCatalog`
     （檔案、小幫手、UserDefaults）留在 app。至此第 2 步列的項目都已進 HubCore。
3. **拆三個巨檔並去重。** 三個編輯器各自的尋找／undo 處理合併；`Mobile/` 與 mac 重複邏輯合併。
   同時落地第 3 節的命令路由，刪除 7 個 `Notification.Name`。
   - 已做（2026-10-23）：三個巨檔依型別分割、`PastingTextView` 依功能拆成 extension 檔、
     第 3 節的命令路由落地、7 個 `Notification.Name` 刪光。
   - 已做（續）：mac／iPhone 的讀檔、自動存檔、外部改動重讀合併成 `EditorDocument`；
     編輯器 HTML＋JS 搬成 `Resources/EditorWeb/editor.html`＋`version.json`
     （`EditorWebVersion` 比對支援區間，不相容就在編輯器位置報錯）。
     undo 不需要合併：af8c472 已讓每個 `SourceTextView` 自己擁有 UndoManager。
   - `Mobile/` 剩下的重複是畫面層（筆記清單、番茄鐘、設定）各寫一份，第 4 步再看要不要合。
   - iPhone 畫面重做（2026-10-29）：手機不再把網頁編輯器塞進捲動頁。
     「今天」分頁是原生 `List`（`MobileTodayView`）：當天待辦直接從日記檔讀（`LibraryIndex.todoLines`）、
     打勾／放棄／搬到明天／快速新增都走 `FileSystemStore`（`toggleTodo`、新增的 `abandonTodo`、`appendTodoLine`），
     完整編輯器推成獨立一頁（`MobileJournalEditorView`）。新增「行事曆」分頁（`MobileCalendarView`：
     月曆、左右滑換月、當天事件增刪改、.ics 分享），一般待辦改從「今天」推進去。
     事件表單欄位抽成 `Views/EventFormFields.swift` 給 Mac `EventEditorSheet` 與 `MobileEventEditor` 共用。
     分頁間跳轉走 `MobileNavigation`（@Observable，環境注入），不借 `store.pendingJournalDate`。
     DEBUG 啟動參數 `-HubRoot <path>` 可直接指定根資料夾（模擬器實測用，免走檔案選擇器）。
4. **HubStore 與 HubEditor 邊界。** singleton 收進 `AppContainer`；OSLog subsystem；
   三個產物的版本契約。
   - HubStore 第一批（已搬，2026-10-23）：`FileWatcher`／`DirectoryWatcher`、`LatexHistory`、
     `LatexStaging`、`EditorDocument`、`LibrarySync`（SwiftUI 的狀態列 `LibrarySyncBanner` 留在 app）、
     `LibraryIndex`／`LibraryScan`（@remind 推播改成 app 注入的 `LibraryScan.reminderScheduler`，
     UserNotifications 不進套件）、`FileItem`、`ZoteroStore`、`ReadingGateStore`，以及從
     `FileSystemStore` 切出的 `LibraryTreeNode`／`LibraryTodoItem`／`RepeatedTodo`（原處留 typealias）。
     OSLog：`CoreLog`（hub.core）、`StoreLog`（hub.store）已建，待各處從 NSLog 換過去。
   - HubStore 第二批（已搬，2026-10-23）：`FileSystemStore`（`NoteLinkIndex`、`LibrarySync` 改建構子注入；
     `AppTab` 本體搬到 HubCore，SwiftUI 的 `title` 留在 app 的 extension；`requestedTab`／`pendingOpenNote`
     這些導覽「請求」留在 store 當純資料，由頁面消化）、`NoteLinkIndex`。
     資料契約版本：`DataContract`（HubCore）＋ `.hub/contract-version`，開資料夾時沒有就寫、
     比 app 新就警告照開（第 7 節的未決事項暫定如此）。`NSLog` 已全部換成 OSLog（`AppLog`，hub.app）。
   - HubStore 第三批（已搬，2026-10-28）：`EventStore`（標籤顏色只存 hex 字串，SwiftUI `Color` 的換算
     搬到 app 的 `ColorHex.swift`）、`GeneralTodoStore`、`PomodoroModel`＋`PomodoroClock`（推播、提示音、
     帶到前景、app 結束通知抽成 `PomodoroSystem` protocol，由 app 的 `AppPomodoroSystem` 實作注入；
     浮動面板與 SwiftUI 小元件留在 app 的 `PomodoroPanel.swift`／`PomodoroCountdown.swift`）。
     三個 store 都改建構子注入 `LibrarySync`。`Calendar.startOfMonth` 搬到 HubCore。
     至此第 1 節表格裡列的 HubStore 內容全部進套件；app 的 `Services/` 只剩 composition root、
     系統服務實作（推播、@remind 排程、本地化）與 `PDFExporter`／`LatexCompiler`／`PaperChat` 這些
     還依賴 AppKit／PDFKit／小幫手的檔案。
   - HubEditor 第一批（已搬，2026-10-23）：沒有 app 相依的橋接——`CompletionPopup`、
     `PDFViewerController`／`PDFKitView`、`PageFind`（尋找列與三種 `FindEngine`）、
     `PersistentSplitView`、`WindowAccessor`（視窗探針、`SidebarSplitControl`）、`LatexPDFView`、
     `ActiveEditorRegistry`、`AdaptiveSizing`。套件 deployment target 跟 app 一樣是 26.0。
     OSLog：`EditorLog`（hub.editor）。
   - HubEditor 第二批（已搬，2026-10-23）：`PastingTextView`＋三個 extension、`SourceTextView`、
     `BlockEditorHost`／`BlockEditorView`／`BlockEditorTemplate`、`MarkdownPreviewView`、`WebResources`。
     注入方式：`EditorLocalization.L`（app 啟動時掛上自己的 `L()`，套件字串跟隨 app 語言）；
     `EditorPalette`（app 依主題算好傳給 `SourceTextView`，取代直接讀 `AppTheme`）；
     `SourceTextView` 轉交 `zotero`／`noteLinks`／`activeEditor` 給 `PastingTextView`；
     `BlockEditorView` 明確收 `host`，`BlockEditorHost.pomoMinutesProvider` 由 `AppContainer` 掛上；
     `MarkdownPreviewView` 收 `noteLinks`。HubEditor 不再引用 app 的任何型別。
     `Views/` 只剩 SwiftUI 頁面與 `CommandRouting`／`EditorHandle`（守則 2 達成）。
   - `AppContainer`（已落地，2026-10-23）：`Services/AppContainer.swift` 是唯一的 composition root，
     持有 `LibrarySync`、`ZoteroStore`、`ReadingGateStore`（建構子注入 `LibrarySync`）、
     `NoteLinkIndex`、`BlockEditorHost`、`NotificationDelegate`，mac 另有 `PageFinder`、
     `ActiveEditorRegistry`、`PDFExporter`、`PaperModelCatalog`、`PomodoroPanelController`。
     12 個 `static let shared` 全部拿掉，呼叫處改 `AppContainer.shared.x`。
     例外：`LibraryIndex.shared` 是 HubStore 模組內部的快取（不 public、不是可注入的相依）。

### dev 版（重構期間與正式版並存）

重構期間**一律跑 `scripts/install-dev.sh`，不跑 `install-mac.sh`**。它用 `Dev` build
configuration 產出 `/Applications/ResearchHub Dev.app`（bundle id `com.ken.ResearchHub.dev`、
URL scheme `researchhub-dev://`、橘色 AccentColor），不碰、不關正式版。
資料也分開：第一次執行會把 iCloud 資料夾複製到 `~/ResearchHubLibrary-dev/`，dev 版第一次啟動
選這個資料夾；之後執行不再覆蓋。dev 版的 LaTeX 小幫手裝在
`~/Library/Application Scripts/com.ken.ResearchHub.dev/`。

全部完成後收尾：跑一次 `scripts/install-mac.sh` 替換正式版；
`rm -rf "/Applications/ResearchHub Dev.app"` 並用 `lsregister -u` 反註冊
（路徑見 `install-dev.sh` 的 `LSREG`）；`~/ResearchHubLibrary-dev` 由使用者決定是否刪。

## 7. 未決事項

- 日記時間軸預設方向（暫定最新在上）。
- ~~記帳是否需要獨立分頁~~（2026-10-29 定案：獨立分頁＋首頁卡；編輯仍只在日記裡）。
- `.hub/contract-version` 的升級策略：舊版 app 遇到新契約是拒開還是唯讀。
  （2026-10-23 暫定：警告但照開，`errorMessage` 顯示一次；真的要拒開時改 `FileSystemStore.checkContractVersion`。）
