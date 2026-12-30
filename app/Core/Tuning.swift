import CoreImage
import Foundation
import PanoGeometry
import Vision

/// What the tools need to find in a photo: its sky, its people, and how far it's tilted. All of it is worked out on the phone.
/// Always looked for at one size, so a preview and the full-size picture agree.
struct Scene: @unchecked Sendable {          // the pictures in it are never changed
    /// White where the sky or the people are. They're small, and are fitted to the picture they're used on.
    var sky: CIImage?, people: CIImage?, face: CIImage?, eyes: CIImage?
    /// The outline of what a model pointed at. Three at most: more is no longer one photo about one thing.
    var things: [(spot: Spot, mask: CIImage)] = []
    /// What to go by for the white balance: a box in shares from the bottom left, or whatever is nearly gray. Nil: leave it.
    var gray: (box: CGRect?, context: CIContext)?
    mutating func weigh(_ balance: Step?, in picture: CIImage, _ context: CIContext) {
        guard case .balance(let spot) = balance, Tuning.gains(for: picture, spot?.box, 1, context) != nil else { return }
        gray = (spot?.box, context)
    }
    var warnings: [String] = []
    /// How things were found, for the log.
    var how: [String] = []
    /// Looked for, and not in the photo.
    var missing: Set<Tweak.Part> = []
    static let size = 1600.0

    static func look(at picture: CIImage, for tweaks: [Tweak], context: CIContext) async -> Scene {
        var scene = Scene(); let parts = Set(tweaks.map(\.part))
        let pointed = tweaks.compactMap(\.spot).reduce(into: [Spot]()) { if !$0.contains($1) { $0.append($1) } }.prefix(3)
        guard parts.contains(where: \.isPlace) || !pointed.isEmpty else { return scene }
        let small = PhotoFile.shrink(picture, to: size); guard let cg = context.createCGImage(small, from: small.extent.integral) else { return scene }
        for spot in pointed { if let mask = await outline(of: spot, in: cg) { scene.things.append((spot, mask)) } }
        if !pointed.isEmpty { scene.how.append("\(scene.things.count) of \(pointed.count) by outline") }
        if parts.contains(.sky) || parts.contains(.ground) {
            var how = ""; scene.sky = try? await findSky(cg, small, context) { how = $0 }; if scene.sky != nil { scene.how.append("sky by \(how)") }
            if scene.sky == nil { scene.warnings.append("Couldn't find a sky."); scene.missing.formUnion([.sky, .ground]) }
        }
        if parts.contains(.people) || parts.contains(.background) {
            var request = FaceModels.onCPU(GeneratePersonSegmentationRequest()); request.qualityLevel = .accurate
            if let mask = try? await request.perform(on: cg), let image = try? mask.cgImage, share(of: image) > 0.002 { scene.people = CIImage(cgImage: image, options: [.colorSpace: NSNull()]) }
            else { scene.warnings.append("Couldn't find anyone."); scene.missing.formUnion([.people, .background]) }
        }
        if parts.contains(.face) || parts.contains(.eyes) {
            let faces = await faces(in: cg), e = small.extent, w = e.width, h = e.height
            if faces.isEmpty { scene.warnings.append("Couldn't find a face."); scene.missing.formUnion([.face, .eyes]) } else {
                scene.face = spots(faces.map { (CGPoint(x: $0.box.midX * w, y: ($0.box.midY + 0.05 * $0.box.height) * h), CGSize(width: $0.box.width * w * 1.15, height: $0.box.height * h * 1.35), 0) }, on: e)
                scene.eyes = spots(faces.flatMap { face in [face.left, face.right].map { eye in
                    let line = CGPoint(x: (face.right.x - face.left.x) * w, y: (face.right.y - face.left.y) * h), apart = hypot(line.x, line.y)
                    return (CGPoint(x: eye.x * w, y: eye.y * h), CGSize(width: apart * 0.62, height: apart * 0.38), atan2(line.y, line.x)) } }, on: e)
            }
        }
        return scene
    }

