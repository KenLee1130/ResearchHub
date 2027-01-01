import Foundation
import HubCore

// 行程視窗的「內容」＝日記裡那一行待辦底下的折疊內容。
//
//   內容：1. 記下來        日記：- [ ] 09:00–10:30 寫流程 @est(90m)
//         2. 畫成圖
//                                  1. 記下來
//                                  2. 畫成圖
//
// 待辦底下只要有縮排的內容，編輯器就把它畫成可折疊的待辦，不需要別的語法。
// 日記裡有內容時以日記為準：打開視窗看到的是日記現在的樣子，存檔就把視窗裡的整份寫回去，
// 所以再改幾次都是同一份，日記裡自己加的字也看得到、不會被蓋掉。

/// 內容文字 ↔ 日記裡縮排的那幾行。純計算。
nonisolated enum TodoDetails {
    /// 日記的折疊內容 → 視窗裡的文字：拿掉縮排、段落間的空行、編輯器加的跳脫反斜線。
    static func text(fromBody body: [String]) -> String {
        shownLines(of: dedented(body)).map { $0.shown }.joined(separator: "\n")
    }

    /// 視窗裡的文字 → 日記的折疊內容（不含縮排）。
    /// 沒改到的行沿用 `old` 裡的原文，編輯器加的跳脫字元才不會掉。
    static func body(from text: String, keeping old: [String] = []) -> [String] {
        let raw = Dictionary(shownLines(of: dedented(old)).map { ($0.shown, $0.raw) }, uniquingKeysWith: { first, _ in first })
        var out: [String] = []
        var block = VerbatimBlock()
        for line in text.components(separatedBy: .newlines) {
            let wasInside = block.isOpen
            block.read(line)
            if wasInside { out.append(line); continue }
            guard !TodoTree.isBlank(line) else { continue }
            // Markdown 會把相鄰的兩行文字併成一段，所以中間空一行；清單、表格、引用則要連在一起
            if let previous = out.last, !staysTogether(previous, line) { out.append("") }
            out.append(raw[line] ?? line)
        }
        while let last = out.last, TodoTree.isBlank(last) { out.removeLast() }
        return out
    }

    /// 只比內容：不看縮排、清單符號、編號、勾了沒。
    static func key(_ line: String) -> String {
        line.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"^(?:[-*+]|\d+[.)])\s+(?:\[.\]\s+)?"#, with: "", options: .regularExpression)
    }

    // MARK: - 細節

    /// 程式碼（```）與數學（$$）區塊裡的行要一字不動，空行也留著
    private struct VerbatimBlock {
        private var closing: String?
        var isOpen: Bool { closing != nil }

        mutating func read(_ line: String) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if let closing {
                if closing == "$$" ? t.hasSuffix(closing) : t.hasPrefix(closing) { self.closing = nil }
            } else if let fence = ["```", "~~~"].first(where: { t.hasPrefix($0) }) {
                closing = fence
            } else if t.hasPrefix("$$"), t.count < 4 || !t.hasSuffix("$$") {
                closing = "$$"
            }
        }
    }

    private static func shownLines(of body: [String]) -> [(shown: String, raw: String)] {
        var block = VerbatimBlock()
        return body.compactMap { line -> (shown: String, raw: String)? in
            let wasInside = block.isOpen
            block.read(line)
            if wasInside || block.isOpen { return (line, line) }
            return TodoTree.isBlank(line) ? nil : (unescaped(line), line)
        }
    }

    /// 編輯器存檔時會把 `[x]` 寫成 `\[x\]`；有公式的行不碰（那裡的反斜線是 LaTeX）
    private static func unescaped(_ line: String) -> String {
        guard !line.contains("$") else { return line }
        return line.replacingOccurrences(of: #"\\([\[\]*_~`\\])"#, with: "$1", options: .regularExpression)
    }

    private static func staysTogether(_ a: String, _ b: String) -> Bool {
        func isList(_ s: String) -> Bool {
            s.range(of: #"^\s*(?:[-*+]|\d+[.)])\s"#, options: .regularExpression) != nil
        }
        func both(_ mark: String) -> Bool {
            [a, b].allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix(mark) }
        }
        return (isList(a) && isList(b)) || both("|") || both(">")
    }

    /// 整段往左靠，裡面的相對縮排不變
    static func dedented(_ lines: [String]) -> [String] {
        let shared = lines.filter { !TodoTree.isBlank($0) }.map(TodoTree.indent).min() ?? 0
        return lines.map { dropping(shared, from: $0) }
    }

    private static func dropping(_ width: Int, from line: String) -> String {
        var rest = Substring(line)
        var dropped = 0
        while dropped < width, let c = rest.first, c == " " || c == "\t" {
            dropped += c == "\t" ? 4 : 1
            rest.removeFirst()
        }
        return String(rest)
    }
}

// MARK: - 事件 ↔ 日記

extension FileSystemStore {
    /// 日記裡這個事件那一行底下的內容；沒有那一行回 nil，有那一行但底下沒東西回空字串。
    nonisolated static func plannedDetails(of event: CalendarEvent, in text: String) -> String? {
        let lines = text.components(separatedBy: "\n")
        guard let i = plannedLineIndex(of: event, in: lines) else { return nil }
        return TodoDetails.text(fromBody: detailLines(of: i, in: lines))
    }

