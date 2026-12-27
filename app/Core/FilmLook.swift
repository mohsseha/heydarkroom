import CoreImage
import Foundation
import Metal
import Synchronization

/// Fujifilm's film simulations on a Sony raw file.
///
/// Raw → scene-linear Rec.2020 (which is F-Gamut) → F-Log2 → Fuji's own table → gamma 2.2 display → back to linear.
/// Everything is colour managed inside, so it works in any CIContext that draws with Metal.
public enum FilmLook {
    /// Lifts Apple's plain linear raw to where Fuji's tables expect it. Measured on A7 IV samples; a grey card would settle it.
    public static let defaultExposure = 1.1
    /// How bright blown-out white is in `linear(raw:)`. Apple's linear A7 IV raw puts it at 2.3 before the exposure lift.
    public static func white(at exposure: Double = defaultExposure) -> Double { 2.3 * exp2(exposure) }
    static let linear2020 = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

    /// The finished look, full size, starting at (0,0).
    public static func develop(raw: URL, film: Film, shelf: FilmShelf, exposure: Double = defaultExposure, fitting: Double? = nil) throws -> CIImage {
        try apply(to: linear(raw: raw, exposure: exposure, fitting: fitting), film: film, shelf: shelf, clip: white(at: exposure))
    }

    /// The raw as plain light: 0.18 is mid grey, highlights go above 1. Stitch these, then call `apply`.
    /// `fitting` limits the longest side, for a quick look on screen.
    public static func linear(raw url: URL, exposure: Double = defaultExposure, fitting: Double? = nil) throws -> CIImage {
        guard let raw = CIRAWFilter(imageURL: url) else { throw DarkroomError.unreadable(url.lastPathComponent) }
        // The numbers here were measured with decoder 8. A newer one could shift them, so it's pinned.
        guard let version = [CIRAWDecoderVersion.version8, .version8DNG].first(where: raw.supportedDecoderVersions.contains) else {
            throw FilmError.unsupportedRaw(url.lastPathComponent)
        }
        raw.decoderVersion = version
        // Apple's look off (WWDC21 "Capture and process ProRAW images").
        raw.baselineExposure = 0; raw.shadowBias = 0; raw.boostAmount = 0; raw.localToneMapAmount = 0
        raw.isGamutMappingEnabled = false                        // on, it cuts highlights off at 1
        raw.isHighlightRecoveryEnabled = true                    // off, blown areas turn magenta
        raw.exposure = Float(exposure)
        raw.isLensCorrectionEnabled = raw.isLensCorrectionSupported
        // Apple's full sharpening nearly doubled the noise in smooth areas; 60 % keeps most of the bite.
        // Noise reduction stays at Apple's choice for each picture: at ISO 250 changing it made almost no difference.
        raw.sharpnessAmount *= 0.6
        if let fitting { raw.scaleFactor = Float(min(1, fitting / max(raw.nativeSize.width, raw.nativeSize.height))) }
        guard let image = raw.outputImage, !image.extent.isEmpty, !image.extent.isInfinite else { throw DarkroomError.unreadable(url.lastPathComponent) }
        return image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    /// The same look for any linear picture, such as a stitch of `linear(raw:)` frames.
    /// `clip` is how bright blown-out white is in it; nil leaves highlights exactly as Fuji's table has them.
    public static func apply(to linear: CIImage, film: Film, shelf: FilmShelf, clip: Double? = white()) throws -> CIImage {
        try apply(to: linear, table: FilmTable.load(film, from: shelf), clip: clip)
    }

    /// APPROXIMATE. For when the camera only saved a HEIF or JPEG. The camera has already baked in its own contrast and
    /// thrown away the brightest detail, so this estimates the light back and won't match `develop`. Use the raw if there is one.
    /// `fitting` makes a small one: scaled down before the work, not after.
    public static func approximate(finished url: URL, film: Film, shelf: FilmShelf, strength: Double = 1, fitting: Double? = nil, tuned: (CIImage) throws -> CIImage = { $0 }) throws -> CIImage {
        let (light, picture) = try estimated(finished: url, fitting: fitting)
        let look = try apply(to: tuned(light), film: film, shelf: shelf)
        guard strength < 1 else { return look }
        return look.applyingFilter("CIMix", parameters: [kCIInputBackgroundImageKey: picture, "inputAmount": max(strength, 0)])
    }
    /// The light a finished picture was made from, as far as it can be told, and the picture itself.
    static func estimated(finished url: URL, fitting: Double? = nil) throws -> (light: CIImage, picture: CIImage) {
        guard var picture = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]), !picture.extent.isEmpty else {
            throw DarkroomError.unreadable(url.lastPathComponent)
        }
        let isHLG = picture.colorSpace?.name == CGColorSpace.itur_2100_HLG
        // HLG: work on the stored signal itself. Core Image's own conversion may add a display adjustment.
        guard var signal = isHLG ? CIImage(contentsOf: url, options: [.applyOrientationProperty: true, .colorSpace: NSNull()])
                                 : picture.matchedFromWorkingSpace(to: linear2020) else { throw FilmError.graphics("colour conversion failed") }
        if let fitting {
            func upright(_ image: CIImage) -> CIImage { image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY)) }
            picture = PhotoFile.shrink(upright(picture), to: fitting); signal = PhotoFile.shrink(upright(signal), to: fitting)
        }
        let undo = isHLG ? "undoHLG" : "undoCamera"
        try FilmGPU.check([undo], source: FilmStage.source)
        let light = try FilmStage.apply(withExtent: picture.extent, inputs: [signal], arguments: ["kernel": undo])
        guard let light = light.matchedToWorkingSpace(from: linear2020) else { throw FilmError.graphics("colour conversion failed") }
        return (light, picture)
    }

    /// The same for finished photos that were joined first.
    static func approximate(joined: CIImage, film: Film, shelf: FilmShelf, tuned: (CIImage) throws -> CIImage = { $0 }) throws -> CIImage {
        // The camera's own picture ends at white, so its joined version does too.
        let flat = joined.applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0), "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
        try FilmGPU.check(["undoCamera"], source: FilmStage.source)
        guard let signal = flat.matchedFromWorkingSpace(to: linear2020),
              let light = try FilmStage.apply(withExtent: joined.extent, inputs: [signal], arguments: ["kernel": "undoCamera"]).matchedToWorkingSpace(from: linear2020) else { throw FilmError.graphics("colour conversion failed") }
        return try apply(to: tuned(light), film: film, shelf: shelf)
    }

    static func apply(to linear: CIImage, table: FilmTable, clip: Double?) throws -> CIImage {
        guard let light = linear.matchedFromWorkingSpace(to: linear2020) else { throw FilmError.graphics("colour conversion failed") }
        try FilmGPU.check(["filmLook"], source: FilmStage.source)
        let shoulder = shoulder(clip: clip)
        let look = try FilmStage.apply(withExtent: linear.extent, inputs: [light], arguments: [
            "kernel": "filmLook", "table": table, "shoulder": CIVector(x: shoulder.start, y: shoulder.end, z: shoulder.lift)])
        guard let done = look.matchedToWorkingSpace(from: linear2020) else { throw FilmError.graphics("colour conversion failed") }
        return done
    }

    // Fuji's tables reach pure white about 6.4 stops over mid grey. An A7 IV clips sooner, so blown skies would come out
    // light grey. From `shoulderStart` up, brightness is eased so that the sensor's white becomes the table's white.
    static let shoulderStart = 1.5, tableWhite = 6.4
    static func shoulder(clip: Double?) -> (start: Double, end: Double, lift: Double) {
        guard let clip else { return (shoulderStart, shoulderStart + 1, 0) }
        let end = max(log2(clip / 0.18), shoulderStart + 1)
        return (shoulderStart, end, max(0, tableWhite - end))
    }

    // Fujifilm F-Log2 Data Sheet Ver.1.1. 0.18 → 400/1023.
    static func encode(_ x: Double) -> Double { x >= 0.000889 ? 0.245281 * log10(5.555556 * x + 0.064829) + 0.384316 : 8.799461 * x + 0.092864 }
    static func decode(_ y: Double) -> Double { y >= 0.100686685370811 ? (pow(10, (y - 0.384316) / 0.245281) - 0.064829) / 5.555556 : (y - 0.092864) / 8.799461 }
}

