import CoreImage
import Foundation
import ImageIO

/// Speech to text on the phone. More than one version when there is more than one engine.
public protocol Transcriber: Sendable { func transcribe(_ clip: URL) async throws -> [String] }
/// One picture on its way to the file of record.
public struct FinishedPhoto: Sendable {
    public var name: String            // as the camera called it
    public var edited: URL?            // nil when you chose the original
    public var original: URL?          // the raw when there is one; nil for a stitched picture
    public var camera: URL?            // the camera's own HEIF or JPEG, when saving unedited
    public var capturedAt: Date
    public var recipe: Data            // what was done, so an edit can be understood later
    public var source: Frame?          // the photo it's named and dated after
    public var place: Place?           // where it was taken, if any of its photos knows
    public var mayGuessPlace = false   // nobody knows, and you didn't take the place away yourself
}
/// Puts a finished picture somewhere: Photos on the phone, a folder on the Mac.
public protocol ResultSaver: Sendable { func save(_ photo: FinishedPhoto) async throws -> String }

public struct Developed: Sendable, Identifiable {
    public var job: Job
    public let frames: [Frame]         // the photos this picture was really made from
    public let before: URL             // working copy of the original
    public let full: URL               // finished colour, not cropped yet (for moving the strip)
    public let after: URL
    /// True when all you wanted was the best of several: nothing was edited, so the camera's own files are saved.
    public var isUntouched = false
    public var strip: StripChoice?
    public var warnings: [String] = []
    /// What wasn't done, because what it's about isn't in the photo. And that in words, which are among the warnings too.
    public var idle: [Step] = [], missed: [String] = []
    /// The film look couldn't start from a raw, and why. It's among the warnings too.
    public var inexact: String?
    /// What it was really made from.
    public var isFromRaw = false
    /// When you asked for the best of several: the top three, best first.
    public var choices: [Frame] = []
    /// Where things in the photo went when it was turned and brought closer, in shares from the bottom left. Before the crop to a shape.
    var trail = CGAffineTransform.identity
    /// Width by height of what it was made from, before any crop or turn. Nil when nothing was done to it.
    var shape: Double?
    public var id: String { job.id }
    /// The same job, tied to what it was really made from. Made again at full size, it can't turn to a raw that has arrived since.
    public var asSeen: Job {
        var job = job
        if job.start == nil, !isUntouched {
            if isFromRaw { if job.frames.allSatisfy({ $0.raw != nil }) { job.start = .raw } } else if job.frames.allSatisfy({ ($0.heif ?? $0.jpeg) != nil }) { job.start = .picture }
        }
        return job
    }
}

extension Task where Success == Void, Failure == any Error {
    /// Waits for work that others may be waiting for too. When you give up, you're free at once, even if the work can't be stopped.
    public func orGiveUp() async throws {
        let (over, end) = AsyncThrowingStream<Void, any Error>.makeStream()
        Task<Void, Never> { do { try await value; end.finish() } catch { end.finish(throwing: error) } }
        for try await _ in over {}
        try Task<Never, Never>.checkCancellation()
    }
}

/// Everything learned from one look at the card.
public struct CardReading: Sendable {
    public var notes: [NoteResult] = []
    public var frames: [Frame] = []
    public var warnings: [String] = []
    public var clips: [Clip] = []
    /// What was heard in each dark video, by clip key. A backup may see this.
    public var said: [String: String] = [:]
    /// The short, dark videos, by clip key. They count as notes. Any other is private until the phone's own model hears a request in it.
    public var dark: Set<String> = []
    /// Videos that don't look or sound like notes. You can have them listened to anyway.
    public var others: [Clip] = []
    /// What was measured about each video: names and numbers, for finding out why a note was missed.
    public var report: [String] = []
    /// Why the model chosen in Settings couldn't be used.
    public var readerProblem: String?
    /// Why no note could be turned into text, when that is so for all of them.
    public var speechProblem: String?
    public init() {}
}

