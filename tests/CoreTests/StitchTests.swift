import CoreImage
import Foundation
import ImageIO
import Metal
import Testing
import simd
@testable import HeyDarkroomCore

/// A made-up world with exact ground truth: photos of it are drawn from known camera turns, then stitched and compared with it.
/// Judged by numbers only; no picture is ever looked at.
final class MadeUpWorld: @unchecked Sendable {
    struct Shot: Sendable {
        var turn: simd_double3x3, width: Int, height: Int, mm: Double, stops = 0.0, falloff = 0.0, tint = SIMD3<Double>(1, 1, 1)
        var white = 1e4                      // light the camera can't go above
        var focal: Double { mm / 36 * Double(max(width, height)) }
    }
    struct Args { var c0: SIMD4<Float>, c1: SIMD4<Float>, c2: SIMD4<Float>, light: SIMD4<Float>, centre: SIMD2<Float>, focal: Float, falloff: Float, detail: Float, softest: Float, width: UInt32, height: UInt32, shift: Float, white: Float }

    let device = MTLCreateSystemDefaultDevice()!, queue: any MTLCommandQueue, draw: any MTLComputePipelineState, probe: any MTLComputePipelineState
    /// `detail` is pixels per radian of the photos; `soft` is the size in pixels of the finest detail.
    let detail: Double, soft: Double

    init(detail: Double, soft: Double = 1) throws {
        self.detail = detail; self.soft = soft
        queue = device.makeCommandQueue()!
        let library = try device.makeLibrary(source: Self.source, options: nil)
        draw = try device.makeComputePipelineState(function: library.makeFunction(name: "draw")!)
        probe = try device.makeComputePipelineState(function: library.makeFunction(name: "probe")!)
    }

