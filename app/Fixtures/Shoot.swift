import Foundation
import HeyDarkroomCore

/// A made-up shoot, written in a line: "5x2u" is 5 photos 2 seconds apart held upright ("l" for level), "p40" a pause of 40 seconds, "V" a video, "*" the note itself.
public struct Shoot {
    public var frames: [Frame] = [], clips: [Clip] = [], note: Clip
    public init(_ line: String) {
        var now = Date(timeIntervalSince1970: 1_700_000_000), note: Clip?
        for word in line.split(separator: " ") {
            if word.first == "p" { now += Double(word.dropFirst()) ?? 0 }
            else if word == "V" || word == "*" {
                let clip = Clip(id: "C\(clips.count)", startedAt: now, duration: 9); clips.append(clip); now += 9
                if word == "*" { note = clip }
            } else if let m = word.wholeMatch(of: /(\d+)x(\d+)([ul])(\d*)/) {
                for i in 0..<Int(m.1)! {
                    if i > 0 { now += Double(m.2)! }
                    frames.append(Frame(id: "P\(frames.count)", capturedAt: now, shot: .init(isUpright: m.3 == "u", lens: Int(m.4) ?? 50, aperture: 4, iso: 100, seconds: 0.01)))
                }
                now += 2
            }
        }
        self.note = note ?? Clip(id: "none", startedAt: now, duration: 9)
    }
    /// "before 1-4 stitch"
    public static func short(_ r: Reading) -> String {
        guard r.isRequest else { return "talk" }
        if !r.note.unknown.isEmpty { return "other" }
        if r.note.cancelled { return "forget" }
        let which = switch r.note.selection { case .last(let n): "before 1-\(n)"; case .next(let n): "after 1-\(n)"; case .run(let ahead, let a, let b): "\(ahead ? "after" : "before") \(a)-\(b)"; case .sinceLastNote: "all"; case .unspecified: "which?" }
        return ([which] + r.note.steps.map(\.title)).joined(separator: " ")
    }
}
