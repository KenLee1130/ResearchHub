import Foundation
import HubCore

// MARK: - 重複的規劃時段 → 輪到的那天也寫進日記

extension FileSystemStore {
    /// 規劃排出的時段設了重複（例如「古電 2/3」每週一次到考試前）：第一次那天在排規劃時就寫進日記了
    /// （`addPlannedEvents`），之後輪到的每一天由這裡補上 `- [ ] 10:00–12:00 古電 2/3 @est(2h)`，
    /// 跟 `@every` 的副本一樣每天各自一行、各自勾。
    ///
    /// 只看規劃排的（有 `planID`）、有時段的重複事件；一般的重複事件（每週上課）不寫，免得日記被固定行程塞滿。
    /// 日記裡已經有同標題的待辦行（不管勾了、放棄了、或時間被改過）就不再補。
    /// 呼叫端只對今天以後的日子播種，過去的日子不會補。
    ///
    /// 純文字版（可測）：回傳補好的整份內容；沒有要補的回 nil。
    public nonisolated static func seedingRepeatedPlans(on day: Date, events: [CalendarEvent], into content: String,
                                            calendar: Calendar = .current) -> String? {
        let dayStart = calendar.startOfDay(for: day)
        let present = Set(content.components(separatedBy: "\n").compactMap { raw -> String? in
            guard let body = todoBody(of: raw.trimmingCharacters(in: .whitespaces)) else { return nil }
            return strippingTimeRange(TodoMeta.parse(body).cleanText)
        })
        let lines = events
            .filter {
                $0.planID != nil && $0.repeatRule != nil && !$0.isAllDay
                    && calendar.startOfDay(for: $0.start) != dayStart        // 第一次那天排規劃時就寫了
                    && $0.isOccurrenceStart(dayStart, calendar: calendar)
                    && !present.contains($0.title.trimmingCharacters(in: .whitespaces))
            }
            .compactMap { $0.occurrence(on: dayStart, calendar: calendar) }
            .sorted { $0.start < $1.start }
            .map { plannedLine(for: $0) }
        guard !lines.isEmpty else { return nil }
        let updated = insertingPlannedLines(lines, into: content)
        return updated == content ? nil : updated
    }
}

extension LibraryScan {
    /// 播種時順便補重複規劃的那一行：讀根資料夾的 `.hub/events.json`（日記資料夾的上一層）。
    /// events.json 或那天的日記還在 iCloud 上沒下載完就先不補，下次打開再說。
    static func seedRepeatedPlans(on day: Date, journal: URL?, targetURL: URL) {
        guard let root = journal?.deletingLastPathComponent() else { return }
        let eventsURL = root.appendingPathComponent(".hub/events.json")
        guard case .data(let data) = LibraryFileRead.read(eventsURL) else { return }
        struct Payload: Decodable { var events: [CalendarEvent] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let events = try? decoder.decode(Payload.self, from: data).events else { return }

        let content: String
        switch LibraryFileRead.read(targetURL) {
        case .data(let d): content = String(decoding: d, as: UTF8.self)
        case .missing: content = ""
        case .notDownloaded: return
        }
        guard let updated = FileSystemStore.seedingRepeatedPlans(on: day, events: events, into: content) else { return }
        try? FileManager.default.createDirectory(
            at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? updated.write(to: targetURL, atomically: true, encoding: .utf8)
    }
}
