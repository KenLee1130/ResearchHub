#if os(macOS)
import SwiftUI
import HubStore
import UniformTypeIdentifiers

/// 設定視窗（Cmd+, 或側欄齒輪開啟）。
struct SettingsView: View {
    @AppStorage("settings.language") private var language = AppLanguage.system.rawValue

    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("一般", systemImage: "gearshape") }
            PomodoroSettingsView()
                .tabItem { Label("蕃茄鐘", systemImage: "timer") }
        }
        .frame(width: 440)
        .environment(\.locale, AppLanguage(rawValue: language)?.locale ?? .autoupdatingCurrent)
        // 語言改變時整個重建，讓兩個分頁的字串都即時更新。
        .id(language)
    }
}

// MARK: - 一般
// （AppAppearance / AppLanguage 移到 Models/AppEnums.swift，iOS 版共用）

struct GeneralSettingsView: View {
    @Environment(FileSystemStore.self) private var store
    @AppStorage("settings.appearance") private var appearance = AppAppearance.system.rawValue
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.ambient.rawValue
    @AppStorage("settings.editorFontSize") private var editorFontSize = 14.0
    @AppStorage("settings.language") private var language = AppLanguage.system.rawValue
    @AppStorage("settings.userName") private var userName = ""
    @AppStorage(ZoteroStore.portKey) private var zoteroPort = ZoteroStore.defaultPort
    /// 日記分頁時間軸的預設範圍；有更早／更晚的事件時軸會自己延伸
    @AppStorage("timeline.startHour") private var timelineStart = 8
    @AppStorage("timeline.endHour") private var timelineEnd = 22
    @State private var showFolderPicker = false

    var body: some View {
        Form {
            Picker("主題", selection: $themeRaw) {
                ForEach(AppTheme.allCases) { t in
                    Text(t.label).tag(t.rawValue)
                }
            }
            .pickerStyle(.segmented)

            Text((AppTheme(rawValue: themeRaw) ?? .ambient).summary)
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("外觀", selection: $appearance) {
                ForEach(AppAppearance.allCases) { a in
                    Text(a.label).tag(a.rawValue)
                }
            }
            .pickerStyle(.segmented)
            // 墨黑本來就是深色，淺色的語意色壓在黑底上會看不見，所以這裡鎖住
            .disabled(AppTheme(rawValue: themeRaw) == .ink)

            Stepper("時間軸從：\(timelineStart) 點", value: $timelineStart, in: 0...23)
                .onChange(of: timelineStart) { _, v in if timelineEnd <= v { timelineEnd = v + 1 } }
            Stepper("時間軸到：\(timelineEnd) 點", value: $timelineEnd, in: 1...24)
                .onChange(of: timelineEnd) { _, v in if timelineStart >= v { timelineStart = v - 1 } }
            Text("日記分頁的時間軸固定顯示這個範圍；其他時間只顯示有行程或番茄鐘的時段。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("語言", selection: $language) {
                ForEach(AppLanguage.allCases) { l in
                    Text(l.label).tag(l.rawValue)
                }
            }
            .onChange(of: language) { _, newValue in
                (AppLanguage(rawValue: newValue) ?? .system).apply()
            }

            Text("語言切換會即時套用。")
                .font(.caption)
                .foregroundStyle(.secondary)

            LabeledContent("你的名字") {
                TextField("", text: $userName)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 200)
            }

            LabeledContent("編輯器字級") {
                HStack {
                    Slider(value: $editorFontSize, in: 11...20, step: 1)
                        .frame(width: 180)
                    Text("\(Int(editorFontSize)) pt")
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
            }

            LabeledContent("筆記根資料夾") {
                VStack(alignment: .trailing, spacing: 4) {
                    Button("變更…") { showFolderPicker = true }
                    Text(store.rootURL?.path ?? "尚未選擇")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 240, alignment: .trailing)
                }
            }

            Section("整合") {
                LabeledContent("Zotero 本地 API 埠") {
                    TextField(
                        "", value: $zoteroPort,
                        format: .number.grouping(.never))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                }
                Text("預設 23119。需在 Zotero 設定 → 進階 啟用本地 API；改埠後重新整理論文分頁即生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("外部工具可用 researchhub://note?path=… 或 researchhub://journal?date=YYYY-MM-DD 開啟本 app；資料接口說明在根資料夾的 .hub/README.md。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder]
        ) { result in
            if case .success(let url) = result {
                store.setRoot(url)
            }
        }
    }
}

// MARK: - 蕃茄鐘

struct PomodoroSettingsView: View {
    @AppStorage(PomodoroModel.SettingsKey.workMinutes) private var work = 25
    @AppStorage(PomodoroModel.SettingsKey.shortBreakMinutes) private var shortBreak = 5
    @AppStorage(PomodoroModel.SettingsKey.longBreakMinutes) private var longBreak = 15
    @AppStorage(PomodoroModel.SettingsKey.cycleLength) private var cycle = 4

    // 完成小視窗各欄位是否必填
    @AppStorage(PomodoroModel.SettingsKey.requireContinueWorkMinutes) private var reqContinueWork = false
    @AppStorage(PomodoroModel.SettingsKey.requireLastWorkNote) private var reqLastWork = false
    @AppStorage(PomodoroModel.SettingsKey.requirePlannedNote) private var reqPlanned = false
    @AppStorage(PomodoroModel.SettingsKey.requireExtendBreakMinutes) private var reqExtendBreak = true
    @AppStorage("gate.manualGate") private var manualGate = false
    @Environment(PomodoroModel.self) private var pomodoro

    var body: some View {
        Form {
            Section {
                Stepper("專注時長：\(work) 分鐘", value: $work, in: 5...90, step: 5)
                Stepper("短休息：\(shortBreak) 分鐘", value: $shortBreak, in: 1...30)
                Stepper("長休息：\(longBreak) 分鐘", value: $longBreak, in: 5...60, step: 5)
                Stepper("一輪顆數：\(cycle) 顆", value: $cycle, in: 1...12)
                Text("完成一輪 \(cycle) 顆後進入長休息。設定在目前的鐘尚未開始時立即生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("手機閱讀關卡") {
                Toggle("專注模式（手動啟用）", isOn: $manualGate)
                    .onChange(of: manualGate) { _, v in pomodoro.manualGate = v }
                Text("蕃茄鐘的工作階段會自動啟用關卡；這個開關讓你不靠蕃茄鐘也能啟用。手機端在「設定 → 閱讀關卡」選要擋哪些 app。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("完成時的輸入欄位（必填／可留空）") {
                Toggle("工作結束 → 繼續工作：還要工作多久", isOn: $reqContinueWork)
                Toggle("工作結束 → 開始休息：上一輪做了什麼", isOn: $reqLastWork)
                Toggle("休息結束 → 繼續工作：預計做什麼", isOn: $reqPlanned)
                Toggle("休息結束 → 繼續休息：還要休息多久", isOn: $reqExtendBreak)
                Text("打開＝該欄位必填（沒填就不能按該按鈕）；關閉＝可留空。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }
}
#endif
