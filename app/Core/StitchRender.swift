import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

/// Pixels kept in a temporary file rather than in memory. The system pages them in and out by itself,
/// so big pictures don't count against the app's memory limit. The file is already unlinked, so it can't be left behind.
final class PixelFile: NSObject, @unchecked Sendable {     // written by one task, then only read
    let width: Int, height: Int, base: UnsafeMutableRawPointer
    /// The picture is stored in upright strips this wide, one after another, so that work done strip by strip
    /// also touches the file strip by strip. A strip as wide as the picture is an ordinary bitmap.
    let strip: Int
    static let bytesPerPixel = 8                           // four half floats
    static let space = CGColorSpace(name: CGColorSpace.extendedDisplayP3)!
    var rowBytes: Int { strip * Self.bytesPerPixel }
    private var length: Int { rowBytes * height * ((width + strip - 1) / strip) }

    init(width: Int, height: Int, strip: Int? = nil) throws {
        self.width = width; self.height = height; self.strip = strip ?? width
        let path = FileManager.default.temporaryDirectory.appending(path: "stitch-\(UUID().uuidString)").path
        let file = Darwin.open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard file >= 0 else { throw Stitcher.Failure.noRoom }
        defer { close(file) }
        unlink(path)
        let bytes = self.strip * height * ((width + self.strip - 1) / self.strip) * Self.bytesPerPixel
        // Claim the space now: running out later, while writing to mapped memory, would crash the app.
        var claim = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: off_t(bytes), fst_bytesalloc: 0)
        guard fcntl(file, F_PREALLOCATE, &claim) != -1, ftruncate(file, off_t(bytes)) == 0,
              let map = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0), map != MAP_FAILED else { throw Stitcher.Failure.noRoom }
        base = map
    }
    deinit { munmap(base, length) }

    /// Good for reading or writing up to the end of the strip.
    func at(_ x: Int, _ y: Int) -> UnsafeMutableRawPointer {
        base + (x / strip * height + y) * rowBytes + x % strip * Self.bytesPerPixel
    }

    /// Part of the picture for Core Image, copied out of the file as it is needed. (Core Image's own tile provider
    /// keeps every tile it has seen for as long as the image lives: the whole picture, in the end.)
    func image(_ crop: PixelRect) throws -> CIImage {
        let raw = try Reader.apply(withExtent: CGRect(x: 0, y: 0, width: crop.width, height: crop.height), inputs: nil, arguments: ["file": self, "x": crop.x, "y": crop.y, "width": crop.width, "height": crop.height])
        guard let image = raw.matchedToWorkingSpace(from: Self.space) else { throw Stitcher.Failure.noGraphics }
        return image
    }

    private final class Reader: CIImageProcessorKernel {
        override class var outputFormat: CIFormat { .RGBAh }
        override class func process(with inputs: [any CIImageProcessorInput]?, arguments: [String: Any]?, output: any CIImageProcessorOutput) throws {
            guard let a = arguments, let file = a["file"] as? PixelFile, let x = a["x"] as? Int, let y = a["y"] as? Int, let w = a["width"] as? Int, let h = a["height"] as? Int else { throw Stitcher.Failure.noGraphics }
            // Core Image counts up from the bottom; memory runs down from the top.
            let r = output.region, asked = PixelRect(x: x + Int(r.minX), y: y + h - Int(r.maxY), width: Int(r.width), height: Int(r.height))
            // It asks for a row or column beyond the picture when it scales it. Nothing is there, and reading on would crash.
            let there = asked.clipped(to: PixelRect(x: x, y: y, width: w, height: h)).clipped(to: PixelRect(x: 0, y: 0, width: file.width, height: file.height))
            if there != asked { for row in 0..<asked.height { memset(output.baseAddress + row * output.bytesPerRow, 0, asked.width * bytesPerPixel) } }
            guard !there.isEmpty else { return }
            var left = there.x
            while left < there.maxX {
                let part = min(there.maxX - left, file.strip - left % file.strip)
                for row in there.y..<there.maxY {
                    memcpy(output.baseAddress + (row - asked.y) * output.bytesPerRow + (left - asked.x) * bytesPerPixel, file.at(left, row), part * bytesPerPixel)
                }
                left += part
            }
        }
    }
}

