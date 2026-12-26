import Foundation
import HubCore

/// 一天日記裡的待辦，整理成行事曆三種檢視要問的事：這段做了沒、還有哪些沒排時段的待辦。
///
/// 事件與日記行以標題對應（剝掉行首的「10:00–12:00」後相同）。同一天有兩段同名的
/// （「proposal」早上一段、下午一段）時，先挑時刻也一樣的那一行。
public nonisolated struct JournalDayDigest: Sendable {
    public enum LineState: Equatable, Sendable {
        /// 日記裡沒有對應的待辦
        case absent
        case open, done
    }

    private struct Line: Sendable {
        let cleanText: String
        let isTimed: Bool
        let isDone: Bool
        /// 這一行記的已投入幾顆番茄（`@pomo(n)`）
        let pomodoros: Int
    }

    /// 剝掉時段的標題 → 對應的行
    private let linesByTitle: [String: [Line]]
    /// 沒排時段的待辦，沒做的在前。底下掛在時段行的子待辦不算（它們跟著那一段）。
    public let looseTodos: [TodoLine]
    /// 要排進行事曆的待辦：還沒做、還沒排。只算最外層的；每逢週幾就出現的（`@every`）是習慣，不列。
    public let todosToSchedule: [TodoLine]

    public init(_ todos: [TodoLine]) {
        var byTitle: [String: [Line]] = [:]
        var loose: [TodoLine] = []
        /// 目前在哪個時段行底下（那一行的縮排）；比它縮得更深的都是它的子項
        var timedIndent: Int?
        for todo in todos {
            let text = todo.meta.cleanText.trimmingCharacters(in: .whitespaces)
            let title = FileSystemStore.strippingTimeRange(text)
            let isTimed = title != text
            byTitle[title, default: []].append(Line(cleanText: text, isTimed: isTimed, isDone: todo.done, pomodoros: todo.meta.pomoDone ?? 0))

            if let indent = timedIndent, todo.indent > indent { continue }
            timedIndent = isTimed ? todo.indent : nil
            if !isTimed { loose.append(todo) }
        }
        linesByTitle = byTitle
        looseTodos = loose.filter { !$0.done } + loose.filter(\.done)
        todosToSchedule = TodoTree.unscheduled(todos)
            .filter { $0.depth == 0 && $0.todo.meta.everyWeekdays == nil }.map(\.todo)
    }

    public init(text: String) { self.init(LibraryIndex.parse(text)) }

    public func state(of event: CalendarEvent) -> LineState {
        guard let (line, lines) = matched(event) else { return .absent }
        // 另外寫了一行同名、沒寫時間的待辦而且勾了，也算做完；勾的是另一個時段就不算
        return line.isDone || lines.contains { !$0.isTimed && $0.isDone } ? .done : .open
    }

    /// 日記那一行記了番茄（`@pomo(n)`）
    public func hasLoggedPomodoros(_ event: CalendarEvent) -> Bool { (matched(event)?.line.pomodoros ?? 0) > 0 }

    /// 事件對應的那一行，與所有同標題的行
    private func matched(_ event: CalendarEvent) -> (line: Line, all: [Line])? {
        let title = event.title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, let lines = linesByTitle[title] else { return nil }
        let exact = FileSystemStore.plannedCleanText(for: event)
        return (lines.first { $0.cleanText == exact } ?? lines.first(where: \.isTimed) ?? lines[0], lines)
    }

    /// 畫在行事曆上的狀態。過了沒做 = 時間過了、日記裡有這一行而且沒勾。
    public func status(of event: CalendarEvent, now: Date) -> PlanSessionStatus {
        let state = state(of: event)
        if state == .done { return .done }
        guard !event.isAllDay, event.end <= now else { return .upcoming }
        return state == .open ? .missed : .past
    }
}
