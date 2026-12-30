import AppKit
import SwiftUI

/// Per-account choices on this Mac. Queued requests keep the values captured at enqueue time.
struct DownloadDefaults: Codable, Equatable {
    var photo = MediaQuality.original
    var video = MediaQuality.original
    var ask = false

    static func load(_ key: String?) -> Self {
        guard let key, let data = UserDefaults.standard.data(forKey: key + ".options"),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              MediaQuality.photos.contains(value.photo), [.playback, .original].contains(value.video)
        else { return Self() }
        return value
    }

    func save(_ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: key + ".options")
    }

    func request(for item: AssetItem) -> DownloadRequest {
        DownloadRequest(asset: item.id, quality: item.isVideo ? video : photo,
                        motionID: !item.isVideo && photo == .original ? item.livePhotoVideoID : nil)
    }
}

/// The preferred folder is independent of the bookmarks retained by queued batches.
struct DownloadFolder {
    let key: String
    static var systemFolder: URL { URL.downloadsDirectory.resolvingSymlinksInPath() }

    static func isDefault(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().standardizedFileURL.path == systemFolder.standardizedFileURL.path
    }

    static func preferred(_ key: String?) -> URL? {
        guard let key else { return writableSystemFolder }
        return DownloadFolder(key: key).resolve()
    }

    private static var writableSystemFolder: URL? {
        let url = systemFolder
        return writableDirectory(url) ? url : nil
    }

    private static func writableDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true &&
            FileManager.default.isWritableFile(atPath: url.path)
    }

    @MainActor static func open(_ folder: URL?) -> Bool {
        guard let folder else { return false }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        return NSWorkspace.shared.open(folder.resolvingSymlinksInPath())
    }

    func save(_ url: URL) throws {
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: key)
    }

    func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return Self.writableSystemFolder }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard Self.writableDirectory(url) else { return nil }
        if stale { try? save(url) }
        return url
    }

    @MainActor static func destination(key: String?, prompt: String, requireChoice: Bool = false,
                                      options: NSView? = nil) -> URL? {
        let start = preferred(key)
        if !requireChoice, !DownloadDefaults.load(key).ask, let start { return start }
        let panel = NSOpenPanel()
        panel.prompt = prompt
        if let options {
            panel.title = String(localized: "Download with Options")
            panel.accessoryView = options
            panel.isAccessoryViewDisclosed = true
        }
        if start == nil {
            panel.message = String(localized: "Your default folder is unavailable. Choose a folder for this download.")
        }
        return choose(in: panel, startingAt: start)
    }

    @MainActor static func choose(in panel: NSOpenPanel, startingAt folder: URL?) -> URL? {
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        let scoped = folder?.startAccessingSecurityScopedResource() == true
        defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
        panel.directoryURL = folder ?? systemFolder
        return panel.runModal() == .OK ? panel.url : nil
    }
}

struct TransferSettings: View {
    @Environment(AppModel.self) private var app
    let store: LibraryIndexStore
    @State private var uploads: Int
    @State private var downloads: Int

    init(store: LibraryIndexStore) {
        self.store = store
        _uploads = State(initialValue: store.transferLimit(.uploads))
        _downloads = State(initialValue: store.transferLimit(.downloads))
    }

    var body: some View {
        Section {
            TransferLimitRow(title: "Simultaneous Uploads", value: $uploads)
            TransferLimitRow(title: "Simultaneous Downloads", value: $downloads)
        } header: {
            SettingsHeading.transfers
        } footer: {
            Text("Set 1–50 simultaneous transfers per queue for this account on this Mac. Lowering a limit lets active transfers finish. Keep Offline runs separately.")
        }
        .onChange(of: uploads) {
            store.saveTransferLimit(uploads, for: .uploads)
            app.services?.upload.setLimit(uploads)
        }
        .onChange(of: downloads) {
            store.saveTransferLimit(downloads, for: .downloads)
            app.services?.downloads.setLimit(downloads)
        }
    }
}

