import Foundation

@main struct OfflinePhotoStoreChecks {
    static func main() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let authorization = UUID()
        let store = OfflinePhotoStore(authorization: authorization, base: base)
        let replacement = OfflinePhotoStore(authorization: UUID(), base: base)
        let draft = try await store.begin()
        let unpublished = try await store.snapshot()
        precondition(unpublished == nil)
        let file = draft.directory.appending(path: "test.jpg")
        let bytes = Data([1, 3, 5])
        try bytes.write(to: file)
        let imageName = try await store.keep(file, in: draft, suffix: ".jpg")
        var photos = (0..<241).map { OfflinePhoto(id: "\($0)", date: nil, isVideo: false, isFavorite: false) }
        photos[0].imageName = imageName
        let snapshot = try await store.publish(photos, in: draft)
        let other = try await replacement.snapshot()
        precondition(snapshot.count == 241 && other == nil)

        let reopened = OfflinePhotoStore(authorization: authorization, base: base)
        let reopenedSnapshot = try await reopened.snapshot()!
        let first = try await reopened.page(reopenedSnapshot)
        let second = try await reopened.page(reopenedSnapshot, from: first.count)
        let last = try await reopened.page(reopenedSnapshot, from: first.count + second.count)
        precondition(first.count == 120 && second.count == 120 && last.count == 1)
        precondition((first + second + last).map(\.id) == photos.map(\.id))
        let cached = try Data(contentsOf: reopenedSnapshot.file(first[0].imageName)!)
        precondition(cached == bytes)
        precondition(reopenedSnapshot.file("../\(imageName)") == nil)

        let partial = try await store.begin()
        do {
            _ = try await store.publish([photos[0], photos[0]], in: partial)
            preconditionFailure("published a duplicate")
        } catch {}
        await store.discard(partial)
        let afterFailure = try await store.snapshot()
        precondition(afterFailure?.directory == snapshot.directory)

        let late = try await store.begin()
        let lock = try await store.beginMutation()
        let edit = try await store.beginMutation()
        do {
            _ = try await store.publish(photos, in: late)
            preconditionFailure("a late refresh overwrote the mutation barrier")
        } catch is CancellationError {}
        await store.endMutation(lock)
        do {
            _ = try await store.begin()
            preconditionFailure("one completed mutation released another")
        } catch is CancellationError {}
        await store.endMutation(edit)
        let inaccessible = try await reopened.page(reopenedSnapshot)
        precondition(inaccessible.isEmpty)
        let refresh = try await store.begin()
        _ = try await store.publish([photos[1]], in: refresh)
        try await store.retire()
        let retired = try await reopened.snapshot()
        precondition(retired == nil)
        do {
            _ = try await store.begin()
            preconditionFailure("a retired credential reopened its cache")
        } catch is CancellationError {}
        print("Offline pages, media paths, incomplete refresh, credential isolation, and overlapping mutation barriers passed.")
    }
}
