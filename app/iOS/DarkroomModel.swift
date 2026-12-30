import HeyDarkroomCore
import Observation
import UIKit

@MainActor @Observable
final class DarkroomModel {
    enum Phase: Equatable { case empty, working(String), ready }
    typealias Mark = Ledger.Entry.State

    private(set) var phase: Phase = .empty
    private(set) var reading = CardReading()
    /// The pictures your voice notes ask for, ready to look at.
    private(set) var asked: [Picture] = []
    /// What became of each photo: saved, deleted, or nothing yet.
    private(set) var marks: [String: Mark] = [:]
    private(set) var films: Set<Film> = Set(FilmShelf.standard.available)

    /// What just happened, in words, with a way back when something was deleted.
    struct News: Equatable { let text: String; var saved = false; var canUndo = false }
    private(set) var news: News? { didSet { fadeNews() } }
    @ObservationIgnored private var fading: Task<Void, Never>?
    /// Long enough to read and to undo, then out of the way.
    private func fadeNews() {
        fading?.cancel()
        guard news != nil else { return }
        fading = Task { try? await Task.sleep(for: .seconds(12)); if !Task.isCancelled { news = nil } }
    }
    private var undoable: [Job] = []
    /// Notes you deleted just now. Kept, unseen, in case you undo it.
    private var dismissed: Set<String> = []
    /// Notes a new backup is still reading again.
    private(set) var asking = 0
    @ObservationIgnored private var backupChanged = false
    /// "3 of 40" while saving.
    private(set) var saving: (done: Int, of: Int)?
    var problem: String?
    /// iOS won't let the app add to Photos until you allow it in Settings.
    private(set) var needsPermission = false

    /// What Apple's Vision saw in each photo with a face.
    private(set) var eyes: [String: EyeReport] = [:]
    private(set) var eyesLeft = 0
    /// Offered, not started.
    private(set) var canCheckEyes = false
    /// Photos the eye check couldn't do. Shown, so a missing check never looks like "all fine".
    private(set) var eyesFailed = 0
    private var spared: Set<String> = []
    @ObservationIgnored private var eyeWork: Task<Void, Never>?
    @ObservationIgnored private var advance: Task<Void, Never>?
    @ObservationIgnored private var advancing: String?
    /// The picture in front of you, and what's being fetched and made for its film looks while you look at it.
    @ObservationIgnored private weak var onScreen: Picture?
    @ObservationIgnored private var readying: (picture: String, work: Task<Void, Never>)?

    /// Showing your own pictures in Photos. What's already there isn't saved again, and Delete really deletes, after iOS has asked.
    private(set) var isLibrary = false
    /// You went to Photos yourself, so a camera that's plugged in doesn't take over.
    @ObservationIgnored private var choseLibrary = false
    @ObservationIgnored private var isStarting = false