    /// Apple's own cut-out tool may still have to come from Apple. Until it's there, a soft oval does.
    static func getReady() async -> String {
        let tool = GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: 0.5, y: 0.5)), status = await tool.assetStatus
        guard case .notReady = status else { return "\(status)" }
        let progress = Progress(totalUnitCount: 1); do { try await tool.downloadAssets(progress: progress.subprogress(assigningCount: 1)); return "fetched, \(await tool.assetStatus)" } catch { return "not fetched: \(String(describing: error).prefix(120))" }
    }
    /// Apple's cut-out tool, started from the box. Nil when what it finds can't be the thing: then a soft oval does.
    static func outline(of spot: Spot, in cg: CGImage) async -> CIImage? {
        let request = FaceModels.onCPU(GenerateIterativeSegmentationRequest(seedBox: NormalizedRect(x: spot.x, y: spot.y, width: spot.width, height: spot.height)))
        guard let mask = try? await request.perform(on: cg), mask.confidence >= 0.5, let image = try? mask.cgImage else { return nil }
        let all = share(of: image); guard all > 0, let inside = image.cropping(to: CGRect(x: spot.x * Double(image.width), y: (1 - spot.y - spot.height) * Double(image.height), width: spot.width * Double(image.width), height: spot.height * Double(image.height))) else { return nil }
        let within = share(of: inside) * spot.width * spot.height; guard within > 0.7 * all, within > 0.12 * spot.width * spot.height else { return nil }
        return CIImage(cgImage: image, options: [.colorSpace: NSNull()])
    }

    /// Where a face is, in shares of the picture from its bottom left. `left` is the eye on your left when the face is upright.
    struct Face: Sendable { let box: CGRect, left: CGPoint, right: CGPoint }

    static func faces(in picture: CIImage, context: CIContext) async -> [Face] {
        let small = PhotoFile.shrink(picture, to: size); guard let cg = context.createCGImage(small, from: small.extent.integral) else { return [] }
        return await faces(in: cg)
    }
    /// A face that fills the picture is missed, or its eyes put in the wrong place, unless there's some room around it. So give it some.
    static func faces(in cg: CGImage) async -> [Face] {
        let plain = await look(at: cg); if let near = plain.map({ max($0.box.width, $0.box.height) }).max(), near < 0.5 { return plain }
        let close = await framed(cg, 0.5); return close.isEmpty ? await framed(cg, 1) : close
    }
    /// The same picture on gray paper, with an edge given in shares of its long side.
    private static func framed(_ cg: CGImage, _ share: Double) async -> [Face] {
        let w = Double(cg.width), h = Double(cg.height), edge = (max(w, h) * share).rounded(), W = w + 2 * edge, H = h + 2 * edge
        guard let paper = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        paper.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1); paper.fill(CGRect(x: 0, y: 0, width: W, height: H)); paper.draw(cg, in: CGRect(x: edge, y: edge, width: w, height: h))
        guard let framed = paper.makeImage() else { return [] }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        func home(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x * W - edge) / w, y: (p.y * H - edge) / h) }
        return await look(at: framed).compactMap { face in
            let left = home(face.left), right = home(face.right), corner = home(face.box.origin)
            guard whole.contains(left), whole.contains(right) else { return nil }
            return Face(box: CGRect(x: corner.x, y: corner.y, width: face.box.width * W / w, height: face.box.height * H / h).intersection(whole), left: left, right: right)
        }
    }
    private static func look(at cg: CGImage) async -> [Face] {
        let size = CGSize(width: cg.width, height: cg.height), found = (try? await FaceModels.landmarks().perform(on: cg)) ?? []
        return found.filter { $0.confidence > 0.5 }.compactMap { face in
            guard let marks = face.landmarks else { return nil }
            func middle(_ part: FaceObservation.Landmarks2D.Region) -> CGPoint { let p = part.pointsInImageCoordinates(size); return CGPoint(x: p.reduce(0) { $0 + $1.x } / Double(max(p.count, 1)), y: p.reduce(0) { $0 + $1.y } / Double(max(p.count, 1))) }
            // Of the eyelids and the pupil together: either one alone wanders more.
            func eye(_ lids: FaceObservation.Landmarks2D.Region, _ pupil: FaceObservation.Landmarks2D.Region) -> CGPoint { let a = middle(lids), b = middle(pupil); return pupil.pointsInImageCoordinates(size).isEmpty ? a : CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
            var a = eye(marks.leftEye, marks.leftPupil), b = eye(marks.rightEye, marks.rightPupil); let mouth = middle(marks.outerLips)
            guard hypot(a.x - b.x, a.y - b.y) > 4 else { return nil }
            // The mouth says which way is down, also when the photo lies on its side.
            if (b.x - a.x) * ((a.y + b.y) / 2 - mouth.y) - (b.y - a.y) * ((a.x + b.x) / 2 - mouth.x) < 0 { swap(&a, &b) }
            func share(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / size.width, y: p.y / size.height) }
            return Face(box: face.boundingBox.cgRect, left: share(a), right: share(b))
        }
    }
    /// How far to turn it, clockwise, for the eyes to be level. One look can be 3 degrees off, and leans to one side. Several with the face upright,
    /// each also in a mirror, come within half a degree (measured on 21 portraits).
    static func eyeTilt(of picture: CIImage, context: CIContext) async -> Double? {
        let small = PhotoFile.shrink(picture, to: 1200)
        func look(_ image: CIImage) async -> Double? { guard let cg = context.createCGImage(image, from: image.extent.integral) else { return nil }; return eyeTilt(await faces(in: cg), in: CGSize(width: cg.width, height: cg.height)) }
        guard let first = await look(small) else { return nil }
        var found: [Double] = []
        for turn in [first - 4, first, first + 4] {
            let upright = small.transformed(by: .init(rotationAngle: -turn * .pi / 180))
            if let a = await look(upright), let b = await look(upright.mirrored()), max(abs(a), abs(b)) < 20 { found.append(turn + (a - b) / 2) }
        }
        return found.isEmpty ? first : found.reduce(0, +) / Double(found.count)
    }
    /// With several people it's what suits them together, the nearest most.
    static func eyeTilt(_ faces: [Face], in size: CGSize) -> Double? {
        let line = faces.reduce(CGPoint.zero) { CGPoint(x: $0.x + ($1.right.x - $1.left.x) * size.width, y: $0.y + ($1.right.y - $1.left.y) * size.height) }
        return hypot(line.x, line.y) < 1 ? nil : atan2(line.y, line.x) * 180 / .pi
    }
    /// What to crop closer on. For the whole photo that's a face if there is one, or else its middle.
    static func box(of part: Tweak.Part, _ faces: [Face]) -> CGRect? {
        faces.map { face in
            guard part == .eyes else { return face.box }
            let reach = hypot(face.right.x - face.left.x, face.right.y - face.left.y) * 0.4
            return CGRect(x: min(face.left.x, face.right.x), y: min(face.left.y, face.right.y), width: abs(face.right.x - face.left.x), height: abs(face.right.y - face.left.y)).insetBy(dx: -reach, dy: -reach)
        }.reduce(nil) { $0?.union($1) ?? $1 }
    }
    /// The part to keep, in the photo's own shape. A lot goes nearly as close as the thing allows; it's never cut into.
    /// Never so close that too few pixels are left: `least` is the smallest share of a side.
    static func window(on box: CGRect?, isThing: Bool, _ amount: Int, least: Double = 0.1) -> CGRect {
        let tight = isThing ? min(max(max(box?.width ?? 1, box?.height ?? 1) / 0.8, least), 1) : max(0.35, least), side = pow(tight, min(Double(amount) / 80, 1)), x = box?.midX ?? 0.5, y = box?.midY ?? 0.5
        return CGRect(x: min(max(x - side / 2, 0), 1 - side), y: min(max(y - side / 2, 0), 1 - side), width: side, height: side)
    }
    /// On a thing that fills most of the photo that would change nothing. Then the frame takes the thing's own shape, from 2:3 to 3:2. `aspect`: the photo's.
    static func frame(on box: CGRect, _ amount: Int, aspect: Double, least: Double) -> CGRect {
        let same = window(on: box, isThing: true, amount, least: least); guard same.width > 0.8 else { return same }
        var w = min(box.width / 0.85, 1), h = min(box.height / 0.85, 1); if w * aspect < h * 2 / 3 { w = min(h * 2 / 3 / aspect, 1) } else if w * aspect > h * 1.5 { h = min(w * aspect / 1.5, 1) }
        let much = min(Double(amount) / 50, 1); w = pow(w, much); h = pow(h, much)
        return CGRect(x: min(max(box.midX - w / 2, 0), 1 - w), y: min(max(box.midY - h / 2, 0), 1 - h), width: w, height: h)
    }
    /// Soft ovals, white on black.
    private static func spots(_ list: [(at: CGPoint, size: CGSize, turn: Double)], on page: CGRect) -> CIImage {
        let dot = CIFilter(name: "CIRadialGradient", parameters: ["inputCenter": CIVector(x: 0, y: 0), "inputRadius0": 60, "inputRadius1": 100, "inputColor0": CIColor.white, "inputColor1": CIColor.black])!.outputImage!.cropped(to: CGRect(x: -100, y: -100, width: 200, height: 200))
        return list.reduce(CIImage(color: .black).cropped(to: page)) { image, one in
            let place = CGAffineTransform(translationX: page.minX + one.at.x, y: page.minY + one.at.y).rotated(by: one.turn).scaledBy(x: one.size.width / 200, y: one.size.height / 200)
            return dot.transformed(by: place).composited(over: CIImage(color: .black)).applyingFilter("CIMaximumCompositing", parameters: ["inputBackgroundImage": image]).cropped(to: page)
        }
    }

    /// Apple's cut-out tool gives a clean edge on an open sky. Between bare branches it gives up, and there going by brightness works better.
    private static func findSky(_ cg: CGImage, _ picture: CIImage, _ context: CIContext, how: (String) -> Void) async throws -> CIImage? {
        // Is there one at all? White walls and snow look much like a sky.
        let seen = try await FaceModels.onCPU(ClassifyImageRequest()).perform(on: cg), chance = seen.filter { ["sky", "outdoor"].contains($0.identifier) }.map(\.confidence).max() ?? 0
        guard chance >= 0.07 else { return nil }
        let w = cg.width, h = cg.height
        var rgba = [Float](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes { context.render(picture, toBitmap: $0.baseAddress!, rowBytes: w * 16, bounds: CGRect(x: picture.extent.minX, y: picture.extent.minY, width: Double(w), height: Double(h)), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)) }
        var rgb = [Float](repeating: 0, count: w * h * 3); for i in 0..<w * h { for c in 0..<3 { rgb[i * 3 + c] = min(max(rgba[i * 4 + c], 0), 1) } }
        var bright = [UInt8](repeating: 0, count: w * h), x: Int32 = 0, y: Int32 = 0, trouble = ""
        guard pano_sky(rgb, Int32(w), Int32(h), &bright, &x, &y) == PANO_OK else { return nil }
        let middle = NormalizedPoint(x: (Double(x) + 0.5) / Double(w), y: 1 - (Double(y) + 0.5) / Double(h))
        let one: PixelBufferObservation?; do { one = try await FaceModels.onCPU(GenerateIterativeSegmentationRequest(seedPoint: middle)).perform(on: cg) } catch let stop as CancellationError { throw stop } catch { one = nil; trouble = ", no outline: \(String(describing: error).prefix(90))" }
        if let mask = one, mask.confidence >= 0.97, let image = try? mask.cgImage { how("outline"); return CIImage(cgImage: image, options: [.colorSpace: NSNull()]) }
        guard bright.reduce(0, { $0 + Int($1) }) > w * h * 255 / 200 else { return nil }          // next to nothing
        let guess = CIImage(bitmapData: Data(bright), bytesPerRow: w, size: CGSize(width: w, height: h), format: .L8, colorSpace: nil)
        // Under heavy clouds the bright part is only a patch of blue. Then it starts from the whole top, and what it finds has to hold that patch.
        if let mask = try? await FaceModels.onCPU(GenerateIterativeSegmentationRequest(seedBox: NormalizedRect(x: 0, y: 0.6, width: 1, height: 0.4))).perform(on: cg), mask.confidence >= 0.9, let image = try? mask.cgImage {
            let top = CIImage(cgImage: image, options: [.colorSpace: NSNull()]), page = guess.extent, both = guess.applyingFilter("CIDarkenBlendMode", parameters: ["inputBackgroundImage": top.transformed(by: .init(scaleX: page.width / top.extent.width, y: page.height / top.extent.height))]).cropped(to: page)
            if let shared = context.createCGImage(both, from: page), let all = context.createCGImage(guess, from: page), share(of: shared) > 0.6 * share(of: all) { how("outline from the top"); return top }
        }
        how("brightness\(trouble)"); return guess
    }
    private static func share(of mask: CGImage) -> Double {
        let side = 64; var dots = [UInt8](repeating: 0, count: side * side)
        guard let page = CGContext(data: &dots, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        page.draw(mask, in: CGRect(x: 0, y: 0, width: side, height: side)); return Double(dots.reduce(0) { $0 + Int($1) }) / Double(side * side * 255)
    }

    /// How far to turn it to make it level, clockwise. Nil when nothing in it shows what's level.
    static func tilt(of picture: CIImage, context: CIContext) async -> Double? {
        let small = PhotoFile.shrink(picture, to: 1200), w = Int(small.extent.width), h = Int(small.extent.height)
        var gray = [UInt8](repeating: 0, count: w * h)
        gray.withUnsafeMutableBytes { context.render(small, toBitmap: $0.baseAddress!, rowBytes: w, bounds: CGRect(x: small.extent.minX, y: small.extent.minY, width: Double(w), height: Double(h)), format: .L8, colorSpace: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)) }
        var degrees = 0.0, strength = 0.0
        if pano_tilt(gray, Int32(w), Int32(h), &degrees, &strength) == PANO_OK, strength >= 0.05 { return -degrees }
        guard let cg = context.createCGImage(small, from: small.extent.integral), let horizon = try? await FaceModels.onCPU(DetectHorizonRequest()).perform(on: cg) else { return nil }
        return horizon.angle.converted(to: .degrees).value
    }
}

