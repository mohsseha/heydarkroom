import CoreImage
import Foundation
import PanoGeometry
import Vision

/// What the tools need to find in a photo: its sky, its people, and how far it's tilted. All of it is worked out on the phone.
/// Always looked for at one size, so a preview and the full-size picture agree.
struct Scene: @unchecked Sendable {          // the pictures in it are never changed
    /// White where the sky or the people are. They're small, and are fitted to the picture they're used on.
    var sky: CIImage?, people: CIImage?
    var warnings: [String] = []
    static let size = 1600.0

    static func look(at picture: CIImage, for tweaks: [Tweak], context: CIContext) async -> Scene {
        var scene = Scene(); let parts = Set(tweaks.map(\.part))
        guard parts.contains(where: \.isPlace) else { return scene }
        let small = PhotoFile.shrink(picture, to: size); guard let cg = context.createCGImage(small, from: small.extent.integral) else { return scene }
        if parts.contains(.sky) || parts.contains(.ground) {
            scene.sky = try? await findSky(cg, small, context)
            if scene.sky == nil { scene.warnings.append("Couldn't find a sky, so that part is unchanged.") }
        }
        if parts.contains(.people) {
            var request = FaceModels.onCPU(GeneratePersonSegmentationRequest()); request.qualityLevel = .accurate
            if let mask = try? await request.perform(on: cg), let image = try? mask.cgImage, share(of: image) > 0.002 { scene.people = CIImage(cgImage: image, options: [.colorSpace: NSNull()]) }
            else { scene.warnings.append("Couldn't find anyone, so that part is unchanged.") }
        }
        return scene
    }

    /// Apple's cut-out tool gives a clean edge on an open sky. Between bare branches it gives up, and there going by brightness works better.
    private static func findSky(_ cg: CGImage, _ picture: CIImage, _ context: CIContext) async throws -> CIImage? {
        // Is there one at all? White walls and snow look much like a sky.
        let seen = try await FaceModels.onCPU(ClassifyImageRequest()).perform(on: cg), chance = seen.filter { ["sky", "outdoor"].contains($0.identifier) }.map(\.confidence).max() ?? 0
        guard chance >= 0.07 else { return nil }
        let w = cg.width, h = cg.height
        var rgba = [Float](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes { context.render(picture, toBitmap: $0.baseAddress!, rowBytes: w * 16, bounds: CGRect(x: picture.extent.minX, y: picture.extent.minY, width: Double(w), height: Double(h)), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)) }
        var rgb = [Float](repeating: 0, count: w * h * 3); for i in 0..<w * h { for c in 0..<3 { rgb[i * 3 + c] = min(max(rgba[i * 4 + c], 0), 1) } }
        var bright = [UInt8](repeating: 0, count: w * h), x: Int32 = 0, y: Int32 = 0
        guard pano_sky(rgb, Int32(w), Int32(h), &bright, &x, &y) == PANO_OK else { return nil }
        let middle = NormalizedPoint(x: (Double(x) + 0.5) / Double(w), y: 1 - (Double(y) + 0.5) / Double(h))
        if let mask = try? await FaceModels.onCPU(GenerateIterativeSegmentationRequest(seedPoint: middle)).perform(on: cg), mask.confidence >= 0.97, let image = try? mask.cgImage { return CIImage(cgImage: image, options: [.colorSpace: NSNull()]) }
        guard bright.reduce(0, { $0 + Int($1) }) > w * h * 255 / 200 else { return nil }          // next to nothing
        return CIImage(bitmapData: Data(bright), bytesPerRow: w, size: CGSize(width: w, height: h), format: .L8, colorSpace: nil)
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

extension CIImage {
    /// Turned clockwise, and cut to the largest piece of the same shape without empty corners.
    func turned(_ degrees: Double) -> CIImage {
        let quarters = (degrees / 90).rounded(), rest = degrees - quarters * 90, e = extent
        func home(_ image: CIImage) -> CIImage { image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY)) }
        let sides: [CGImagePropertyOrientation] = [.up, .right, .down, .left], upright = home(quarters == 0 ? self : oriented(sides[((Int(quarters) % 4) + 4) % 4]))
        guard abs(rest) > 0.04 else { return upright }
        let w = upright.extent.width, h = upright.extent.height, a = abs(rest) * .pi / 180, fits = min(w / (w * cos(a) + h * sin(a)), h / (w * sin(a) + h * cos(a)))
        let size = CGSize(width: (w * fits / 2).rounded(.down) * 2 - 2, height: (h * fits / 2).rounded(.down) * 2 - 2)
        let turn = CGAffineTransform(translationX: w / 2, y: h / 2).rotated(by: -rest * .pi / 180).translatedBy(x: -w / 2, y: -h / 2)
        let box = CGRect(x: ((w - size.width) / 2).rounded(), y: ((h - size.height) / 2).rounded(), width: size.width, height: size.height)
        return home(upright.clampedToExtent().samplingLinear().transformed(by: turn).cropped(to: box)).settingProperties(e.isEmpty ? [:] : properties)
    }
}

