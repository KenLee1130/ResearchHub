# ResearchHub

macOS + iOS SwiftUI app（日記 + 筆記 + 事件 + 番茄鐘）。所有資料都是純文字檔，
Claude 可以直接讀寫下列檔案來參與工作流程。

> 程式碼結構（套件分層、命令路由、搜尋 scope、擴充功能模板、重構順序）見
> `docs/ARCHITECTURE.md`；改 code 前先對照該文件決定改動歸哪個套件。

> ⚠️ **本 repo 只有程式碼。使用者的資料（根資料夾）在
> `~/Library/Mobile Documents/com~apple~CloudDocs/ResearchHubLibrary/`**
> （iCloud Drive，Mac 與 iPhone 共用）。下表的相對路徑都以那裡為準；
> **不要**在 repo 目錄下建立或讀寫 `.hub/`、`Journal/`、`Notes/`。

## 資料佈局（Claude 介入接口）

| 路徑 | 內容 | Claude 可做的事 |
|---|---|---|
| `Journal/yyyy/MM/yyyy-MM-dd.md` | 每日日記，待辦格式 `- [ ] 文字`／完成 `- [x]`／已放棄 `- [-]`。帶 @due/@every 的待辦每天由 app **播出獨立副本**在當天日記——各天互相獨立，勾掉只代表那一天；同文字多日出現屬正常，不列入拖延統計（`- [>]` 為早期遺留標記，忽略即可） | 讀取分析；**不要**主動改寫歷史日記 |
| （待辦標記語法） | `- [ ] 文字 !high @from(7/5) @due(7/10) @every(mon,thu) @remind(7/20 09:00) @est(3h) @line(A)`：`@due` 每天播獨立副本直到到期（含）、`@from` 界定開始日（單獨用＝只在那天出現）、`@every` 每逢週幾出現、`@on(7/10,7/14)` 只在列出的日期出現（不連續工作）、`@remind` 到時推播、`@est` 預估時長（日記裡渲染成蕃茄進度條，格數 = est ÷ 蕃茄鐘設定的專注分鐘）、`@pomo(n)` 任務自身已投入顆數（進度條 ＋/− 按鈕改的就是它，與蕃茄鐘統計無關）、`@line` 主線歸屬。只寫 `M/d` 的日期，年份看那行字寫在哪天的日記（已過半年以上＝下一年、十個月以後才到＝上一年），要指定就寫 `2027/7/10`。白名單制，其他 @ 內容不受影響。編輯器裡打 /command 進入命令列（/todo 新增、/list 開任務總覽） | 排程時把 `!high` 與快到期的排前面、用 `@est` 配時段長度；週檢討按 line 分線統計 |
| （記帳標記語法） | 日記任一行可帶 `@spend(金額, 類別)`：`- 午餐 @spend(120, 餐費)`、`- [x] 買書 @spend(450, 書籍)`、`@spend(80)`（沒類別＝未分類）。金額是純數字（可小數，**不要**千分位逗號）、一行可多個。類別白名單在 `.hub/ledger-categories.json`（`{"categories":[…]}`，app 第一次寫預設）；對不上清單的照原名計數並在首頁提示。編輯器命令列 `/spend 120 餐費 午餐` 會寫成這格式；「記帳」分頁按月看明細、類別、趨勢（只讀） | 讀取彙總；insights 可提醒異常支出，**不要**改日記裡的金額 |
| （規劃寫進日記） | 行事曆「＋」規劃好的時段也會寫進各天日記**最上面**一段待辦：`- [ ] 10:00–12:00 期中考 複習 1/5 @est(2h)`，用 `---` 跟下面的內容隔開；已有這一段就接在後面。規劃的時段設了重複（如每週一次到考試前），之後輪到的每一天打開那天日記時也會補上同一行（今天以後才補；已有同標題的行就不補；一般重複事件不補；每天每段只補一次，補過的記在 `.hub/plan-seeded.json`，app 自己寫）。在日記把這一行改了標題或時間，重複系列那一天就改成日記寫的（系列記下 `repeat.skip` 跳過那天，另存一段沿用同標籤、同 `planID` 的事件）；刪掉或放棄那一行就只跳過那天。日記分頁的時間軸把待辦拖成事件時也是同一格式（原本那行搬進這段、其他標記保留）。**反方向也通**（Mac 日記頁）：在日記任何地方打 `- [ ] 16:00-18:00 讀 QIC CP` 就會建事件、改那一行的時段事件跟著改時間、刪掉那一行或拿掉時段事件跟著刪；比對以標題為準，重複／全天事件不碰，過去的日子只同步被動過的行 | 讀取；這些行是當天的時段安排，排程時沿用。代排今天／之後的時段時，寫 `events.json` 與日記行兩邊標題要一致（只寫日記行也可以，Mac 打開那天會補事件） |
| `Notes/**/*.md` | 筆記（資料夾 = 分類，`assets/` 是圖片附件） | 讀取；可餵給 Claude project 當知識庫 |
| `.hub/events.json` | 行事曆事件與標籤（`title`、`notes`、`start`、`end` ISO8601、`isAllDay`、`tagID`）。`notes`（視窗裡的「內容」）與日記那一行待辦底下縮排的內容是同一份：在視窗存檔會寫進日記、在 Mac 日記頁改了會寫回 `notes`；兩邊不同時以日記為準。「規劃」排出的時段多帶 `planID`（同一目標共用）與 `planTitle`（目標名，如「期中考」），一般事件沒有這兩個欄位。重複事件多 `repeat: {frequency: daily\|weekly\|monthly\|yearly, interval?, until?, skip?}`，`start`／`end` 是第一次，之後由 app 展開；`skip` 是跳過的日子（那幾天的那一次不算） | 可代使用者新增／修改事件；也可代排規劃：自取一個 UUID 當 `planID`，每段標題如「期中考 複習 1/5」，避開既有事件、避開 23:00–08:00 |
| `.hub/plan-items.json` | 日記月／週檢視左邊「要排的事」清單：`{items: [{id, title, colorHex?, icon?, redo?}], icons, hidden, returned}`。`id` 就是排出去那些事件的 `planID`，時數由 `events.json` 加總，不存預估。`icon` 省略＝照名稱自動選。過了沒做而退回的事件 id 記在 `returned`，事件本身留著（執行率要算）。日記裡打的、今天以後還沒做完的待辦也會列在這份清單上，但那是 app 從日記與 `events.json` 當場算的，不在這個檔裡 | 可往 `items` 加 `{ "title": "…" }` 讓使用者自己拖去排；代排時事件的 `planID` 用那件事的 `id`。`hidden`／`returned`／`redo` 由 app 管，不要改 |
| `.hub/todos.json` | 首頁「一般待辦」與垃圾桶：`{ "todos": [...], "trash": [...] }` | 可新增待辦、把放棄的項目搬進 `trash` |
| `.hub/journal-meta.json` | 日記回顧旁車檔，鍵是 `yyyy-MM-dd`：`{"2026-10-11": {"kind": "log"\|"reflective", "mood": -2..2, "themes": ["…"]}}`。app 自己會把每天分成流水帳（待辦為主）或心得（散文、有感受）；檔裡的 `kind` 覆寫它，`mood`／`themes` 只來自這個檔。app 只讀不寫 | **做 insights 時順手補**：掃最近的日記，給每天 `mood`（-2…2）與 2–4 個 `themes`，心得日也可明寫 `kind`；以 key 合併寫回，不要刪別天 |
| `.hub/claude/insights.json` | Claude 寫給使用者的觀察與鼓勵，顯示在首頁「Claude 觀察」區 | **這是 Claude 的主要輸出口**，見下方格式 |
| `Pomodoro/pomodoro.json` | 番茄鐘紀錄。`kind:"flow"` 是無限模式（正向計時）：`minutes` 只算工作時間，`awaySpans` 是離開蕃茄鐘畫面／暫停的時段；`tracks` 是那段聽的歌（Spotify）。`Pomodoro/live-<裝置>.json` 是各裝置「正在專注」的即時狀態（app 自己寫）；`Pomodoro/flow.json` 是 Mac／iPhone 共用的那段無限模式（一台開始另一台接著用，按結束的那台寫紀錄；app 自己寫） | 讀取統計；`tracks` 可拿來看「聽什麼音樂時最專注」 |

