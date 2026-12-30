import Foundation
import HeyDarkroomCore
import Observation

/// One picture you're looking at: which photos, what to do to them, and what you decided.
@MainActor @Observable
final class Picture: Identifiable {
    enum Decision { case keep, delete }

    let id: String
    /// What you said on the voice note, if it came from one.
    let said: String?
    /// The photos it was asked for, even when you go back to separate ones.
    let frames: [Frame]
    enum Kind { case one, stitch, best }
    let kind: Kind
    private(set) var job: Job
    /// Where you put the crop, once you've moved it.
    var position: Double?
    /// How it was before each change, to go back one at a time.
    private var past: [(job: Job, position: Double?)] = []
    var canUndo: Bool { !past.isEmpty }
    /// Another of the best three, if you picked one yourself.
    private(set) var chosen: Frame?
    var decision: Decision?
    /// Carried out. The page can still show what you decided while it closes, or after something stopped the rest.
    var isDone = false

    /// What you asked for last, until you change something yourself. So it can be asked again with the photo, without saying it twice.
    struct Request { let said: [String], wasShown: Bool, before: Job }
    var request: Request?
    /// The conversation about it so far: what you said, what it answered, and what came of it.
    private(set) var memory: Memory
    /// `shown`: what Gemini saw, if you showed it. Without `advice` it failed, and `reply` says why.
    func heard(_ words: String, before: Job, _ advice: Advice?, isShown: Bool, seen: Data? = nil, _ reply: Reply?, again: Bool) { memory.hear(words, shown: isShown, before: before, after: job, advice, seen: seen, trouble: reply?.text ?? "", again: again) }
    /// Why you didn't get all of it. One at a time, the latest. `needsPhoto`: it could be done by someone who sees the photo.
    var reply: Reply?

    fileprivate(set) var result: Developed?
    fileprivate(set) var problem: String?
    fileprivate(set) var isWorking = false
    /// Made at full size to look at closely, uncropped. The last few, to go back and forth.
    @ObservationIgnored fileprivate var closeUps: [Developed] = []

    init(_ job: Job, said: String? = nil) { memory = said.map { Memory(note: $0, job) } ?? Memory(); id = job.id; self.job = job; self.said = said; frames = job.frames; kind = job.steps.contains(.stitch) ? .stitch : job.steps.contains(.pickEyes) ? .best : .one }

