import Foundation

extension ImmichClient {
    func recognizedText(for assetID: String) async throws -> [String] {
        struct Line: Decodable {
            let text: String
            let x1: Double
            let y1: Double
        }
        let lines: [Line] = try await get("assets/\(assetID)/ocr")
        return lines.sorted { first, second in
            first.y1 == second.y1 ? first.x1 < second.x1 : first.y1 < second.y1
        }
        .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    }
}
