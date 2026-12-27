import Foundation

/// What a note says, before it is matched to frames.
public struct ParsedNote: Hashable, Sendable {
    public enum Selection: Hashable, Sendable {
        case last(Int), next(Int), sinceLastNote, unspecified
        /// Counted outwards from the note, 1 being the nearest: how a language model answers.
        case run(isAhead: Bool, Int, Int)
        static func counted(isAhead: Bool, _ from: Int, _ to: Int) -> Self { from == 1 ? (isAhead ? .next(to) : .last(to)) : .run(isAhead: isAhead, from, to) }
    }
    public var selection: Selection = .unspecified
    public var steps: [Step] = []
    public var placement: Placement = .automatic
    public var unknown: [String] = []  // words we did not understand
    public var cancelled = false
    /// “I think six or seven of them”: near enough, so the photos themselves may settle it.
    public var isRough = false
    public init() {}
    public var isClear: Bool { cancelled || (unknown.isEmpty && !steps.isEmpty) }
}

/// Reads commands said exactly as they are meant to be said, and typed ones. It only knows the real words. Anything else is for a language model (`NoteReader`).
public struct NoteParser: Sendable {
    public init() {}

    /// Words worth priming speech recognition with.
    public static let vocabulary = ["XPan", "stitch", "good eyes", "last one", "last two", "last three", "next one", "next picture", "next two", "keep the sky", "keep the ground", "hey darkroom"]
        + Film.allCases.map(\.title) + Mood.allCases.flatMap(\.spoken)

    enum Meaning { case step(Step), panorama, place(Placement), all, cancel, filler }

    static let phrases: [(words: [String], meaning: Meaning)] = {
        func p(_ meaning: Meaning, _ list: String...) -> [([String], Meaning)] { list.map { (tokens($0), meaning) } }
        let table = p(.step(.xpan), "xpan", "x pan") + p(.panorama, "panorama", "panoramic") + p(.step(.stitch), "stitch", "stitched", "merge", "join", "combine")
            + p(.step(.pickEyes), "good eyes", "best eyes", "eyes open", "open eyes")
            + Film.allCases.map { (tokens($0.title), .step(.look($0))) } + p(.step(.look(.realaAce)), "reala") + p(.step(.look(.proNeg)), "pro neg", "pro neg standard")
            + p(.step(.look(.classicNeg)), "classic negative") + p(.step(.look(.bleachBypass)), "eterna bleach bypass") + p(.step(.look(.acrosRed)), "red filter") + p(.step(.look(.hp5)), "hp 5", "hp five")
            + Mood.allCases.flatMap { mood in mood.spoken.map { (tokens($0), Meaning.step(.look(mood.films[0]))) } }
            + p(.place(.keepBottom), "less sky", "no sky", "ground", "grass", "foreground", "water", "bottom", "lower") + p(.place(.keepTop), "sky", "clouds", "top", "higher") + p(.place(.center), "middle", "center", "centre")
            + p(.all, "all", "everything") + p(.cancel, "never mind", "cancel", "forget it")
            + p(.filler, "hey", "darkroom", "dark room", "please", "the", "a", "an", "and", "then", "with", "in", "into", "to", "as", "of", "on", "it", "them", "make", "do", "find", "pick", "keep", "crop", "film", "look",
                "photo", "photos", "picture", "pictures", "image", "images", "shot", "shots", "frame", "frames", "for", "from", "one")
        return table.map { (words: $0.0, meaning: $0.1) }.sorted { $0.words.count > $1.words.count }
    }()

    static let numbers: [String: Int] = {
        var n = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
                 "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30, "couple": 2, "pair": 2]
        for i in 1...40 { n["\(i)"] = i }
        return n
    }()
    static let pointers: Set<String> = ["last", "previous", "past", "prior", "those", "these"]
    static let ahead: Set<String> = ["next", "following", "upcoming"]

    public func parse(_ text: String) -> ParsedNote {
        let words = Self.tokens(text)
        var note = ParsedNote(), i = 0, isPanorama = false

        while i < words.count {
            let isAhead = Self.ahead.contains(words[i])
            if isAhead || Self.pointers.contains(words[i]) {
                var j = i + 1
                while j < words.count, ["a", "the", "of"].contains(words[j]) { j += 1 }
                if j < words.count, let n = Self.numbers[words[j]] {
                    note.selection = isAhead ? .next(n) : .last(n); i = j + 1
                } else if ["those", "these"].contains(words[i]) {
                    if note.selection == .unspecified { note.selection = .sinceLastNote }
                    i += 1
                } else {
                    // "the last shot" means one; "the last few" is left for you to answer.
                    // Said again without a number ("last sky" for "less sky"), it is a mishearing, not a count.
                    // "last to XPan" may well have been "last two": not clear.
                    if note.selection == .unspecified, j == words.count || words[j] != "to" { note.selection = isAhead ? .next(1) : .last(1) } else { note.unknown.append(words[i]) }
                    i += 1
                }
                continue
            }
            if let (length, meaning) = match(words, at: i) {
                switch meaning {
                case .step(let step): note.add(step)
                case .panorama: isPanorama = true
                case .place(let place): note.placement = place
                case .all: note.selection = .sinceLastNote
                case .cancel: note.cancelled = true
                case .filler: break
                }
                i += length
                continue
            }
            note.unknown.append(words[i]); i += 1
        }
        // A panorama of several photos is a join. Of one photo, it's the wide crop.
        if isPanorama, !note.steps.contains(.stitch) { if note.selection == .last(1) || note.selection == .next(1) || note.selection == .unspecified { note.add(.xpan) } else { note.add(.stitch) } }
        note.steps.sort { $0.order < $1.order }
        return note
    }

