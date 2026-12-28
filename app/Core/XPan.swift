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
    /// What you wanted in it, but isn't there.
    public var missing: String?
}

/// Decides which part a crop keeps, using Apple's Vision on the phone. No language model sees the picture, unless you showed it to one and it pointed at something.
public struct StripFinder: Sendable {
    public var shape = Crop.xpan
    /// Where the face or the eyes are, in shares from the bottom left, when that was found before.
    var known: CGPoint?
    /// What that is, when it isn't a face.
    var thing: String?
    public init() {}

    public func choose(for image: CIImage, placement: Placement, context: CIContext) async -> StripChoice {
        let size = image.extent.size
        let sideways = shape.rect(in: size, position: 0).height == size.height   // strip slides left-right
        if let known, [.automatic, .face, .eyes].contains(placement) { return StripChoice(position: position(centredOn: sideways ? known.x : 1 - known.y, size: size), reason: thing.map { "Kept the \($0)" } ?? (placement == .eyes ? "Kept the eyes" : "Kept the face")) }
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

        var missing: String?
        switch placement {
        case .keepTop: return hold(faceSpan, near: 0.12, size: size, reason: "You said to keep the sky")
        case .keepBottom: return hold(faceSpan, near: 0.88, size: size, reason: "You said to keep the ground")
        case .center: return StripChoice(position: 0.5, reason: "You said the middle")
        case .eyes:
            let eyes = await Scene.faces(in: cg).flatMap { [$0.left, $0.right] }.map { sideways ? $0.x : 1 - $0.y }
            if let low = eyes.min(), let high = eyes.max() { return StripChoice(position: position(centredOn: (low + high) / 2, size: size), reason: "Kept the eyes") }
            missing = "Couldn't find any eyes to crop around."
        case .face: if faceSpan == nil { missing = "Couldn't find a face to crop around." }
        case .automatic: break
        }
        var choice = await automatic(cg, faceSpan, faces.count, sideways, size, isChecked: found != nil); choice.missing = missing
        return choice
    }
    private func automatic(_ cg: CGImage, _ faceSpan: ClosedRange<Double>?, _ count: Int, _ sideways: Bool, _ size: CGSize, isChecked: Bool) async -> StripChoice {
        if let f = faceSpan { return StripChoice(position: position(centredOn: (f.lowerBound + f.upperBound) / 2, size: size), reason: count == 1 ? "Kept the face" : "Kept the faces") }
        if let s = try? await FaceModels.onCPU(GenerateAttentionBasedSaliencyImageRequest()).perform(on: cg), let main = s.salientObjects.max(by: { $0.confidence < $1.confidence }) {
            let b = main.boundingBox.cgRect
            return StripChoice(position: position(centredOn: sideways ? b.midX : 1 - b.midY, size: size), reason: !isChecked ? "Cropped to the part that stands out, but couldn't check for faces" : "Cropped to the part that stands out")
        }
        return StripChoice(position: 0.5, reason: !isChecked ? "Centred, because the face check didn't work" : "Centred")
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
