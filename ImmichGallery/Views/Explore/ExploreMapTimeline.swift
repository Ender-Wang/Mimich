import SwiftUI

struct ExploreMapTimeline: View {
    let timeline: MapTimeline
    let after: Date?
    let before: Date?
    let apply: (Date?, Date?) -> Void

    @AppStorage(GridPage.library.key("order")) private var order = GridOrder.newestFirst
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var drag: DragGesture.Value?

    private static let railWidth: CGFloat = 40
    private static let inset: CGFloat = 18

    var body: some View {
        if let selected = timeline.selection(after: after, before: before) {
            VStack(alignment: .trailing, spacing: 6) {
                if timeline.months.count == 1 {
                    TimelineDatePill(title: timeline.months[0].label, isCurrent: true)
                } else {
                    slider(selected)
                }
                // Keep the track stationary when the first drag makes the reset button available.
                ZStack(alignment: .trailing) {
                    if after != nil || before != nil {
                        Button { apply(nil, nil) } label: {
                            Label("All Time", systemImage: "arrow.counterclockwise")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .adaptiveGlass(in: Capsule(), interactive: true)
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity)
                    }
                }
                .frame(height: TimelineRailStops.hitHeight)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: after != nil || before != nil)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Time Machine")
            .help("Time Machine")
        }
    }

    private func slider(_ selected: ClosedRange<Int>) -> some View {
        GeometryReader { proxy in
            let length = max(1, proxy.size.height - 2 * Self.inset)
            let range = drag.map { selection(for: $0, initial: selected, length: length) } ?? selected
            let start = Self.inset + length * timeline.position(range.lowerBound, order: order)
            let end = Self.inset + length * timeline.position(range.upperBound, order: order)
            let x: CGFloat = 13
            ZStack(alignment: .topTrailing) {
                Canvas { context, size in
                    let pitch = length / CGFloat(timeline.months.count - 1)
                    let height = min(3.5, pitch * 0.65)
                    let barStart = x + 7
                    let maxWidth = size.width - barStart - 5
                    for (index, fraction) in timeline.histogram.enumerated() where fraction > 0 {
                        // Even a single asset should read as a bar beside the handle.
                        let width = 3 + fraction * (maxWidth - 3)
                        let y = Self.inset + length * timeline.position(index, order: order)
                        let bar = CGRect(x: barStart, y: y - height / 2, width: width, height: height)
                        context.fill(Path(roundedRect: bar, cornerRadius: min(1, height / 2)),
                                     with: .color(.primary.opacity(range.contains(index) ? 0.62 : 0.2)))
                    }
                }
                Capsule().fill(.primary.opacity(0.18))
                    .frame(width: 2, height: length)
                    .position(x: x, y: proxy.size.height / 2)
                Capsule().fill(.tint)
                    .frame(width: 2, height: abs(end - start))
                    .position(x: x, y: (start + end) / 2)
                thumb(start: true, selected: range).position(x: x, y: start)
                thumb(start: false, selected: range).position(x: x, y: end)
            }
            .adaptiveGlass(in: Capsule())
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($drag) { value, drag, _ in drag = value }
                .onEnded { value in commit(selection(for: value, initial: selected, length: length)) })
            .overlay(alignment: .topTrailing) {
                labels(range, start: start, end: end, height: proxy.size.height)
                    .padding(.trailing, Self.railWidth + 6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: Self.railWidth)
    }

    private func selection(for drag: DragGesture.Value, initial: ClosedRange<Int>, length: CGFloat) -> ClosedRange<Int> {
        timeline.dragging(initial, from: (drag.startLocation.y - Self.inset) / length,
                          to: (drag.location.y - Self.inset) / length, order: order)
    }

    private func labels(_ range: ClosedRange<Int>, start: CGFloat, end: CGFloat, height: CGFloat) -> some View {
        // Separate nearby labels without moving the handles off their months.
        let gap = TimelineRailStops.hitHeight
        let center = min(height - Self.inset - gap / 2, max(Self.inset + gap / 2, (start + end) / 2))
        let top = start == end ? start : min(min(start, end), center - gap / 2)
        let bottom = max(max(start, end), center + gap / 2)
        return ZStack(alignment: .topTrailing) {
            TimelineDatePill(title: timeline.months[start <= end ? range.lowerBound : range.upperBound].label, isCurrent: true)
                .offset(y: top - TimelineRailStops.pillHeight / 2)
            if start != end {
                TimelineDatePill(title: timeline.months[start <= end ? range.upperBound : range.lowerBound].label, isCurrent: true)
                    .offset(y: bottom - TimelineRailStops.pillHeight / 2)
            }
        }
        .fixedSize()
    }

    private func thumb(start: Bool, selected: ClosedRange<Int>) -> some View {
        let index = start ? selected.lowerBound : selected.upperBound
        return Circle().fill(.tint)
            .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1))
            .shadow(color: .black.opacity(0.24), radius: 1, y: 1)
            .frame(width: 12, height: 12)
            .frame(width: 26, height: 26)
            .accessibilityLabel(start ? Text("Start") : Text("End"))
            .accessibilityValue(timeline.months[index].label)
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 1 : -1
                let next = min(timeline.months.count - 1, max(0, index + step))
                let range = start ? min(next, selected.upperBound)...selected.upperBound
                                  : selected.lowerBound...max(next, selected.lowerBound)
                commit(range)
            }
    }

    private func commit(_ range: ClosedRange<Int>) {
        apply(timeline.months[range.lowerBound].start, timeline.months[range.upperBound].lastDay)
    }
}