    /// Made-up pictures for the tests. They aren't in the app you install.
    private(set) var isSample = false
    #if !DEBUG
    static let samples: URL? = nil
    #else
    static let samples = !UserDefaults.standard.bool(forKey: "samples") ? nil : Bundle.main.url(forResource: "Samples", withExtension: nil).flatMap { ((try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? []).isEmpty ? nil : $0 }
    #endif

    private var card: URL?
    @ObservationIgnored private(set) var room: Darkroom
    @ObservationIgnored private let saver = PhotosSaver()
    @ObservationIgnored let gate = Gate()
    private static let work = URL.temporaryDirectory.appending(path: "work")

    init() {
        try? FileManager.default.removeItem(at: Self.work)          // leftovers, if the app was stopped halfway last time
        room = Self.makeDarkroom(card: nil, sample: false)
    }

    // MARK: What's on the card

    /// Newest first, the way you'd look for the one you just took.
    var photos: [Frame] { reading.frames.reversed() }
    var untouched: [Frame] { photos.filter { marks[$0.id] == nil } }
    private var jobs: [Job] {
        reading.notes.compactMap { if case .ready(let job) = $0.outcome { job } else { nil } }.filter { !dismissed.contains($0.id) && !$0.frames.allSatisfy { marks[$0.id] == .deleted } }
    }
    /// Fine except for a film look you haven't imported.
    var needFilm: [Job] { jobs.filter(lacksFilm) }
    private func lacksFilm(_ job: Job) -> Bool { job.film.map { !films.contains($0) } ?? false }
    var toAnswer: [NoteResult] { reading.notes.filter { if case .question = $0.outcome { true } else { false } } }
    /// Someone's eyes are shut, and you haven't said it's fine.
    var blinks: [Frame] { photos.filter { eyes[$0.id]?.someoneBlinked == true && marks[$0.id] == nil && !spared.contains($0.id) } }

    /// Keeps the pictures you've already looked at, and adds or drops the rest.
    private func refresh() {
        let old = Dictionary(asked.map { ($0.id, $0) }) { a, _ in a }
        asked = jobs.filter { !lacksFilm($0) }.map { job in if let same = old[job.id], same.said == job.transcript { same } else { Picture(job, said: job.transcript) } }
        getAhead()
    }
    /// Makes the pictures your notes ask for before you open them, one at a time. At full speed: if you open one that's
    /// being made you wait for it, and at low priority a phone takes about three times as long.
    private func getAhead() {
        advance?.cancel()
        advance = Task(priority: .userInitiated) {
            for picture in asked where !picture.isReady && picture.problem == nil {
                if Task.isCancelled { return }
                advancing = picture.id; await develop(picture)
            }
            if !Task.isCancelled { advancing = nil; getReady() }
        }
    }
    /// The raws and the join that every film look starts from, once there's nothing else to do. Then the first film comes quickly too.
    func getReady() {
        guard saving == nil, readying == nil, let picture = onScreen, picture.isReady, !picture.isDone, !picture.isSeparate, !films.isEmpty else { return }
        let room = room, job = picture.job, frame = picture.isStitch ? nil : picture.result?.frames.first ?? picture.chosen
        readying = (picture.id, Task(priority: .utility) {
            if job.steps.isEmpty { try? await Task.sleep(for: .seconds(0.3)) }          // leafing through photos shouldn't fetch every raw
            if !Task.isCancelled { try? await room.getReady(job, using: frame) }
            if !Task.isCancelled { opened = picture.id }
        })
    }
    /// The picture whose raws were opened last. Its film samples can be the real thing from then on.
    private(set) var opened: Picture.ID?
    /// The photo you looked at last, so the grid can take you back to it.
    var lastSeen: Frame.ID?
    /// Raws on their way from Photos, perhaps from iCloud.
    private(set) var rawsComing = 0
    private func expect(_ n: Int) { rawsComing += n }
    /// You asked for something. What was being made ahead is either just what's needed, so it's finished first, or it stops.
    func makeWay(for picture: Picture) async {
        guard let now = readying else { return }
        if now.picture == picture.id, picture.film != nil, picture.job.startsFromRaw { await now.work.value } else { now.work.cancel() }
        if readying?.work == now.work { readying = nil }
    }
    func stopGettingReady() async {
        guard let now = readying else { return }
        now.work.cancel(); await now.work.value
        if readying?.work == now.work { readying = nil }
    }
    /// The picture in front of you comes before any being made ahead of time.
    func show(_ picture: Picture) async {
        onScreen = picture
        if !picture.isReady {
            if advancing != picture.id { advance?.cancel(); advancing = nil }
            await develop(picture)
        } else if readying?.picture != picture.id || picture.isSeparate { readying?.work.cancel(); readying = nil }          // you turned the page, or don't want the join
        if !Task.isCancelled, advancing == nil { getAhead() }
    }

    /// Opens the camera you picked last time if it's plugged in, and your own photos if not. Also when you come back to the app.
    func start() async {
        guard card == nil, !isStarting, saving == nil else { return }
        isStarting = true; defer { isStarting = false }          // the question about your photos counts as leaving and coming back
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "fixtureCard") { await open(URL(filePath: path), remember: false); await autopilot(); return }
        #endif
        if onScreen == nil, !choseLibrary, let last = CardAccess.restore() { await open(last, remember: false) }
        else if isLibrary { await lookAgain() }
        else if Self.samples != nil { await openSamples() }
        else { await openLibrary() }
    }
    func openLibrary(byHand: Bool = false) async {
        let isAllowed = await PhotoLibrary.ask()
        #if DEBUG && targetEnvironment(simulator)
        if isAllowed, let path = UserDefaults.standard.string(forKey: "addPairs") { await PhotoLibrary.addPairs(from: URL(filePath: path)) }
        #endif
        guard isAllowed else {
            if byHand { needsPermission = true; problem = "HeyDarkroom isn't allowed to see your photos yet. Turn it on in Settings." }
            return
        }
        choseLibrary = byHand
        card?.stopAccessingSecurityScopedResource()
        card = nil; isSample = false; isLibrary = true
        await reload()
    }
    /// New photos may have come in, and the one you just saved.
    private func lookAgain() async {
        let now = await PhotoLibrary.shared.newest()
        if isLibrary, now != reading.frames { reading.frames = now }
    }
    /// Nothing is open any more, so the copies made for editing can go.
    func tidy() { if isLibrary, saving == nil { PhotoLibrary.tidy() } }
    /// It's in Photos already, just like this. Saving it would only make a double.
    func isInPhotos(_ picture: Picture) -> Bool { isLibrary && (picture.isPlain || picture.result?.isUntouched == true) }
    /// The card itself was chosen, not some folder, or one inside it. The voice notes are in PRIVATE, next to DCIM.
    var isCard: Bool { isSample || opensAsCard }
    private var opensAsCard = false
    func openSamples() async { if let samples = Self.samples { await open(samples, remember: false, sample: true) } }

