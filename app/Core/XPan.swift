import CoreGraphics
import CoreImage
import Vision

/// The 65:24 panoramic crop. Keeps the full long edge and slides along the other one.
public enum XPan {
    public static let ratio = 65.0 / 24.0

    public static func rect(in size: CGSize, position: Double) -> CGRect { Crop.xpan.rect(in: size, position: position) }
}
extension Crop {
    public func crop(_ image: CIImage, position: Double) -> CIImage {
        let e = image.extent, r = rect(in: e.size, position: position)
        // Core Image measures from the bottom left.
        let flipped = CGRect(x: e.minX + r.minX, y: e.maxY - r.maxY, width: r.width, height: r.height)
        return image.cropped(to: flipped).transformed(by: .init(translationX: -flipped.minX, y: -flipped.minY))
    }
}

public struct StripChoice: Sendable, Hashable {
    public var position: Double
    public var reason: String
}

/// Decides which part a crop keeps, using Apple's Vision on the phone. No language model sees the picture.
public struct StripFinder: Sendable {
    public var shape = Crop.xpan
    public init() {}

    public func choose(for image: CIImage, placement: Placement, context: CIContext) async -> StripChoice {
        let size = image.extent.size
        let sideways = shape.rect(in: size, position: 0).height == size.height   // strip slides left-right
        let small = image.transformed(by: .init(scaleX: 1600 / max(size.width, size.height), y: 1600 / max(size.width, size.height)))
        guard let cg = context.createCGImage(small, from: small.extent.integral) else { return StripChoice(position: 0.5, reason: "Centred") }

        // Spans run 0...1 along the direction the strip slides, from the top or left.
        func span(_ r: NormalizedRect) -> ClosedRange<Double> {
            let c = r.cgRect
            return sideways ? c.minX...c.maxX : (1 - c.maxY)...(1 - c.minY)
        }
        let found = try? await FaceModels.rectangles().perform(on: cg)
        let faces = (found ?? []).filter { $0.confidence > 0.5 }.map { span($0.boundingBox) }
        let faceSpan = faces.isEmpty ? nil : faces.map(\.lowerBound).min()!...faces.map(\.upperBound).max()!

        switch placement {
        case .keepTop: return hold(faceSpan, near: 0.12, size: size, reason: "You said to keep the sky")
        case .keepBottom: return hold(faceSpan, near: 0.88, size: size, reason: "You said to keep the ground")
        case .center: return StripChoice(position: 0.5, reason: "You said the middle")
        case .automatic: break
        }
        if let f = faceSpan { return StripChoice(position: position(centredOn: (f.lowerBound + f.upperBound) / 2, size: size), reason: faces.count == 1 ? "Kept the face" : "Kept the faces") }
        if let s = try? await FaceModels.onCPU(GenerateAttentionBasedSaliencyImageRequest()).perform(on: cg), let main = s.salientObjects.max(by: { $0.confidence < $1.confidence }) {
            let b = main.boundingBox.cgRect
            return StripChoice(position: position(centredOn: sideways ? b.midX : 1 - b.midY, size: size), reason: found == nil ? "Cropped to the part that stands out, but couldn't check for faces" : "Cropped to the part that stands out")
        }
        return StripChoice(position: 0.5, reason: found == nil ? "Centred, because the face check didn't work" : "Centred")
    }

    /// Fraction of the sliding edge that the strip covers.
    func coverage(_ size: CGSize) -> Double {
        let r = shape.rect(in: size, position: 0)
        return r.width == size.width ? r.height / size.height : r.width / size.width
    }

    func position(centredOn c: Double, size: CGSize) -> Double {
        let cover = coverage(size)
        guard cover < 1 else { return 0.5 }
        return min(max((c - cover / 2) / (1 - cover), 0), 1)
    }

    /// Goes where you asked, then moves only as far as needed to avoid cutting a face.
    func hold(_ face: ClosedRange<Double>?, near wanted: Double, size: CGSize, reason: String) -> StripChoice {
        let cover = coverage(size)
        guard let face, cover < 1, face.upperBound - face.lowerBound <= cover else { return StripChoice(position: wanted, reason: reason) }
        var start = wanted * (1 - cover)
        start = min(start, max(face.lowerBound - 0.02, 0))
        start = max(start, min(face.upperBound + 0.02, 1) - cover)
        let p = min(max(start / (1 - cover), 0), 1)
        return StripChoice(position: p, reason: abs(p - wanted) < 0.01 ? reason : reason + ", and moved to keep the face")
    }
}
