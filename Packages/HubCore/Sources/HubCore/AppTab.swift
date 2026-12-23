import Foundation

/// 五個分頁（macOS 側欄與 iOS 分頁都用得到）。rawValue 是中文，當字串目錄的 key；
/// 顯示用的 `title: LocalizedStringKey` 在 app 的 AppEnums.swift（SwiftUI 不進 HubCore）。
public enum AppTab: String, CaseIterable, Identifiable, Sendable {
    case home = "首頁"
    case notes = "筆記"
    case papers = "論文"
    case journal = "日記"
    case ledger = "記帳"

    public var id: String { rawValue }
}
