import SwiftUI
import UIKit

/// The system calendar preserves VoiceOver navigation and marks each day with completed work.
struct TrainingCalendar: UIViewRepresentable {
    @Binding var selected: Date
    let trainingDays: [Date]
    private let calendar = Calendar.current

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICalendarView {
        let view = UICalendarView()
        view.calendar = calendar
        view.locale = .current
        view.delegate = context.coordinator
        view.selectionBehavior = UICalendarSelectionSingleDate(delegate: context.coordinator)
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        return view
    }

    func updateUIView(_ view: UICalendarView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        let newDays = Set(trainingDays.map { calendar.startOfDay(for: $0) })
        let changed = newDays.symmetricDifference(coordinator.days)
        coordinator.days = newDays
        if !changed.isEmpty {
            view.reloadDecorations(forDateComponents: changed.map(components), animated: false)
        }
        let selection = view.selectionBehavior as? UICalendarSelectionSingleDate
        let day = components(selected)
        if selection?.selectedDate?.year != day.year || selection?.selectedDate?.month != day.month ||
            selection?.selectedDate?.day != day.day {
            selection?.setSelected(day, animated: false)
        }
    }

    private func components(_ date: Date) -> DateComponents {
        calendar.dateComponents([.year, .month, .day], from: date)
    }

    final class Coordinator: NSObject, UICalendarViewDelegate, UICalendarSelectionSingleDateDelegate {
        var parent: TrainingCalendar
        var days: Set<Date> = []
        init(_ parent: TrainingCalendar) { self.parent = parent }

        func calendarView(_ calendarView: UICalendarView, decorationFor dateComponents: DateComponents) -> UICalendarView.Decoration? {
            guard let date = parent.calendar.date(from: dateComponents),
                  days.contains(parent.calendar.startOfDay(for: date)) else { return nil }
            return .default(color: calendarView.tintColor, size: .small)
        }

        func dateSelection(_ selection: UICalendarSelectionSingleDate, didSelectDate dateComponents: DateComponents?) {
            guard let dateComponents, let day = parent.calendar.date(from: dateComponents) else { return }
            parent.selected = day
        }
    }
}