/// Turns the knobs, all in one pass, and before a film look goes on: what's blue is only known while there's still color.
enum Tuning {
    /// `isLight` is the raw as plain light, where highlights go above 1. Otherwise it's a picture as you see it, which ends at white.
    static func apply(_ tweaks: [Tweak], to image: CIImage, isLight: Bool, scene: Scene) throws -> CIImage {
        let useful = tweaks.filter { switch $0.part { case .sky, .ground: scene.sky != nil; case .people: scene.people != nil; default: true } }
        return useful.isEmpty ? image : try run(useful, image, isLight ? FilmLook.white() : 1, isToning: false, scene)
    }
    /// Warmer or cooler in black and white: a tint, as printing paper has. It goes on after the film, and leaves black and white alone.
    static func tone(_ tweaks: [Tweak], _ image: CIImage) throws -> CIImage { tweaks.isEmpty ? image : try run(tweaks, image, 1, isToning: true, Scene()) }

    private static func run(_ tweaks: [Tweak], _ image: CIImage, _ white: Double, isToning: Bool, _ scene: Scene) throws -> CIImage {
        try FilmGPU.check(["tune"], source: TuneStage.source)
        let e = image.extent, long = max(e.width, e.height)
        guard let light = image.matchedFromWorkingSpace(to: FilmLook.linear2020) else { throw FilmError.graphics("colour conversion failed") }
        // Which color or tone a dot belongs to is judged a little out of focus, or noise would speckle.
        let soft = light.clampedToExtent().applyingGaussianBlur(sigma: max(long / 1500, 0.8)).cropped(to: e)
        let settings: [Float] = tweaks.flatMap { t -> [Float] in [Float(Tweak.Knob.allCases.firstIndex(of: t.knob)!), Float(Tweak.Part.allCases.firstIndex(of: t.part)!), Float(t.amount) / 100, 0] }
        let done = try TuneStage.apply(withExtent: e, inputs: [light, soft, fitted(scene.sky, to: image), fitted(scene.people, to: image)], arguments: [
            "tweaks": Grain.data(settings), "count": tweaks.count, "white": white, "toning": isToning])
        guard let back = done.matchedToWorkingSpace(from: FilmLook.linear2020) else { throw FilmError.graphics("colour conversion failed") }
        return back.settingProperties(image.properties)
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
        guard let tweaks = arguments?["tweaks"] as? Data, let count = arguments?["count"] as? Int, let white = arguments?["white"] as? Double, let toning = arguments?["toning"] as? Bool else { throw FilmError.graphics("missing settings") }
        try FilmGPU.run("tune", source: source, inputs: inputs ?? [], output: output) { encoder in
            var facts = SIMD4<Float>(Float(white), Float(count), toning ? 1 : 0, 0)
            encoder.setBytes(&facts, length: 16, index: 5)
            tweaks.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 6) }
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
    static float share(int part, float hue, float strong, float stops, float sky, float people) {
        switch (part) {                              // in the order of Tweak.Part
            case 0: return 1;
            case 1: return sky;
            case 2: return 1 - sky;
            case 3: return people;
            case 4: return 1 - smoothstep(-3.5f, -0.3f, stops);
            case 5: return smoothstep(0.0f, 2.2f, stops);
            case 6: return strong * near(hue, 22, 42);
            case 7: return strong * near(hue, 60, 32);
            case 8: return strong * near(hue, 102, 38);
            case 9: return strong * min(1.0f, 1.3f * near(hue, 145, 52));
            case 10: return strong * min(1.0f, 1.4f * near(hue, 245, 72));
            default: return strong * near(hue, 315, 45);
        }
    }