    /// One film at a time, and always in the order the work is done.
    func set(_ steps: [Step], placement: Placement? = nil) {
        var next = job; next.steps = steps.inOrder; if let placement { next.placement = placement }
        change(to: next)
    }
    private func change(to next: Job) {
        guard next != job else { return }
        past = past.suffix(30) + [(job, position)]; request = nil; reply = nil
        if !Self.cropsAlike(next, job) { position = nil }          // where one crop sat says nothing about another
        if next.placement != job.placement || next.held != job.held { result = nil }
        job = next; problem = nil
    }
    private static func cropsAlike(_ a: Job, _ b: Job) -> Bool { a.shape == b.shape && a.placement == b.placement && a.held == b.held && a.steps.filter(\.isCloser) == b.steps.filter(\.isCloser) }
    /// It looked at its own work and puts something right. That's still the same request: one Undo takes all of it back.
    func touchUp(_ check: Advice, seen: Data) {
        let wishes = check.wishes, turns = wishes.contains { if case .step(let step) = $0 { step.isTurning } else { false } }
        var next = job; next.take(wishes); defer { memory.checked(check, seen: seen, after: job, isSettled: turns) }
        guard next != job else { return }
        if job == request?.before { past = past.suffix(30) + [(job, position)] }          // the first look came to nothing, so this is what you can undo
        job = next; problem = nil
        if turns { reply = nil }          // the phone found nothing to level it by, but by eye it worked
    }
    /// What you said, on top of what's there already.
    func take(_ wishes: [Wish]) { if wishes.contains(.undo) { undo() } else { var next = job; next.take(wishes); change(to: next) } }
    func undo() { guard let last = past.popLast() else { return }; if last.job.placement != job.placement || last.job.held != job.held { result = nil }; (job, position) = last; problem = nil; request = nil; reply = nil; memory.undid(to: job) }
    /// It's made. What it looked for and didn't find, it didn't do: that's no part of your edit, and there's nothing to undo.
    fileprivate func take(_ made: Developed) {
        result = made; problem = nil
        guard !made.idle.isEmpty else { return }
        var rest = job; rest.steps.removeAll(where: made.idle.contains)
        if let last = past.last {
            // Straightening took the place of what you had turned by hand. It found nothing to go by, so that's back.
            if made.idle.contains(where: \.isLeveling), !rest.steps.contains(where: \.isTurning) { rest.steps = (rest.steps + last.job.steps.filter { $0.isTurning && !made.idle.contains($0) }).inOrder }
            // The same for a closer crop. And the crop is where you had put it, unless you've moved it since.
            if made.idle.contains(where: \.isCloser), !rest.steps.contains(where: \.isCloser) { rest.steps = (rest.steps + last.job.steps.filter { $0.isCloser && !made.idle.contains($0) }).inOrder }
            if position == nil, Self.cropsAlike(rest, last.job) { position = last.position }
            if rest.steps == last.job.steps, rest.start == last.job.start, rest.shape == nil || (rest.placement == last.job.placement && rest.held == last.job.held) { rest = last.job; past.removeLast() }
        }
        if rest.steps == job.steps.filter({ !made.idle.contains($0) }) { result?.job = rest }          // the same picture, so it needn't be made again
        memory.missed(made.idle, was: job, now: rest, trouble: made.missed.joined(separator: " ")); job = rest
        reply = Reply(text: made.missed.joined(separator: " "), needsPhoto: request?.wasShown == false && made.idle.contains(where: \.isCloser))
    }
    var film: Film? {
        get { job.film }
        set { set(job.steps.filter { if case .look = $0 { false } else { true } } + (newValue.map { [.look($0)] } ?? [])) }
    }
    /// Nil is the whole photo.
    var shape: Crop? {
        get { job.shape }
        set { take([newValue.map { .step($0 == .xpan ? .xpan : .crop($0)) } ?? .wholePhoto]) }
    }
    /// Every photo has both a raw and a finished picture, so there's something to choose.
    var canChoose: Bool { !isSeparate && frames.allSatisfy(\.hasBoth) }
    /// Work from the raws, or from the finished pictures. Until you say, film looks start from the raws where they can.
    func start(from start: Job.Start) { if job.start != start { var next = job; next.start = start; change(to: next) } else if problem != nil { tryAgain() } }
    /// What's on screen, or about to be.
    var isFromRaw: Bool { !isPlain && (isReady ? result?.isFromRaw == true : job.startsFromRaw) }
    /// The raw with nothing done to it, once it has been looked at.
    fileprivate(set) var rawShot: URL?
    /// You plugged the camera back in.
    func tryAgain() { problem = nil; attempt += 1 }
    private(set) var attempt = 0
    /// Photos that don't join never will, so there's no point offering it.
    var canRetry = true
    func choose(_ frame: Frame) { if chosen != frame { chosen = frame; problem = nil } else if problem != nil { tryAgain() } }

    /// Several photos kept as they are.
    var isSeparate: Bool { frames.count > 1 && job.steps.isEmpty }
    var isStitch: Bool { job.steps.contains(.stitch) }
    var isBestOf: Bool { job.steps.contains(.pickEyes) }
    /// Nothing to make: the photo is saved as the camera made it. A raw has to be developed.
    var isPlain: Bool { job.steps.isEmpty && (job.start != .raw || isSeparate) }
    /// What's on screen matches what you asked for.
    var isReady: Bool { isPlain || (problem == nil && result?.job == job && (chosen == nil || result?.frames == [chosen!])) }
    var strip: Double? { shape != nil && result?.strip != nil ? position ?? result?.strip?.position : nil }

    /// "4 joined · XPan · Reala Ace". Empty when nothing was done.
    var inWords: String {
        let first = [isSeparate ? "\(frames.count) separate" : nil, isStitch ? "\(frames.count) joined" : nil, isBestOf ? "Best of \(frames.count)" : nil].compactMap(\.self)
        let rest = job.steps.filter { $0 != .stitch && $0 != .pickEyes }.map(\.title)
        return (first + rest + (job.steps.isEmpty && !isPlain ? ["From RAW"] : [])).joined(separator: " · ")
    }
}

