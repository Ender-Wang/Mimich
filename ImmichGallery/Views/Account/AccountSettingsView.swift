import SwiftUI
import UniformTypeIdentifiers
import ImageIO

struct AccountSettingsView: View {
    let session: AccountServices
    var usageOnly = false
    @State private var operation = AccountOperation()
    @State private var name = ""
    @State private var importing = false

    var body: some View {
        Form {
            if !usageOnly {
                Section("Profile") {
                    HStack {
                        AccountAvatar(services: session, size: 64)
                        VStack(alignment: .leading) {
                            Text(session.user?.name ?? "").font(.headline)
                            Text(session.user?.email ?? "").textSelection(.enabled)
                        }
                    }
                    TextField("Name", text: $name).mimmichRowHover()
                    Button("Save Name") {
                        operation.run {
                            _ = try await session.client.updateAccountName(name.trimmingCharacters(in: .whitespacesAndNewlines))
                            try await session.refreshAccountUser()
                            operation.message = String(localized: "Name saved.")
                        }
                    }
                    .mimmichLabelHover()
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines) == session.user?.name)
                    HStack {
                        Button("Choose Profile Picture…") { importing = true }.mimmichLabelHover()
                        Button("Remove Picture", role: .destructive) {
                            operation.run {
                                try await session.client.removeAccountPicture()
                                try await session.refreshAccountUser()
                            }
                        }
                        .mimmichLabelHover(destructive: true)
                        .disabled(session.user?.profileImagePath?.isEmpty != false)
                    }
                }
            }
            if usageOnly {
                Section("Storage") {
                    if let used = session.user?.quotaUsageInBytes {
                        LabeledContent("Used", value: ImmichByteCount.format(used))
                        if let quota = session.user?.quotaSizeInBytes, quota > 0 {
                            ProgressView(value: Double(min(max(used, 0), quota)), total: Double(quota))
                            LabeledContent("Quota", value: ImmichByteCount.format(quota))
                        } else { LabeledContent("Quota", value: "Unlimited") }
                    } else { Text("Storage usage is unavailable.").foregroundStyle(.secondary) }
                }
                Section("Server") {
                    LabeledContent("Address") { Text(session.client.serverURL.absoluteString).textSelection(.enabled) }
                    LabeledContent("Version", value: session.version?.description ?? "—")
                    LabeledContent("Signed in with") {
                        switch session.client.credential {
                        case .apiKey: Text("API Key")
                        default: Text("Password")
                        }
                    }
                }
            }
            AccountOperationStatus(operation: operation)
        }
        .formStyle(.grouped)
        .disabled(operation.busy)
        .task { name = session.user?.name ?? "" }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            operation.run {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let jpeg = try await Task.detached(priority: .userInitiated) {
                    try accountProfileJPEG(url: url)
                }.value
                try await session.client.uploadAccountPicture(jpeg)
                try await session.refreshAccountUser()
            }
        }
    }
}

struct AccountOperationStatus: View {
    let operation: AccountOperation
    var body: some View {
        if operation.busy { ProgressView().controlSize(.small) }
        if let error = operation.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        if let message = operation.message { Text(message).foregroundStyle(.secondary) }
    }
}

private enum SettingsPane: String, CaseIterable, Identifiable {
    case general, account, library, connections, updates
    var id: Self { self }

    // Restoring a pane's last section should still push in the direction of the primary tabs.
    static let sectionOrder = allCases.flatMap(\.sections)

    var title: LocalizedStringResource {
        switch self {
        case .general: "General"
        case .account: "Account"
        case .library: "Library"
        case .connections: "Connections"
        case .updates: "Updates"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .account: "person.crop.circle"
        case .library: "books.vertical"
        case .connections: "network"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }

    var sections: [String] {
        switch self {
        case .general: ["general", "playback", "input", "storage"]
        case .account: ["account", "security", "usage", "notifications"]
        case .library: ["preferences", "downloads", "sharing"]
        case .connections: ["accounts", "maps", "finder", "crosslink"]
        case .updates: ["updates"]
        }
    }
}

struct AccountSettingsTabs: View {
    static let selectionKey = "settingsTab"
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(selectionKey) private var tab = "general"
    @AppStorage("mimmich.settings.sections") private var savedSections = Data()
    @AppStorage(MimmichAppearance.key) private var appearance = MimmichAppearance.system
    private var pane: SettingsPane { SettingsPane.allCases.first { $0.sections.contains(tab) } ?? .general }

