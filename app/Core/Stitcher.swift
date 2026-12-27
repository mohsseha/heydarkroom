import CoreImage
import Foundation
import ImageIO
import Metal
import PanoGeometry
import simd

/// Joins overlapping photos, taken by turning the camera on the spot, into one wide picture.
/// OpenCV only works out how the camera turned, from small copies. Every pixel of the result is ours, in 16-bit float.
public struct Stitcher: Sendable {
    public struct Input: Sendable {
        public var image: CIImage              // upright, any size
        public var focalLength35mm: Double?
        /// How bright blown-out white is, as plain light. Left out, it is 1 for finished photos, and
        /// `FilmLook.white()` once any photo goes well above 1, as `FilmLook.linear(raw:)` does.
        public var white: Double?
        public init(image: CIImage, focalLength35mm: Double? = nil, white: Double? = nil) { self.image = image; self.focalLength35mm = focalLength35mm; self.white = white }
        /// How sharp each part of the original is, to compare the photos with each other.
        var detail: DetailMap?
    }

    public struct Result: Sendable {
        public var image: CIImage              // the largest rectangle with no empty corners
        public var warnings: [String]
        public var quality: Double             // 0...1, how well the photos agree along the joins
        var looks: [PairLook] = []
    }

    public enum Failure: LocalizedError, Equatable {
        case count(Int), unreadable, tooPlain, noOverlap, noFit, tooWide, badJoin, noRoom, noGraphics
        public var errorDescription: String? {
            switch self {
            case .count(let n): "Stitching needs 2 to \(Stitcher.most) photos, not \(n)."
            case .unreadable: "One of the photos couldn't be opened."
            case .tooPlain: "Too blurry or plain to line up."
            case .noOverlap: "They don't overlap enough. A third works well."
            case .noFit: "They don't fit together."
            case .tooWide: "Too wide for one picture."
            case .badJoin: "They don't line up. Something moved, or the camera did."
            case .noRoom: "The phone is too full to join these."
            case .noGraphics: "Stitching needs the graphics chip, and it isn't available."
            }
        }
    }

    public init() {}
    /// Only two or three photos are open at a time, so this is about patience, not memory.
    public static let most = 24
    /// For finding out why a set won't join: STITCH_NUMBERS=1 on the command line.
    static let showsNumbers = ProcessInfo.processInfo.environment["STITCH_NUMBERS"] != nil