    func open(_ url: URL, remember: Bool = true, sample: Bool = false) async {
        card?.stopAccessingSecurityScopedResource()
        _ = url.startAccessingSecurityScopedResource()
        card = url; isSample = sample; isLibrary = false; choseLibrary = false
        await reload()
        if remember, isCard { CardAccess.save(url) }          // never a wrong folder: it would come back every time
    }

    func reload() async {
        guard card != nil || isLibrary else { return }
        eyeWork?.cancel(); advance?.cancel(); readying?.work.cancel(); readying = nil
        opensAsCard = card.map { (try? $0.appending(path: "DCIM").checkResourceIsReachable()) == true } ?? false
        room = Self.makeDarkroom(card: card, sample: isSample || isLibrary)          // these start clean every time
        asked = []; marks = [:]; eyes = [:]; spared = []; news = nil; undoable = []; dismissed = []; eyesLeft = 0; eyesFailed = 0; canCheckEyes = false
        guard let card else {
            phase = .working("Opening your photos")
            room.fetch = { [weak self] frame, want in
                let isAway = want == .raw && frame.raw.map(PhotoLibrary.isOnlyInPhotos) == true
                if isAway { await self?.expect(1) }
                do { try await PhotoLibrary.shared.fetch(frame, want) } catch { if isAway { await self?.expect(-1) }; throw error }
                if isAway { await self?.expect(-1) }
            }
            let began = Date.now
            reading = CardReading(); reading.frames = await PhotoLibrary.shared.newest()
            room.onTimes?("opened Photos, \(reading.frames.count) photos, \(reading.frames.count { $0.versions != nil }) with a raw: \(String(format: "%.2f", Date.now.timeIntervalSince(began))) s")
            phase = .ready; return
        }
        phase = .working("Looking through the card")
        do {
            let room = room
            reading = try await room.readNotes(from: card) { [weak self] message in
                Task { @MainActor in if case .working = self?.phase { self?.phase = .working(message) } }
            }
            marks = await room.standing(of: reading.frames)
            try? (reading.report + ["\(reading.frames.count) photos, \(reading.notes.count) notes, \(reading.others.count) other videos"] + reading.warnings).joined(separator: "\n").write(to: .cachesDirectory.appending(path: "last-card.txt"), atomically: true, encoding: .utf8)
            if isSample { addExamples() }
            canCheckEyes = !isSample && !untouched.isEmpty          // painted faces only confuse the eye check
            refresh()
            phase = .ready
        } catch {
            phase = .empty; self.card = nil; reading = CardReading()
            problem = "Couldn't read the camera. Unplug it, plug it back in, and choose it again."
        }
    }