    var body: some View {
        VStack(spacing: 0) {
            MimmichTabStrip(options: SettingsPane.allCases, selection: pane, spacing: 3) { destination in
                settingsButton(destination.title, symbol: destination.symbol, active: destination == pane) {
                    MimmichUITrace.action(.settingsPane, "select")
                    let saved = (try? JSONDecoder().decode([String: String].self, from: savedSections)) ?? [:]
                    tab = saved[destination.rawValue].flatMap { destination.sections.contains($0) ? $0 : nil }
                        ?? destination.sections[0]
                }.traceMimmichElement(.settingsPane)
            }
            .mimmichTabCapsule(height: MimmichChromeMetrics.primaryPillHeight)
            .padding(.horizontal, 80) // Reserve room for the window controls on either side.
            .frame(height: MimmichChromeMetrics.primaryRowHeight)
            if pane.sections.count > 1 {
                MimmichTabStrip(options: pane.sections, selection: tab) { section in
                    settingsButton(sectionTitle(section), symbol: nil, active: section == tab) {
                        MimmichUITrace.action(.settingsSection, "select")
                        tab = section
                    }.traceMimmichElement(.settingsSection)
                }
                .mimmichTabCapsule(height: MimmichChromeMetrics.compactPillHeight)
                .frame(height: MimmichChromeMetrics.secondaryRowHeight)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
            section
                .suppressHoverWhileScrolling()
                .mimmichSecondaryPage(index: SettingsPane.sectionOrder.firstIndex(of: tab) ?? 0)
                .clipped()
        }
        .animation(reduceMotion ? nil : MimmichChromeMetrics.pagePushAnimation, value: pane)
        .ignoresSafeArea(.container, edges: .top)
        .frame(width: 650, height: 610)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .traceMimmichElement(.settings)
        .preferredColorScheme(appearance.scheme)
        .onChange(of: tab, initial: true) {
            var saved = (try? JSONDecoder().decode([String: String].self, from: savedSections)) ?? [:]
            saved[pane.rawValue] = tab
            if let encoded = try? JSONEncoder().encode(saved) { savedSections = encoded }
        }
    }

    @ViewBuilder private var section: some View {
        switch tab {
        case "general", "playback", "input", "storage":
            SettingsView(section: tab)
        case "accounts": AccountSwitcherView()
        case "maps": PhotonSettingsView()
        case "finder": FinderAccessSettingsView()
        case "crosslink": CrosslinkSettingsView()
        case "updates": UpdateSettingsView()
        default:
            if let session = app.services {
                accountSection(session)
            } else {
                ContentUnavailableView("Sign In to View This Pane", systemImage: "person.crop.circle")
            }
        }
    }

    @ViewBuilder private func accountSection(_ session: AccountServices) -> some View {
        switch tab {
        case "account": AccountSettingsView(session: session)
        case "security": AccountSecurityView(session: session)
        case "usage": AccountSettingsView(session: session, usageOnly: true)
        case "notifications": AccountPreferencesView(session: session, category: .notifications)
        case "downloads": AccountPreferencesView(session: session, category: .downloads)
        case "sharing": AccountPreferencesView(session: session, category: .sharing)
        default: AccountPreferencesView(session: session, category: .features)
        }
    }

    private func settingsButton(_ title: LocalizedStringResource, symbol: String?, active: Bool,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).mimmichIcon(.compact) }
                Text(title)
            }
            .font(.callout)
            .padding(.horizontal, 9)
            .frame(height: symbol == nil ? MimmichChromeMetrics.compactControlHeight : MimmichChromeMetrics.primaryControlHeight)
            .contentShape(Capsule())
        }
        .buttonStyle(MimmichControlStyle(selected: active))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func sectionTitle(_ section: String) -> LocalizedStringResource {
        switch section {
        case "general": "Appearance"
        case "playback": "Photos and Video"
        case "input": "Input"
        case "storage": "Local Storage"
        case "account": "Profile"
        case "security": "Security"
        case "usage": "Usage"
        case "notifications": "Notifications"
        case "downloads": "Downloads"
        case "sharing": "Sharing"
        case "accounts": "Servers"
        case "maps": "Maps & Places"
        case "finder": "Finder"
        case "crosslink": "Other Apps"
        case "updates": "Updates"
        default: "Features"
        }
    }
}

struct AccountSwitcherView: View {
    @Environment(AppModel.self) private var app
    @State private var operation = AccountOperation()
    @State private var adding = false
    @State private var editingProxy: AccountVault.Entry?
    var body: some View {
        Form {
            Section("Saved Accounts") {
                ForEach(app.entries) { entry in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(entry.name + " · " + entry.email)
                            Text(entry.account.serverURL.absoluteString).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if app.currentAccountID == entry.id {
                            Image(systemName: "checkmark").accessibilityLabel("Current account")
                        } else {
                            Button("Switch") { operation.run { try await app.switchAccount(entry) } }
                                .mimmichLabelHover()
                        }
                        Button("Proxy") {
                            MimmichUITrace.action(.serverProxy, "open")
                            editingProxy = entry
                        }.traceMimmichElement(.serverProxy)
                        .mimmichLabelHover()
                        Button("Remove", role: .destructive) {
                            operation.run { try app.removeAccount(entry) }
                        }.help("Remove saved credentials from this Mac")
                        .mimmichLabelHover(destructive: true)
                    }
                }
                Button("Add Account…") { adding = true }.mimmichLabelHover()
            }
            AccountOperationStatus(operation: operation)
        }
        .formStyle(.grouped).disabled(operation.busy || app.switching)
        .sheet(item: $editingProxy) { entry in
            ServerProxySettings(entry: entry).environment(app)
        }
        .sheet(isPresented: $adding) {
            VStack {
                LoginView()
                Button("Cancel") { adding = false }.keyboardShortcut(.cancelAction).padding()
            }.frame(width: 500, height: 600).environment(app)
                .onChange(of: app.services.map(ObjectIdentifier.init)) { _, _ in adding = false }
        }
    }
}

nonisolated func accountProfileJPEG(url: URL) throws -> Data {
    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard size <= 50 * 1024 * 1024,
          let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512
          ] as CFDictionary) else {
        throw ImmichError.http(400, String(localized: "Choose a supported image up to 50 MiB."))
    }
    let side = min(image.width, image.height)
    guard let square = image.cropping(to: CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)) else {
        throw ImmichError.http(400, String(localized: "Could not crop the profile picture."))
    }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
        throw ImmichError.http(400, String(localized: "Could not encode the profile picture."))
    }
    CGImageDestinationAddImage(destination, square, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw ImmichError.http(400, String(localized: "Could not encode the profile picture.")) }
    return data as Data
}
