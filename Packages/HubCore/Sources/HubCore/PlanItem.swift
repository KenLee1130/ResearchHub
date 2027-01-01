import Foundation

/// 「要排的事」清單上的一件事，落地於 `.hub/plan-items.json`（讀寫在 HubStore 的 `PlanItemStore`）。
///
/// 一件事就是一個「規劃」：`id` 等於它排出去的每一段事件的 `planID`，所以清單不必另外記哪些段屬於它，
/// 要多久也不用先估——把行事曆上的段加起來就是。
public struct PlanItem: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var colorHex: String
    /// 自己挑的圖示（`PlanIcon.rawValue`）；nil = 照名稱自動決定
    public var icon: String?
    public var createdAt: Date
    /// 過了沒做、退回清單等著重排的段數
    public var redo: Int

    public init(id: UUID = UUID(), title: String, colorHex: String, icon: String? = nil,
                createdAt: Date = .now, redo: Int = 0) {
        self.id = id; self.title = title; self.colorHex = colorHex
        self.icon = icon; self.createdAt = createdAt; self.redo = redo
    }

    private enum CodingKeys: String, CodingKey { case id, title, colorHex, icon, createdAt, redo }

    /// 這個檔 Claude 也會寫：除了名稱都可以省略
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex) ?? Self.palette[0]
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
        redo = max(try c.decodeIfPresent(Int.self, forKey: .redo) ?? 0, 0)
    }

    /// 新的一件事輪流用這六個顏色
    public static let palette = ["#8B7CF6", "#1FA3A3", "#E08A2E", "#D9578F", "#4B8FE0", "#7DA33A"]
}

/// `.hub/plan-items.json` 整份內容。
public struct PlanItemsFile: Codable, Equatable, Sendable {
    public var items: [PlanItem] = []
    /// 沒進清單的行程自己挑的圖示：名稱 → `PlanIcon.rawValue`
    public var icons: [String: String] = [:]
    /// 從清單拿掉的規劃（事件還留著，只是不再列出）
    public var hidden: [UUID] = []
    /// 過了沒做、已經退回清單的事件：行事曆上還看得到，但不再提醒、也不算進清單的時數
    public var returned: [UUID] = []

    public init() {}

    private enum CodingKeys: String, CodingKey { case items, icons, hidden, returned }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([PlanItem].self, forKey: .items) ?? []
        icons = try c.decodeIfPresent([String: String].self, forKey: .icons) ?? [:]
        hidden = try c.decodeIfPresent([UUID].self, forKey: .hidden) ?? []
        returned = try c.decodeIfPresent([UUID].self, forKey: .returned) ?? []
    }

    // MARK: - 查

    public func item(_ id: UUID?) -> PlanItem? { id.flatMap { id in items.first { $0.id == id } } }

    /// 這個事件的名稱：屬於清單上某件事就用那件事的名稱，否則用規劃名稱或事件標題。圖示照它決定。
    public func name(of event: CalendarEvent) -> String {
        item(event.planID)?.title ?? event.planTitle ?? event.title
    }

    /// 自己挑過的圖示；沒挑過回 nil
    public func chosenIcon(for event: CalendarEvent) -> PlanIcon? {
        let raw = item(event.planID).map(\.icon) ?? icons[name(of: event)]
        return raw.flatMap(PlanIcon.init(rawValue:))
    }

    public func icon(for event: CalendarEvent) -> PlanIcon {
        chosenIcon(for: event) ?? .guess(from: name(of: event))
    }

    /// 日記裡打的一段（「proposal」或「proposal：寫方法」）屬於清單上的哪件事
    public func item(matching title: String) -> PlanItem? {
        items.first { $0.title == title } ?? items.first { title.hasPrefix($0.title + "：") }
    }

    /// 貼進來的多行文字 → 一行一件：去掉條列符號、編號與勾選框，空行略過。
    public static func titles(from text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap { line in
            let title = line
                .replacingOccurrences(of: #"^\s*(?:[-*•]|\d+[.、])?\s*(?:\[.\]\s*)?"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? nil : title
        }
    }
}

