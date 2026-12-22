import SwiftUI

struct PhotonSettingsView: View {
    @AppStorage(PhotonPlaceLookup.endpointKey) private var endpoint = ""
    @AppStorage(PhotonPlaceLookup.automaticKey) private var automatic = false
    @AppStorage(PhotonPlaceLookup.languageKey) private var language = ""
    @State private var draft = ""

    private var trimmedEndpoint: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        trimmedEndpoint.isEmpty || (try? PhotonPlaceLookup.url(latitude: 0, longitude: 0, endpoint: trimmedEndpoint, language: "")) != nil
    }

    var body: some View {
        Form {
            Section {
                TextField("Photon Server", text: $draft, prompt: Text("Public Photon for manual lookups"))
                    .mimmichRowHover()
                Button("Save Server") {
                    endpoint = trimmedEndpoint
                    if endpoint.isEmpty { automatic = false }
                }
                .mimmichLabelHover()
                .disabled(!valid || endpoint == trimmedEndpoint)
                if !valid { Text("Enter a Photon base URL.").foregroundStyle(.red) }
                TextField("Language Code", text: $language, prompt: Text("Default")).mimmichRowHover()
                Toggle("Look Up Visible Places Automatically", isOn: $automatic).mimmichRowHover()
                    .disabled(endpoint.isEmpty || URL(string: endpoint)?.host == "photon.komoot.io")
            } header: {
                Text("Place Names")
            } footer: {
                Text("Look Up Place Name on Map sends the selected coordinates to Photon. Automatic lookups use your configured server.")
            }
        }
        .formStyle(.grouped)
        .onAppear { draft = endpoint }
    }
}