    /// How well each pair of photos fits together, from small copies: 0 when they don't show the same place.
    public static func links(_ files: [URL]) async throws -> [[Int]] {
        let edge = 900
        let small: [(pixels: [UInt16], width: Int, height: Int)] = try await withThrowingTaskGroup(of: (Int, [UInt16], Int, Int).self) { group in
            for (i, file) in files.enumerated() { group.addTask {
                let options = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: edge] as [CFString: Any]
                guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { throw Failure.unreadable }
                var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                if max(image?.width ?? 0, image?.height ?? 0) < edge / 2 {          // a stamp-size preview is no use
                    var full = options; full[kCGImageSourceCreateThumbnailFromImageAlways] = true
                    image = CGImageSourceCreateThumbnailAtIndex(source, 0, full as CFDictionary)
                }
                guard let image else { throw Failure.unreadable }
                var pixels = [UInt16](repeating: 0, count: image.width * image.height)
                let drawn = pixels.withUnsafeMutableBytes { buffer in
                    guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 16, bytesPerRow: image.width * 2, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue) else { return false }
                    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)); return true
                }
                guard drawn else { throw Failure.unreadable }
                return (i, pixels, image.width, image.height)
            } }
            var all = [(pixels: [UInt16], width: Int, height: Int)](repeating: ([], 0, 0), count: files.count)
            for try await (i, pixels, w, h) in group { all[i] = (pixels, w, h) }
            return all
        }
        var links = [Int32](repeating: 0, count: files.count * files.count)
        func call(_ i: Int, _ frames: [PanoFrame]) -> Int32 {
            guard i < small.count else { return pano_links(frames, Int32(frames.count), &links) }
            return small[i].pixels.withUnsafeBufferPointer { call(i + 1, frames + [PanoFrame(gray: $0.baseAddress, width: Int32(small[i].width), height: Int32(small[i].height), focal: 0)]) }
        }
        guard Int(call(0, [])) == PANO_OK else { throw Failure.noFit }
        return files.indices.map { i in files.indices.map { Int(links[i * files.count + $0]) } }
    }

    public func stitch(_ inputs: [Input], context: CIContext) async throws -> Result {
        let made = try autoreleasepool { try build(inputs, context: context) }
        return Result(image: try made.file.image(PixelRect(x: 0, y: 0, width: made.file.width, height: made.file.height)), warnings: made.warnings, quality: made.quality, looks: made.looks)
    }

    /// The result with its geometry, so tests can compare it with the truth.
    struct Made { var file: PixelFile, canvas: Canvas, area: PixelRect, frames: [Placed], warnings: [String], quality: Double, report: PanoReport, looks: [PairLook] }

    func build(_ inputs: [Input], context: CIContext) throws -> Made {
        guard (2...Self.most).contains(inputs.count) else { throw Failure.count(inputs.count) }
        let renderer = try StitchRenderer()
        var warnings: [String] = []

        // One photo is opened at a time. Small copies stay in memory, the whole photo in a file if there's room.
        var photos: [Photo] = []
        for input in inputs { try Task.checkCancellation(); photos.append(try autoreleasepool { try open(input, renderer, context) }) }
        // Blown highlights must stay white whatever the exposure fix, so find out where white is.
        let isScene = photos.contains(where: \.isScene)
        let whites = inputs.map { Pixels.coded($0.white ?? (isScene ? FilmLook.white() : 1)) }

        // The quick way does for nearly every set. One it can't join, or joins so badly that it may have to be refused, is done over the thorough way.
        var plan: Plan
        do {
            plan = try self.plan(photos, whites, .quick, renderer)
            if !plan.checked.isGood || plan.checked.share > Self.mostFlawed - 0.05 { plan = try self.plan(photos, whites, .thorough, renderer) }
        } catch is Failure { plan = try self.plan(photos, whites, .thorough, renderer) }
        var canvas = plan.canvas, area = plan.area
        let frames = plan.frames, small = plan.small, layers = plan.layers, checked = plan.checked
        warnings += plan.warnings
        guard checked.isGood else { throw Failure.badJoin }
        if checked.share > 0.09 { warnings.append("Some joins are off. Zoom in.") } else if checked.share > 0.01 { warnings.append("Something moved. Zoom in.") }
        if canvas.shape == .lying { warnings.append("Upright lines curve. Fewer photos keep them straight.") }
        let looks = Self.compare(inputs.map(\.detail), frames, canvas)
        if checked.isUneven, looks.isEmpty { warnings.append("One photo is softer than the rest.") }

        // Saving takes about 12 bytes of real memory per pixel, so a very wide sweep comes out a little smaller.
        let count = Double(area.width * area.height)
        if count > Self.mostPixels {
            canvas = canvas.scaled((Self.mostPixels / count).squareRoot())
            guard let smaller = Self.largestCleanArea(frames, canvas) else { throw Failure.noOverlap }
            area = smaller
            warnings.append("Very wide, so it's saved a little smaller.")
        }
        let short = frames.map { min($0.size.x, $0.size.y) }.min()!
        let bands = min(6, max(3, Int(log2(short / 73).rounded())))
        let file = try StageTimes.stage("blend") { try renderer.blend(frames.indices.map { i in
            .init(open: { try photos[i].open(context) }, place: frames[i], share: layers[i].share(on: small))
        }, canvas: canvas, area: area, small: small, bands: bands) }
        return Made(file: file, canvas: canvas, area: area, frames: frames, warnings: warnings, quality: checked.quality, report: plan.report, looks: looks)
    }

    /// How closely to look when lining photos up and choosing the cuts.
    struct Care {
        var edge: Int32, points: Int32, cut: Double          // the longer side points are looked for on, how many, and the shorter side the cuts are chosen on
        /// Takes a third of the time. On real sets of 4 to 14 photos the joins looked as good, and against made-up photos it is still well within a pixel.
        static let quick = Care(edge: 1000, points: 4000, cut: 240), thorough = Care(edge: Int32(mediumEdge), points: 8000, cut: 320)
    }
    /// Where everything goes, before any full-size work.
    struct Plan { var canvas: Canvas, frames: [Placed], small: Canvas, layers: [SmallLayer], area: PixelRect, checked: JoinCheck, report: PanoReport, warnings: [String] }

    func plan(_ photos: [Photo], _ whites: [Float], _ care: Care, _ renderer: StitchRenderer) throws -> Plan {
        var warnings: [String] = []
        let (cameras, report) = try StageTimes.stage("fit") { try solve(photos, care) }
        try Task.checkCancellation()
        if Self.showsNumbers { print("  fit: rms \(report.rms), weakest link \(report.weakestLink), fewest points \(report.fewestPoints)") }
        var (canvas, frames) = try Self.arrange(photos.map(\.size), cameras)

        // Exposure, then where to cut, on small canvases. The one for exposures is always the same: the blur warnings lean on it.
        let least = photos.map { min($0.size.x, $0.size.y) }.min()!, even = canvas.scaled(min(1, 320 / least)), small = canvas.scaled(min(1, care.cut / least))
        let light = Self.matchLight(try frames.indices.map { try smallLayer(photos[$0], frames[$0], even, renderer, light: false) }, frames, even, whites: whites)
        for i in frames.indices { frames[i].light = light[i]; frames[i].light.white = Pixels.clips(photos[i].little, white: whites[i]) ? whites[i] : 0 }
        if light.contains(where: { max(abs(log2($0.gain.y)), 0) > 1 }) { warnings.append("The exposures differ a lot.") }
        var layers = try frames.indices.map { try smallLayer(photos[$0], frames[$0], small, renderer, light: true) }
        try StageTimes.stage("cut") { try Self.cut(&layers) }

        guard let area = Self.largestCleanArea(frames, canvas) else { throw Failure.noOverlap }
        if Self.showsNumbers { print("  canvas \(canvas.width) x \(canvas.height) \(canvas.shape), clean part \(area.width) x \(area.height)") }
        let checked = try StageTimes.stage("look") { try checkJoins(photos, frames, canvas, area, small, layers, renderer) }
        return Plan(canvas: canvas, frames: frames, small: small, layers: layers, area: area, checked: checked, report: report, warnings: warnings)
    }
}

// MARK: - Opening

