import AppKit
import SwiftUI

/// The preferred folder is independent of the bookmarks retained by queued batches.
struct DownloadFolder {
    let key: String

    func save(_ url: URL) throws {
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: key)
    }

    func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return .downloadsDirectory }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              FileManager.default.isWritableFile(atPath: url.path) else { return nil }
        if stale { try? save(url) }
        return url
    }

    @MainActor static func choose(in panel: NSOpenPanel, preferredKey: String?) -> URL? {
        let start = preferredKey.flatMap { DownloadFolder(key: $0).resolve() }
        if preferredKey != nil && start == nil {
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
        panel.directoryURL = folder ?? .downloadsDirectory
        return panel.runModal() == .OK ? panel.url : nil
    }
}

struct DownloadFolderSetting: View {
    let key: String
    @State private var folder: URL? = .downloadsDirectory
    @State private var failed = false
    @State private var openFailed = false

    var body: some View {
        HStack {
            Text("Default Folder").fixedSize()
            Spacer()
            if let folder {
                let path = folder.resolvingSymlinksInPath().path
                Text(path).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(path)
            } else {
                Text("Folder unavailable").foregroundStyle(.secondary)
            }
            Button("Open in Finder", systemImage: "folder", action: openFolder)
                .fixedSize().mimichLabelHover().disabled(folder == nil)
            Button("Choose…", action: choose).fixedSize().mimichLabelHover()
                .accessibilityLabel("Choose Default Download Folder")
            if folder?.standardizedFileURL != URL.downloadsDirectory.standardizedFileURL {
                Button("Reset") {
                    UserDefaults.standard.removeObject(forKey: key)
                    folder = .downloadsDirectory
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
        guard let folder else { openFailed = true; return }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        if !NSWorkspace.shared.open(folder.resolvingSymlinksInPath()) { openFailed = true }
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

/// Keep the folder authorization and the requested variants in one native panel.
@MainActor
enum DownloadOptions {
    static func choose(_ assets: [AssetItem], session: LibrarySession?) {
        guard let session, session.services.catalog == nil, session.lockedFolder == nil,
              !assets.isEmpty, assets.allSatisfy({ !$0.isTrashed && $0.visibility != "locked" && $0.visibility != "hidden" }) else { return }
        let queue = session.services.downloads
        let options = Choices()
        let videos = assets.filter(\.isVideo).count
        let hasLivePhotos = assets.contains { !$0.isVideo && $0.livePhotoVideoID != nil }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Download with Options")
        panel.prompt = String(localized: "Download")
        panel.message = assets.count == 1
            ? String(localized: "Choose a folder and quality.")
            : String(localized: "Choose a folder and quality for \(assets.count) items.")
        let accessory = NSHostingView(rootView: OptionsView(options: options, photos: assets.count - videos,
                                                           videos: videos, hasLivePhotos: hasLivePhotos))
        accessory.frame.size = accessory.fittingSize
        panel.accessoryView = accessory
        panel.isAccessoryViewDisclosed = true
        let key = session.services.libraryIndex?.store.downloadFolderKey
        guard let folder = DownloadFolder.choose(in: panel, preferredKey: key), !queue.stopped else { return }
        let requests = assets.map { item in
            DownloadRequest(asset: item.id, quality: item.isVideo ? options.video : options.photo,
                            motionID: !item.isVideo && options.photo == .original ? item.livePhotoVideoID : nil)
        }
        queue.enqueue(requests, folder: folder)
    }

    @Observable fileprivate final class Choices {
        var photo = MediaQuality.original
        var video = MediaQuality.original
    }

    private struct OptionsView: View {
        @Bindable var options: Choices
        let photos: Int
        let videos: Int
        let hasLivePhotos: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                if photos > 0 {
                    Picker("Photo Quality", selection: $options.photo) {
                        Text("Thumbnail").tag(MediaQuality.thumbnail)
                        Text("Preview").tag(MediaQuality.preview)
                        Text("Full").tag(MediaQuality.full)
                        Text("Original").tag(MediaQuality.original)
                    }
                    if hasLivePhotos {
                        Group {
                            if options.photo == .original {
                                Text("Each Live Photo is saved as one .pvt package with motion.")
                            } else {
                                Text("Still image only. Choose Original to keep Live Photo motion.")
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if videos > 0 {
                    Picker("Video Quality", selection: $options.video) {
                        Text("Playback").tag(MediaQuality.playback)
                        Text("Original").tag(MediaQuality.original)
                    }
                }
                LabeledContent("Items to Download", value: (photos + videos).formatted())
                Text("Existing files will be kept. Duplicate names get a number.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 380, alignment: .leading).padding(12).fixedSize()
        }
    }
}
