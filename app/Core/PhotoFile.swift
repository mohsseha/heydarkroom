import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum DarkroomError: LocalizedError, Equatable {
    case unreadable(String), writeFailed(String), noPicture(String), rawAway, badRaw
    public var errorDescription: String? {
        switch self {
        case .unreadable(let n): "Couldn't open \(n)."
        case .writeFailed(let why): "Couldn't write the finished picture: \(why)"
        case .noPicture(let n): "\(n) has no picture file."
        case .rawAway: "Couldn't get the RAW. If it's in iCloud, check your connection and try again."
        case .badRaw: "iOS can't open this RAW."
        }
    }
}

/// Opens a photo upright at full size and writes finished ones as 10-bit HEIF with the original date.
public enum PhotoFile {
    /// `fitting` limits the longest side, for a quick look on screen.
    public static func open(_ url: URL, fitting: Double? = nil) throws -> CIImage {
        let image: CIImage?
        if isRaw(url) {
            // Developed the way Photos does it, with nothing added.
            let raw = CIRAWFilter(imageURL: url)
            if let raw, let fitting { raw.scaleFactor = Float(min(1, fitting / max(raw.nativeSize.width, raw.nativeSize.height))) }
            image = raw?.outputImage
        } else { image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) }
        guard let image, !image.extent.isEmpty, !image.extent.isInfinite else { throw DarkroomError.unreadable(url.lastPathComponent) }
        return shrink(image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY)), to: fitting)
    }
    /// How many pixels it has, without opening the picture. Zero if it can't tell.
    static func size(_ url: URL) -> CGSize {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double else { return .zero }
        return CGSize(width: w, height: h)
    }
    static func isRaw(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true }
    static func shrink(_ image: CIImage, to longest: Double?) -> CIImage {
        guard let longest, case let scale = longest / max(image.extent.width, image.extent.height), scale < 1 else { return image }
        let e = image.extent, small = image.clampedToExtent().transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: true)
        return small.cropped(to: CGRect(x: 0, y: 0, width: (e.width * scale).rounded(.down), height: (e.height * scale).rounded(.down)))
    }

    public static func metadata(_ url: URL) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return [:] }
        var keep: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyExifAuxDictionary, kCGImagePropertyIPTCDictionary] {
            keep[key] = all[key]
        }
        if var tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = nil          // the picture is already upright
            keep[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = keep[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = nil      // these described the uncropped frame
            exif[kCGImagePropertyExifPixelYDimension] = nil
            exif[kCGImagePropertyExifMakerNote] = nil
            exif[kCGImagePropertyExifOffsetTimeOriginal] = exif[kCGImagePropertyExifOffsetTimeOriginal] ?? TIFFTag.offsetTimeOriginal(in: url)          // ImageIO leaves it out for raws
            keep[kCGImagePropertyExifDictionary] = exif
        }
        return keep
    }

    /// Where a file says it was taken.
    public static func place(_ metadata: [CFString: Any]) -> Place? {
        guard let gps = metadata[kCGImagePropertyGPSDictionary] as? [CFString: Any], let lat = gps[kCGImagePropertyGPSLatitude] as? Double, let lon = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
        let place = Place(latitude: gps[kCGImagePropertyGPSLatitudeRef] as? String == "S" ? -abs(lat) : lat, longitude: gps[kCGImagePropertyGPSLongitudeRef] as? String == "W" ? -abs(lon) : lon,
                          altitude: (gps[kCGImagePropertyGPSAltitude] as? Double).map { gps[kCGImagePropertyGPSAltitudeRef] as? Int == 1 ? -abs($0) : $0 })
        return place.isReal ? place : nil
    }

    public static func write(_ image: CIImage, to url: URL, metadata: [CFString: Any], context: CIContext, quality: Double = 0.95) throws {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!, e = image.extent.integral
        guard !e.isEmpty, !image.extent.isInfinite else { throw DarkroomError.writeFailed("it's empty.") }
        // Drawn a band at a time into a temporary file, which the encoder then reads. Core Image's own HEIF writer holds
        // the whole picture several times over, and that is too much for a phone when the picture is a wide stitch.
        let width = Int(e.width), height = Int(e.height)
        let file: PixelFile
        do { file = try PixelFile(width: width, height: height) } catch { throw DarkroomError.writeFailed("there isn't enough free space.") }
        do {
            let band = max(64, 12_000_000 / width)
            try StageTimes.stage("draw") { for top in stride(from: 0, to: height, by: band) { try Task.checkCancellation(); try autoreleasepool {
                let rows = min(band, height - top)
                let to = CIRenderDestination(bitmapData: file.at(0, top), width: width, height: rows, bytesPerRow: file.rowBytes, format: .RGBA16)
                to.colorSpace = p3
                to.alphaMode = .unpremultiplied           // scaling leaves half-covered pixels at the edges; without this they'd come out dark
                _ = try context.startTask(toRender: image, from: CGRect(x: e.minX, y: e.maxY - Double(top + rows), width: e.width, height: Double(rows)), to: to, at: .zero).waitUntilCompleted()
                context.clearCaches()
            } } }
        } catch let stop as CancellationError { throw stop } catch { throw DarkroomError.writeFailed(error.localizedDescription) }

        var props = metadata
        props[kCGImagePropertyOrientation] = 1
        var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        exif[kCGImagePropertyExifPixelXDimension] = width; exif[kCGImagePropertyExifPixelYDimension] = height
        props[kCGImagePropertyExifDictionary] = exif
        props[kCGImageDestinationLossyCompressionQuality] = quality
        let layout = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGImageByteOrderInfo.order16Little.rawValue)
        guard let pixels = CGDataProvider(dataInfo: Unmanaged.passRetained(file).toOpaque(), data: file.base, size: file.rowBytes * height,
                                          releaseData: { info, _, _ in Unmanaged<PixelFile>.fromOpaque(info!).release() }),
              let picture = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: file.rowBytes, space: p3,
                                    bitmapInfo: layout, provider: pixels, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil) else { throw DarkroomError.writeFailed("the encoder didn't start.") }
        CGImageDestinationAddImage(out, picture, props as CFDictionary)              // 16 bits in makes 10 bits out
        guard StageTimes.stage("encode", { CGImageDestinationFinalize(out) }) else { throw DarkroomError.writeFailed("the encoder failed.") }
    }
}
