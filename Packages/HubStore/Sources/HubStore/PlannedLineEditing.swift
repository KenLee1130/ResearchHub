import Foundation
import HubCore

// 行事曆上直接打勾、把一段收回清單時，日記裡對應的那一行怎麼改。
// 都是「舊文字 → 新文字」：那天正開在編輯器裡就換編輯器的文字，否則交給 `rewriteJournal` 寫檔。

extension FileSystemStore {
    /// 這個事件對應的待辦是第幾行：先找時刻與標題都一樣的，再找標題一樣的（時間後來改過）。
    nonisolated static func plannedLineIndex(of event: CalendarEvent, in lines: [String]) -> Int? {
        let title = event.title.trimmingCharacters(in: .whitespaces)
        let exact = plannedCleanText(for: event)
        var sameTitle: Int?
        for (i, line) in lines.enumerated() {
            guard let body = todoBody(of: line.trimmingCharacters(in: .whitespaces)) else { continue }
            let text = TodoMeta.parse(body).cleanText.trimmingCharacters(in: .whitespaces)
            if text == exact { return i }
            if sameTitle == nil, strippingTimeRange(text) == title { sameTitle = i }
        }
        return sameTitle
    }

    /// 勾掉／取消勾掉這一段。日記裡還沒有這一行就補進最上面的規劃段。
    public nonisolated static func settingPlannedEvent(_ event: CalendarEvent, done: Bool, in text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let i = plannedLineIndex(of: event, in: lines) else {
            let line = plannedLine(for: event)
            return insertingPlannedLines([done ? TodoTree.settingChecked(line, true) : line], into: text)
        }
        lines[i] = TodoTree.settingChecked(lines[i], done)
        return TodoTree.syncingParentChecks(lines, changed: i).joined(separator: "\n")
    }

    /// 把這一段從日記拿掉。底下寫了東西的只拿掉時段，不然會連那些內容一起不見。找不到那一行回 nil。
    public nonisolated static func removingPlannedLine(for event: CalendarEvent, in text: String) -> String? {
        var lines = text.components(separatedBy: "\n")
        guard let i = plannedLineIndex(of: event, in: lines) else { return nil }
        guard TodoTree.subtreeEnd(of: i, in: lines) == i else {
            return JournalEventSync.unscheduling(event, in: text)
        }
        lines = TodoTree.removing(i...i, from: lines)
        return removingEmptyPlannedSection(lines).joined(separator: "\n")
    }

    /// 同一天日記裡那行還沒排時段的待辦，就地排成這一段（標記、底下的內容都留著）。沒有那一行回 nil。
    public nonisolated static func schedulingTodo(titled title: String, as event: CalendarEvent, in text: String) -> String? {
        todoToSchedule(titled: title, in: text).flatMap { schedulingTodo($0, as: event, in: text) }
    }

    /// 把那行待辦連同底下的內容從這天拿走，好放到別天。
    /// 有日期標記的（`@due`、`@from`、`@on`、`@remind`）留在原地：那是 app 照日期放的，拿走了又會補回來。
    public nonisolated static func takingTodo(titled title: String, from text: String) -> (rest: String, block: [String])? {
        guard let todo = todoToSchedule(titled: title, in: text),
              todo.meta.due == nil, todo.meta.from == nil, todo.meta.onDates == nil, todo.meta.remind == nil else { return nil }
        let lines = text.components(separatedBy: "\n")
        let range = todo.lineIndex...TodoTree.subtreeEnd(of: todo.lineIndex, in: lines)
        let rest = removingEmptyPlannedSection(TodoTree.removing(range, from: lines))
        return (rest.joined(separator: "\n"), Array(lines[range]))
    }

    /// 拿走的待辦放進另一天的規劃段，換成這一段的時間。
    public nonisolated static func insertingTodo(_ block: [String], as event: CalendarEvent, into text: String) -> String {
        insertingPlannedLines([retimedPlannedLine(block[0], to: event)] + block.dropFirst(), into: text)
    }

    private nonisolated static func todoToSchedule(titled title: String, in text: String) -> TodoLine? {
        JournalDayDigest(text: text).todosToSchedule.first {
            $0.meta.cleanText.trimmingCharacters(in: .whitespaces) == title
        }
    }

    /// 要在某天多寫一行同名的時段之前，先把那天「規劃」的重複時段補進來。
    /// 打開那天時，有同名的行就不會補重複時段（`seedingRepeatedPlans`），對齊時又會以為那一次被刪掉而跳過。
    public nonisolated static func seedingOccurrences(_ occurrences: [CalendarEvent], in text: String) -> String {
        let written = Set(text.components(separatedBy: "\n").compactMap { line in
            TodoTree.body(of: line).map { TodoMeta.parse($0).cleanText.trimmingCharacters(in: .whitespaces) }
        })
        let missing = occurrences.filter { !written.contains(plannedCleanText(for: $0)) }
        return missing.isEmpty ? text : insertingPlannedLines(missing.map { plannedLine(for: $0) }, into: text)
    }

    /// 勾掉／取消勾掉某天日記的一行待辦（連同母項的勾選）。行號對不上（檔案剛被改過）回 nil。
    public nonisolated static func settingTodo(_ todo: TodoLine, done: Bool, in text: String) -> String? {
        var lines = text.components(separatedBy: "\n")
        guard todo.lineIndex < lines.count,
              let body = todoBody(of: lines[todo.lineIndex].trimmingCharacters(in: .whitespaces)),
              body.trimmingCharacters(in: .whitespaces) == todo.text else { return nil }
        lines[todo.lineIndex] = TodoTree.settingChecked(lines[todo.lineIndex], done)
        return TodoTree.syncingParentChecks(lines, changed: todo.lineIndex).joined(separator: "\n")
    }
}
