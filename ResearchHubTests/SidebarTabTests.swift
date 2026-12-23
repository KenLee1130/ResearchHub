// 側欄分頁列：系統選取底色有關掉、鍵盤 ↑↓ 與點選仍能換分頁。
// 要看畫面時把側欄畫成 PNG（平常略過）：
//   TEST_RUNNER_SIDEBAR_SNAPSHOTS=1 xcodebuild test … -only-testing:ResearchHubTests/SidebarTabTests
// 圖存在測試的暫存資料夾，路徑印在測試紀錄裡（SNAPSHOT 開頭）。
import XCTest
import SwiftUI
@testable import ResearchHub
@testable import HubCore

@MainActor
final class SidebarTabTests: XCTestCase {
    @Observable final class Selection { var tab: AppTab? = .home }

    /// 跟 RootView 的側欄同樣的組法（筆記列帶可展開的檔案樹）
    private struct Sidebar: View {
        @Bindable var selection: Selection
        var compact = false
        @State private var expanded = true

        var body: some View {
            List(selection: $selection.tab) {
                ForEach(AppTab.allCases) { item in
                    let label = SidebarTabLabel(item: item, selected: (selection.tab ?? .home) == item, compact: compact)
                    if item == .notes && !compact {
                        DisclosureGroup(isExpanded: $expanded) {
                            ForEach(["QIC", "量子糾錯"], id: \.self) { Text($0).font(.callout) }
                        } label: { label.tag(item) }
                    } else {
                        label.tag(item)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
    }

    func testNativeHighlightIsOffAndKeysAndClicksStillSelect() throws {
        let selection = Selection()
        let window = makeWindow(Sidebar(selection: selection), dark: true, width: 220)
        defer { window.close() }
        let table = try XCTUnwrap(tableView(in: window.contentView))
        XCTAssertEqual(table.selectionHighlightStyle, .none)

        window.makeFirstResponder(table)
        press(125, "\u{F701}", in: table, window)   // ↓
        XCTAssertEqual(selection.tab, .notes)
        press(126, "\u{F700}", in: table, window)   // ↑
        XCTAssertEqual(selection.tab, .home)
        click(row: table.numberOfRows - 1, in: table, window)
        XCTAssertEqual(selection.tab, .ledger)
        XCTAssertEqual(table.selectionHighlightStyle, .none, "換分頁後 SwiftUI 沒有把系統底色設回來")
    }

    func testSnapshots() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIDEBAR_SNAPSHOTS"] != nil, "只有要看畫面時才跑")
        for dark in [true, false] {
            let mode = dark ? "dark" : "light"
            for tab in AppTab.allCases {
                let selection = Selection()
                selection.tab = tab
                try snapshot(Sidebar(selection: selection), "\(tab)-\(mode)", dark: dark, width: 220)
            }
            let selection = Selection()
            selection.tab = .ledger
            try snapshot(Sidebar(selection: selection, compact: true), "compact-\(mode)", dark: dark, width: 68)
        }
    }

    // MARK: - 工具

    private func press(_ code: UInt16, _ characters: String, in table: NSTableView, _ window: NSWindow) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
        else { return XCTFail("做不出按鍵事件") }
        table.keyDown(with: event)
        RunLoop.main.run(until: .now + 0.3)
    }

    private func click(row: Int, in table: NSTableView, _ window: NSWindow) {
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return XCTFail("做不出滑鼠事件") }
        NSApp.postEvent(up, atStart: false)   // mouseDown 會自己等放開，先排好才不會卡住
        // 直接交給清單：測試視窗不在前景，走 window.sendEvent 的話第一下會被當成「把視窗叫到前面」
        table.mouseDown(with: down)
        RunLoop.main.run(until: .now + 0.3)
    }

    private func tableView(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { self.tableView(in: $0) }.first
    }

    /// 放進螢幕外的視窗，不搶使用者的焦點
    private func makeWindow(_ view: some View, dark: Bool, width: CGFloat) -> NSWindow {
        let size = CGSize(width: width, height: 270)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: view
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.locale, Locale(identifier: "zh_TW")))
        window.orderBack(nil)
        RunLoop.main.run(until: .now + 0.6)
        return window
    }

    private func snapshot(_ view: some View, _ name: String, dark: Bool, width: CGFloat) throws {
        let window = makeWindow(view, dark: dark, width: width)
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sidebar-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name + ".png")
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
        print("SNAPSHOT", url.path)
    }
}