    func match(_ words: [String], at i: Int) -> (Int, Meaning)? {
        for (phrase, meaning) in Self.phrases where i + phrase.count <= words.count && Array(words[i..<i + phrase.count]) == phrase {
            return (phrase.count, meaning)
        }
        return nil
    }

    static func tokens(_ text: String) -> [String] {
        text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "x-pan", with: "xpan").replacing(/\b(tri[- ]?x|3[- ]?x|triax)\b/, with: "trix")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
    }
}

extension ParsedNote {
    /// "Last two, XPan, Velvia"
    var inWords: String {
        let which: String? = switch selection { case .last(let n): "last \(n == 1 ? "one" : "\(n)")"; case .next(let n): "next \(n == 1 ? "one" : "\(n)")"; case .sinceLastNote: "all of them"; case .unspecified: nil
            case .run(let isAhead, let from, let to): from == to ? "number \(from) \(isAhead ? "after" : "before") the note" : "\(to - from + 1) photos \(isAhead ? "after" : "before") the note" }
        let place: String? = switch placement { case .automatic: nil; case .keepTop: "keep the sky"; case .keepBottom: "keep the ground"; case .center: "keep the middle"; case .face: "keep the face"; case .eyes: "keep the eyes" }
        let words = ([which] + steps.map(\.title) + [place]).compactMap(\.self).joined(separator: ", ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
    mutating func add(_ step: Step) {
        if case .look = step { steps.removeAll { if case .look = $0 { true } else { false } } }  // last film said wins
        if !steps.contains(step) { steps.append(step) }
    }
}

/// Ties a parsed note to the exact frames shot before it. Asks instead of guessing.
public struct Planner: Sendable {
    /// "Last two" should not quietly reach back to yesterday.
    public var longestGap: TimeInterval = 6 * 3600
    public init() {}

    /// Trouble with the words themselves, whichever photos they are about.
    func objection(_ note: ParsedNote, _ transcript: String) -> Outcome? {
        if note.cancelled { return .cancelled }
        if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .question("This clip is dark, but I couldn't hear any words.") }
        if !note.unknown.isEmpty { return .question("I didn't understand “\(note.unknown.joined(separator: " "))”.") }
        if note.steps.isEmpty { return .question("I didn't hear what you want done.") }
        if note.steps.contains(.stitch), note.steps.contains(.pickEyes) { return .question("Should I stitch them, or pick the best one? I can't do both.") }
        return nil
    }

    /// A note made later in the app, about photos you tapped. Any "last" or "next" is ignored.
    public func plan(_ note: ParsedNote, transcript: String, id: String, picked: [Frame]) -> Outcome {
        if let trouble = objection(note, transcript) { return trouble }
        guard !picked.isEmpty else { return .question("Pick at least one photo.") }
        if picked.count < 2, let step = note.steps.first(where: { $0 == .stitch || $0 == .pickEyes }) { return .question("\(step.title) needs at least two photos.") }
        if note.steps.contains(.stitch), picked.count > Stitcher.most { return .question("I can stitch up to \(Stitcher.most) photos, not \(picked.count).") }
        return .ready(Job(id: id, transcript: transcript, frames: picked.sorted { $0.capturedAt < $1.capturedAt }, steps: note.steps, placement: note.placement))
    }

    public func plan(_ note: ParsedNote, transcript: String, clip: Clip, frames: [Frame], previousNote: Clip?) -> Outcome {
        if let trouble = objection(note, transcript) { return trouble }

        let (before, after) = Timeline.split(frames, at: clip)
        var isAhead = false
        switch note.selection { case .next, .run(isAhead: true, _, _): isAhead = true; default: break }
        if !isAhead, before.isEmpty { return .question("There are no photos before this note.") }

        let needsSeveral = note.steps.contains(.stitch) || note.steps.contains(.pickEyes)
        let chosen: [Frame]
        switch note.selection {
        case .last(let n):
            guard before.count >= n else {
                return .question("You said the last \(n), but there \(before.count == 1 ? "is only 1 photo" : "are only \(before.count) photos") before this note.")
            }
            chosen = Array(before.suffix(n))
        case .next(let n):
            guard after.count >= n else {
                return .question(after.isEmpty ? "You said the next \(n == 1 ? "photo" : "\(n)"), but there are no photos after this note."
                    : "You said the next \(n), but there \(after.count == 1 ? "is only 1 photo" : "are only \(after.count) photos") after this note.")
            }
            chosen = Array(after.prefix(n))
        case .run(_, let from, let to):
            let side = isAhead ? after : before.reversed()
            guard from >= 1, from <= to, to <= side.count else { return .question("I couldn't tell which photos you mean.") }
            chosen = side[(from - 1)...(to - 1)].sorted { $0.capturedAt < $1.capturedAt }
        case .sinceLastNote:
            chosen = before.filter { f in previousNote.map { f.capturedAt > $0.startedAt } ?? true }
            if chosen.isEmpty { return .question("There are no photos between this note and the one before it.") }
        case .unspecified:
            if needsSeveral { return .question("How many photos should I use?") }
            chosen = Array(before.suffix(1))
        }
        if note.steps.contains(.stitch), chosen.count > Stitcher.most { return .question("I can stitch up to \(Stitcher.most) photos, not \(chosen.count).") }
        if needsSeveral && chosen.count < 2 { return .question("\(note.steps[0].title) needs at least two photos.") }

        let job = Job(id: clip.key, transcript: transcript, frames: chosen, steps: note.steps, placement: note.placement)
        let times = (chosen.map(\.capturedAt) + [clip.startedAt]).sorted()
        if zip(times, times.dropFirst()).contains(where: { $1.timeIntervalSince($0) > longestGap }) {
            return .question("These were taken hours apart. Use them anyway?", suggestion: job)
        }
        return .ready(job)
    }
}
