import SwiftUI

struct ExploreMapTimeline: View {
    let buckets: [TimeBucket]
    let after: Date?
    let before: Date?
    let apply: (Date?, Date?) -> Void
    @State private var draft: ClosedRange<Int>?
    @State private var draggingStart: Bool?

    private var months: [(date: Date, count: Int)] {
        buckets.compactMap { bucket in
            ImmichDate.parse(String(bucket.timeBucket.prefix(10))).map { ($0, bucket.count) }
        }.sorted { $0.date < $1.date }
    }

    var body: some View {
        let months = months
        if !months.isEmpty {
            let first = after.flatMap { start in months.lastIndex { $0.date <= start } } ?? months.startIndex
            let last = before.flatMap { end in months.lastIndex { $0.date < end } } ?? (months.count - 1)
            let selected = draft ?? min(first, last)...max(first, last)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Time Machine").font(.caption.weight(.medium))
                    Spacer()
                    if after != nil || before != nil {
                        Button("All Time") { apply(nil, nil) }
                            .buttonStyle(.link).font(.caption)
                    }
                    Text(rangeLabel(months[selected.lowerBound].date, months[selected.upperBound].date))
                        .font(.caption.monospacedDigit())
                }
                slider(months: months, selected: selected)
            }
            .padding(10)
            .frame(maxWidth: 660)
            .modifier(MapTimelineGlass())
            .padding(.horizontal, 16)
        }
    }

    private func slider(months: [(date: Date, count: Int)], selected: ClosedRange<Int>) -> some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 16)
            let maximum = max(1, months.map(\.count).max() ?? 1)
            let lower = coordinate(selected.lowerBound, count: months.count, width: width)
            let upper = coordinate(selected.upperBound, count: months.count, width: width)
            ZStack(alignment: .topLeading) {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(months.indices, id: \.self) { index in
                        Rectangle()
                            .fill(.primary.opacity(selected.contains(index) ? 0.24 : 0.10))
                            .frame(maxWidth: .infinity)
                            .frame(height: max(2, 18 * CGFloat(months[index].count) / CGFloat(maximum)))
                    }
                }
                .frame(height: 19, alignment: .bottom)
                Capsule().fill(.primary.opacity(0.19)).frame(width: width, height: 2)
                    .offset(x: 8, y: 29)
                Capsule().fill(.primary.opacity(0.68)).frame(width: max(2, upper - lower), height: 2)
                    .offset(x: lower, y: 29)
                thumb(at: lower, label: "Start", index: selected.lowerBound, months: months, other: selected.upperBound, isStart: true)
                thumb(at: upper, label: "End", index: selected.upperBound, months: months, other: selected.lowerBound, isStart: false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let previous = draft ?? selected
                    if draggingStart == nil {
                        draggingStart = abs(value.startLocation.x - lower) <= abs(value.startLocation.x - upper)
                    }
                    let fraction = min(1, max(0, (value.location.x - 8) / width))
                    let index = Int((fraction * CGFloat(months.count - 1)).rounded())
                    if draggingStart == true { draft = min(index, previous.upperBound)...previous.upperBound }
                    else { draft = previous.lowerBound...max(index, previous.lowerBound) }
                }
                .onEnded { _ in
                    if let draft { commit(draft, months: months) }
                    draft = nil
                    draggingStart = nil
                })
        }
        .frame(height: 46)
    }

    private func thumb(at x: CGFloat, label: LocalizedStringKey, index: Int,
                       months: [(date: Date, count: Int)], other: Int, isStart: Bool) -> some View {
        Circle().fill(.primary.opacity(0.82))
            .frame(width: 13, height: 13)
            .frame(width: 28, height: 28)
            .position(x: x, y: 30)
            .accessibilityLabel(Text(label))
            .accessibilityValue(months[index].date.formatted(.dateTime.month().year()))
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 1 : -1
                let next = min(months.count - 1, max(0, index + step))
                let range = isStart ? min(next, other)...other : other...max(next, other)
                commit(range, months: months)
            }
    }

    private func coordinate(_ index: Int, count: Int, width: CGFloat) -> CGFloat {
        8 + width * CGFloat(index) / CGFloat(max(1, count - 1))
    }

    private func commit(_ range: ClosedRange<Int>, months: [(date: Date, count: Int)]) {
        let start = months[range.lowerBound].date
        let last = months[range.upperBound].date
        let end = Calendar.current.date(byAdding: DateComponents(month: 1, day: -1), to: last) ?? last
        apply(start, end)
    }

    private func rangeLabel(_ from: Date, _ to: Date) -> String {
        let style = Date.FormatStyle(timeZone: TimeZone(secondsFromGMT: 0)!).month(.abbreviated).year()
        if from == to { return from.formatted(style) }
        return "\(from.formatted(style)) – \(to.formatted(style))"
    }
}

private struct MapTimelineGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.clear, in: .rect(cornerRadius: 14))
        } else {
            content.background(.thinMaterial, in: .rect(cornerRadius: 14))
        }
    }
}
