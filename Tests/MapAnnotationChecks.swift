import Foundation
import SwiftUI

// Only the performance trace signature references the session in this standalone test.
final class LibrarySession {}

/// Renders map pins without any custom environment, window, or app lifecycle.
@main struct MapAnnotationChecks {
    @MainActor static func main() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PinThumbnailFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://example.invalid/api")!
        let pipeline = ImagePipeline(client: ImmichClient(serverURL: url, apiURL: url, credential: .accessToken("offline"), session: session))
        for count in [0, 1, 2, 50] {
            let cluster = ExploreMapCluster(id: "test", lat: 0, lon: 0, assets: (0..<count).map(String.init), bbox: "0,0,1,1")
            let renderer = ImageRenderer(content: ExploreMapAnnotation(cluster: cluster, pipeline: pipeline, select: {}).padding(8))
            let image = renderer.cgImage
            let expected = Int(ExploreMapAnnotation.edge) + 16
            precondition(image?.width == expected && image?.height == expected, "Pin must fit its map frame plus test padding")
        }
        print("Map annotation checks passed: empty/single/multiple thumbnails render without custom environment or network")
    }
}

private final class PinThumbnailFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // RemoteThumbnail starts its task during rendering. Serve only the fixture pin's image in memory.
        guard let url = request.url, url.host == "example.invalid", url.path == "/api/assets/0/thumbnail" else {
            preconditionFailure("Unexpected map annotation request")
        }
        let pixels = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aBDsAAAAASUVORK5CYII=")!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: pixels)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
