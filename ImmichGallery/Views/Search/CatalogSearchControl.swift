import SwiftUI

/// Page-local search stays with its catalog while a card is open.
struct CatalogSearch {
    var expanded = false
    var text = ""
    var term: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct CatalogSearchControl: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var search: CatalogSearch
    let title: LocalizedStringResource
    let compactTitle: LocalizedStringResource
    let closeTitle: LocalizedStringResource
    let element: MimmichUIElement
    let windowWidth: CGFloat?
    @FocusState private var focused: Bool

    private var field: (prompt: LocalizedStringResource, width: CGFloat) {
        let available = windowWidth.map {
            MimmichChromeMetrics.pageLeadingWidth(windowWidth: $0) - MimmichChromeMetrics.primaryPillHeight - MimmichChromeMetrics.catalogSearchInsets
        } ?? .infinity
        let fullWidth = MimmichChromeMetrics.searchTextWidth(title)
        if fullWidth <= available { return (title, fullWidth) }
        return (compactTitle, min(available, MimmichChromeMetrics.searchTextWidth(compactTitle)))
    }

    var expandedWidth: CGFloat {
        MimmichChromeMetrics.primaryPillHeight + MimmichChromeMetrics.catalogSearchInsets + field.width
    }

    var body: some View {
        let buttonWidth = MimmichChromeMetrics.primaryPillHeight
        let (prompt, fieldWidth) = field
        HStack(spacing: MimmichChromeMetrics.catalogSearchSpacing) {
            Button {
                if search.expanded { close() }
                else { search.expanded = true }
            } label: {
                Image(systemName: search.expanded ? "xmark" : "magnifyingglass").mimmichIcon(.toolbar)
                    .frame(width: buttonWidth, height: buttonWidth)
                    .contentTransition(.opacity)
                    .contentShape(Circle())
            }
            .buttonStyle(MimmichControlStyle())
            .accessibilityLabel(Text(search.expanded ? closeTitle : title))
            .help(Text(search.expanded ? closeTitle : title))
            .traceMimmichElement(element)
            if search.expanded {
                TextField(text: fieldText) { Text(prompt) }
                    .textFieldStyle(.plain)
                    .font(.body)
                    .frame(width: fieldWidth)
                    .accessibilityLabel(Text(title))
                    .focused($focused)
                    .onExitCommand(perform: close)
                    .traceMimmichFrame("\(element.rawValue).field", duringPush: true)
                    .transition(.opacity)
            }
        }
        .fixedSize()
        .modifier(CatalogSearchReveal(fieldWidth: fieldWidth, animatableData: search.expanded ? 1 : 0))
        .mimmichPageToolGlass(interactive: true)
        .traceMimmichFrame(element.rawValue, duringPush: true)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: search.expanded)
        // A reversed close reuses the editor without another onAppear.
        .onChange(of: search.expanded, initial: true) { old, expanded in
            focused = expanded && (!old || search.term.isEmpty)
        }
        .onChange(of: search.expanded) { _, expanded in MimmichUITrace.state(element, "expanded", expanded) }
    }

    // Clearing the filter is immediate. Keep the outgoing editor's text until it fades out.
    private var fieldText: Binding<String> {
        let displayed = search.text
        return Binding(get: { search.expanded ? search.text : displayed }, set: { if search.expanded { search.text = $0 } })
    }

    private func close() {
        search = CatalogSearch()
    }
}

/// The toolbar draws its glass separately, using the control's measured width each frame.
private struct CatalogSearchReveal: ViewModifier, Animatable {
    let fieldWidth: CGFloat
    nonisolated var animatableData: CGFloat

    func body(content: Content) -> some View {
        let progress = min(1, max(0, animatableData))
        let extra = (MimmichChromeMetrics.catalogSearchSpacing + fieldWidth) * progress
        content
            .frame(width: MimmichChromeMetrics.primaryPillHeight + extra, alignment: .leading)
            .clipped()
            .padding(.trailing, MimmichChromeMetrics.pillLabelInset * progress)
    }
}