private struct TransferLimitRow: View {
    let title: LocalizedStringKey
    @Binding var value: Int
    @State private var draft: String?
    @FocusState private var editing: Bool

    private var enteredLimit: Int {
        guard let draft, let number = Int(draft.trimmingCharacters(in: .whitespacesAndNewlines)) else { return value }
        return TransferLimit.clamped(number)
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, text: Binding(get: { draft ?? String(value) }, set: { draft = $0 }))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 48)
                    .focused($editing)
                    .onSubmit { commit() }
                    .onChange(of: editing) { if !editing { commit() } }
                    .onExitCommand {
                        draft = nil
                        editing = false
                    }
                Stepper(title, value: Binding(get: { enteredLimit }, set: { value = $0; draft = nil }),
                        in: TransferLimit.range)
                    .labelsHidden()
                    .accessibilityValue(Text(enteredLimit, format: .number))
            }
        }
        .mimichRowHover()
    }

    // Apply a typed limit once, so entering two digits never starts jobs at an intermediate limit.
    private func commit() {
        value = enteredLimit
        draft = nil
    }
}

struct DownloadSettings: View {
    let key: String
    @State private var defaults: DownloadDefaults

    init(key: String) {
        self.key = key
        _defaults = State(initialValue: DownloadDefaults.load(key))
    }

    var body: some View {
        Section {
            DownloadFolderSetting(key: key)
            Toggle("Ask Where to Save", isOn: $defaults.ask).mimichRowHover()
            DownloadQualityPickers(defaults: $defaults, photos: true, videos: true, livePhotos: true)
        } header: {
            SettingsHeading.downloads
        } footer: {
            Text("Download uses these settings for this account on this Mac. Download with Options lets you change them for one batch. Export Unmodified Original always saves originals.")
        }
        .onChange(of: defaults) { defaults.save(key) }
    }
}

private struct DownloadQualityPickers: View {
    @Binding var defaults: DownloadDefaults
    let photos: Bool
    let videos: Bool
    let livePhotos: Bool