/// A turn, clockwise: whole quarters, the rest of it, and the size of the largest piece of the same shape without empty corners.
struct Swing {
    let quarters: Int, rest: Double, size: CGSize, from: CGSize
    init(_ degrees: Double, _ from: CGSize) {
        let whole = (degrees / 90).rounded(), left = degrees - whole * 90; quarters = Int(whole); rest = abs(left) > 0.04 ? left : 0; self.from = from
        let isOnItsSide = Int(whole) % 2 != 0, w = isOnItsSide ? from.height : from.width, h = isOnItsSide ? from.width : from.height
        guard rest != 0 else { size = CGSize(width: w, height: h); return }
        let a = abs(rest) * .pi / 180, fits = min(w / (w * cos(a) + h * sin(a)), h / (w * sin(a) + h * cos(a)))
        size = CGSize(width: (w * fits / 2).rounded(.down) * 2 - 2, height: (h * fits / 2).rounded(.down) * 2 - 2)
    }
    /// Where things go, in shares from the bottom left.
    var path: CGAffineTransform {
        CGAffineTransform(translationX: -0.5, y: -0.5).concatenating(.init(scaleX: from.width, y: from.height)).concatenating(.init(rotationAngle: -(Double(quarters) * 90 + rest) * .pi / 180))
            .concatenating(.init(scaleX: 1 / size.width, y: 1 / size.height)).concatenating(.init(translationX: 0.5, y: 0.5))
    }
}
extension CGAffineTransform {
    /// Where things go when it's cropped to this window, or mirrored. In shares from the bottom left.
    static func into(_ window: CGRect) -> CGAffineTransform { CGAffineTransform(translationX: -window.minX, y: -window.minY).concatenating(.init(scaleX: 1 / window.width, y: 1 / window.height)) }
    static let mirror = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 1, ty: 0)
}
extension Scene {
    /// A crop keeps at least 1,400 pixels along its long side, or a third of a small photo.
    static func least(of photo: URL) -> Double { let size = PhotoFile.size(photo), long = max(size.width, size.height); return long > 0 ? min(max(1400 / long, 0.1), 0.35) : 0.1 }
}
extension CGRect { static let unit = CGRect(x: 0, y: 0, width: 1, height: 1) }

