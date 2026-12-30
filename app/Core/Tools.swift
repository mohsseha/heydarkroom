import CoreGraphics
import Foundation

// The tools: a few general ones that can be combined, not one for every wish. Whoever works out what you said, Apple's model or
// Gemini, gets exactly these, and can only answer with these.

/// One knob, turned on one part of the photo. "Make the sky darker" is light, on the sky, below 0. In black and white, light on
/// a single color does what a colored filter on the lens did. Red, green and blue are the light itself, as on an enlarger's color head.
public struct Tweak: Hashable, Codable, Sendable {
    public enum Knob: String, CaseIterable, Codable, Sendable { case light, contrast, warmth, color, red, green, blue }
    public enum Part: String, CaseIterable, Codable, Sendable {
        case everything, sky, ground, people, shadows, highlights, reds, oranges, yellows, greens, blues, purples, face, eyes, background
        /// What a model that saw the photo pointed at, and all that's around it: dodging and burning.
        case thing, around
        /// Has to be found in the picture first.
        var isPlace: Bool { [.sky, .ground, .people, .face, .eyes, .background].contains(self) }
    }
    public var knob: Knob, part: Part
    /// -100...100. A little is 15, a lot is 70.
    public var amount: Int
    /// For `thing` and `around`: where it is.
    public var spot: Spot?
    public init(_ knob: Knob, _ part: Part, _ amount: Int, at spot: Spot? = nil) { self.knob = knob; self.part = part; self.amount = min(max(amount, -100), 100); self.spot = spot }
    var needsLook: Bool { part.isPlace || spot != nil }
    /// The same knob on the same part. A thing pointed at twice never has quite the same box.
    func isSame(as other: Tweak) -> Bool {
        guard knob == other.knob, part == other.part else { return false }
        guard let a = spot?.box, let b = other.spot?.box else { return spot == nil && other.spot == nil }
        let both = a.intersection(b); return !both.isNull && both.width * both.height > 0.5 * min(a.width * a.height, b.width * b.height)
    }

    /// "Darker sky", "Warmer", "Paler reds"
    public var title: String {
        let up = amount > 0, word = switch knob { case .light: up ? "Brighter" : "Darker"; case .contrast: up ? "More contrast" : "Softer"; case .warmth: up ? "Warmer" : "Cooler"; case .color: up ? "Stronger" : "Paler"; case .red, .green, .blue: "\(up ? "More" : "Less") \(knob.rawValue)" }
        let isLong = [.red, .green, .blue].contains(knob) || (knob == .contrast && up), thing = spot?.name ?? "it"
        switch part {
        case .everything: return knob == .color ? word + " colors" : word
        case .thing: return isLong ? "\(word) on the \(thing)" : "\(word) \(thing)"
        case .around: return "\(word) around the \(thing)"
        default: return isLong ? "\(word) in the \(part.rawValue)" : "\(word) \(part.rawValue)"
        }
    }
}

/// What a photo can be cropped to. XPan, 4 by 5 and 3 by 2 are held the way the photo is.
public enum Crop: String, CaseIterable, Codable, Sendable {
    case xpan, square, fourByFive, threeByTwo, sixteenByNine, nineBySixteen
    public var title: String { switch self { case .xpan: "XPan"; case .square: "Square"; case .fourByFive: "4 × 5"; case .threeByTwo: "3 × 2"; case .sixteenByNine: "16 × 9"; case .nineBySixteen: "9 × 16" } }

    /// Keeps as much as fits and slides along the other way. `position` runs 0 (top or left) to 1 (bottom or right).
    /// The rect has a TOP-LEFT origin and whole, even pixels.
    public func rect(in size: CGSize, position: Double) -> CGRect {
        let p = min(max(position, 0), 1), tall = size.height > size.width
        let long: Double = switch self { case .xpan: XPan.ratio; case .square: 1; case .fourByFive: 5.0 / 4; case .threeByTwo: 1.5; case .sixteenByNine, .nineBySixteen: 16.0 / 9 }
        let ratio = switch self { case .sixteenByNine: long; case .nineBySixteen: 1 / long; default: tall ? 1 / long : long }
        func even(_ x: Double) -> Double { (x / 2).rounded() * 2 }
        if size.width / size.height > ratio {
            let width = min(even(size.height * ratio), size.width); return CGRect(x: ((size.width - width) * p).rounded(), y: 0, width: width, height: size.height)
        }
        let height = min(even(size.width / ratio), size.height); return CGRect(x: 0, y: ((size.height - height) * p).rounded(), width: size.width, height: height)
    }
}

/// One thing you asked for.
public enum Wish: Hashable, Sendable {
    case step(Step), keep(Placement), hold(Spot), noFilm, wholePhoto, undo, startOver, cannot
    /// It's about a thing nobody can find without looking at the photo.
    case see(String)
    public var inDetail: String { switch self { case .step(let step): step.inDetail; case .keep(let place): place.rawValue; case .hold(let spot): "keep the \(spot.name)"; case .see(let thing): "has to see the \(thing)"; default: "\(self)" } }
}

