import Foundation
import MetalKit

@main struct PhotoSphereChecks {
    static func main() throws {
        try routing()
        opening()
        metadata()
        globe()
        textureColors()
        camera()
        fillHeight()
        print("Photo sphere and panorama checks passed.")
    }

    static func routing() throws {
        let json = """
        {"id":["a","b","c"],"isImage":[true,true,false],"isFavorite":[false,false,false],
         "isTrashed":[false,false,false],"thumbhash":[null,null,null],"ratio":[2,2,2],
         "duration":[null,null,null],"fileCreatedAt":["","",""],"livePhotoVideoId":[null,null,null]}
        """
        var bucket = try JSONDecoder().decode(TimeBucketAssets.self, from: Data(json.utf8))
        assert(bucket.projection(at: 0) == .unknown)
        bucket.projectionType = ["EQUIRECTANGULAR"]
        assert(bucket.projection(at: 0) == .equirectangular && bucket.projection(at: 1) == .unknown)
        bucket.projectionType = [nil, "equirectangular", "EQUIRECTANGULAR"]
        assert(bucket.projection(at: 0) == .unknown && bucket.projection(at: 1).isCandidate)
        assert(bucket.projection(at: 2) == .flat)
        assert(PhotoProjection(isImage: true, type: nil, filename: "pano.InSp") == .insp)
        assert(PhotoProjection(isImage: true, type: nil, filename: "pano.jpg") == .flat)
        assert(PhotoProjection(isImage: true, type: "CYLINDRICAL", filename: "pano.insp") == .flat)
        assert(PhotoProjection(isImage: false, type: "EQUIRECTANGULAR", filename: "movie.insp") == .flat)
    }

    static func opening() {
        assert(SphereOpening.canPrepare(tagged: true, settled: false))
        assert(!SphereOpening.canPrepare(tagged: false, settled: false))
        assert(SphereOpening.canPrepare(tagged: false, settled: true))
        var opening = SphereOpening.waiting
        assert(!opening.shouldEnter(current: false, untouched: true))
        assert(opening.shouldEnter(current: true, untouched: true))
        assert(!opening.shouldEnter(current: true, untouched: true))
        var late = SphereOpening.waiting
        assert(!late.shouldEnter(current: true, untouched: false))
        assert(late == .ready && !late.shouldEnter(current: true, untouched: true))
        var failed = SphereOpening.unavailable
        assert(!failed.shouldEnter(current: true, untouched: true))
    }

    static func globe() {
        let side = 64
        let source = CGContext(data: nil, width: 2 * side, height: side, bitsPerComponent: 8,
                               bytesPerRow: side * 8, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        source.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        source.fill(CGRect(x: 0, y: 0, width: side * 2, height: side))
        source.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        source.fill(CGRect(x: side, y: side / 2, width: side, height: side / 2))
        let image = GlobeThumbnail.project(source.makeImage()!)!
        assert(image.width == side && image.height == side)
        assert(GlobeThumbnail.project(image) == nil)
        let bytes = image.dataProvider!.data! as Data
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let offset = y * image.bytesPerRow + 4 * x
            return Array(bytes[offset..<offset + 4])
        }
        assert(pixel(0, 0)[3] == 0 && pixel(63, 63)[3] == 0)
        assert(pixel(40, 20) == [0, 255, 0, 255])
        assert(pixel(20, 20) == [255, 0, 0, 255] && pixel(40, 40) == [255, 0, 0, 255])
    }

    static func metadata() {
        assert(SphereMetadata.matchesCanvas(width: 4095, height: 2048))
        assert(!SphereMetadata.matchesCanvas(width: 4096, height: 1024))
        var tags = ["FullPanoWidthPixels": "4000", "FullPanoHeightPixels": "2000",
                    "CroppedAreaImageWidthPixels": "4000", "CroppedAreaImageHeightPixels": "2000",
                    "InitialViewHeadingDegrees": "210", "InitialViewPitchDegrees": "15"]
        func read() -> SphereMetadata { SphereMetadata { tags[$0] } }
        let full = read()
        assert(full.fullCanvas && abs(full.yaw! - .pi / 6) < 1e-10 && abs(full.pitch! - .pi / 12) < 1e-10)
        tags["PoseHeadingDegrees"] = "300"
        assert(read().yaw == -.pi / 2)
        tags["CroppedAreaLeftPixels"] = "20"
        assert(!read().fullCanvas)
        tags["CroppedAreaLeftPixels"] = "0"
        tags["CroppedAreaImageHeightPixels"] = "1000"
        tags["CroppedAreaImageWidthPixels"] = "2000"
        assert(!read().fullCanvas) // A cropped image can still be exactly 2:1.
        tags = ["ProjectionType": "cubeface"]
        assert(!read().fullCanvas)
        tags = [:]
        assert(read().fullCanvas && read().yaw == nil)
    }