extension CIImage {
    func mirrored() -> CIImage { let e = extent; return transformed(by: CGAffineTransform(translationX: e.minX + e.maxX, y: 0).scaledBy(x: -1, y: 1)).settingProperties(properties) }
    /// `window` is in shares of the picture, from its bottom left. Whole, even pixels.
    func cropped(toShare window: CGRect) -> CIImage {
        func even(_ x: Double) -> Double { (x / 2).rounded() * 2 }
        let e = extent, box = CGRect(x: e.minX + (window.minX * e.width).rounded(), y: e.minY + (window.minY * e.height).rounded(), width: even(window.width * e.width), height: even(window.height * e.height)).intersection(e)
        return cropped(to: box).transformed(by: .init(translationX: -box.minX, y: -box.minY)).settingProperties(properties)
    }
    /// Turned clockwise, and cut to the largest piece of the same shape without empty corners.
    func turned(_ degrees: Double) -> CIImage {
        let e = extent, swing = Swing(degrees, e.size), quarters = swing.quarters, rest = swing.rest, size = swing.size
        func home(_ image: CIImage) -> CIImage { image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY)) }
        let sides: [CGImagePropertyOrientation] = [.up, .right, .down, .left], upright = home(quarters == 0 ? self : oriented(sides[((quarters % 4) + 4) % 4]))
        guard rest != 0 else { return upright }
        let w = upright.extent.width, h = upright.extent.height
        let turn = CGAffineTransform(translationX: w / 2, y: h / 2).rotated(by: -rest * .pi / 180).translatedBy(x: -w / 2, y: -h / 2)
        let box = CGRect(x: ((w - size.width) / 2).rounded(), y: ((h - size.height) / 2).rounded(), width: size.width, height: size.height)
        return home(upright.clampedToExtent().samplingLinear().transformed(by: turn).cropped(to: box)).settingProperties(e.isEmpty ? [:] : properties)
    }
}