/// A table on the graphics chip, kept at full float precision. (CIColorCube rounds tables to 8 bits.)
final class FilmTable: NSObject, @unchecked Sendable {
    let cube: CubeFile
    private let textures = Mutex<[UInt64: any MTLTexture]>([:])
    init(_ cube: CubeFile) { self.cube = cube }

    private struct Key: Hashable { let path: String, changed: Date? }
    private static let loaded = Mutex<[Film: (Key, FilmTable)]>([:])
    static func load(_ film: Film, from shelf: FilmShelf) throws -> FilmTable {
        guard let url = shelf.file(for: film) else { throw FilmError.missing(film) }
        let key = Key(path: url.path, changed: try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        if let (old, table) = loaded.withLock({ $0[film] }), old == key { return table }
        let table = FilmTable(try film.recipe.map { try load(film.fujis, from: shelf).cube.changed(by: $0) } ?? CubeFile(contentsOf: url))
        loaded.withLock { $0[film] = (key, table) }
        return table
    }

    func texture(on device: any MTLDevice) throws -> any MTLTexture {
        try textures.withLock { made in
            if let ready = made[device.registryID] { return ready }
            let n = cube.size, d = MTLTextureDescriptor()
            d.textureType = .type3D; d.pixelFormat = .rgba32Float; d.usage = .shaderRead
            (d.width, d.height, d.depth) = (n, n, n)
            guard let texture = device.makeTexture(descriptor: d) else { throw FilmError.graphics("no memory for the colour table") }
            var rgba = [Float](repeating: 1, count: n * n * n * 4)
            for i in 0..<n * n * n { for c in 0..<3 { rgba[i * 4 + c] = cube.values[i * 3 + c] } }
            rgba.withUnsafeBytes {
                texture.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0,
                                withBytes: $0.baseAddress!, bytesPerRow: n * 16, bytesPerImage: n * n * 16)
            }
            made[device.registryID] = texture
            return texture
        }
    }
}