所有 JSON 的日期都是 ISO8601 字串；缺欄位可容忍（app 解碼會補預設值）。
改 JSON 後不用重啟 app——首頁每次出現時會重新讀檔。

## 對外橋樑（不限 Claude，任何工具皆可用）

- **資料契約隨資料夾走**：app 會在根資料夾自動生成 `.hub/README.md`（英文版接口說明），
  外部工具不需要讀本 repo 的 CLAUDE.md 也能整合。
- **URL scheme**：`open "researchhub://note?path=<相對 Notes/ 的路徑>"` 開筆記、
  `open "researchhub://journal?date=YYYY-MM-DD"` 開日記（省略 date = 今天）。
  Claude 在報告裡引用筆記時可以直接給這種連結。
- **行事曆**：日記分頁可把全部事件匯出成標準 `.ics`（Apple／Google 行事曆可匯入）。
- **Zotero**：本地 API 埠可在設定調整（預設 23119），不再寫死。

## insights.json 格式

> 語言：`message`／`schedule` 跟隨使用者的介面語言（app 是中英雙語；
> 使用者日記用什麼語言就用什麼語言寫，目前預設繁體中文）。

```json
{
  "updatedAt": "2026-07-02T10:00:00Z",
  "message": "顯示在首頁的一段話（觀察 + 鼓勵，繁體中文，2–4 句）",
  "schedule": "可選。今日排程建議（多行文字），顯示在首頁「今日排程建議」區塊"
}
```

### schedule 的產生方式（Claude 排程建議）

