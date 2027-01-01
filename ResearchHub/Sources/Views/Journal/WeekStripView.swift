#if os(macOS)
import SwiftUI
import HubCore

/// 日檢視最上面那一條：這一週七天，點一天就換過去。每天寫排了多久、還剩幾件待辦。
struct WeekStripView: View {
    struct Day: Identifiable, Equatable {
        let date: Date
        let plannedMinutes: Int
        let openTodos: Int
        var id: Date { date }
    }

    let days: [Day]
    let selected: Date
    let locale: Locale
    let onSelect: (Date) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(zip(days, JournalFormat.weekdaySymbols(locale))), id: \.0.date) { day, symbol in
                dayButton(day, symbol: symbol)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private func dayButton(_ day: Day, symbol: String) -> some View {
        let isSelected = Calendar.current.isDate(day.date, inSameDayAs: selected)
        let shape = JournalPalette.rounded(9)
        return Button { onSelect(day.date) } label: {
            VStack(spacing: 1) {
                DayBadge(symbol: symbol, date: day.date)
                Text(verbatim: summary(day)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(isSelected ? Color.accentColor.opacity(0.16) : JournalPalette.side, in: shape)
            .overlay { shape.strokeBorder(isSelected ? Color.accentColor : JournalPalette.line, lineWidth: 1) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func summary(_ day: Day) -> String {
        let hours = day.plannedMinutes > 0 ? JournalFormat.hours(day.plannedMinutes) : L("空")
        return day.openTodos > 0 ? hours + L("・剩 \(day.openTodos)") : hours
    }
}
#endif