    /// Shows what you can say before you've said anything.
    private func addExamples() {
        let frames = reading.frames
        func example(_ name: String, _ count: Int, _ words: String) {
            guard let i = frames.lastIndex(where: { $0.name.hasPrefix(name) }), i + 1 >= count, case .ready(let job) = room.plan(Array(frames[(i + 1 - count)...i]), saying: words) else { return }
            reading.notes.append(NoteResult(clip: Clip(id: "example", startedAt: .now, duration: 0), transcript: words, outcome: .ready(job), id: job.id))
        }
        example("Coast", 4, "Last four, stitch, XPan")
        if films.contains(.acros) { example("Boudin", 1, "Last one, Acros") }
        example("Monet, Waterloo", 1, "Last one, XPan, keep the sky")
    }

    // MARK: Notes that need you

    func answer(_ note: NoteResult, saying text: String) { Task { replace(note, with: await room.replan(note.clip, saying: text, in: reading)) } }
    func accept(_ note: NoteResult, _ job: Job) { replace(note, with: NoteResult(clip: note.clip, transcript: note.transcript, outcome: .ready(job))) }
    /// Not a note, or not worth answering. It won't come up again.
    func skip(_ note: NoteResult) {
        let room = room
        reading.notes.removeAll { $0.id == note.id }; refresh()
        Task { do { try await room.skip(note.clip) } catch { problem = error.localizedDescription } }
    }
    private func replace(_ note: NoteResult, with new: NoteResult) {
        let room = room
        Task {
            let parts = await room.expand(new)
            if let i = reading.notes.firstIndex(where: { $0.id == note.id }) { reading.notes.replaceSubrange(i...i, with: parts); refresh() }
        }
    }

    /// You changed the backup in Settings.
    func useBackup() { room.backup = Backup.ready; backupChanged = true }
    /// You say those videos are notes after all.
    func listenToOthers() {
        let room = room, clips = reading.others; reading.others = []
        Task {
            asking = clips.count; defer { asking = 0 }
            for clip in clips {
                let got = await room.readAgain(NoteResult(clip: clip, transcript: "", outcome: .question("I couldn't listen to this note.")), in: reading)
                if let problem = got.problem { reading.readerProblem = problem }
                let parts = await room.expand(got.note)
                reading.notes = (reading.notes + parts).sorted { $0.clip.startedAt < $1.clip.startedAt }; asking -= 1
            }
            refresh()
        }
    }
    /// Settings closed. The new backup has a go at the notes that are still questions; everything else stays as you left it.
    func askBackup() {
        guard backupChanged else { return }
        backupChanged = false; reading.readerProblem = nil
        let room = room, open = toAnswer
        guard room.backup != nil, !open.isEmpty else { return }
        Task {
            asking = open.count; defer { asking = 0 }
            for note in open {
                let got = await room.readAgain(note, in: reading)
                if let problem = got.problem { reading.readerProblem = problem; return }
                replace(note, with: got.note); reading.speechProblem = nil; asking -= 1
            }
        }
    }

    // MARK: Editing by hand

