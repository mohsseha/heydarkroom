import AVFoundation
import Foundation
import Testing
@testable import Fixtures
@testable import HeyDarkroomCore

@Suite struct SpeechTests {
    func note(_ text: String) -> ParsedNote { NoteParser().parse(text) }

    // MARK: What the words mean (no speech or language model needed)

    /// Stands in for a language model, and remembers what it was asked.
    actor Stub: NoteReader {
        nonisolated let listens: Bool; let answer: Reading?; var asked: [Heard] = []
        init(_ said: String?, listens: Bool = false, isSure: Bool = true) { answer = said.map { Reading(said: $0, note: NoteParser().parse($0), isSure: isSure) }; self.listens = listens }
        func read(_ heard: Heard) async throws -> Reading { asked.append(heard); guard let answer else { throw ReaderTrouble.offline("Claude") }; return answer }
    }
    func room(_ backup: Stub? = nil) -> Darkroom {
        let dir = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-understand-\(UUID().uuidString)")
        return Darkroom(transcriber: ScriptedTranscriber(), backup: backup, ledger: Ledger(file: dir.appending(path: "ledger.json")), work: dir)
    }

    @Test func plainWordsNeedNobody() async throws {
        let backup = Stub("last nine stitch"), got = try await room(backup).understand(["Last two, stitch, XPan.", "Last two stitch X pan"])
        #expect(got.note == note("last two stitch xpan") && got.isSure)
        #expect(await backup.asked.isEmpty)
    }
    @Test func theBackupSettlesTheRest() async throws {
        let backup = Stub("Last two, stitch, Reala Ace"), heard = ["Last two, stitch, Rihanna Ace.", "Last two stitch"]
        let got = try await room(backup).understand(heard)
        #expect(got.note == note("last two stitch reala ace") && got.isSure && got.said == "Last two, stitch, Reala Ace")
        #expect(await backup.asked.map(\.versions) == [heard])
    }
    @Test func anUnsureBackupOnlySuggests() async throws {
        let got = try await room(Stub("Last one, Provia", isSure: false)).understand(["Last one, who?", "Next one"])
        #expect(!got.isSure && got.note == note("last one provia"))
        let job = Job(id: "x", transcript: "", frames: [], steps: [.look(.provia)])
        guard case .question("Did you mean “Last one, Provia”?", let offered) = got.outcome({ _ in .ready(job) }) else { Issue.record("should offer it"); return }
        #expect(offered?.id == "x")
        guard case .question = got.outcome({ _ in .cancelled }) else { Issue.record("a note is never dropped on a guess"); return }
        #expect(try NoteQuestion.reading(from: #"{"said":"Last one, Provia","meaning":"m","isRequest":true,"sets":[],"count":1,"skip":0,"asks":["provia"],"sure":false}"#, who: "Gemini", in: nil).isSure == false)
        #expect(try NoteQuestion.reading(from: #"{"said":"","meaning":"m","isRequest":true,"sets":[],"count":0,"skip":0,"asks":["somethingElse"],"sure":true}"#, who: "Gemini", in: nil).note.steps.isEmpty, "nobody spoke")
    }
    struct Garble: Transcriber { func transcribe(_ clip: URL) async throws -> [String] { ["Last one, Akris.", "Last one actress"] } }

