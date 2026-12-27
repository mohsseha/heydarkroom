#if os(macOS)
import Foundation
import ImageIO

/// Prepares the pictures that come with the app: each keeps its own pixels and gets a capture time (and lens length, for stitching).
public enum SamplePictures {
    /// Oldest first. The coast photos overlap, so they can be stitched; the paintings can't.
    static let list: [(from: String, name: String)] = [
        ("stitch_samples/sea_coast/0.jpg", "Coast 1"), ("stitch_samples/sea_coast/1.jpg", "Coast 2"), ("stitch_samples/sea_coast/2.jpg", "Coast 3"), ("stitch_samples/sea_coast/3.jpg", "Coast 4"),
        ("paintings/aic_895.jpg", "Schreyer, Man with Lance"), ("paintings/aic_874.jpg", "Cazin, Landscape"), ("paintings/aic_5848.jpg", "Poussin, Saint John on Patmos"),
        ("paintings/aic_109938.jpg", "Turner, Valley of Aosta"), ("paintings/aic_889.jpg", "Dupre, Barks Fleeing the Storm"), ("paintings/aic_28849.jpg", "Chase, A City Park"),
        ("paintings/aic_8980.jpg", "Kandinsky, Two Poplars"), ("paintings/aic_27764.jpg", "Boudin, Approaching Storm"), ("paintings/aic_81540.jpg", "Monet, Boats at Etretat"),
        ("paintings/aic_4783.jpg", "Monet, Poppy Field"), ("paintings/aic_90048.jpg", "Cole, Niagara Falls"), ("paintings/aic_20701.jpg", "Monet, Waterloo Bridge"),
    ]

    public static func make(at out: URL, from samples: URL) throws {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let lens = try String(contentsOf: samples.appending(path: "stitch_samples/sea_coast/mm.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        for (i, item) in list.enumerated() {
            try stamp(samples.appending(path: item.from), to: out.appending(path: item.name + ".jpg"), at: String(format: "10:%02d:00", i), mm: item.name.hasPrefix("Coast") ? Double(lens) : nil)
        }
    }

    /// A card with hundreds of photos on it, a minute apart, to see how the app copes.
    public static func many(_ count: Int, at root: URL, from samples: URL) throws {
        let folder = root.appending(path: "DCIM/100MSDCF")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<count { try stamp(samples.appending(path: list[i % list.count].from), to: folder.appending(path: String(format: "DSC%05d.JPG", i + 1)), at: String(format: "%02d:%02d:00", 8 + i / 60, i % 60), mm: nil) }
    }

    static func stamp(_ file: URL, to out: URL, at time: String, mm: Double?) throws {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let type = CGImageSourceGetType(source),
              let to = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil) else { throw CocoaError(.fileReadCorruptFile) }
        let meta = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap(CGImageMetadataCreateMutableCopy) ?? CGImageMetadataCreateMutable()
        func put(_ key: CFString, _ value: String) { CGImageMetadataSetValueMatchingImageProperty(meta, kCGImagePropertyExifDictionary, key, value as CFString) }
        put(kCGImagePropertyExifDateTimeOriginal, "2026:12:01 \(time)"); put(kCGImagePropertyExifDateTimeDigitized, "2026:12:01 \(time)"); put(kCGImagePropertyExifOffsetTimeOriginal, "+00:00")
        if let mm { put(kCGImagePropertyExifFocalLenIn35mmFilm, String(Int(mm.rounded()))) }
        var problem: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(to, source, [kCGImageDestinationMetadata: meta] as CFDictionary, &problem) else { throw problem?.takeRetainedValue() ?? CocoaError(.fileWriteUnknown) }
    }
}
#endif
