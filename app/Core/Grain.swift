import CoreImage
import Foundation
import Metal

/// Film grain, added last, once the picture has its final size.
///
/// Strongest in the mid tones and gone at pure black and white, like a print. Its size follows the long edge, so the same
/// photo looks equally grainy at any size. The same seed always gives exactly the same grain.
public enum Grain {
    /// `strength` is the grain's spread at mid grey as a fraction of full brightness: 0.015 is fine, 0.04 is coarse.
    /// `monochrome` uses one grain for all three colours. Use it for black and white.
    public static func add(to image: CIImage, strength: Double = 0.025, seed: UInt32, monochrome: Bool = false) throws -> CIImage {
        let extent = image.extent.integral
        guard strength > 0, !extent.isEmpty, !extent.isInfinite else { return image }
        let screen = CGColorSpace(name: CGColorSpace.extendedDisplayP3)!
        guard let shown = image.matchedFromWorkingSpace(to: screen) else { throw FilmError.graphics("colour conversion failed") }
        try FilmGPU.check(["grainRows", "grainMix"], source: source)

        let sigma = max(extent.width, extent.height) / 4000
        let fine = Self.blur(sigma), coarse = Self.blur(sigma * 2)
        func rows(_ blur: [Float], _ salt: UInt32) throws -> CIImage {
            let reach = blur.count / 2
            return try GrainRows.apply(withExtent: extent.insetBy(dx: 0, dy: -CGFloat(reach)), inputs: nil, arguments: [
                "blur": Self.data(blur), "seed": Int(seed ^ salt), "x": Int(extent.minX), "y": Int(extent.minY)])
        }
        let grainy = try GrainMix.apply(withExtent: extent, inputs: [shown, rows(fine, 0), rows(coarse, 0x9E37_79B9)], arguments: [
            "fine": Self.data(fine), "coarse": Self.data(coarse), "strength": strength, "own": monochrome ? 0.0 : 0.2])
        guard let done = grainy.matchedToWorkingSpace(from: screen) else { throw FilmError.graphics("colour conversion failed") }
        return done.settingProperties(image.properties)
    }

    /// The first use compiles the programs, which takes a moment on a phone.
    static func warmUp() throws { try FilmGPU.check(["grainRows", "grainMix"], source: source); try FilmGPU.check(["filmLook"], source: FilmStage.source) }

    /// One side of a round blur, scaled so the noise keeps a spread of exactly 1 whatever its size.
    static func blur(_ sigma: Double) -> [Float] {
        let reach = max(1, Int((3 * sigma).rounded(.up)))
        let bell = (-reach...reach).map { exp(-Double($0 * $0) / (2 * max(sigma * sigma, 0.01))) }
        let power = sqrt(bell.reduce(0) { $0 + $1 * $1 })
        return bell.map { Float($0 / power) }
    }
    static func data(_ values: [Float]) -> Data { values.withUnsafeBytes { Data($0) } }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // Four independent random numbers for each pixel and seed (integer mixing, so every device agrees).
    // This is pcg4d, from "Hash Functions for GPU Rendering", Mark Jarzynski and Marc Olano, 2020.
    static uint4 scramble(uint4 v) {
        v = v * 1664525u + 1013904223u;
        v.x += v.y * v.w; v.y += v.z * v.x; v.z += v.x * v.y; v.w += v.y * v.z;
        v ^= v >> 16;
        v.x += v.y * v.w; v.y += v.z * v.x; v.z += v.x * v.y; v.w += v.y * v.z;
        return v;
    }
    static float4 bell(int2 at, uint seed) {            // normal distribution, spread 1
        float4 u = (float4(scramble(uint4(uint2(at), seed, 7u)) >> 8) + 0.5f) / 16777216.0f;
        float2 r = sqrt(-2 * log(u.xy)), a = 2 * M_PI_F * u.zw;
        return float4(r.x * cos(a.x), r.x * sin(a.x), r.y * cos(a.y), r.y * sin(a.y));
    }

    struct Rows { int2 origin; uint seed; int reach; };
    kernel void grainRows(texture2d<float, access::write> out [[texture(0)]], constant Rows &s [[buffer(0)]],
                          constant float *blur [[buffer(1)]], uint2 p [[thread_position_in_grid]]) {
        if (p.x >= out.get_width() || p.y >= out.get_height()) return;
        int2 at = int2(s.origin.x + int(p.x), s.origin.y - int(p.y));
        float4 sum = 0;
        for (int k = -s.reach; k <= s.reach; k++) sum += blur[k + s.reach] * bell(at + int2(k, 0), s.seed);
        out.write(sum, p);
    }