extension Stitcher {
    struct Photo {
        let image: CIImage, bounds: CGRect, size: SIMD2<Double>, focal: Double?       // focal in full-size pixels
        let gray: any MTLTexture, grayPixels: [UInt16], colour: any MTLTexture, little: [SIMD4<Float>]
        let isScene: Bool                                 // plain light, with highlights well above 1
        /// The photo as first opened, so it needn't be developed again. A full-size one takes 260 MB of storage (not memory),
        /// so it's only kept while the phone has plenty left for the rest of the work.
        let kept: PixelFile?
        static let small = 12_000_000, spare = 5_000_000_000
        static func isKept(_ file: PixelFile) -> Bool {
            if file.width * file.height <= small { return true }
            let free = try? URL(filePath: NSTemporaryDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            return (free ?? 0) > spare
        }

        func open(_ context: CIContext) throws -> PixelFile { try kept ?? StageTimes.stage("open again") { try Self.open(image, bounds, context) } }

        /// The whole photo at full size, in 16-bit float.
        static func open(_ image: CIImage, _ bounds: CGRect, _ context: CIContext) throws -> PixelFile {
            let file = try PixelFile(width: Int(bounds.width), height: Int(bounds.height)), each = file.width * file.height > small ? (file.height + 7) / 8 : file.height
            // Big ones in eight strips: Core Image then needs far less memory at once. But it starts over for each strip, so not for small ones.
            for top in stride(from: 0, to: file.height, by: each) { try autoreleasepool {
                let rows = min(each, file.height - top)
                let destination = CIRenderDestination(bitmapData: file.at(0, top), width: file.width, height: rows, bytesPerRow: file.rowBytes, format: .RGBAh)
                destination.colorSpace = PixelFile.space
                _ = try context.startTask(toRender: image, from: CGRect(x: bounds.minX, y: bounds.maxY - Double(top + rows), width: bounds.width, height: Double(rows)), to: destination, at: .zero).waitUntilCompleted()
            } }
            context.clearCaches()                          // or it keeps hundreds of MB of finished-with surfaces
            return file
        }
    }
    static let mediumEdge = 1600.0, smallEdge = 750.0, mostPixels = 100e6, mostFlawed = 0.3