extension Job {
    /// For the log: a tag that tells one picture from another without naming it, and what's done to it.
    public var log: String { "[\(String(Darkroom.seed(id), radix: 36).suffix(3))] " + (steps.isEmpty ? "as shot" : steps.map(\.inDetail).joined(separator: ", ")) + (placement == .automatic ? "" : ", \(placement.rawValue)") + (held.map { ", keep the \($0.name)" } ?? "") }
    /// A warning about a join can name a photo ("09002 is blurry"), and a photo from Photos is named after when it was taken. In the log it's just "photo 2".
    func unnamed(_ text: String) -> String {
        frames.enumerated().flatMap { i, frame in [frame.id, frame.name, ShotCheck.short(frame.name)].map { ($0, "photo \(i + 1)") } }
            .sorted { $0.0.count > $1.0.count }.reduce(text) { $1.0.isEmpty ? $0 : $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
    /// The crop, if there is one.
    public var shape: Crop? { steps.lazy.compactMap { switch $0 { case .xpan: .xpan; case .crop(let shape): shape; default: nil } }.last }
    public var tweaks: [Tweak] { steps.compactMap { if case .tune(let tweak) = $0 { tweak } else { nil } } }
    var balance: Step? { steps.first { if case .balance = $0 { true } else { false } } }

    /// Adds to the edit instead of starting over: another film or crop takes the place of the last, and a knob turned again turns further.
    public mutating func take(_ wishes: [Wish]) {
        for wish in wishes {
            switch wish {
            case .step(.tune(let tweak)):
                let before = tweaks.first { $0.isSame(as: tweak) }, total = Tweak(tweak.knob, tweak.part, (before?.amount ?? 0) + tweak.amount, at: before?.spot ?? tweak.spot)
                let at = before.flatMap { steps.firstIndex(of: .tune($0)) }
                if let at { if total.amount == 0 { steps.remove(at: at) } else { steps[at] = .tune(total) } } else if tweak.amount != 0 { steps.append(.tune(tweak)) }
            case .step(.straighten), .step(.levelEyes):
                // It's measured afresh, so what you turned by hand before goes. Lying on its side stays: a horizon can't tell. Eyes can.
                guard case .step(let step) = wish else { break }
                let turns = steps.compactMap { if case .turn(let degrees) = $0 { degrees } else { nil } }, sides = step == .levelEyes ? 0 : ((turns.first ?? 0) / 90).rounded() * 90
                steps.removeAll { $0.order == step.order || $0.order == Step.turn(0).order }; steps.append(step); if sides != 0 { steps.append(.turn(sides)) }
            case .step(.balance):
                // Measured afresh, on the light as it was. So the tints you gave the whole photo before go.
                guard case .step(let step) = wish else { break }
                steps.removeAll { if case .balance = $0 { true } else if case .tune(let tweak) = $0 { tweak.part == .everything && [.warmth, .red, .green, .blue].contains(tweak.knob) } else { false } }; steps.append(step)
            case .step(.mirror): if let at = steps.firstIndex(of: .mirror) { steps.remove(at: at) } else { steps.append(.mirror) }
            case .step(.closer(.everything, let amount)) where steps.contains(where: { if case .closeOn = $0 { true } else { false } }):
                steps = steps.map { if case .closeOn(let spot, let before) = $0 { .closeOn(spot, min(before + amount, 100)) } else { $0 } }          // closer still, on the same thing
            case .step(.closeOn(let spot, let amount)):
                var total = amount; for step in steps { switch step { case .closer(_, let before), .closeOn(_, let before): total += before; default: break } }
                steps.removeAll { $0.order == Step.closer(.everything, 0).order }; steps.append(.closeOn(spot, min(total, 100)))
            case .step(.closer(let part, let amount)):
                var total = amount; for case .closer(part, let before) in steps { total += before }
                steps.removeAll { $0.order == Step.closer(part, 0).order }; steps.append(.closer(part, min(total, 100)))
            case .step(.turn(let degrees)):
                var total = degrees; for case .turn(let before) in steps { total += before }
                total = total.truncatingRemainder(dividingBy: 360)
                steps.removeAll { if case .turn = $0 { true } else { false } }; if total != 0 { steps.append(.turn(total)) }
            case .step(let step):
                // Several photos become one by joining them or by picking the best, not both.
                let isOne: Set<Step> = [.stitch, .pickEyes]; steps.removeAll { $0.order == step.order || (isOne.contains(step) && isOne.contains($0)) }; steps.append(step)
            case .keep(let place): placement = place; held = nil
            case .hold(let spot): held = spot; placement = .automatic
            case .noFilm: steps.removeAll { if case .look = $0 { true } else { false } }
            case .wholePhoto: steps.removeAll { [Step.xpan.order, Step.closer(.everything, 0).order].contains($0.order) }
            case .startOver: steps.removeAll { $0 != .stitch && $0 != .pickEyes }; placement = .automatic; held = nil
            case .undo, .cannot, .see: break
            }
        }
        steps = steps.inOrder
    }
}
extension [Step] {
    /// The order the work is done in. Steps of one kind stay as you said them.
    public var inOrder: [Step] { enumerated().sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }.map(\.element) }
}
