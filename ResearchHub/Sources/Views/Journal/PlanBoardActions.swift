#if os(macOS)
import Foundation
import HubCore
import HubStore

/// 月／週檢視的「復原」：每個動作登記自己的反動作。進日檢視就清空（在日記裡改的東西會讓反動作對不上）。
@Observable
final class UndoHistory {
    private var steps: [() -> Void] = []
    var isEmpty: Bool { steps.isEmpty }

    func record(_ undo: @escaping () -> Void) {
        steps.append(undo)
        if steps.count > 50 { steps.removeFirst() }
    }

    func undo() { steps.popLast()?() }
    func clear() { steps = [] }
}

/// 一段行程要複製到哪裡
enum SessionCopy {
    /// 同一天，這段之後（今天的話是現在之後）第一個放得下的空檔
    case nextFreeSlot
    /// 隔天同一時間
    case nextDay
    /// 按住 ⌥ 拖過去放開的位置
    case at(start: Date, end: Date)
}

/// 在月曆、週曆上動一段行程：事件、那天日記的那一行、「要排的事」清單三邊一起改。
///
/// 自己不存狀態，只握著三個 store。日記怎麼寫由 `editJournal` 決定：
/// 那天正開在編輯器裡就改編輯器的文字，否則直接寫檔（見 `JournalView.editJournal`）。
struct PlanBoardActions {
    let events: EventStore
    let store: FileSystemStore
    let items: PlanItemStore
    let history: UndoHistory
    let editJournal: (Date, (String) -> String?) -> Void

    // MARK: - 排進去、移動

    /// 清單上的一件事排進行事曆
    func place(_ row: PlanListRow, start: Date, end: Date) {
        let before = items.file
        // 標籤（大塊／固定／碎片…）沿用這件事上一段的
        var event = CalendarEvent(title: row.title, isAllDay: false, start: start, end: end,
                                  tagID: row.tagID ?? events.tags.first?.id)
        // 日記裡打的事照標題認，不用收進清單檔
        if row.origin == .plan {
            let item = items.adopt(id: row.id, title: row.title, colorHex: colorHex(of: row))
            event.planID = item.id
            event.planTitle = item.title
            items.consumeRedo(item.id)
        }
        let takeBack = place(event, takingTodoFrom: row.openTodoDay)
        history.record { takeBack(); items.restore(before) }
    }

    /// 排進行事曆與日記。日記裡已經有一行同名、還沒排的待辦，就把那一行排進去（寫在別天的就搬過來），
    /// 不另外多寫一行。回傳反動作。
    private func place(_ event: CalendarEvent, takingTodoFrom todoDay: Date?) -> () -> Void {
        var edits: [(day: Date, before: String, after: String)] = []
        func edit(_ day: Date, _ change: (String) -> String?) {
            editJournal(day) { text in
                guard let updated = change(text), updated != text else { return nil }
                edits.append((day, text, updated))
                return updated
            }
        }

        let repeats = events.events(on: event.start).filter {
            $0.repeatRule != nil && $0.planID != nil && !$0.isAllDay && $0.title == event.title
        }
        if !repeats.isEmpty, event.start >= Calendar.current.startOfDay(for: .now) {
            editJournal(event.start) { FileSystemStore.seedingOccurrences(repeats, in: $0) }
        }

        events.add(event)
        if let todoDay, Calendar.current.isDate(todoDay, inSameDayAs: event.start) {
            edit(event.start) {
                FileSystemStore.schedulingTodo(titled: event.title, as: event, in: $0)
                    ?? FileSystemStore.restoringPlannedLine(for: event, in: $0)
            }
        } else {
            var moved: [String]?
            if let todoDay {
                edit(todoDay) {
                    let taken = FileSystemStore.takingTodo(titled: event.title, from: $0)
                    moved = taken?.block
                    return taken?.rest
                }
            }
            edit(event.start) { text in
                moved.map { FileSystemStore.insertingTodo($0, as: event, into: text) }
                    ?? FileSystemStore.restoringPlannedLine(for: event, in: text)
            }
        }

        let done = edits
        return {
            events.delete(event)
            for step in done.reversed() {
                editJournal(step.day) { text in
                    if text == step.after { return step.before }
                    // 之後又被改過：不能整份換回去。原本就是一行待辦的只拿掉時段，不然那件事會不見
                    return todoDay == nil ? FileSystemStore.removingPlannedLine(for: event, in: text)
                        : JournalEventSync.unscheduling(event, in: text)
                }
            }
        }
    }