/// Turns the knobs, all in one pass, and before a film look goes on: what's blue is only known while there's still color.
enum Tuning {
    /// `isLight` is the raw as plain light, where highlights go above 1. Otherwise it's a picture as you see it, which ends at white.
    static func apply(_ tweaks: [Tweak], to image: CIImage, isLight: Bool, scene: Scene) throws -> CIImage {
        let useful = tweaks.filter { switch $0.part { case .sky, .ground: scene.sky != nil; case .people, .background: scene.people != nil; case .face: scene.face != nil; case .eyes: scene.eyes != nil; default: true } }
        let white = isLight ? FilmLook.white() : 1, balance = scene.gray.flatMap { gains(for: image, $0.box, white, $0.context) }
        return useful.isEmpty && balance == nil ? image : try run(useful, image, white, isToning: false, scene, balance ?? .one)
    }
    /// How much of each color it takes to make gray things gray, without making them lighter or darker. Nil when there's nothing to go by.
    static func gains(for image: CIImage, _ box: CGRect?, _ white: Double, _ context: CIContext) -> SIMD3<Float>? {
        let small = PhotoFile.shrink(image, to: 400).cropped(toShare: box.map { $0.insetBy(dx: $0.width * 0.2, dy: $0.height * 0.2) } ?? .unit), w = Int(small.extent.width), h = Int(small.extent.height)
        guard w > 0, h > 0 else { return nil }
        var dots = [SIMD4<Float>](repeating: .zero, count: w * h); let seen = SIMD3<Float>(0.2627, 0.6780, 0.0593)
        dots.withUnsafeMutableBytes { context.render(small, toBitmap: $0.baseAddress!, rowBytes: w * 16, bounds: small.extent, format: .RGBAf, colorSpace: FilmLook.linear2020) }
        // Blown out, it's white whatever the light was. Nearly black, it's noise.
        let useful = dots.map { SIMD3($0.x, $0.y, $0.z) / Float(white) }.filter { $0.max() < 0.97 && $0.min() > 0 && ($0 * seen).sum() > 0.01 }
        var gain = SIMD3<Float>.one
        for _ in 0..<(box == nil ? 8 : 1) {
            let gray = box != nil ? useful : useful.filter { let c = $0 * gain; return c.max() / c.min() < 1.35 }
            guard gray.count >= max(4, box == nil ? useful.count / 50 : 1) else { return nil }
            // Each counts the same, dark or light.
            let sum = gray.reduce(SIMD3<Float>.zero) { $0 + $1 / max(($1 * seen).sum(), 1e-4) }, y = (sum * seen).sum(); gain = SIMD3(repeating: y) / sum
        }
        gain = gain.clamped(lowerBound: .init(repeating: 0.4), upperBound: .init(repeating: 2.5)); return gain / (gain * seen).sum()
    }
    /// Warmer or cooler in black and white: a tint, as printing paper has. It goes on after the film, and leaves black and white alone.
    static func tone(_ tweaks: [Tweak], _ image: CIImage, _ scene: Scene = Scene()) throws -> CIImage { tweaks.isEmpty ? image : try run(tweaks, image, 1, isToning: true, scene) }

