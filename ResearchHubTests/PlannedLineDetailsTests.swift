// 守「行程視窗的內容＝日記那一行底下的折疊內容」（PlannedLineDetails.swift）：
// 存幾次都只有一份、日記裡自己寫的不會不見、勾選／時間／標記不動。

import XCTest
import HubCore
@testable import HubStore

@MainActor
final class PlannedLineDetailsTests: XCTestCase {
    private let calendar = Calendar.current

    private func event(_ title: String = "寫流程", _ h1: Int = 9, _ h2: Int = 11, day: Int = 24,
                       notes: String = "") -> CalendarEvent {
        func at(_ h: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h))! }
        return CalendarEvent(title: title, notes: notes, isAllDay: false, start: at(h1), end: at(h2))
    }

    private func save(_ old: CalendarEvent, notes: String, in text: String) -> String? {
        var new = old
        new.notes = notes
        return FileSystemStore.applyingEventEdit(from: old, to: new, in: text, calendar: calendar)
    }

    private let journal = """
    - [x] 09:00–11:00 寫流程 @est(2h) !high @pomo(2)

    - [ ] 13:00–14:00 講稿 @est(1h)

    ---

    今天的心得
    """

    private let list = "1. 記下來\n2. 畫成圖\n3. 整理結果"

    private let saved = """
    - [x] 09:00–11:00 寫流程 @est(2h) !high @pomo(2)

      1. 記下來
      2. 畫成圖
      3. 整理結果

    - [ ] 13:00–14:00 講稿 @est(1h)

    ---

    今天的心得
    """

    // MARK: - 內容 → 日記

    func testNotesGoUnderTheLine() {
        XCTAssertEqual(save(event(), notes: list, in: journal), saved, "勾選、時間、標記不動，其他行不動")
    }

    func testSavingAgainDoesNotAddASecondCopy() {
        XCTAssertNil(save(event(notes: list), notes: list, in: saved))
        let edited = save(event(notes: list), notes: "1. 記下來\n2. 整理結果", in: saved)
        XCTAssertEqual(edited, saved.replacingOccurrences(of: "\n  2. 畫成圖\n  3. 整理結果", with: "\n  2. 整理結果"))
    }

    func testClearingNotesRemovesTheToggle() {
        XCTAssertEqual(save(event(notes: list), notes: "", in: saved), journal)
    }

    /// 舊版只存在事件那邊、日記還沒有的內容：打開直接按儲存就會補進日記
    func testOldNotesArePushedOnTheNextSave() {
        XCTAssertEqual(save(event(notes: list), notes: list, in: journal), saved)
    }

    func testPlainLinesBecomeSeparateParagraphs() {
        XCTAssertEqual(TodoDetails.body(from: "先做這個\n再做那個\n- a\n- b\n結尾"),
                       ["先做這個", "", "再做那個", "", "- a", "- b", "", "結尾"])
        XCTAssertEqual(TodoDetails.body(from: "```\na\n\nb\n```\n| x |\n| y |"),
                       ["```", "a", "", "b", "```", "", "| x |", "| y |"])
    }

    func testTimeAndNotesTogether() {
        let old = event()
        var new = event("寫流程", 10, 12)
        new.notes = "a"
        XCTAssertEqual(FileSystemStore.applyingEventEdit(from: old, to: new, in: "- [ ] 09:00–11:00 寫流程 @est(2h)", calendar: calendar),
                       "- [ ] 10:00–12:00 寫流程 @est(2h)\n\n  a")
    }

    func testNoLineInTheJournalChangesNothing() {
        XCTAssertNil(save(event("別的事"), notes: list, in: journal))
    }

    /// 「規劃」自動寫的說明不是細項，不進日記
    func testGeneratedPlanNoteStaysOut() {
        let request = PlanRequest(goal: "期中考", firstDay: .now, lastDay: .now, totalMinutes: 600, sessionMinutes: 120)
        let note = PlanScheduler.notes(for: request, number: 1, total: 5)
        XCTAssertTrue(PlanScheduler.isGeneratedNote(note))
        XCTAssertNil(save(event(notes: note), notes: note, in: journal))
        XCTAssertEqual(save(event(notes: note), notes: note + "\n" + list, in: journal), saved)
    }

    func testRepeatedEventOnlyWritesWhenNotesChanged() {
        var weekly = event(notes: "上週的細項")
        weekly.repeatRule = EventRepeat(frequency: .weekly)
        XCTAssertNil(save(weekly, notes: "上週的細項", in: journal))
        XCTAssertEqual(save(weekly, notes: list, in: journal), saved)
    }

    // MARK: - 日記 → 內容

    func testWindowShowsWhatTheJournalSays() {
        let text = saved.replacingOccurrences(of: "  3. 整理結果", with: "  3. 整理結果\n\n  日記裡自己加的\n\n  - [x] 子待辦")
        let shown = FileSystemStore.editableNotes(of: event(notes: list), in: text)
        XCTAssertEqual(shown, list + "\n日記裡自己加的\n- [x] 子待辦")
        XCTAssertNil(save(event(notes: shown), notes: shown, in: text), "沒改就不動日記")
        let more = save(event(notes: shown), notes: shown + "\n再一條", in: text)
        XCTAssertTrue(more?.contains("  日記裡自己加的\n\n  - [x] 子待辦\n\n  再一條\n") == true, more ?? "nil")
    }

    /// 只在事件那邊的行（手機上改的）接在後面，存檔前看得到
    func testNotesMissingFromTheJournalAreAppended() {
        let shown = FileSystemStore.editableNotes(of: event(notes: list + "\n4. 手機上加的"), in: saved)
        XCTAssertEqual(shown, list + "\n4. 手機上加的")
        XCTAssertEqual(FileSystemStore.editableNotes(of: event(notes: list), in: journal), list, "日記還沒有就照事件的")
    }

    /// 編輯器會把 [x] 寫成 \[x\]：視窗裡看不到反斜線，改別行時原文也不變
    func testEditorEscapesSurviveARoundTrip() {
        let text = "- [ ] 09:00–11:00 寫流程 @est(2h)\n\n  1. 看 \\[x\\]\n  2. b"
        let shown = FileSystemStore.editableNotes(of: event(), in: text)
        XCTAssertEqual(shown, "1. 看 [x]\n2. b")
        XCTAssertEqual(save(event(notes: shown), notes: "1. 看 [x]\n2. c", in: text),
                       "- [ ] 09:00–11:00 寫流程 @est(2h)\n\n  1. 看 \\[x\\]\n  2. c")
    }

    func testEditingTheToggleUpdatesTheEvent() {
        let e = event(notes: list)
        let opened = JournalEventSync.detailChanges(in: saved, events: [e], seen: [:])
        XCTAssertTrue(opened.notes.isEmpty)
        let edited = saved.replacingOccurrences(of: "2. 畫成圖", with: "2. 畫成兩張圖")
        XCTAssertEqual(JournalEventSync.detailChanges(in: edited, events: [e], seen: opened.seen).notes[e.id],
                       "1. 記下來\n2. 畫成兩張圖\n3. 整理結果")
        XCTAssertEqual(JournalEventSync.detailChanges(in: journal, events: [e], seen: opened.seen).notes[e.id], "",
                       "在日記裡清空了，備註也清空，下次存檔才不會長回來")
    }

    func testUnsyncedNotesAreNotOverwrittenByTheJournal() {
        let e = event(notes: "手機上寫的")
        let opened = JournalEventSync.detailChanges(in: journal, events: [e], seen: [:])
        XCTAssertTrue(JournalEventSync.detailChanges(in: saved, events: [e], seen: opened.seen).notes.isEmpty)
        let empty = event()
        XCTAssertEqual(JournalEventSync.detailChanges(in: saved, events: [empty], seen: [:]).notes[empty.id], list)
    }

    // MARK: - 收回、換天

    func testPuttingASessionBackKeepsItsDetails() {
        let e = event()
        let removed = FileSystemStore.removingPlannedLine(for: e, in: saved.replacingOccurrences(of: "- [x]", with: "- [ ]"))
        XCTAssertTrue(removed?.hasPrefix("- [ ] 寫流程 ") == true)
        let back = FileSystemStore.restoringPlannedLine(for: e, in: removed ?? "")
        XCTAssertEqual(back.components(separatedBy: "寫流程").count, 2, "只有一行")
        XCTAssertEqual(FileSystemStore.plannedDetails(of: e, in: back), list)
        XCTAssertTrue(back.contains("09:00–11:00 寫流程"))
    }

    func testMovingToAnotherDayTakesTheDetailsAlong() throws {
        let root = try TestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileSystemStore(noteLinks: NoteLinkIndex(), librarySync: LibrarySync())
        store.setRoot(root)
        let old = event(notes: list)
        store.rewriteJournal(on: old.start) { _ in saved }
        XCTAssertEqual(store.editableNotes(of: old), list)

        let new = event("寫流程", 9, 11, day: 25, notes: list + "\n4. 寄出")
        store.saveEventEdit(from: old, to: new)
        let before = try String(contentsOf: XCTUnwrap(store.journalURL(for: old.start)), encoding: .utf8)
        XCTAssertFalse(before.contains("記下來"))
        XCTAssertTrue(before.contains("今天的心得"))
        let after = try String(contentsOf: XCTUnwrap(store.journalURL(for: new.start)), encoding: .utf8)
        XCTAssertTrue(after.hasPrefix("- [x] 09:00–11:00 寫流程 @est(2h) !high @pomo(2)\n\n  1. 記下來\n"), after)
        XCTAssertEqual(store.editableNotes(of: new), list + "\n4. 寄出")
    }

    /// 內容裡的 --- 不是規劃段的分隔線
    func testRuleInsideDetailsIsNotTheSectionRule() {
        let text = "- [ ] 09:00–11:00 寫流程\n\n  a\n\n  ---\n\n  b\n\n---\n\n心得"
        XCTAssertEqual(FileSystemStore.plannedSectionRule(in: text.components(separatedBy: "\n")), 8)
    }
}
