#if os(macOS)
import SwiftUI
import HubStore
import HubCore

/// 新增 / 編輯事件的視窗，含標籤管理（增刪、調色）。欄位本體在 `EventFormFields`（與 iPhone 共用）。
struct EventEditorSheet: View {
    @Environment(EventStore.self) private var eventStore
    @Environment(FileSystemStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State var draft: CalendarEvent
    let isNew: Bool
    /// 刪事件時把日記那一行退回「沒排時段」。日記頁會傳進來（那天開在編輯器時要改編輯器的文字）；
    /// 沒傳就由 store 直接改檔。
    var unscheduleLine: ((CalendarEvent) -> Void)? = nil
    /// 日記頁打開時多的動作：換圖示、做完了、退回左邊的清單。沒傳就不顯示。
    var plan: PlanControls? = nil

    struct PlanControls {
        let style: SessionStyle
        /// 自己挑過的圖示；nil = 自動
        let chosenIcon: PlanIcon?
        let setIcon: (PlanIcon?) -> Void
        let setDone: (Bool) -> Void
        /// nil = 這一段不能退回（做完了、重複的、已經退過）
        let returnToList: (() -> Void)?
    }

    @State private var pickedIcon: PlanIcon??
    @State private var showIconPicker = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let plan { iconButton(plan) }
                Text(isNew ? "新增事件" : "編輯事件").font(.headline)
            }
            .padding(.top, 14)

            Form {
                EventFormFields(draft: $draft)
            }
            .formStyle(.grouped)

            if let plan { planRow(plan) }

            HStack {
                if !isNew {
                    Button(role: .destructive) {
                        // 用存著的那份（表單裡的標題可能改到一半），日記那一行是照它寫的
                        let stored = eventStore.events.first { $0.id == draft.id } ?? draft
                        eventStore.delete(draft)
                        unschedule(stored)
                        dismiss()
                    } label: {
                        Text("刪除")
                    }
                    if let planID = draft.planID, let planTitle = draft.planTitle,
                       eventStore.events(inPlan: planID).count > 1 {
                        Button(role: .destructive) {
                            let sessions = eventStore.events(inPlan: planID)
                            eventStore.deletePlan(planID)
                            sessions.forEach(unschedule)
                            dismiss()
                        } label: {
                            Text("刪除整個規劃（\(eventStore.events(inPlan: planID).count) 段）")
                        }
                        .help("刪掉「\(planTitle)」規劃排出來的全部時段")
                    }
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "新增" : "儲存") {
                    var event = draft
                    if event.end < event.start { event.end = event.start }
                    if isNew {
                        eventStore.add(event)
                    } else {
                        let old = eventStore.events.first { $0.id == event.id }
                        let fixed = eventStore.applyingSeriesDates(event)
                        eventStore.update(fixed)
                        if let old { store.syncPlannedLine(from: old, to: fixed) }
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(14)
        }
        .frame(width: 440, height: 620)
    }

    // MARK: - 日記頁的動作

    private func iconButton(_ plan: PlanControls) -> some View {
        let chosen = pickedIcon ?? plan.chosenIcon
        return Button { showIconPicker = true } label: {
            PlanIconGlyph(icon: chosen ?? .guess(from: plan.style.name), name: plan.style.name, size: 26)
                .frame(width: 26, height: 26)
                .background(JournalPalette.grid.mix(with: plan.style.color, by: 0.45), in: JournalPalette.rounded(8))
        }
        .buttonStyle(.plain)
        .help("換圖示")
        .accessibilityLabel(Text("換圖示"))
        .popover(isPresented: $showIconPicker) {
            PlanIconPicker(name: plan.style.name, color: plan.style.color, chosen: chosen) { icon in
                plan.setIcon(icon)
                pickedIcon = .some(icon)
                showIconPicker = false
            }
        }
    }

    /// 這兩個按了就生效並關掉視窗；照存著的那份做，表單裡改到一半的不算
    private func planRow(_ plan: PlanControls) -> some View {
        let isDone = plan.style.status == .done
        return HStack {
            Button(isDone ? "改回沒做完" : "做完了") { plan.setDone(!isDone); dismiss() }
            if let returnToList = plan.returnToList {
                Button("退回左邊的清單") { returnToList(); dismiss() }
                    .help(plan.style.status == .missed
                          ? "標成要重排；行事曆上原本的時段會留著"
                          : "從行事曆拿掉，這件事留在「要排的事」")
            }
            Spacer()
        }
        .padding(.horizontal, 14)
    }

    private func unschedule(_ event: CalendarEvent) {
        if let unscheduleLine { unscheduleLine(event) } else { store.unscheduleLine(for: event) }
    }
}
#endif
