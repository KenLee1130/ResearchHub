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