/// Whole pixels, from the top left.
struct PixelRect: Hashable, Sendable {
    var x: Int, y: Int, width: Int, height: Int
    var maxX: Int { x + width }
    var maxY: Int { y + height }
    var isEmpty: Bool { width <= 0 || height <= 0 }
    func clipped(to o: PixelRect) -> PixelRect {
        let l = max(x, o.x), t = max(y, o.y)
        return PixelRect(x: l, y: t, width: min(maxX, o.maxX) - l, height: min(maxY, o.maxY) - t)
    }
}

/// How one frame's light is corrected before blending.
struct LightFix: Sendable {
    var gain = SIMD3<Float>(repeating: 1)
    var falloff = SIMD2<Float>(0, 0)       // corner darkening: exp(a r^2 + b r^4), with r = 1 in the corner
    var white: Float = 0                   // where blown highlights sit, which must stay white; 0 when there are none
}

/// One frame's place on the canvas.
struct Placed: Sendable {
    var size: SIMD2<Double>                // full size in pixels
    var focal: Double
    var toFrame: simd_double3x3            // canvas ray to (x, y, w) in full-size frame pixels
    var toCanvas: simd_double3x3           // frame ray (camera axes) to canvas axes
    var bend = 0.0                         // lens distortion: a point moves out by (1 + bend r^2), with r = 1 in the corner
    var light = LightFix()

    /// `bend` per square pixel, and how far out it can be trusted: past that, a strong bend would fold the picture back.
    var bending: (perPixel: Double, limit: Double) { (bend / (simd_length_squared(size) / 4), bend < 0 ? min(4, 1 / (-3.3 * bend)) * simd_length_squared(size) / 4 : 4 * simd_length_squared(size) / 4) }
    /// From where a straight-line camera would put it to where the lens puts it.
    func bent(_ p: SIMD2<Double>) -> SIMD2<Double> {
        let d = p - size / 2
        return size / 2 + d * (1 + bending.perPixel * min(simd_length_squared(d), bending.limit))
    }

    /// Where the frame is on the canvas, in units of its focal length. Never a number for a spot the canvas can't show.
    func canvas(_ p: SIMD2<Double>, on shape: Canvas.Shape) -> SIMD2<Double> {
        let d = p - size / 2, k = bending.perPixel; var u = d
        if k != 0 { for _ in 0..<6 { u = d / max(0.5, 1 + k * simd_length_squared(u)) } }
        let v = toCanvas * SIMD3(u.x / focal, u.y / focal, 1)
        switch shape {
        case .flat: return v.z > 0.05 ? SIMD2(v.x / v.z, v.y / v.z) : SIMD2(repeating: .nan)
        case .standing: return SIMD2(atan2(v.x, v.z), v.y / hypot(v.x, v.z))
        case .lying: return SIMD2(v.x / hypot(v.y, v.z), atan2(v.y, v.z))
        }
    }
    /// The frame pixel seen from a canvas spot; nil outside the frame.
    func pixel(_ c: SIMD2<Double>, on shape: Canvas.Shape, margin: Double = 0) -> SIMD2<Double>? {
        let q = toFrame * shape.ray(c)
        guard q.z > 0.05 else { return nil }
        let s = SIMD2(q.x / q.z, q.y / q.z)
        guard simd_length_squared(s - size / 2) < bending.limit else { return nil }
        let p = bent(s)
        return p.x >= margin && p.y >= margin && p.x <= size.x - margin && p.y <= size.y - margin ? p : nil
    }
}