    /// A picture made from photos you tapped.
    func picture(of frames: [Frame], _ steps: [Step] = []) -> Picture {
        Picture(Job(id: "app|\(UUID().uuidString)", frames: frames.sorted { $0.capturedAt < $1.capturedAt }, steps: steps))
    }
    /// You said or typed what to do. It goes on top of what's there, and Undo takes it back. The picture says why not, when it can't.
    /// `showing`: you tapped "Say it + photo" or "Show it", so Gemini gets the picture along with your words. Nothing else in the app sends one.
    /// `again`: the same request as before, that was only half done. The new answer takes the place of that half, once it's there.
    /// Shown the photo, it also looks at what came of it, and puts right what's off: `Self.mostLooks` looks at most. `onLook` gets what it's thinking.
    func tell(_ picture: Picture, _ said: [String], showing: Bool = false, again: Picture.Request? = nil, onLook: (String) -> Void = { _ in }) async {
        var before = picture.job, reply: Reply?, first: Glance?, advice = Advice(wishes: []); let half = again.flatMap { $0.before == picture.job ? nil : $0 }, words = said.last { !$0.isEmpty } ?? ""
        let key = Keychain.key(for: .gemini), eye = GeminiModel.chosen.rawValue
        do {
            first = showing ? try await glance(at: picture) : nil
            advice = try await room.advice(said, Talk(earlier: picture.memory.earlier(again: again == nil ? nil : words), done: half?.before ?? picture.job, answer: picture.memory.answer(again: again == nil ? nil : words)), gemini: Listener.chosen == .gemini ? key : nil, showing: first, by: showing ? eye : GeminiModel.light.rawValue, debug: UserDefaults.standard.bool(forKey: Listener.debugs) ? key ?? "" : nil)
            if showing { try Task.checkCancellation() }          // you left the photo meanwhile
            before = half?.before ?? picture.job; reply = carryOut(advice, on: picture, wasShown: showing, isAgain: half != nil)          // you may have tapped something while it was thinking
            picture.heard(words, before: before, advice, isShown: showing, seen: first?.jpeg, reply, again: again != nil)
        } catch {
            room.onEvent?("nothing changed: \(before.log)")          // the kind of trouble is in the log already
            if Task.isCancelled { return }; before = half?.before ?? picture.job; reply = .init(text: error.localizedDescription, needsPhoto: showing)          // no signal, say: one tap tries again
            picture.heard(words, before: picture.job, nil, isShown: showing, reply, again: again != nil)
        }
        picture.request = .init(said: said, wasShown: showing, before: before); picture.reply = reply
        room.onEvent?("was \(before.log), now \(picture.job.log)" + (reply.map { " | told you: \($0.inLog)" } ?? ""))
        guard let first, let key, reply == nil, advice.isWorthALook else { return }
        // Its own work, seen with fresh eyes. Whatever goes wrong here, what you have already stays.
        for look in 2...Self.mostLooks {
            onLook(advice.thought)
            guard !Task.isCancelled, let now = try? await glance(at: picture), !Task.isCancelled else { return }
            if now.showsMore(than: first) { room.onEvent?("no second look: there's more of the photo in it than you showed"); return }
            let job = picture.job
            guard let check = try? await room.check(said, Talk(done: job), gemini: key, was: first, now: now, by: eye), !Task.isCancelled, picture.job == job else { return }
            picture.touchUp(check, seen: now.jpeg); advice = check
            guard !check.wishes.isEmpty else { return }
            room.onEvent?("look \(look), now \(picture.job.log)")
        }
    }
    static let mostLooks = 3
    private func carryOut(_ advice: Advice, on picture: Picture, wasShown: Bool, isAgain: Bool) -> Reply? {
        let wishes = advice.wishes, own = advice.words
        let limit = Reply(text: "I can't do that. I can change light, contrast, warmth and color, straighten, turn, crop, and put a film on.")
        let steps = wishes.compactMap { if case .step(let step) = $0 { step } else { nil } }, isOne = steps.contains(.stitch) || steps.contains(.pickEyes)
        // A question gets an answer, and what it can't do it says in its own words.
        if wishes.isEmpty { return own.isEmpty ? .init(text: "I didn't catch that.") : .init(ownWords: own, needsPhoto: !wasShown) }
        if wishes.allSatisfy({ $0 == .cannot }) { return own.isEmpty ? limit : .init(ownWords: own) }
        if picture.frames.count < 2, isOne { return .init(text: "That needs at least two photos.") }
        if picture.frames.count > Stitcher.most, steps.contains(.stitch) { return .init(text: "I can join up to \(Stitcher.most) photos, not \(picture.frames.count).") }
        if picture.isSeparate, !isOne, !wishes.contains(.undo) { return .init(text: "Join them first, or open one of them.") }
        for case .see(let thing) in wishes { return .init(text: "Gemini can't see the \(thing == "subject" ? "photo" : thing).", needsPhoto: true) }
        if case .look(let film)? = steps.last(where: { if case .look = $0 { true } else { false } }), !films.contains(film) { return .init(text: "Import Fuji's colours first to use \(film.title).") }
        if isAgain { picture.undo() }
        picture.take(wishes)
        return wishes.contains(.cannot) ? .init(text: "I did what I could. Part of that I can't do.") : nil
    }
    /// You closed it without saving. The photos stay as they are.
    func abandon(_ picture: Picture) {
        let room = room, ahead = readying?.work
        onScreen = nil; readying = nil; ahead?.cancel()
        if !picture.job.steps.isEmpty { room.onEvent?("closed without saving \(picture.job.log)") }
        guard picture.said == nil else { return }
        Task { await ahead?.value; await gate.enter(); room.discard(picture.job); if onScreen?.frames != picture.frames { PhotoLibrary.shared.forgetRaws(picture.frames) }; await gate.leave() }
    }