/// Compiles our small Metal programs on the device the first time they're needed. A Swift package can't ship them
/// ready-made without Xcode's separate Metal toolchain, and this also works in the simulator.
enum FilmGPU {
    private static let made = Mutex<[String: any MTLComputePipelineState]>([:])
    static func pipeline(_ name: String, source: String, on device: any MTLDevice) throws -> any MTLComputePipelineState {
        try made.withLock { made in
            let key = "\(device.registryID)/\(name)"
            if let ready = made[key] { return ready }
            let options = MTLCompileOptions(); options.mathMode = .safe
            guard let program = try device.makeLibrary(source: source, options: options).makeFunction(name: name) else { throw FilmError.graphics("missing \(name)") }
            let pipeline = try device.makeComputePipelineState(function: program)
            made[key] = pipeline
            return pipeline
        }
    }

    /// Core Image only runs our programs while saving, where a failure is easy to miss. This finds trouble first.
    static func check(_ names: [String], source: String) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw FilmError.graphics("it has no Metal graphics") }
        for name in names { _ = try pipeline(name, source: source, on: device) }
    }

    /// Runs one program over one tile of the picture.
    static func run(_ name: String, source: String, inputs: [any CIImageProcessorInput], output: any CIImageProcessorOutput,
                    setUp: (any MTLComputeCommandEncoder) throws -> Void) throws {
        guard let commands = output.metalCommandBuffer, let target = output.metalTexture else { throw FilmError.graphics("Metal isn't available") }
        let pipeline = try pipeline(name, source: source, on: commands.device)
        guard let encoder = commands.makeComputeCommandEncoder() else { throw FilmError.graphics("Metal is busy") }
        defer { encoder.endEncoding() }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(target, index: 0)
        let to = output.region
        for (i, input) in inputs.enumerated() {
            guard let texture = input.metalTexture else { throw FilmError.graphics("a tile is missing") }
            encoder.setTexture(texture, index: i + 1)
            // Tiles can have different edges. Core Image counts up from the bottom, textures count down from the top.
            var shift = SIMD2<Int32>(Int32(to.minX - input.region.minX), Int32(input.region.maxY - to.maxY))
            encoder.setBytes(&shift, length: 8, index: i + 1)
        }
        try setUp(encoder)
        let group = MTLSize(width: pipeline.threadExecutionWidth, height: pipeline.maxTotalThreadsPerThreadgroup / pipeline.threadExecutionWidth, depth: 1)
        let size = MTLSize(width: Int(to.width), height: Int(to.height), depth: 1)
        encoder.dispatchThreadgroups(MTLSize(width: (size.width + group.width - 1) / group.width, height: (size.height + group.height - 1) / group.height, depth: 1),
                                     threadsPerThreadgroup: group)
    }
}