/// The shared surface everything is drawn on.
struct Canvas: Sendable {
    /// A flat canvas keeps every straight line straight, like one photo from a wider lens. A wide sweep would stretch
    /// badly at the ends, so it goes on a cylinder: one that stands up (uprights stay straight), or, for an up-and-down
    /// sweep, one that lies on its side (level lines stay straight).
    enum Shape: UInt32, Sendable {
        case flat, standing, lying
        func ray(_ c: SIMD2<Double>) -> SIMD3<Double> {
            switch self {
            case .flat: SIMD3(c.x, c.y, 1)
            case .standing: SIMD3(sin(c.x), c.y, cos(c.x))
            case .lying: SIMD3(c.x, sin(c.y), cos(c.y))
            }
        }
    }
    var shape: Shape
    var focal: Double                      // pixels per unit, straight ahead
    var centre: SIMD2<Double>              // canvas pixel that looks straight ahead
    var width: Int, height: Int
    var vertical: Bool                     // the camera was swept up and down
    var bounds: PixelRect { PixelRect(x: 0, y: 0, width: width, height: height) }
    func angles(_ x: Double, _ y: Double) -> SIMD2<Double> { SIMD2((x - centre.x) / focal, (y - centre.y) / focal) }
    func scaled(_ s: Double) -> Canvas {
        Canvas(shape: shape, focal: focal * s, centre: centre * s, width: Int((Double(width) * s).rounded(.up)), height: Int((Double(height) * s).rounded(.up)), vertical: vertical)
    }
}

/// The Metal side: shrinking, warping and blending, all in floating point.
final class StitchRenderer {
    let device: any MTLDevice, queue: any MTLCommandQueue
    private let kernels: Kernels
    private struct Kernels: Sendable {
        let device: any MTLDevice, shrink, warp, reduce, gather, collapse, store: any MTLComputePipelineState
    }

    // Compiled once per run. Built from source because a Swift package can't rely on a Metal library being bundled.
    private static let shared: Result<Kernels, any Error> = Result {
        guard let device = MTLCreateSystemDefaultDevice() else { throw Stitcher.Failure.noGraphics }
        let library = try device.makeLibrary(source: source, options: nil)
        func make(_ name: String) throws -> any MTLComputePipelineState {
            guard let f = library.makeFunction(name: name) else { throw Stitcher.Failure.noGraphics }
            return try device.makeComputePipelineState(function: f)
        }
        return try Kernels(device: device, shrink: make("shrink"), warp: make("warp"), reduce: make("reduceLevel"),
                           gather: make("gatherLevel"), collapse: make("collapseLevel"), store: make("store"))
    }

    init() throws {
        kernels = try Self.shared.get()
        device = kernels.device
        guard let queue = device.makeCommandQueue() else { throw Stitcher.Failure.noGraphics }
        self.queue = queue
    }

    // MARK: small pieces