    // MARK: Saving and deleting

    /// Carries out the decisions on the pictures you were just shown, and no others. Stops at the first problem and keeps the rest for another try.
    func commit(_ shown: [Picture]) async {
        let todo = shown.filter { $0.decision != nil && !$0.isDone }
        guard !todo.isEmpty, saving == nil else { return }
        var pictures = 0, deleted: [Job] = [], doomed: [Picture] = []
        await busy(of: todo.count) {
            for (i, picture) in todo.enumerated() {
                saving?.done = i
                if isLibrary, picture.decision == .delete { doomed.append(picture); continue }
                if isInPhotos(picture) { picture.isDone = true; continue }          // nothing in Photos is doubled
                if picture.decision == .delete { try await room.delete(picture.job); deleted.append(picture.job) }
                else if picture.isPlain { _ = try await room.keepOriginals(picture.job, saver: saver); pictures += picture.frames.count }
                else { _ = try await room.accept(try await finished(picture), saver: saver); pictures += 1; room.onEvent?("saved \(picture.job.log)") }
                if picture.decision == .delete { dismissed.insert(picture.id) } else { reading.notes.removeAll { $0.id == picture.id } }
                picture.isDone = true
            }
            // Last, when everything you keep is safe, and together, so iOS asks once. Say no there and they're still marked, to try again or change.
            if !doomed.isEmpty, try await PhotoLibrary.shared.delete(doomed.flatMap(\.frames)) { for picture in doomed { picture.isDone = true; deleted.append(picture.job) } }
        }
        await settle(saved: pictures, deleted: deleted)
    }
    /// Straight into Photos, as the camera made them.
    func save(_ frames: [Frame]) async {
        guard !frames.isEmpty, saving == nil, !isLibrary else { return }
        var count = 0
        await busy(of: frames.count) {
            for (i, frame) in frames.enumerated() {
                saving?.done = i
                _ = try await room.keepOriginals(Job(id: "app|\(UUID().uuidString)", frames: [frame], steps: []), saver: saver); count += 1
            }
        }
        await settle(saved: count, deleted: [])
    }
    /// From a camera: they never go into Photos, and the card isn't touched. Your own photos: into Recently Deleted, if you tell iOS yes. False: they're still here.
    @discardableResult func delete(_ frames: [Frame], sparing fine: [Frame] = []) async -> Bool {
        spared.formUnion(fine.map(\.id))
        guard !frames.isEmpty else { return false }
        let job = Job(id: "app|\(UUID().uuidString)", frames: frames, steps: [])
        if isLibrary {
            guard saving == nil else { return false }
            var isGone = false
            do { isGone = try await PhotoLibrary.shared.delete(frames) } catch { problem = explain(error) }
            await settle(saved: 0, deleted: isGone ? [job] : [])
            return isGone
        }
        do { for frame in frames { try await room.reject(frame) } } catch { problem = explain(error) }
        await settle(saved: 0, deleted: [job])
        return true
    }
    func undo() async {
        do { for job in undoable { try await room.undelete(job); dismissed.remove(job.id) } } catch { problem = explain(error) }
        undoable = []; news = nil
        marks = await room.standing(of: reading.frames); refresh()
    }