    static func textureColors() {
        guard let device = MTLCreateSystemDefaultDevice() else {
            print("Skipping sphere texture readback because Metal is unavailable.")
            return
        }
        // ImageIO's XRGB layout for opaque JPEGs, with distinct colors in each row.
        let xrgb = Data([255, 78, 133, 83, 255, 240, 72, 12,
                         255, 10, 20, 30, 255, 0, 0, 0])
        let image = CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue),
                            provider: CGDataProvider(data: xrgb as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        let texture = SphereTexture.make(image, device: device)!
        assert(texture.pixelFormat == .bgra8Unorm_srgb)
        var bytes = [UInt8](repeating: 0, count: 16)
        texture.getBytes(&bytes, bytesPerRow: 8, from: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0)
        assert(bytes == [83, 133, 78, 255, 12, 72, 240, 255,
                         30, 20, 10, 255, 0, 0, 0, 255])
    }

    static func camera() {
        let size = CGSize(width: 1200, height: 600)
        let start = SphereCamera(yaw: 3.1, pitch: 0.32)
        let center = start.direction(x: 0, y: 0)
        assert(abs(center.latitude - start.pitch) < 1e-10 && center.longitude == start.yaw)
        assert(abs(start.looking(x: 2 * .pi, y: 0).yaw - start.yaw) < 1e-10)
        assert(start.looking(x: 0, y: 3).pitch == .pi / 2)
        assert(start.looking(x: 0, y: -3).pitch == -.pi / 2)
        let zoom = start.zoomed(to: 3, around: CGPoint(x: 900, y: 150), in: size)
        let before = start.direction(x: 1, y: 0.5)
        let after = zoom.direction(x: 1 / zoom.zoom, y: 0.5 / zoom.zoom)
        assert(abs((before.longitude - after.longitude).remainder(dividingBy: 2 * .pi)) < 1e-10)
        assert(abs(before.latitude - after.latitude) < 1e-10)
        assert(zoom.zoomed(to: 99, around: nil, in: size).zoom == SphereCamera.maximumZoom)
        assert(!start.needsDetail(width: 4096, height: 600, displayScale: 2))
        assert(zoom.needsDetail(width: 4096, height: 600, displayScale: 2))
        let halfway = zoom.interpolated(to: start, remaining: 0.5)
        assert(abs(halfway.yaw - start.yaw) < .pi / 2 && halfway.zoom == 2)
        assert(halfway.interpolated(to: start, remaining: 0) == start)
    }

    static func fillHeight() {
        let viewport = CGSize(width: 1200, height: 800)
        assert(!PanoramaFill.isWide(ratio: 2) && PanoramaFill.isWide(ratio: 2.5))
        for ratio in [6666.0 / 2419, 16382.0 / 3628] {
            let fit = CGRect(x: 0, y: 0, width: viewport.width, height: viewport.width / ratio)
            assert(PanoramaFill.isWide(ratio: ratio))
            assert(PanoramaFill(fit: fit, viewport: viewport, stageTop: 54) != nil)
        }
        let rect = CGRect(x: 0, y: 140, width: 1200, height: 400)
        let fill = PanoramaFill(fit: rect, viewport: viewport, stageTop: 64)!
        assert(fill.scale == 2 && fill.centerY == -4)
        assert(fill.position(x: -9999) == CGPoint(x: -600, y: -4))
        assert(fill.position(x: 9999) == CGPoint(x: 600, y: -4))
        assert(PanoramaFill(fit: CGRect(x: 0, y: 0, width: 1200, height: 600), viewport: viewport, stageTop: 0) == nil)
        assert(PanoramaFill(fit: CGRect(x: 0, y: 0, width: 1200, height: 90), viewport: viewport, stageTop: 0) == nil)
    }
}
