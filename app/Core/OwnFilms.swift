import Foundation

/// Kodak never published tables for its films, and the ones people share come with strings attached. So these are our own: one of
/// Fuji's tables, reshaped by what each film is known for. An impression, not a measurement.
struct Recipe {
    /// A range of hues, and what happens to the colours in it. Hues are Oklab's: red 29, orange 60, yellow 110, green 142, cyan 195, blue 260, purple 305.
    struct Hue { let at: Double, wide: Double; var strength = 0.0, turn = 0.0, depth = 0.0 }
    let base: Film
    /// Black and white only: how strongly the film sees red, green and blue light. Adds up to 1, so greys stay as they are.
    var sees: SIMD3<Double>?
    var strength = 1.0, contrast = 0.0
    /// Oklab's a (green to pink) and b (blue to yellow), added to the shadows and the highlights.
    var shadows = (a: 0.0, b: 0.0), highlights = (a: 0.0, b: 0.0)
    var hues: [Hue] = []

    /// Screen values in, screen values out, gamma 2.2 as Fuji's tables have them.
    func callAsFunction(_ screen: SIMD3<Double>) -> SIMD3<Double> {
        var lab = Oklab.from(Self.power(screen, 2.2))
        let l = min(max(lab.x, 0), 1), chroma = (lab.y * lab.y + lab.z * lab.z).squareRoot(), hue = atan2(lab.z, lab.y) * 180 / .pi
        var gain = strength, turn = 0.0, depth = 0.0
        for h in hues {
            let away = abs((hue - h.at).remainder(dividingBy: 360)); guard away < h.wide else { continue }
            let share = 0.5 + 0.5 * cos(.pi * away / h.wide)
            gain += share * h.strength; turn += share * h.turn; depth += share * h.depth
        }
        // What's already strong needs less help, or it turns into poster paint.
        let strong = min(chroma / 0.28, 1), more = chroma * (1 + (gain - 1) * (gain > 1 ? 1 - 0.6 * strong : 1)), angle = (hue + turn) * .pi / 180
        var bright = l + contrast * (l * l * (3 - 2 * l) - l)
        bright *= 1 - depth * min(chroma / 0.15, 1)
        // Black stays black and white stays white. In between the tint fades from one to the other.
        let tint = 4 * l * (1 - l)
        lab = .init(bright, more * cos(angle) + tint * (shadows.a * (1 - l) + highlights.a * l), more * sin(angle) + tint * (shadows.b * (1 - l) + highlights.b * l))
        // A colour the screen can't show is mixed with the grey that's as bright, just until it fits. Done in plain light, where the
        // way to grey never leaves the screen's range and comes back, as it does in Oklab's blues: that made hard edges.
        var light = Oklab.light(lab)
        // First what's too dark, then what's too bright, for which the grey is darker: mixed with its own, a bright yellow would go white.
        let least = light.min(), grey = max(0.2126 * light.x + 0.7152 * light.y + 0.0722 * light.z, 0)
        if least < 0 { light = grey + (light - grey) * (grey / (grey - least)) }
        let most = light.max(), dim = min(grey, 0.7)
        if most > 1 { light = dim + (light - dim) * ((1 - dim) / (most - dim)) }
        return Self.power(light, 1 / 2.2)
    }
    private static func power(_ v: SIMD3<Double>, _ p: Double) -> SIMD3<Double> { let v = v.clamped(lowerBound: .zero, upperBound: .one); return .init(pow(v.x, p), pow(v.y, p), pow(v.z, p)) }
}

extension Film {
    /// Nil for Fuji's own.
    var recipe: Recipe? {
        switch self {
        // Warm and rich: strong reds, deep blue skies, quiet greens.
        case .kodachrome: Recipe(base: .provia, strength: 1.08, contrast: 0.35, shadows: (0.002, -0.004), highlights: (0.003, 0.014), hues: [
            .init(at: 27, wide: 45, strength: 0.45, turn: -2, depth: 0.07), .init(at: 75, wide: 40, strength: 0.15), .init(at: 135, wide: 50, strength: -0.32, turn: -8, depth: 0.05), .init(at: 250, wide: 55, strength: 0.25, turn: 4, depth: 0.13)])
        // Clean and cool: clear blues, bright pinks, whites that stay white.
        case .ektachrome: Recipe(base: .provia, strength: 1.22, contrast: 0.18, shadows: (0, -0.010), highlights: (0, -0.009), hues: [
            .init(at: 5, wide: 50, strength: 0.25), .init(at: 140, wide: 45, strength: 0.05, turn: 3), .init(at: 245, wide: 50, strength: 0.25, turn: -3)])
        // The loud one: everything strong and sunny, blues leaning to cyan.
        case .ektar: Recipe(base: .realaAce, strength: 1.45, contrast: 0.22, highlights: (0.002, 0.007), hues: [
            .init(at: 32, wide: 40, strength: 0.35, turn: -3, depth: 0.03), .init(at: 140, wide: 45, strength: 0.1, turn: 3), .init(at: 250, wide: 50, strength: 0.15, turn: -12, depth: 0.05)])
        // A red filter in front of the lens: blue skies go dark, skin and red things go light.
        case .acrosRed: Recipe(base: .acros, sees: .init(1.3, -0.2, -0.1), contrast: 0.1)
        // Newspapers and rock bands: deep blacks, bright whites.
        case .triX: Recipe(base: .acros, sees: .init(0.3, 0.45, 0.25), contrast: 0.8)
        // The forgiving one: soft, with a lot to see in the shadows.
        case .hp5: Recipe(base: .acros, sees: .init(0.25, 0.5, 0.25), contrast: -0.6)
        default: nil
        }
    }
    /// How strong its grain is. See `Grain.add`.
    public var grain: Double { switch self { case .triX: 0.04; case .hp5: 0.03; default: 0.025 } }
    /// Fuji's table this look needs.
    public var fujis: Film { recipe?.base ?? self }
}

/// A way to write colours in which brightness, strength and hue can each be changed alone (Björn Ottosson, public domain).
enum Oklab {
    static func from(_ c: SIMD3<Double>) -> SIMD3<Double> {
        let l = cbrt(0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z), m = cbrt(0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969566 * c.z), s = cbrt(0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z)
        return .init(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s, 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s, 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }
    static func light(_ c: SIMD3<Double>) -> SIMD3<Double> {
        let l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z, m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z, s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z
        let (l3, m3, s3) = (l * l * l, m * m * m, s * s * s)
        return .init(4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3, -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3, -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3)
    }
}
