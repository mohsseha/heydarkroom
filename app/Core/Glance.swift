import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What's on screen, for a model you're showing it to: a small picture and nothing else. No name, no date, no place.
/// It's the edit as you see it, so what you cropped away stays with you.
public struct Glance: Sendable {
    public let jpeg: Data
    /// From this picture back to the photo as it was taken, in shares from the bottom left.
    let home: CGAffineTransform
    /// What a light meter says about it, in words. Models are poor judges of exact tones.
    var meter = ""
    /// Which shots it was made from, and the shape they had before any crop. Both stay on the phone.
    var shots: [String] = [], shape = 0.0
    static let size = 1024.0

    /// Is there anything of the photo in it that wasn't in the other? You may have cropped somebody out before you showed it.
    /// Other shots may have others in them, and a raw can reach further than the JPG next to it.
    public func showsMore(than first: Glance) -> Bool {
        guard shots == first.shots, abs(shape / first.shape - 1) < 0.02 else { return true }
        let way = home.concatenating(first.home.inverted())
        return [(0.0, 0.0), (0, 1), (1, 0), (1, 1)].contains { let p = CGPoint(x: $0.0, y: $0.1).applying(way); return !CGRect.unit.insetBy(dx: -0.015, dy: -0.015).contains(p) }
    }

    /// The model answers with a box from the top left, down first, in thousandths.
    func spot(_ said: [Double], _ name: String) -> Spot? {
        let box = Array(said.prefix(4))          // now and then it adds a fifth number
        guard box.count == 4, box.allSatisfy({ (0...1000).contains($0) }), box[2] > box[0], box[3] > box[1] else { return nil }
        let there = CGRect(x: box[1] / 1000, y: 1 - box[2] / 1000, width: (box[3] - box[1]) / 1000, height: (box[2] - box[0]) / 1000).applying(home).intersection(.unit)
        return there.isEmpty ? nil : Spot(there, Spot.name(name.isEmpty ? "it" : name, or: "subject"))
    }
}
extension Spot {
    /// "The girl in red" is "girl": short enough for "Closer on the girl". `or` is for when it's only "it" or "her". Nothing stays nothing.
    static func name(_ said: String, or other: String) -> String {
        let words = said.lowercased().split(separator: " ").drop { ["the", "a", "an", "my", "his", "her", "its", "their", "this", "that", "him", "them", "it"].contains($0) }.prefix { !["in", "on", "with", "at", "of", "near", "sitting", "standing"].contains($0) }.prefix(3).joined(separator: " ")
        return words.isEmpty && !said.allSatisfy(\.isWhitespace) ? other : words
    }
}

extension Darkroom {
    /// So that light on a thing can follow its outline.
    public func getOutlinesReady() async { let status = await Scene.getReady(); onEvent?("cut-out tool: \(status)") }
    /// `made` is the edit on screen, and `position` where you moved its crop. Without an edit it's the photo itself.
    @concurrent public func glance(at photo: URL, of frame: Frame? = nil, _ made: Developed? = nil, position: Double? = nil) async throws -> Glance {
        var url = photo, window = CGRect.unit, home = CGAffineTransform.identity
        if let made {
            url = made.after; home = made.trail.inverted()
            if let strip = made.strip, let shape = made.job.shape {          // you may have moved it since it was made
                url = made.full; let size = try PhotoFile.open(url, fitting: Self.quickSize).extent.size, r = shape.rect(in: size, position: position ?? strip.position)
                window = CGRect(x: r.minX / size.width, y: 1 - r.maxY / size.height, width: r.width / size.width, height: r.height / size.height); home = CGAffineTransform.into(window).inverted().concatenating(home)
            }
        }
        let picture = try PhotoFile.open(url, fitting: Self.quickSize), small = PhotoFile.shrink(picture.cropped(toShare: window), to: Glance.size), jpeg = NSMutableData()
        let shots = made?.frames.map { made!.isFromRaw && $0.versions?.isEdited == true ? $0.id + " as shot" : $0.id } ?? [frame?.id ?? "unknown"]          // you may have cropped it in Photos since
        // Drawn into bare pixels first: Core Image would hand on where and when it was taken.
        guard let pixels = context.createCGImage(small, from: small.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!),
              let out = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { throw DarkroomError.unreadable("This picture") }
        CGImageDestinationAddImage(out, pixels, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw DarkroomError.unreadable("This picture") }
        return Glance(jpeg: jpeg as Data, home: home, meter: LightMeter.read(pixels), shots: shots, shape: made?.shape ?? picture.extent.width / picture.extent.height)
    }
}

/// Tones and cast in numbers, 0 to 100.
enum LightMeter {
    static func read(_ picture: CGImage) -> String {
        let w = 256, h = max(256 * picture.height / picture.width, 1); var dots = [UInt8](repeating: 0, count: w * h * 4)
        guard let page = CGContext(data: &dots, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return "" }
        page.draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h))
        var tones: [Double] = [], blown = 0, blocked = 0, red = 0.0, green = 0.0, blue = 0.0, grays = 0.0
        for i in stride(from: 0, to: dots.count, by: 4) {
            let r = Double(dots[i]), g = Double(dots[i + 1]), b = Double(dots[i + 2]), y = 0.299 * r + 0.587 * g + 0.114 * b, top = max(r, g, b), low = min(r, g, b); tones.append(y / 2.55)
            if low >= 252 { blown += 1 } else if top <= 4 { blocked += 1 } else if y > 40, y < 235, top - low < 0.18 * top { red += r / y; green += g / y; blue += b / y; grays += 1 }
        }
        tones.sort(); func at(_ share: Double) -> Int { Int(tones[Int(share * Double(tones.count - 1))].rounded()) }; func percent(_ n: Int) -> String { let p = 100 * Double(n) / Double(tones.count); return p == 0 ? "0" : p < 1 ? "under 1" : "\(Int(p.rounded()))" }
        var cast = "Little in it is near gray."
        if grays > Double(tones.count) / 50 {
            // How far the grays lean, in percent. Under 2 nobody sees it.
            let warm = 100 * (red - blue) / grays, pink = 100 * ((red + blue) / 2 - green) / grays; func lean(_ x: Double, _ up: String, _ down: String) -> String? { abs(x) < 2 ? nil : "\(Int(abs(x).rounded()))% \(x > 0 ? up : down)" }
            let leans = [lean(warm, "warm", "cool"), lean(pink, "pink", "green")].compactMap(\.self); cast = leans.isEmpty ? "What's near gray is neutral." : "What's near gray leans \(leans.joined(separator: " and "))."
        }
        return "from black 0 to white 100, the darkest twentieth is below \(at(0.05)), the middle is \(at(0.5)), the brightest twentieth is above \(at(0.95)). Blown out: \(percent(blown))%. Pure black: \(percent(blocked))%. \(cast)"
    }
}
