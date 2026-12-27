import AVFoundation
import Foundation
import ImageIO

public struct CardContents: Sendable {
    public var frames: [Frame]         // oldest first
    public var clips: [Clip]           // oldest first
    public var warnings: [String]
}

/// Reads a Sony card, or any folder of files copied from one. Only ever reads.
public struct CardScanner: Sendable {
    /// Leaves out everything made before this.
    public var since: Date?
    public init() {}

    public func scan(_ root: URL) async throws -> CardContents {
        var stills: [String: [String: URL]] = [:]
        var mains: [String: URL] = [:], proxies: [String: URL] = [:], sidecars: [String: URL] = [:]
        var warnings: [String] = []

        for url in try Self.files(under: root) {
            let base = url.deletingPathExtension().lastPathComponent
            let folder = url.deletingLastPathComponent().lastPathComponent
            let ext = url.pathExtension.uppercased()
            // Sony keeps a JPEG thumbnail of every clip in M4ROOT/THMBNL. Those are not photos.
            if ext != "MP4", ext != "XML", url.pathComponents.contains("M4ROOT") { continue }
            switch ext {
            case "ARW": stills["\(folder)/\(base)", default: [:]]["raw"] = url
            case "HIF", "HEIC", "HEIF": stills["\(folder)/\(base)", default: [:]]["heif"] = url
            case "JPG", "JPEG": stills["\(folder)/\(base)", default: [:]]["jpeg"] = url
            case "MP4":
                // Proxy of C0001.MP4 is SUB/C0001S03.MP4.
                if let m = base.firstMatch(of: /^(.+)S\d{2}$/), folder.uppercased() == "SUB" || base.hasPrefix("C") {
                    proxies[String(m.1)] = url
                } else { mains[base] = url }
            case "XML":
                if let m = base.firstMatch(of: /^(.+)M\d{2}$/) { sidecars[String(m.1)] = url }
            default: break
            }
        }

        // Clips first: their sidecars carry the camera's time zone, which stills may lack.
        var clips: [Clip] = []
        var cameraOffset: Int?
        for id in Set(mains.keys).union(proxies.keys).sorted() {
            let main = mains[id], proxy = proxies[id]
            guard let media = proxy ?? main else { continue }
            let sidecar = sidecars[id].flatMap(ClipSidecar.init(contentsOf:))
            if cameraOffset == nil { cameraOffset = sidecar?.utcOffset }
            let asset = AVURLAsset(url: media)
            let seconds = (try? await asset.load(.duration).seconds) ?? 0
            var start = sidecar?.createdAt
            if start == nil, let item = try? await asset.load(.creationDate) { start = try? await item.load(.dateValue) }
            guard let start, seconds.isFinite, seconds > 0 else {
                warnings.append("Couldn't read the time or length of clip \(id)."); continue
            }
            clips.append(Clip(id: id, main: main, proxy: proxy, startedAt: start, duration: seconds))
        }

        var frames: [Frame] = [], undated: [String] = []
        for (id, files) in stills {
            let copies = [files["heif"], files["jpeg"], files["raw"]].compactMap { $0 }
            var when: Date?, shot: Frame.Shot?
            for file in copies where when == nil { (when, shot) = StillTime.facts(file, fallbackOffset: cameraOffset) }
            if when == nil {        // never leave a photo out; the file's own date is close enough to put it in order
                undated.append(id)
                when = copies.first.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            }
            guard let when else { continue }
            frames.append(Frame(id: id, raw: files["raw"], heif: files["heif"], jpeg: files["jpeg"], capturedAt: when, shot: shot))
        }
        if !undated.isEmpty {
            let which = undated.count == 1 ? "\((undated[0] as NSString).lastPathComponent) has no capture time." : "\(undated.count) photos have no capture time."
            warnings.append(which + (clips.isEmpty ? " The order may be off." : " Check that notes point at the right photos."))
        }
        if let since { frames.removeAll { $0.capturedAt < since }; clips.removeAll { $0.startedAt < since } }
        frames.sort { ($0.capturedAt, $0.id) < ($1.capturedAt, $1.id) }
        clips.sort { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        return CardContents(frames: frames, clips: clips, warnings: warnings.sorted())
    }

    static func files(under root: URL) throws -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return walker.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }
}