    struct Mix { float strength, own; int fine, coarse; };
    static float4 columns(texture2d<float, access::read> t, constant float *blur, int reach, int2 at) {
        float4 sum = 0;
        for (int k = -reach; k <= reach; k++) sum += blur[k + reach] * t.read(uint2(at + int2(0, k)));
        return sum;
    }
    kernel void grainMix(texture2d<float, access::write> out [[texture(0)]], texture2d<float, access::read> in [[texture(1)]],
                         texture2d<float, access::read> fine [[texture(2)]], texture2d<float, access::read> coarse [[texture(3)]],
                         constant Mix &s [[buffer(0)]], constant int2 &shift [[buffer(1)]], constant int2 &fineShift [[buffer(2)]],
                         constant int2 &coarseShift [[buffer(3)]], constant float *fineBlur [[buffer(4)]],
                         constant float *coarseBlur [[buffer(5)]], uint2 p [[thread_position_in_grid]]) {
        if (p.x >= out.get_width() || p.y >= out.get_height()) return;
        float4 c = in.read(uint2(int2(p) + shift));
        float4 n = 0.7f * columns(fine, fineBlur, s.fine, int2(p) + fineShift)
                 + 0.3f * columns(coarse, coarseBlur, s.coarse, int2(p) + coarseShift);
        n /= sqrt(0.7f * 0.7f + 0.3f * 0.3f);
        float3 grain = sqrt(1 - s.own) * n.w + sqrt(s.own) * n.xyz;
        float y = saturate(dot(c.rgb, float3(0.2126f, 0.7152f, 0.0722f)));
        out.write(float4(c.rgb + c.a * s.strength * pow(4 * y * (1 - y), 0.7f) * grain, c.a), p);
    }
    """
}

/// Random numbers for each pixel, already smoothed sideways.
final class GrainRows: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func process(with inputs: [any CIImageProcessorInput]?, arguments: [String: Any]?, output: any CIImageProcessorOutput) throws {
        guard let blur = arguments?["blur"] as? Data, let seed = arguments?["seed"] as? Int,
              let x = arguments?["x"] as? Int, let y = arguments?["y"] as? Int else { throw FilmError.graphics("missing settings") }
        struct Rows { var origin: SIMD2<Int32>, seed: UInt32, reach: Int32 }
        // Counted from the picture's own corner, so moving or cropping it earlier doesn't change the pattern.
        var rows = Rows(origin: .init(Int32(output.region.minX) - Int32(x), Int32(output.region.maxY) - 1 - Int32(y)),
                        seed: UInt32(truncatingIfNeeded: seed), reach: Int32(blur.count / 8))
        try FilmGPU.run("grainRows", source: Grain.source, inputs: [], output: output) { encoder in
            encoder.setBytes(&rows, length: MemoryLayout<Rows>.stride, index: 0)
            blur.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
        }
    }
}

/// Smooths the grain downwards and lays it over the picture.
final class GrainMix: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        guard input > 0, let blur = arguments?[input == 1 ? "fine" : "coarse"] as? Data else { return outputRect }
        return outputRect.insetBy(dx: 0, dy: -CGFloat(blur.count / 8))
    }
    override class func process(with inputs: [any CIImageProcessorInput]?, arguments: [String: Any]?, output: any CIImageProcessorOutput) throws {
        guard let fine = arguments?["fine"] as? Data, let coarse = arguments?["coarse"] as? Data,
              let strength = arguments?["strength"] as? Double, let own = arguments?["own"] as? Double else { throw FilmError.graphics("missing settings") }
        struct Mix { var strength: Float, own: Float, fine: Int32, coarse: Int32 }
        var mix = Mix(strength: Float(strength), own: Float(own), fine: Int32(fine.count / 8), coarse: Int32(coarse.count / 8))
        try FilmGPU.run("grainMix", source: Grain.source, inputs: inputs ?? [], output: output) { encoder in
            encoder.setBytes(&mix, length: MemoryLayout<Mix>.stride, index: 0)
            fine.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 4) }
            coarse.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 5) }
        }
    }
}
