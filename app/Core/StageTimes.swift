import Foundation
import Synchronization

/// How long each stage of making a picture took, to find out what's slow on a real phone.
/// Stage names, photo counts and seconds. Nothing about the photos themselves.
final class StageTimes: Sendable {
    @TaskLocal static var current: StageTimes?

    private struct State { var order: [String] = [], seconds: [String: Double] = [:], inner: [Double] = [] }
    private let state = Mutex(State())
    private let began = Date.now

    /// Work inside another stage counts only once, for the inner one. Not for work done side by side.
    static func stage<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
        guard let now = current else { return try work() }
        let start = now.begin(); defer { now.end(name, start) }
        return try work()
    }
    static func stage<T>(_ name: String, _ work: () async throws -> T) async rethrows -> T {
        guard let now = current else { return try await work() }
        let start = now.begin(); defer { now.end(name, start) }
        return try await work()
    }
    /// Part of the stage under way that was timed elsewhere.
    static func add(_ name: String, _ seconds: Double) {
        guard let now = current else { return }
        now.state.withLock {
            if $0.seconds[name] == nil { $0.order.append(name) }
            $0.seconds[name, default: 0] += seconds
            if !$0.inner.isEmpty { $0.inner[$0.inner.count - 1] += seconds }
        }
    }
    private func begin() -> Date { state.withLock { $0.inner.append(0) }; return .now }
    private func end(_ name: String, _ start: Date) {
        let all = Date.now.timeIntervalSince(start)
        state.withLock {
            let own = all - ($0.inner.popLast() ?? 0)
            if !$0.inner.isEmpty { $0.inner[$0.inner.count - 1] += all }
            if $0.seconds[name] == nil { $0.order.append(name) }
            $0.seconds[name, default: 0] += own
        }
    }
    var seconds: Double { Date.now.timeIntervalSince(began) }
    /// "preview, 8 photos: copy 0.02, open 3.10, join 2.05, draw 0.31, encode 0.12, all 5.71 s"
    func line(_ what: String, photos: Int) -> String {
        let all = seconds
        let stages = state.withLock { s in s.order.map { "\($0) \(String(format: "%.2f", s.seconds[$0] ?? 0))" } }
        return "\(what), \(photos) photo\(photos == 1 ? "" : "s"): " + (stages + ["all \(String(format: "%.2f", all)) s"]).joined(separator: ", ")
    }
}

/// The last few hundred lines of what happened, and when, in a file that stays on the phone. The app never sends it; only the Mac you paired it with can read it.
public final class TimeLog: Sendable {
    private let lines = Mutex<[String]?>(nil), file: URL
    static let most = 300
    private let clock = Date.VerbatimFormatStyle(format: "\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian))
    public init(file: URL) { self.file = file }
    public func add(_ line: String) {
        let now = Date.now.formatted(clock) + " "
        lines.withLock {
            var all = $0 ?? ((try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []) + [now + "--- opened"]
            all = (all + [now + line.replacing("\n", with: " ")]).suffix(Self.most); $0 = all
            try? all.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
