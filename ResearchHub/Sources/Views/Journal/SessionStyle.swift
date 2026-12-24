#if os(macOS)
import SwiftUI
import HubCore
import HubStore

/// 一段行程要怎麼畫：顏色、圖示、名稱、狀態。月、週、日三種檢視都從這裡拿，樣子才會一致。
struct SessionStyle: Equatable {
    let color: Color
    let icon: PlanIcon
    /// 圖示對應的名稱（清單上那件事，或行程標題）
    let name: String
    let status: PlanSessionStatus
    /// 色塊裡要變淡的時段（到現在為止有番茄鐘的），由早到晚。過了還沒打勾的一律空的：整塊虛線框。
    let focus: [DateInterval]

    init(event: CalendarEvent, status: PlanSessionStatus, focus: [DateInterval], items: PlanItemsFile, tag: EventTag?) {
        color = items.item(event.planID).map { Color(hex: $0.colorHex) } ?? tag?.color ?? .gray
        icon = items.icon(for: event)
        name = items.name(of: event)
        self.status = status
        self.focus = status == .missed ? [] : focus
    }

    /// 到現在為止有番茄鐘的時段。只在日記那一行按 ＋ 記了番茄、沒有實際紀錄的，不知道是哪一段，整段都算。
    @MainActor
    static func focus(of event: CalendarEvent, digest: JournalDayDigest, pomodoro: PomodoroModel, now: Date) -> [DateInterval] {
        let recorded = pomodoro.focusStretches(during: event, now: now)
        guard recorded.isEmpty, digest.hasLoggedPomodoros(event), event.end > event.start else { return recorded }
        return [DateInterval(start: event.start, end: event.end)]
    }

    /// 色塊的底色：壓在格線上所以不透明；做完的淡一半
    func fill(hovering: Bool = false) -> Color {
        JournalPalette.grid.mix(with: color, by: status == .done ? 0.18 : hovering ? 0.46 : 0.34)
    }

    /// 色塊裡已經過去的一段：有番茄鐘就變淡，沒有就只剩虛線框
    func elapsedFill(hasFocus: Bool, hovering: Bool) -> Color {
        hasFocus ? JournalPalette.grid.mix(with: color, by: hovering ? 0.24 : 0.16) : JournalPalette.grid
    }

    /// 還沒做完、時間已經過了
    private var isOver: Bool { status == .missed || status == .past }
    /// 圖示方塊要畫虛線框：過了而且沒有番茄鐘
    var tileIsDashed: Bool { isOver && focus.isEmpty }

    /// 圖示方塊比色塊小，底色深一點才看得出是哪件事
    func tileFill() -> Color {
        if tileIsDashed { return JournalPalette.grid }
        return JournalPalette.grid.mix(with: color, by: status == .done || isOver ? 0.20 : 0.45)
    }

    static let dashedStroke = StrokeStyle(lineWidth: 1.5, dash: [4, 3])
}

/// 日記檢視共用的文字格式。
enum JournalFormat {
    /// 90 → 1.5h
    static func hours(_ minutes: Int) -> String {
        (Double(minutes) / 60).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US_POSIX"))) + "h"
    }

    static func range(_ event: CalendarEvent) -> String {
        event.isAllDay ? L("全天") : DayTimelineView.rangeText(event.start, event.end)
    }

    /// 月曆圖示、週檢視色塊的滑鼠提示
    static func tip(_ event: CalendarEvent, status: PlanSessionStatus) -> String {
        var text = event.title + "\n" + range(event)
        if !event.isAllDay { text += "，" + hours(Int(event.end.timeIntervalSince(event.start) / 60)) }
        switch status {
        case .done: text += L("，做完了")
        case .missed: text += L("，過了還沒打勾")
        case .upcoming, .past: break
        }
        return text
    }

    /// 12/24
    static func monthDay(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    static func string(_ date: Date, template: String, locale: Locale) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: date)
    }

    /// 週日開頭的一個字星期名（日一二三四五六），跟著 app 語言
    static func weekdaySymbols(_ locale: Locale) -> [String] {
        let f = DateFormatter()
        f.locale = locale
        return f.veryShortStandaloneWeekdaySymbols ?? ["日", "一", "二", "三", "四", "五", "六"]
    }
}

extension Calendar {
    /// 這一天所在那一週的七天，週日開頭（月、週、日檢視都一樣，不跟系統的「每週第一天」）
    func sundayWeek(containing date: Date) -> [Date] {
        let day = startOfDay(for: date)
        let lead = component(.weekday, from: day) - 1   // 1 = 週日
        return (0..<7).compactMap { self.date(byAdding: .day, value: $0 - lead, to: day) }
    }

    /// 月曆的格子：從那個月 1 號所在週的週日開始，補滿整週
    func sundayMonthGrid(for month: Date) -> [Date] {
        let first = startOfMonth(for: month)
        let lead = component(.weekday, from: first) - 1
        let count = range(of: .day, in: .month, for: first)?.count ?? 30
        let cells = Int((Double(lead + count) / 7).rounded(.up)) * 7
        return (0..<cells).compactMap { date(byAdding: .day, value: $0 - lead, to: first) }
    }
}
#endif