enum StillTime {
    /// DateTimeOriginal + SubSec + OffsetTimeOriginal. Reads the header only, not the picture.
    static func read(_ url: URL, fallbackOffset: Int?) -> Date? { facts(url, fallbackOffset: fallbackOffset).time }
    static func facts(_ url: URL, fallbackOffset: Int?) -> (time: Date?, shot: Frame.Shot?) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return (nil, nil) }
        let turn = props[kCGImagePropertyOrientation] as? Int ?? 1, wide = (props[kCGImagePropertyPixelWidth] as? Int ?? 1) >= (props[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let shot = Frame.Shot(isUpright: wide == (turn >= 5), lens: (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Double).flatMap { $0 > 0 ? Int($0) : nil }, aperture: exif[kCGImagePropertyExifFNumber] as? Double,
                              iso: (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first, seconds: exif[kCGImagePropertyExifExposureTime] as? Double)
        guard let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return (nil, shot) }
        // ImageIO drops the time zone from Sony raw files, so read that tag directly.
        let offset = (exif[kCGImagePropertyExifOffsetTimeOriginal] as? String ?? TIFFTag.offsetTimeOriginal(in: url)).flatMap(parseOffset)
            ?? fallbackOffset ?? TimeZone.current.secondsFromGMT()
        guard let base = parse(text, offset: offset) else { return (nil, shot) }
        let sub = exif[kCGImagePropertyExifSubsecTimeOriginal].map { "\($0)" }?.trimmingCharacters(in: .whitespaces) ?? ""
        return (base.addingTimeInterval(Double("0.\(sub)") ?? 0), shot)
    }

    static func parse(_ text: String, offset: Int) -> Date? {
        let n = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard n.count >= 6, n[0] > 1970 else { return nil }
        var c = DateComponents(year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4], second: n[5])
        c.timeZone = TimeZone(secondsFromGMT: offset)
        return Calendar(identifier: .gregorian).date(from: c)
    }

    /// "+09:00" -> 32400
    static func parseOffset(_ text: String) -> Int? {
        if text.trimmingCharacters(in: .whitespaces) == "Z" { return 0 }
        guard let m = text.firstMatch(of: /([+-])(\d{2}):?(\d{2})/), let h = Int(m.2), let min = Int(m.3) else { return nil }
        return (m.1 == "-" ? -1 : 1) * (h * 3600 + min * 60)
    }
}

/// Just enough TIFF to find one Exif text tag. ARW files are TIFF inside.
enum TIFFTag {
    static func offsetTimeOriginal(in url: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        func bytes(_ at: UInt64, _ count: Int) -> [UInt8]? {
            guard (try? file.seek(toOffset: at)) != nil, let d = try? file.read(upToCount: count), d.count == count else { return nil }
            return [UInt8](d)
        }
        guard let head = bytes(0, 8), head[0] == head[1], head[0] == 0x49 || head[0] == 0x4D else { return nil }
        let little = head[0] == 0x49
        func number(_ b: ArraySlice<UInt8>) -> UInt64 { (little ? Array(b.reversed()) : Array(b)).reduce(0) { $0 << 8 | UInt64($1) } }
        guard number(head[2..<4]) == 42 else { return nil }

        /// Returns (count, the 4 value bytes) for a tag in the directory at `at`.
        func find(_ tag: UInt64, at: UInt64) -> (Int, [UInt8])? {
            guard let c = bytes(at, 2) else { return nil }
            let entries = Int(number(c[0..<2]))
            guard entries < 1000, let table = bytes(at + 2, entries * 12) else { return nil }
            for i in 0..<entries where number(table[i * 12..<i * 12 + 2]) == tag {
                return (Int(number(table[i * 12 + 4..<i * 12 + 8])), Array(table[i * 12 + 8..<i * 12 + 12]))
            }
            return nil
        }
        guard let exif = find(0x8769, at: number(head[4..<8])), let entry = find(0x9011, at: number(exif.1[...])),
              (5...32).contains(entry.0), let text = bytes(number(entry.1[...]), entry.0) else { return nil }
        return String(decoding: text.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// The C0001M01.XML file Sony writes next to each clip.
struct ClipSidecar {
    var createdAt: Date?
    var utcOffset: Int?

    init?(contentsOf url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let m = text.firstMatch(of: /<CreationDate\s+value="([^"]+)"/) else { return nil }
        let value = String(m.1)
        guard value.count >= 19 else { return nil }
        utcOffset = StillTime.parseOffset(String(value.dropFirst(19)))
        guard let utcOffset else { return nil }
        createdAt = StillTime.parse(String(value.prefix(19)), offset: utcOffset)
    }
}
