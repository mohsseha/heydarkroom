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
    /// What has been done to it so far, in words.
    let done: String
    static let size = 1024.0

    /// The model answers with a box from the top left, down first, in thousandths.
    func spot(_ box: [Double], _ name: String) -> Spot? {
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
    /// `made` is the edit on screen, and `position` where you moved its crop. Without an edit it's the photo itself.
    /// `before`: what to say has been done, when the rest of the edit is about to be done again.
    @concurrent public func glance(at photo: URL, _ made: Developed? = nil, position: Double? = nil, since before: Job? = nil) async throws -> Glance {
        var url = photo, window = CGRect.unit, home = CGAffineTransform.identity
        if let made {
            url = made.after; home = made.trail.inverted()
            if let strip = made.strip, let shape = made.job.shape {          // you may have moved it since it was made
                url = made.full; let size = try PhotoFile.open(url, fitting: Self.quickSize).extent.size, r = shape.rect(in: size, position: position ?? strip.position)
                window = CGRect(x: r.minX / size.width, y: 1 - r.maxY / size.height, width: r.width / size.width, height: r.height / size.height); home = CGAffineTransform.into(window).inverted().concatenating(home)
            }
        }
        let small = PhotoFile.shrink(try PhotoFile.open(url, fitting: Self.quickSize).cropped(toShare: window), to: Glance.size), jpeg = NSMutableData()
        // Drawn into bare pixels first: Core Image would hand on where and when it was taken.
        guard let pixels = context.createCGImage(small, from: small.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!),
              let out = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { throw DarkroomError.unreadable("This picture") }
        CGImageDestinationAddImage(out, pixels, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw DarkroomError.unreadable("This picture") }
        return Glance(jpeg: jpeg as Data, home: home, done: (before ?? made?.job)?.steps.map(\.title).joined(separator: ", ") ?? "")
    }
}
