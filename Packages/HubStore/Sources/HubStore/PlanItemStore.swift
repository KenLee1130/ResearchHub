import Foundation
import HubCore
import Observation
import Combine

/// 「要排的事」清單，落地於根資料夾的 `.hub/plan-items.json`。
///
/// 只存清單本身（名稱、顏色、圖示）；排出去的段是一般的行事曆事件，靠 `planID` 對回來。
/// 讀寫規則跟 `EventStore` 一樣：改之前先重讀，iCloud 還沒下載完時不覆寫雲端那份。
@MainActor
@Observable
public final class PlanItemStore {
    private let librarySync: LibrarySync

    public init(librarySync: LibrarySync) { self.librarySync = librarySync }

    public private(set) var file = PlanItemsFile()

    private var fileURL: URL?
    /// plan-items.json 已確實讀到（或確定不存在）。還沒下載完時是 false，這時不能存檔。
    private var ready = false
    /// 還沒下載完時使用者就動了手：等檔案到了合併後再存
    private var editedWhileNotReady = false
    private var libraryObserver: AnyCancellable?

    // MARK: - 讀寫

    public func configure(rootURL: URL?) {
        guard let rootURL else {
            fileURL = nil
            file = PlanItemsFile()
            return
        }
        let hub = rootURL.appendingPathComponent(".hub", isDirectory: true)
        let target = hub.appendingPathComponent("plan-items.json")
        guard target.path != fileURL?.path else { return }
        try? FileManager.default.createDirectory(at: hub, withIntermediateDirectories: true)
        fileURL = target
        file = PlanItemsFile()
        ready = false
        editedWhileNotReady = false
        load()
        libraryObserver = librarySync.changes
            .receive(on: RunLoop.main)
            .sink { [weak self] change in
                guard let self, change.affects(self.fileURL) else { return }
                self.load()
            }
    }

    private func load() {
        guard let fileURL else { return }
        switch LibraryFileRead.read(fileURL) {
        case .data(let data):
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let disk = try? decoder.decode(PlanItemsFile.self, from: data) else {
                ready = false   // 讀到一半的檔或壞檔：別覆寫
                return
            }
            ready = true
            if editedWhileNotReady {
                editedWhileNotReady = false
                file = Self.merging(disk: disk, local: file)
                save()
            } else if file != disk {
                file = disk
            }
        case .missing:
            // 第一次用才會有這個檔：清單是空的就不寫，免得每個資料夾都多一個空檔
            ready = true
            if editedWhileNotReady {
                editedWhileNotReady = false
                save()
            } else if file != PlanItemsFile() {
                file = PlanItemsFile()
            }
        case .notDownloaded:
            ready = false
        }
    }

    private func save() {
        guard let fileURL else { return }
        guard ready else {
            editedWhileNotReady = true
            librarySync.syncNow()
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(file) { try? data.write(to: fileURL, options: .atomic) }
    }

    /// 以磁碟那份為主，補上只存在本機的。
    static func merging(disk: PlanItemsFile, local: PlanItemsFile) -> PlanItemsFile {
        var merged = disk
        merged.items = mergeByID(disk: disk.items, local: local.items)
        merged.icons = disk.icons.merging(local.icons) { _, mine in mine }
        merged.hidden = disk.hidden + local.hidden.filter { !disk.hidden.contains($0) }
        merged.returned = disk.returned + local.returned.filter { !disk.returned.contains($0) }
        return merged
    }

    /// 所有修改都走這裡：先重讀、改、存。
    private func edit(_ change: (inout PlanItemsFile) -> Void) {
        load()
        change(&file)
        save()
    }

    // MARK: - 改

    /// 加幾件事到清單，顏色輪流用。
    @discardableResult
    public func add(titles: [String]) -> [PlanItem] {
        guard !titles.isEmpty else { return [] }
        var added: [PlanItem] = []
        edit { file in
            for title in titles {
                file.hidden.removeAll { $0 == PlanListRow.journalID(title) }
                let item = PlanItem(title: title, colorHex: Self.nextColor(file))
                file.items.append(item)
                added.append(item)
            }
        }
        return added
    }

    /// 用「規劃」排出來、還沒進清單的那一列：第一次拖它或換圖示時收進清單。已經在清單上就原樣回傳。
    @discardableResult
    public func adopt(id: UUID, title: String, colorHex: String?) -> PlanItem {
        if let item = file.item(id) { return item }
        let item = PlanItem(id: id, title: title, colorHex: colorHex ?? Self.nextColor(file))
        edit { file in
            file.hidden.removeAll { $0 == id || $0 == PlanListRow.journalID(title) }
            if file.item(id) == nil { file.items.append(item) }
        }
        return item
    }

    /// 從清單拿掉；已經排出去的段不動。日記裡同名的待辦與 `typedSessions` 這幾段也不再列出，不然拿掉了又會長回來。
    /// 之後另外在日記打的時段不在這份名單裡，照樣會列。
    public func remove(_ id: UUID, title: String, typedSessions: [UUID] = []) {
        edit { file in
            file.items.removeAll { $0.id == id }
            for id in [id, PlanListRow.journalID(title)] + typedSessions where !file.hidden.contains(id) { file.hidden.append(id) }
        }
    }

    /// 換圖示；nil = 回到自動。清單上的事記在那件事上，其他行程照名稱記。
    public func setIcon(_ icon: PlanIcon?, itemID: UUID?, name: String) {
        edit { file in
            if let i = file.items.firstIndex(where: { $0.id == itemID }) {
                file.items[i].icon = icon?.rawValue
            } else {
                file.icons[name] = icon?.rawValue
            }
        }
    }

    /// 過了沒做的段退回清單。
    public func markReturned(_ eventIDs: [UUID], itemID: UUID) {
        edit { file in
            let fresh = eventIDs.filter { !file.returned.contains($0) }
            file.returned += fresh
            if let i = file.items.firstIndex(where: { $0.id == itemID }) { file.items[i].redo += fresh.count }
        }
    }

    /// 重排了一段：待重排的數字少一。
    public func consumeRedo(_ itemID: UUID) {
        guard let item = file.item(itemID), item.redo > 0 else { return }
        edit { file in
            if let i = file.items.firstIndex(where: { $0.id == itemID }) { file.items[i].redo = max(file.items[i].redo - 1, 0) }
        }
    }

    /// 復原用：整份換回先前的內容。
    public func restore(_ snapshot: PlanItemsFile) {
        edit { $0 = snapshot }
    }

    private static func nextColor(_ file: PlanItemsFile) -> String {
        PlanItem.palette[file.items.count % PlanItem.palette.count]
    }
}