    kernel void tune(texture2d<float, access::write> out [[texture(0)]], texture2d<float, access::read> in [[texture(1)]], texture2d<float, access::read> soft [[texture(2)]],
                     texture2d<float, access::read> skies [[texture(3)]], texture2d<float, access::read> folk [[texture(4)]],
                     constant int2 &s1 [[buffer(1)]], constant int2 &s2 [[buffer(2)]], constant int2 &s3 [[buffer(3)]], constant int2 &s4 [[buffer(4)]],
                     constant float4 &facts [[buffer(5)]], constant float4 *tweaks [[buffer(6)]], uint2 p [[thread_position_in_grid]]) {
        if (p.x >= out.get_width() || p.y >= out.get_height()) return;
        int2 q = int2(p); float4 c = in.read(uint2(q + s1)); float white = facts.x; bool isLight = white > 1, toning = facts.z > 0;
        float3 x = max(c.rgb, 0.0f), about = max(soft.read(uint2(q + s2)).rgb, 0.0f);
        float sky = saturate(skies.read(uint2(q + s3)).r), people = saturate(folk.read(uint2(q + s4)).r);
        float3 lab = oklab(about / white); float hue = atan2(lab.z, lab.y) * 180 / M_PI_F; if (hue < 0) hue += 360;
        float strong = smoothstep(0.03f, 0.11f, length(lab.yz) / max(lab.x, 0.08f)), stops = log2(max(dot(about, seen), 1e-6f) / 0.18f);

        float ev = 0, deep = 0, contrast = 0, warmth = 0, color = 0;
        for (int i = 0; i < int(facts.y); i++) {
            float4 t = tweaks[i]; int part = int(t.y); float a = t.z * share(part, hue, strong, stops, sky, people);
            switch (int(t.x)) {
                case 0:
                    // A sky gets deeper, not just darker: blue goes further than cloud, as with a polarizer.
                    if (part == 1 && a < 0) { deep -= 1.8f * a; ev += 0.9f * a; } else ev += a * (part >= 6 ? 3.0f : 2.0f);
                    break;
                case 1: contrast += a; break;
                case 2: warmth += a; break;
                default: color += a;
            }
        }
        if (warmth != 0) {
            float before = dot(x, seen), t = 0.6f * warmth; if (toning) t *= 1 - smoothstep(0.35f, 1.0f, before);
            x *= float3(exp2(t), exp2(0.12f * t), exp2(-t)); x *= before / max(dot(x, seen), 1e-6f);
        }
        if (deep > 0) { float top = isLight ? 1.2f : 1.0f; x = select(x, top * pow(max(x / top, 1e-6f), 1 + 0.45f * deep), x < top); }
        if (ev != 0) { float g = exp2(ev); float3 k = max(1 + min(x / white, 1.0f) * (g - 1), 1e-3f); x *= g / (g > 1 ? k : sqrt(k)); }          // white stays white
        if (contrast != 0) {
            float y = max(dot(x, seen), 1e-6f), gain;
            if (isLight) { float s = log2(y / 0.18f); gain = exp2(0.8f * contrast * s * exp(-s * s / 25)); }
            else { float v = pow(min(y, 1.0f), 1 / 2.2f), w = max(v + 1.3f * contrast * (v * v * (3 - 2 * v) - v), 0.0f); gain = pow(w / max(v, 1e-4f), 2.2f); }
            x *= gain;
        }
        if (color != 0) { float y = dot(x, seen); color = clamp(color, -1.0f, 1.5f); x = max(y + (x - y) * (color > 0 ? 1 + 0.9f * color * (1 - 0.5f * strong) : 1 + color), 0.0f); }
        out.write(float4(x, c.a), p);
    }
    """
}