    private static func run(_ tweaks: [Tweak], _ image: CIImage, _ white: Double, isToning: Bool, _ scene: Scene, _ balance: SIMD3<Float> = .one) throws -> CIImage {
        try FilmGPU.check(["tune"], source: TuneStage.source)
        let e = image.extent, long = max(e.width, e.height)
        guard let light = image.matchedFromWorkingSpace(to: FilmLook.linear2020) else { throw FilmError.graphics("colour conversion failed") }
        // Which color or tone a dot belongs to is judged a little out of focus, or noise would speckle.
        let soft = light.clampedToExtent().applyingGaussianBlur(sigma: max(long / 1500, 0.8)).cropped(to: e)
        let settings: [Float] = tweaks.flatMap { t -> [Float] in [Float(Tweak.Knob.allCases.firstIndex(of: t.knob)!), Float(Tweak.Part.allCases.firstIndex(of: t.part)!), Float(t.amount) / 100, Float((scene.things.firstIndex { $0.spot == t.spot } ?? -1) + 1)] + (t.spot.map { [Float($0.x + $0.width / 2), Float($0.y + $0.height / 2), Float($0.width / 2), Float($0.height / 2)] } ?? [0.5, 0.5, 0.5, 0.5]) }
        let done = try TuneStage.apply(withExtent: e, inputs: [light, soft, fitted(scene.sky, to: image), folk(scene, image), three(scene.things.map(\.mask), image)], arguments: [
            "tweaks": Grain.data(settings), "count": tweaks.count, "white": white, "toning": isToning, "page": CIVector(cgRect: e), "balance": CIVector(x: Double(balance.x), y: Double(balance.y), z: Double(balance.z))])
        guard let back = done.matchedToWorkingSpace(from: FilmLook.linear2020) else { throw FilmError.graphics("colour conversion failed") }
        return back.settingProperties(image.properties)
    }
    /// People in red, faces in green, eyes in blue: one picture to read instead of three.
    private static func folk(_ scene: Scene, _ image: CIImage) -> CIImage { three([scene.people, scene.face, scene.eyes], image) }
    private static func three(_ masks: [CIImage?], _ image: CIImage) -> CIImage {
        func only(_ mask: CIImage, _ i: Int) -> CIImage { fitted(mask, to: image).applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: i == 0 ? 1 : 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: i == 1 ? 1 : 0, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: i == 2 ? 1 : 0, y: 0, z: 0, w: 0)]) }
        return masks.enumerated().compactMap { i, mask in mask.map { only($0, i) } }.reduce(fitted(nil, to: image)) { $1.applyingFilter("CIMaximumCompositing", parameters: ["inputBackgroundImage": $0]) }.cropped(to: image.extent)
    }
    /// A small mask at the picture's size, its edge drawn along the picture's own.
    private static func fitted(_ mask: CIImage?, to image: CIImage) -> CIImage {
        let e = image.extent
        guard let mask else { return CIImage(color: .black).cropped(to: e) }
        let home = mask.transformed(by: .init(translationX: -mask.extent.minX, y: -mask.extent.minY))
        let fine = image.applyingFilter("CIEdgePreserveUpsampleFilter", parameters: ["inputSmallImage": home, "inputSpatialSigma": 3, "inputLumaSigma": 0.15])
        return fine.cropped(to: e).composited(over: home.clampedToExtent().transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY).scaledBy(x: e.width / home.extent.width, y: e.height / home.extent.height)).cropped(to: e))
    }
}

