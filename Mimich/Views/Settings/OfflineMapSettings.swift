import SwiftUI

struct OfflineMapSettings: View {
    let maps: OfflineMaps
    let index: LibraryIndex?
    @State private var showingMaps = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Maps", systemImage: "map")
                    Spacer()
                    Button("Manage…") { showingMaps = true }.mimichLabelHover()
                }
                if let progress = maps.progress {
                    ProgressView(value: progress)
                        .accessibilityLabel("Download Map")
                }
                SavedMapSize(maps: maps)
            }
        } header: {
            SettingsHeading.offlineAccess
        } footer: {
            Text("A basic world map is included. Download detailed areas before going offline.")
        }
        .task { await maps.reload() }
        .sheet(isPresented: $showingMaps) { MapManager(maps: maps, index: index) }
    }
}

private struct SavedMapSize: View {
    let maps: OfflineMaps

    var body: some View {
        let bytes = Int64(maps.saved.reduce(0) { $0 + $1.bytes })
        StorageBarCaption(size: Text(bytes, format: .byteCount(style: .decimal))) {
            Text("Saved Maps · \(maps.saved.count)")
        }
    }
}

private struct MapManager: View {
    let maps: OfflineMaps
    let index: LibraryIndex?
    @Environment(\.dismiss) private var dismiss
    @State private var suggestions: [MapArea.Suggestion] = []
    @State private var loading = true
    @State private var selected = Set<MapArea>()
    @State private var custom = false
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var search = ""
    @State private var name = ""
    @State private var streets = true
    @State private var removing: SavedMap?

    private var areas: Set<MapArea> {
        guard custom else { return selected }
        guard let lat = Double(latitude), let lon = Double(longitude),
              let area = MapArea(latitude: lat, longitude: lon) else { return [] }
        return [area]
    }

    private var suggestedName: String {
        if areas.count == 1, let first = areas.first {
            return suggestions.first { $0.area == first }?.name ?? first.center
        }
        return String(localized: "Photo Locations")
    }

    var body: some View {
        let plan = MapDownload(areas: areas, streets: streets)
        let covered = !plan.areas.isEmpty && plan.areas.allSatisfy { area in
            maps.saved.contains { $0.zoom >= plan.zoom && $0.areas.contains(area) }
        }
        VStack(spacing: 0) {
            HStack {
                Text("Offline Maps").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            Form {
                if !maps.saved.isEmpty {
                    Section("Downloaded Maps") {
                        ForEach(maps.saved) { map in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(map.name).lineLimit(2)
                                    Group {
                                        if map.zoom == 14 { Text("Streets") } else { Text("Districts") }
                                    }.font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(Int64(map.bytes), format: .byteCount(style: .decimal)).foregroundStyle(.secondary)
                                Button("Remove", role: .destructive) { removing = map }
                                    .disabled(maps.busy)
                            }
                        }
                    }
                }
                if index != nil {
                    Section {
                        Picker("Area", selection: $custom) {
                            Text("Photo Locations").tag(false)
                            Text("Coordinates").tag(true)
                        }.pickerStyle(.segmented)
                        if custom {
                            TextField("Latitude", text: $latitude)
                            TextField("Longitude", text: $longitude)
                            if let area = areas.first {
                                LabeledContent("Area Center", value: area.center)
                            } else {
                                Text("Enter latitude between −85 and 85 and longitude between −180 and 180.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            photoAreas
                        }
                        Picker("Detail", selection: $streets) {
                            Text("Districts").tag(false)
                            Text("Streets").tag(true)
                        }
                        TextField("Name", text: $name, prompt: Text(suggestedName))
                    } header: {
                        Text("Download Map")
                    }
                    .disabled(maps.busy)
                } else if maps.saved.isEmpty {
                    Text("Connect to download detailed maps. The basic world map is available offline.")
                }
            }.formStyle(.grouped)
            if let error = maps.error {
                Text(error).foregroundStyle(.red).font(.callout).padding(.horizontal).textSelection(.enabled)
            }
            if index != nil {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Each area covers up to 10 km per side. Downloads send tile coordinates to OpenFreeMap. Photos and account details stay on this Mac.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    MapAttribution()
                }.frame(maxWidth: .infinity, alignment: .leading).padding([.top, .horizontal])
                HStack {
                    if let progress = maps.progress {
                        VStack(alignment: .leading, spacing: 8) {
                            StorageProgressHeader(title: Text("Downloading Map…"), fraction: progress)
                            SavedMapSize(maps: maps)
                        }
                        Button("Cancel") { maps.cancel() }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            if !plan.areas.isEmpty {
                                LabeledContent("Selected Areas", value: plan.areas.count.formatted())
                            }
                            if covered {
                                Text("Already downloaded").foregroundStyle(.secondary)
                            } else if plan.allowed {
                                LabeledContent("Estimated Size", value: Int64(plan.estimate), format: .byteCount(style: .decimal))
                            } else if !plan.areas.isEmpty {
                                Text("Select fewer areas or lower the detail level to stay within 50 MB.")
                            } else {
                                Text("Select an area to see its estimated size.").foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Download") {
                            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            maps.download(plan, name: title.isEmpty ? suggestedName : title)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!plan.allowed || maps.busy || covered)
                    }
                }.padding()
            }
        }
        .frame(width: 560, height: 580)
        .task {
            if let center = maps.center {
                latitude = String(center.latitude)
                longitude = String(center.longitude)
            }
            if let index {
                let points = await index.localLocations()
                let values = await MapArea.suggestions(points)
                guard !Task.isCancelled, index.lease.valid else { return }
                suggestions = values
                custom = values.isEmpty
            }
            loading = false
        }
        .confirmationDialog("Remove downloaded map?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { map in
            Button("Remove", role: .destructive) { maps.remove(map) }
        } message: { map in Text(map.name) }
    }

    @ViewBuilder private var photoAreas: some View {
        if loading {
            ProgressView().controlSize(.small)
        } else if suggestions.isEmpty {
            Text("No Items with a Location").foregroundStyle(.secondary)
        } else {
            let matches = search.isEmpty ? suggestions : suggestions.filter { $0.name.localizedCaseInsensitiveContains(search) }
            HStack {
                TextField("Search Places", text: $search)
                Button("Select All") { selected.formUnion(matches.map(\.area)) }
                Button("Deselect All") { selected.removeAll() }.disabled(selected.isEmpty)
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(matches) { entry in
                        HStack {
                            Toggle(isOn: Binding(
                                get: { selected.contains(entry.area) },
                                set: { if $0 { selected.insert(entry.area) } else { selected.remove(entry.area) } }
                            )) { Text(entry.name).lineLimit(1).truncationMode(.middle) }
                            .toggleStyle(.checkbox)
                            Spacer()
                            Text("\(entry.count) assets").foregroundStyle(.secondary)
                        }
                    }
                }
            }.frame(height: 130)
        }
    }
}

struct MapAttribution: View {
    var body: some View {
        Text("[OpenFreeMap](https://openfreemap.org) · © [OpenMapTiles](https://openmaptiles.org) · © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright)")
            .font(.caption2)
    }
}
