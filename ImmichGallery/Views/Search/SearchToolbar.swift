import AppKit
import SwiftUI

/// The window's search field and what it searches for. The window owns one and hands it to its pages.
@MainActor @Observable final class SearchFieldModel {
    var text = ""
    var query = SearchQuery()
    let filterPopover = SearchFilterPopoverState()
    private(set) var submissions = 0
    var hasResultsRequest: Bool { !query.text.isEmpty || !query.filterChips.isEmpty }
    /// In a narrow window the field is a button until it is clicked, and again once it is left empty.
    var expanded = false
    /// The field takes the keyboard when it next updates (⌘F, or the button in a narrow window).
    var pendingFocus = false

    /// Return or the clear button.
    func submit(_ text: String) {
        self.text = text
        query.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        submissions += 1
    }

    func dismissResults() {
        // A late popover dismissal must not reapply the filters we just cleared.
        filterPopover.category = nil
        var empty = SearchQuery()
        empty.mode = query.mode
        empty.sort = query.sort
        query = empty
        text = ""
        collapse()
    }

    func collapse() {
        expanded = false
        pendingFocus = false
    }

    func focus() {
        expanded = true
        pendingFocus = true
    }
}

/// A plain toolbar item rather than `.searchable`: in a customizable toolbar the system search item made AppKit throw
/// while laying out the toolbar. Each page ends its toolbar with it (see `pageToolbar`), so it stays at the trailing
/// edge, where every page puts it.
struct SearchToolbarItem: CustomizableToolbarContent {
    @Environment(\.showsToolbarSearch) private var showsSearch
    var body: some CustomizableToolbarContent {
        if showsSearch {
            if #available(macOS 26, *) { ToolbarSpacer(.fixed) }
            ToolbarItem(id: "search") { SearchToolbarField() }
        }
    }
}

private struct SearchToolbarField: View {
    @Environment(SearchFieldModel.self) private var model: SearchFieldModel?
    @Environment(LibrarySession.self) private var session
    @Environment(\.toolbarCompact) private var compact

    var body: some View {
        if let model, compact, !model.expanded, model.text.isEmpty {
            Button { model.focus() } label: { Label("Search", systemImage: "magnifyingglass") }
                .help("Search")
        } else if let model {
            NativeSearchField(model: model, prompt: session.features.smartSearch ? String(localized: "Search photos") : String(localized: "Search file names"))
                .frame(minWidth: 140, idealWidth: 200, maxWidth: 320)
                .help("Search")
        }
    }
}

struct NativeSearchField: NSViewRepresentable {
    let model: SearchFieldModel
    let prompt: String
    var embeddedInNavigation = false

    func makeNSView(context: Context) -> NSTextField {
        let field: NSTextField
        if embeddedInNavigation {
            let inlineField = InlineField()
            inlineField.searchCoordinator = context.coordinator
            inlineField.isBezeled = false
            inlineField.isBordered = false
            inlineField.drawsBackground = false
            inlineField.focusRingType = .none
            inlineField.cell?.usesSingleLineMode = true
            inlineField.cell?.isScrollable = true
            field = inlineField
        } else {
            let searchField = NSSearchField()
            searchField.sendsWholeSearchString = true
            field = searchField
        }
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit(_:))
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.model = model
        if field.stringValue != model.text { field.stringValue = model.text }
        if embeddedInNavigation, let editor = field.currentEditor(), editor.string != model.text {
            editor.string = model.text
        }
        if field.placeholderString != prompt { field.placeholderString = prompt }
        context.coordinator.focusIfRequested(field)
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class InlineField: NSTextField {
        weak var searchCoordinator: Coordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            searchCoordinator?.focusIfRequested(self)
        }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var model: SearchFieldModel

        init(model: SearchFieldModel) { self.model = model }

        func focusIfRequested(_ field: NSTextField) {
            let requestedModel = model
            guard requestedModel.pendingFocus else { return }
            DispatchQueue.main.async { [weak self, weak field] in
                guard self?.model === requestedModel, requestedModel.pendingFocus,
                      let field, let window = field.window else { return }
                if window.makeFirstResponder(field) { requestedModel.pendingFocus = false }
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            model.text = field.stringValue
            if model.text.isEmpty { model.query.text = "" }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            // Clearing the field ends the old edit before AppKit restores keyboard focus.
            guard !model.pendingFocus, let field = notification.object as? NSTextField, field.stringValue.isEmpty else { return }
            model.collapse()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard control is InlineField, commandSelector == #selector(NSResponder.cancelOperation(_:)),
                  !textView.hasMarkedText() else { return false }
            MimmichUITrace.action(.searchCollapse)
            model.collapse()
            return true
        }

        @objc func submit(_ field: NSTextField) {
            model.submit(field.stringValue)
        }
    }
}

extension View {
    /// A page's customizable toolbar, ending with the window's search field.
    func pageToolbar<Content: CustomizableToolbarContent>(_ id: String, @ToolbarContentBuilder content: () -> Content) -> some View {
        toolbar(id: id) {
            content()
            SearchToolbarItem()
        }
    }

    /// A page without toolbar items of its own still shows the search field.
    func pageToolbar(_ id: String) -> some View {
        toolbar(id: id) { SearchToolbarItem() }
    }
}

extension EnvironmentValues {
    @Entry var showsToolbarSearch = true
    /// The window is too narrow for the full toolbar: as Photos does, segmented controls become pop-up menus and the
    /// search field a button, before items move to the overflow menu.
    @Entry var toolbarCompact = false
}

/// What a page shows, in the middle of the toolbar where it stays put, as Photos' Years, Months and All Photos.
/// Segments, or a pop-up menu in a narrow window.
struct ToolbarModePicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> LocalizedStringResource
    @Environment(\.toolbarCompact) private var compact

    var body: some View {
        let picker = Picker("Show", selection: $selection) {
            ForEach(options, id: \.self) { Text(title($0)).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        if compact { picker.pickerStyle(.menu) } else { picker.pickerStyle(.segmented) }
    }
}