    /// 同一件事再排一段：名稱、長度、標籤、屬於哪件事都一樣，另外算一段（自己打勾、自己改時間）。
    /// 底下寫的內容留在原本那段，不然同樣的細項會有兩份。重複的行程只複製這一次。
    func duplicate(_ source: CalendarEvent, to target: SessionCopy, now: Date = .now) {
        guard let (start, end) = range(of: source, copiedTo: target, now: now),
              // 同名、同時段已經有一段：日記裡會是同一行，分不出兩段
              !events.events(on: start).contains(where: { $0.title == source.title && $0.start == start && $0.end == end })
        else { return }
        let before = items.file
        let copy = CalendarEvent(title: source.title, isAllDay: false, start: start, end: end,
                                 tagID: source.tagID, planID: source.planID, planTitle: source.planTitle)
        if let item = source.planID { items.consumeRedo(item) }
        let title = source.title.trimmingCharacters(in: .whitespaces)
        let isWritten = store.dayDigest(on: start).todosToSchedule.contains {
            $0.meta.cleanText.trimmingCharacters(in: .whitespaces) == title
        }
        let takeBack = place(copy, takingTodoFrom: isWritten ? start : nil)
        history.record { takeBack(); items.restore(before) }
    }

    private func range(of source: CalendarEvent, copiedTo target: SessionCopy, now: Date) -> (start: Date, end: Date)? {
        let duration = source.end.timeIntervalSince(source.start)
        switch target {
        case .at(let start, let end):
            return (start, end)
        case .nextDay:
            return Calendar.current.date(byAdding: .day, value: 1, to: source.start).map { ($0, $0.addingTimeInterval(duration)) }
        case .nextFreeSlot:
            let quarter = 15.0 * 60
            let nextQuarter = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / quarter).rounded(.up) * quarter)
            let earliest = Calendar.current.isDate(source.start, inSameDayAs: now) ? max(source.end, nextQuarter) : source.end
            let start = PlanPlacement.firstFreeStart(on: source.start, minutes: Int(duration / 60),
                                                     events: events.events(on: source.start), earliest: earliest)
            return (start, start.addingTimeInterval(duration))
        }
    }

    /// 拖到別的時間或別天；重複的行程改的是整個系列的時刻
    func move(_ occurrence: CalendarEvent, start: Date, end: Date) {
        guard start != occurrence.start || end != occurrence.end,
              let old = events.events.first(where: { $0.id == occurrence.id }) else { return }
        var draft = occurrence
        draft.start = start
        draft.end = end
        let moved = events.applyingSeriesDates(draft)
        apply(moved, replacing: old)
        history.record { apply(old, replacing: moved) }
    }

    private func apply(_ new: CalendarEvent, replacing old: CalendarEvent) {
        events.update(new)
        store.syncPlannedLine(from: old, to: new)
    }

    private func add(_ event: CalendarEvent) {
        events.add(event)
        editJournal(event.start) { FileSystemStore.restoringPlannedLine(for: event, in: $0) }
    }

    private func remove(_ event: CalendarEvent) {
        events.delete(event)
        editJournal(event.start) { FileSystemStore.removingPlannedLine(for: event, in: $0) }
    }

    // MARK: - 收回清單

    /// 可以拖回清單的：還沒到的、過了沒做的。做完的、一般行程的過去紀錄、重複系列不收。
    func canReturn(_ session: BoardSession) -> Bool {
        session.event.repeatRule == nil && [.upcoming, .missed].contains(session.style.status)
    }

    /// 退回左邊的清單。還沒到的整段拿掉；過了沒做的留在原地（執行率要算它），只把這件事標成「要重排」。
    func returnToList(_ sessions: [BoardSession]) {
        let sessions = sessions.filter { canReturn($0) }
        guard !sessions.isEmpty else { return }
        let before = items.file
        var removed: [CalendarEvent] = []
        for session in sessions {
            let event = session.event
            let itemID = listItem(for: session).id
            if session.style.status == .missed {
                items.markReturned([event.id], itemID: itemID)
            } else {
                remove(event)
                removed.append(event)
            }
        }
        let taken = removed
        history.record {
            taken.forEach { add($0) }
            items.restore(before)
        }
    }

    /// 這一段屬於清單上的哪件事；還沒有就加一件
    private func listItem(for session: BoardSession) -> PlanItem {
        let event = session.event
        if let id = event.planID {
            return items.adopt(id: id, title: session.style.name, colorHex: events.tag(for: event.tagID)?.colorHex)
        }
        return items.file.item(matching: event.title) ?? items.add(titles: [event.title])[0]
    }

    // MARK: - 勾選

    func setDone(_ event: CalendarEvent, _ done: Bool) {
        editJournal(event.start) { FileSystemStore.settingPlannedEvent(event, done: done, in: $0) }
        history.record {
            editJournal(event.start) { FileSystemStore.settingPlannedEvent(event, done: !done, in: $0) }
        }
    }

    func setDone(_ todo: TodoLine, _ done: Bool, on day: Date) {
        editJournal(day) { FileSystemStore.settingTodo(todo, done: done, in: $0) }
    }

    /// 預覽裡加一件：「16:00-18:00 讀論文」直接排成一段，其他就是一行待辦
    func addTodo(_ text: String, on day: Date) {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        guard let timed = JournalEventSync.timedLines(in: "- [ ] " + text).first else {
            store.appendTodoLine(text, on: day)
            return
        }
        let dayStart = Calendar.current.startOfDay(for: day)
        let item = items.file.item(matching: timed.title)
        let event = CalendarEvent(title: timed.title, isAllDay: false,
                                  start: dayStart.addingTimeInterval(Double(timed.startMinutes) * 60),
                                  end: dayStart.addingTimeInterval(Double(timed.endMinutes) * 60),
                                  tagID: events.tags.first?.id, planID: item?.id, planTitle: item?.title)
        add(event)
        history.record { remove(event) }
    }

    // MARK: - 清單

    func addItems(_ text: String) {
        let titles = PlanItemsFile.titles(from: text)
        guard !titles.isEmpty else { return }
        let before = items.file
        items.add(titles: titles)
        history.record { items.restore(before) }
    }

    /// 從清單拿掉；`includingUpcoming` 連還沒到的段一起刪
    func removeItem(_ row: PlanListRow, upcoming: [CalendarEvent]) {
        let before = items.file
        let today = Calendar.current.startOfDay(for: .now)
        items.remove(row.id, title: row.title,
                     typedSessions: events.events.filter { $0.end >= today && isTyped($0, under: row) }.map(\.id))
        upcoming.forEach { remove($0) }
        history.record {
            upcoming.forEach { add($0) }
            items.restore(before)
        }
    }

    /// 這件事今天以後、還沒做、不重複的段
    func upcomingSessions(of row: PlanListRow, now: Date = .now) -> [CalendarEvent] {
        events.events.filter { event in
            guard event.repeatRule == nil, event.start > now else { return false }
            let state = store.dayDigest(on: event.start).state(of: event)
            return event.planID == row.id ? state != .done : state == .open && isTyped(event, under: row)
        }
    }

    /// 在日記裡打的段（沒有 `planID`），在清單上算在這件事底下
    private func isTyped(_ event: CalendarEvent, under row: PlanListRow) -> Bool {
        guard event.planID == nil else { return false }
        let title = event.title.trimmingCharacters(in: .whitespaces)
        return (items.file.item(matching: title)?.title ?? title) == row.title
    }

    func setIcon(_ icon: PlanIcon?, for row: PlanListRow) {
        guard row.origin == .plan else { return items.setIcon(icon, itemID: nil, name: row.title) }
        let item = items.adopt(id: row.id, title: row.title, colorHex: colorHex(of: row))
        items.setIcon(icon, itemID: item.id, name: item.title)
    }

    func color(of row: PlanListRow) -> String {
        // 日記裡還沒排的待辦，排進去會用第一個標籤，顏色先給它看
        colorHex(of: row) ?? (row.origin == .journal ? events.tags.first?.colorHex : nil) ?? "#8E8E93"
    }

    private func colorHex(of row: PlanListRow) -> String? {
        row.colorHex ?? events.tag(for: row.tagID)?.colorHex
    }
}
#endif
