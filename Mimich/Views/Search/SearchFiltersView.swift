import SwiftUI

enum SearchFilterCategory: String, CaseIterable, Identifiable {
    case people, location, dates, media, camera, display

    var id: Self { self }
    var title: LocalizedStringResource {
        switch self {
        case .people: "People"
        case .location: "Location"
        case .dates: "Date Range"
        case .media: "Media Type"
        case .camera: "Camera"
        case .display: "Display Options"
        }
    }

    var symbol: String {
        switch self {
        case .people: "person.2"
        case .location: MimichSymbol.location
        case .dates: "calendar"
        case .media: MimichSymbol.mediaType
        case .camera: "camera"
        case .display: "slider.horizontal.3"
        }
    }

    var fields: [SearchQuery.Filter] {
        switch self {
        case .people: [.people]
        case .location: [.country, .state, .city]
        case .dates: [.takenAfter, .takenBefore]
        case .media: [.mediaType]
        case .camera: [.make, .model, .lensModel]
        case .display: [.notInAlbum, .archived, .favorites, .rating]
        }
    }

    func clear(_ query: inout SearchQuery) {
        for field in fields { query.remove(field) }
    }
}

struct SearchFiltersView: View {
    @Environment(LibrarySession.self) private var session
    @Binding var query: SearchQuery
    let ratingsEnabled: Bool
    var category: SearchFilterCategory?
    let apply: () -> Void
    @State private var peopleName = ""
    @State private var people: [Person] = []
    @State private var page = 1
    @State private var hasMorePeople = true
    @State private var loadingPeople = false
    @State private var peopleError: String?
    @State private var namedPeople: [Person] = []
    @State private var peopleSearching = false
    @State private var suggestion: SearchSuggestion?

