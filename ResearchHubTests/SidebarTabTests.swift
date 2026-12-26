// 側欄分頁列：系統選取底色有關掉、鍵盤 ↑↓ 與點選仍能換分頁；
// 五列的圖示＋字樣都在清單正中間、列高不隨選取改變、「筆記」的展開箭頭看得到也點得到。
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

    func testRowsAreCentredAndKeepTheirHeight() throws {
        for width in [CGFloat(122), 220, 312] {   // 122 = 還有字的最窄側欄 130 減掉拖曳把手 8；312 = 最寬
            for tab in AppTab.allCases {
                let selection = Selection()
                selection.tab = tab
                let window = makeWindow(Sidebar(selection: selection), dark: true, width: width)
                defer { window.close() }
                let table = try XCTUnwrap(tableView(in: window.contentView))
                let image = try render(window)
                let arrow = try XCTUnwrap(disclosureButton(in: table))
                let arrowRect = arrow.convert(arrow.bounds, to: window.contentView)
                // 展開的筆記樹佔第 2、3 列，其餘是五個分頁
                let rows = [0, 1, 4, 5, 6].map { table.convert(table.rect(ofRow: $0), to: window.contentView) }
                XCTAssertEqual(Set(rows.map(\.height)).count, 1, "選取的列跟其他列一樣高")

                let centres = try rows.map { row in
                    // 「筆記」那列從箭頭右邊開始量；按鈕右緣有 2 pt 空白，最窄時選到的字會貼進去
                    let left = row.intersects(arrowRect) ? arrowRect.maxX - 2 : row.minX
                    let area = CGRect(x: left, y: row.minY, width: row.maxX - left, height: row.height)
                    return try XCTUnwrap(inkCentre(in: area, of: image))
                }
                for centre in centres { XCTAssertEqual(centre, width / 2, accuracy: 1, "\(tab) 寬 \(width)") }
                XCTAssertLessThanOrEqual(try XCTUnwrap(centres.max()) - XCTUnwrap(centres.min()), 1, "五列同一條中線")
                XCTAssertNotNil(inkCentre(in: arrowRect, of: image), "展開箭頭有畫出來")
            }
        }
    }

    func testDisclosureArrowTogglesTheTree() throws {
        let window = makeWindow(Sidebar(selection: Selection()), dark: true, width: 220)
        defer { window.close() }
        let table = try XCTUnwrap(tableView(in: window.contentView))
        let arrow = try XCTUnwrap(disclosureButton(in: table))
        let point = arrow.convert(NSPoint(x: arrow.bounds.midX, y: arrow.bounds.midY), to: window.contentView?.superview)
        XCTAssertTrue(window.contentView?.hitTest(point) === arrow, "箭頭沒有被列的內容蓋住")
        XCTAssertEqual(table.numberOfRows, 7)
        arrow.performClick(nil)
        RunLoop.main.run(until: .now + 0.6)
        XCTAssertEqual(table.numberOfRows, 5)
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
            selection.tab = .notes
            try snapshot(Sidebar(selection: selection), "narrow-\(mode)", dark: dark, width: 122)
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

    private func disclosureButton(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.identifier == NSOutlineView.disclosureButtonIdentifier { return button }
        return view.subviews.lazy.compactMap { self.disclosureButton(in: $0) }.first
    }

    private func render(_ window: NSWindow) throws -> NSBitmapImageRep {
        let host = try XCTUnwrap(window.contentView)
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        return image
    }

    /// 區域裡明顯比底色亮的像素，左右邊界的中點（pt）；沒有就 nil。只用在深色模式
    private func inkCentre(in area: CGRect, of image: NSBitmapImageRep) -> CGFloat? {
        let scale = CGFloat(image.pixelsWide) / image.size.width
        var low = Int.max, high = Int.min
        for y in Int(area.minY * scale)..<min(Int(area.maxY * scale), image.pixelsHigh) {
            for x in Int(area.minX * scale)..<min(Int(area.maxX * scale), image.pixelsWide) {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.greenComponent > 0.35 else { continue }
                low = min(low, x)
                high = max(high, x)
            }
        }
        return low <= high ? CGFloat(low + high + 1) / 2 / scale : nil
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
        let image = try render(window)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sidebar-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name + ".png")
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
        print("SNAPSHOT", url.path)
    }
}