    /// 打開行程視窗時「內容」要放什麼：日記有寫就用日記的。
    /// 只存在事件那邊的行（舊版寫的、手機上改的）接在後面，存檔前看得到，不會默默不見。
    public nonisolated static func editableNotes(of event: CalendarEvent, in text: String) -> String {
        guard let details = plannedDetails(of: event, in: text), !details.isEmpty else { return event.notes }
        guard event.repeatRule == nil else { return details }   // 重複的事件備註是整個系列共用的，不混進這一天
        let present = Set(details.components(separatedBy: "\n").map(TodoDetails.key))
        let missing = ownNotes(of: event).components(separatedBy: "\n")
            .filter { !TodoTree.isBlank($0) && !present.contains(TodoDetails.key($0)) }
        return ([details] + missing).joined(separator: "\n")
    }

    /// 同上，讀那天的檔案
    public func editableNotes(of event: CalendarEvent) -> String {
        Self.editableNotes(of: event, in: journalURL(for: event.start).flatMap(Self.safeRead) ?? "")
    }

    /// 在行程視窗按了儲存（同一天）→ 日記文字：時間、標題換新的，「內容」放進那一行底下。沒有變回 nil。
    /// `old` 是打開視窗時的樣子、`new` 是按儲存時的樣子；重複事件傳那一次，不是系列的第一次。
    public nonisolated static func applyingEventEdit(from old: CalendarEvent, to new: CalendarEvent,
                                                     in text: String, calendar: Calendar = .current) -> String? {
        let retimed = retimingPlannedLine(from: old, to: new, in: text, calendar: calendar) ?? text
        let updated = settingDetails(from: old, to: new, in: retimed) ?? retimed
        return updated == text ? nil : updated
    }

    /// 同上，直接改檔案；換到別天也可以。那天正開在編輯器裡時用 `applyingEventEdit`。
    public func saveEventEdit(from old: CalendarEvent, to new: CalendarEvent) {
        syncPlannedLine(from: old, to: new)
        rewriteJournal(on: new.start) { Self.settingDetails(from: old, to: new, in: $0) }
    }

    /// 把「內容」放進那一行底下。勾選、時間、標記都在那一行上，不會動到。沒有那一行、或內容一樣，回 nil。
    nonisolated static func settingDetails(from old: CalendarEvent, to new: CalendarEvent, in text: String) -> String? {
        // 重複事件：備註沒改就不寫，免得只調時間卻把上週的細項放進這週的日記
        guard new.repeatRule == nil || new.notes != old.notes else { return nil }
        var lines = text.components(separatedBy: "\n")
        // 重複事件改了標題，那一天的行還是舊標題
        guard let i = plannedLineIndex(of: new, in: lines) ?? plannedLineIndex(of: old, in: lines) else { return nil }
        let current = detailLines(of: i, in: lines)
        let notes = ownNotes(of: new)
        guard TodoDetails.text(fromBody: TodoDetails.body(from: notes)) != TodoDetails.text(fromBody: current) else { return nil }

        let indent = String(repeating: " ", count: TodoTree.indent(lines[i]) + 2)
        var body = TodoDetails.body(from: notes, keeping: current).map { TodoTree.isBlank($0) ? "" : indent + $0 }
        if !body.isEmpty { body.insert("", at: 0) }   // 沒有空行的話，第一行文字會被併進標題
        let next = i + 1 + current.count
        if !body.isEmpty, next < lines.count, !TodoTree.isBlank(lines[next]) { body.append("") }
        lines.replaceSubrange(i + 1..<next, with: body)
        return lines.joined(separator: "\n")
    }

    /// 把收回去的一段放回日記：同一天還留著它那一行（底下寫了東西所以沒刪）就補回時段，否則新增一行。
    public nonisolated static func restoringPlannedLine(for event: CalendarEvent, in text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard !event.isAllDay, let i = lines.indices.first(where: { i in
            guard let body = TodoTree.body(of: lines[i]), !TodoTree.isChecked(lines[i]),
                  !detailLines(of: i, in: lines).isEmpty else { return false }
            return TodoMeta.parse(body).cleanText.trimmingCharacters(in: .whitespaces)
                == event.title.trimmingCharacters(in: .whitespaces)
        }) else { return insertingPlannedLines([plannedLine(for: event)], into: text) }
        lines[i] = retimedPlannedLine(lines[i], to: event)
        return normalizingPlan(lines).joined(separator: "\n")
    }

    /// 事件自己的備註，不含「規劃」自動寫的那句說明
    nonisolated static func ownNotes(of event: CalendarEvent) -> String {
        event.notes.components(separatedBy: .newlines)
            .filter { !PlanScheduler.isGeneratedNote($0) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func detailLines(of i: Int, in lines: [String]) -> [String] {
        Array(lines[(i + 1)..<(TodoTree.subtreeEnd(of: i, in: lines) + 1)])
    }
}

extension JournalEventSync {
    /// 在日記裡改了折疊內容 → 事件的備註跟著改（手機的行程列表、匯出的行事曆看的是備註）。
    ///
    /// 只動「本來就一樣」或備註是空的；兩邊本來就不同的留給行程視窗合併（`editableNotes`）。
    /// - Parameters:
    ///   - events: 這天跟日記某一行對上的事件
    ///   - seen: 上一次看到的內容（這個函式回傳的 `seen`）；剛打開這天給空的
    public static func detailChanges(in text: String, events: [CalendarEvent],
                                     seen: [UUID: String]) -> (notes: [UUID: String], seen: [UUID: String]) {
        var notes: [UUID: String] = [:]
        var now = seen   // 標題改到一半、暫時對不上的，留著上次看到的
        for event in events where event.repeatRule == nil {
            guard let details = FileSystemStore.plannedDetails(of: event, in: text) else { continue }
            now[event.id] = details
            let own = TodoDetails.text(fromBody: TodoDetails.body(from: FileSystemStore.ownNotes(of: event)))
            if details != own, own.isEmpty || own == seen[event.id] { notes[event.id] = details }
        }
        return (notes, now)
    }
}
