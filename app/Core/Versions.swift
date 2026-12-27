import Foundation
import UniformTypeIdentifiers

/// What Photos holds for one picture: a raw, a finished picture such as a JPG, or both. Says it in words, and decides
/// whether a film look may start from the raw.
public struct Versions: Hashable, Sendable, Codable {
    /// One of the files behind a picture in Photos.
    public struct Part: Sendable {
        public enum Place: Sendable { case main, alternate, edited }
        public let place: Place, type: String, name: String, width: Int, height: Int
        public init(_ place: Place, type: String, name: String, width: Int = 3, height: Int = 2) { self.place = place; self.type = type; self.name = name; self.width = width; self.height = height }
        var isRaw: Bool { UTType(type)?.conforms(to: .rawImage) == true }
        var isSony: Bool { type == "com.sony.arw-raw-image" }
        /// Saved by this app, which names its pictures after what was done: "DSC00202-XPan-Acros". The raw saved along with one
        /// is the untouched photo. Photos calls both files by the picture's name, so they can't be told apart by that.
        var isOurs: Bool { (name as NSString).deletingPathExtension.split(separator: "-").dropFirst().contains { Self.done.contains(String($0)) } }
        private static let done = Set(([Step.stitch, .xpan, .pickEyes, .straighten, .levelEyes, .turn(0), .mirror, .closer(.everything, 0), .tune(Tweak(.light, .everything, 0))] + Crop.allCases.map(Step.crop) + Film.allCases.map(Step.look)).map(\.fileName) + ["RAW"])
        /// Long side over short side. Nil when Photos doesn't know the size.
        var shape: Double? { width > 0 && height > 0 ? Double(max(width, height)) / Double(min(width, height)) : nil }
        var format: String {
            switch UTType(type) {
            case UTType.jpeg: "JPG"
            case UTType.heic, UTType.heif: "HEIC"
            default: (name as NSString).pathExtension.uppercased()
            }
        }
    }

    public let hasRaw: Bool
    /// "JPG" or "HEIC". Nil when the raw is all there is.
    public let picture: String?
    /// It was edited in Photos, or it's one of this app's finished pictures. Its raw would undo that.
    public let isEdited: Bool
    /// The raw's file ending. Core Image can't open a raw under another one.
    public let raw: String?
    /// The same, when film looks start from the raw by themselves. You can always say so yourself.
    /// The looks were measured on Sony raws. An iPhone's come out with pale skies, so there the finished picture is the better start.
    public let useful: String?

    public init(_ parts: [Part]) {
        let raw = parts.first { $0.isRaw && $0.place != .edited }
        let finished = [Part.Place.edited, .main, .alternate].lazy.compactMap { place in parts.first { $0.place == place && !$0.isRaw } }.first
        hasRaw = raw != nil; self.raw = raw.map { UTType($0.type)?.preferredFilenameExtension ?? ($0.name as NSString).pathExtension.lowercased() }
        picture = finished?.format
        let edited = parts.contains { $0.place == .edited || $0.isOurs }
        // Cropped by someone else, or by the camera: the raw shows more than you see.
        let isSameShape = if let raw = raw?.shape, let finished = finished?.shape { abs(raw / finished - 1) < 0.02 } else { true }
        isEdited = edited; useful = raw?.isSony == true && !edited && isSameShape ? "arw" : nil
    }

    /// "RAW + JPG", "RAW", or nothing for a picture without a raw.
    public var badge: String? { hasRaw ? picture.map { "RAW + \($0)" } ?? "RAW" : nil }

    /// What the picture on screen was made from, in a few words. Nil when there never was a choice, and when every photo has both a raw
    /// and a finished picture: then there's a switch that shows it.
    public static func source(_ frames: [Frame], film: Bool, wantsRaw: Bool, fromRaw: Bool) -> (text: String, isTrouble: Bool)? {
        if wantsRaw, !fromRaw { return ("RAW unavailable", true) }
        let have = frames.count { $0.raw != nil || $0.versions?.hasRaw == true }
        guard have > 0, !frames.allSatisfy(\.hasBoth) else { return nil }
        if film {
            if fromRaw { return ("from RAW", false) }
            let names = Set(frames.map { frame in frame.versions?.hasRaw == true && frame.versions?.picture == nil ? "the phone's version" : frame.pictureName == "Edited" ? "your edit" : frame.pictureName })
            return ("from \(names.count == 1 ? names.first! : "the finished pictures")", false)
        }
        // On a card every photo has the same files, so that's not news.
        guard frames.contains(where: { $0.versions != nil }) else { return nil }
        return (have == frames.count ? "RAW" : "\(have) of \(frames.count) have RAW", false)
    }
}
