import CoreImage
import Foundation
import ImageIO
import CoreML
import Vision

/// What the closed-eye check found in one photo.
public struct EyeReport: Sendable, Hashable, Codable {
    public enum State: String, Sendable, Hashable, Codable { case open, closed, unsure }

    public struct Face: Sendable, Hashable, Codable {
        /// Fractions of the upright picture, measured from the TOP LEFT.
        public var box: CGRect
        public var state: State
        /// Apple's face capture quality, 0 to 1. Only meaningful when comparing shots of the same person.
        public var quality: Float?
        /// Eye height over eye width, averaged over both eyes.
        public var openness: Double?

        public init(box: CGRect, state: State, quality: Float? = nil, openness: Double? = nil) {
            self.box = box; self.state = state; self.quality = quality; self.openness = openness
        }
    }

    /// Biggest first. Small faces in the background are left out.
    public var faces: [Face]
    /// How crisp the faces are, 0 to 1.
    public var sharpness: Double

    public init(faces: [Face], sharpness: Double = 0) { self.faces = faces; self.sharpness = sharpness }

    public var someoneBlinked: Bool { faces.contains { $0.state == .closed } }

    /// Higher is better, for ranking a burst: everyone's eyes open (1 to 2), then no face found (0 to 1),
    /// then closed eyes (below 0, lower for each person). Within a band, face quality counts most, then sharpness.
    public var score: Double {
        let crisp = min(max(sharpness, 0), 1)
        guard !faces.isEmpty else { return 0.99 * crisp }
        let known = faces.compactMap(\.quality).map(Double.init)
        let quality = known.isEmpty ? 0.5 : min(max(known.reduce(0, +) / Double(known.count), 0), 1)
        let closed = faces.count { $0.state == .closed }, unsure = faces.count { $0.state == .unsure }
        let detail = 0.7 * quality + 0.2 * crisp + 0.09 * (1 - Double(unsure) / Double(faces.count))   // always below 1
        return closed == 0 ? 1 + detail : detail - Double(closed)
    }
}

/// Finds closed eyes with Apple's Vision and Core Image, on the device. No language model sees the picture.
///
/// Core Image's blink detector decides, looking at each face twice (the second time mirrored and smaller). Both looks
/// must say closed. Vision's eyelid outline can only overrule that, because on its own it's a poor judge: it often
/// draws open lids on shut eyes and narrow ones on people who laugh. Anything doubtful is `unsure`, never `closed`.
public struct EyeChecker: Sendable {
    private let context: CIContext

    public init() { context = CIContext(options: [.cacheIntermediates: false]) }

