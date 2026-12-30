import Foundation

/// The conversation about one photo: what you said, what it answered, what came of it, and whether you kept it.
/// It lives as long as the photo is open, and only on the phone. The last few sentences go along with the next one, so "a bit less" means something.
public struct Memory: Sendable {
    /// One look it took. The first does what you asked, the others check what came of it.
    public struct Look: Sendable {
        public let advice: Advice, isCheck: Bool
        /// The picture it was shown.
        public internal(set) var seen: Data?
        public internal(set) var after: Job
    }
    public struct Turn: Sendable, Identifiable {
        public let id: Int, said: String, wasShown: Bool, before: Job
        /// From the camera, not said here.
        public var isNote = false
        public internal(set) var looks: [Look]
        /// Why you didn't get all of it.
        public internal(set) var trouble = ""
        /// You took it back.
        public internal(set) var isBack = false

        var after: Job { looks.last?.after ?? before }
        public var answer: String { looks.first?.advice.words ?? "" }
        /// Nobody understood it, or there was no signal: nothing came of it, and nothing about it is sent.
        var hasFailed: Bool { looks.isEmpty }
        var isUndo: Bool { looks.first?.advice.wishes.contains(.undo) == true }
        /// What one look changed, in words. Only what was really done.
        public func did(_ look: Int) -> [String] {
            let now = looks[look].after, was = look == 0 ? before : looks[look - 1].after
            if look == 0, now != was { if isUndo { return ["Took that back"] }; if now.steps.isEmpty { return ["Back to the original"] } }
            return now.changes(since: was)
        }
    }
    public private(set) var turns: [Turn] = []
    private var count = 0
    public init() {}

    /// What you said on a voice note, and what was made of it.
    public init(note: String, _ job: Job) {
        var empty = job; empty.steps = []; empty.placement = .automatic; empty.held = nil
        hear(note, before: empty, after: job); turns[0].isNote = true
    }
    /// `again`: the same request once more, now that it sees the photo. That's still one thing you said. Without `advice`, it failed.
    public mutating func hear(_ words: String, shown: Bool = false, before: Job, after: Job, _ advice: Advice? = Advice(wishes: []), seen: Data? = nil, trouble: String = "", again: Bool = false) {
        if again, let last = turns.last, last.said == words { if advice == nil { turns[turns.count - 1].trouble = trouble; return }; turns.removeLast() }
        count += 1; turns.append(Turn(id: count, said: words, wasShown: shown, before: before, looks: advice.map { [Look(advice: $0, isCheck: false, seen: seen, after: after)] } ?? []))
        turns[turns.count - 1].trouble = trouble == advice?.words ? "" : trouble; tidy()
    }
    /// It looked at its own work. `isSettled`: what couldn't be done at first now is.
    public mutating func checked(_ advice: Advice, seen: Data?, after: Job, isSettled: Bool = false) {
        guard let last = turns.indices.last, !turns[last].hasFailed else { return }
        turns[last].looks.append(Look(advice: advice, isCheck: true, seen: seen, after: after)); if isSettled { turns[last].trouble = "" }; tidy()
    }
    /// Making it showed that part of it isn't in the photo. So that wasn't done, and the conversation says so.
    public mutating func missed(_ idle: [Step], was: Job, now: Job, trouble: String) {
        guard let last = turns.indices.last, !turns[last].isBack, let look = turns[last].looks.indices.last, turns[last].after.steps.contains(where: idle.contains) else { return }
        if turns[last].after == was { turns[last].looks[look].after = now } else { turns[last].looks[look].after.steps.removeAll(where: idle.contains) }
        turns[last].trouble = trouble
    }
    /// You took something back. Only when that was what you said, and not a film you tapped since, is it noted.
    public mutating func undid(to job: Job) { if let i = turns.lastIndex(where: { $0.before != $0.after && !$0.isBack && !$0.isUndo && !$0.isNote }), turns[i].before == job { turns[i].isBack = true } }
    /// The pictures it was shown take room, and only the last ones are worth it. The words all stay.
    private mutating func tidy() {
        var left = 12
        for i in turns.indices.reversed() { for k in turns[i].looks.indices.reversed() where turns[i].looks[k].seen != nil { left -= 1; if left < 0 { turns[i].looks[k].seen = nil } } }
    }

    private func sent(again words: String?) -> [Turn] { let all = turns.filter { !$0.hasFailed && !$0.isNote }; return words != nil && all.last?.said == words ? all.dropLast() : all }
    /// What goes along with the next request: your last five sentences.
    public func earlier(again words: String? = nil) -> [String] { sent(again: words).suffix(5).map { $0.said + ($0.isBack ? " (then took that back)" : "") } }
    /// And the last thing it told you, so "yes, do that" means something.
    public func answer(again words: String? = nil) -> String { sent(again: words).last.map { $0.isBack ? "" : $0.answer } ?? "" }
}

extension Job {
    /// What's different from how it was, in words: "Darker sky", or "Brighter sky" when some of that was taken back.
    public func changes(since old: Job) -> [String] {
        func turned(_ tweak: Tweak, by amount: Int) -> String { Step.tune(Tweak(tweak.knob, tweak.part, amount, at: tweak.spot)).title }
        var words = steps.filter { !old.steps.contains($0) }.map { step in
            if case .tune(let now) = step, let was = old.tweaks.first(where: { $0.isSame(as: now) }) { turned(now, by: now.amount - was.amount) } else { step.title }
        }
        for step in old.steps where !steps.contains(step) {
            switch step {
            case .tune(let was): if !tweaks.contains(where: { $0.isSame(as: was) }), balance == old.balance { words.append(turned(was, by: -was.amount)) }          // white balance takes the place of the tints
            case .xpan, .crop: if shape == nil { words.append("Full photo") }
            default: if !steps.contains(where: { $0.order == step.order || ($0.isTurning && step.isTurning) }) { words.append(step.isTurning ? "Turned back" : step.isCloser ? "Not as close" : "Took off \(step.title)") }
            }
        }
        if words.isEmpty, placement != old.placement || held != old.held { words = ["Moved the crop"] }
        return words
    }
}

/// What it tells you when there's more to say than what was done.
public struct Reply: Equatable, Sendable {
    public let text: String, needsPhoto: Bool
    /// What the log gets. Its own words may be about what's in your photo, so there it only says that it answered.
    public let inLog: String

    /// Something the app says.
    public init(text: String, needsPhoto: Bool = false) { self.text = text; self.needsPhoto = needsPhoto; inLog = text }
    /// Something the model says.
    public init(ownWords text: String, needsPhoto: Bool = false) { self.text = text; self.needsPhoto = needsPhoto; inLog = "an answer in its own words" }
}
