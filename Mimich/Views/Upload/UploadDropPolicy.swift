import AppKit
import CoreTransferable
import UniformTypeIdentifiers

/// Marks original-file drags without changing their file representation or album selection.
struct OriginalDragMarker: Codable, Transferable {
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .mimichOriginalDrag)
    }
}

extension UTType {
    static let mimichOriginalDrag = UTType(exportedAs: "io.github.ender-wang.Mimich.original-drag", conformingTo: .data)
}

enum UploadDropPolicy {
    static func isInternal(_ providers: [NSItemProvider], pasteboard: NSPasteboard = NSPasteboard(name: .drag)) -> Bool {
        // AppKit can lowercase custom types on the drag pasteboard.
        let internalTypes = Set([UTType.mimichOriginalDrag.identifier.lowercased(), UTType.albumAssetIDs.identifier.lowercased()])
        let types = providers.flatMap(\.registeredTypeIdentifiers) + (pasteboard.types ?? []).map(\.rawValue)
        return types.contains { internalTypes.contains($0.lowercased()) }
    }
}
