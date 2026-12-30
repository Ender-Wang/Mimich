import SwiftUI
import UniformTypeIdentifiers
import ImageIO

struct AccountSettingsView: View {
    let session: AccountServices
    @State private var operation = AccountOperation()
    @State private var name = ""
    @State private var importing = false

    var body: some View {
        Section {
            HStack {
                AccountAvatar(services: session, size: 64)
                VStack(alignment: .leading) {
                    Text(session.user?.name ?? "").font(.headline)
                    Text(session.user?.email ?? "").textSelection(.enabled)
                }
            }
            TextField("Name", text: $name).mimichRowHover()
            Button("Save Name") {
                operation.run {
                    _ = try await session.client.updateAccountName(name.trimmingCharacters(in: .whitespacesAndNewlines))
                    try await session.refreshAccountUser()
                    operation.message = String(localized: "Name saved.")
                }
            }
            .mimichLabelHover()
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines) == session.user?.name)
            HStack {
                Button("Choose Profile Picture…") { importing = true }.mimichLabelHover()
                Button("Remove Picture", role: .destructive) {
                    operation.run {
                        try await session.client.removeAccountPicture()
                        try await session.refreshAccountUser()
                    }
                }
                .mimichLabelHover(destructive: true)
                .disabled(session.user?.profileImagePath?.isEmpty != false)
            }
            AccountOperationStatus(operation: operation)
        } header: {
            SettingsHeading.profile
        }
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

private struct AccountUsageView: View {
    let session: AccountServices

    var body: some View {
        Section {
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
        } header: {
            SettingsHeading.usage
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
    case general, account, library, storage, connections
    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .general: "General"
        case .account: "Account"
        case .library: "Library"
        case .storage: "Storage"
        case .connections: "Connections"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .account: "person.crop.circle"
        case .library: "books.vertical"
        case .storage: "internaldrive"
        case .connections: "network"
        }
    }
}

struct AccountSettingsTabs: View {
    static let selectionKey = "settingsTab"
    @Environment(AppModel.self) private var app
    @State private var storageTargets = StorageScrollTargets()
    @AppStorage(selectionKey) private var tab = SettingsPane.general.rawValue
    @AppStorage(MimichAppearance.key) private var appearance = MimichAppearance.system

    // Section links and the former Updates tab open their containing pane.
    private var pane: SettingsPane {
        SettingsPane(rawValue: tab) ?? SettingsHeading(rawValue: tab)?.pane ?? .general
    }

    var body: some View {
        VStack(spacing: 0) {
            MimichTabStrip(options: SettingsPane.allCases, selection: pane, spacing: 3) { destination in
                Button {
                    MimichUITrace.action(.settingsPane, "select")
                    tab = destination.rawValue
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: destination.symbol).mimichIcon(.compact)
                        Text(destination.title)
                    }
                    .font(.callout)
                    .padding(.horizontal, 9)
                    .frame(height: MimichChromeMetrics.primaryControlHeight)
                    .contentShape(Capsule())
                }
                .buttonStyle(MimichControlStyle(selected: destination == pane))
                .accessibilityAddTraits(destination == pane ? .isSelected : [])
                .traceMimichElement(.settingsPane)
            }
            .mimichTabCapsule(height: MimichChromeMetrics.primaryPillHeight)
            .padding(.horizontal, 80) // Reserve room for the window controls on either side.
            .frame(height: MimichChromeMetrics.primaryRowHeight)

            page(for: pane)
                .mimichSecondaryPage(index: SettingsPane.allCases.firstIndex(of: pane) ?? 0)
                .clipped()
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(width: 650, height: 610)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .traceMimichElement(.settings)
        .preferredColorScheme(appearance.scheme)
    }

    @ViewBuilder private func page(for pane: SettingsPane) -> some View {
        if (pane == .account || pane == .library), app.services == nil {
            ContentUnavailableView("Sign In to View This Pane", systemImage: "person.crop.circle")
        } else {
            ScrollViewReader { proxy in
                Form {
                    switch pane {
                    case .general:
                        SettingsView()
                        UpdateSettingsView()
                    case .account, .library:
                        if let session = app.services {
                            Group {
                                if pane == .account {
                                    AccountSettingsView(session: session)
                                    AccountSecurityView(session: session)
                                    AccountUsageView(session: session)
                                }
                                AccountPreferencesView(session: session, section: pane == .account ? .notifications : .features)
                            }
                            .id(ObjectIdentifier(session))
                        }
                    case .storage:
                        StorageSettingsView()
                    case .connections:
                        AccountSwitcherView()
                        if let session = app.services {
                            PhotonSettingsView(photon: session.photon)
                                .id(ObjectIdentifier(session.photon))
                        }
                        FinderAccessSettingsView()
                        CrosslinkSettingsView()
                    }
                }
                .formStyle(.grouped)
                .environment(\.storageTargets, pane == .storage ? storageTargets : nil)
                .task(id: storageTargets.highlight) {
                    guard pane == .storage, storageTargets.highlight != nil else { return }
                    do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                    storageTargets.highlight = nil
                }
                .onDisappear { if pane == .storage { storageTargets.highlight = nil } }
                .suppressHoverWhileScrolling()
                // React both to a new shortcut within the visible pane and to delayed headings.
                .transformPreference(SettingsHeadings.self) { [tab] headings in
                    headings = headings.filter { $0.rawValue == tab }
                }
                .onPreferenceChange(SettingsHeadings.self) { headings in
                    guard SettingsPane(rawValue: tab) == nil, let target = headings.first,
                          target.rawValue == tab, target.pane == pane else { return }
                    proxy.scrollTo(target.scrollID, anchor: .top)
                    tab = target.pane.rawValue
                }
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var storageTargets: StorageScrollTargets?
}

// The grouped form can ignore scrollTo for nested section headers. Resolve the
// current position in the owning scroll view, including changes since measurement.
@MainActor @Observable
final class StorageScrollTargets {
    private let markers = NSMapTable<NSString, NSView>.strongToWeakObjects()
    var highlight: SettingsHeading?

    func register(_ marker: NSView, for heading: SettingsHeading) {
        markers.setObject(marker, forKey: heading.rawValue as NSString)
    }

    func scroll(to heading: SettingsHeading, animated: Bool) {
        guard let marker = markers.object(forKey: heading.rawValue as NSString),
              let scroll = marker.enclosingScrollView, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        var bounds = clip.bounds
        let frame = document.convert(marker.bounds, from: marker)
        // Match the grouped form's top inset and stop at the end of short sections.
        bounds.origin.y = document.isFlipped ? frame.minY - 20 : frame.maxY + 20 - bounds.height
        let origin = clip.constrainBoundsRect(bounds).origin
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                clip.animator().setBoundsOrigin(origin)
            }
        } else {
            clip.scroll(to: origin)
        }
        scroll.reflectScrolledClipView(clip)
        highlight = heading
    }
}

