import AVFoundation
import CoreGraphics

/// A voice note is a short clip that is mostly dark: your hand takes a moment to cover the lens, and to let go. A capped lens gives
/// grainy charcoal, not black, so the limits are generous. A short clip needn't be dark at all, if something is said in it (see Darkroom).
public struct NoteDetector: Sendable {
    public var maxSeconds = 60.0
    public var shortSeconds = 20.0
    public var samples = 9
    public var meanLimit = 0.16        // average brightness, 0...1
    public var brightLimit = 0.35      // the brightest 2% must stay under this
    public init() {}

    public func isNote(_ clip: Clip) async -> Bool { await look(at: clip).isDark }
    /// Also returns what was measured, to explain a wrong answer.
    public func look(at clip: Clip) async -> (isDark: Bool, levels: [Level]) {
        guard clip.duration <= maxSeconds, let url = clip.listenTo else { return (false, []) }
        let levels = await brightness(of: url, duration: clip.duration), dark = levels.filter { $0.mean < meanLimit && $0.bright < brightLimit }
        return (levels.count > samples / 2 && dark.count * 3 >= levels.count * 2, levels)
    }

    public struct Level: Sendable { public let mean: Double, bright: Double }

    /// Brightness of evenly spaced frames, skipping the first and last moments. Frames that can't be read are left out.
    public func brightness(of url: URL, duration: Double) async -> [Level] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: 160, height: 160)
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var levels: [Level] = []
        for i in 0..<samples {
            let t = duration * (0.08 + 0.84 * Double(i) / Double(max(samples - 1, 1)))
            guard let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image,
                  let level = Self.level(of: image) else { continue }          // one frame that can't be read is no reason to miss a note
            levels.append(level)
        }
        return levels
    }

    static func level(of image: CGImage) -> Level? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        pixels.sort()
        let mean = pixels.reduce(0.0) { $0 + Double($1) } / Double(pixels.count) / 255
        return Level(mean: mean, bright: Double(pixels[Int(Double(pixels.count - 1) * 0.98)]) / 255)
    }
}