final class TuneStage: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class func process(with inputs: [any CIImageProcessorInput]?, arguments: [String: Any]?, output: any CIImageProcessorOutput) throws {
        guard let tweaks = arguments?["tweaks"] as? Data, let count = arguments?["count"] as? Int, let white = arguments?["white"] as? Double, let toning = arguments?["toning"] as? Bool, let page = (arguments?["page"] as? CIVector)?.cgRectValue, let balance = arguments?["balance"] as? CIVector else { throw FilmError.graphics("missing settings") }
        try FilmGPU.run("tune", source: source, inputs: inputs ?? [], output: output) { encoder in
            var facts = SIMD4<Float>(Float(white), Float(count), toning ? 1 : 0, 0)
            encoder.setBytes(&facts, length: 16, index: 9)
            tweaks.withUnsafeBytes { if $0.count > 0 { encoder.setBytes($0.baseAddress!, length: $0.count, index: 10) } else { var none = SIMD4<Float>.zero; encoder.setBytes(&none, length: 16, index: 10) } }
            // Where this tile is on the page. Core Image counts up from the bottom, textures count down from the top.
            var place = SIMD4<Float>(Float(output.region.minX - page.minX), Float(output.region.maxY - page.minY), Float(page.width), Float(page.height)), gains = SIMD4<Float>(Float(balance.x), Float(balance.y), Float(balance.z), 0)
            encoder.setBytes(&place, length: 16, index: 11); encoder.setBytes(&gains, length: 16, index: 12)
        }
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    constant float3x3 rec2020to709 = float3x3(float3(1.6604910021f, -0.1245504745f, -0.0181507634f), float3(-0.5876411388f, 1.1328998971f, -0.1005788980f), float3(-0.0728498633f, -0.0083494226f, 1.1187296614f));
    constant float3 seen = float3(0.2627f, 0.6780f, 0.0593f);

    static float3 oklab(float3 c) {
        float3 v = max(rec2020to709 * c, 0.0f);
        float3 m = pow(float3(dot(v, float3(0.4122214708f, 0.5363325363f, 0.0514459929f)), dot(v, float3(0.2119034982f, 0.6806995451f, 0.1073969566f)), dot(v, float3(0.0883024619f, 0.2817188376f, 0.6299787005f))), 1.0f / 3);
        return float3(dot(m, float3(0.2104542553f, 0.7936177850f, -0.0040720468f)), dot(m, float3(1.9779984951f, -2.4285922050f, 0.4505937099f)), dot(m, float3(0.0259040371f, 0.7827717662f, -0.8086757660f)));
    }
    static float near(float hue, float at, float wide) { float away = abs(hue - at); away = min(away, 360 - away); return away < wide ? 0.5f + 0.5f * cos(M_PI_F * away / wide) : 0; }
    // 0 inside the oval, 1 well outside it, and a soft edge between, as from a piece of card held above the paper.
    static float outside(float2 at, float4 oval, float grow, float reach) {
        float2 v = abs(at - oval.xy), inner = max(oval.zw, 0.01f) * 1.1f, outer = inner * grow + reach;
        float a = length(v / inner), b = length(v / outer);
        return a <= 1 ? 0.0f : b >= 1 ? 1.0f : smoothstep(0.0f, 1.0f, (a - 1) / (a - b));
    }
    static float share(int part, float hue, float strong, float stops, float sky, float3 folk, float2 at, float4 oval, float thing) {
        switch (part) {                              // in the order of Tweak.Part
            case 0: return 1;
            case 1: return sky;
            case 2: return 1 - sky;
            case 3: return folk.r;
            case 4: return 1 - smoothstep(-3.5f, -0.3f, stops);
            case 5: return smoothstep(0.0f, 2.2f, stops);
            case 6: return strong * near(hue, 22, 42);
            case 7: return strong * near(hue, 60, 32);
            case 8: return strong * near(hue, 102, 38);
            case 9: return strong * min(1.0f, 1.3f * near(hue, 145, 52));
            case 10: return strong * min(1.0f, 1.4f * near(hue, 245, 72));
            case 11: return strong * near(hue, 315, 45);
            case 12: return folk.g;
            case 13: return folk.b;
            case 14: return 1 - folk.r;
            case 15: return thing >= 0 ? thing : 1 - outside(at, oval, 1.3f, 0.06f);          // along its outline if that's known, or else a soft oval
            default: return outside(at, oval, 1.2f, 0.3f) * (1 - max(thing, 0.0f));
        }
    }