使用者習慣前一晚把隔天要做的事寫進隔天的日記（`- [ ]` 待辦）。Claude 排程時：

1. 讀當天日記的未完成待辦（沒有就看昨天剩下的）。
2. 讀 `Pomodoro/pomodoro.json` 統計每小時完成顆數，找出高產時段。
   **注意**：`startedAt == null` 且 plan/done 皆空、時間正午 12:00 整的是舊資料補登，要排除。
   app 內建同一套統計（首頁「生產力分析」卡，取最近 60 天、依開始時刻）。
3. 把最難/最需要動腦的任務排進高產時段，行政瑣事排低谷；3–5 行就好，留白也是行程。
   待辦有 `!high` 或快到期的 `@due` 要優先排。
4. **行格式是可執行的**：`HH:MM–HH:MM 任務內容`（en dash 或 hyphen 皆可）。
   使用者按首頁「加入行事曆」會把符合此格式的行直接建成當天事件，
   所以任務內容要能當事件標題；說明性文字放在不含時間範圍的行（會被略過）。
   另外首頁 hero 有「規劃明天」儀式：使用者晚上會看著 Claude 建議寫明天的日記。

## 重複待辦的規則（app 內建，Claude 撰寫 insights 時請沿用同一口徑）

- 同一句 `- [ ] 文字`（trim 後全字相同）出現在 **≥ 2 天**的日記 → 首頁列為「重複出現」並顯示次數。
- **≥ 3 次**未完成 → 標紅，建議使用者「放棄（進垃圾桶）」或拆小今天做。
- 使用者按「放棄」或「收進一般待辦」時，app 會把日記中的複本改成 `- [-]`（已放棄標記），
  之後不再列入統計。

Claude 更新 insights 時的建議流程：掃 `Journal/` 統計重複未完成待辦 → 對照 `.hub/todos.json`
的 trash（已放棄的不要再提）→ 用鼓勵、不責備的語氣寫 `message`（可點名 1–2 件最該處理的事）
→ 順手把這幾天的 `mood`／`themes` 補進 `.hub/journal-meta.json`（日記分頁「回顧」會顯示）。

## 週檢討（使用者的進度追蹤機制，來源：Notes/Planning/2026~2027 計畫.md）

使用者說「幫我週檢討」（或排程於每週日晚）時，照計畫檔第四節的機制執行：

1. **算四個數字**（資料都在資料夾裡）：
   - 執行率 = 本週「時段」類事件（標籤為 大塊/固定/碎片）中，時間窗口（±15 分鐘）內
     有 ≥1 顆蕃茄鐘的比例（events.json × pomodoro.json；app 首頁也即時顯示同一口徑）
   - artifact 數 = **由你判定**：掃本週日記的已完成項與內文，依計畫檔標準
     （圖/commit/送出的文件/筆記新增一節）列出候選清單並計數，寫進 Log 供使用者否決。
     「讀了很多/想了很久/debug 一整天」不算。待辦若標了 `@line(名字)` 依線歸類，
     沒標就由內容判斷（A=物理 bootstrap、B=ML interpretability）。
   - referee 未關閉 = 審稿清單筆記中未勾的 `- [ ]` 數（審稿期）
   - 空轉週數 = 讀 `.hub/weekly.json` 歷史，artifact=0 則 +1，否則歸零
2. **套修正規則 R1–R5**（見計畫檔），有觸發就在檢討輸出裡明講。
3. **寫回三個地方**：
   - 計畫檔「五、Weekly Log」補一行：`YYYY-Www | 執行率 x/y | artifact: … | referee 剩 n | 空轉 n | 借用 是/否 | 備註`
   - `.hub/weekly.json` append 同樣數字，schema：
     `[{week:"2026-W28", executed, planned, artifacts, refereeOpen, idleWeeks}]`
     （app 首頁「本週檢視」卡會讀最後一筆顯示）
   - `.hub/claude/insights.json`：檢討摘要（含觸發的規則）＋下週 schedule
4. 語氣照舊：鼓勵不責備；超過範圍的策略調整先問使用者。

### 相關約定
- 排時段 = 行事曆事件掛「大塊」「固定」「碎片」其中一個標籤。
- 待辦可標 `@line(名字)` 標主線歸屬（可選；分線統計用）。
- 每月一次（月初的週日）改用計畫檔的每月檢討清單，取代當週週檢討。

- Xcode 專案：`ResearchHub.xcodeproj`，target `ResearchHub`，synchronized folder group
  （新增 Swift 檔免改 pbxproj）。
- 建置驗證：`xcodebuild -project ResearchHub.xcodeproj -scheme ResearchHub build`
- **macOS 版更新一律跑 `scripts/install-mac.sh`**（build Release → 裝進
  /Applications → 清掉 DerivedData 副本免得 Spotlight 出現多個 ResearchHub → 自動重啟）。
  不要手動 rsync＋提醒使用者重開。
- UI 全部繁體中文；字串走 `Sources/Localizable.xcstrings`。
