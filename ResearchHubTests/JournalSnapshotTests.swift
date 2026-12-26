// 把日記的月／週／日檢視用範例資料畫成 PNG，改版面時拿來看樣子。平常略過；要產生時：
//   TEST_RUNNER_JOURNAL_SNAPSHOTS=1 xcodebuild test … -only-testing:ResearchHubTests/JournalSnapshotTests
// 圖存在測試的暫存資料夾，路徑印在測試紀錄裡（SNAPSHOT 開頭）。
import XCTest
import SwiftUI
import WebKit
@testable import ResearchHub
@testable import HubEditor
@testable import HubCore
@testable import HubStore

@MainActor
final class JournalSnapshotTests: XCTestCase {
    private let calendar = Calendar.current
    private let locale = Locale(identifier: "zh_TW")
    private let size = CGSize(width: 1180, height: 760)

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["JOURNAL_SNAPSHOTS"] != nil, "只有要看畫面時才跑")
    }

    func testMonth() throws {
        let sample = try Sample(calendar: calendar)
        try snapshot(board(.month, sample), "month", dark: true)
        try snapshot(board(.month, sample), "month-light", dark: false)
    }

    func testWeek() throws {
        let sample = try Sample(calendar: calendar)
        try snapshot(board(.week, sample), "week", dark: true)
        try snapshot(board(.week, sample), "week-light", dark: false)
    }

    func testDay() throws {
        let sample = try Sample(calendar: calendar)
        for dark in [true, false] {
            try snapshot(timeline(sample.today, sample), dark ? "day" : "day-light", dark: dark, size: daySize)
        }
    }

    /// 過去的日子整條軸都有藤、只在專注的時候結果；半夜有專注的那天多顯示 0–2 點；還沒到的日子只有直線
    func testOtherDays() throws {
        let sample = try Sample(calendar: calendar)
        for (name, offset) in [("day-past", -3), ("day-late-night", -1), ("day-future", 1)] {
            let day = calendar.date(byAdding: .day, value: offset, to: sample.today)!
            try snapshot(timeline(day, sample), name, dark: true, size: daySize)
        }
    }

    /// 月曆格子底部的番茄：沒滿的顏色與大小、一排七顆、太多顆改寫 ×N
    func testTomatoRows() throws {
        for dark in [true, false] {
            let rows = VStack(alignment: .leading, spacing: 8) {
                ForEach([3, 8, 13, 19, 25, 60, 175, 240, 400], id: \.self) { minutes in
                    TomatoRow(tomatoes: Double(minutes) / TomatoVine.minutesPerTomato).frame(width: 116, alignment: .leading)
                }
            }
            try snapshot(rows, dark ? "tomatoes" : "tomatoes-light", dark: dark, size: CGSize(width: 140, height: 230))
        }
    }

    /// 編輯器待辦徽章裡的番茄：用 app 自己的編輯器畫
    func testEditorBadge() async throws {
        for dark in [true, false] {
            let host = BlockEditorHost()
            let size = CGSize(width: 520, height: 170)
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.backgroundColor = NSColor(JournalPalette.grid)
            window.contentView = host.webView
            window.orderBack(nil)
            defer { window.close() }
            for _ in 0..<100 where !host.isReady { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(host.isReady, host.loadError ?? "編輯器沒有載入")
            let markdown = "- [ ] 讀 CFT 第 5 章 @est(2h) @pomo(1)\\n- [ ] 準備講稿 @est(1h) @pomo(3)\\n- [ ] 改作業 @est(3h) @due(12/31)"
            _ = try await host.webView.evaluateJavaScript("window.setMarkdown(\"\(markdown)\"); true")
            try await Task.sleep(for: .milliseconds(600))
            let icons = try await host.webView.evaluateJavaScript("document.querySelectorAll('.tomato-icon svg').length")
            XCTAssertEqual(icons as? Int, 3)
            let image = try await host.webView.takeSnapshot(configuration: nil)
            let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try save(bitmap, dark ? "badge" : "badge-light")
        }
    }

    private let daySize = CGSize(width: 420, height: 860)

    private func timeline(_ day: Date, _ sample: Sample) -> some View {
        let digest = sample.store.dayDigest(on: day)
        return DayTimelineView(
            day: day, events: sample.events.events(on: day), todoLines: LibraryIndex.parse(sample.journal(day)),
            style: { SessionStyle(event: $0, status: digest.status(of: $0, now: .now),
                                   focus: SessionStyle.focus(of: $0, digest: digest, pomodoro: sample.pomodoro, now: .now), items: sample.items.file, tag: nil) },
            onOpen: { _ in }, onSchedule: { _, _ in }, onRetime: { _, _, _ in })
            .environment(sample.pomodoro)
    }

    /// 正在長的藤：專注 3、12、40、65 分鐘，藍線是「現在」
    func testGrowingVine() throws {
        let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: .now)!
        let layout = DayTimelineLayout.make(day: start, events: [], availableHeight: 756)
        let vines = HStack(spacing: 0) {
            ForEach([3.0, 12, 40, 65], id: \.self) { minutes in
                let now = start.addingTimeInterval(minutes * 60)
                ZStack(alignment: .topLeading) {
                    TomatoVineView(plants: TomatoVine.plants(from: [.init(start: start, end: now, isLive: true)]),
                                   layout: layout, now: now, poleX: 45)
                    Color.blue.frame(height: 1).offset(y: layout.y(for: now))
                }
                .frame(width: 100)
            }
        }
        try snapshot(vines, "vine-growing", dark: true, size: CGSize(width: 400, height: 170))
    }

    func testPreviewAndIconPicker() throws {
        let sample = try Sample(calendar: calendar)
        let day = sample.today
        let snapshotData = BoardSnapshot.make(dates: [day], shown: day...day, events: sample.events, store: sample.store,
                                              items: sample.items, pomodoro: sample.pomodoro, notes: sample.notes, now: .now)
        let card = DayPreviewCard(day: try XCTUnwrap(snapshotData.days.first), locale: locale, actions: sample.actions,
                                  journalText: sample.journal(day), onShift: { _ in }, onOpenEvent: { _ in },
                                  onOpenDay: {}, onClose: {})
        try snapshot(card.frame(width: 310), "preview", dark: true, size: CGSize(width: 350, height: 460))
        try snapshot(PlanIconPicker(name: "proposal", color: .purple, chosen: nil) { _ in }, "icons", dark: true,
                     size: CGSize(width: 350, height: 330))
    }

    private func board(_ scale: PlanBoardView.Scale, _ sample: Sample) -> some View {
        PlanBoardView(scale: scale, day: .constant(sample.today), actions: sample.actions, revision: 0,
                      notes: sample.notes, locale: locale, onOpenEvent: { _ in }, onOpenDay: { _ in })
            .environment(sample.events)
            .environment(sample.store)
            .environment(sample.pomodoro)
    }

    /// 放進螢幕外的視窗、讓 onAppear 跑完再畫
    private func snapshot(_ view: some View, _ name: String, dark: Bool, size: CGSize? = nil) throws {
        let size = size ?? self.size
        let host = NSHostingView(rootView: view
            .frame(width: size.width, height: size.height)
            .background(JournalPalette.grid)
            .environment(\.locale, locale))
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        RunLoop.main.run(until: .now + 1)
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        try save(image, name)
    }

    private func save(_ image: NSBitmapImageRep, _ name: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("journal-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name + ".png")
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
        print("SNAPSHOT", url.path)
    }

    /// 不推播、不出聲
    @MainActor private final class SilentSystem: PomodoroSystem {
        func observeTermination(_ handler: @escaping @MainActor () -> Void) {}
        func requestNotificationPermission() {}
        func scheduleNotification(id: String, title: String, body: String, after seconds: Int) {}
        func cancelNotification(id: String) {}
        func notify(title: String, body: String) {}
        func bringToFront() {}
    }

    // MARK: - 範例資料（放在暫存資料夾，不碰使用者的）

    private struct Sample {
        let root: URL
        let store: FileSystemStore
        let events: EventStore
        let items: PlanItemStore
        let pomodoro: PomodoroModel
        let actions: PlanBoardActions
        let notes: [Date: [String]]
        let calendar: Calendar

        var today: Date { calendar.startOfDay(for: .now) }

        func journal(_ day: Date) -> String { store.journalURL(for: day).flatMap { FileSystemStore.safeRead($0) } ?? "" }

        init(calendar: Calendar) throws {
            self.calendar = calendar
            root = try TestFixtures.makeTempDir()
            let sync = LibrarySync()
            store = FileSystemStore(noteLinks: NoteLinkIndex(), librarySync: sync)
            store.setRoot(root)
            events = EventStore(librarySync: sync)
            events.configure(rootURL: root)
            items = PlanItemStore(librarySync: sync)
            items.configure(rootURL: root)
            pomodoro = PomodoroModel(librarySync: sync, readingGate: ReadingGateStore(librarySync: sync), system: SilentSystem())
            let store = store
            actions = PlanBoardActions(events: events, store: store, items: items, history: UndoHistory(),
                                       editJournal: { store.rewriteJournal(on: $0, $1) })
            notes = [calendar.startOfDay(for: .now): ["bootstrap", "CFT 筆記"]]

            func at(_ offset: Int, _ hour: Int, _ minute: Int = 0) -> Date {
                let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: .now))!
                return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
            }
            let events = events
            let list = items.add(titles: ["proposal", "讀 CFT 第 5 章", "準備講稿", "跑步"])
            func place(_ item: PlanItem, _ offset: Int, _ hour: Double, _ hours: Double, done: Bool = false) {
                let start = at(offset, 0).addingTimeInterval(hour * 3600)
                let event = CalendarEvent(title: item.title, isAllDay: false, start: start, end: start.addingTimeInterval(hours * 3600),
                                          planID: item.id, planTitle: item.title)
                events.add(event)
                store.addPlannedEvents([event])
                if done { store.rewriteJournal(on: start) { FileSystemStore.settingPlannedEvent(event, done: true, in: $0) } }
            }
            place(list[0], -3, 9, 3, done: true); place(list[0], -2, 10, 2); place(list[0], 0, 9, 2, done: true)
            place(list[0], 0, 20, 2); place(list[0], 1, 9, 3); place(list[0], 2, 14, 4)
            place(list[1], -2, 14, 2, done: true); place(list[1], 0, 10, 3); place(list[1], 1, 10, 1); place(list[1], 3, 9, 1.5)
            place(list[2], -3, 14, 3) // 沒打勾、中途才開始專注：過了仍整塊虛線框
            place(list[2], 0, 10.5, 1); place(list[2], 1, 10.5, 4); place(list[2], 6, 15, 2)
            place(list[3], -1, 18, 1, done: true); place(list[3], 1, 18, 0.5)
            events.add(CalendarEvent(title: "家教", isAllDay: false, start: at(-1, 13), end: at(-1, 15)))
            events.add(CalendarEvent(title: "口試", isAllDay: true, start: at(1, 0), end: at(1, 0)))
            store.appendTodoLine("買菜", on: at(0, 0))
            store.appendTodoLine("回審稿信 @est(1h)", on: at(0, 0))
            store.rewriteJournal(on: at(0, 0)) { $0 + "\n- [x] 倒垃圾\n\n今天把 crossing equation 推完了，比想像中順。\n" }
            store.appendTodoLine("寄報名表", on: at(2, 0))

            func focus(_ offset: Int, _ hour: Int, _ minute: Int, _ minutes: Int) -> PomodoroSession {
                let start = at(offset, hour, minute)
                return PomodoroSession(date: start.addingTimeInterval(Double(minutes) * 60), minutes: minutes,
                                       plan: "proposal", done: "", startedAt: start)
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let sessions = [focus(-3, 9, 0, 25), focus(-3, 9, 30, 25), focus(-3, 15, 0, 90), focus(-2, 14, 0, 50), focus(-1, 0, 10, 100), focus(-1, 9, 0, 320), focus(0, 9, 5, 25),
                            focus(0, 9, 35, 25), focus(0, 10, 5, 40), focus(0, 13, 0, 110)]
            let url = root.appendingPathComponent("Pomodoro/pomodoro.json")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(sessions).write(to: url)
            pomodoro.configure(rootURL: root)
        }
    }
}
