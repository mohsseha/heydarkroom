import HeyDarkroomCore
import ImageIO
import SwiftUI

/// Loads a small upright version off the main thread. Never holds the full 33 megapixels.
struct Thumbnail: View {
    let url: URL?
    let size: Int
    var fill = true
    /// Zooms in on a face (0...1, measured from the top left).
    var focus: CGRect?
    /// Shows only the crop: its shape, and where it sits.
    var crop: (shape: Crop, position: Double)?
    @State private var image: CGImage?

    private var shown: CGImage? {
        guard let image else { return nil }
        if let focus {
            let w = Double(image.width), h = Double(image.height), side = min(max(focus.width * w, focus.height * h) * 1.7, min(w, h))
            let x = min(max(focus.midX * w - side / 2, 0), w - side), y = min(max(focus.midY * h - side / 2, 0), h - side)
            return image.cropping(to: CGRect(x: x, y: y, width: side, height: side))
        }
        guard let crop else { return image }
        return image.cropping(to: crop.shape.rect(in: CGSize(width: image.width, height: image.height), position: crop.position))
    }

    var body: some View {
        Group {
            if let image = shown {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                Rectangle().fill(Color.bench).aspectRatio(fill ? nil : 1.5, contentMode: .fit)
            }
        }
        .task(id: url) { if let url { image = await ThumbnailQueue.shared.image(url, size, flat: focus != nil || crop != nil) } }
    }

    /// The same, for others who draw it themselves.
    static func image(_ url: URL, _ size: Int) async -> CGImage? { await ThumbnailQueue.shared.image(url, size, flat: false) }
    /// Every pixel, to look at closely. Only a very large join is made smaller: 50 megapixels are plenty for a phone, in more ways than one.
    @concurrent nonisolated static func closeUp(_ url: URL) async -> (image: CGImage, long: Double)? {
        guard let size = size(of: url) else { return nil }
        let long = max(size.width, size.height)
        return open(url, Int(min(long, long * (50_000_000 / (size.width * size.height)).squareRoot(), 16_000))).map { ($0, long) }
    }
    /// How many dots the photo is long.
    @concurrent nonisolated static func longSide(_ url: URL) async -> Double? { size(of: url).map { max($0.width, $0.height) } }
    nonisolated private static func size(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = all[kCGImagePropertyPixelWidth] as? Double, let h = all[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    /// `flat` copies the pixels into a plain bitmap. iOS cuts the wrong area out of a HEIF preview that isn't one (seen on iOS 27.2; the Mac gets it right).
    @concurrent nonisolated fileprivate static func load(_ url: URL, _ size: Int, flat: Bool) async -> CGImage? {
        guard let image = open(url, size) else { return nil }
        guard flat else { return image }
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.displayP3)!
        guard let page = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        page.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return page.makeImage()
    }
    nonisolated private static func open(_ url: URL, _ size: Int) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: size, kCGImageSourceShouldCacheImmediately: true]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // Cameras store a small preview in each file. If it's big enough, that saves reading and decoding the whole photo.
        let ready: [CFString: Any] = [kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: size]
        if size <= 1000, let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, ready as CFDictionary), max(preview.width, preview.height) >= size { return preview }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Loads three at a time, so a big card fills in steadily, and remembers the small ones.
private actor ThumbnailQueue {
    static let shared = ThumbnailQueue()
    private final class Box { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    private let kept = NSCache<NSString, Box>()
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init() { kept.totalCostLimit = 60_000_000 }

    func image(_ url: URL, _ size: Int, flat: Bool) async -> CGImage? {
        let key = "\(size)|\(flat)|\(url.path)" as NSString
        if let old = kept.object(forKey: key) { return old.image }
        if PhotoLibrary.isOnlyInPhotos(url) {
            let image = await PhotoLibrary.shared.image(url, size)
            if let image, size <= 400 { kept.setObject(Box(image), forKey: key, cost: image.bytesPerRow * image.height) }
            return image
        }
        if running >= 3 { await withCheckedContinuation { waiting.append($0) } } else { running += 1 }
        defer { if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() } }      // hands its place to the next
        if Task.isCancelled { return nil }                                                       // scrolled past while waiting
        let image = await Thumbnail.load(url, size, flat: flat)
        // Finished pictures can be made again under the same name, so only the camera's own files are remembered.
        if let image, size <= 400, !url.path.contains("/work/") { kept.setObject(Box(image), forKey: key, cost: image.bytesPerRow * image.height) }
        return image
    }
}