extension DarkroomModel {
    /// Makes what you asked for. Settings can change meanwhile: only the latest ones count, and only one picture is made at a time.
    func develop(_ picture: Picture) async {
        let job = picture.job, chosen = picture.chosen
        guard !picture.isReady else { return }
        picture.isWorking = true
        let asked = Date.now
        await makeWay(for: picture)
        await gate.enter()
        defer { Task { await gate.leave() } }
        func isLatest() -> Bool { picture.job == job && picture.chosen == chosen }
        guard !Task.isCancelled, isLatest(), !picture.isReady else { if isLatest() { picture.isWorking = false }; return }
        do {
            var made = try await room.develop(job, position: picture.position, using: chosen, quick: true)
            guard isLatest() else { return }
            if chosen != nil, let before = picture.result?.choices, !before.isEmpty { made.choices = before }
            picture.take(made)
            if job.steps.isEmpty { picture.rawShot = made.after }
            if !made.idle.isEmpty { room.onEvent?("left out what it couldn't find, now \(picture.job.log)") }
            room.onTimes?("asked for to shown: \(String(format: "%.2f", Date.now.timeIntervalSince(asked))) s")
        } catch {
            guard isLatest() else { return }
            if !(error is CancellationError) { picture.problem = explain(error); picture.canRetry = !(error is Stitcher.Failure) }
        }
        picture.isWorking = false
    }

    /// What goes into Photos: the picture you looked at, made again at full size, with the strip where you saw it.
    func finished(_ picture: Picture) async throws -> Developed {
        await develop(picture)
        guard let seen = picture.result, picture.isReady else { throw Trouble(picture.problem ?? "That picture couldn't be made.") }
        guard !seen.isUntouched else { return seen }
        let job = seen.asSeen, position = picture.position ?? seen.strip?.position          // whatever happens on screen while we wait
        await stopGettingReady()          // full size needs the room
        await gate.enter()
        defer { Task { await gate.leave() } }
        if let same = closeUp(of: picture, job, seen.frames) { return same }          // you've looked at it up close, so it's there
        return try await room.develop(job, position: position, using: job.steps.contains(.stitch) ? nil : seen.frames.first)
    }
    private func closeUp(of picture: Picture, _ job: Job, _ frames: [Frame]) -> Developed? { picture.closeUps.last { $0.job == job && $0.frames == frames && FileManager.default.fileExists(atPath: $0.after.path) } }

    /// What's on screen at full size, to look at it closely. For a crop that's the whole picture it's cut from, as on screen.
    func fullSize(_ picture: Picture, original: Bool) async -> URL? {
        guard let frame = picture.result?.frames.first ?? picture.frames.last else { return nil }
        if original || (picture.film == nil && !picture.isStitch && !picture.isFromRaw && !picture.job.steps.contains(where: \.hasDetails)) { return await room.original(of: frame) }
        guard picture.isReady, let seen = picture.result else { return nil }
        var job = seen.asSeen; job.take([.wholePhoto])
        if let made = closeUp(of: picture, job, seen.frames) { return made.after }
        await stopGettingReady(); await gate.enter()
        defer { Task { await gate.leave(); getReady() } }
        guard !Task.isCancelled, let made = try? await room.develop(job, using: picture.isStitch ? nil : frame) else { return nil }
        picture.closeUps = picture.closeUps.suffix(3) + [made]
        return made.after
    }
    /// The picture on screen, to show to Gemini: exactly what you see, small, and nothing else about it.
    func glance(at picture: Picture) async throws -> Glance {
        if picture.isSeparate { throw Trouble("Join them first, or open one of them.") }
        for _ in 0..<2 where !picture.isReady { await develop(picture) }          // what it can't find is left out, and then the picture is made once more
        if picture.isPlain {
            guard let frame = picture.result?.frames.first ?? picture.frames.last, let photo = await room.original(of: frame) else { throw Trouble("That photo isn't here yet. Try again in a moment.") }
            return try await room.glance(at: photo, of: frame)
        }
        guard picture.isReady, let made = picture.result else { throw Trouble("That picture isn't ready yet. Try again in a moment.") }
        return try await room.glance(at: made.after, made, position: picture.position)
    }
    struct Trouble: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }
}

/// Full-size pictures take a lot of memory, so they are made one after another.
actor Gate {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func enter() async { if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true } }
    func leave() { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }
}