/// The whole app without a screen: card in, finished pictures out.
public struct Darkroom: Sendable {
    public var scanner = CardScanner(), detector = NoteDetector(), parser = NoteParser(), planner = Planner(), finder = StripFinder()
    public var backup: (any NoteReader)?
    /// The language model on the phone, which reads what isn't said in the usual words.
    public var phone: (any NoteReader)?
    let transcriber: any Transcriber, ledger: Ledger, work: URL, shelf: FilmShelf
    let context: CIContext
    let details = DetailShelf(), lights = LightShelf(), copying = CopyLine()
    /// Told how long each stage took, once for every picture made.
    public var onTimes: (@Sendable (String) -> Void)?
    /// Told what you asked for a picture on screen, who understood it, and what was measured and done. Never which photo, never what's said on a clip, never a key.
    public var onEvent: (@Sendable (String) -> Void)?
    /// For pictures that live in Photos and not on a card: makes the file a frame stands for, just before it's needed.
    /// They're in Photos already, so an edit is saved without another copy of the original.
    public var fetch: (@Sendable (Frame, Want) async throws -> Void)?
    /// The finished picture, or its raw. A raw can be in iCloud: nobody waits for that just in case.
    public enum Want: Sendable { case picture, raw, rawIfHere }
    /// `raws` are the photos whose raw is wanted too. Without it a photo still has its finished picture, unless you asked for the raw yourself.
    func bring(_ frames: [Frame], raws: [Frame] = [], _ want: Want = .raw, isNeeded: Bool = false) async throws {
        guard let fetch else { return }
        try await StageTimes.stage("fetch") {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for frame in frames { group.addTask {
                    try await fetch(frame, .picture)
                    if raws.contains(frame), frame.raw != nil { do { try await fetch(frame, want) } catch { try Task.checkCancellation(); if isNeeded { throw DarkroomError.rawAway } } }
                } }
                try await group.waitForAll()
            }
        }
    }
    /// A card that was pulled out is worth an error. A raw that Photos couldn't give isn't.
    private func hasRaw(_ frame: Frame) -> Bool { frame.raw.map { fetch == nil || FileManager.default.fileExists(atPath: $0.path) } ?? false }
    /// The film looks were measured on Sony raws. Others are developed first, and then get the look a finished picture would.
    private static func isMeasured(_ raw: URL?) -> Bool { raw?.pathExtension.uppercased() == "ARW" }
    /// Nil when it's what you chose.
    private static func whyNotExact(_ job: Job, _ frames: [Frame], _ film: Film) -> String? {
        if job.start == .picture { return nil }
        if job.start == .raw { return "Fuji's looks are made for Sony raws, so \(film.title) is close, not exact." }
        let why = if frames.count > 1 {
            frames.contains { $0.raw == nil && $0.versions?.hasRaw != true } ? "Not every photo has a raw" : "The raws couldn't be used"
        } else if frames[0].prefersRaw { "Couldn't use the raw" }
        else if let versions = frames[0].versions, versions.hasRaw { versions.isEdited ? "This starts from the edited version, not the raw" : "This starts from the finished picture, not the raw" }
        else { "This photo has no raw" }
        return "\(why), so \(film.title) is close, not exact."
    }

    /// Film looks you've imported.
    public var films: [Film] { shelf.available }

    public init(transcriber: any Transcriber, backup: (any NoteReader)? = nil, phone: (any NoteReader)? = nil, ledger: Ledger, work: URL, shelf: FilmShelf = .standard) {
        self.transcriber = transcriber; self.backup = backup; self.phone = phone; self.ledger = ledger; self.work = work; self.shelf = shelf
        context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
                                      .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .memoryTarget: 256])
    }

    /// Finds the notes and turns each one into a job or a question.
    public func readNotes(from card: URL, progress: @Sendable (String) -> Void = { _ in }) async throws -> CardReading {
        progress("Looking through the card")
        let start = Date()
        let contents = try await scanner.scan(card)
        var reading = CardReading(), previous: Clip?
        reading.report.append("\(contents.frames.count) photos and \(contents.clips.count) videos found in \(String(format: "%.1f", Date().timeIntervalSince(start)))s")
        reading.frames = contents.frames; reading.warnings = contents.warnings
        if ledger.wasDamaged { reading.warnings.append("Notes you've already done may show up again.") }
        reading.clips = contents.clips

        // First the words of every video, so that each note can be understood with the others around it.
        var heard: [String: [String]] = [:]
        for clip in contents.clips {
            guard let audio = clip.listenTo, await ledger.entry(for: clip.key) == nil else { continue }
            progress("Looking at your videos")
            let look = await detector.look(at: clip); if look.isDark { reading.dark.insert(clip.key) }
            if look.isDark || clip.duration <= detector.maxSeconds {
                progress(await AppleTranscriber.isInstalled ? "Listening to your voice notes" : "Getting Apple's speech model (first time only)")
                heard[clip.key] = await listen(to: clip, audio, in: &reading)
            }
            reading.report.append("\(clip.id) \(String(format: "%.1f", clip.duration))s \(clip.proxy == nil ? "main" : "proxy") \(look.isDark ? "dark" : "not dark") \(look.levels.map { String(format: "%.2f/%.2f", $0.mean, $0.bright) }.joined(separator: " "))")
        }
        // Not those of an ordinary video: a backup would read them along with the note next to it, and they may be private talk.
        for (key, versions) in heard where reading.dark.contains(key) { reading.said[key] = versions.first }

        for clip in contents.clips {
            guard let audio = clip.listenTo else { continue }
            if await ledger.entry(for: clip.key) != nil { reading.notes.append(.init(clip: clip, transcript: "", outcome: .alreadyDone)); continue }
            let isDark = reading.dark.contains(clip.key), began = Date()
            // Notes are short and dark. A short video in which anything is said may be one too, dark or not.
            guard isDark || !(heard[clip.key] ?? []).isEmpty else { reading.others.append(clip); continue }
            progress("Working out what you want")
            // A backup that failed once (no signal, a wrong key) isn't tried again for every note: that could take minutes.
            guard let note = try await work(out: clip, audio, heard[clip.key] ?? [], in: &reading, asking: reading.readerProblem == nil ? backup : nil, isSurelyANote: isDark) else { reading.others.append(clip); continue }
            reading.report.append("\(clip.id) \(note.transcript.count) letters: \(note.outcome.inShort), \(String(format: "%.1f", Date().timeIntervalSince(began)))s")
            reading.notes += await expand(note)
        }
        return reading
    }

    /// What Apple's speech engines hear, on this device. nil when they can't be used.
    private func listen(to clip: Clip, _ audio: URL, in reading: inout CardReading) async -> [String]? {
        do { return try await transcriber.transcribe(audio).filter { !$0.isEmpty } } catch {
            if let trouble = error as? SpeechTrouble, trouble != .noSound { if backup?.listens != true { reading.speechProblem = trouble.localizedDescription } }
            else if error as? SpeechTrouble != .noSound { reading.warnings.append("Couldn't listen to \(clip.id): \(error.localizedDescription)") }
            return nil
        }
    }
    /// nil: only a video in which people talk, not a note.
    private func work(out clip: Clip, _ audio: URL, _ versions: [String], in reading: inout CardReading, asking backup: (any NoteReader)?, isSurelyANote: Bool) async throws -> NoteResult? {
        if versions.isEmpty, backup?.listens != true { return NoteResult(clip: clip, transcript: "", outcome: .question(reading.said[clip.key] == nil && reading.speechProblem != nil ? "I couldn't listen to this note." : "This clip is dark, but I couldn't hear any words.")) }
        let timeline = Timeline(around: clip, frames: reading.frames, clips: reading.clips, said: reading.said), frames = reading.frames
        let previous = reading.clips.last { $0.startedAt < clip.startedAt }
        let got = try await understand(versions, clip: audio, timeline: timeline, asking: backup, isSurelyANote: isSurelyANote)
        if let problem = got.problem { reading.readerProblem = problem }
        guard got.isRequest else { return nil }
        var outcome = got.outcome { planner.plan($0, transcript: got.said, clip: clip, frames: frames, previousNote: previous) }
        let isRough = got.note?.isRough == true
        switch outcome {
        case .ready(let job): outcome = .ready(await settle(job, timeline, isRough: isRough))
        case .question(let why, let job?): outcome = .question(why, suggestion: await settle(job, timeline, isRough: isRough))
        default: break
        }
        return NoteResult(clip: clip, transcript: got.said, outcome: outcome)
    }
    /// Photos to be joined must show the same scene, and that can be checked: do they overlap? An exact number that fits is left alone.
    /// After "I think six or seven", or when some don't fit, it's the whole set around them that was shot the same way and overlaps.
    func settle(_ job: Job, _ timeline: Timeline, isRough: Bool) async -> Job {
        guard job.steps.contains(.stitch), job.frames.count > 1 else { return job }
        let isAhead = timeline.after.contains(job.frames[0]), side = isAhead ? timeline.after : timeline.before, chosen = Set(job.frames.map(\.id))
        guard let from = side.firstIndex(where: { chosen.contains($0.id) }), let to = side.lastIndex(where: { chosen.contains($0.id) }) else { return job }
        let usual = Dictionary(grouping: side[from...to], by: \.setup).max { $0.value.count < $1.value.count }?.key ?? nil
        func isNear(_ a: Int, _ b: Int) -> Bool { abs(side[a].capturedAt.timeIntervalSince(side[b].capturedAt)) < 60 }
        var low = from, high = to
        while low > 0, isNear(low, low - 1), from - low < 12 { low -= 1 }
        while high < side.count - 1, isNear(high, high + 1), high - low < 35 { high += 1 }
        let pool = side[low...high].filter { $0.setup == usual && $0.finished != nil }
        guard pool.count > 1, let links = try? await Stitcher.links(pool.map { $0.finished! }) else { return job }
        // Everything joined to everything else, directly or through others.
        var group = Array(pool.indices)
        for i in pool.indices { for j in pool.indices where links[i][j] > 0 && group[i] != group[j] { let old = group[j]; for k in group.indices where group[k] == old { group[k] = group[i] } } }
        let sets = Dictionary(grouping: pool.indices, by: { group[$0] }).values.map { $0.map { pool[$0] } }
        if !isRough, sets.contains(where: { chosen.isSubset(of: $0.map(\.id)) }) { return job }
        func wanted(_ set: [Frame]) -> Int { set.count { chosen.contains($0.id) } }
        guard let best = sets.max(by: { (wanted($0), $0.count) < (wanted($1), $1.count) }), best.count > 1, best.count <= Stitcher.most, wanted(best) > 0 else { return job }
        var job = job; job.frames = best.sorted { $0.capturedAt < $1.capturedAt }
        return job
    }
    /// For a note that is still a question, after you set up a backup, or a video you say is a note.
    public func readAgain(_ note: NoteResult, in reading: CardReading) async -> (note: NoteResult, problem: String?) {
        var scratch = CardReading(); scratch.frames = reading.frames; scratch.clips = reading.clips; scratch.said = reading.said; scratch.dark = reading.dark
        guard let audio = note.clip.listenTo else { return (note, nil) }
        let versions = await listen(to: note.clip, audio, in: &scratch) ?? [], isDark = reading.dark.contains(note.clip.key); if isDark { scratch.said[note.clip.key] = versions.first }
        do {
            if let new = try await work(out: note.clip, audio, versions, in: &scratch, asking: backup, isSurelyANote: isDark) { return (new, scratch.readerProblem) }
        } catch { return (note, nil) }
        // Listened to now, and nothing asked in it. A question that already has words says more than this would.
        guard note.transcript.isEmpty else { return (note, scratch.readerProblem) }
        return (NoteResult(clip: note.clip, transcript: versions.first ?? "", outcome: .question(versions.isEmpty ? "I couldn't hear any words." : "I'm not sure what you said."), id: note.id), scratch.readerProblem)
    }

    /// What the words mean. `isSure` false means it's a guess to offer, not to act on.
    public struct Understood: Sendable {
        public var said: String, note: ParsedNote?, isSure = true, isRequest = true, problem: String? = nil
        init(said: String, note: ParsedNote?, isSure: Bool = true, isRequest: Bool = true, problem: String? = nil) { self.said = said; self.note = note; self.isSure = isSure; self.isRequest = isRequest; self.problem = problem }
        init(_ r: Reading, problem: String? = nil) { self.init(said: r.said, note: r.note, isSure: r.isSure, isRequest: r.isRequest, problem: problem) }
        func outcome(_ plan: (ParsedNote) -> Outcome) -> Outcome {
            guard let note else { return .question("I'm not sure what you said.") }
            let outcome = plan(note)
            if isSure { return outcome }
            return switch outcome {
            case .ready(let job): .question("Did you mean “\(note.inWords)”?", suggestion: job)
            case .cancelled: .question("Did you say “never mind”? Then tap Ignore.")       // never dropped on a guess
            default: outcome
            }
        }
    }
    /// Set words, heard the same by both of Apple's engines, need no model. Anything else goes to the model you chose in Settings, with everything shot
    /// around the note (28 of 28 rambling notes right in tests), or without one to Apple's own on the phone (11 of 28).
    public func understand(_ versions: [String], clip: URL? = nil, timeline: Timeline? = nil) async throws -> Understood { try await understand(versions, clip: clip, timeline: timeline, asking: backup, isSurelyANote: true) }
    private func understand(_ versions: [String], clip: URL?, timeline: Timeline?, asking backup: (any NoteReader)?, isSurelyANote: Bool) async throws -> Understood {
        let read = versions.map { (said: $0, note: parser.parse($0)) }, clear = read.filter(\.note.isClear), meanings = Set(clear.map(\.note))
        if let first = read.first, clear.count == read.count, meanings.count == 1 { return Understood(said: first.said, note: first.note) }
        let heard = Heard(versions: versions, clip: clip, timeline: timeline)
        var guess: Reading?, problem: String?
        func askPhone() async throws { if guess == nil, let phone, !versions.isEmpty { do { guess = try await phone.read(heard) } catch let stop as CancellationError { throw stop } catch {} } }
        if let backup, !versions.isEmpty || (backup.listens && clip != nil) {
            // An ordinary video may hold private talk. Unless it's dark, its sound and words stay here until the phone's own model takes it for a note.
            if !isSurelyANote { try await askPhone() }
            if isSurelyANote || guess?.isRequest == true {
                do { return Understood(try await backup.read(heard)) } catch let stop as CancellationError { throw stop } catch { problem = error.localizedDescription }       // offline, or a wrong key
            }
        }
        if versions.isEmpty { return Understood(said: "", note: ParsedNote(), problem: problem) }
        if meanings.count == 1 { return Understood(said: clear[0].said, note: clear[0].note, isSure: clear[0].note.selection != .unspecified, problem: problem) }
        try await askPhone()
        if let guess, guess.isRequest || !isSurelyANote { return Understood(Reading(said: guess.said, note: guess.note, isSure: guess.isSure && guess.note.isClear, isRequest: guess.isRequest), problem: problem) }
        return Understood(said: versions.last ?? "", note: versions.count == 1 ? read[0].note : nil, problem: problem)
    }

    /// One entry for each picture the note will make, leaving out those made on an earlier visit.
    public func expand(_ note: NoteResult) async -> [NoteResult] {
        guard case .ready(let job) = note.outcome else { return [note] }
        var left: [NoteResult] = []
        for one in job.split where await ledger.entry(for: one.id) == nil { left.append(NoteResult(clip: note.clip, transcript: note.transcript, outcome: .ready(one), id: one.id)) }
        return left.isEmpty ? [NoteResult(clip: note.clip, transcript: note.transcript, outcome: .alreadyDone)] : left
    }

    /// You typed what you meant. Same rules, same frames.
    public func replan(_ clip: Clip, saying text: String, in reading: CardReading) async -> NoteResult {
        let previous = reading.clips.last { $0.startedAt < clip.startedAt }
        let got = (try? await understand([text], timeline: Timeline(around: clip, frames: reading.frames, clips: reading.clips, said: reading.said))) ?? Understood(said: text, note: parser.parse(text))
        return NoteResult(clip: clip, transcript: text, outcome: got.outcome { planner.plan($0, transcript: text, clip: clip, frames: reading.frames, previousNote: previous) })
    }

    /// A note made later in the app, about photos you tapped. Plain words only, so it's instant.
    public func plan(_ picked: [Frame], saying text: String) -> Outcome {
        planner.plan(parser.parse(text), transcript: text, id: "app|\(UUID().uuidString)", picked: picked)
    }
    /// The same, with a language model's help when the words aren't plain.
    public func work(out text: String, for picked: [Frame]) async -> Outcome {
        let got = (try? await understand([text])) ?? Understood(said: text, note: parser.parse(text))
        return got.outcome { planner.plan($0, transcript: text, id: "app|\(UUID().uuidString)", picked: picked) }
    }

    /// Does the work for one job. Originals on the card are only ever read.
    /// `chosen` is the frame you picked yourself instead of the one the app thinks is best.
    /// `quick` makes a screen-size version in a fraction of the time, to look at while you choose. Save the full one.
    public func develop(_ job: Job, position: Double? = nil, using chosen: Frame? = nil, quick: Bool = false) async throws -> Developed {
        let times = StageTimes(), what = quick ? "preview" : "full size", count = job.steps.contains(.stitch) ? job.frames.count : 1
        do {
            let made = try await StageTimes.$current.withValue(times) { try await make(job, position: position, using: chosen, quick: quick) }
            onTimes?(times.line(what, photos: count)); return made
        } catch { onTimes?(times.line("\(what), \(error is CancellationError ? "stopped" : "failed")", photos: count)); throw error }
    }
    private func make(_ job: Job, position: Double?, using chosen: Frame?, quick: Bool) async throws -> Developed {
        let stitching = job.steps.contains(.stitch)
        if job.start == .raw, !job.startsFromRaw { throw DarkroomError.badRaw }
        try await bring(job.frames, raws: stitching ? job.startsFromRaw ? job.frames : [] : job.frames.filter { job.startsFromRaw([$0]) }, isNeeded: job.start == .raw)
        // Going closer throws pixels away, so there it starts from a bigger picture, or the screen would show a blur.
        let isNear = !stitching && job.steps.contains { if case .closer = $0 { true } else if case .closeOn = $0 { true } else { false } }
        let fitting = quick ? isNear ? 2 * Self.quickSize : Self.quickSize : nil, label = quick ? "-quick" : ""
        var warnings: [String] = [], source = Source(), choices: [Frame] = [], best = chosen ?? job.frames.last
        if job.steps.contains(.pickEyes), chosen == nil {
            var ranked: [(frame: Frame, report: EyeReport)] = []
            do { ranked = try await EyeChecker().best(of: job.frames) } catch let stop as CancellationError { throw stop } catch {
                warnings.append("The eye check didn't work. Pick one yourself.")
            }
            choices = ranked.isEmpty ? job.frames.suffix(3) : ranked.prefix(3).map(\.frame); best = choices.first
            if ranked.isEmpty {} else if ranked.allSatisfy(\.report.faces.isEmpty) { warnings.append("No faces found. Pick one yourself.") }
            else if ranked.first?.report.someoneBlinked == true { warnings.append("Someone blinks in every one.") }
        }
        guard let frame = best, let copy = try copyToWork(frame.finished, job) else { throw DarkroomError.noPicture(best?.name ?? "This note") }
        if job.steps == [.pickEyes], !job.startsFromRaw([frame]) {
            return Developed(job: job, frames: [frame], before: copy, full: copy, after: copy, isUntouched: true, warnings: warnings, choices: choices)
        }

        var finder = finder, aim = job.placement
        var idle: [Step] = [], missed: [String] = [], image: CIImage, seen = CIImage.empty(), strip: StripChoice?, before = copy, full = copy, scene = Scene(), found: [String] = [], trail = CGAffineTransform.identity, shape: Double?
        do {
            if stitching { image = try await stitch(job, fitting, &warnings, &source) }
            else {
                if job.tweaks.contains(where: \.needsLook) || job.steps.contains(where: \.isMove) || job.balance != nil {
                    // Things are looked for in the camera's own picture, whatever it's made from. But a raw shows more than a picture you cropped since.
                    if job.startsFromRaw([frame]), hasRaw(frame), frame.versions?.isEdited == true { var asShot = job, unused = Source(); asShot.steps = []; asShot.start = .raw; seen = try plain(frame, copy, asShot, Scene.size, Scene(), &unused) }
                    else { seen = try PhotoFile.open(copy, fitting: Scene.size) }
                }
                if job.tweaks.contains(where: \.needsLook) { scene = await Scene.look(at: seen, for: job.tweaks, context: context); found += scene.how; source.lacks(scene) }
                scene.weigh(job.balance, in: seen, context); source.lacks(gray: scene, job.balance)
                if let film = job.film { image = try look(film, frame, job, fitting, scene, &source) } else { image = try plain(frame, copy, job, fitting, scene, &source) }
            }
            if job.film?.isMonochrome == true { image = try Tuning.tone(Self.toning(job), image, scene) }
            if stitching { seen = image }
            shape = image.extent.width / image.extent.height
            missed = source.missed; idle = (source.lacksGray ? [job.balance].compactMap(\.self) : []) + job.tweaks.filter { source.missing.contains($0.part) }.map(Step.tune)
            // Closer on the eyes, then a strip: the strip is about the eyes too.
            if aim == .automatic, job.steps.contains(where: { if case .closer(.eyes, _) = $0 { true } else { false } }) { aim = .eyes }
            for step in job.steps where step.isMove {
                // The same is done to the small one, so the next step finds things where they are by then.
                func move(_ path: CGAffineTransform, _ how: (CIImage) -> CIImage) { image = how(image); seen = how(seen); trail = trail.concatenating(path) }
                func isMissing(_ what: String) { missed.append(what); idle.append(step) }
                func swing(by degrees: Double) { move(Swing(degrees, seen.extent.size).path) { $0.turned(degrees) } }
                switch step {
                case .straighten: if let turn = await Scene.tilt(of: seen, context: context) { swing(by: turn); found.append("horizon off by \(String(format: "%.1f", turn))°") } else { isMissing("Nothing in it shows what's level.") }
                case .levelEyes:
                    if onEvent != nil { found.append(Self.count(await Scene.faces(in: seen, context: context))) }
                    if let turn = await Scene.eyeTilt(of: seen, context: context) { swing(by: turn); found.append("eyes off by \(String(format: "%.1f", turn))°") } else { isMissing("Couldn't find any eyes.") }
                case .turn(let degrees): swing(by: degrees)
                case .mirror: move(.mirror) { $0.mirrored() }
                case .closer(let part, let amount):
                    let faces = await Scene.faces(in: seen, context: context), box = Scene.box(of: part, faces); found.append(Self.count(faces))
                    if part != .everything, box == nil { isMissing("Couldn't find \(part == .eyes ? "any eyes" : "a face").") }
                    else { let window = Scene.window(on: box, isThing: part != .everything, amount, least: Scene.least(of: copy))
                        // This close there may be no whole face left to find, so remember where it is.
                        if let kept = Scene.box(of: aim == .eyes ? .eyes : .face, faces) { finder.known = CGPoint(x: (kept.midX - window.minX) / window.width, y: (kept.midY - window.minY) / window.height) }
                        move(.into(window)) { $0.cropped(toShare: window) } }
                case .closeOn(let spot, let amount):
                    let box = spot.box.applying(trail).intersection(.unit)
                    if box.isEmpty { isMissing("The \(spot.name) isn't in the picture any more.") }
                    else { let least = Scene.least(of: copy), window = job.shape == nil ? Scene.frame(on: box, amount, aspect: image.extent.width / image.extent.height, least: least) : Scene.window(on: box, isThing: true, amount, least: least); finder.known = CGPoint(x: (box.midX - window.minX) / window.width, y: (box.midY - window.minY) / window.height); finder.thing = spot.name
                        move(.into(window)) { $0.cropped(toShare: window) } }
                default: break
                }
            }
        } catch { throw job.start == .raw && Self.isBadRaw(error) ? DarkroomError.badRaw : error }
        missed = missed.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }; warnings += missed          // no face to brighten and none to crop to is one thing to say
        if quick, isNear { image = PhotoFile.shrink(image, to: Self.quickSize) }
        // The same edit of the raw and of the finished picture must never be taken for one another.
        // Nor may two photos: another of the best three, or two taken in the same second.
        let place = try folder(job).appending(path: source.isRaw ? "from-raw" : "from-picture").appending(path: String(Self.seed(((stitching ? job.frames : [frame]).map(\.id) + job.steps.filter(\.hasDetails).map { "\($0)" }).joined(separator: "|")), radix: 36))
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        if let shape = job.shape {
            finder.shape = shape
            if let held = job.held { let box = held.box.applying(trail).intersection(.unit); if !box.isEmpty { finder.known = CGPoint(x: box.midX, y: box.midY); finder.thing = held.name } }
            let isMade = stitching || job.film != nil || source.isRaw || job.steps.contains(where: \.hasDetails), isTurned = job.steps.contains(where: \.isMove)
            // Faces are easier to find in the camera's own picture than in a film look.
            let plain = stitching || isTurned || (job.film == nil && source.isRaw) ? image : try PhotoFile.open(copy, fitting: fitting)
            var choice = if let position { StripChoice(position: position, reason: "Placed by you") }
                         else { await StageTimes.stage("strip") { await finder.choose(for: plain, placement: aim, context: context) } }
            if let missing = choice.missing { warnings.append(missing) }
            choice.position = min(max(choice.position, 0), 1)
            if isMade {
                // Finished colour, uncropped and small: what you see while moving the strip.
                // Named after what's in it: answering a note again can change the film.
                full = place.appending(path: "\(job.film?.rawValue ?? "plain")-full\(label).heic")
                if !FileManager.default.fileExists(atPath: full.path) {
                    let scale = min(1, 2600 / max(image.extent.width, image.extent.height))
                    try PhotoFile.write(image.transformed(by: .init(scaleX: scale, y: scale)), to: full, metadata: [:], context: context)
                }
                if stitching { before = full }
            }
            image = shape.crop(image, position: choice.position)
            strip = choice; found.append("crop at \(Int(choice.position * 100))%: \(choice.reason)")
        }
        // Grain goes on last, at the final size. The same note always gets the same grain.
        if let film = job.film { image = try Grain.add(to: image, strength: film.grain, seed: Self.seed(job.id + frame.name), monochrome: film.isMonochrome) }
        let done = job.steps.isEmpty ? "RAW" : job.steps.map(\.fileName).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: "-")
        let after = place.appending(path: "\(frame.name)-\(done)\(label).heic")
        try PhotoFile.write(image, to: after, metadata: details(copy, frame), context: context)
        if stitching, strip == nil { before = after; full = after }
        let e = image.extent
        if quick { onEvent?((["shown \(job.log)", "\(Int(e.width)) x \(Int(e.height)) from \(source.isRaw ? "raw" : "picture")"] + found + warnings.map { "warning: \(job.unnamed($0))" }).joined(separator: " | ")) }
        return Developed(job: job, frames: stitching ? job.frames : [frame], before: before, full: full, after: after, strip: strip, warnings: warnings + [source.inexact].compactMap(\.self), idle: idle, missed: missed, inexact: source.inexact, isFromRaw: source.isRaw, choices: choices, trail: trail, shape: shape)
    }
    private static func count(_ faces: [Scene.Face]) -> String {
        guard let near = faces.map({ max($0.box.width, $0.box.height) }).max() else { return "no faces" }
        return "\(faces.count) face\(faces.count == 1 ? "" : "s"), the nearest fills \(Int(near * 100))%"
    }
    /// What a picture turned out to be made from.
    private struct Source {
        var isRaw = false, inexact: String?, missing: Set<Tweak.Part> = [], missed: [String] = [], lacksGray = false
        mutating func lacks(gray scene: Scene, _ step: Step?) { if step != nil, scene.gray == nil { lacksGray = true; missed.append("Nothing in it is gray enough to set the white balance by.") } }
        mutating func lacks(_ scene: Scene) { missing.formUnion(scene.missing); missed += scene.warnings }
    }

    /// Joins the note's photos, and gives the join its film look. A look starts from the raws when every photo has one.
    private func stitch(_ job: Job, _ fitting: Double?, _ warnings: inout [String], _ source: inout Source) async throws -> CIImage {
        if let film = job.film, shelf.file(for: film) == nil { throw FilmError.missing(film) }
        var kind = !job.startsFromRaw || !job.frames.allSatisfy(hasRaw) ? LightShelf.Kind.picture : job.film != nil && job.frames.allSatisfy { Self.isMeasured($0.raw) } ? .light : .developed, joined: LightShelf.Kept
        do { joined = try await self.joined(job, kind, fitting) } catch {
            guard kind != .picture, job.start != .raw, Self.isBadRaw(error), job.frames.allSatisfy({ ($0.heif ?? $0.jpeg) != nil }) else { throw error }
            kind = .picture; joined = try await self.joined(job, .picture, fitting)
        }
        warnings += joined.warnings; source.isRaw = kind != .picture
        var scene = await Scene.look(at: joined.image, for: job.tweaks, context: context); source.lacks(scene)
        scene.weigh(job.balance, in: joined.image, context); source.lacks(gray: scene, job.balance)
        guard let film = job.film else { return try Tuning.apply(job.tweaks, to: joined.image, isLight: false, scene: scene) }
        let tweaks = Self.before(job)
        // The look is drawn once, in strips, into a file on disk. Six 33 MP photos took 4 GB otherwise, and iOS stops an app for that.
        // A preview is small and, unless a strip is cut from it, drawn only once anyway.
        func drawn(_ look: CIImage) throws -> CIImage { fitting != nil && job.shape == nil ? look : try settled(look, "film") }
        if kind == .light { return try drawn(try FilmLook.apply(to: Tuning.apply(tweaks, to: joined.image, isLight: true, scene: scene), film: film, shelf: shelf)) }
        source.inexact = Self.whyNotExact(job, job.frames, film)
        return try drawn(try FilmLook.approximate(joined: joined.image, film: film, shelf: shelf) { try Tuning.apply(tweaks, to: $0, isLight: true, scene: scene) })
    }
    /// Black and white has no warmth to change until it's printed. Everything else happens to the light, before the film sees it.
    private static func toning(_ job: Job) -> [Tweak] { job.tweaks.filter { $0.knob == .warmth && !$0.part.isPlace && $0.part.rawValue.last != "s" } }
    private static func before(_ job: Job) -> [Tweak] { job.film?.isMonochrome == true ? job.tweaks.filter { !toning(job).contains($0) } : job.tweaks }

    /// No film: the finished picture, or the raw developed the way Photos does it, with the knobs turned.
    private func plain(_ frame: Frame, _ copy: URL, _ job: Job, _ fitting: Double?, _ scene: Scene, _ source: inout Source) throws -> CIImage {
        var image: CIImage?
        if job.startsFromRaw([frame]), hasRaw(frame) {
            do { if let raw = try copyToWork(frame.raw, job) { image = try PhotoFile.open(raw, fitting: fitting); source.isRaw = true } }
            catch { if job.start == .raw || (frame.heif ?? frame.jpeg) == nil || !Self.isBadRaw(error) { throw error } }
        }
        return try Tuning.apply(job.tweaks, to: image ?? PhotoFile.open(copy, fitting: fitting), isLight: false, scene: scene)
    }
    /// Drawn now, into a file, instead of again each time it's used.
    private func settled(_ image: CIImage, _ stage: String) throws -> CIImage {
        let e = image.extent, whole = CGRect(x: e.minX.rounded(.up), y: e.minY.rounded(.up), width: e.maxX.rounded(.down) - e.minX.rounded(.up), height: e.maxY.rounded(.down) - e.minY.rounded(.up))
        let file = try StageTimes.stage(stage) { try autoreleasepool { try Stitcher.Photo.open(image, whole, context) } }
        return try file.image(PixelRect(x: 0, y: 0, width: file.width, height: file.height))
    }

    /// The note's photos as one picture, before any film look. A preview's join is kept, so the next film starts from it.
    private func joined(_ job: Job, _ kind: LightShelf.Kind, _ fitting: Double?) async throws -> LightShelf.Kept {
        let files = try job.frames.map { frame in
            guard let file = try copyToWork(kind == .picture ? frame.finished : frame.raw, job) else { throw DarkroomError.noPicture(frame.name) }
            return file
        }
        let key = fitting.map { LightShelf.Key(files, kind, $0) }
        if let key, let ready = lights.find(key) { return ready }
        // How the photos were shot is judged on the camera's own pictures at full size, also for a quick preview: that's what you see before saving.
        let pictures = try job.frames.map { try copyToWork($0.heif ?? $0.jpeg, job) }, maps = await StageTimes.stage("check") { await details.maps(pictures) }
        try Task.checkCancellation()
        var inputs: [Stitcher.Input] = [], facts: [ShotCheck.Facts] = []
        for (i, frame) in job.frames.enumerated() {
            // The pool lets go of each decoded photo at once. Six of them would otherwise sit in memory until the save.
            inputs.append(try autoreleasepool {
                let file = files[i], exif = PhotoFile.metadata(file)[kCGImagePropertyExifDictionary] as? [CFString: Any]
                let lens = exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? Double
                facts.append(.init(name: frame.name, lens: lens, aperture: exif?[kCGImagePropertyExifFNumber] as? Double, seconds: exif?[kCGImagePropertyExifExposureTime] as? Double, focus: CameraFocus.read(file)))
                var input = Stitcher.Input(image: kind == .light ? try FilmLook.linear(raw: file, fitting: fitting) : try PhotoFile.open(file, fitting: fitting), focalLength35mm: lens)
                input.detail = maps[i]
                return input
            })
        }
        let joined = try await StageTimes.stage("join") { try await Stitcher().stitch(inputs, context: context) }
        let made = LightShelf.Kept(image: joined.image, warnings: joined.warnings + ShotCheck.look(facts, joined.looks).warnings)
        try Task.checkCancellation()
        if let key { lights.keep(made, for: key) }
        return made
    }

    /// Fuji's look from the raw. Without a usable raw it is estimated from the camera's own picture, and says so.
    private func look(_ film: Film, _ frame: Frame, _ job: Job, _ fitting: Double?, _ scene: Scene, _ source: inout Source) throws -> CIImage {
        func tuned(_ light: CIImage) throws -> CIImage { try Tuning.apply(Self.before(job), to: light, isLight: true, scene: scene) }
        guard shelf.file(for: film) != nil else { throw FilmError.missing(film) }
        let camera = try copyToWork(frame.heif ?? frame.jpeg, job)
        if job.startsFromRaw([frame]), hasRaw(frame), let raw = try copyToWork(frame.raw, job) {
            do {
                let look = !Self.isMeasured(raw) ? try FilmLook.approximate(joined: PhotoFile.open(raw, fitting: fitting), film: film, shelf: shelf, tuned: tuned)
                    : try FilmLook.apply(to: tuned(fitting == nil ? FilmLook.linear(raw: raw) : developed(raw, fitting!)), film: film, shelf: shelf)
                source = Source(isRaw: true, inexact: Self.isMeasured(raw) ? nil : Self.whyNotExact(job, [frame], film))
                return look
            } catch { if camera == nil || job.start == .raw || !Self.isBadRaw(error) { throw error } }
        }
        guard let camera else { throw DarkroomError.noPicture(frame.name) }
        source.inexact = Self.whyNotExact(job, [frame], film)
        return try FilmLook.approximate(finished: camera, film: film, shelf: shelf, fitting: fitting, tuned: tuned)
    }
    private static func isBadRaw(_ error: any Error) -> Bool { switch error { case DarkroomError.unreadable, FilmError.unsupportedRaw: true default: false } }
    /// The raw as a small picture in plain light, developed once and kept for the next film.
    private func developed(_ raw: URL, _ fitting: Double) throws -> CIImage {
        let key = LightShelf.Key([raw], .light, fitting)
        if let ready = lights.find(key) { return ready.image }
        let light = LightShelf.Kept(image: try settled(try FilmLook.linear(raw: raw, fitting: fitting), "open"))
        lights.keep(light, for: key)
        return light.image
    }

    /// While you look at a picture as shot: fetches and makes what every film look starts from, so the first film comes quickly too.
    /// Stops soon after it's cancelled. Nothing is lost if it doesn't finish.
    public func getReady(_ job: Job, using chosen: Frame? = nil) async throws {
        let times = StageTimes(), join = job.steps.contains(.stitch)
        guard !films.isEmpty, let frame = chosen ?? job.frames.last else { return }
        let photos = join ? job.frames : [frame], isUseful = job.filmsStartFromRaw(photos) && photos.allSatisfy { Self.isMeasured($0.raw) }
        do {
            try await StageTimes.$current.withValue(times) {
                try Grain.warmUp(); try await bring(photos, raws: isUseful ? photos : [], .rawIfHere)
                guard isUseful, photos.allSatisfy(hasRaw) else { return }
                if join {
                    guard try hasRoom(for: job.frames.compactMap(\.raw)) else { return }
                    for frame in job.frames { try Task.checkCancellation(); _ = try copyToWork(frame.raw, job) }
                    _ = try await joined(job, .light, Self.quickSize)
                } else if let raw = try copyToWork(frame.raw, job) { try Task.checkCancellation(); _ = try developed(raw, Self.quickSize) }
            }
            if times.seconds > 0.05 { onTimes?(times.line("getting ready", photos: join ? job.frames.count : 1)) }          // else it was all there already
        } catch { onTimes?(times.line("getting ready, stopped", photos: join ? job.frames.count : 1)); throw error }
    }
    /// Nobody asked for these yet, so they mustn't fill the phone.
    private func hasRoom(for files: [URL]) throws -> Bool {
        let bytes = files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        guard let free = try URL(filePath: NSTemporaryDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage else { return true }
        return free > bytes + 2_000_000_000
    }
    static let quickSize = 2400.0
    static func seed(_ text: String) -> UInt32 { text.utf8.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 } }

    /// You accepted the edit. The raw goes along with it when it is one photo.
    public func accept(_ result: Developed, saver: any ResultSaver) async throws -> [String] {
        if let done = await ledger.entry(for: result.job.id) { return done.savedAs }
        // Whatever goes wrong elsewhere, a screen-size preview never becomes the file of record.
        guard !result.after.lastPathComponent.contains("-quick.") else { throw DarkroomError.writeFailed("only a preview was ready. Try again.") }
        if result.isUntouched { return try await keepOriginals(result.job, frames: result.frames, saver: saver) }
        let job = result.job, only = result.frames.count == 1 ? result.frames[0] : nil
        let original = fetch != nil ? nil : try only.map { try copyToWork($0.raw ?? $0.finished, job) } ?? nil
        let (place, mayGuess) = place(of: result.frames)
        let id = try await saver.save(FinishedPhoto(name: result.frames.last?.name ?? "", edited: result.after, original: original, capturedAt: result.frames.last?.capturedAt ?? .now, recipe: recipe(result),
                                                    source: result.frames.last, place: place, mayGuessPlace: mayGuess))
        try await ledger.record(job.id, .accepted, savedAs: [id])
        // Only when the photo itself went in. Frames behind a stitch can still be saved on their own.
        if let only { try await ledger.record(only.key, .accepted, savedAs: [id]) }
        cleanUp(job)
        return [id]
    }

    /// You preferred it unedited: saved as the camera made it. Every photo of the note, unless you name the ones to keep.
    public func keepOriginals(_ job: Job, frames: [Frame]? = nil, saver: any ResultSaver) async throws -> [String] {
        if let done = await ledger.entry(for: job.id) { return done.savedAs }
        let all = frames ?? job.frames
        var wanted: [Frame] = [], ids: [String] = []
        for frame in all where await ledger.entry(for: frame.key)?.state != .deleted { wanted.append(frame) }      // ruled out already, for closed eyes
        for frame in wanted.isEmpty ? all : wanted {
            // Written down one by one, so a camera unplugged halfway doesn't mean duplicates on the next try.
            if let done = await ledger.entry(for: frame.key), done.state == .original { ids += done.savedAs; continue }
            let raw = try copyToWork(frame.raw, job), camera = try copyToWork(frame.heif ?? frame.jpeg, job)
            let (place, mayGuess) = place(of: [frame])
            let id = try await saver.save(FinishedPhoto(name: frame.name, original: raw ?? camera, camera: raw == nil ? nil : camera, capturedAt: frame.capturedAt, recipe: Data(), source: frame, place: place, mayGuessPlace: mayGuess))
            try await ledger.record(frame.key, .original, savedAs: [id])
            ids.append(id)
        }
        try await ledger.record(job.id, .original, savedAs: ids)
        cleanUp(job)
        return ids
    }

    /// Photos nobody left a note about, saved as the camera made them. Skips any already dealt with.
    public func saveUnedited(_ frame: Frame, saver: any ResultSaver) async throws {
        guard await ledger.entry(for: frame.key) == nil else { return }
        let holder = Job(id: frame.key, transcript: "", frames: [frame], steps: [], placement: .automatic)
        _ = try await keepOriginals(holder, saver: saver)
    }
    /// For closed eyes and other duds: this photo never goes into Photos.
    public func reject(_ frame: Frame) async throws { try await ledger.record(frame.key, .deleted) }

    public func unreject(_ frame: Frame) async throws { try await ledger.forget(frame.key) }

    /// Photos on the card that were neither saved nor deleted before.
    public func untouched(_ frames: [Frame]) async -> [Frame] {
        var left: [Frame] = []
        for frame in frames where await ledger.entry(for: frame.key) == nil { left.append(frame) }
        return left
    }

    /// What became of each photo so far. Missing means nothing yet.
    public func standing(of frames: [Frame]) async -> [String: Ledger.Entry.State] {
        var known: [String: Ledger.Entry.State] = [:]
        for frame in frames { if let entry = await ledger.entry(for: frame.key) { known[frame.id] = entry.state } }
        return known
    }

    /// Small versions of one photo in every film look, to choose by eye. Quick estimates from the camera's own picture, or true ones
    /// once `job` has opened the raw: a camera set to black and white gives a grey picture and a raw in colour.
    public func filmSamples(of frame: Frame, size: Double = 400, opened job: Job? = nil, each: (@Sendable (Film, CGImage) async -> Void)? = nil) async -> [Film: CGImage] {
        var samples: [Film: CGImage] = [:]
        let times = StageTimes(); defer { onTimes?(times.line("film samples", photos: 1)) }
        try? await bring([frame])
        // Opened and shrunk once, not once for each film.
        let raw = job.flatMap { job in job.filmsStartFromRaw([frame]) && Self.isMeasured(frame.raw) && hasRaw(frame) ? try? copyToWork(frame.raw, job).map { try developed($0, Self.quickSize) } : nil } ?? nil
        let small = raw.map { $0.transformed(by: .init(scaleX: size / max($0.extent.width, $0.extent.height), y: size / max($0.extent.width, $0.extent.height))) } ?? (frame.heif ?? frame.jpeg).map { try? FilmLook.estimated(finished: $0, fitting: size).light } ?? frame.raw.map { try? FilmLook.linear(raw: $0, fitting: size) } ?? nil
        guard let small, let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3),
              let light = context.createCGImage(small, from: small.extent, format: .RGBAh, colorSpace: space).map({ CIImage(cgImage: $0) }) else { return [:] }
        // The one that stands for each look comes first: those are on screen.
        let first = Mood.allCases.compactMap { $0.films.first(where: films.contains) }
        for film in first + films.filter({ !first.contains($0) }) {
            if Task.isCancelled { break }
            if let look = try? FilmLook.apply(to: light, film: film, shelf: shelf) {
                samples[film] = context.createCGImage(look, from: look.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
                if let each, let made = samples[film] { await each(film, made) }
            }
        }
        return samples
    }

    /// The raw with nothing done to it, small.
    @concurrent public func rawSample(of frame: Frame, _ job: Job, size: Double = 400) async -> CGImage? {
        guard (try? await bring([frame], raws: [frame], isNeeded: true)) != nil, let raw = try? copyToWork(frame.raw, job), let image = try? PhotoFile.open(raw, fitting: size) else { return nil }
        return context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
    }

    /// You looked at an edit and didn't want it. Throws away the working copies; the photos themselves are left alone.
    public func discard(_ job: Job) { cleanUp(job) }

    /// Takes back a delete.
    public func undelete(_ job: Job) async throws {
        if await ledger.entry(for: job.id)?.state == .deleted { try await ledger.forget(job.id) }
        for frame in job.frames where await ledger.entry(for: frame.key)?.state == .deleted { try await unreject(frame) }
    }

    /// This clip isn't a note after all.
    public func skip(_ clip: Clip) async throws { try await ledger.record(clip.key, .deleted) }

    /// Never goes into Photos. The camera's card is not touched.
    public func delete(_ job: Job) async throws {
        try await ledger.record(job.id, .deleted)
        // Another note may already have saved one of these photos. That stays true.
        for frame in job.frames where await ledger.entry(for: frame.key) == nil { try await reject(frame) }
        cleanUp(job)
    }

    /// Everything the original says about itself, except a place that Photos doesn't show any more.
    private func details(_ file: URL, _ frame: Frame) -> [CFString: Any] {
        var all = PhotoFile.metadata(file)
        if frame.isInPhotos, let old = PhotoFile.place(all), frame.place.map({ $0.distance(to: old) > 100 }) ?? true { all[kCGImagePropertyGPSDictionary] = nil }
        return all
    }
    /// The last photo's place, which the picture is dated after, or else that of another one in it.
    private func place(of frames: [Frame]) -> (Place?, mayGuess: Bool) {
        let inFiles = frames.map { frame in frame.finished.flatMap { PhotoFile.place(PhotoFile.metadata($0)) } }
        let places = zip(frames, inFiles).map { frame, inFile in frame.isInPhotos ? frame.place : inFile }
        return (places.last(where: { $0 != nil }) ?? nil, zip(frames, inFiles).allSatisfy { frame, inFile in inFile == nil && frame.place == nil })
    }
    /// How the picture was made, kept with it in Photos. Not what you said.
    private func recipe(_ result: Developed) -> Data {
        struct Recipe: Encodable { let app = "HeyDarkroom", version = 1; let frames: [String], steps: [Step], stripPosition: Double?, isFromRaw: Bool }
        return (try? JSONEncoder().encode(Recipe(frames: result.frames.map(\.id), steps: result.job.steps, stripPosition: result.strip?.position, isFromRaw: result.isFromRaw))) ?? Data()
    }

    func folder(_ job: Job) throws -> URL {
        let folder = work.appending(path: job.id.replacing(/[^A-Za-z0-9]/, with: "_"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
    func copyToWork(_ file: URL?, _ job: Job) throws -> URL? {
        guard let file else { return nil }
        let copy = try folder(job).appending(path: file.lastPathComponent)
        if FileManager.default.fileExists(atPath: copy.path) { return copy }
        // Copy under another name first, so an unplugged camera never leaves half a photo behind.
        let partial = copy.appendingPathExtension("partial")
        try StageTimes.stage("copy") { try copying.inTurn {
            if FileManager.default.fileExists(atPath: copy.path) { return }          // fetched while we waited
            try? FileManager.default.removeItem(at: partial)
            try FileManager.default.copyItem(at: file, to: partial)
            try FileManager.default.moveItem(at: partial, to: copy)
        } }
        return copy
    }

    func cleanUp(_ job: Job) {
        let folder = work.appending(path: job.id.replacing(/[^A-Za-z0-9]/, with: "_"))
        lights.drop(in: folder)
        try? FileManager.default.removeItem(at: folder)
    }
}

extension Outcome {
    /// For the report: what will be done. Not what was asked, because the question may repeat what you said.
    var inShort: String {
        switch self {
        case .ready(let job): "\(job.frames.map(\.name).joined(separator: ", ")) > \(job.steps.map(\.title).joined(separator: ", "))"
        case .question(_, let guess): "asks\(guess == nil ? "" : " with a suggestion")"
        case .cancelled: "never mind"
        case .alreadyDone: "already done"
        }
    }
}