    /// No signal: the backup is tried once, not once for every note. Set up later, it reads what is still open.
    @Test func aBackupThatFailsIsAskedOnce() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-once-\(UUID().uuidString)"), dead = Stub(nil)
        var room = Darkroom(transcriber: Garble(), backup: dead, ledger: Ledger(file: dir.appending(path: "ledger.json")), work: dir)
        let reading = try await room.readNotes(from: SharedCard.url), open = reading.notes.filter { if case .question = $0.outcome { true } else { false } }
        #expect(await dead.asked.count == 1); #expect(open.count > 2 && reading.readerProblem == "Couldn't reach Claude. Are you online?")
        #expect(await room.readAgain(open[0], in: reading).problem == reading.readerProblem)
        room.backup = Stub("Last one, Acros"); let again = await room.readAgain(open[0], in: reading)
        guard case .ready(let job) = again.note.outcome else { Issue.record("should be ready now"); return }
        #expect(job.steps == [.look(.acros)] && again.problem == nil && again.note.clip.id == open[0].clip.id)
    }
    /// It said "I couldn't listen to this note" even after Gemini had.
    @Test func aSilentNoteSaysItWasListenedTo() async throws {
        struct Nothing: NoteReader { let listens = true; func read(_ heard: Heard) async throws -> Reading { Reading(said: "", note: ParsedNote(), isRequest: false) } }
        let reading = try await room().readNotes(from: SharedCard.url), silent = try #require(reading.clips.first { $0.id == "C0007" })
        var room = room(); room.backup = Nothing()
        let before = NoteResult(clip: silent, transcript: "", outcome: .question("I couldn't listen to this note.")), after = await room.readAgain(before, in: reading)
        #expect(after.note.outcome == .question("I couldn't hear any words.") && after.note.id == before.id && after.problem == nil)
        let known = NoteResult(clip: silent, transcript: "Last twenty", outcome: .question("There are only 6."))
        #expect(await room.readAgain(known, in: reading).note == known, "a better question stays")
    }
    @Test func offlineTheWordsHeardPlainlyWin() async throws {
        let got = try await room(Stub(nil)).understand(["Last one, Valvia.", "Last one Velvia"])
        #expect(got.note == note("last one velvia") && got.isSure && got.problem == "Couldn't reach Claude. Are you online?")
        #expect(try await room().understand(["Valvia.", "Velvia"]).isSure == false)                                  // which photo? Offered, not done
    }
    @Test func disagreementsAndGarbleBecomeQuestions() async throws {
        #expect(try await room().understand(["Next three photos, Classic Chrome", "Next two photos Classic Chrome"]).note == nil)
        #expect(try await room().understand(["Last one, Akris.", "Last one actress"]).note == nil)
        #expect(try await room().understand(["Last three, don't stitch"]).note?.isClear == false)
    }
    @Test func aBackupThatListensWorksWithoutAnyWords() async throws {
        let ear = Stub("Last one, vivid", listens: true), clip = URL(filePath: "/x/C0001.MP4")
        #expect(try await room(ear).understand([], clip: clip).note == note("last one velvia"))
        #expect(await ear.asked.map(\.clip) == [clip])
        #expect(try await room(Stub("Last one, vivid")).understand([], clip: clip).note?.isClear == false)            // this one can only read, and there's nothing to read
    }

    // MARK: What is sent, and what comes back

    func body(_ request: URLRequest) throws -> [String: Any] { let data = try #require(request.httpBody); return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]) }

    @Test func claudeGetsWordsOnly() throws {
        let request = try ClaudeReader(model: "claude-haiku-5-5", key: "secret").request(Heard(versions: ["Last one, Valvia.", "Last one"], clip: URL(filePath: "/x/C0001.MP4"))), sent = try body(request)
        #expect(request.url?.host() == "api.anthropic.com" && request.value(forHTTPHeaderField: "x-api-key") == "secret")
        #expect((sent["messages"] as? [[String: String]]) == [["role": "user", "content": "Heard in THIS NOTE (1 is usually the better version):\n1: Last one, Valvia.\n2: Last one"]])
        #expect(!String(decoding: request.httpBody!, as: UTF8.self).contains("secret") && !String(decoding: request.httpBody!, as: UTF8.self).contains("C0001"))
    }
    @Test func geminiGetsSoundOnly() async throws {
        let clip = SharedCard.url.appending(path: "PRIVATE/M4ROOT/SUB/C0006S03.MP4"), sound = try await GeminiReader.sound(of: clip)
        let tracks = try await { let f = FileManager.default.temporaryDirectory.appending(path: "sound-\(UUID().uuidString).m4a"); try sound.write(to: f); defer { try? FileManager.default.removeItem(at: f) }; return try await AVURLAsset(url: f).load(.tracks).map(\.mediaType) }()
        #expect(tracks == [.audio], "the dark picture stays behind")
        let sent = try body(GeminiReader(model: "gemini-3.5-flash-lite", key: "secret").request(Heard(versions: []), sound: sound)), input = try #require((sent["input"] as? [[String: String]])?.last)
        #expect(input["type"] == "audio" && input["mime_type"] == "audio/m4a" && input["data"].flatMap { Data(base64Encoded: $0) } == sound && sent["store"] as? Bool == false)
    }
    @Test func readsAnswers() throws {
        let good = #"{"said":"Last two, XPan, muted","meaning":"m","isRequest":true,"sets":[],"count":2,"skip":0,"asks":["muted","xpan"],"sure":true}"#
        #expect(try NoteQuestion.reading(from: good, who: "Claude", in: nil) == Reading(said: "Last two, XPan, muted", note: note("last two xpan classic chrome")))
        #expect(try NoteQuestion.reading(from: #"{"said":"make it warmer","meaning":"m","isRequest":true,"sets":[],"count":1,"skip":0,"asks":["somethingElse"],"sure":true}"#, who: "Claude", in: nil).note.isClear == false)
        #expect(try NoteQuestion.reading(from: #"{"said":"never mind","meaning":"m","isRequest":true,"sets":[],"count":0,"skip":0,"asks":["forgetIt"],"sure":true}"#, who: "Claude", in: nil).note.cancelled)
        #expect(try NoteQuestion.reading(from: #"{"said":"last three, no sorry, last four, stitch","meaning":"m","isRequest":true,"sets":[],"count":4,"skip":0,"asks":["forgetIt","stitch"],"sure":true}"#, who: "Claude", in: nil).note == note("last four stitch"))
        for bad in ["", "Sure! Here you go", #"{"said":"x","meaning":"m","isRequest":true,"sets":[],"count":1,"skip":0,"asks":["sepia"],"sure":true}"#, #"{"said":"x","meaning":"m","isRequest":true,"sets":[],"count":-3,"skip":0,"asks":[],"sure":true}"#] {
            #expect(throws: ReaderTrouble.noAnswer("Claude")) { try NoteQuestion.reading(from: bad, who: "Claude", in: nil) }
        }
        // Everything the models can answer has a meaning in the app.
        for ask in NoteQuestion.Ask.allCases { #expect(NoteQuestion.note(sets: [], count: 1, skip: 0, asks: [ask], said: "x", in: nil) != NoteQuestion.note(sets: [], count: 1, skip: 0, asks: [], said: "x", in: nil), "\(ask)") }
    }

    // MARK: What was shot around a note

    /// 13 photos of one scene, then two by accident with the lens covered, the note, and more photos later.
    @Test func theListShowsSetsAndPauses() {
        let shoot = Shoot("4x2l p900 1x0u p30 13x2u135 p5 * p120 3x2l"), list = Timeline(around: shoot.note, frames: shoot.frames, clips: shoot.clips)
        #expect(list.text == """
            BEFORE THIS NOTE
            (more photos, long before)
            A: 1 photo, held upright 50 mm f/4
            (32 s pause)
            B: 13 photos in 24 s, held upright 135 mm f/4
            (7 s pause)
            THIS NOTE
            AFTER THIS NOTE
            (2 min pause)
            C: 3 photos in 4 s, held level 50 mm f/4
            """)
        #expect(list.selection(sets: ["B"], count: 0, skip: 0) == .last(13) && list.selection(sets: ["a", "B"], count: 0, skip: 0) == .last(14))
        #expect(list.selection(sets: ["B"], count: 1, skip: 1) == .run(isAhead: false, 2, 2) && list.selection(sets: ["C"], count: 2, skip: 0) == .next(2))
        for wrong in [["B", "C"], ["Z"], []] { #expect(list.selection(sets: wrong, count: 0, skip: 0) == nil) }
        #expect(list.selection(sets: ["B"], count: 67, skip: 0) == .last(67) && list.selection(sets: ["B"], count: 67, skip: 1) == nil, "there aren't that many, and the question should say so")
        var dark = shoot.frames[17]; dark.shot?.iso = 12800
        #expect(Timeline.isCovered(dark, among: shoot.frames) && !Timeline.isCovered(shoot.frames[17], among: shoot.frames))
    }
    /// The phone's model isn't sure: the backup decides. An ordinary bright video never reaches it.
    @Test func privateTalkStaysOnThePhone() async throws {
        struct Chat: Transcriber { func transcribe(_ clip: URL) async throws -> [String] { [clip.lastPathComponent.hasPrefix("C0004") ? "did grandma call" : ""] } }
        struct Talk: NoteReader { let listens = false; func read(_ heard: Heard) async throws -> Reading { Reading(said: heard.versions[0], note: ParsedNote(), isSure: false, isRequest: false) } }
        let dir = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-talk-\(UUID().uuidString)"), cloud = Stub("Last one, vivid", listens: true)
        let events = Said(); var room = Darkroom(transcriber: Chat(), backup: cloud, phone: Talk(), ledger: Ledger(file: dir.appending(path: "l.json")), work: dir); room.onEvent = { events.add($0) }; let reading = try await room.readNotes(from: SharedCard.url)
        #expect(reading.others.map(\.id) == ["C0004"])
        // Nor when you tap Listen, or set up a backup while it's still a question.
        let again = await room.readAgain(NoteResult(clip: try #require(reading.others.first), transcript: "", outcome: .question("")), in: reading).note
        #expect(again.transcript == "did grandma call"); #expect(!reading.report.joined().contains("grandma")); #expect(events.all.isEmpty, "the log is for what you ask on screen: \(events.all)")
        let asked = await cloud.asked; #expect(!asked.isEmpty)
        #expect(asked.allSatisfy { !($0.clip?.lastPathComponent.hasPrefix("C0004") ?? false) && !NoteQuestion.words($0).contains("grandma") }, "nor its words, next to a real note")
    }

    @Test func onlyTheSoundIsSent() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-sound-\(UUID().uuidString)"), clip = dir.appending(path: "clip.mov")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
        try FixtureCard.run("/opt/homebrew/bin/ffmpeg", ["-v", "error", "-f", "lavfi", "-i", "color=c=black:s=320x180:r=10", "-f", "lavfi", "-i", "sine=frequency=300", "-t", "3", "-movflags", "use_metadata_tags",
            "-metadata", "title=Our secret", "-metadata", "location=-10.0000-020.0000/", "-metadata", "com.apple.quicktime.model=ILCE-7M4", clip.path])
        let sent = try await GeminiReader.sound(of: clip), before = try Data(contentsOf: clip)
        for secret in ["Our secret", "-020.0000", "ILCE-7M4"] { #expect(before.range(of: Data(secret.utf8)) != nil && sent.range(of: Data(secret.utf8)) == nil, "\(secret)") }
        #expect(sent.count > 5000, "and the sound is there")
    }

    // MARK: The real thing

    static let speech = ConditionTrait.enabled("Needs Apple's English speech model") { await AppleTranscriber.isInstalled }

    @Test(speech) func hearsNotesOnTheCard() async throws {
        let sub = SharedCard.url.appending(path: "PRIVATE/M4ROOT/SUB")
        let heard = try await AppleTranscriber().transcribe(sub.appending(path: "C0006S03.MP4")), got = try await room().understand(heard)
        #expect(got.note == note("last twenty, find the good eyes"), "heard: \(heard)")
        #expect(try await AppleTranscriber().transcribe(sub.appending(path: "C0007S03.MP4")).allSatisfy(\.isEmpty))   // nobody spoke
    }

    @Test(speech) func readsPCMSoundAndNoticesNoSound() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-speech-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let voice = dir.appending(path: "v.aiff"), pcm = dir.appending(path: "pcm.mp4"), silent = dir.appending(path: "silent.mp4")
        try FixtureCard.run("/usr/bin/say", ["-o", voice.path, "Merge last three images"])
        let picture = ["-v", "error", "-f", "lavfi", "-t", "4", "-i", "color=c=black:s=320x180:r=10"]
        try FixtureCard.run("/opt/homebrew/bin/ffmpeg", picture + ["-i", voice.path, "-shortest", "-c:v", "libx264", "-c:a", "pcm_s16be", "-ar", "48000", pcm.path])
        try FixtureCard.run("/opt/homebrew/bin/ffmpeg", picture + ["-c:v", "libx264", silent.path])
        let heard = try await AppleTranscriber().transcribe(pcm)
        #expect(try await room().understand(heard).note == note("last three stitch"), "heard: \(heard)")
        await #expect(throws: SpeechTrouble.noSound) { try await AppleTranscriber().transcribe(silent) }
    }
}