private struct StorageHeadingMarker: NSViewRepresentable {
    let heading: SettingsHeading
    let targets: StorageScrollTargets

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        targets.register(view, for: heading)
    }
}

// The last few headings can share the same final scroll offset.
private struct SettingsHeadingBackground: View {
    let heading: SettingsHeading
    @Environment(\.storageTargets) private var targets
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let selected = targets?.highlight == heading
        Capsule()
            .fill(selected ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selected)
            .background {
                if let targets {
                    StorageHeadingMarker(heading: heading, targets: targets).allowsHitTesting(false)
                }
            }
    }
}

private struct SettingsHeadings: PreferenceKey {
    static let defaultValue: Set<SettingsHeading> = []
    static func reduce(value: inout Set<SettingsHeading>, nextValue: () -> Set<SettingsHeading>) {
        value.formUnion(nextValue())
    }
}

/// Stable section identifiers also resolve previously saved Settings destinations.
enum SettingsHeading: String, View {
    case appearance = "general", playback, input, updates
    case profile = "account", security, usage, notifications
    case features = "preferences", sharing
    case transfers, downloads, archives
    case storageOverview, libraryIndex, metadata, placeCache, mediaCache, browsingCache, offlineAccess, otherStorage
    case servers = "accounts", maps, finder, crosslink

    // The overview's ForEach views already register SettingsHeading values as scroll targets.
    // Give only the actual section headings this identity.
    var scrollID: String { "settings.section.\(rawValue)" }

    fileprivate var pane: SettingsPane {
        switch self {
        case .appearance, .playback, .input, .updates: .general
        case .profile, .security, .usage, .notifications: .account
        case .features, .sharing: .library
        case .transfers, .downloads, .archives: .storage
        case .storageOverview, .libraryIndex, .metadata, .placeCache, .mediaCache, .browsingCache, .offlineAccess, .otherStorage: .storage
        case .servers, .maps, .finder, .crosslink: .connections
        }
    }

    private var title: LocalizedStringResource {
        switch self {
        case .appearance: "Appearance"
        case .playback: "Photos and Video"
        case .input: "Input"
        case .storageOverview: "Storage Overview"
        case .otherStorage: "Other"
        case .metadata: "Metadata"
        case .placeCache: "Place Cache"
        case .mediaCache: "Media Cache"
        case .browsingCache: "Browsing Cache"
        case .offlineAccess: "Offline Access"
        case .profile: "Profile"
        case .security: "Security"
        case .usage: "Usage"
        case .notifications: "Notifications"
        case .libraryIndex: "Library Index"
        case .features: "Features"
        case .downloads: "Downloads"
        case .transfers: "Transfers"
        case .archives: "Immich Archives"
        case .sharing: "Sharing"
        case .servers: "Servers"
        case .maps: "Maps & Places"
        case .finder: "Finder"
        case .crosslink: "Other Apps"
        case .updates: "Updates"
        }
    }

    var body: some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background { SettingsHeadingBackground(heading: self) }
            .accessibilityAddTraits(.isHeader)
            .traceMimichElement(.settingsSection)
            .padding(.leading, -10) // Align the capsule with the grouped form's card edge.
            .id(scrollID)
            .preference(key: SettingsHeadings.self, value: [self])
    }
}

struct AccountSwitcherView: View {
    @Environment(AppModel.self) private var app
    @State private var operation = AccountOperation()
    @State private var adding = false
    @State private var editingProxy: AccountVault.Entry?
    var body: some View {
        Section {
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
                            .mimichLabelHover()
                    }
                    Button("Proxy") {
                        MimichUITrace.action(.serverProxy, "open")
                        editingProxy = entry
                    }.traceMimichElement(.serverProxy)
                    .mimichLabelHover()
                    Button("Remove", role: .destructive) {
                        operation.run { try app.removeAccount(entry) }
                    }.help("Remove saved credentials from this Mac")
                    .mimichLabelHover(destructive: true)
                }
            }
            Button("Add Account…") { adding = true }.mimichLabelHover()
            AccountOperationStatus(operation: operation)
        } header: {
            SettingsHeading.servers
        }
        .disabled(operation.busy || app.switching)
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
