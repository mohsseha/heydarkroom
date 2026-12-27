import Foundation

/// What was shot around one note, in order: sets of photos, pauses and other videos. This is what a language model gets to work out which photos you mean.
/// It is text only, never a picture: how many, when, how the camera was held and set. No file names, dates or places.
/// Sets have letters, because numbers get mixed up with the numbers people say.
public struct Timeline: Sendable {
    public let before: [Frame], after: [Frame]      // nearest first
    public let text: String
    /// The same, one side at a time.
    let sides: (before: String, after: String)
    /// Photos counted outwards from the note, 1 being the nearest.
    struct Group: Sendable, Equatable { var isAhead: Bool, from: Int, to: Int }
    let groups: [String: Group]

    /// Clip times are whole seconds, so compare on whole seconds: a shot at 10:00:05.7 comes before a note at 10:00:05. Both oldest first.
    static func split(_ frames: [Frame], at clip: Clip) -> (before: [Frame], after: [Frame]) {
        let before = frames.filter { $0.capturedAt.timeIntervalSince1970.rounded(.down) <= clip.startedAt.timeIntervalSince1970 }
        return (before, Array(frames.dropFirst(before.count)))
    }

    /// `said`: the words of the other notes, by clip key.
    public init(around note: Clip, frames: [Frame], clips: [Clip] = [], said: [String: String] = [:]) {
        let (old, new) = Self.split(frames, at: note), others = clips.filter { $0.key != note.key }
        before = old.reversed(); after = new

        /// One side, nearest first: sets of photos shot in one go, with the pauses and videos between them.
        enum Line { case text(String), group(Group, String) }
        func side(_ photos: [Frame], isAhead: Bool, _ videos: [Clip]) -> [Line] {
            var lines: [Line] = [], start = 0, last = note.startedAt, videos = videos, passed = 0
            let gaps = zip(photos, photos.dropFirst()).prefix(60).map { abs($1.capturedAt.timeIntervalSince($0.capturedAt)) }.sorted()
            let long = max(6, 3 * (gaps.isEmpty ? 0 : gaps[gaps.count / 2]))
            func pause(to next: Date) { let gap = abs(next.timeIntervalSince(last)); if gap >= long { lines.append(.text("(\(Self.length(gap)) pause)")) } }
            func isPast(_ video: Clip, _ photo: Frame) -> Bool { isAhead ? video.startedAt < photo.capturedAt : video.startedAt > photo.capturedAt }
            while start < photos.count || !videos.isEmpty {
                if let video = videos.first, start >= photos.count || isPast(video, photos[start]) {
                    pause(to: video.startedAt); videos.removeFirst(); last = video.startedAt; passed += 1
                    lines.append(.text(said[video.key].map { "video, another note: “\($0)”" } ?? "video"))
                    if passed == 2 || isAhead { break }
                    continue
                }
                // Enough to place the note. After a long break you had moved on, and a longer list only invites a wrong pick.
                if lines.count > 24 || (passed > 0 && lines.count > 8) || (start > 3 && abs(photos[start].capturedAt.timeIntervalSince(last)) > 600) { lines.append(.text("(more photos, long \(isAhead ? "after" : "before"))")); break }
                pause(to: photos[start].capturedAt)
                var end = start + 1
                func covered(_ i: Int) -> Bool { Self.isCovered(photos[i], among: photos) }
                while end < photos.count, abs(photos[end].capturedAt.timeIntervalSince(photos[end - 1].capturedAt)) < long, photos[end].setup == photos[start].setup, covered(end) == covered(start),
                      !(videos.first.map { isPast($0, photos[end]) } ?? false) { end += 1 }
                let set = photos[start..<end], time = abs(set.last!.capturedAt.timeIntervalSince(set.first!.capturedAt))
                lines.append(.group(Group(isAhead: isAhead, from: start + 1, to: end), (end - start == 1 ? "1 photo" : "\(end - start) photos in \(Self.length(time))")
                    + (set.first?.setup.map { ", \($0)" } ?? "") + (covered(start) ? ", almost black (lens covered by mistake)" : "")))
                last = photos[end - 1].capturedAt; start = end
            }
            return lines
        }
        let earlier = side(before, isAhead: false, others.filter { $0.startedAt < note.startedAt }.reversed()).reversed(), later = side(after, isAhead: true, others.filter { $0.startedAt >= note.startedAt })
        var groups: [String: Group] = [:]
        func written(_ lines: some Sequence<Line>) -> [String] {
            lines.map { line in
                switch line {
                case .text(let text): return text
                case .group(let group, let text):
                    let letter = String(UnicodeScalar(UInt8(65 + min(groups.count, 25)))); groups[letter] = group
                    return "\(letter): \(text)"
                }
            }
        }
        let first = written(earlier), second = written(later)
        text = (["BEFORE THIS NOTE"] + (first.isEmpty ? ["(nothing)"] : first) + ["THIS NOTE", "AFTER THIS NOTE"] + (second.isEmpty ? ["(nothing)"] : second)).joined(separator: "\n")
        self.groups = groups; sides = (first.joined(separator: "\n"), second.joined(separator: "\n"))
    }
    /// Shot with the same settings as its neighbours, but with next to no light.
    static func isCovered(_ frame: Frame, among photos: [Frame]) -> Bool {
        guard let shot = frame.shot, let iso = shot.iso, iso >= 6400 else { return false }
        return photos.contains { other in
            guard let o = other.shot, let low = o.iso, abs(other.capturedAt.timeIntervalSince(frame.capturedAt)) < 60 else { return false }
            return low * 16 <= iso && o.aperture == shot.aperture && o.seconds == shot.seconds
        }
    }

    /// The photos a model means: the sets it named, or a number of photos counted from the nearest one in them.
    func selection(sets: [String], count: Int, skip: Int) -> ParsedNote.Selection? {
        let named = sets.compactMap { groups[$0.trimmingCharacters(in: .whitespaces).uppercased()] }
        guard let first = named.first, named.count == sets.count, named.allSatisfy({ $0.isAhead == first.isAhead }) else { return nil }
        let low = named.map(\.from).min()!, high = named.map(\.to).max()!
        guard count > 0 else { return .counted(isAhead: first.isAhead, low, high) }
        let from = low + max(0, skip), to = from + count - 1
        if to <= (first.isAhead ? after : before).count { return .counted(isAhead: first.isAhead, from, to) }
        return from == 1 ? first.isAhead ? .next(count) : .last(count) : nil          // too many: keep the number, so the question can say so
    }

    static func length(_ seconds: Double) -> String {
        switch seconds { case ..<90: "\(max(1, Int(seconds.rounded()))) s"; case ..<5400: "\(Int((seconds / 60).rounded())) min"; default: "\(Int((seconds / 3600).rounded())) hour" }
    }
}

extension Frame {
    /// How the camera was held and set: photos of one scene usually share it.
    var setup: String? { shot.map { s in ([s.isUpright ? "held upright" : "held level"] + [s.lens.map { "\($0) mm" }, s.aperture.map { "f/\($0.formatted(.number.precision(.fractionLength(0...1))))" }].compactMap { $0 }).joined(separator: " ") } }
}