/// One pass over the picture, pixel by pixel.
final class FilmStage: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class func process(with inputs: [any CIImageProcessorInput]?, arguments: [String: Any]?, output: any CIImageProcessorOutput) throws {
        guard let name = arguments?["kernel"] as? String else { throw FilmError.graphics("missing settings") }
        try FilmGPU.run(name, source: source, inputs: inputs ?? [], output: output) { encoder in
            guard let table = arguments?["table"] as? FilmTable, let s = arguments?["shoulder"] as? CIVector else { return }
            encoder.setTexture(try table.texture(on: encoder.device), index: 2)
            var shoulder = SIMD4<Float>(Float(s.x), Float(s.y), Float(s.z), 0)
            encoder.setBytes(&shoulder, length: 16, index: 2)
        }
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    static float3 flog2(float3 x) {
        return select(8.799461f * x + 0.092864f, 0.245281f * log10(max(5.555556f * x + 0.064829f, 1e-9f)) + 0.384316f, x >= 0.000889f);
    }

    // Tetrahedral: greys only ever mix grey entries, so neutral stays neutral.
    static float3 lookUp(texture3d<float, access::read> table, float3 code) {
        float last = table.get_width() - 1;
        float3 p = saturate(code) * last, b = min(floor(p), last - 1), f = p - b;
        uint3 at = uint3(b), one, two;
        if (f.x >= f.y) {
            if (f.y >= f.z)      { one = uint3(1,0,0); two = uint3(1,1,0); }
            else if (f.x >= f.z) { one = uint3(1,0,0); two = uint3(1,0,1); }
            else                 { one = uint3(0,0,1); two = uint3(1,0,1); }
        } else {
            if (f.z >= f.y)      { one = uint3(0,0,1); two = uint3(0,1,1); }
            else if (f.z >= f.x) { one = uint3(0,1,0); two = uint3(0,1,1); }
            else                 { one = uint3(0,1,0); two = uint3(1,1,0); }
        }
        float hi = max3(f.x, f.y, f.z), lo = min3(f.x, f.y, f.z), mid = f.x + f.y + f.z - hi - lo;
        return (1 - hi) * table.read(at).rgb + (hi - mid) * table.read(at + one).rgb
             + (mid - lo) * table.read(at + two).rgb + lo * table.read(at + 1).rgb;
    }