    var body: some View {
        if photos {
            Picker("Photo Quality", selection: $defaults.photo) {
                Text("Thumbnail").tag(MediaQuality.thumbnail)
                Text("Preview").tag(MediaQuality.preview)
                Text("Full").tag(MediaQuality.full)
                Text("Original").tag(MediaQuality.original)
            }
            .mimichPickerHover()
            if livePhotos {
                Group {
                    if defaults.photo == .original {
                        Text("Each Live Photo is saved as one .pvt package with motion.")
                    } else {
                        Text("Still image only. Choose Original to keep Live Photo motion.")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        if videos {
            Picker("Video Quality", selection: $defaults.video) {
                Text("Playback").tag(MediaQuality.playback)
                Text("Original").tag(MediaQuality.original)
            }
            .mimichPickerHover()
        }
    }
}

private struct DownloadFolderSetting: View {
    let key: String
    @State private var folder: URL? = DownloadFolder.systemFolder
    @State private var failed = false
    @State private var openFailed = false

    var body: some View {
        HStack {
            Text("Default Folder").fixedSize()
            Spacer()
            if let folder {
                let path = folder.resolvingSymlinksInPath().path
                Text(DownloadFolder.isDefault(folder) ? "~/Downloads" : path).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(path)
            } else {
                Text("Folder unavailable").foregroundStyle(.secondary)
            }
            Button("Open in Finder", systemImage: "folder", action: openFolder)
                .fixedSize().mimichLabelHover().disabled(folder == nil)
            Button("Choose…", action: choose).fixedSize().mimichLabelHover()
                .accessibilityLabel("Choose Default Download Folder")
            if folder.map(DownloadFolder.isDefault) != true {
                Button("Reset") {
                    UserDefaults.standard.removeObject(forKey: key)
                    folder = DownloadFolder.preferred(key)
                }
                .fixedSize().mimichLabelHover()
                .help("Use the Downloads folder")
            }
        }
        .onChange(of: key, initial: true) { folder = DownloadFolder(key: key).resolve() }
        .alert("Couldn’t Open Download Folder", isPresented: $openFailed) {
            Button("OK") {}
        } message: {
            Text("Check that the folder is available or choose another folder.")
        }
        .alert("Couldn’t Save Download Folder", isPresented: $failed) {
            Button("OK") {}
        } message: {
            Text("Choose a folder you can write to.")
        }
    }

    private func openFolder() {
        folder = DownloadFolder(key: key).resolve()
        openFailed = !DownloadFolder.open(folder)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Default Download Folder")
        guard let url = DownloadFolder.choose(in: panel, startingAt: folder) else { return }
        guard FileManager.default.isWritableFile(atPath: url.path) else { failed = true; return }
        do {
            try DownloadFolder(key: key).save(url)
            folder = url
        } catch { failed = true }
    }
}

@MainActor
enum DownloadOptions {
    static func download(_ assets: [AssetItem], from model: AssetGridModel, session: LibrarySession?, withOptions: Bool = false) {
        guard let session, session.services.catalog == nil, session.lockedFolder == nil,
              !assets.isEmpty, assets.allSatisfy({ !$0.isTrashed && $0.visibility != "locked" && $0.visibility != "hidden" }) else { return }
        let queue = session.services.downloads
        let key = session.services.libraryIndex?.store.downloadFolderKey
        let options = Choices(key: key)
        let folder = withOptions ? choose(assets, options: options, key: key)
            : DownloadFolder.destination(key: key, prompt: String(localized: "Download"))
        guard let folder, queue.enqueue(assets.map { options.defaults.request(for: $0) }, folder: folder) else { return }
        model.didQueueDownload(assets.map(\.id))
    }

    private static func choose(_ assets: [AssetItem], options: Choices, key: String?) -> URL? {
        if !options.defaults.ask { options.folder = DownloadFolder.preferred(key) }
        let videos = assets.filter(\.isVideo).count
        let hasLivePhotos = assets.contains { !$0.isVideo && $0.livePhotoVideoID != nil }
        let accessory = NSHostingView(rootView: OptionsView(options: options, photos: assets.count - videos,
                                                           videos: videos, hasLivePhotos: hasLivePhotos))
        accessory.frame.size = accessory.fittingSize
        let prompt = String(localized: "Download")
        // Ask once. The same quality controls fit inside the folder picker when a choice is required.
        guard options.folder != nil else {
            return DownloadFolder.destination(key: key, prompt: prompt, requireChoice: true, options: accessory)
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Download with Options")
        alert.accessoryView = accessory
        alert.addButton(withTitle: prompt)
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn ? options.folder : nil
    }

    @Observable fileprivate final class Choices {
        var defaults: DownloadDefaults
        var folder: URL?
        init(key: String?) { defaults = DownloadDefaults.load(key) }
    }

    private struct OptionsView: View {
        @Bindable var options: Choices
        let photos: Int
        let videos: Int
        let hasLivePhotos: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                if let folder = options.folder {
                    HStack {
                        Text("Save to")
                        Text(DownloadFolder.isDefault(folder) ? "~/Downloads" : folder.path)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(folder.path)
                        Spacer()
                        Button("Change…") {
                            if let chosen = DownloadFolder.choose(in: NSOpenPanel(), startingAt: folder) {
                                options.folder = chosen
                            }
                        }
                    }
                }
                DownloadQualityPickers(defaults: $options.defaults, photos: photos > 0,
                                       videos: videos > 0, livePhotos: hasLivePhotos)
                LabeledContent("Items to Download", value: (photos + videos).formatted())
                Text("Existing files will be kept. Duplicate names get a number.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 380, alignment: .leading).padding(12).fixedSize()
        }
    }
}