    private func busy(of total: Int, _ work: () async throws -> Void) async {
        advance?.cancel(); readying?.work.cancel()          // saving comes first
        saving = (0, total); news = nil; undoable = []
        UIApplication.shared.isIdleTimerDisabled = true          // the phone falling asleep would stop it halfway
        let grace = UIApplication.shared.beginBackgroundTask()   // and so would switching to another app
        defer { saving = nil; UIApplication.shared.isIdleTimerDisabled = false; UIApplication.shared.endBackgroundTask(grace) }
        do { try await work() } catch {
            needsPermission = error as? PhotosSaver.Problem == .notAllowed
            problem = needsPermission ? "HeyDarkroom isn't allowed to add to Photos yet. Turn it on in Settings, then save again." : "\(explain(error)) Anything already saved is safe, and the rest is still here."
            // One message, not two: iOS shows only one alert at a time, and this part must never get lost.
            if let warning = takeCardWarning() { problem! += "\n\nDon't wipe the card yet. " + warning }
        }
    }
    private func settle(saved: Int, deleted: [Job]) async {
        if isLibrary { await lookAgain() } else { marks = await room.standing(of: reading.frames) }
        let gone = deleted.reduce(0) { $0 + $1.frames.count }
        undoable = isLibrary ? [] : deleted          // Photos has its own way back
        let lines = [saved > 0 ? "Saved \(saved) \(saved == 1 ? "picture" : "pictures") to Photos" : nil, gone > 0 ? "\(saved > 0 ? "deleted" : "Deleted") \(gone) \(gone == 1 ? "photo" : "photos")" : nil].compactMap { $0 }
        news = lines.isEmpty ? nil : News(text: lines.joined(separator: ", ") + (gone == 0 || isSample ? "" : isLibrary ? " (in Recently Deleted)" : " (still on the camera)"), saved: saved > 0, canUndo: gone > 0 && !isLibrary)
        refresh()
    }
    /// What went wrong, for someone holding a phone and a cable.
    func explain(_ error: any Error) -> String {
        if let card, (try? card.appending(path: "DCIM").checkResourceIsReachable()) != true, (try? card.checkResourceIsReachable()) != true || !isSample { return "I can't reach the camera. Check the cable, then try again." }
        let codes = sequence(first: error as NSError) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }
        if codes.contains(where: { $0.domain == NSCocoaErrorDomain && $0.code == NSFileWriteOutOfSpaceError || $0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC) }) { return "Your phone is full. Free some space, then try again." }
        return error.localizedDescription
    }
    /// Read this after saving, finished or not: it decides whether you can wipe the card.
    func takeCardWarning() -> String? {
        let lost = saver.takeLeftOut()
        return lost.isEmpty ? nil : "Photos took the edit but not the original for \(lost.formatted()). Keep \(lost.count == 1 ? "it" : "those") on the card."
    }

    /// Returns what happened, in words.
    func importFilms(_ url: URL) async -> String {
        do {
            let result = try await Task.detached { try FilmShelf.standard.import(from: url) }.value
            films = Set(FilmShelf.standard.available); refresh()
            return (["Imported \(result.films.map(\.title).formatted())."] + result.problems).joined(separator: " ")
        } catch { return error.localizedDescription }
    }

    // MARK: Closed eyes

    /// Looks at every new photo in the background, on the phone. Only when you ask: it has to read them all through the cable.
    func checkEyes() {
        guard canCheckEyes else { return }
        canCheckEyes = false; let frames = untouched
        eyesLeft = frames.count; eyesFailed = 0
        eyeWork = Task(priority: .utility) {          // whatever you're looking at comes first; .background can stop dead in Low Power Mode
            let checker = EyeChecker()
            for frame in frames {
                guard !Task.isCancelled else { return }
                var report = if let url = frame.finished { try? await checker.check(url) } else { EyeReport?.none }
                #if DEBUG
                // The simulator can't judge eyelids, so a test can call everyone it finds a blinker.
                if UserDefaults.standard.bool(forKey: "allBlink"), let faces = report?.faces { report = EyeReport(faces: faces.map { .init(box: $0.box, state: .closed) }) }
                #endif
                guard !Task.isCancelled else { return }          // the card was read again meanwhile, with its own count
                if let report { if !report.faces.isEmpty { eyes[frame.id] = report } } else { eyesFailed += 1 }
                #if DEBUG
                log.debug("eyes \(frame.name, privacy: .public): \(report?.faces.map { String(describing: $0) }.joined(separator: " | ") ?? "failed", privacy: .public)")
                #endif
                eyesLeft -= 1
            }
        }
    }

    // MARK: Setting up

    #if DEBUG
    /// Accepts everything, for testing from the command line.
    private func autopilot() async {
        guard UserDefaults.standard.bool(forKey: "autopilot") else { return }
        for picture in asked { if UserDefaults.standard.string(forKey: "decide") == "original" { picture.set([]) }; picture.decision = .keep }
        let count = asked.count
        await commit(asked); print(problem.map { "AUTOPILOT failed: \($0)" } ?? "AUTOPILOT finished \(count)")
        exit(0)
    }
    #endif

    /// How long each picture took on this phone, to find out what's slow. Names of stages, counts and seconds, nothing about your photos.
    nonisolated private static let times = TimeLog(file: .cachesDirectory.appending(path: "last-times.txt"))
    /// What you asked for and what the app made of it, to find out why something came out wrong. Your words to the app and numbers, never a photo or its name.
    nonisolated private static let events = TimeLog(file: .cachesDirectory.appending(path: "last-events.txt"))
    private static func makeDarkroom(card: URL?, sample: Bool) -> Darkroom {
        let support = URL.applicationSupportDirectory
        var transcriber: any Transcriber = AppleTranscriber()
        #if DEBUG
        if let card, UserDefaults.standard.bool(forKey: "scripted"), let scripted = SidecarTranscriber(card: card) { transcriber = scripted }
        #endif
        var log = support.appending(path: "ledger.json")
        if sample { log = work.appending(path: "samples-\(UUID().uuidString).json") }          // play as often as you like
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "ledger") { log = support.appending(path: "ledger-\(name).json") }      // the same one after a restart
        if UserDefaults.standard.bool(forKey: "fresh") { log = work.appending(path: "ledger-\(UUID().uuidString).json") }   // forget past runs
        #endif
        #if DEBUG
        // For trying the real thing without typing: the key comes in the environment of one launch, and goes where a typed one would.
        if let key = ProcessInfo.processInfo.environment["GEMINI_KEY"] { Keychain.save(key, for: .gemini); Backup.chosen = key.isEmpty ? .none : .geminiLight }
        #endif
        var backup = Backup.ready
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "scripted") { backup = nil }        // the tests never go online
        #endif
        var room = Darkroom(transcriber: transcriber, backup: backup, phone: PhoneReader(), ledger: Ledger(file: log), work: work)
        room.onTimes = { times.add($0) }
        room.onEvent = { events.add($0) }
        return room
    }
}

#if DEBUG
/// Reads notes.json from the pretend card, so the screens can be tested without speech.
struct SidecarTranscriber: Transcriber {
    let script: [String: String]
    init?(card: URL) {
        guard let data = try? Data(contentsOf: card.appending(path: "notes.json")), let s = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        script = s
    }
    func transcribe(_ clip: URL) async throws -> [String] { [script[String(clip.lastPathComponent.prefix(5))] ?? ""] }
}
#endif

/// Remembers the camera folder between launches.
enum CardAccess {
    private static let key = "cardBookmark"
    static var hasChosenBefore: Bool { UserDefaults.standard.data(forKey: key) != nil }
    static func save(_ url: URL) {
        if let data = try? url.bookmarkData(options: .minimalBookmark) { UserDefaults.standard.set(data, forKey: key) }
    }
    static func restore() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale), url.startAccessingSecurityScopedResource() else { return nil }
        defer { url.stopAccessingSecurityScopedResource() }
        guard (try? url.checkResourceIsReachable()) == true else { return nil }
        if stale { save(url) }
        return url
    }
}