    constant float3x3 rec709to2020 = float3x3(float3(0.6274038959f, 0.0690972894f, 0.0163914389f),
                                              float3(0.3292830384f, 0.9195403951f, 0.0880133079f),
                                              float3(0.0433130657f, 0.0113623156f, 0.8955952532f));
    constant float3x3 rec2020to709 = float3x3(float3(1.6604910021f, -0.1245504745f, -0.0181507634f),
                                              float3(-0.5876411388f, 1.1328998971f, -0.1005788980f),
                                              float3(-0.0728498633f, -0.0083494226f, 1.1187296614f));

    static bool outside(texture2d<float, access::write> t, uint2 p) { return p.x >= t.get_width() || p.y >= t.get_height(); }

    kernel void filmLook(texture2d<float, access::write> out [[texture(0)]], texture2d<float, access::read> in [[texture(1)]],
                         texture3d<float, access::read> table [[texture(2)]], constant int2 &shift [[buffer(1)]],
                         constant float4 &shoulder [[buffer(2)]], uint2 p [[thread_position_in_grid]]) {
        if (outside(out, p)) return;
        float4 c = in.read(uint2(int2(p) + shift));
        float3 light = c.a > 0 ? c.rgb / c.a : float3(0);
        float stops = log2(max(dot(light, float3(0.2627f, 0.6780f, 0.0593f)), 1e-6f) / 0.18f);
        float t = saturate((stops - shoulder.x) / (shoulder.y - shoulder.x));
        light *= exp2(shoulder.z * t * t);
        float3 screen = pow(lookUp(table, flog2(light)), 2.2f);     // Fuji's white paper: view at gamma 2.2
        out.write(float4(rec709to2020 * screen * c.a, c.a), p);
    }

    // ---- Approximate paths for finished HEIF and JPEG files ----

    // BT.2100 HLG signal back to light. 3.75 puts mid grey (38 % signal, ITU-R BT.2408) at 0.18.
    kernel void undoHLG(texture2d<float, access::write> out [[texture(0)]], texture2d<float, access::read> in [[texture(1)]],
                        constant int2 &shift [[buffer(1)]], uint2 p [[thread_position_in_grid]]) {
        if (outside(out, p)) return;
        float4 c = in.read(uint2(int2(p) + shift));
        float3 v = saturate(c.rgb);
        float3 light = select((exp((v - 0.55991073f) / 0.17883277f) + 0.28466892f) / 12, v * v / 3, v <= 0.5f);
        out.write(float4(light * 3.75f, 1), p);
    }

    // How the A7 IV's own JPEG turns light into brightness: screen value (gamma 2.2) for each stop around mid grey.
    // Measured from the greys of two public raws and the JPEGs inside them (one scene); -6 is a guess.
    constant float curveStops[] = { -6, -4, -3, -2, -1, 0, 1, 2, 3, 4, 4.8f };
    constant float curveScreen[] = { 0.034f, 0.064f, 0.091f, 0.150f, 0.269f, 0.466f, 0.673f, 0.842f, 0.920f, 0.967f, 1 };
    static float undo(float v) {
        if (v <= curveScreen[0]) return v / curveScreen[0] * 0.18f * exp2(curveStops[0]);
        uint i = 1;
        while (i + 1 < sizeof(curveScreen) / sizeof(float) && v > curveScreen[i]) i++;
        return 0.18f * exp2(mix(curveStops[i - 1], curveStops[i], (v - curveScreen[i - 1]) / (curveScreen[i] - curveScreen[i - 1])));
    }
    kernel void undoCamera(texture2d<float, access::write> out [[texture(0)]], texture2d<float, access::read> in [[texture(1)]],
                           constant int2 &shift [[buffer(1)]], uint2 p [[thread_position_in_grid]]) {
        if (outside(out, p)) return;
        float4 c = in.read(uint2(int2(p) + shift));
        float3 v = pow(saturate(rec2020to709 * c.rgb), 1 / 2.2f);
        out.write(float4(rec709to2020 * float3(undo(v.x), undo(v.y), undo(v.z)), 1), p);
    }
    """
}