    kernel void tune(texture2d<float, access::write> out [[texture(0)]], texture2d<float, access::read> in [[texture(1)]], texture2d<float, access::read> soft [[texture(2)]],
                     texture2d<float, access::read> skies [[texture(3)]], texture2d<float, access::read> folks [[texture(4)]], texture2d<float, access::read> things [[texture(5)]],
                     constant int2 &s1 [[buffer(1)]], constant int2 &s2 [[buffer(2)]], constant int2 &s3 [[buffer(3)]], constant int2 &s4 [[buffer(4)]], constant int2 &s5 [[buffer(5)]],
                     constant float4 &facts [[buffer(9)]], constant float4 *tweaks [[buffer(10)]], constant float4 &place [[buffer(11)]], constant float4 &balance [[buffer(12)]], uint2 p [[thread_position_in_grid]]) {
        if (p.x >= out.get_width() || p.y >= out.get_height()) return;
        int2 q = int2(p); float4 c = in.read(uint2(q + s1)); float white = facts.x; bool isLight = white > 1, toning = facts.z > 0;
        float3 x = max(c.rgb, 0.0f), about = max(soft.read(uint2(q + s2)).rgb, 0.0f);
        // A cast is taken out of the light first. What's blown out has no color to correct.
        float full = min(x.r, min(x.g, x.b)) / white, keep = smoothstep(0.85f, 1.0f, full); x *= mix(balance.rgb, float3(1), keep); about *= balance.rgb;
        float2 at = float2(place.x + p.x + 0.5f, place.y - p.y - 0.5f) / place.zw;
        float sky = saturate(skies.read(uint2(q + s3)).r); float3 folk = saturate(folks.read(uint2(q + s4)).rgb), thing = saturate(things.read(uint2(q + s5)).rgb);
        float3 lab = oklab(about / white); float hue = atan2(lab.z, lab.y) * 180 / M_PI_F; if (hue < 0) hue += 360;
        float strong = smoothstep(0.03f, 0.11f, length(lab.yz) / max(lab.x, 0.08f)), stops = log2(max(dot(about, seen), 1e-6f) / 0.18f);

        float ev = 0, deep = 0, contrast = 0, warmth = 0, color = 0; float3 lamps = 0;
        for (int i = 0; i < int(facts.y); i++) {
            float4 t = tweaks[2 * i]; int part = int(t.y); float a = t.z * share(part, hue, strong, stops, sky, folk, at, tweaks[2 * i + 1], t.w > 0 ? thing[int(t.w) - 1] : -1.0f);
            switch (int(t.x)) {
                case 0:
                    // A sky gets deeper, not just darker: blue goes further than cloud, as with a polarizer.
                    if (part == 1 && a < 0) { deep -= 1.8f * a; ev += 0.9f * a; } else ev += a * (part >= 6 && part <= 11 ? 3.0f : 2.0f);
                    break;
                case 1: contrast += a; break;
                case 2: warmth += a; break;
                case 3: color += a; break;
                default: lamps[int(t.x) - 4] += a;
            }
        }
        if (warmth != 0) {
            float before = dot(x, seen), t = 0.6f * warmth; if (toning) t *= 1 - smoothstep(0.35f, 1.0f, before);
            x *= float3(exp2(t), exp2(0.12f * t), exp2(-t)); x *= before / max(dot(x, seen), 1e-6f);
        }
        // Red, green and blue as an enlarger's lamps: gray stays as light as it was, and white stays white.
        if (any(lamps != 0)) { float3 g = exp2(0.6f * lamps); g /= dot(g, seen); x *= mix(g, float3(1), keep); }
        if (deep > 0) { float top = isLight ? 1.2f : 1.0f; x = select(x, top * pow(max(x / top, 1e-6f), 1 + 0.45f * deep), x < top); }
        if (ev != 0) { float g = exp2(ev); float3 k = max(1 + min(x / white, 1.0f) * (g - 1), 1e-3f); x *= g / (g > 1 ? k : sqrt(k)); }          // white stays white
        if (contrast != 0) {
            float y = max(dot(x, seen), 1e-6f), gain;
            if (isLight) { float s = log2(y / 0.18f); gain = exp2(0.8f * contrast * s * exp(-s * s / 25)); }
            else { float v = pow(min(y, 1.0f), 1 / 2.2f), w = max(v + 1.3f * contrast * (v * v * (3 - 2 * v) - v), 0.0f); gain = pow(w / max(v, 1e-4f), 2.2f); }
            x *= gain;
        }
        if (color != 0) { float y = dot(x, seen); color = clamp(color, -1.0f, 1.5f); x = max(y + (x - y) * (color > 0 ? 1 + 1.2f * color * (1 - 0.45f * strong) : 1 + color), 0.0f); }
        out.write(float4(x, c.a), p);
    }
    """
}
