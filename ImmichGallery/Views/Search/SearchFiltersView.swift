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
        case .location: "mappin"
        case .dates: "calendar"
        case .media: "photo.on.rectangle"
        case .camera: "camera"
        case .display: "slider.horizontal.3"
        }
    }

    func isActive(_ query: SearchQuery) -> Bool {
        switch self {
        case .people: !query.personIDs.isEmpty
        case .location: !query.country.isEmpty || !query.state.isEmpty || !query.city.isEmpty
        case .dates: query.takenAfter != nil || query.takenBefore != nil
        case .media: !query.mediaType.isEmpty
        case .camera: !query.make.isEmpty || !query.model.isEmpty || !query.lensModel.isEmpty
        case .display: query.notInAlbum || query.archived || query.favorites || query.rating != nil
        }
    }

    func clear(_ query: inout SearchQuery) {
        switch self {
        case .people:
            query.personIDs = []
            query.personNames = [:]
        case .location:
            query.country = ""
            query.state = ""
            query.city = ""
        case .dates:
            query.takenAfter = nil
            query.takenBefore = nil
        case .media:
            query.mediaType = ""
        case .camera:
            query.make = ""
            query.model = ""
            query.lensModel = ""
        case .display:
            query.notInAlbum = false
            query.archived = false
            query.favorites = false
            query.rating = nil
        }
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

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack {
                    Button("Clear") {
                        if let category { category.clear(&query) }
                        else { for filter in SearchFilterCategory.allCases { filter.clear(&query) } }
                    }
                    Spacer()
                    Button("Done", action: apply).keyboardShortcut(.defaultAction).disabled(!query.validDates)
                }
                Text(category?.title ?? "Search Filters").font(.headline)
            }
            .padding()
            Form {
                if includes(.people), session.features.facialRecognition {
                    Section("People") {
                        TextField("Filter loaded people by name", text: $peopleName)
                        ScrollView(.horizontal) {
                            LazyHStack {
                                ForEach(people.filter { peopleName.isEmpty || $0.name.localizedCaseInsensitiveContains(peopleName) }) { person in
                                    SearchPersonButton(person: person, selected: query.personIDs.contains(person.id)) {
                                        query.personNames[person.id] = person.name.isEmpty ? "Unnamed Person" : person.name
                                        if !query.personIDs.insert(person.id).inserted { query.personIDs.remove(person.id) }
                                    }
                                }
                                if hasMorePeople {
                                    Button("Load More") { Task { await loadPeople() } }.disabled(loadingPeople)
                                }
                            }.padding(.vertical, 4)
                        }.frame(height: 90)
                        if let peopleError { Text(peopleError).foregroundStyle(.secondary) }
                    }
                }
                if includes(.location) {
                    Section("Location") {
                        SearchSuggestionField(title: "Country", type: "country", value: $query.country, filters: query)
                        SearchSuggestionField(title: "State or Province", type: "state", value: $query.state, filters: query)
                        SearchSuggestionField(title: "City", type: "city", value: $query.city, filters: query)
                    }
                }
                if includes(.camera) {
                    Section("Camera") {
                        SearchSuggestionField(title: "Make", type: "camera-make", value: $query.make, filters: query)
                        SearchSuggestionField(title: "Model", type: "camera-model", value: $query.model, filters: query)
                        SearchSuggestionField(title: "Lens Model", type: "camera-lens-model", value: $query.lensModel, filters: query)
                    }
                }
                if includes(.dates) {
                    Section("Date Taken") {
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
                        Label("All Media", systemImage: "rectangle.stack").tag("")
                        Label("Photos", systemImage: "photo").tag("IMAGE")
                        Label("Videos", systemImage: "play.rectangle").tag("VIDEO")
                    }
                }
                if includes(.display) {
                    Section("Display Options") {
                        Toggle("Not in Album", isOn: $query.notInAlbum)
                        Toggle("Favorites", isOn: $query.favorites)
                        Toggle("Archive", isOn: $query.archived)
                        if ratingsEnabled {
                            Picker("Rating", selection: $query.rating) {
                                Text("Any").tag(nil as Int?)
                                ForEach(1...5, id: \.self) { Text("\($0) stars").tag(Optional($0)) }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: category == nil ? 520 : 360, height: category == nil ? 600 : category == .media ? 128 : 244)
        .task { if includes(.people), session.features.facialRecognition { await loadPeople() } }
        .onChange(of: query.country) { query.state = ""; query.city = "" }
        .onChange(of: query.state) { query.city = "" }
        .onChange(of: query.make) { query.model = ""; query.lensModel = "" }
        .onChange(of: query.model) { query.lensModel = "" }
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
            let result = try await session.client.people(page: page)
            let known = Set(people.map(\.id))
            people += result.people.filter { !known.contains($0.id) }
            hasMorePeople = result.hasNextPage ?? (result.people.count == 500)
            page += 1; peopleError = nil
        } catch { session.handle(error); peopleError = error.localizedDescription }
    }
}

private struct SearchSuggestionField: View {
    @Environment(LibrarySession.self) private var session
    let title: String
    let type: String
    @Binding var value: String
    let filters: SearchQuery
    @State private var suggestions: [String] = []
    @State private var unavailable = false
    @State private var errorMessage: String?

    private var dependencies: [String] {
        [type, type == "state" || type == "city" ? filters.country : "", type == "city" ? filters.state : "",
         type == "camera-model" || type == "camera-lens-model" ? filters.make : "",
         type == "camera-lens-model" ? filters.model : ""]
    }

    var body: some View {
        HStack {
            TextField(title, text: $value)
            if !unavailable {
                Menu {
                    Button("Any") { value = "" }
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button(suggestion) { value = suggestion }
                    }
                    if let errorMessage { Text(errorMessage) }
                } label: { Image(systemName: "chevron.down") }
                .menuStyle(.borderlessButton).modifier(SuggestionMenuIndicator()).fixedSize().accessibilityLabel("\(title) suggestions")
            }
        }
        .task(id: dependencies) {
            suggestions = []
            do {
                try await Task.sleep(for: .milliseconds(250))
                let result = try await session.client.searchSuggestions(type, filters: filters)
                try Task.checkCancellation()
                suggestions = result; errorMessage = nil
            }
            catch ImmichError.http(404, _) { unavailable = true }
            catch { if !error.isCancellation { session.handle(error); errorMessage = error.localizedDescription } }
        }
    }
}

private struct SearchDateFilter: View {
    let title: String
    @Binding var date: Date?
    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { date != nil }, set: { date = $0 ? Date() : nil }))
            if date != nil {
                DatePicker(title, selection: Binding(get: { date ?? Date() }, set: { date = $0 }), displayedComponents: .date).labelsHidden()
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
            VStack {
                Circle().fill(.quaternary).overlay {
                    if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                }.clipShape(Circle()).frame(width: 48, height: 48)
                    .overlay { Circle().stroke(selected ? Color.accentColor : .clear, lineWidth: 3) }
                Text(person.name.isEmpty ? "Unnamed Person" : person.name).lineLimit(1).font(.caption)
            }.frame(width: 85)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: person.id) { image = await session.pipeline.personThumbnail(person.id) }
    }
}

/// macOS 15 adds its own indicator next to the chevron label, showing two chevrons.
private struct SuggestionMenuIndicator: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) { content } else { content.menuIndicator(.hidden) }
    }
}
