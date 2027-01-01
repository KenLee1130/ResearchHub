#if os(macOS)
import SwiftUI
import HubCore
import HubStore

/// 月檢視點一天跳出來的預覽：不離開月曆就能看那天有什麼、打勾、加一件待辦。
struct DayPreviewCard: View {
    let day: BoardDay
    let locale: Locale
    let actions: PlanBoardActions
    /// 那天日記的原文（取待辦以外的文字）
    let journalText: String
    let onShift: (Int) -> Void
    let onOpenEvent: (CalendarEvent) -> Void
    let onOpenDay: () -> Void
    let onClose: () -> Void

    @State private var newTodo = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            if !facts.isEmpty { Text(verbatim: facts).font(.caption).foregroundStyle(.secondary) }
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(day.sessions) { sessionRow($0) }
                    if !day.sessions.isEmpty, !day.todos.isEmpty { Divider() }
                    ForEach(day.todos, id: \.lineIndex) { todoRow($0) }
                    if !prose.isEmpty {
                        if !day.sessions.isEmpty || !day.todos.isEmpty { Divider() }
                        ForEach(Array(prose.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if day.sessions.isEmpty, day.todos.isEmpty, prose.isEmpty {
                        Text("這天還沒寫東西。").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            TextField("加一件待辦，Enter", text: $newTodo)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    actions.addTodo(newTodo, on: day.date)
                    newTodo = ""
                }
            Button(action: onOpenDay) { Text("打開這天的日記").frame(maxWidth: .infinity) }
        }
        .padding(13)
        .background(JournalPalette.side, in: JournalPalette.rounded(14))
        .overlay { JournalPalette.rounded(14).strokeBorder(JournalPalette.line, lineWidth: 1) }
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .onTapGesture {}   // 點卡片空白處不要穿到底下的月曆
    }

    private var header: some View {
        HStack(spacing: 2) {
            Text(verbatim: JournalFormat.string(day.date, template: "MdEEE", locale: locale)).font(.headline)
            Spacer()
            iconButton("chevron.left", L("前一天")) { onShift(-1) }
            iconButton("chevron.right", L("後一天")) { onShift(1) }
            iconButton("xmark", L("關閉"), action: onClose).keyboardShortcut(.cancelAction)
        }
    }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).padding(5).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text(verbatim: label))
    }

    private var facts: String {
        var parts: [String] = []
        if day.plannedMinutes > 0 { parts.append(L("排了 \(JournalFormat.hours(day.plannedMinutes))")) }
        if day.focusMinutes > 0 { parts.append(L("專注 \(JournalFormat.hours(day.focusMinutes))")) }
        if !day.notes.isEmpty { parts.append(L("筆記：\(day.notes.joined(separator: "、"))")) }
        return parts.joined(separator: "・")
    }

    // MARK: - 列

    private func sessionRow(_ session: BoardSession) -> some View {
        let isDone = session.style.status == .done
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            checkbox(isDone, label: session.event.title) { actions.setDone(session.event, !isDone) }
            Button { onOpenEvent(session.event) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: session.event.title)
                        .fontWeight(.semibold)
                        .strikethrough(isDone)
                        .foregroundStyle(isDone ? Color.secondary : Color.primary)
                    Text(verbatim: JournalFormat.range(session.event))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(session.style.status == .missed ? JournalPalette.missed : Color.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("改時間、名稱、圖示")
        }
        .padding(.trailing, 12)
        .overlay(alignment: .trailing) { Capsule().fill(session.style.color).frame(width: 4).padding(.vertical, 2) }
    }

    private func todoRow(_ todo: TodoLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            checkbox(todo.done, label: todo.meta.displayText) { actions.setDone(todo, !todo.done, on: day.date) }
            Text(verbatim: todo.meta.displayText)
                .strikethrough(todo.done)
                .foregroundStyle(todo.done ? Color.secondary : Color.primary)
        }
    }

    private func checkbox(_ isOn: Bool, label: String, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// 待辦以外的前幾行文字
    private var prose: [AttributedString] {
        journalText.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "---" && !$0.hasPrefix("- [") && !$0.hasPrefix("![") }
            .prefix(8)
            .map { line in
                let text = line.replacingOccurrences(of: #"^(#{1,6}|>|[-*+])\s+"#, with: "", options: .regularExpression)
                return (try? AttributedString(markdown: text)) ?? AttributedString(text)
            }
    }
}
#endif