    private var personQuery: String { peopleName.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            if let category {
                VStack(alignment: .leading, spacing: PopoverMetrics.spacing) {
                    Text(suggestion?.title ?? category.title).font(.headline)
                    if let suggestion {
                        suggestionPicker(suggestion)
                    } else if category == .people {
                        ScrollView { fields }.textFieldStyle(.roundedBorder)
                            .suppressHoverWhileScrolling()
                    } else {
                        fields
                    }
                    Divider()
                    actions
                }
                .padding(PopoverMetrics.inset)
                .frame(width: 342, height: suggestion != nil || category == .people ? 332 : nil)
            } else {
                VStack(spacing: 0) {
                    ZStack {
                        actions
                        Text(suggestion?.title ?? "Search Filters").font(.headline)
                    }
                    .padding()
                    if let suggestion {
                        suggestionPicker(suggestion).padding(.horizontal, 16).padding(.bottom, 12)
                    } else {
                        Form { fields }.formStyle(.grouped)
                            .suppressHoverWhileScrolling()
                    }
                }
                .frame(width: 520, height: 600)
            }
        }
        .task { if includes(.people), session.features.facialRecognition { await loadPeople() } }
        .task(id: personQuery) { await searchNamedPeople(personQuery) }
        .onChange(of: query.country) { query.state = ""; query.city = "" }
        .onChange(of: query.state) { query.city = "" }
        .onChange(of: query.make) { query.model = ""; query.lensModel = "" }
        .onChange(of: query.model) { query.lensModel = "" }
    }

    private var actions: some View {
        HStack {
            if suggestion != nil {
                Button { suggestion = nil } label: { Label("Back", systemImage: "chevron.left") }
            } else {
                Button("Clear") {
                    if let category { category.clear(&query) }
                    else { for filter in SearchFilterCategory.allCases { filter.clear(&query) } }
                }
            }
            Spacer()
            Button("Done", action: apply).keyboardShortcut(.defaultAction).disabled(!query.validDates)
        }
    }

    private func suggestionPicker(_ option: SearchSuggestion) -> some View {
        SearchSuggestionPicker(option: option, value: Binding(get: { query[keyPath: option.keyPath] }, set: {
            query[keyPath: option.keyPath] = $0
        }), filters: query) { suggestion = nil }
            .id(option)
    }

    @ViewBuilder private func filterSection<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        if category == nil { Section(title, content: content) }
        else { VStack(alignment: .leading, spacing: 10, content: content) }
    }

    @ViewBuilder private var fields: some View {
        if includes(.people), session.features.facialRecognition {
            filterSection("People") {
                TextField("Find People", text: $peopleName).mimichRowHover()
                LazyVStack(spacing: 3) {
                    ForEach(personQuery.isEmpty ? people : namedPeople) { person in
                        SearchPersonButton(person: person, selected: query.personIDs.contains(person.id)) {
                            if query.personIDs.insert(person.id).inserted {
                                query.personNames[person.id] = person.name.isEmpty ? "Unnamed Person" : person.name
                            } else {
                                query.personIDs.remove(person.id)
                                query.personNames.removeValue(forKey: person.id)
                            }
                        }
                    }
                    if personQuery.isEmpty, hasMorePeople {
                        Button("Load More") { Task { await loadPeople() } }.disabled(loadingPeople)
                    } else if !personQuery.isEmpty, namedPeople.isEmpty, !peopleSearching {
                        Text("No Matching People").foregroundStyle(.secondary).padding(6)
                    }
                }
                if peopleSearching { ProgressView().controlSize(.small) }
                if let peopleError { Text(peopleError).foregroundStyle(.secondary) }
            }
        }
        if includes(.location) {
            filterSection("Location") {
                choices([.country, .province, .city])
            }
        }
        if includes(.camera) {
            filterSection("Camera") {
                choices([.make, .model, .lens])
            }
        }
        if includes(.dates) {
            filterSection("Date Taken") {
                Menu("Date Range") {
                    datePreset("Last Week", component: .day, value: -7)
                    datePreset("Last Month", component: .month, value: -1)
                    datePreset("Last 3 Months", component: .month, value: -3)
                    datePreset("Last 6 Months", component: .month, value: -6)
                    datePreset("Last Year", component: .year, value: -1)
                    Button("Custom Range") {
                        if query.takenAfter == nil { query.takenAfter = Date() }
                        if query.takenBefore == nil { query.takenBefore = Date() }
                    }
                }
                SearchDateFilter(title: "After", date: $query.takenAfter)
                SearchDateFilter(title: "Before", date: $query.takenBefore)
                if !query.validDates { Text("The start date must precede the end date.").foregroundStyle(.red) }
            }
        }
        if includes(.media) {
            Picker("Media Type", selection: $query.mediaType) {
                Label("All Media", systemImage: MimichSymbol.mediaType).tag("")
                Label("Photos", systemImage: "photo").tag("IMAGE")
                Label("Videos", systemImage: "play.rectangle").tag("VIDEO")
            }
            .pickerStyle(.radioGroup).labelsHidden()
            .mimichPickerHover()
        }
        if includes(.display) {
            filterSection("Display Options") {
                Toggle("Not in Album", isOn: $query.notInAlbum).mimichRowHover()
                Toggle("Favorites", isOn: $query.favorites).mimichRowHover()
                Toggle("Archive", isOn: $query.archived).mimichRowHover()
                if ratingsEnabled {
                    Picker("Rating", selection: $query.rating) {
                        Text("Any").tag(nil as Int?)
                        ForEach(1...5, id: \.self) { Text("\($0) stars").tag(Optional($0)) }
                    }
                    .mimichPickerHover()
                }
            }
        }
    }

    private func choices(_ options: [SearchSuggestion]) -> some View {
        ForEach(options) { option in
            Button { suggestion = option } label: {
                HStack {
                    Label { Text(option.title) } icon: { Image(systemName: option.symbol).mimichIcon(.inline) }
                    Spacer()
                    let value = query[keyPath: option.keyPath]
                    if !value.isEmpty { Text(value).lineLimit(1).foregroundStyle(.secondary) }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .frame(minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(MimichControlStyle(row: true, padding: .sides))
        }
    }

    private func includes(_ value: SearchFilterCategory) -> Bool { category == nil || category == value }

    private func datePreset(_ title: LocalizedStringKey, component: Calendar.Component, value: Int) -> some View {
        Button(title) {
            let now = Date()
            query.takenAfter = Calendar.current.date(byAdding: component, value: value, to: now)
            query.takenBefore = now
        }
    }

    private func loadPeople() async {
        guard !loadingPeople, hasMorePeople else { return }
        loadingPeople = true
        defer { loadingPeople = false }
        do {
            if let browser = session.services.catalog?.launch.browser {
                people = await browser.people()
                hasMorePeople = false
                return
            }
            let result = try await session.client.people(page: page, size: 100)
            let known = Set(people.map(\.id))
            people += result.people.filter { !known.contains($0.id) && !$0.isHidden }
            hasMorePeople = result.hasNextPage ?? (result.people.count == 100)
            page += 1; peopleError = nil
        } catch { session.handle(error); peopleError = error.localizedDescription }
    }

    private func searchNamedPeople(_ name: String) async {
        guard includes(.people), session.features.facialRecognition else { return }
        namedPeople = []
        peopleError = nil
        peopleSearching = !name.isEmpty
        guard !name.isEmpty else { return }
        do {
            try await Task.sleep(for: .milliseconds(250))
            if let browser = session.services.catalog?.launch.browser {
                namedPeople = (await browser.people()).filter { $0.name.localizedStandardContains(name) }
                peopleSearching = false
                return
            }
            let response = try await session.client.searchPeople(named: name)
            try Task.checkCancellation()
            namedPeople = Array(response.filter { !$0.isHidden }.prefix(250))
        } catch ImmichError.http(404, _) {
            guard !Task.isCancelled else { return }
            namedPeople = people.filter { $0.name.localizedCaseInsensitiveContains(name) }
        } catch {
            guard !Task.isCancelled else { return }
            session.handle(error)
            peopleError = error.localizedDescription
        }
        peopleSearching = false
    }
}

private enum SearchSuggestion: String, Identifiable {
    case country, province = "state", city, make = "camera-make", model = "camera-model", lens = "camera-lens-model"

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .country: "Country"
        case .province: "State or Province"
        case .city: "City"
        case .make: "Make"
        case .model: "Model"
        case .lens: "Lens Model"
        }
    }

    var symbol: String {
        switch self {
        case .country: "globe.europe.africa"
        case .province: "map"
        case .city: "building.2"
        case .make: "camera"
        case .model: "camera.aperture"
        case .lens: "camera.macro"
        }
    }

    var keyPath: WritableKeyPath<SearchQuery, String> {
        switch self {
        case .country: \.country
        case .province: \.state
        case .city: \.city
        case .make: \.make
        case .model: \.model
        case .lens: \.lensModel
        }
    }
}