    public func check(_ url: URL) async throws -> EyeReport {
        let photo = try EyePhoto(url)
        let found = try await FaceModels.rectangles().perform(on: photo.small).filter { $0.confidence >= EyeRules.minConfidence }
        let main = EyeRules.mainFaces(found.map(\.boundingBox.cgRect), in: photo.size).map { found[$0] }
        guard !main.isEmpty else { return EyeReport(faces: []) }

        var ask = DetectFaceCaptureQualityRequest()
        ask.inputFaceObservations = main
        let quality: [FaceObservation] = (try? await ask.perform(on: photo.small)) ?? []

        let full = try photo.full()
        var faces: [EyeReport.Face] = [], crispness: [Double] = []
        for (i, face) in main.enumerated() {
            let b = face.boundingBox.cgRect
            var reading = EyeReading(faceWidth: b.width * photo.size.width, yaw: face.yaw.converted(to: .degrees).value, pitch: face.pitch.converted(to: .degrees).value)
            if let crop = crop(full, box: b, roll: face.roll.converted(to: .radians).value) {
                await read(crop, into: &reading)
                crispness.append(Self.sharpness(crop))
            }
            faces.append(.init(box: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height), state: EyeRules.decide(reading),
                               quality: i < quality.count ? quality[i].captureQuality?.score : nil, openness: reading.openness))
        }
        return EyeReport(faces: faces, sharpness: crispness.isEmpty ? 0 : crispness.reduce(0, +) / Double(crispness.count))
    }

    /// Best first. A frame that can't be opened is left out; if none can, the first error is thrown.
    public func best(of frames: [Frame]) async throws -> [(frame: Frame, report: EyeReport)] {
        var done: [(frame: Frame, report: EyeReport)] = [], failure: (any Error)?
        for frame in frames {
            try Task.checkCancellation()
            do {
                guard let url = frame.finished else { throw DarkroomError.noPicture(frame.name) }
                done.append((frame, try await check(url)))
            } catch let error as CancellationError { throw error } catch { failure = failure ?? error }
        }
        if done.isEmpty, let failure { throw failure }
        return Self.ranked(done)
    }

    /// Ties keep the order they were shot in.
    static func ranked(_ list: [(frame: Frame, report: EyeReport)]) -> [(frame: Frame, report: EyeReport)] {
        list.enumerated().sorted { ($1.element.report.score, $0.offset) < ($0.element.report.score, $1.offset) }.map(\.element)
    }

    // MARK: One face

    /// A square around the face, turned so the eyes are level, at most `EyeRules.cropSide` pixels wide.
    private func crop(_ full: CIImage, box: CGRect, roll: Double) -> CGImage? {
        let e = full.extent
        let side = max(box.width * e.width, box.height * e.height) * EyeRules.cropPadding, scale = min(EyeRules.cropSide / side, 1)
        let turn = CGAffineTransform(translationX: -(e.minX + box.midX * e.width), y: -(e.minY + box.midY * e.height))
            .concatenating(.init(rotationAngle: roll)).concatenating(.init(scaleX: scale, y: scale))
        let half = (side * scale / 2).rounded(.down)
        guard half >= 16 else { return nil }
        return context.createCGImage(full.clampedToExtent().transformed(by: turn, highQualityDownsample: true),
                                     from: CGRect(x: -half, y: -half, width: half * 2, height: half * 2), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    private func read(_ crop: CGImage, into reading: inout EyeReading) async {
        let size = CGSize(width: crop.width, height: crop.height)
        // The crop is centred on the face we want; a neighbour may show at the edge.
        func offCentre(_ r: CGRect) -> Double { hypot(r.midX - 0.5, r.midY - 0.5) }
        let marked: [FaceObservation] = (try? await FaceModels.landmarks().perform(on: crop)) ?? []
        if let face = marked.min(by: { offCentre($0.boundingBox.cgRect) < offCentre($1.boundingBox.cgRect) }), offCentre(face.boundingBox.cgRect) < 0.2, let marks = face.landmarks {
            reading.left = EyeRules.openness(marks.leftEye.pointsInImageCoordinates(size))
            reading.right = EyeRules.openness(marks.rightEye.pointsInImageCoordinates(size))
        }
        // Making the detector is cheap, and it can't be shared between tasks.
        guard let detector = CIDetector(ofType: CIDetectorTypeFace, context: context, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return }
        let picture = CIImage(cgImage: crop)
        let mirrored = picture.transformed(by: .init(translationX: -size.width, y: 0).concatenating(.init(scaleX: -0.5, y: 0.5)), highQualityDownsample: true)
        reading.looks = [picture, mirrored].map { Self.eyesShut(in: $0, detector) }
    }

    /// True when Core Image says both eyes are closed, nil when it can't find the face in the middle.
    private static func eyesShut(in picture: CIImage, _ detector: CIDetector) -> Bool? {
        let faces = detector.features(in: picture, options: [CIDetectorEyeBlink: true]).compactMap { $0 as? CIFaceFeature }
        let middle = CGPoint(x: picture.extent.midX, y: picture.extent.midY)
        guard let face = faces.filter({ $0.bounds.contains(middle) }).max(by: { $0.bounds.width < $1.bounds.width }) else { return nil }
        return face.leftEyeClosed && face.rightEyeClosed
    }

    /// Fine detail against overall contrast on the face itself, at a fixed size so frames of a burst compare fairly.
    static func sharpness(_ crop: CGImage) -> Double {
        let n = 256
        var p = [UInt8](repeating: 0, count: n * n)
        let drawn = p.withUnsafeMutableBytes { bytes -> Bool in
            guard let c = CGContext(data: bytes.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .high
            let wide = Double(n) * EyeRules.cropPadding, edge = (Double(n) - wide) / 2
            c.draw(crop, in: CGRect(x: edge, y: edge, width: wide, height: wide))
            return true
        }
        guard drawn else { return 0 }
        var sum = 0.0, squares = 0.0, detail = 0.0
        for y in 1..<(n - 1) {
            for x in 1..<(n - 1) {
                let i = y * n + x, v = Double(p[i])
                sum += v; squares += v * v
                let lap = 4 * v - Double(p[i - 1]) - Double(p[i + 1]) - Double(p[i - n]) - Double(p[i + n])
                detail += lap * lap
            }
        }
        let count = Double((n - 2) * (n - 2)), variance = squares / count - (sum / count) * (sum / count)
        guard variance > 1 else { return 0 }
        let ratio = detail / count / variance
        return ratio / (ratio + 0.05)
    }
}

/// Apple's newest face models. The simulator doesn't have them, so there it uses the previous ones on the plain processor.
/// It gets eyelids wrong even so: the same crop the Mac reads as 0.15 open comes out as 0.73. Don't judge the eye check there.
enum FaceModels {
    #if targetEnvironment(simulator)
    static func rectangles() -> DetectFaceRectanglesRequest { onCPU(.init(.revision3)) }
    static func landmarks() -> DetectFaceLandmarksRequest { onCPU(.init(.revision3)) }
    #else
    static func rectangles() -> DetectFaceRectanglesRequest { .init(.revision4) }
    static func landmarks() -> DetectFaceLandmarksRequest { .init(.revision4) }
    #endif

    /// Changes nothing on a real device.
    static func onCPU<R: ImageProcessingRequest>(_ request: R) -> R {
        #if targetEnvironment(simulator)
        var request = request
        for (stage, devices) in request.supportedComputeStageDevices {
            if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) { request.setComputeDevice(cpu, for: stage) }
        }
        #endif
        return request
    }
}

/// What was measured on one face.
struct EyeReading: Sendable {
    var faceWidth: Double          // pixels in the full-size photo
    var yaw = 0.0, pitch = 0.0     // degrees; pitch is positive when the face points down
    var left: Double?, right: Double?
    /// What the blink detector said each time it looked; nil when it didn't find the face.
    var looks: [Bool?] = []

    var openness: Double? {
        guard let left, let right else { return nil }
        return (left + right) / 2
    }
}

/// The geometry and the thresholds, kept apart from Vision so they can be tested with made-up numbers.
enum EyeRules {
    static let minConfidence: Float = 0.5
    /// A face counts when it is at least this wide compared with the biggest one...
    static let minShareOfBiggest = 0.4
    /// ...and has enough pixels to see an eyelid. Smaller faces are reported as `unsure`.
    static let minFaceWidth = 80.0
    static let maxYaw = 60.0
    /// Lowered lids look shut when someone looks down, so past this we don't say.
    static let maxPitchDown = 20.0, maxPitchUp = 35.0
    /// Eye height over width: lids this far apart are never called closed.
    static let openAbove = 0.2
    static let cropPadding = 2.4, cropSide = 1024.0

    /// Eye height over eye width along the eye's own axis, so a tilted head or an oblong picture doesn't matter.
    /// Vision gives six points: corner, two on one lid, corner, two on the other lid.
    static func openness(_ p: [CGPoint]) -> Double? {
        guard p.count == 6 else { return nil }
        let dx = p[3].x - p[0].x, dy = p[3].y - p[0].y, width = hypot(dx, dy)
        guard width > 1 else { return nil }
        func height(_ q: CGPoint) -> Double { ((q.y - p[0].y) * dx - (q.x - p[0].x) * dy) / width }
        return (abs(height(p[1]) - height(p[5])) + abs(height(p[2]) - height(p[4]))) / 2 / width
    }

    /// Indexes of the faces that matter, biggest first. `boxes` are fractions of `size`.
    static func mainFaces(_ boxes: [CGRect], in size: CGSize) -> [Int] {
        func width(_ i: Int) -> Double { max(boxes[i].width * size.width, boxes[i].height * size.height) }
        let order = boxes.indices.sorted { width($0) > width($1) }
        guard let first = order.first else { return [] }
        return order.filter { width($0) >= width(first) * minShareOfBiggest }
    }

    static func decide(_ r: EyeReading) -> EyeReport.State {
        guard r.faceWidth >= minFaceWidth, abs(r.yaw) <= maxYaw, r.pitch <= maxPitchDown, r.pitch >= -maxPitchUp else { return .unsure }
        let seen = r.looks.compactMap { $0 }
        if !seen.isEmpty, !seen.contains(true) { return .open }
        guard seen.count >= 2, !seen.contains(false), let openness = r.openness, openness < openAbove else { return .unsure }
        return .closed
    }
}

/// One photo opened two ways: small and fast to find faces, and full size to look closely.
struct EyePhoto {
    static let smallSide = 2048
    let url: URL
    let small: CGImage
    let size: CGSize               // upright, full size

    init(_ url: URL) throws {
        self.url = url
        let name = url.lastPathComponent
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double else { throw DarkroomError.unreadable(name) }
        func thumbnail(always: Bool) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: always, kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: Self.smallSide,
            ] as CFDictionary)
        }
        // A raw file carries a ready-made preview, which is far quicker than developing it. Some files only have a tiny one.
        var image = Self.isRaw(url) ? thumbnail(always: false) : nil
        if image.map({ max($0.width, $0.height) < 1200 }) ?? true { image = thumbnail(always: true) }
        guard let image else { throw DarkroomError.unreadable(name) }
        small = image
        let sideways = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        size = sideways ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    static func isRaw(_ url: URL) -> Bool { url.pathExtension.uppercased() == "ARW" }

    /// Upright. Nothing is decoded until a crop is drawn.
    func full() throws -> CIImage { try PhotoFile.open(url) }
}
