import CoreImage
import Foundation
import Testing
@testable import HeyDarkroomCore

/// A real A7 IV raw, cut into what the camera would see turned to either side. Runs only where the sample photo is.
@Suite struct RawStitchTests {
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let raw = root.appending(path: "test_photos/public_samples/a7iv-lossless-large.ARW")
    static let tables = root.appending(path: "test_photos/fuji_luts")

    /// What a camera with the same lens would see turned `yaw` degrees, using 0.6 of the frame.
    func view(_ im: CIImage, _ yaw: Double) -> CIImage {
        let e = im.extent, f = e.width * 35 / 36, w = e.width * 0.6, h = e.height * 0.6, a = yaw * .pi / 180
        func spot(_ x: Double, _ y: Double) -> CIVector {
            let rx = x / f, ry = y / f, X = rx * cos(a) + sin(a), Z = -rx * sin(a) + cos(a)
            return CIVector(x: e.midX + f * X / Z, y: e.midY + f * ry / Z)
        }
        let out = im.applyingFilter("CIPerspectiveCorrection", parameters: ["inputTopLeft": spot(-w / 2, h / 2), "inputTopRight": spot(w / 2, h / 2), "inputBottomLeft": spot(-w / 2, -h / 2), "inputBottomRight": spot(w / 2, -h / 2), "inputCrop": true])
        let o = out.extent
        return out.transformed(by: .init(translationX: -o.minX, y: -o.minY)).transformed(by: .init(scaleX: w / o.width, y: h / o.height)).cropped(to: CGRect(x: 0, y: 0, width: w.rounded(.down), height: h.rounded(.down)))
    }
    @Test(.enabled(if: FileManager.default.fileExists(atPath: raw.path))) func stitchesInLinearLightThenTakesTheLook() async throws {
        let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
        let linear = try FilmLook.linear(raw: Self.raw)
        let joined = try await Stitcher().stitch([-8.0, 8.0].map { .init(image: view(linear, $0), focalLength35mm: 35 / 0.6) }, context: context)
        #expect(joined.warnings.isEmpty && joined.image.extent.width > 1.4 * linear.extent.width * 0.6)

        // REAL_OUT=<folder> also finishes it with Fuji's own table, to look at.
        guard let out = ProcessInfo.processInfo.environment["REAL_OUT"], FileManager.default.fileExists(atPath: Self.tables.path) else { return }
        let shelf = FilmShelf(folder: FileManager.default.temporaryDirectory.appending(path: "heydarkroom-test-\(UUID().uuidString)"))
        try shelf.import(from: Self.tables)
        try PhotoFile.write(try FilmLook.apply(to: joined.image, film: .realaAce, shelf: shelf), to: URL(filePath: out).appending(path: "raw-stitch-reala.heic"), metadata: [:], context: context)
    }
}
