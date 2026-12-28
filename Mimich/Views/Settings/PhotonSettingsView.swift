import SwiftUI

struct PhotonSettingsView: View {
    let photon: PhotonPlaceLookup
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft: String
    @State private var testing = false
    @State private var message: LocalizedStringResource?
    @State private var chooser: PhotonChooser?

    init(photon: PhotonPlaceLookup) {
        self.photon = photon
        _draft = State(initialValue: photon.preferences.endpoint)
    }

    private var valid: Bool { (try? PhotonEndpoint(draft)) != nil }
    private var countries: [String] { photon.preferences.localCountries.sorted() }

    var body: some View {
        Group {
            serverSettings
            if photon.preferences.enabled {
                languageSettings.transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: photon.preferences.enabled)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: countries)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: valid)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: testing)
    }

    private var serverSettings: some View {
        Section {
            Toggle("Use Photon for Place Names", isOn: Binding(
                get: { photon.preferences.enabled },
                set: { enabled in
                    testing = false
                    message = nil
                    photon.update { $0.enabled = enabled }
                }
            ))
            .accessibilityIdentifier("photon-enabled")
            .mimichRowHover()
            if photon.preferences.enabled {
                serverEditor.transition(.opacity)
                Toggle("Look Up Visible Places Automatically", isOn: Binding(
                    get: { photon.preferences.automatic },
                    set: { enabled in photon.update { $0.automatic = enabled } }
                ))
                .accessibilityIdentifier("photon-automatic")
                .mimichRowHover()
                .disabled(testing || !photon.preferences.supportsAutomaticMap)
                .transition(.opacity)
            }
        } header: {
            SettingsHeading.maps
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if photon.preferences.enabled {
                    Text("Looking up a missing place name sends coordinates to Photon. Public lookups use four decimal places. Custom servers receive exact coordinates and support automatic map lookups and Place Cache sync in Storage.")
                    Text("Place names by [Photon](https://photon.komoot.io) · © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright)")
                } else {
                    Text("Place names come from Immich. Mimich sends no coordinates to Photon.")
                }
            }
        }
    }

    private var serverEditor: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextField("Photon Server", text: $draft, prompt: Text(verbatim: PhotonEndpoint.standard))
                .accessibilityIdentifier("photon-url")
                .mimichRowHover()
                .disabled(testing)
                .onChange(of: draft) { message = nil }
            if !valid {
                Text("Enter a Photon base URL.").font(.callout).foregroundStyle(.red)
            }
            HStack {
                if testing { ProgressView("Testing…").controlSize(.small) }
                Button("Reset to Default") {
                    draft = PhotonEndpoint.standard
                    photon.update {
                        $0.endpoint = PhotonEndpoint.standard
                        $0.automatic = false
                    }
                    message = nil
                }
                .accessibilityIdentifier("photon-reset")
                .mimichLabelHover()
                .disabled(testing)
                Button("Test & Save") { testing = true }
                    .accessibilityIdentifier("photon-save")
                    .mimichLabelHover()
                    .disabled(!valid || testing)
            }
            .task(id: testing) {
                guard testing else { return }
                do {
                    try await photon.testAndSave(endpoint: draft)
                    guard !Task.isCancelled else { return }
                    message = "Connected. Settings saved."
                } catch is PhotonProxyOriginError {
                    guard !Task.isCancelled else { return }
                    message = PhotonProxyOriginError.message
                } catch {
                    guard !Task.isCancelled else { return }
                    message = "Test failed. Saved settings are unchanged."
                }
                testing = false
            }
            if let message {
                Text(message).font(.callout).accessibilityIdentifier("photon-status")
            }
        }
    }

    private var languageSettings: some View {
        let language = PhotonChooser.language.name(photon.preferences.preferredLanguage)
        return Section {
            LabeledContent("Place-name Language") {
                Button(language) { chooser = .language }
                    .accessibilityIdentifier("photon-language")
                    .mimichLabelHover()
            }
            ForEach(countries, id: \.self) { code in
                Picker(PhotonChooser.country.name(code), selection: Binding(
                    get: { photon.preferences.localCountries.contains(code) },
                    set: { local in
                        if !local { photon.update { $0.localCountries.remove(code) } }
                    }
                )) {
                    Text("Local").tag(true)
                    Text("Default (\(language))").tag(false)
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("photon-override-" + code)
                .mimichRowHover()
            }
            Button("Add Country", systemImage: "plus") { chooser = .country }
                .accessibilityIdentifier("photon-add-country")
                .mimichLabelHover()
                .sheet(item: $chooser) { PhotonChoices(kind: $0, photon: photon) }
        } footer: {
            Text("Add a country to use local names. Choose Default to use your preferred language again.")
        }
        .disabled(testing)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: language)
    }
}

private enum PhotonChooser: String, Identifiable {
    case language, country

    var id: Self { self }
    var title: LocalizedStringKey { self == .language ? "Place-name Language" : "Use Local Names" }
    var prompt: LocalizedStringKey { self == .language ? "Search languages" : "Country or region" }

    func name(_ code: String) -> String {
        switch self {
        case .language:
            if code == "default" { return String(localized: "Local") }
            return Locale.current.localizedString(forIdentifier: code) ?? String(localized: "Custom")
        case .country:
            return Locale.current.localizedString(forRegionCode: code) ?? code
        }
    }
}

private struct PhotonChoices: View {
    let kind: PhotonChooser
    let photon: PhotonPlaceLookup
    private let options: [(code: String, name: String)]
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    init(kind: PhotonChooser, photon: PhotonPlaceLookup) {
        self.kind = kind
        self.photon = photon
        let codes: [String]
        switch kind {
        case .language:
            codes = Locale.LanguageCode.isoLanguageCodes.map(\.identifier).filter { $0.count == 2 }
        case .country:
            codes = PhotonPreferences.countries.filter { !photon.preferences.localCountries.contains($0) }
        }
        options = codes.map { (code: $0, name: kind.name($0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var choices: [(code: String, name: String)] {
        options.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.code.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text(kind.title).font(.headline)
            TextField(kind.prompt, text: $search)
                .accessibilityIdentifier("photon-search")
            List(choices, id: \.code) { option in
                Button {
                    photon.update {
                        switch kind {
                        case .language: $0.language = option.code
                        case .country: $0.localCountries.insert(option.code)
                        }
                    }
                    dismiss()
                } label: {
                    HStack {
                        Text(option.name)
                        if kind == .language && photon.preferences.preferredLanguage == option.code {
                            Image(systemName: "checkmark")
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(.link)
                .accessibilityAddTraits(kind == .language && photon.preferences.preferredLanguage == option.code ? .isSelected : [])
                .accessibilityIdentifier("photon-" + kind.rawValue + "-" + option.code)
            }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding()
        .frame(width: 340, height: 400)
    }
}