    func buffer(_ bytes: Int, shared: Bool = true) throws -> any MTLBuffer {
        guard let b = device.makeBuffer(length: max(bytes, 16), options: shared ? .storageModeShared : .storageModePrivate) else { throw Stitcher.Failure.noRoom }
        return b
    }
    func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int) throws -> any MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { throw Stitcher.Failure.noRoom }
        return t
    }
    // Kept between frames: Metal is slow to hand back big pieces, so asking afresh each time piles up memory.
    private var readBack: (any MTLBuffer)?, loadStrip: (any MTLTexture)?
    private func results(_ bytes: Int) throws -> any MTLBuffer {
        if let b = readBack, b.length >= bytes { return b }
        readBack = nil
        let b = try buffer(bytes); readBack = b
        return b
    }

    private func run(_ body: (any MTLComputeCommandEncoder) throws -> Void) throws {
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw Stitcher.Failure.noGraphics }
        do { try body(encoder) } catch { encoder.endEncoding(); throw error }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
    }
    private func dispatch(_ e: any MTLComputeCommandEncoder, _ k: any MTLComputePipelineState, _ w: Int, _ h: Int) {
        e.setComputePipelineState(k)
        let tw = k.threadExecutionWidth
        e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: max(1, min(8, k.maxTotalThreadsPerThreadgroup / tw)), depth: 1))
    }

    // MARK: small copies

    struct ShrinkArgs { var out: SIMD2<UInt32>, step: SIMD2<Float>, firstRow: UInt32, textureRow: Float, height: UInt32, width: UInt32 }

    /// Averages the full picture down to `width` x `height`, a strip at a time. Colours stay gamma coded.
    func shrink(_ file: PixelFile, width: Int, height: Int) throws -> [SIMD4<Float>] {
        let out = try results(width * height * 16)
        let sx = Double(file.width) / Double(width), sy = Double(file.height) / Double(height)
        let rows = max(1, min(height, Int(512 / sy)))
        if loadStrip == nil || loadStrip!.width < file.width || loadStrip!.height < min(file.height, 520) {
            loadStrip = nil
            loadStrip = try texture(.rgba16Float, file.width, min(file.height, 520))
        }
        let strip = loadStrip!
        for first in stride(from: 0, to: height, by: rows) {
            let last = min(height, first + rows)
            let top = max(0, Int(Double(first) * sy) - 1), bottom = min(file.height, Int((Double(last) * sy).rounded(.up)) + 1)
            strip.replace(region: MTLRegionMake2D(0, 0, file.width, bottom - top), mipmapLevel: 0, withBytes: file.at(0, top), bytesPerRow: file.rowBytes)
            var args = ShrinkArgs(out: [UInt32(width), UInt32(height)], step: [Float(sx), Float(sy)], firstRow: UInt32(first), textureRow: Float(top), height: UInt32(file.height), width: UInt32(file.width))
            try run { e in
                e.setTexture(strip, index: 0); e.setBuffer(out, offset: 0, index: 0); e.setBytes(&args, length: MemoryLayout<ShrinkArgs>.stride, index: 1)
                dispatch(e, kernels.shrink, width, last - first)
            }
        }
        return Array(UnsafeBufferPointer(start: out.contents().bindMemory(to: SIMD4<Float>.self, capacity: width * height), count: width * height))
    }

    // MARK: warping

    struct WarpArgs {
        var m0: SIMD4<Float>, m1: SIMD4<Float>, m2: SIMD4<Float>      // rows of canvas ray -> frame pixel
        var gain: SIMD4<Float>                                         // w = where blown white sits, or 0
        var origin: SIMD2<Float>, centre: SIMD2<Float>, size: SIMD2<Float>, scale: SIMD2<Float>, offset: SIMD2<Float>, falloff: SIMD2<Float>
        var texture: SIMD2<Float>, maskScale: SIMD2<Float>
        var dims: SIMD2<UInt32>
        var focal: Float, shape: UInt32, layer: UInt32, mono: UInt32, hasMask: UInt32, bend: Float, limit: Float
    }

    func arguments(_ p: Placed, _ canvas: Canvas, _ tile: PixelRect, scale: SIMD2<Double>, offset: SIMD2<Double>, used: SIMD2<Int>,
                   light: Bool = true, mono: Bool = false, mask: (scale: SIMD2<Double>, layer: Int)? = nil) -> WarpArgs {
        let m = p.toFrame.transpose
        let g = light ? p.light : LightFix()
        return WarpArgs(m0: SIMD4(SIMD3<Float>(m[0]), 0), m1: SIMD4(SIMD3<Float>(m[1]), 0), m2: SIMD4(SIMD3<Float>(m[2]), 0),
                        gain: SIMD4(g.gain, g.white),
                        // Taking the centre off here, in doubles, keeps sub-pixel accuracy on very wide canvases.
                        origin: SIMD2<Float>(SIMD2(Double(tile.x), Double(tile.y)) - canvas.centre), centre: SIMD2<Float>(canvas.centre),
                        size: SIMD2<Float>(p.size), scale: SIMD2<Float>(scale), offset: SIMD2<Float>(offset), falloff: g.falloff,
                        texture: SIMD2(Float(used.x), Float(used.y)), maskScale: SIMD2<Float>(mask?.scale ?? .zero),
                        dims: [UInt32(tile.width), UInt32(tile.height)], focal: Float(canvas.focal), shape: canvas.shape.rawValue,
                        layer: UInt32(mask?.layer ?? 0), mono: mono ? 1 : 0, hasMask: mask == nil ? 0 : 1,
                        bend: Float(p.bending.perPixel), limit: Float(p.bending.limit))
    }

    /// Draws a small copy of one frame onto a small canvas. The fourth value is 1 where the frame has picture.
    func warp(_ small: any MTLTexture, _ p: Placed, _ canvas: Canvas, _ tile: PixelRect, light: Bool, mono: Bool) throws -> [SIMD4<Float>] {
        let out = try results(tile.width * tile.height * 16)
        var args = arguments(p, canvas, tile, scale: SIMD2(Double(small.width), Double(small.height)) / p.size, offset: .zero, used: [small.width, small.height], light: light, mono: mono)
        try run { e in
            e.setTexture(small, index: 0); e.setBuffer(out, offset: 0, index: 0); e.setBytes(&args, length: MemoryLayout<WarpArgs>.stride, index: 1)
            dispatch(e, kernels.warp, tile.width, tile.height)
        }
        return Array(UnsafeBufferPointer(start: out.contents().bindMemory(to: SIMD4<Float>.self, capacity: tile.width * tile.height), count: tile.width * tile.height))
    }

    // MARK: the full-size blend

    struct Layer { let open: () throws -> PixelFile, place: Placed, share: [UInt8] }        // `share` = where this frame is used, on the small canvas

    static let core = 1024
    struct LevelArgs { var from: UInt32, to: UInt32, fromSize: UInt32, toSize: UInt32, top: UInt32 }
    struct StoreArgs { var size: UInt32, pad: UInt32, width: UInt32 }

    /// Blends all frames, one tile at a time, into a file the size of `area`.
    /// Fine detail switches over quickly at the cut and broad tones slowly (a Laplacian pyramid).
    func blend(_ layers: [Layer], canvas: Canvas, area: PixelRect, small: Canvas, bands: Int) throws -> PixelFile {
        readBack = nil; loadStrip = nil
        let result = try PixelFile(width: area.width, height: area.height, strip: Self.core)
        let step = 1 << bands, pad = 4 * step
        let size = Self.core + 2 * pad                                          // a multiple of `step`, so levels line up between tiles
        var starts = [0]; for l in 0...bands { starts.append(starts[l] + (size >> l) * (size >> l)) }
        let picture = try buffer(starts[bands + 1] * 16, shared: false), total = try buffer(starts[bands + 1] * 16, shared: false)
        let finished = try buffer(Self.core * Self.core * PixelFile.bytesPerPixel)

        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray; d.pixelFormat = .r8Unorm; d.width = small.width; d.height = small.height; d.arrayLength = layers.count
        d.usage = .shaderRead; d.storageMode = .shared
        guard let shares = device.makeTexture(descriptor: d) else { throw Stitcher.Failure.noRoom }
        for (i, layer) in layers.enumerated() {
            layer.share.withUnsafeBytes { shares.replace(region: MTLRegionMake2D(0, 0, small.width, small.height), mipmapLevel: 0, slice: i, withBytes: $0.baseAddress!, bytesPerRow: small.width, bytesPerImage: 0) }
        }
        let shareScale = SIMD2(small.focal / canvas.focal, small.focal / canvas.focal)
        var source: (any MTLTexture)?

        // Follow the sweep. Each frame is opened when the work reaches it and let go once it has passed,
        // so two or three are open at a time however many there are.
        var files = [PixelFile?](repeating: nil, count: layers.count)
        let along = canvas.vertical ? area.height : area.width, across = canvas.vertical ? area.width : area.height
        for main in stride(from: 0, to: along, by: Self.core) {
            let lane = canvas.vertical ? PixelRect(x: area.x - pad, y: area.y + main - pad, width: area.width + 2 * pad, height: size)
                                       : PixelRect(x: area.x + main - pad, y: area.y - pad, width: size, height: area.height + 2 * pad)
            let needed = layers.map { Self.isUsed($0.share, small, lane, scale: shareScale.x) }
            for i in layers.indices where !needed[i] { files[i] = nil }
            for i in layers.indices where needed[i] && files[i] == nil { files[i] = try autoreleasepool { try layers[i].open() } }
            for side in stride(from: 0, to: across, by: Self.core) { try autoreleasepool {
                let tx = canvas.vertical ? side : main, ty = canvas.vertical ? main : side
                try Task.checkCancellation()
                let tile = PixelRect(x: area.x + tx - pad, y: area.y + ty - pad, width: size, height: size)
                var started = false
                for (i, layer) in layers.enumerated() {
                    guard needed[i], let file = files[i], Self.isUsed(layer.share, small, tile, scale: shareScale.x), let part = Self.sourceRegion(layer.place, canvas, tile) else { continue }
                    if source == nil || source!.width < part.width || source!.height < part.height {
                        source = nil
                        source = try texture(.rgba16Float, max(part.width, size + 128), max(part.height, size + 128))
                    }
                    let pixels = source!
                    pixels.replace(region: MTLRegionMake2D(0, 0, part.width, part.height), mipmapLevel: 0, withBytes: file.at(part.x, part.y), bytesPerRow: file.rowBytes)
                    var args = arguments(layer.place, canvas, tile, scale: [1, 1], offset: SIMD2(Double(part.x), Double(part.y)), used: [part.width, part.height], mask: (shareScale, i))
                    let first = !started
                    try run { e in
                        e.setTexture(pixels, index: 0); e.setTexture(shares, index: 1)
                        e.setBuffer(picture, offset: 0, index: 0); e.setBytes(&args, length: MemoryLayout<WarpArgs>.stride, index: 1)
                        dispatch(e, kernels.warp, size, size)
                        for l in 0..<bands {
                            var level = LevelArgs(from: UInt32(starts[l]), to: UInt32(starts[l + 1]), fromSize: UInt32(size >> l), toSize: UInt32(size >> (l + 1)), top: 0)
                            e.setBytes(&level, length: MemoryLayout<LevelArgs>.stride, index: 1)
                            dispatch(e, kernels.reduce, size >> (l + 1), size >> (l + 1))
                        }
                        e.setBuffer(total, offset: 0, index: 2)
                        var fresh: UInt32 = first ? 1 : 0
                        e.setBytes(&fresh, length: 4, index: 3)
                        for l in 0...bands {
                            var level = LevelArgs(from: UInt32(starts[min(l + 1, bands)]), to: UInt32(starts[l]), fromSize: UInt32(size >> min(l + 1, bands)), toSize: UInt32(size >> l), top: l == bands ? 1 : 0)
                            e.setBytes(&level, length: MemoryLayout<LevelArgs>.stride, index: 1)
                            dispatch(e, kernels.gather, size >> l, size >> l)
                        }
                    }
                    started = true
                }
                guard started else { return }
                let w = min(Self.core, area.width - tx), h = min(Self.core, area.height - ty)
                try run { e in
                    e.setBuffer(total, offset: 0, index: 0)
                    for l in stride(from: bands, through: 0, by: -1) {
                        var level = LevelArgs(from: UInt32(starts[min(l + 1, bands)]), to: UInt32(starts[l]), fromSize: UInt32(size >> min(l + 1, bands)), toSize: UInt32(size >> l), top: l == bands ? 1 : 0)
                        e.setBytes(&level, length: MemoryLayout<LevelArgs>.stride, index: 1)
                        dispatch(e, kernels.collapse, size >> l, size >> l)
                    }
                    var args = StoreArgs(size: UInt32(size), pad: UInt32(pad), width: UInt32(Self.core))
                    e.setBytes(&args, length: MemoryLayout<StoreArgs>.stride, index: 1); e.setBuffer(finished, offset: 0, index: 2)
                    dispatch(e, kernels.store, w, h)
                }
                for row in 0..<h { memcpy(result.at(tx, ty + row), finished.contents() + row * Self.core * PixelFile.bytesPerPixel, w * PixelFile.bytesPerPixel) }
            } }
        }
        return result
    }

    /// Is any of this frame used near the tile?
    static func isUsed(_ share: [UInt8], _ small: Canvas, _ tile: PixelRect, scale: Double) -> Bool {
        let x0 = max(0, Int(Double(tile.x) * scale) - 2), x1 = min(small.width - 1, Int(Double(tile.maxX) * scale) + 2)
        let y0 = max(0, Int(Double(tile.y) * scale) - 2), y1 = min(small.height - 1, Int(Double(tile.maxY) * scale) + 2)
        guard x0 <= x1, y0 <= y1 else { return false }
        return share.withUnsafeBufferPointer { s in
            for y in y0...y1 { for x in x0...x1 where s[y * small.width + x] != 0 { return true } }
            return false
        }
    }

    /// The part of the frame a tile reads from, with a margin for smooth sampling.
    static func sourceRegion(_ p: Placed, _ canvas: Canvas, _ tile: PixelRect) -> PixelRect? {
        var low = SIMD2(repeating: Double.infinity), high = SIMD2(repeating: -Double.infinity)
        let steps = 8
        for j in 0...steps { for i in 0...steps {
            let c = canvas.angles(Double(tile.x) + Double(tile.width * i) / Double(steps), Double(tile.y) + Double(tile.height * j) / Double(steps))
            let q = p.toFrame * canvas.shape.ray(c)
            let z = max(q.z, 0.05)
            let v = p.bent(SIMD2(q.x / z, q.y / z))
            low = simd_min(low, v); high = simd_max(high, v)
        } }
        let l = simd_clamp(low - 24, .zero, p.size), h = simd_clamp(high + 24, .zero, p.size)
        let r = PixelRect(x: Int(l.x), y: Int(l.y), width: Int(h.x.rounded(.up)) - Int(l.x), height: Int(h.y.rounded(.up)) - Int(l.y))
        return r.isEmpty ? nil : r
    }

    // MARK: shaders

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // Display P3's own curve, mirrored for the slightly negative values wide colours can have.
    static float3 decode(float3 v) { float3 a = abs(v); return sign(v) * select(pow((a + 0.055) / 1.055, 2.4), a / 12.92, a <= 0.04045); }
    static float3 encode(float3 v) { float3 a = abs(v); return sign(v) * select(1.055 * pow(a, 1 / 2.4) - 0.055, a * 12.92, a <= 0.0031308); }

    struct ShrinkArgs { uint2 out; float2 step; uint firstRow; float textureRow; uint height, width; };
    kernel void shrink(texture2d<float, access::read> in [[texture(0)]], device float4 *out [[buffer(0)]],
                       constant ShrinkArgs &a [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
        uint row = g.y + a.firstRow;
        float2 low = float2(g.x, row) * a.step, high = min(low + a.step, float2(a.width, a.height));
        float4 sum = 0; float weight = 0;
        for (int y = int(low.y); y < int(ceil(high.y)); y++) {
            float wy = min(high.y, float(y + 1)) - max(low.y, float(y));
            for (int x = int(low.x); x < int(ceil(high.x)); x++) {
                float w = wy * (min(high.x, float(x + 1)) - max(low.x, float(x)));
                if (w <= 0) continue;
                sum += w * in.read(uint2(x, y - int(a.textureRow))); weight += w;
            }
        }
        out[row * a.out.x + g.x] = sum / max(weight, 1e-6);
    }

    struct WarpArgs {
        float4 m0, m1, m2, gain;
        float2 origin, centre, size, scale, offset, falloff, texture, maskScale;
        uint2 dims;
        float focal; uint shape, layer, mono, hasMask; float bend, limit;
    };

    // Catmull-Rom: sharp, and exact when nothing moves.
    static float4 weights(float t) {
        return float4(((-0.5 * t + 1) * t - 0.5) * t, (1.5 * t - 2.5) * t * t + 1, ((-1.5 * t + 2) * t + 0.5) * t, (0.5 * t - 0.5) * t * t);
    }
    static float4 sampleAt(texture2d<float, access::sample> t, float2 p, float2 limit) {
        float2 q = p - 0.5, f = floor(q);
        float4 wx = weights(q.x - f.x), wy = weights(q.y - f.y);
        int2 top = int2(limit) - 1, base = int2(clamp(f, float2(-4), limit + 4));
        float4 sum = 0;
        for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++)
            sum += wx[i] * wy[j] * t.read(uint2(clamp(base + int2(i - 1, j - 1), int2(0), top)));
        return sum;
    }

    kernel void warp(texture2d<float, access::sample> in [[texture(0)]], texture2d_array<float, access::sample> shares [[texture(1)]],
                     device float4 *out [[buffer(0)]], constant WarpArgs &a [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
        float2 fromCentre = a.origin + float2(g) + 0.5, c = fromCentre / a.focal;
        float3 ray = a.shape == 0 ? float3(c, 1) : a.shape == 1 ? float3(sin(c.x), c.y, cos(c.x)) : float3(c.x, sin(c.y), cos(c.y));
        float3 q = float3(dot(a.m0.xyz, ray), dot(a.m1.xyz, ray), dot(a.m2.xyz, ray));
        float2 p = q.xy / max(q.z, 0.05), away = p - a.size * 0.5;
        bool inside = q.z > 0.05 && dot(away, away) < a.limit;
        p = a.size * 0.5 + away * (1 + a.bend * min(dot(away, away), a.limit));
        inside = inside && all(p >= 0) && all(p <= a.size);
        // Outside the frame its edge is repeated, so the blend never pulls in black.
        float2 edge = clamp(p, float2(0), a.size);
        float4 v = sampleAt(in, edge * a.scale - a.offset, a.texture);
        float3 colour = a.mono ? v.rrr : v.rgb;
        float2 r = (edge - a.size * 0.5) / (0.5 * length(a.size)); float r2 = dot(r, r);
        float3 gain = a.gain.rgb * exp(-(a.falloff.x + a.falloff.y * r2) * r2);
        if (a.gain.w > 0) gain = mix(gain, max(gain, 1), smoothstep(0.92, 0.995, max3(colour.r, colour.g, colour.b) / a.gain.w));
        colour = encode(decode(colour) * gain);
        float weight = inside ? 1 : 0;
        if (a.hasMask) {
            constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
            weight *= shares.sample(s, (fromCentre + a.centre) * a.maskScale, a.layer).r + 1e-4;
        }
        out[g.y * a.dims.x + g.x] = float4(colour, weight);
    }

    // The pyramid. All levels sit one after another in a buffer of float4.
    struct LevelArgs { uint from, to, fromSize, toSize, top; };
    constant float tap[5] = { 1.0 / 16, 4.0 / 16, 6.0 / 16, 4.0 / 16, 1.0 / 16 };

    kernel void reduceLevel(device float4 *p [[buffer(0)]], constant LevelArgs &a [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
        float4 sum = 0; int top = int(a.fromSize) - 1;
        for (int j = -2; j <= 2; j++) for (int i = -2; i <= 2; i++) {
            int2 q = clamp(int2(g) * 2 + int2(i, j), 0, top);
            sum += tap[i + 2] * tap[j + 2] * p[a.from + uint(q.y) * a.fromSize + uint(q.x)];
        }
        p[a.to + g.y * a.toSize + g.x] = sum;
    }
    // The coarser level, smoothly enlarged.
    static float3 enlarged(device const float4 *p, uint start, uint size, uint2 g) {
        float3 sum = 0; int2 c = int2(g / 2), odd = int2(g & 1); int top = int(size) - 1;
        for (int j = -1; j <= 1; j++) for (int i = -1; i <= 1; i++) {
            float wx = odd.x ? (i < 0 ? 0 : 0.5) : (i == 0 ? 0.75 : 0.125), wy = odd.y ? (j < 0 ? 0 : 0.5) : (j == 0 ? 0.75 : 0.125);
            if (wx * wy == 0) continue;
            int2 q = clamp(c + int2(i, j), 0, top);
            sum += wx * wy * p[start + uint(q.y) * size + uint(q.x)].rgb;
        }
        return sum;
    }
    kernel void gatherLevel(device const float4 *p [[buffer(0)]], constant LevelArgs &a [[buffer(1)]], device float4 *total [[buffer(2)]],
                            constant uint &fresh [[buffer(3)]], uint2 g [[thread_position_in_grid]]) {
        uint at = a.to + g.y * a.toSize + g.x;
        float4 v = p[at];
        float3 detail = a.top ? v.rgb : v.rgb - enlarged(p, a.from, a.fromSize, g);
        float4 add = float4(detail * v.w, v.w);
        total[at] = fresh ? add : total[at] + add;
    }
    kernel void collapseLevel(device float4 *total [[buffer(0)]], constant LevelArgs &a [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
        uint at = a.to + g.y * a.toSize + g.x;
        float4 v = total[at];
        float3 colour = v.w > 1e-9 ? v.rgb / v.w : 0;
        if (!a.top) colour += enlarged(total, a.from, a.fromSize, g);
        total[at] = float4(colour, v.w);
    }
    struct StoreArgs { uint size, pad, width; };
    kernel void store(device const float4 *total [[buffer(0)]], constant StoreArgs &a [[buffer(1)]], device half4 *out [[buffer(2)]], uint2 g [[thread_position_in_grid]]) {
        out[g.y * a.width + g.x] = half4(half3(total[(g.y + a.pad) * a.size + g.x + a.pad].rgb), 1);
    }
    """
}