    func pixels(_ basis: simd_double3x3, centre: SIMD2<Double>, focal: Double, width: Int, height: Int, light: SIMD3<Double> = [1, 1, 1], falloff: Double = 0, shift: Double = 0, white: Double = 1e4) -> any MTLBuffer {
        let out = device.makeBuffer(length: width * height * 8, options: .storageModeShared)!
        func c(_ i: Int) -> SIMD4<Float> { SIMD4(SIMD3<Float>(basis[i]), 0) }
        var args = Args(c0: c(0), c1: c(1), c2: c(2), light: SIMD4(SIMD3<Float>(light), 1), centre: SIMD2<Float>(centre), focal: Float(focal), falloff: Float(falloff),
                        detail: Float(detail), softest: Float(soft), width: UInt32(width), height: UInt32(height), shift: Float(shift), white: Float(white))
        let commands = queue.makeCommandBuffer()!, e = commands.makeComputeCommandEncoder()!
        e.setComputePipelineState(draw); e.setBuffer(out, offset: 0, index: 0); e.setBytes(&args, length: MemoryLayout<Args>.stride, index: 1)
        e.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 8, depth: 1))
        e.endEncoding(); commands.commit(); commands.waitUntilCompleted()
        return out
    }

    /// `parallax` moves the nearer things sideways, as if the camera had changed place.
    func photo(_ s: Shot, parallax: Double = 0) -> CIImage {
        let b = pixels(s.turn, centre: [Double(s.width) / 2, Double(s.height) / 2], focal: s.focal, width: s.width, height: s.height, light: s.tint * exp2(s.stops), falloff: s.falloff, shift: parallax, white: s.white)
        return CIImage(bitmapData: Data(bytes: b.contents(), count: b.length), bytesPerRow: s.width * 8, size: CGSize(width: s.width, height: s.height), format: .RGBAh, colorSpace: CGColorSpace(name: CGColorSpace.extendedDisplayP3)!)
    }

    /// The world's true light at chosen spots. Each spot has the ray at its middle, and how the ray changes one pixel right and down.
    func light(at rays: [SIMD4<Float>]) -> [SIMD4<Float>] {
        let n = rays.count / 3, out = device.makeBuffer(length: n * 16, options: .storageModeShared)!
        let input = rays.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! }
        var args = SIMD2(Float(detail), Float(soft))
        let commands = queue.makeCommandBuffer()!, e = commands.makeComputeCommandEncoder()!
        e.setComputePipelineState(probe); e.setBuffer(out, offset: 0, index: 0); e.setBuffer(input, offset: 0, index: 1); e.setBytes(&args, length: 8, index: 2)
        e.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        e.endEncoding(); commands.commit(); commands.waitUntilCompleted()
        return Array(UnsafeBufferPointer(start: out.contents().bindMemory(to: SIMD4<Float>.self, capacity: n), count: n))
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Args { float4 c0, c1, c2, light; float2 centre; float focal, falloff, detail, softest; uint width, height; float shift, white; };
    static uint mixed(uint h) { h ^= h >> 16; h *= 0x7feb352d; h ^= h >> 15; h *= 0x846ca68b; return h ^ (h >> 16); }
    static float3 dice(int2 c, uint salt) {
        uint h = mixed(uint(c.x + 40000) + mixed(uint(c.y + 40000) + mixed(salt)));
        return float3(h & 1023, (h >> 10) & 1023, (h >> 20) & 1023) / 1023.0;
    }
    static float3 noise(float2 p, uint salt) {
        float2 f = floor(p), t = p - f; int2 c = int2(f); t = t * t * t * (t * (t * 6 - 15) + 10);
        return mix(mix(dice(c, salt), dice(c + int2(1, 0), salt), t.x), mix(dice(c + int2(0, 1), salt), dice(c + int2(1, 1), salt), t.x), t.y);
    }
    // Linear light. Texture and hard-edged blocks above, a perfectly smooth sky-like band below.
    static float3 world(float3 d, float detail, float softest, float shift) {
        float2 a = float2(atan2(d.x, d.z), atan2(d.y, length(d.xz))) * detail;      // in photo pixels
        float3 v = float3(0.30, 0.33, 0.38) + 0.10 * sin(float3(a.x / 900, a.x / 1100 + 1, a.x / 1300 + 2)) + 0.05 * a.y / 500;
        float busy = smoothstep(120, 60, a.y);
        a += fract(a.y / 180) < 0.5 ? shift : -shift;                       // near and far things slide apart when the camera moves
        float3 t = 0; float size = 256, strength = 0.22;
        for (uint o = 0; o < 8 && size >= max(softest, 3.0); o++, size *= 0.5, strength *= 0.75) t += strength * (noise(a / size, o) - 0.5);
        if (softest <= 4) { int2 c = int2(floor(a / 61)); float3 k = dice(c, 99); float2 in = a - float2(c) * 61;
            { float f = fract(a.y / 70); t += 0.12 * (smoothstep(0, 0.08, f) * smoothstep(0.43, 0.35, f) - 0.5); }     // long ledges, near and far, which no cut can avoid
            if (k.x > 0.45 && all(in > 6 + 14 * k.yz) && all(in < 58 - 16 * k.zy)) t += 0.35 * (dice(c, 7) - 0.45); }
        return max(v + busy * t, 0.004);
    }
    kernel void draw(device half4 *out [[buffer(0)]], constant Args &a [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
        float3x3 basis(a.c0.xyz, a.c1.xyz, a.c2.xyz); float3 sum = 0;
        for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++) {
            float2 p = (float2(g) - a.centre + (float2(i, j) + 0.5) / 4) / a.focal;
            sum += world(normalize(basis * float3(p, 1)), a.detail, a.softest, a.shift);
        }
        float2 r = (float2(g) + 0.5 - a.centre) / (0.5 * length(float2(a.width, a.height)));
        float3 v = min(sum / 16 * a.light.rgb * exp2(-a.falloff * dot(r, r)), a.white);
        out[g.y * a.width + g.x] = half4(half3(select(1.055 * pow(v, 1 / 2.4) - 0.055, v * 12.92, v <= 0.0031308)), 1);
    }
    kernel void probe(device float4 *out [[buffer(0)]], device const float4 *rays [[buffer(1)]], constant float2 &a [[buffer(2)]], uint g [[thread_position_in_grid]]) {
        float3 sum = 0;
        for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++) {
            float2 o = (float2(i, j) + 0.5) / 4 - 0.5;
            sum += world(normalize(rays[g * 3].xyz + o.x * rays[g * 3 + 1].xyz + o.y * rays[g * 3 + 2].xyz), a.x, a.y, 0);
        }
        out[g] = float4(sum / 16, 1);
    }
    """
}

func turned(pan: Double, tilt: Double = 0, roll: Double = 0) -> simd_double3x3 {      // degrees; x right, y down, z ahead
    func q(_ a: Double, _ axis: SIMD3<Double>) -> simd_quatd { simd_quatd(angle: a * .pi / 180, axis: axis) }
    return simd_double3x3(q(pan, [0, 1, 0]) * q(tilt, [1, 0, 0]) * q(roll, [0, 0, 1]))
}

/// What the numbers say about one stitched picture. Lengths are in pixels of a 7008-pixel photo, light in 0...1.
struct Verdict {
    var geometry = 0.0                     // how far a detail lands from where it should, between two photos
    var nearJoins = 0.0, elsewhere = 0.0   // difference from the true light
    var tone = 0.0                         // worst average error of any small area: a visible seam or step would show here
    var roughness = 0.0, levels = 0.0      // smooth areas: unevenness, and how many times more levels than 8 bits has
    var size = (0, 0)
    var light: [(got: Double, truth: Double, gotTop: Double, truthTop: Double)] = []      // green, and the brightest channel
}

func judge(_ made: Stitcher.Made, _ shots: [MadeUpWorld.Shot], _ world: MadeUpWorld) -> Verdict {
    var v = Verdict()
    v.size = (made.file.width, made.file.height)
    let vertical = made.canvas.vertical, shape = made.canvas.shape, scale = 7008 / Double(max(shots[0].width, shots[0].height))

    // Geometry: follow points from one photo to the other through the canvas, and through the truth.
    var sum = 0.0, count = 0.0
    for i in shots.indices { for j in shots.indices where j != i {
        for gy in 0...12 { for gx in 0...12 {
            let p = SIMD2(Double(shots[i].width * gx) / 12, Double(shots[i].height * gy) / 12)
            let ray = shots[j].turn.transpose * shots[i].turn * SIMD3((p.x - Double(shots[i].width) / 2) / shots[i].focal, (p.y - Double(shots[i].height) / 2) / shots[i].focal, 1)
            guard ray.z > 0.1 else { continue }
            let truth = SIMD2(ray.x / ray.z * shots[j].focal + Double(shots[j].width) / 2, ray.y / ray.z * shots[j].focal + Double(shots[j].height) / 2)
            guard truth.x > 0, truth.y > 0, truth.x < Double(shots[j].width), truth.y < Double(shots[j].height),
                  let found = made.frames[j].pixel(made.frames[i].canvas(p, on: shape), on: shape, margin: -50) else { continue }
            sum += simd_length_squared(found - truth); count += 1
        } }
    } }
    v.geometry = (sum / max(count, 1)).squareRoot() * scale

    // Light: look up the true light at a grid of spots all over the picture. Going through the photos keeps a lens
    // that is 0.1% off from counting as an error: it stretches the whole picture evenly, and nobody can see that.
    let step = max(3, Int((Double(made.area.width * made.area.height) / 50_000).squareRoot()))
    var spots: [(x: Int, y: Int)] = [], rays: [SIMD4<Float>] = []
    func ray(_ x: Double, _ y: Double) -> SIMD3<Double> {
        let a = made.canvas.angles(x + Double(made.area.x), y + Double(made.area.y))
        var sum = SIMD3<Double>.zero
        for (s, f) in zip(shots, made.frames) {
            if let p = f.pixel(a, on: shape) { sum += simd_normalize(s.turn * SIMD3((p.x - Double(s.width) / 2) / s.focal, (p.y - Double(s.height) / 2) / s.focal, 1)) }
        }
        return simd_normalize(sum)
    }
    for y in stride(from: 4, to: made.area.height - 4, by: step) { for x in stride(from: 4, to: made.area.width - 4, by: step) {
        let c = ray(Double(x) + 0.5, Double(y) + 0.5)
        spots.append((x, y)); rays += [c, ray(Double(x) + 1.5, Double(y) + 0.5) - c, ray(Double(x) + 0.5, Double(y) + 1.5) - c].map { SIMD4(SIMD3<Float>($0), 0) }
    } }
    let truth = world.light(at: rays)
    func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
    func coded(_ x: Double) -> Double { x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055 }
    func value(_ x: Int, _ y: Int) -> Double { Double(made.file.at(x, y).loadUnaligned(as: SIMD4<Float16>.self).y) }
    let got = spots.map { value($0.x, $0.y) }
    v.light = zip(spots, truth).map { p, t in
        let c = made.file.at(p.x, p.y).loadUnaligned(as: SIMD4<Float16>.self)
        return (linear(Double(c.y)), Double(t.y), linear(Double(max(c.x, c.y, c.z))), Double(max(t.x, t.y, t.z)))
    }
    let k = zip(got, truth).map { linear($0) / Double($1.y) }.sorted()[got.count / 2]                 // overall brightness is free
    // Close to a join: within a tenth of a photo of halfway between two neighbours.
    let middles = made.frames.map { $0.canvas($0.size / 2, on: shape) }.map { vertical ? $0.y : $0.x }.sorted()
    let start = vertical ? made.canvas.centre.y - Double(made.area.y) : made.canvas.centre.x - Double(made.area.x)
    let joins = zip(middles, middles.dropFirst()).map { ($0 + $1) / 2 * made.canvas.focal + start }, band = Double(max(shots[0].width, shots[0].height)) * 0.1
    var near = (0.0, 0.0), far = (0.0, 0.0), blocks: [SIMD2<Int>: (Double, Double)] = [:], levels = Set<Double>(), rough = (0.0, 0.0)
    let block = step * 8
    for (i, p) in spots.enumerated() {
        let e = got[i] - coded(Double(truth[i].y) * k)
        if joins.contains(where: { abs($0 - Double(vertical ? p.y : p.x)) < band }) { near.0 += e * e; near.1 += 1 } else { far.0 += e * e; far.1 += 1 }
        blocks[SIMD2(p.x / block, p.y / block), default: (0, 0)].0 += e; blocks[SIMD2(p.x / block, p.y / block)]!.1 += 1
        let d = simd_normalize(SIMD3<Double>(SIMD3(rays[i * 3].x, rays[i * 3].y, rays[i * 3].z)))
        if atan2(d.y, hypot(d.x, d.z)) * world.detail > 160 {              // the part of the world with no texture at all
            levels.insert(got[i])
            let bend = value(p.x - 1, p.y) + value(p.x + 1, p.y) - 2 * got[i]
            rough.0 += bend * bend; rough.1 += 1
        }
    }
    v.nearJoins = (near.0 / max(near.1, 1)).squareRoot(); v.elsewhere = (far.0 / max(far.1, 1)).squareRoot()
    v.tone = blocks.values.filter { $0.1 >= 32 }.map { abs($0.0 / $0.1) }.max() ?? 0
    v.levels = Double(levels.count) / max(1, ((levels.max() ?? 0) - (levels.min() ?? 0)) * 255); v.roughness = (rough.0 / max(rough.1, 1)).squareRoot()
    return v
}

@Suite(.serialized) struct StitchTests {
    static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])

    func shots(_ mm: Double, _ pans: [Double], width: Int = 1500, height: Int = 1000, stops: [Double] = [0, -1.0 / 3, 0.2], falloff: Double = 0.25) -> [MadeUpWorld.Shot] {
        pans.enumerated().map { i, p in
            .init(turn: turned(pan: p, tilt: [0.4, -0.3, 0.2][i % 3], roll: [0.3, -0.4, 0.5][i % 3]), width: width, height: height, mm: mm, stops: stops[i % stops.count], falloff: falloff)
        }
    }

    static let long = 1020, short = 680

    /// Neighbouring photos share `overlap` of their view.
    func sweep(_ mm: Double, overlap: Double, count: Int, upright: Bool = false) -> [MadeUpWorld.Shot] {
        let view = 2 * atan((upright ? 12 : 18) / mm) * 180 / .pi
        return shots(mm, (0..<count).map { Double($0) * view * (1 - overlap) }, width: upright ? Self.short : Self.long, height: upright ? Self.long : Self.short)
    }
    func expectClean(_ v: Verdict, _ made: Stitcher.Made) {
        #expect(v.geometry < 0.7, "\(v)")                 // under a pixel of a full-size photo
        #expect(v.nearJoins < max(0.006, v.elsewhere * 1.3), "\(v)")
        #expect(v.tone < 0.006, "\(v)")
        #expect(v.roughness < 0.001, "\(v)")             // 8 bits would give about 0.003
        #expect(v.levels > 2, "\(v)")
        #expect(made.quality > 0.9 && made.warnings.isEmpty, "\(made.quality) \(made.warnings)")
    }
    func stitch(_ shots: [MadeUpWorld.Shot], _ world: MadeUpWorld, tellFocal: Bool = true, parallax: [Double] = []) throws -> Stitcher.Made {
        try Stitcher().build(shots.enumerated().map { i, s in .init(image: world.photo(s, parallax: i < parallax.count ? parallax[i] : 0), focalLength35mm: tellFocal ? s.mm : nil) }, context: Self.context)
    }

    @Test(arguments: [(50.0, 0.20, 3), (135.0, 0.35, 2)]) func sidewaysSweepMatchesTheTruth(mm: Double, overlap: Double, count: Int) throws {
        let s = sweep(mm, overlap: overlap, count: count), shuffled = [s[1], s[0]] + s.dropFirst(2)
        let world = try MadeUpWorld(detail: s[0].focal)
        let made = try stitch(shuffled, world), v = judge(made, shuffled, world)
        expectClean(v, made)
        #expect(made.canvas.shape == (count == 3 ? .standing : .flat))
        #expect(!made.canvas.vertical && Double(made.file.width) > Double(Self.long * count) * 0.75)
    }

    @Test func uprightPhotos() throws {
        let s = sweep(50, overlap: 0.3, count: 2, upright: true), world = try MadeUpWorld(detail: s[0].focal)
        let made = try stitch(s, world), v = judge(made, s, world)
        expectClean(v, made)
    }

    /// Two photos fit on a flat canvas, where straight walls stay straight. Four go on a cylinder, which must say so.
    @Test(arguments: [(2, Canvas.Shape.flat), (4, .lying)]) func upAndDownSweep(count: Int, shape: Canvas.Shape) throws {
        let view = 2 * atan(12.0 / 50) * 180 / .pi, long = 720, short = long * 2 / 3
        let s = (0..<count).map { MadeUpWorld.Shot(turn: turned(pan: Double($0) * 0.5, tilt: Double($0) * view * 0.8), width: long, height: short, mm: 50, stops: Double($0 % 2) * 0.3) }
        let world = try MadeUpWorld(detail: s[0].focal), made = try stitch(s, world), v = judge(made, s, world)
        #expect(made.canvas.vertical && made.canvas.shape == shape && made.file.height > short * count * 3 / 4)
        #expect(v.geometry < 0.7 && v.nearJoins < 0.008 && v.tone < 0.008, "\(v)")
        #expect(made.warnings.contains { $0.contains("Upright lines curve") } == (shape == .lying), "\(made.warnings)")
    }

    @Test func worksWithoutKnowingTheLensAndLeavesNoEmptyCorners() async throws {
        let s = sweep(50, overlap: 0.3, count: 2), world = try MadeUpWorld(detail: s[0].focal)
        let made = try stitch(s, world, tellFocal: false), v = judge(made, s, world)
        #expect(v.geometry < 2 && v.nearJoins < 0.01, "\(v)")
        let image = try made.file.image(PixelRect(x: 0, y: 0, width: made.file.width, height: made.file.height)), e = image.extent
        #expect(e.origin == .zero && e.width > 1550 && e.height > 580)
        for corner in [CGPoint(x: 0, y: 0), CGPoint(x: e.width - 8, y: 0), CGPoint(x: 0, y: e.height - 8), CGPoint(x: e.width - 8, y: e.height - 8)] {
            var got = [Float](repeating: 0, count: 8 * 8 * 4)
            Self.context.render(image, toBitmap: &got, rowBytes: 8 * 16, bounds: CGRect(origin: corner, size: CGSize(width: 8, height: 8)), format: .RGBAf, colorSpace: PixelFile.space)
            #expect(stride(from: 0, to: got.count, by: 4).allSatisfy { got[$0 + 1] > 0.05 && got[$0 + 3] == 1 })
        }
    }

    /// What `FilmLook.linear(raw:)` gives: plain light, highlights well above 1, and blown-out areas flat at its white.
    @Test func plainLightFromRawsKeepsItsHighlights() throws {
        var s = sweep(50, overlap: 0.3, count: 2)
        for i in s.indices { s[i].tint = [9, 9, 9]; s[i].white = FilmLook.white(); s[i].stops = [0, -1.0 / 3][i]; s[i].falloff = 0 }
        let world = try MadeUpWorld(detail: s[0].focal), made = try stitch(s, world), v = judge(made, s, world)
        #expect(v.geometry < 0.7 && made.quality > 0.9 && made.warnings.isEmpty, "\(v.geometry) \(made.quality) \(made.warnings)")
        // Light no photo blew out matches from end to end, also between 1 and white.
        let seen = v.light.filter { $0.truthTop * 9 < 0.75 * FilmLook.white() }, bright = seen.filter { $0.got > 1.5 }
        let k = seen.map { $0.got / $0.truth }.sorted()[seen.count / 2]
        for part in [seen, bright] {
            let miss = part.map { abs(log2($0.got / $0.truth / k)) }.sorted()
            #expect(part.count > 3000 && miss[part.count / 2] < 0.01 && miss[part.count * 95 / 100] < 0.05, "\(part.count) \(miss[part.count / 2]) \(miss[part.count * 95 / 100])")
        }
        // What every photo blew out is still white, so the film look doesn't turn it grey.
        let blown = v.light.filter { $0.truthTop * 9 * exp2(-1.0 / 3) > 1.05 * FilmLook.white() }
        #expect(blown.count > 50 && blown.allSatisfy { $0.gotTop > 0.97 * FilmLook.white() }, "\(blown.count) \(blown.map(\.gotTop).min() ?? 0)")
    }

    @Test func softBackground() throws {
        let s = sweep(135, overlap: 0.35, count: 2), world = try MadeUpWorld(detail: s[0].focal, soft: 16)
        let made = try stitch(s, world), v = judge(made, s, world)
        #expect(v.nearJoins < 0.006 && v.tone < 0.006, "\(v)")
    }

    @Test func photosThatDontOverlapAreRefused() throws {
        var s = sweep(50, overlap: 0.3, count: 2); s[1].turn = turned(pan: 120)
        let world = try MadeUpWorld(detail: s[0].focal)
        #expect(throws: Stitcher.Failure.noOverlap) { try stitch(s, world) }
    }

    @Test func movingTheCameraIsCaughtAtTheJoin() throws {
        let s = sweep(50, overlap: 0.3, count: 2), world = try MadeUpWorld(detail: s[0].focal)
        // Near and far things have slid apart: what stepping sideways between shots does.
        // How bad it looks depends on where the cut can run, so it is refused or comes with a warning, but never passes in silence.
        for apart in [4.0, 8, 13, 20, 30, 40, 60] {
            do { #expect(try !stitch(s, world, parallax: [0, apart]).warnings.isEmpty, "\(apart)") } catch { #expect(error as? Stitcher.Failure == .badJoin, "\(apart)") }
        }
        // A hand that moves a little looks much like a longer lens, but the lens is known.
        let little = try stitch(s, world, parallax: [0, 1])
        #expect(abs(little.frames[0].focal / s[0].focal - 1) < 0.01 && little.warnings.isEmpty, "\(little.frames[0].focal / s[0].focal) \(little.warnings)")
    }

    /// Core Image asks for a row or column beyond the edge when the picture is scaled, as for the XPan preview.
    /// Reading that from the file crashed the app, or let in pixels from outside the crop.
    @Test(arguments: [0.95, 0.7, 0.4]) func scalingAStitchedPictureStaysInsideIt(scale: Double) throws {
        let file = try PixelFile(width: 700, height: 673, strip: 256), crop = PixelRect(x: 9, y: 9, width: 682, height: 655)
        for y in 0..<file.height { for x in 0..<file.width {
            let inside = x >= crop.x && y >= crop.y && x < crop.maxX && y < crop.maxY
            file.at(x, y).storeBytes(of: inside ? SIMD4<Float16>(0.25, 0.25, 0.25, 1) : SIMD4(9, 9, 9, 1), as: SIMD4<Float16>.self)
        } }
        let small = try file.image(crop).transformed(by: .init(scaleX: scale, y: scale)), e = small.extent.integral
        var got = [Float](repeating: 0, count: Int(e.width * e.height) * 4)
        Self.context.render(small, toBitmap: &got, rowBytes: Int(e.width) * 16, bounds: e, format: .RGBAf, colorSpace: PixelFile.space)
        #expect(got.max()! < 1.01 && abs(got[(Int(e.height) / 2 * Int(e.width) + Int(e.width) / 2) * 4] - 0.25) < 0.001)
    }

    @Test func plainPhotosAndWrongCountsAreRefused() async throws {
        let flat = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 900, height: 600))
        await #expect(throws: Stitcher.Failure.tooPlain) { try await Stitcher().stitch([.init(image: flat), .init(image: flat)], context: Self.context) }
        await #expect(throws: Stitcher.Failure.count(1)) { try await Stitcher().stitch([.init(image: flat)], context: Self.context) }
        await #expect(throws: Stitcher.Failure.count(25)) { try await Stitcher().stitch(.init(repeating: .init(image: flat), count: 25), context: Self.context) }
    }

    @Test func savedPicturesKeepTheirTagsAndEdges() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "saved-\(UUID().uuidString).heic"); defer { try? FileManager.default.removeItem(at: url) }
        let picture = CIImage(color: CIColor(red: 0.8, green: 0.6, blue: 0.4)).cropped(to: CGRect(x: 0, y: 0, width: 901.4, height: 610.7))      // scaling leaves odd sizes like these
        try PhotoFile.write(picture, to: url, metadata: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifFocalLenIn35mmFilm: 50], kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"]], context: Self.context)
        let p = CGImageSourceCopyPropertiesAtIndex(try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), 0, nil) as? [CFString: Any] ?? [:]
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any], gps = p[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        #expect(p[kCGImagePropertyDepth] as? Int == 10 && p[kCGImagePropertyProfileName] as? String == "Display P3" && p[kCGImagePropertyOrientation] as? Int == 1)
        #expect(exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? Int == 50 && exif?[kCGImagePropertyExifPixelXDimension] as? Int == 902 && gps?[kCGImagePropertyGPSLatitude] as? Double == 12.5)
        let back = try PhotoFile.open(url)
        #expect(back.extent.size == CGSize(width: 902, height: 611))
        var corner = [Float](repeating: 0, count: 4), middle = corner
        Self.context.render(back, toBitmap: &corner, rowBytes: 16, bounds: CGRect(x: 901, y: 610, width: 1, height: 1), format: .RGBAf, colorSpace: PixelFile.space)
        Self.context.render(back, toBitmap: &middle, rowBytes: 16, bounds: CGRect(x: 450, y: 300, width: 1, height: 1), format: .RGBAf, colorSpace: PixelFile.space)
        #expect(zip(corner, middle).allSatisfy { abs($0 - $1) < 0.02 }, "\(corner) \(middle)")
    }

    // MARK: full size, by hand
    //   STITCH_DIR=/tmp/x STITCH_MAKE=3 swift test -c release -Xswiftc -enable-testing --filter fullSize     (draws 33 MP photos)
    //   STITCH_DIR=/tmp/x swift test -c release -Xswiftc -enable-testing --filter fullSize                   (stitches them)

    static let folder = ProcessInfo.processInfo.environment["STITCH_DIR"].map { URL(filePath: $0) }

    @Test(.enabled(if: folder != nil)) func fullSize() async throws {
        let folder = Self.folder!, mm = Double(ProcessInfo.processInfo.environment["STITCH_MM"] ?? "50")!
        func all(_ n: Int) -> [MadeUpWorld.Shot] {
            let step = 2 * atan(18 / mm) * 180 / .pi * 0.72
            return shots(mm, (0..<n).map { Double($0) * step }, width: 7008, height: 4672)
        }
        let world = try MadeUpWorld(detail: all(2)[0].focal)
        if let n = ProcessInfo.processInfo.environment["STITCH_MAKE"].flatMap(Int.init) {
            for (i, s) in all(n).enumerated() { try PhotoFile.write(world.photo(s), to: folder.appending(path: "\(i).heic"), metadata: [:], context: Self.context, quality: 0.98) }
            return
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains(/^[0-9]\.heic$/) }.sorted { $0.path < $1.path }
        print("before", Self.peak(), "MB")
        let start = Date.now
        // The pool matters: without it the opened photos, about 100 MB each once decoded, stay until this function ends.
        let made = try autoreleasepool { try Stitcher().build(files.map { .init(image: try PhotoFile.open($0), focalLength35mm: mm) }, context: Self.context) }
        print("stitched", files.count, "in", Date.now.timeIntervalSince(start), "s, peak", Self.peak(), "MB")
        let out = folder.appending(path: "out.heic"), whole = try made.file.image(PixelRect(x: 0, y: 0, width: made.file.width, height: made.file.height))
        try PhotoFile.write(whole, to: out, metadata: [:], context: Self.context)
        print("written at", Date.now.timeIntervalSince(start), "s, peak", Self.peak(), "MB")
        let back = try PhotoFile.open(out)
        #expect(back.extent.size == whole.extent.size)
        var worst: Float = 0
        for x in stride(from: 0, to: made.file.width - 64, by: 1499) {       // the saved file holds the same picture, all the way across
            var got = [Float](repeating: 0, count: 64 * 64 * 4), mean: (Float, Float) = (0, 0)
            Self.context.render(back, toBitmap: &got, rowBytes: 64 * 16, bounds: CGRect(x: x, y: made.file.height - 2064, width: 64, height: 64), format: .RGBAf, colorSpace: PixelFile.space)
            for r in 0..<64 { for c in 0..<64 { mean.0 += got[(r * 64 + c) * 4 + 1]; mean.1 += Float(made.file.at(x + c, 2000 + r).loadUnaligned(as: SIMD4<Float16>.self).y) } }
            worst = max(worst, abs(mean.0 - mean.1) / 4096)
        }
        print("saved file differs by at most", worst)
        var v = judge(made, all(files.count), world); v.light = []
        print(v, "quality", made.quality, made.report, "peak", Self.peak(), "MB")
    }

    // MARK: real photos, by hand
    //   REAL_DIR=/path/to/sets REAL_OUT=/tmp/y swift test --filter realPhotos          (one folder of overlapping photos per set)
    // A folder may hold `mm.txt` with the 35mm focal length; otherwise it comes from the photos, or is worked out.

    static let real = ProcessInfo.processInfo.environment["REAL_DIR"].map { URL(filePath: $0) }

    @Test(.enabled(if: real != nil)) func realPhotos() throws {
        let files = FileManager.default, out = URL(filePath: ProcessInfo.processInfo.environment["REAL_OUT"]!)
        for set in try files.contentsOfDirectory(at: Self.real!, includingPropertiesForKeys: [.isDirectoryKey]).filter(\.hasDirectoryPath).sorted(by: { $0.path < $1.path }) {
            let photos = try files.contentsOfDirectory(at: set, includingPropertiesForKeys: nil).filter { ["jpg", "heic", "hif", "arw"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
            let told = (try? String(contentsOf: set.appending(path: "mm.txt"), encoding: .utf8)).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            do { try autoreleasepool {
                let made = try Stitcher().build(photos.map {
                    let exif = PhotoFile.metadata($0)[kCGImagePropertyExifDictionary] as? [CFString: Any]
                    return .init(image: try PhotoFile.open($0), focalLength35mm: told ?? exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? Double)
                }, context: Self.context)
                try PhotoFile.write(try made.file.image(PixelRect(x: 0, y: 0, width: made.file.width, height: made.file.height)), to: out.appending(path: set.lastPathComponent + ".heic"), metadata: [:], context: Self.context)
                print("REAL", set.lastPathComponent, photos.count, "stitched", made.file.width, "x", made.file.height, "quality", made.quality, made.report, made.warnings)
            } } catch { print("REAL", set.lastPathComponent, photos.count, "refused:", error) }
        }
    }

    /// The most memory this process has used, as iOS counts it.
    static func peak() -> Int {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Int(info.ledger_phys_footprint_peak >> 20)
    }
}
