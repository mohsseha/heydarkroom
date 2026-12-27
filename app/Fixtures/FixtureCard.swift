#if os(macOS)
import CoreImage
import Foundation
import HeyDarkroomCore
import ImageIO

/// Builds a pretend Sony card with synthetic pictures and spoken notes. No real photos involved.
/// Each picture carries its own ruler: red grows top to bottom, green grows left to right.
public struct FixtureCard {
    public static let width = 7008, height = 4672
    /// What each note says, by clip name. Lets tests run without speech recognition.
    public static let script: [String: String] = [
        "C0001": "Last one, XPan, keep the sky.",
        "C0002": "Last three, stitch, then XPan, Reala Ace.",
        "C0003": "Last one, XPan.",
        "C0005": "Hey darkroom, last one, XPan.",
        "C0006": "Last twenty, find the good eyes.",
        "C0007": "",
    ]

    public static func make(at root: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: root)
        let dcim = root.appending(path: "DCIM/100MSDCF"), clip = root.appending(path: "PRIVATE/M4ROOT/CLIP"), sub = root.appending(path: "PRIVATE/M4ROOT/SUB")
        for d in [dcim, clip, sub] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }

        // A camera set to Tokyo time, so any mix-up with this Mac's time zone shows.
        let stills: [(Int, String, String, Bool, Int)] = [     // number, time, subsec, has raw, orientation
            (1, "10:00:05", "700", true, 1),                    // same second as note C0001
            (2, "10:01:00", "100", false, 1), (3, "10:01:00", "300", false, 1), (4, "10:01:00", "500", true, 1),
            (5, "10:02:00", "000", false, 1),
            (6, "10:03:00", "000", false, 8),                   // camera held upright
        ]
        var work: [@Sendable () throws -> Void] = stills.map { n, time, subsec, raw, orientation in {
            let name = String(format: "DSC%05d", n)
            try still(dcim.appending(path: name + ".HIF"), time: time, subsec: subsec, orientation: orientation, small: false)
            if raw { try still(dcim.appending(path: name + ".ARW"), time: time, subsec: subsec, orientation: orientation, small: true) }
        } }
        let movies: [(String, String, Bool, Bool)] = [         // clip, time, dark, has proxy
            ("C0001", "10:00:05", true, true), ("C0002", "10:01:10", true, true), ("C0003", "10:01:20", true, true),
            ("C0004", "10:02:05", false, true),                 // an ordinary bright video
            ("C0005", "10:03:10", true, false),                 // proxy missing
            ("C0006", "10:04:00", true, true),
            ("C0007", "10:05:00", true, true),                  // dark, but nobody spoke
        ]
        work += movies.map { id, time, dark, proxy in { try movie(id, at: time, dark: dark, clip: clip, sub: proxy ? sub : nil) } }
        try inParallel(work, atOnce: 4)
        // Real cards also hold a thumbnail of each clip, which must not be mistaken for a photo.
        let thumbs = root.appending(path: "PRIVATE/M4ROOT/THMBNL")
        try fm.createDirectory(at: thumbs, withIntermediateDirectories: true)
        try still(thumbs.appending(path: "C0001T01.JPG"), time: "10:00:05", subsec: "0", orientation: 1, small: true)
        // Lets the app run on this card without speech recognition (debug builds only).
        try JSONEncoder().encode(script).write(to: root.appending(path: "notes.json"))
    }

    /// A card holding a real raw file and a note made one minute later: "Last one, XPan."
    public static func make(at root: URL, raw: URL) async throws {
        let dcim = root.appending(path: "DCIM/100MSDCF"), clip = root.appending(path: "PRIVATE/M4ROOT/CLIP")
        try? FileManager.default.removeItem(at: root)
        for d in [dcim, clip] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try FileManager.default.copyItem(at: raw, to: dcim.appending(path: "DSC00100.ARW"))
        guard let shot = try await CardScanner().scan(root).frames.first else { throw CocoaError(.fileReadCorruptFile) }
        try movie("C0001", at: "10:00:00", dark: true, clip: clip, sub: nil)
        let when = shot.capturedAt.addingTimeInterval(60).formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.colon)).prefix(19)
        try "<NonRealTimeMeta><CreationDate value=\"\(when)+00:00\"/></NonRealTimeMeta>".write(to: clip.appending(path: "C0001M01.XML"), atomically: true, encoding: .utf8)
        try JSONEncoder().encode(["C0001": "Last one, XPan."]).write(to: root.appending(path: "notes.json"))
    }

    /// A card kept in the temp folder and reused until this file changes.
    public static func shared() throws -> URL {
        let version = try Data(contentsOf: URL(filePath: #filePath)).reduce(UInt64(5381)) { ($0 &* 33) ^ UInt64($1) }
        let ready = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-card-\(version)")
        if FileManager.default.fileExists(atPath: ready.path) { return ready }
        let draft = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-card-draft-\(UUID().uuidString)")
        try make(at: draft)
        do { try FileManager.default.moveItem(at: draft, to: ready) } catch { try? FileManager.default.removeItem(at: draft) }  // another run got there first
        return ready
    }

    /// On threads of its own. The shared pool can be full of tests waiting for this very card, and then nothing would ever run.
    static func inParallel(_ work: [@Sendable () throws -> Void], atOnce: Int) throws {
        final class Box: @unchecked Sendable { let lock = NSLock(); var next = 0; var error: (any Error)? }
        let box = Box(), finished = DispatchSemaphore(value: 0)
        for _ in 0..<atOnce {
            Thread.detachNewThread {
                while let job = box.lock.withLock({ () -> (@Sendable () throws -> Void)? in defer { box.next += 1 }; return box.next < work.count ? work[box.next] : nil }) {
                    do { try job() } catch { box.lock.withLock { box.error = error } }
                }
                finished.signal()
            }
        }
        for _ in 0..<atOnce { finished.wait() }
        if let error = box.error { throw error }
    }

    static func still(_ url: URL, time: String, subsec: String, orientation: Int, small: Bool) throws {
        let w = small ? width / 8 : width, h = small ? height / 8 : height
        let extent = CGRect(x: 0, y: 0, width: w, height: h)
        // Linear ramps in sensor orientation. Red: 0 at the top, 1 at the bottom. Green: left to right.
        let red = CIFilter(name: "CILinearGradient", parameters: ["inputPoint0": CIVector(x: 0, y: CGFloat(h)), "inputPoint1": CIVector(x: 0, y: 0),
            "inputColor0": CIColor(red: 0, green: 0, blue: 0.2), "inputColor1": CIColor(red: 1, green: 0, blue: 0.2)])!.outputImage!
        let green = CIFilter(name: "CILinearGradient", parameters: ["inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: CGFloat(w), y: 0),
            "inputColor0": CIColor(red: 0, green: 0, blue: 0), "inputColor1": CIColor(red: 0, green: 1, blue: 0)])!.outputImage!
        let image = green.applyingFilter("CIAdditionCompositing", parameters: ["inputBackgroundImage": red]).cropped(to: extent)
        let props: [AnyHashable: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:11:15 \(time)", kCGImagePropertyExifDateTimeDigitized: "2026:11:15 \(time)",
                kCGImagePropertyExifSubsecTimeOriginal: subsec, kCGImagePropertyExifOffsetTimeOriginal: "+09:00",
                kCGImagePropertyExifLensModel: "Fixture 50mm", kCGImagePropertyExifISOSpeedRatings: [100]],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "SONY", kCGImagePropertyTIFFModel: "ILCE-7M4", kCGImagePropertyTIFFOrientation: orientation],
        ]
        let context = CIContext(), space = CGColorSpace(name: CGColorSpace.displayP3)!
        if small {   // stands in for a RAW: right metadata, not real sensor data
            guard let cg = context.createCGImage(image, from: extent, format: .RGBA16, colorSpace: space),
                  let out = CGImageDestinationCreateWithURL(url as CFURL, "public.tiff" as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(out, cg, props as CFDictionary)
            guard CGImageDestinationFinalize(out) else { throw CocoaError(.fileWriteUnknown) }
        } else {
            try context.writeHEIF10Representation(of: image.settingProperties(props), to: url, colorSpace: space, options: [:])
        }
    }

    static func movie(_ id: String, at time: String, dark: Bool, clip: URL, sub: URL?) throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "fixture-\(UUID().uuidString).aiff")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let words = script[id] ?? ""
        if !words.isEmpty { try run("/usr/bin/say", ["-o", scratch.path, "-r", "165", words]) }
        let sound = words.isEmpty ? ["-f", "lavfi", "-t", "4", "-i", "anoisesrc=a=0.004:c=pink:r=48000"] : ["-i", scratch.path]
        // Capped lens: charcoal with heavy sensor grain. Otherwise a normal bright test card.
        let picture = dark ? "color=c=0x161616:s=1920x1080:r=30,noise=alls=24:allf=t" : "testsrc2=s=1920x1080:r=30"
        let utc = "2026-11-15T0\((Int(time.prefix(2))! + 24 - 9) % 24)\(time.dropFirst(2))Z"
        func encode(_ size: String, _ rate: String, _ out: URL) throws {
            try run("/opt/homebrew/bin/ffmpeg", ["-v", "error", "-y", "-f", "lavfi", "-i", picture] + sound
                + ["-shortest", "-vf", "scale=\(size)", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-b:v", rate,
                   "-c:a", "aac", "-ar", "48000", "-ac", "2", "-metadata", "creation_time=\(utc)", out.path])
        }
        try encode("1920:1080", "4M", clip.appending(path: "\(id).MP4"))
        if let sub { try encode("1280:720", "1M", sub.appending(path: "\(id)S03.MP4")) }
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <NonRealTimeMeta xmlns="urn:schemas-professionalDisc:nonRealTimeMeta:ver.2.20" lastUpdate="2026-11-15T\(time)+09:00">
        \t<Duration value="120"/>
        \t<CreationDate value="2026-11-15T\(time)+09:00"/>
        </NonRealTimeMeta>
        """.write(to: clip.appending(path: "\(id)M01.XML"), atomically: true, encoding: .utf8)
    }

    static func run(_ tool: String, _ arguments: [String]) throws {
        let p = Process(); p.executableURL = URL(filePath: tool); p.arguments = arguments
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey: "\(tool) failed"]) }
    }
}

/// Reads the script instead of listening, for tests that aren't about speech.
public struct ScriptedTranscriber: Transcriber {
    public init() {}
    public func transcribe(_ clip: URL) async throws -> [String] {
        [FixtureCard.script[String(clip.lastPathComponent.prefix(5))] ?? ""]
    }
}
#endif