/// 清單上的一列：這件事排了幾段、共多久。
public struct PlanListRow: Identifiable, Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        /// 加進清單的，或用「規劃」排出來的：靠 `planID` 認自己的段
        case plan
        /// 在日記裡打的待辦：靠標題認，不存進清單檔，所以日記怎麼改它就怎麼變
        case journal
    }

    /// 日記那邊要問的事。清單本身不讀檔，由呼叫端備好。
    public struct Journal {
        /// 還沒做、還沒排時段的待辦與它寫在哪一天，照日期排
        public var openTodos: [(title: String, day: Date)]
        /// 這個事件在日記裡有沒有對應的那一行
        public var hasLine: (CalendarEvent) -> Bool

        public init(openTodos: [(title: String, day: Date)] = [], hasLine: @escaping (CalendarEvent) -> Bool = { _ in false }) {
            self.openTodos = openTodos
            self.hasLine = hasLine
        }
    }

    public let id: UUID
    public let title: String
    public let origin: Origin
    /// 清單上的事自己的顏色；用「規劃」排出來、還沒進清單的，和日記裡打的是 nil（跟著標籤）
    public let colorHex: String?
    public let icon: PlanIcon
    public let tagID: UUID?
    public let redo: Int
    public let sessionCount: Int
    public let totalMinutes: Int
    public let doneMinutes: Int
    /// 畫面上這一週／這個月的
    public let shownMinutes: Int
    /// 日記裡有一行同名、還沒排時段的待辦：寫在哪一天
    public let openTodoDay: Date?

    /// - Parameters:
    ///   - shown: 畫面上顯示的範圍（頭尾兩天都算）
    ///   - isDone: 日記裡那一行勾了沒
    ///
    /// 清單上的事一定列；用「規劃」排出來的，還有今天以後的段才列。
    /// 日記裡打的，今天到畫面上最後一天之間還有沒做完的才列（重複的行程不列），做完就自己消失。
    /// 同名的只列一次：日記裡打的跟清單上的事同名，就算進那件事。
    public static func rows(file: PlanItemsFile, events: [CalendarEvent], journal: Journal = Journal(),
                            shown: ClosedRange<Date>, today: Date,
                            isDone: (CalendarEvent) -> Bool, calendar: Calendar = .current) -> [PlanListRow] {
        let counted = events.filter { !file.returned.contains($0.id) }
        let byPlan = Dictionary(grouping: counted.filter { $0.planID != nil }) { $0.planID! }
        let dayStart = calendar.startOfDay(for: today)
        let todoDays = Dictionary(journal.openTodos.map { ($0.title, $0.day) }, uniquingKeysWith: { min($0, $1) })

        // 日記裡打的段：屬於清單上某件事的算給它，其他照標題分
        let window = min(dayStart, shown.lowerBound)...max(dayStart, shown.upperBound)
        var typedByItem: [UUID: [CalendarEvent]] = [:]
        var typedByTitle: [String: [CalendarEvent]] = [:]
        for event in counted where event.planID == nil && event.repeatRule == nil && !event.isAllDay
            && window.contains(calendar.startOfDay(for: event.start)) && journal.hasLine(event) {
            let title = event.title.trimmingCharacters(in: .whitespaces)
            if let item = file.item(matching: title) {
                typedByItem[item.id, default: []].append(event)
            } else if !file.hidden.contains(event.id) {
                typedByTitle[title, default: []].append(event)
            }
        }

        func row(id: UUID, title: String, item: PlanItem? = nil, origin: Origin = .plan, events: [CalendarEvent]) -> PlanListRow {
            let sessions = events.flatMap { expanded($0, shown: shown, calendar: calendar) }.filter { !$0.isAllDay }
            func minutes(_ list: [CalendarEvent]) -> Int {
                list.reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
            }
            return PlanListRow(
                id: id, title: title, origin: origin, colorHex: item?.colorHex,
                icon: (item.map(\.icon) ?? file.icons[title]).flatMap(PlanIcon.init(rawValue:)) ?? .guess(from: title),
                tagID: events.max { $0.start < $1.start }?.tagID,
                redo: item?.redo ?? 0,
                sessionCount: sessions.count,
                totalMinutes: minutes(sessions),
                doneMinutes: minutes(sessions.filter(isDone)),
                shownMinutes: minutes(sessions.filter {
                    shown.contains(calendar.startOfDay(for: $0.start))
                }),
                openTodoDay: todoDays[title])
        }

        let known = Set(file.items.map(\.id)).union(file.hidden)
        let planned = byPlan
            .filter { id, sessions in
                !known.contains(id) && sessions.contains {
                    $0.repeatRule.map { ($0.until ?? .distantFuture) >= dayStart } ?? ($0.end >= dayStart)
                }
            }
            .sorted { ($0.value.map(\.start).min() ?? .distantFuture, $0.key.uuidString)
                < ($1.value.map(\.start).min() ?? .distantFuture, $1.key.uuidString) }
        let planRows = file.items.map { item in
            row(id: item.id, title: item.title, item: item, events: (byPlan[item.id] ?? []) + (typedByItem[item.id] ?? []))
        }
        let plannedRows = planned.map { id, sessions in
            let title = sessions.compactMap(\.planTitle).first ?? sessions[0].title
            return row(id: id, title: title, events: sessions + (typedByTitle.removeValue(forKey: title) ?? []))
        }

        // 日記裡打的：還沒排的在前，再照時間
        let taken = Set((planRows + plannedRows).map(\.title))
            .union(counted.filter { $0.planID != nil && $0.end >= dayStart }.map { $0.title.trimmingCharacters(in: .whitespaces) })
        let openTodos = todoDays.filter { title, _ in
            !taken.contains(title) && file.item(matching: title) == nil && !file.hidden.contains(journalID(title))
        }
        let unscheduled = openTodos
            .filter { typedByTitle[$0.key] == nil }
            .sorted { ($0.value, $0.key) < ($1.value, $1.key) }
            .map { row(id: journalID($0.key), title: $0.key, origin: .journal, events: []) }
        let scheduled = typedByTitle
            .compactMap { title, sessions -> (title: String, next: Date, sessions: [CalendarEvent])? in
                let open = sessions.filter { $0.start >= dayStart && !isDone($0) }
                // 段都做完了，但同名的待辦還有沒排的，也還沒完
                guard !taken.contains(title), let next = open.map(\.start).min() ?? openTodos[title] else { return nil }
                return (title, next, sessions)
            }
            .sorted { ($0.next, $0.title) < ($1.next, $1.title) }
            .map { row(id: journalID($0.title), title: $0.title, origin: .journal, events: $0.sessions) }
        return planRows + plannedRows + unscheduled + scheduled
    }

    /// 日記裡打的事沒有自己的 id，用標題算一個：同樣的標題永遠一樣，選取與「從清單拿掉」才認得出來。
    public static func journalID(_ title: String) -> UUID {
        func hash(_ basis: UInt64) -> UInt64 {
            title.utf8.reduce(basis) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 }   // FNV-1a
        }
        let halves = [hash(0xCBF2_9CE4_8422_2325), hash(0x9E37_79B9_7F4A_7C15)]
        let b = halves.flatMap { half in (0..<8).map { UInt8(truncatingIfNeeded: half >> (56 - $0 * 8)) } }
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// 重複的段展開成每一次；沒有結束日的只算畫面上的，不然加不完。
    private static func expanded(_ event: CalendarEvent, shown: ClosedRange<Date>, calendar: Calendar) -> [CalendarEvent] {
        guard let rule = event.repeatRule else { return [event] }
        let from = rule.until == nil ? shown.lowerBound : event.start
        return event.occurrences(from: from, to: rule.until ?? shown.upperBound, calendar: calendar)
    }
}

public enum PlanPlacement {
    /// 那天 9 點以後（或 `earliest` 以後）第一個放得下的空位；都滿了就放在當天最後。
    public static func firstFreeStart(on day: Date, minutes: Int, events: [CalendarEvent], earliest: Date? = nil,
                                      calendar: Calendar = .current) -> Date {
        let dayStart = calendar.startOfDay(for: day)
        func at(_ m: Int) -> Date { calendar.date(byAdding: .minute, value: m, to: dayStart) ?? dayStart }
        let length = Double(minutes) * 60
        var start = earliest ?? at(9 * 60)
        for event in events.filter({ !$0.isAllDay }).sorted(by: { $0.start < $1.start })
        where event.start < start.addingTimeInterval(length) && event.end > start {
            start = event.end
        }
        return min(start, at(24 * 60 - minutes))
    }
}

/// 色塊、圖示的狀態。三種檢視同一套：做完的變淡劃掉，過了沒做的是虛線框。
public enum PlanSessionStatus: Equatable, Sendable {
    case upcoming, missed, done
    /// 過去了，但日記裡沒有對應的待辦（一般行程）：看不出有沒有做，就照平常畫
    case past
}