    func open(_ input: Input, _ renderer: StitchRenderer, _ context: CIContext) throws -> Photo {
        let e = input.image.extent
        guard !e.isEmpty, !e.isInfinite, e.width >= 64, e.height >= 64 else { throw Failure.unreadable }
        let bounds = CGRect(x: e.minX.rounded(.up), y: e.minY.rounded(.up), width: (e.maxX.rounded(.down) - e.minX.rounded(.up)), height: (e.maxY.rounded(.down) - e.minY.rounded(.up)))
        let file = try StageTimes.stage("open") { try Photo.open(input.image, bounds, context) }
        let long = Double(max(file.width, file.height))
        func copy(_ edge: Double) throws -> (pixels: [SIMD4<Float>], width: Int, height: Int) {
            let s = min(1, edge / long), w = Int((Double(file.width) * s).rounded()), h = Int((Double(file.height) * s).rounded())
            return (try renderer.shrink(file, width: w, height: h), w, h)
        }
        let medium = try copy(Self.mediumEdge)
        let isScene = medium.pixels.contains { max($0.x, $0.y, $0.z) > 1.05 }
        let gray = Pixels.gray(medium.pixels)
        let grayTexture = try renderer.texture(.r16Float, medium.width, medium.height)
        gray.map(Float16.init).withUnsafeBytes { grayTexture.replace(region: MTLRegionMake2D(0, 0, medium.width, medium.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: medium.width * 2) }
        let little = try copy(Self.smallEdge)
        let colour = try renderer.texture(.rgba32Float, little.width, little.height)
        little.pixels.withUnsafeBytes { colour.replace(region: MTLRegionMake2D(0, 0, little.width, little.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: little.width * 16) }
        return Photo(image: input.image, bounds: bounds, size: SIMD2(Double(file.width), Double(file.height)),
                     focal: input.focalLength35mm.flatMap { $0 > 0 ? $0 / 36 * long : nil },
                     gray: grayTexture, grayPixels: gray.map { UInt16(min(max(Pixels.display($0, isScene), 0), 1) * 65535) }, colour: colour, little: little.pixels, isScene: isScene,
                     kept: Photo.isKept(file) ? file : nil)
    }

    struct Camera { var toWorld: simd_double3x3, focal: Double, bend = 0.0 }

    /// How the camera turned between the photos.
    func solve(_ photos: [Photo], _ care: Care) throws -> ([Camera], PanoReport) {
        var cameras = [PanoCamera](repeating: PanoCamera(), count: photos.count), report = PanoReport()
        let known = photos.allSatisfy { $0.focal != nil }
        func call(_ i: Int, _ frames: [PanoFrame]) -> Int32 {
            guard i < photos.count else { return pano_solve(frames, Int32(frames.count), care.edge, care.points, &cameras, &report, { Task.isCancelled }) }
            let p = photos[i]
            return p.grayPixels.withUnsafeBufferPointer {
                call(i + 1, frames + [PanoFrame(gray: $0.baseAddress, width: Int32(p.gray.width), height: Int32(p.gray.height),
                                                focal: known ? p.focal! * Double(p.gray.width) / p.size.x : 0)])
            }
        }
        let status = Int(call(0, []))
        StageTimes.add("points", report.pointSeconds); StageTimes.add("pairs", report.pairSeconds); StageTimes.add("turns", report.turnSeconds)
        switch status {
        case PANO_OK: break
        case PANO_STOPPED: throw CancellationError()
        case PANO_TOO_PLAIN: throw Failure.tooPlain
        case PANO_NOT_CONNECTED: throw report.fewestPoints < 400 ? Failure.tooPlain : Failure.noOverlap
        default: throw Failure.noFit
        }
        return (zip(photos, cameras).map { p, c in
            let r = withUnsafeBytes(of: c.R) { Array($0.bindMemory(to: Double.self)) }
            return Camera(toWorld: simd_double3x3(rows: [SIMD3(r[0], r[1], r[2]), SIMD3(r[3], r[4], r[5]), SIMD3(r[6], r[7], r[8])]),
                          focal: c.focal * p.size.x / Double(p.gray.width), bend: c.bend)
        }, report)
    }
}

// MARK: - Layout

extension Stitcher {
    /// Puts the photos on one surface that is level with how the camera was held: flat when that fits, else a cylinder.
    static func arrange(_ sizes: [SIMD2<Double>], _ cameras: [Camera]) throws -> (Canvas, [Placed]) {
        func sum(_ k: Int) -> SIMD3<Double> { cameras.reduce(.zero) { $0 + $1.toWorld[k] } }
        let forward = simd_normalize(sum(2)), n = Double(cameras.count)
        // Was the sweep sideways, or up and down?
        let across = simd_normalize(sum(0)), down = simd_normalize(sum(1))
        func spread(_ axis: SIMD3<Double>) -> Double {
            let v = cameras.map { simd_dot($0.toWorld[2], axis) }
            return v.max()! - v.min()!
        }
        let vertical = spread(down) > spread(across)
        // When the camera turns about an axis, its sideways edge stays square to that axis. With a narrow sweep
        // that says little about tilt, so lean towards "held straight".
        var spreadMatrix = simd_double3x3(0)
        for c in cameras { let v = c.toWorld[vertical ? 1 : 0]; spreadMatrix += simd_double3x3(columns: (v * v.x, v * v.y, v * v.z)) }
        spreadMatrix += 0.01 * n / 3 * simd_double3x3(columns: (forward * forward.x, forward * forward.y, forward * forward.z))
        var axis = smallestEigenvector(spreadMatrix, start: vertical ? across : down)
        if simd_dot(axis, vertical ? across : down) < 0 { axis = -axis }
        let ahead = simd_normalize(forward - simd_dot(forward, axis) * axis)
        let basis = vertical ? simd_double3x3(columns: (axis, simd_cross(ahead, axis), ahead)) : simd_double3x3(columns: (simd_cross(axis, ahead), axis, ahead))

        let focals = cameras.map(\.focal).sorted()
        var placed: [Placed] = []
        for (size, c) in zip(sizes, cameras) {
            let lens = simd_double3x3(rows: [SIMD3(c.focal, 0, size.x / 2), SIMD3(0, c.focal, size.y / 2), SIMD3(0, 0, 1)])
            placed.append(Placed(size: size, focal: c.focal, toFrame: lens * c.toWorld.transpose * basis, toCanvas: basis.transpose * c.toWorld, bend: c.bend))
        }
        /// The far corners of everything, or nil if some of it can't be shown.
        func extent(_ shape: Canvas.Shape) -> (low: SIMD2<Double>, high: SIMD2<Double>)? {
            var low = SIMD2(repeating: Double.infinity), high = SIMD2(repeating: -Double.infinity)
            for p in placed { for i in 0...32 {
                let t = Double(i) / 32
                for corner in [SIMD2(t, 0), SIMD2(t, 1), SIMD2(0, t), SIMD2(1, t)] {
                    let v = p.canvas(corner * p.size, on: shape)
                    guard v.x.isFinite, v.y.isFinite else { return nil }
                    low = simd_min(low, v); high = simd_max(high, v)
                }
            } }
            return (low, high)
        }
        var shape = Canvas.Shape.flat, low = SIMD2<Double>.zero, high = low
        if let flat = extent(.flat), (0...1).allSatisfy({ atan(flat.high[$0]) - atan(flat.low[$0]) < mostFlat && max(flat.high[$0], -flat.low[$0]) < tan(mostFlat * 0.56) }) {
            (low, high) = flat
        } else {
            shape = vertical ? .lying : .standing
            guard let round = extent(shape) else { throw Failure.tooWide }
            (low, high) = round
            let sweep = vertical ? high.y - low.y : high.x - low.x, reach = vertical ? max(-low.x, high.x) : max(-low.y, high.y)
            guard sweep < 5.2, reach < 2.5 else { throw Failure.tooWide }      // about 300 degrees, and 68 up or down
        }
        let focal = focals[focals.count / 2]
        let width = Int(((high.x - low.x) * focal).rounded(.up)), height = Int(((high.y - low.y) * focal).rounded(.up))
        return (Canvas(shape: shape, focal: focal, centre: -low * focal, width: width, height: height, vertical: vertical), placed)
    }

    /// The widest view, corner to corner of all the photos, that is still drawn flat: 90 degrees, like an 18mm lens.
    static let mostFlat = Double.pi / 2

    /// Inverse iteration; the matrix is symmetric and never negative.
    static func smallestEigenvector(_ m: simd_double3x3, start: SIMD3<Double>) -> SIMD3<Double> {
        let inverse = (m + simd_double3x3(diagonal: SIMD3(repeating: 1e-9))).inverse
        var v = start
        for _ in 0..<60 { v = simd_normalize(inverse * v) }
        return v
    }

    /// The biggest rectangle in which every pixel has picture.
    static func largestCleanArea(_ frames: [Placed], _ canvas: Canvas) -> PixelRect? {
        let cell = max(4, Double(max(canvas.width, canvas.height)) / 640), columns = Int(Double(canvas.width) / cell), rows = Int(Double(canvas.height) / cell)
        guard columns > 2, rows > 2 else { return nil }
        // Which frames cover each grid corner. A cell is clean when one frame covers all four.
        var covers = [UInt32](repeating: 0, count: (columns + 1) * (rows + 1))          // one bit for each photo, so room for `most`
        for y in 0...rows { for x in 0...columns {
            let c = canvas.angles(Double(x) * cell, Double(y) * cell)
            for (i, f) in frames.enumerated() where f.pixel(c, on: canvas.shape, margin: 2) != nil { covers[y * (columns + 1) + x] |= 1 << UInt32(i) }
        } }
        var best = (area: 0, x: 0, y: 0, w: 0, h: 0), heights = [Int](repeating: 0, count: columns + 1)
        for y in 0..<rows {
            for x in 0..<columns {
                let a = y * (columns + 1) + x, b = a + columns + 1
                heights[x] = covers[a] & covers[a + 1] & covers[b] & covers[b + 1] != 0 ? heights[x] + 1 : 0
            }
            var stack: [(x: Int, h: Int)] = []                       // largest rectangle under a row of bars
            for x in 0...columns {
                let h = x < columns ? heights[x] : 0
                var start = x
                while let last = stack.last, last.h > h {
                    stack.removeLast(); start = last.x
                    let area = last.h * (x - last.x)
                    if area > best.area { best = (area, last.x, y - last.h + 1, x - last.x, last.h) }
                }
                if h > 0, stack.last?.h != h { stack.append((start, h)) }
            }
        }
        guard best.area > 0 else { return nil }
        var l = Double(best.x) * cell, t = Double(best.y) * cell, r = l + Double(best.w) * cell, b = t + Double(best.h) * cell
        // Win back the part of a cell lost on each side.
        func clean(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Bool {
            guard x0 >= 0, y0 >= 0, x1 <= Double(canvas.width), y1 <= Double(canvas.height) else { return false }
            let steps = max(8, Int(max(x1 - x0, y1 - y0) / cell))
            return (0...steps).allSatisfy { i in
                let p = canvas.angles(x0 + (x1 - x0) * Double(i) / Double(steps), y0 + (y1 - y0) * Double(i) / Double(steps))
                return frames.contains { $0.pixel(p, on: canvas.shape, margin: 2) != nil }
            }
        }
        var step = cell / 2
        while step >= 1 {
            if clean(l - step, t, l - step, b) { l -= step }
            if clean(r + step, t, r + step, b) { r += step }
            if clean(l, t - step, r, t - step) { t -= step }
            if clean(l, b + step, r, b + step) { b += step }
            step /= 2
        }
        let x = Int(l.rounded(.up)), y = Int(t.rounded(.up))
        let area = PixelRect(x: x, y: y, width: (Int(r) - x) / 2 * 2, height: (Int(b) - y) / 2 * 2)
        return area.isEmpty ? nil : area
    }
}

// MARK: - Light, cuts and the check

extension Stitcher {
    /// One frame drawn on the small canvas. `rect` is where it sits.
    struct SmallLayer {
        var rect: PixelRect, pixels: [SIMD4<Float>], mask: [UInt8]
        /// The used part, as a picture the size of the whole small canvas.
        func share(on canvas: Canvas) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: canvas.width * canvas.height)
            for y in 0..<rect.height { out.replaceSubrange((rect.y + y) * canvas.width + rect.x ..< (rect.y + y) * canvas.width + rect.maxX, with: mask[y * rect.width ..< (y + 1) * rect.width]) }
            return out
        }
    }

    static func box(_ p: Placed, _ canvas: Canvas) -> PixelRect {
        var low = SIMD2(repeating: Double.infinity), high = SIMD2(repeating: -Double.infinity)
        for i in 0...32 { let t = Double(i) / 32; for c in [SIMD2(t, 0), SIMD2(t, 1), SIMD2(0, t), SIMD2(1, t)] {
            let v = p.canvas(c * p.size, on: canvas.shape) * canvas.focal + canvas.centre
            low = simd_min(low, v); high = simd_max(high, v)
        } }
        let x = Int(low.x.rounded(.down)), y = Int(low.y.rounded(.down))
        return PixelRect(x: x, y: y, width: Int(high.x.rounded(.up)) - x, height: Int(high.y.rounded(.up)) - y).clipped(to: canvas.bounds)
    }

    func smallLayer(_ photo: Photo, _ p: Placed, _ small: Canvas, _ renderer: StitchRenderer, light: Bool) throws -> SmallLayer {
        let rect = Self.box(p, small)
        guard !rect.isEmpty else { throw Failure.noFit }
        let pixels = try renderer.warp(photo.colour, p, small, rect, light: light, mono: false)
        return SmallLayer(rect: rect, pixels: pixels, mask: Pixels.mask(pixels))
    }

    /// Finds each photo's exposure and white balance difference, and any corner darkening they share.
    static func matchLight(_ layers: [SmallLayer], _ frames: [Placed], _ small: Canvas, whites: [Float]) -> [LightFix] {
        let n = layers.count
        struct Sample { var i: Int, j: Int, r2: SIMD2<Double>, log: SIMD3<Double> }
        var samples: [Sample] = []
        func radius(_ f: Placed, _ c: SIMD2<Double>) -> Double {
            guard let p = f.pixel(c, on: small.shape) else { return 0 }
            return simd_length_squared(p - f.size / 2) / (simd_length_squared(f.size) / 4)
        }
        for i in 0..<n { for j in (i + 1)..<max(n, i + 1) {
            let a = layers[i], b = layers[j], shared = a.rect.clipped(to: b.rect)
            guard !shared.isEmpty else { continue }
            let step = max(1, Int((Double(shared.width * shared.height) / 1500).squareRoot()))
            for y in stride(from: shared.y + step / 2, to: shared.maxY, by: step) { for x in stride(from: shared.x + step / 2, to: shared.maxX, by: step) {
                let p = a.pixels[(y - a.rect.y) * a.rect.width + x - a.rect.x], q = b.pixels[(y - b.rect.y) * b.rect.width + x - b.rect.x]
                guard p.w == 1, q.w == 1, min(p.x, p.y, p.z, q.x, q.y, q.z) > 0.06, max(p.x, p.y, p.z) < 0.97 * whites[i], max(q.x, q.y, q.z) < 0.97 * whites[j] else { continue }
                let c = small.angles(Double(x) + 0.5, Double(y) + 0.5)
                func light(_ v: SIMD4<Float>) -> SIMD3<Double> { SIMD3(Pixels.logLinear(v.x), Pixels.logLinear(v.y), Pixels.logLinear(v.z)) }
                samples.append(Sample(i: i, j: j, r2: SIMD2(radius(frames[i], c), radius(frames[j], c)), log: light(p) - light(q)))
            } }
        } }
        guard samples.count >= 50 else { return .init(repeating: LightFix(), count: n) }

        /// log(i) - log(j) = gain(i) - gain(j) + falloff(r of i) - falloff(r of j), with outliers fading out.
        func fit(_ value: (Sample) -> Double, falloff known: SIMD2<Double>?) -> (gains: [Double], falloff: SIMD2<Double>) {
            var x = [Double](repeating: 0, count: n + 2)
            func dark(_ s: Sample) -> SIMD2<Double> { SIMD2(s.r2.x - s.r2.y, s.r2.x * s.r2.x - s.r2.y * s.r2.y) }
            for _ in 0..<5 {
                var m = [[Double]](repeating: .init(repeating: 0, count: n + 3), count: n + 2)
                for s in samples {
                    let d = dark(s), target = value(s) - (known.map { simd_dot($0, d) } ?? 0)
                    let row = [(s.i, 1.0), (s.j, -1.0)] + (known == nil ? [(n, d.x), (n + 1, d.y)] : [])
                    let miss = target - row.reduce(0) { $0 + $1.1 * x[$1.0] }
                    let w = 1 / (1 + (miss / 0.05) * (miss / 0.05))
                    for (a, va) in row { for (b, vb) in row { m[a][b] += w * va * vb }; m[a][n + 2] += w * va * target }
                }
                let weight = Double(samples.count) / Double(n)
                for a in 0..<n { for b in 0..<n { m[a][b] += weight * 0.01 } }             // the gains average out to nothing
                for a in 0..<n + 2 { m[a][a] += a < n ? 1e-6 : 0.0002 * weight }            // and corners are left alone unless the photos insist
                x = solveLinear(m)
            }
            return (Array(x[0..<n]), known ?? SIMD2(x[n], x[n + 1]))
        }
        var falloff = fit({ ($0.log.x + 2 * $0.log.y + $0.log.z) / 4 }, falloff: nil).falloff
        if abs(falloff.x + falloff.y) > 0.7 || abs(falloff.x) > 2 { falloff = .zero }       // over a stop in the corner isn't believable
        let red = fit({ $0.log.x }, falloff: falloff).gains, green = fit({ $0.log.y }, falloff: falloff).gains, blue = fit({ $0.log.z }, falloff: falloff).gains
        return (0..<n).map { i in
            LightFix(gain: SIMD3(Float(exp(-red[i])), Float(exp(-green[i])), Float(exp(-blue[i]))), falloff: SIMD2<Float>(falloff))
        }
    }

    /// Gaussian elimination on [matrix | right-hand side].
    static func solveLinear(_ system: [[Double]]) -> [Double] {
        var m = system; let n = m.count
        for c in 0..<n {
            let p = (c..<n).max { abs(m[$0][c]) < abs(m[$1][c]) }!
            m.swapAt(c, p)
            guard abs(m[c][c]) > 1e-15 else { return .init(repeating: 0, count: n) }
            for r in 0..<n where r != c {
                let f = m[r][c] / m[c][c]
                if f != 0 { for k in c...n { m[r][k] -= f * m[c][k] } }
            }
        }
        return (0..<n).map { m[$0][n] / m[$0][$0] }
    }

    /// Lets OpenCV route the cuts through places where the photos agree.
    static func cut(_ layers: inout [SmallLayer]) throws {
        // All frames share one block of memory, so there is one pointer to hand over.
        var colours = layers.flatMap { Pixels.rgb($0.pixels) }, masks = layers.flatMap(\.mask)
        let status = colours.withUnsafeMutableBufferPointer { rgb in masks.withUnsafeMutableBufferPointer { mask in
            var start = 0
            var all = layers.map { l in
                defer { start += l.mask.count }
                return PanoLayer(rgb: rgb.baseAddress! + 3 * start, mask: mask.baseAddress! + start, x: Int32(l.rect.x), y: Int32(l.rect.y), width: Int32(l.rect.width), height: Int32(l.rect.height))
            }
            return pano_seams(&all, Int32(all.count))
        } }
        guard Int(status) == PANO_OK else { throw Failure.noFit }
        var start = 0
        for i in layers.indices { let n = layers[i].mask.count; layers[i].mask = Array(masks[start ..< start + n]); start += n }
    }

    /// Compares the photos two by two, wherever both show the same thing.
    static func compare(_ details: [DetailMap?], _ frames: [Placed], _ canvas: Canvas) -> [PairLook] {
        var looks: [PairLook] = []
        for j in frames.indices.dropFirst() { for i in 0..<j {
            guard let a = details[i], let b = details[j] else { continue }
            // Both as they look once their exposures match.
            let stops = Double(log2(frames[i].light.gain.y / frames[j].light.gain.y)), light = stops / 2.4
            var ratios: [Double] = []
            for y in stride(from: 1, to: b.rows, by: 3) { for x in stride(from: 1, to: b.columns, by: 3) {
                let at = SIMD2((Double(x) + 0.5) / Double(b.columns), (Double(y) + 0.5) / Double(b.rows))
                guard let there = b.around(at), let p = frames[i].pixel(frames[j].canvas(at * frames[j].size, on: canvas.shape), on: canvas.shape), let here = a.around(p / frames[i].size) else { continue }
                if max(here, there) > 12 { ratios.append(0.5 * log2((here + 1) / (there + 1)) + light) }          // plain sky says nothing
            } }
            guard ratios.count >= 25 else { continue }
            let look = PairLook(first: i, second: j, spots: ratios.count, middle: ratios.sorted()[ratios.count / 2],
                                firstSharper: Double(ratios.count { $0 > 0.5 }) / Double(ratios.count), secondSharper: Double(ratios.count { $0 < -0.5 }) / Double(ratios.count), share: Double(9 * ratios.count) / Double(b.rows * b.columns), stops: abs(stops))
            if showsNumbers { print("  check \(i + 1)-\(j + 1): \(look.spots) spots, middle \(String(format: "%.2f", look.middle)), \(String(format: "%.1f", look.stops)) stops, much sharper \(Int(100 * look.firstSharper))% and \(Int(100 * look.secondSharper))%\(look.isRefocused ? "  FOCUS" : look.softer.map { "  \($0 + 1) SOFTER" } ?? "")") }
            looks.append(look)
        } }
        return looks
    }

    struct JoinCheck { var isGood = true, quality = 1.0, spots = 0, flaws = 0, lost = 0, share = 0.0, isUneven = false }

    /// Looks at spots all along every cut, in the medium-size copies, for what a person would notice there.
    /// The limits come from a handful of real sets: clean ones have under 1 flaw in 100 spots, a small notch 5, two hand-held grids of bare trees that
    /// look fine 12 and 24, and a camera that moved 89. You see every join before it's saved, so only a hopeless one is refused.
    func checkJoins(_ photos: [Photo], _ frames: [Placed], _ canvas: Canvas, _ area: PixelRect, _ small: Canvas, _ layers: [SmallLayer], _ renderer: StitchRenderer) throws -> JoinCheck {
        let scale = Double(photos[0].gray.width) / photos[0].size.x, medium = canvas.scaled(scale), ratio = medium.focal / small.focal
        let owner = Self.owners(layers, small), reach = Int(PANO_SPOT_REACH) + 1
        var check = JoinCheck()
        let isScene = photos.contains(where: \.isScene)
        for i in frames.indices { for j in frames.indices where j > i {
            // Where the cut runs between these two.
            var line: [(x: Int, y: Int)] = []
            for y in 0..<small.height - 1 { for x in 0..<small.width - 1 {
                let a = owner[y * small.width + x], b = owner[y * small.width + x + 1], c = owner[(y + 1) * small.width + x]
                if (a == i && b == j) || (a == j && b == i) || (a == i && c == j) || (a == j && c == i) { line.append((x, y)) }
            } }
            guard !line.isEmpty else { continue }
            func sees(_ x: Double, _ y: Double) -> Bool {
                let c = medium.angles(x, y)
                return frames[i].pixel(c, on: canvas.shape, margin: 2) != nil && frames[j].pixel(c, on: canvas.shape, margin: 2) != nil
            }
            var chosen: [(x: Int, y: Int)] = []
            let r = Double(reach)
            func fits(_ x: Double, _ y: Double) -> Bool {
                x - r > 0 && y - r > 0 && x + r < Double(medium.width) && y + r < Double(medium.height)
                    && sees(x - r, y - r) && sees(x + r, y - r) && sees(x - r, y + r) && sees(x + r, y + r)
            }
            // A cut likes to slip away along the edge of a photo when the photos disagree. There, look just inside.
            let nearby = [SIMD2(0.0, 0.0)] + [0.5, 1, 1.5].flatMap { d in (0..<8).map { SIMD2(cos(Double($0) * .pi / 4), sin(Double($0) * .pi / 4)) * d * r } }
            for p in line {
                let on = SIMD2((Double(p.x) + 1) * ratio, (Double(p.y) + 0.5) * ratio)
                let full = on / scale                                     // what the final crop drops doesn't matter
                guard full.x > Double(area.x), full.y > Double(area.y), full.x < Double(area.maxX), full.y < Double(area.maxY) else { continue }
                guard let c = nearby.lazy.map({ on + $0 }).first(where: { fits($0.x, $0.y) }) else { continue }
                if chosen.allSatisfy({ abs($0.x - Int(c.x)) + abs($0.y - Int(c.y)) >= 12 }) { chosen.append((Int(c.x), Int(c.y))) }
            }
            guard !chosen.isEmpty else { continue }
            let l = chosen.map(\.x).min()! - reach, t = chosen.map(\.y).min()! - reach
            let tile = PixelRect(x: l, y: t, width: chosen.map(\.x).max()! + reach - l, height: chosen.map(\.y).max()! + reach - t)
            let a = try renderer.warp(photos[i].gray, frames[i], medium, tile, light: true, mono: true).map { Pixels.display($0.x, isScene) }
            let b = try renderer.warp(photos[j].gray, frames[j], medium, tile, light: true, mono: true).map { Pixels.display($0.x, isScene) }
            var spots = chosen.map { PanoSpot(x: Int32($0.x - l), y: Int32($0.y - t), contrast: 0, step: 0, oneWay: 0, shift: 0, matchHere: 0, matchBest: 0, sharpFirst: 0, sharpSecond: 0) }
            guard Int(pano_check(a, b, Int32(tile.width), Int32(tile.height), &spots, Int32(spots.count))) == PANO_OK else { throw Failure.noFit }
            var sharper: [Double] = []
            let was = check; var jumps = 0
            for s in spots {
                check.spots += 1
                // A line that breaks at the cut. Leaves and waves don't count: nobody can see where they were cut.
                let line = s.oneWay > 0.6 && max(s.sharpFirst, s.sharpSecond) > 0.004 && s.contrast > 0.03
                if line && s.matchBest < 0.5 { check.lost += 1 }
                let broken = line && (s.matchBest < 0.5 || abs(s.shift) > 1.5 && s.matchBest > 0.6 && s.matchBest - s.matchHere > 0.05)
                // Or a jump in tone that the detail around it doesn't hide, such as half a car.
                if broken || abs(s.step) > max(0.05, 0.8 * s.contrast) { check.flaws += 1; if !broken { jumps += 1 } }
                if max(s.sharpFirst, s.sharpSecond) > 0.01 { sharper.append(log2(Double((s.sharpFirst + 0.001) / (s.sharpSecond + 0.001)))) }
            }
            if Self.showsNumbers { print("  join \(i + 1)-\(j + 1): \(spots.count) spots, \(check.flaws - was.flaws) flaws (\(jumps) in tone), \(check.lost - was.lost) lost, shift \(String(format: "%.1f", spots.map { Double(abs($0.shift)) }.sorted()[spots.count / 2]))") }
            if sharper.count >= 20, abs(sharper.sorted()[sharper.count / 2]) > 0.35 { check.isUneven = true }
        } }
        guard check.spots > 0 else { check.isGood = false; check.quality = 0; return check }
        // A line that simply ends at the cut looks far worse than one that is a little off.
        check.share = Double(check.flaws + 2 * check.lost) / Double(max(check.spots, 40))
        check.isGood = check.share <= Self.mostFlawed
        if Self.showsNumbers { print("  all: \(check.spots) spots, \(check.flaws) flaws, \(check.lost) lost, share \(String(format: "%.3f", check.share))") }
        check.quality = max(0, 1 - 4 * check.share)
        return check
    }

    static func owners(_ layers: [SmallLayer], _ small: Canvas) -> [Int8] {
        var owner = [Int8](repeating: -1, count: small.width * small.height)
        for (i, l) in layers.enumerated() {
            for y in 0..<l.rect.height { for x in 0..<l.rect.width where l.mask[y * l.rect.width + x] != 0 { owner[(l.rect.y + y) * small.width + l.rect.x + x] = Int8(i) } }
        }
        return owner
    }
}

/// Simple passes over small pictures.
enum Pixels {
    static func gray(_ p: [SIMD4<Float>]) -> [Float] { p.map { 0.23 * $0.x + 0.69 * $0.y + 0.08 * $0.z } }
    /// Brings highlights above 1 into 0...1, gently, so their detail still counts. Finished photos stay as they are.
    static func display(_ v: Float, _ isScene: Bool) -> Float { isScene && v > 0.7 ? 1 - 0.3 * exp((0.7 - v) / 0.6) : v }
    static func rgb(_ p: [SIMD4<Float>]) -> [Float] {
        var out = [Float](); out.reserveCapacity(p.count * 3)
        for v in p { out.append(v.x); out.append(v.y); out.append(v.z) }
        return out
    }
    static func mask(_ p: [SIMD4<Float>]) -> [UInt8] { p.map { $0.w == 1 ? 255 : 0 } }
    /// Is part of the picture blown out to flat white?
    static func clips(_ p: [SIMD4<Float>], white: Float) -> Bool {
        p.count { max($0.x, $0.y, $0.z) > 0.99 * white } > p.count / 2000
    }
    static func coded(_ light: Double) -> Float { Float(light <= 0.0031308 ? light * 12.92 : 1.055 * pow(light, 1 / 2.4) - 0.055) }
    static func logLinear(_ v: Float) -> Double { log(v <= 0.04045 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4)) }
}
