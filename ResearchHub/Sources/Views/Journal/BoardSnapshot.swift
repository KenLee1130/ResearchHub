#if os(macOS)
import SwiftUI
import HubCore
import HubStore

/// 行事曆上的一段（重複行程已展開成那一次）。
struct BoardSession: Identifiable, Equatable {
    let event: CalendarEvent
    let style: SessionStyle
    /// 過了沒做，而且已經退回清單
    let isReturned: Bool
    /// 重複行程的每一次事件 id 相同，加上開始時刻才分得開
    var id: String { "\(event.id.uuidString)-\(event.start.timeIntervalSince1970)" }

    static func == (a: BoardSession, b: BoardSession) -> Bool {
        a.event == b.event && a.style == b.style && a.isReturned == b.isReturned
    }
}

/// 一天要顯示的東西。
struct BoardDay: Identifiable {
    let date: Date
    /// 全天的在前，再照開始時間
    let sessions: [BoardSession]
    /// 沒排時段的待辦，沒做的在前
    let todos: [TodoLine]
    let focusMinutes: Int
    /// 那些專注值幾顆番茄
    let tomatoes: Double
    /// 那天更新過的筆記
    let notes: [String]
    var id: Date { date }

    var plannedMinutes: Int {
        sessions.reduce(0) { $0 + ($1.event.isAllDay ? 0 : Int($1.event.end.timeIntervalSince($1.event.start) / 60)) }
    }
}

/// 畫面上這幾天與左邊清單的資料，一次算好。
/// 拖曳時每個滑鼠移動都會重畫，不能在畫的時候去讀日記檔；資料變了才重算。
struct BoardSnapshot {
    var days: [BoardDay] = []
    var rows: [PlanListRow] = []

    @MainActor
    static func make(dates: [Date], shown: ClosedRange<Date>, events: EventStore, store: FileSystemStore,
                     items: PlanItemStore, pomodoro: PomodoroModel, notes: [Date: [String]], now: Date) -> BoardSnapshot {
        let calendar = Calendar.current
        var digests: [Date: JournalDayDigest] = [:]
        func digest(_ date: Date) -> JournalDayDigest {
            let day = calendar.startOfDay(for: date)
            if let known = digests[day] { return known }
            let made = store.dayDigest(on: day)
            digests[day] = made
            return made
        }
        let days = dates.map { date in
            let digest = digest(date)
            let focused = focus(on: date, pomodoro: pomodoro, now: now)
            return BoardDay(
                date: date,
                sessions: events.events(on: date).map { event in
                    // 跨日行程的狀態看它開始那天的日記
                    let own = calendar.isDate(event.start, inSameDayAs: date) ? digest : store.dayDigest(on: event.start)
                    return BoardSession(
                        event: event,
                        style: SessionStyle(event: event, status: own.status(of: event, now: now),
                                            focus: SessionStyle.focus(of: event, digest: own, pomodoro: pomodoro, now: now),
                                            items: items.file, tag: events.tag(for: event.tagID)),
                        isReturned: items.file.returned.contains(event.id))
                },
                todos: digest.looseTodos,
                focusMinutes: focused.minutes, tomatoes: focused.tomatoes,
                notes: notes[calendar.startOfDay(for: date)] ?? [])
        }
        let rows = PlanListRow.rows(file: items.file, events: events.events,
                                    journal: .init(openTodos: openTodos(until: shown.upperBound, now: now, digest: digest),
                                                   hasLine: { digest($0.start).state(of: $0) != .absent }),
                                    shown: shown, today: now,
                                    isDone: { digest($0.start).state(of: $0) == .done })
        return BoardSnapshot(days: days, rows: rows)
    }

    /// 今天到畫面上最後一天，日記裡還沒排時段的待辦
    static func openTodos(until last: Date, now: Date, digest: (Date) -> JournalDayDigest) -> [(title: String, day: Date)] {
        let calendar = Calendar.current
        var result: [(title: String, day: Date)] = []
        var day = calendar.startOfDay(for: now)
        let end = max(last, day)
        while day <= end {
            for todo in digest(day).todosToSchedule {
                result.append((title: todo.meta.cleanText.trimmingCharacters(in: .whitespaces), day: day))
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    /// 手機和 Mac 同時開著同一段會重疊，先合併再加總
    private static func focus(on day: Date, pomodoro: PomodoroModel, now: Date) -> (minutes: Int, tomatoes: Double) {
        var end = Date.distantPast
        var seconds = 0.0, tomatoes = 0.0
        for span in pomodoro.focusSpans(on: day, now: now) where span.end > end {
            let start = max(span.start, end)
            seconds += span.end.timeIntervalSince(start)
            tomatoes += TomatoVine.Stretch(start: start, end: span.end, isFlow: span.isFlow).tomatoes
            end = span.end
        }
        return (Int(seconds / 60), tomatoes)
    }

    func day(_ date: Date?) -> BoardDay? {
        guard let date else { return nil }
        return days.first { Calendar.current.isDate($0.date, inSameDayAs: date) }
    }
}
#endif