private struct SearchSuggestionPicker: View {
    @Environment(LibrarySession.self) private var session
    let option: SearchSuggestion
    @Binding var value: String
    let filters: SearchQuery
    let close: () -> Void
    @State private var text = ""
    @State private var suggestions: [String] = []
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    private var term: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 8) {
            TextField("Find or enter a value", text: $text).textFieldStyle(.roundedBorder).focused($focused)
                .mimichRowHover()
                .onSubmit { if !term.isEmpty { select(term) } }
            ScrollView {
                LazyVStack(spacing: 2) {
                    choice("Any", value: "")
                    if !term.isEmpty, !suggestions.contains(where: { $0.localizedCaseInsensitiveCompare(term) == .orderedSame }) {
                        choice(String(localized: "Use \(term)"), value: term)
                    }
                    ForEach(suggestions.filter { term.isEmpty || $0.localizedCaseInsensitiveContains(term) }, id: \.self) { result in
                        choice(result, value: result)
                    }
                    if let errorMessage { Text(errorMessage) }
                }
            }
            .suppressHoverWhileScrolling()
        }
        .task {
            focused = true
            do {
                if let browser = session.services.catalog?.launch.browser {
                    let cities = await browser.cities()
                    let names = cities.compactMap { city -> String? in
                        switch option.rawValue {
                        case "country": return city.exifInfo?.country
                        case "city": return filters.country.isEmpty || filters.country == city.exifInfo?.country ? city.exifInfo?.city : nil
                        default: return nil
                        }
                    }
                    suggestions = Set(names).sorted()
                    return
                }
                let result = try await session.client.searchSuggestions(option.rawValue, filters: filters)
                try Task.checkCancellation()
                suggestions = result
            }
            catch ImmichError.http(404, _) {}
            catch { if !error.isCancellation { session.handle(error); errorMessage = error.localizedDescription } }
        }
    }

    private func choice(_ name: String, value: String) -> some View {
        Button { select(value) } label: {
            HStack {
                Text(name)
                Spacer()
                if self.value == value { Image(systemName: "checkmark") }
            }
            .padding(.horizontal, 7).frame(minHeight: 28).contentShape(Rectangle())
        }
        .buttonStyle(MimichControlStyle(selected: self.value == value, row: true, padding: .fitted))
        .accessibilityAddTraits(self.value == value ? .isSelected : [])
    }

    private func select(_ next: String) { value = next; close() }
}

private struct SearchDateFilter: View {
    let title: String
    @Binding var date: Date?
    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { date != nil }, set: { date = $0 ? Date() : nil }))
                .mimichRowHover()
            if date != nil {
                DatePicker(title, selection: Binding(get: { date ?? Date() }, set: { date = $0 }), displayedComponents: .date).labelsHidden()
                    .mimichPickerHover()
            }
        }
    }
}

private struct SearchPersonButton: View {
    @Environment(LibrarySession.self) private var session
    let person: Person
    let selected: Bool
    let action: () -> Void
    @State private var image: CGImage?
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Circle().fill(.quaternary).overlay {
                    if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                    else { Image(systemName: "person.fill").foregroundStyle(.secondary) }
                }.clipShape(Circle()).frame(width: 34, height: 34)
                Text(person.name.isEmpty ? "Unnamed Person" : person.name).lineLimit(1)
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
            .padding(4).contentShape(Rectangle())
        }
        .buttonStyle(MimichControlStyle(selected: selected, row: true, padding: .fitted))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: person.id) { image = await session.pipeline.personThumbnail(person.id) }
    }
}
