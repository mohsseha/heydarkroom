import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What the camera wrote down about a photo, the way a photographer would say it. Anything it didn't write is nil.
public struct PhotoFacts: Hashable, Sendable {
    public var lens: String?, aperture: String?, shutter: String?, iso: String?
    /// "Sony A7 IV" and "FE 135mm F1.8 GM".
    public var camera: String?, glass: String?
    /// "Manual focus · +0.3 EV · Flash"
    public var how: String?
    /// "33 MP · RAW + HEIC"
    public var file: String?
    /// Only for pictures in Photos. A photo on the card gets its place when it's saved.
    public var hasPlace: Bool?
    /// The one thing worth a second look.
    public var warning: String?

    /// "135 mm  f/1.8  1/125  ISO 100", or what kind of file it is when there are no settings.
    public var line: String? {
        let all = [lens, aperture, shutter, iso.map { "ISO \($0)" }].compactMap(\.self)
        return all.isEmpty ? file : all.joined(separator: "  ")
    }

    init(_ frame: Frame, _ url: URL) {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil), all = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        self.init(all, focus: CameraFocus.read(url))
        let name = switch source.flatMap(CGImageSourceGetType).flatMap({ UTType($0 as String) }) {
        case .jpeg?: "JPG"
        case .heic?, .heif?: "HEIC"
        case let type?: type.conforms(to: .rawImage) ? "RAW" : type.preferredFilenameExtension?.uppercased() ?? ""
        case nil: ""
        }
        let kind = frame.versions?.badge ?? (frame.raw != nil && name != "RAW" ? "RAW + \(name)" : name)
        file = [file, kind.isEmpty ? nil : kind].compactMap(\.self).joined(separator: " · "); if file == "" { file = nil }
        if frame.isInPhotos { hasPlace = frame.place != nil }
    }
    init(_ all: [CFString: Any], focus: CameraFocus? = nil) {
        let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        func number(_ key: CFString) -> Double? { (exif[key] as? Double).flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
        let long = number(kCGImagePropertyExifFocalLenIn35mmFilm) ?? number(kCGImagePropertyExifFocalLength), seconds = number(kCGImagePropertyExifExposureTime)
        lens = long.map { "\(Int($0.rounded())) mm" }
        aperture = number(kCGImagePropertyExifFNumber).map { "f/\(Self.short($0))" }
        shutter = seconds.map(Self.speed)
        iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first.map(String.init)
        let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces) ?? "", model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        camera = Self.camera(make, model)
        // An iPhone calls its lens "iPhone 12 Pro back triple camera 4.2mm f/1.6", which says nothing new.
        glass = (exif[kCGImagePropertyExifLensModel] as? String).flatMap { $0.isEmpty || $0.hasPrefix("--") || (!model.isEmpty && $0.hasPrefix(model)) ? nil : $0 }
        let bias = (exif[kCGImagePropertyExifExposureBiasValue] as? Double).flatMap { abs($0) >= 0.05 ? "\($0 > 0 ? "+" : "−")\(Self.short(abs($0))) EV" : nil }
        let words = [focus.map { $0.isManual ? "Manual focus" : "Autofocus" }, bias, (exif[kCGImagePropertyExifFlash] as? Int).flatMap { $0 & 1 == 1 ? "Flash" : nil }].compactMap(\.self)
        how = words.isEmpty ? nil : words.joined(separator: " · ")
        let pixels = Double(all[kCGImagePropertyPixelWidth] as? Int ?? 0) * Double(all[kCGImagePropertyPixelHeight] as? Int ?? 0) / 1_000_000
        file = pixels > 0 ? "\(pixels < 1 ? Self.short(max(pixels, 0.1)) : "\(Int(pixels.rounded()))") MP" : nil
        // The old rule for holding a camera by hand: no slower than one over the lens. A phone steadies itself far better than that.
        if make.uppercased() != "APPLE", let long, let seconds, let shutter, seconds * long > 1.15 { warning = "\(shutter) is slow at \(Int(long.rounded())) mm. Check for blur." }
    }

    /// "1.8", "8"
    private static func short(_ n: Double) -> String { let tenth = (n * 10).rounded() / 10; return tenth == tenth.rounded() ? "\(Int(tenth))" : "\(tenth)" }
    /// "1/125", "0.5 s", "30 s"
    static func speed(_ seconds: Double) -> String { seconds >= 0.3 ? "\(short(seconds)) s" : "1/\(Int((1 / seconds).rounded()))" }
    /// Sony writes "ILCE-7RM5" where the camera itself says A7R V.
    static func camera(_ make: String, _ model: String) -> String? {
        guard !model.isEmpty else { return make.isEmpty ? nil : make.capitalized }
        if make.uppercased() == "SONY" {
            guard let m = model.firstMatch(of: /^(ILCE|DSC)-([A-Z]*\d+[A-Z]*?)(?:M(\d))?$/) else { return "Sony \(model)" }
            let mark = m.3.flatMap { Int($0) }.flatMap { ["", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX"][$0] }
            return ["Sony", (m.1 == "ILCE" ? "A" : "") + m.2, mark].compactMap(\.self).joined(separator: " ")
        }
        let brand = make.split(separator: " ").first.map(String.init) ?? ""
        return brand.isEmpty || brand == "Apple" || model.uppercased().hasPrefix(brand.uppercased()) ? model : "\(brand.capitalized) \(model)"
    }
}

extension Darkroom {
    /// The camera's own picture as a file, wherever it lives.
    @concurrent public func original(of frame: Frame) async -> URL? {
        guard (try? await bring([frame])) != nil, let url = frame.finished, FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return url
    }
    /// How a photo was taken. Nil when it can't be read just now.
    @concurrent public func facts(of frame: Frame) async -> PhotoFacts? {
        await original(of: frame).map { PhotoFacts(frame, $0) }
    }
}
