import Foundation

/// Tells from how loud it is whether you've finished talking. A quiet room and a windy street differ, and you may start before
/// it's ready, so each time it looks back over all it has heard: the quietest half second is the place, the loudest moments are you.
public struct Pause: Sendable {
    /// Seconds of quiet that mean you're done, how long to wait for a first word, and the longest a request can be.
    static let after = 1.8, patience = 8.0, most = 20.0
    private var heard: [(time: Double, level: Double)] = []
    public private(set) var spoke = false
    public init() {}

    /// Loudness in decibels, 0 being the loudest there is, about every 50 ms. True when it's time to stop.
    public mutating func hears(_ level: Double, at time: Double) -> Bool {
        if level > -100 { heard.append((time, max(level, -80))) }          // below that the microphone hasn't started yet
        guard time < Self.most else { return true }
        guard heard.count >= 10 else { return time > Self.patience }
        let levels = heard.map(\.level), half = 10
        let place = stride(from: 0, through: levels.count - half, by: 2).map { levels[$0..<$0 + half].sorted()[half / 2] }.min()!
        let you = levels.sorted()[levels.count - 5]          // a tap on the glass is shorter
        guard you - place >= 12 else { return !spoke && time > Self.patience }
        spoke = true
        let line = place + min(max((you - place) / 2, 9), 15)
        guard let last = heard.indices.dropFirst().last(where: { levels[$0] > line && levels[$0 - 1] > line }) else { return false }
        return time - heard[last].time > Self.after
    }
}
