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
    /// 每一天的每一段只補一次：補過的（或那天本來就有同標題行的）記在 `.hub/plan-seeded.json`，
    /// 之後使用者在日記把那一行改掉、刪掉，就不會在下次打開時又長回來（手機上改、或在別的編輯器改也一樣）。
    ///
    /// 純文字版（可測）：`text` 是補好的整份內容（沒有要補的是 nil）；`handled` 是這天處理過的系列，呼叫端記下來。
    public nonisolated static func repeatedPlanSeed(on day: Date, events: [CalendarEvent], into content: String,
                                                    alreadySeeded: Set<UUID> = [],
                                                    calendar: Calendar = .current) -> (text: String?, handled: [UUID]) {
        let dayStart = calendar.startOfDay(for: day)
        let present = Set(content.components(separatedBy: "\n").compactMap { raw -> String? in
            guard let body = todoBody(of: raw.trimmingCharacters(in: .whitespaces)) else { return nil }
            return strippingTimeRange(TodoMeta.parse(body).cleanText)
        })
        let candidates = events.filter {
            $0.planID != nil && $0.repeatRule != nil && !$0.isAllDay
                && calendar.startOfDay(for: $0.start) != dayStart        // 第一次那天排規劃時就寫了
                && $0.isOccurrenceStart(dayStart, calendar: calendar)
                && !alreadySeeded.contains($0.id)
        }
        let lines = candidates
            .filter { !present.contains($0.title.trimmingCharacters(in: .whitespaces)) }
            .compactMap { $0.occurrence(on: dayStart, calendar: calendar) }
            .sorted { $0.start < $1.start }
            .map { plannedLine(for: $0) }
        let handled = candidates.map(\.id)
        guard !lines.isEmpty else { return (nil, handled) }
        let updated = insertingPlannedLines(lines, into: content)
        return (updated == content ? nil : updated, handled)
    }

    /// `repeatedPlanSeed` 只要文字的版本（不記補過哪些）。
    public nonisolated static func seedingRepeatedPlans(on day: Date, events: [CalendarEvent], into content: String,
                                                        calendar: Calendar = .current) -> String? {
        repeatedPlanSeed(on: day, events: events, into: content, calendar: calendar).text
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
        // 補過的紀錄：{"2026-12-03": ["<事件 id>", …]}；讀不到（還沒下載完）就先不補，免得重複補
        let seededURL = root.appendingPathComponent(".hub/plan-seeded.json")
        var seeded: [String: [String]] = [:]
        switch LibraryFileRead.read(seededURL) {
        case .data(let d): seeded = (try? JSONDecoder().decode([String: [String]].self, from: d)) ?? [:]
        case .missing: break
        case .notDownloaded: return
        }
        let key = dayKey(day)
        let already = Set((seeded[key] ?? []).compactMap(UUID.init(uuidString:)))
        let result = FileSystemStore.repeatedPlanSeed(on: day, events: events, into: content, alreadySeeded: already)
        guard !result.handled.isEmpty else { return }
        if let updated = result.text {
            try? FileManager.default.createDirectory(
                at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? updated.write(to: targetURL, atomically: true, encoding: .utf8)) != nil else { return }
        }
        seeded[key] = (seeded[key] ?? []) + result.handled.map(\.uuidString)
        // 只留最近 60 天
        if let cutoff = Calendar.current.date(byAdding: .day, value: -60, to: day) {
            let oldest = dayKey(cutoff)
            seeded = seeded.filter { $0.key >= oldest }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        if let data = try? encoder.encode(seeded) { try? data.write(to: seededURL, options: .atomic) }
    }

    private static func dayKey(_ day: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: day)
    }
}
