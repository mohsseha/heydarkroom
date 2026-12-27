import CoreImage
import Foundation
import ImageIO
import Testing
import Fixtures
@testable import HeyDarkroomCore

/// One pretend card, built once and shared. Tests only read it.
enum SharedCard { static let url: URL = try! FixtureCard.shared() }

@Suite struct CardTests {
    func scratch() -> URL { FileManager.default.temporaryDirectory.appending(path: "heydarkroom-test-\(UUID().uuidString)") }
    func darkroom(_ dir: URL) -> Darkroom {
        Darkroom(transcriber: ScriptedTranscriber(), ledger: Ledger(file: dir.appending(path: "ledger.json")), work: dir.appending(path: "work"), shelf: FilmShelf(folder: dir.appending(path: "Films")))
    }
    /// A made-up table, not Fuji's: it only passes the signal through.
    func shelve(_ film: String, in dir: URL) throws {
        var text = "LUT_3D_SIZE 2\n"
        for b in 0...1 { for g in 0...1 { for r in 0...1 { text += "\(r) \(g) \(b)\n" } } }
        let folder = dir.appending(path: "Films")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appending(path: "FLog2_to_\(film)_33grid.cube"))
    }
    func size(_ url: URL) throws -> [Int?] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let p = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return [p[kCGImagePropertyPixelWidth] as? Int, p[kCGImagePropertyPixelHeight] as? Int, p[kCGImagePropertyDepth] as? Int]
    }
    struct Saver: ResultSaver {
        let folder: URL
        func save(_ photo: FinishedPhoto) async throws -> String {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in [photo.edited, photo.original, photo.camera].compactMap({ $0 }) {
                try FileManager.default.copyItem(at: file, to: folder.appending(path: file.lastPathComponent))
            }
            return (photo.edited ?? photo.original)!.lastPathComponent
        }
    }
    func job(_ notes: [NoteResult], _ id: String) -> Job? {
        if case .ready(let j)? = notes.first(where: { $0.clip.id == id })?.outcome { j } else { nil }
    }

    @Test func scansTheCard() async throws {
        let c = try await CardScanner().scan(SharedCard.url)
        #expect(c.warnings == [])
        #expect(c.frames.map(\.name) == ["DSC00001", "DSC00002", "DSC00003", "DSC00004", "DSC00005", "DSC00006"])  // RAW+HEIF is one frame
        #expect(c.frames[0].raw != nil && c.frames[0].heif != nil)
        #expect(c.clips.map(\.id) == ["C0001", "C0002", "C0003", "C0004", "C0005", "C0006", "C0007"])
        #expect(c.clips[4].proxy == nil && c.clips[4].main != nil)
        // 10:01:00.300 in Tokyo is 01:01:00.300 UTC.
        let utc = try Date("2026-11-15T01:01:00Z", strategy: .iso8601).timeIntervalSince1970 + 0.3
        #expect(abs(c.frames[2].capturedAt.timeIntervalSince1970 - utc) < 0.01)
    }

    /// Public-domain A7 IV raws; skipped when they aren't on this machine.
    static let rawSamples: [URL] = {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../test_photos/public_samples").standardized
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "ARW" }
    }()

    @Test(.enabled(if: !rawSamples.isEmpty)) func realSonyRawsKeepTheirTimeZone() throws {
        for url in Self.rawSamples {
            #expect(TIFFTag.offsetTimeOriginal(in: url).flatMap(StillTime.parseOffset) != nil, "\(url.lastPathComponent)")
            // Whatever this Mac's zone is, the answer must not depend on the fallback.
            #expect(StillTime.read(url, fallbackOffset: 0) == StillTime.read(url, fallbackOffset: 36_000))
        }
    }

    @Test func findsOnlyDarkClips() async throws {
        let c = try await CardScanner().scan(SharedCard.url)
        var notes: [String] = []
        for clip in c.clips where await NoteDetector().isNote(clip) { notes.append(clip.id) }
        #expect(notes == ["C0001", "C0002", "C0003", "C0005", "C0006", "C0007"])
    }

    struct Says: Transcriber { let words: [String: [String]]; func transcribe(_ clip: URL) async throws -> [String] { words[String(clip.lastPathComponent.prefix(5))] ?? [""] } }

    /// C0004 is a short, bright video. With a voice in it, it's a note. Without, it's shown as skipped and can be listened to anyway.
    @Test func aShortVideoWithAVoiceIsANote() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        func room(_ words: [String: [String]], _ name: String) -> Darkroom { Darkroom(transcriber: Says(words: words), ledger: Ledger(file: dir.appending(path: "\(name).json")), work: dir) }
        let spoken = try await room(["C0004": ["Last one, vivid.", "Last one vivid"]], "a").readNotes(from: SharedCard.url)
        #expect(job(spoken.notes, "C0004")?.steps == [.look(.velvia)] && spoken.others.isEmpty)
        let mumbled = try await room(["C0004": ["Lost fun."]], "b").readNotes(from: SharedCard.url)
        #expect(mumbled.notes.contains { $0.clip.id == "C0004" } && job(mumbled.notes, "C0004") == nil, "asks")
        let silent = try await room([:], "c").readNotes(from: SharedCard.url)
        #expect(silent.others.map(\.id) == ["C0004"] && !silent.notes.contains { $0.clip.id == "C0004" })
        #expect(silent.report.contains { $0.hasPrefix("C0004") && $0.contains("not dark") })
        let anyway = await room(["C0004": ["Last one, vivid."]], "d").readAgain(NoteResult(clip: silent.others[0], transcript: "", outcome: .question("")), in: silent).note
        #expect(job([anyway], "C0004")?.steps == [.look(.velvia)])
    }

    @Test func turnsNotesIntoJobs() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let notes = try await darkroom(dir).readNotes(from: SharedCard.url).notes
        #expect(job(notes, "C0001")?.frames.map(\.name) == ["DSC00001"])
        #expect(job(notes, "C0001")?.placement == .keepTop)
        #expect(job(notes, "C0002")?.frames.map(\.name) == ["DSC00002", "DSC00003", "DSC00004"])
        #expect(job(notes, "C0002")?.steps == [.stitch, .xpan, .look(.realaAce)])
        #expect(job(notes, "C0003")?.frames.map(\.name) == ["DSC00004"])
        #expect(job(notes, "C0005")?.frames.map(\.name) == ["DSC00006"])
        #expect(job(notes, "C0006") == nil && job(notes, "C0007") == nil)
    }

    @Test func lastOneXPanEndToEnd() async throws {
        let dir = scratch(), out = dir.appending(path: "out"); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir)
        let j = try #require(job(try await room.readNotes(from: SharedCard.url).notes, "C0001"))
        let original = try #require(j.frames[0].heif), untouched = try Data(contentsOf: original)
        let made = try await room.develop(j, position: 0.25)
        let name = try #require(try await room.accept(made, saver: Saver(folder: out)).first)
        #expect(FileManager.default.fileExists(atPath: out.appending(path: "DSC00001.ARW").path))   // the raw goes with the edit

        let source = try #require(CGImageSourceCreateWithURL(out.appending(path: name) as CFURL, nil))
        let p = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(p[kCGImagePropertyPixelWidth] as? Int == 7008)
        #expect(p[kCGImagePropertyPixelHeight] as? Int == 2588)
        #expect(p[kCGImagePropertyDepth] as? Int == 10)
        let exif = try #require(p[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:11:15 10:00:05")
        #expect(exif[kCGImagePropertyExifOffsetTimeOriginal] as? String == "+09:00")
        #expect(exif[kCGImagePropertyExifLensModel] as? String == "Fixture 50mm")

        // The ruler in the picture proves the strip came from the right place: rows 521...3109 of 4672.
        let before = try PhotoFile.open(original), after = try PhotoFile.open(out.appending(path: name))
        #expect(abs(red(after, fromTop: 1) - red(before, fromTop: 522)) < 0.01)
        #expect(abs(red(after, fromTop: 2586) - red(before, fromTop: 3107)) < 0.01)
        #expect(try Data(contentsOf: original) == untouched)

        // Running again makes nothing new.
        let again = try await room.readNotes(from: SharedCard.url).notes.first { $0.clip.id == "C0001" }
        #expect(again?.outcome == .alreadyDone)
    }

    @Test func originalSavesRawAndCameraPicture() async throws {
        let dir = scratch(), out = dir.appending(path: "out"); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir)
        let j = try #require(job(try await room.readNotes(from: SharedCard.url).notes, "C0002"))
        #expect(try await room.keepOriginals(j, saver: Saver(folder: out)).count == 3)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: out.path)) == ["DSC00002.HIF", "DSC00003.HIF", "DSC00004.HIF", "DSC00004.ARW"])
    }

    @Test func deletedNotesStayDeletedAndTheCardIsUntouched() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir), before = try CardScanner.files(under: SharedCard.url).count
        try await room.delete(try #require(job(try await room.readNotes(from: SharedCard.url).notes, "C0003")))
        #expect(try await room.readNotes(from: SharedCard.url).notes.first { $0.clip.id == "C0003" }?.outcome == .alreadyDone)
        #expect(try CardScanner.files(under: SharedCard.url).count == before)
    }

    @Test func oneReasonWhenNothingCanBeHeard() async throws {
        struct Deaf: Transcriber { func transcribe(_ clip: URL) async throws -> [String] { throw SpeechTrouble.modelMissing } }
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = Darkroom(transcriber: Deaf(), ledger: Ledger(file: dir.appending(path: "ledger.json")), work: dir, shelf: FilmShelf(folder: dir))
        let reading = try await room.readNotes(from: SharedCard.url)
        #expect(reading.speechProblem == SpeechTrouble.modelMissing.localizedDescription && reading.warnings.isEmpty && reading.notes.count == 6)
    }

    @Test func skippedClipsDontComeBack() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir), silent = try #require(try await room.readNotes(from: SharedCard.url).notes.first { $0.clip.id == "C0007" })
        try await room.skip(silent.clip)
        #expect(try await room.readNotes(from: SharedCard.url).notes.first { $0.clip.id == "C0007" }?.outcome == .alreadyDone)
    }

    @Test func otherPhotosAreSavedOnceAndRejectsNever() async throws {
        let dir = scratch(), out = dir.appending(path: "out"); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir), reading = try await room.readNotes(from: SharedCard.url)
        #expect(await room.untouched(reading.frames).count == 6)
        try await room.saveUnedited(reading.frames[4], saver: Saver(folder: out))
        try await room.saveUnedited(reading.frames[4], saver: Saver(folder: out))   // would fail if it copied twice
        try await room.reject(reading.frames[1])
        #expect(await room.untouched(reading.frames).map(\.name) == ["DSC00001", "DSC00003", "DSC00004", "DSC00006"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path) == ["DSC00005.HIF"])
    }

    @Test func unpluggedHalfwayMakesNoDuplicates() async throws {
        actor Flaky: ResultSaver {
            var saved: [String] = [], failOn: Int?
            init(failOn: Int) { self.failOn = failOn }
            func save(_ photo: FinishedPhoto) async throws -> String {
                if saved.count == failOn { failOn = nil; throw CocoaError(.fileReadNoSuchFile) }
                saved.append(photo.name); return photo.name
            }
        }
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir), three = try #require(job(try await room.readNotes(from: SharedCard.url).notes, "C0002")), saver = Flaky(failOn: 1)
        await #expect(throws: CocoaError.self) { try await room.keepOriginals(three, saver: saver) }
        #expect(try await room.keepOriginals(three, saver: saver) == three.frames.map(\.name))
        #expect(await saver.saved == three.frames.map(\.name))
    }

    @Test func aDamagedRecordIsSetAside() async throws {
        let dir = scratch(), file = dir.appending(path: "ledger.json"); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        let ledger = Ledger(file: file)
        #expect(ledger.wasDamaged && Ledger(file: file).wasDamaged == false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 1)      // moved, not lost
    }

    @Test func photosWithoutATimeAreStillThere() async throws {
        let dir = scratch(), folder = dir.appending(path: "DCIM/100MSDCF"); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 1...5 {
            let file = folder.appending(path: "DSC0000\(i).JPG")
            try Data("no picture in here".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_790_000_000 - Double(i))], ofItemAtPath: file.path)
        }
        let contents = try await CardScanner().scan(dir)
        #expect(contents.frames.map(\.name) == ["DSC00005", "DSC00004", "DSC00003", "DSC00002", "DSC00001"])
        #expect(contents.warnings == ["5 photos have no capture time. The order may be off."])
        for i in 2...5 { try FileManager.default.removeItem(at: folder.appending(path: "DSC0000\(i).JPG")) }
        #expect(try await CardScanner().scan(dir).warnings == ["DSC00001 has no capture time. The order may be off."])
    }

    @Test func deletedPicturesNeverComeBackAsOtherPhotos() async throws {
        let dir = scratch(), out = dir.appending(path: "out"); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir), reading = try await room.readNotes(from: SharedCard.url)
        try await room.delete(try #require(job(reading.notes, "C0001")))                                         // DSC00001
        #expect(await room.untouched(reading.frames).map(\.name).contains("DSC00001") == false)
        // C0003 saves DSC00004, then C0002 (which also uses it) is deleted. The saved photo stays saved.
        let kept = try #require(job(reading.notes, "C0003"))
        _ = try await room.accept(try await room.develop(kept, position: 0.5), saver: Saver(folder: out))
        try await room.delete(try #require(job(reading.notes, "C0002")))
        #expect(await room.ledger.entry(for: kept.frames[0].key)?.state == .accepted)
        #expect(await room.untouched(reading.frames).map(\.name) == ["DSC00005", "DSC00006"])
    }

    /// What you look at while choosing must be the picture that gets saved, only smaller.
    @Test(.enabled(if: FilmTests.haveFuji && !FilmTests.raws.isEmpty)) func quickVersionLooksLikeTheFullOne() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let shelf = FilmShelf(folder: dir.appending(path: "films")); try shelf.import(from: FilmTests.fuji)
        let room = Darkroom(transcriber: ScriptedTranscriber(), ledger: Ledger(file: dir.appending(path: "ledger.json")), work: dir.appending(path: "work"), shelf: shelf)
        let sea = (0..<3).map { URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../test_photos/stitch_samples/sea_coast/\($0).jpg").standardizedFileURL }
        func frame(_ i: Int, _ url: URL) -> Frame { var f = Frame(id: "P/\(i)", capturedAt: Date(timeIntervalSince1970: Double(i))); if url.pathExtension == "ARW" { f.raw = url } else { f.jpeg = url }; return f }
        let raw = frame(0, FilmTests.raws[0]), three = sea.enumerated().map { frame($0.offset + 1, $0.element) }
        for job in [Job(id: "a", frames: [raw], steps: [.look(.realaAce)]), Job(id: "b", frames: [raw], steps: [.xpan, .look(.acros)]), Job(id: "c", frames: three, steps: [.stitch, .xpan]), Job(id: "d", frames: [three[0]], steps: [.xpan, .look(.astia)])] {
            let began = Date(), quick = try await room.develop(job, quick: true), middle = Date(), full = try await room.develop(job, position: quick.strip?.position), end = Date()
            func colours(_ url: URL) throws -> (shape: Double, px: [SIMD4<Float>]) {
                let image = try PhotoFile.open(url), e = image.extent
                return (e.width / e.height, FilmTests().pixels(image.transformed(by: .init(scaleX: 48 / e.width, y: 32 / e.height), highQualityDownsample: true), CGColorSpace(name: CGColorSpace.sRGB)!, CGRect(x: 2, y: 2, width: 44, height: 28)))
            }
            let q = try colours(quick.after), f = try colours(full.after), apart = zip(q.px, f.px).map { a, b in max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z)) }.sorted()
            print("QUICK \(job.steps.map(\.title)): \(String(format: "%.2f s, full %.2f s", middle.timeIntervalSince(began), end.timeIntervalSince(middle))); typical difference \(apart[apart.count / 2]), nearly worst \(apart[apart.count * 95 / 100])")
            #expect(quick.after != full.after && abs(q.shape / f.shape - 1) < 0.02)
            // Overall brightness and colour: within three steps of 255. Single spots differ more, because shrinking this far picks up noise.
            let n = Float(q.px.count), shift = zip(q.px, f.px).reduce(SIMD4<Float>.zero) { $0 + ($1.0 - $1.1) } / n
            #expect(max(abs(shift.x), abs(shift.y), abs(shift.z)) < 0.012 && apart[apart.count / 2] < 0.035)
        }
        let fromRaw = await room.filmSamples(of: raw), fromCamera = await room.filmSamples(of: three[0])
        #expect(fromRaw.count == Film.allCases.count && fromCamera.count == Film.allCases.count)
    }

    @Test func undoBringsBackADeletedNoteAndItsPhotos() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir), reading = try await room.readNotes(from: SharedCard.url), one = try #require(job(reading.notes, "C0001"))
        try await room.delete(one)
        #expect(await room.standing(of: reading.frames) == [one.frames[0].id: .deleted])
        try await room.undelete(one)
        #expect(await room.standing(of: reading.frames).isEmpty)
        let again = try await room.readNotes(from: SharedCard.url)
        #expect(job(again.notes, "C0001") != nil)
    }

    @Test func bestOfSeveralIsSavedUntouched() async throws {
        let dir = scratch(), out = dir.appending(path: "out"); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir), frames = try await CardScanner().scan(SharedCard.url).frames
        guard case .ready(let j) = room.plan(Array(frames[0...3]), saying: "good eyes") else { Issue.record("not understood"); return }
        let made = try await room.develop(j)
        #expect(made.choices.map(\.name) == ["DSC00001", "DSC00002", "DSC00003"] && made.warnings.count == 1)       // nobody in these pictures, and it says so
        let mine = try await room.develop(j, using: frames[3])
        #expect(mine.frames == [frames[3]] && mine.after == mine.before)
        _ = try await room.accept(mine, saver: Saver(folder: out))
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: out.path)) == ["DSC00004.HIF", "DSC00004.ARW"])
        #expect(try Data(contentsOf: out.appending(path: "DSC00004.HIF")) == Data(contentsOf: #require(frames[3].heif)))
        #expect(await room.untouched(frames).map(\.name) == ["DSC00001", "DSC00002", "DSC00003", "DSC00005", "DSC00006"])
    }

    @Test func filmLookThenXPan() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir), frames = try await CardScanner().scan(SharedCard.url).frames
        guard case .ready(let j) = room.plan([frames[1]], saying: "XPan, Astia") else { Issue.record("not understood"); return }
        await #expect(throws: FilmError.missing(.astia)) { try await room.develop(j) }
        try shelve("ASTIA", in: dir)
        let made = try await room.develop(j, position: 0.5)
        #expect(made.warnings.count == 1 && made.warnings[0].contains("not exact"))                            // this one has no raw
        #expect(try size(made.after) == [7008, 2588, 10] && size(made.full)[0] == 2600)
    }

    @Test(.enabled(if: !rawSamples.isEmpty)) func filmLookStartsFromARealRaw() async throws {
        let dir = scratch(), card = dir.appending(path: "card"), out = dir.appending(path: "out"); defer { try? FileManager.default.removeItem(at: dir) }
        try await FixtureCard.make(at: card, raw: Self.rawSamples[0])
        try shelve("REALA-ACE", in: dir)
        let room = darkroom(dir), frame = try #require(try await CardScanner().scan(card).frames.first)
        guard case .ready(let j) = room.plan([frame], saying: "Reala Ace, XPan") else { Issue.record("not understood"); return }
        let made = try await room.develop(j, position: 0.5)
        #expect(made.warnings == [])
        #expect(try size(made.after) == [7008, 2588, 10])
        _ = try await room.accept(made, saver: Saver(folder: out))
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: out.path)) == ["DSC00100-XPan-RealaAce.heic", "DSC00100.ARW"])
    }

    @Test func uprightPhoto() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir)
        let j = try #require(job(try await room.readNotes(from: SharedCard.url).notes, "C0005"))
        let made = try await room.develop(j)
        #expect(try PhotoFile.open(made.after).extent.size == CGSize(width: 2588, height: 7008))
    }

    struct Fixed: Transcriber { let words: [String: String]; func transcribe(_ clip: URL) async throws -> [String] { [words[String(clip.lastPathComponent.prefix(5))] ?? ""] } }

    @Test func lastTwoMeansBothOfThem() async throws {
        let dir = scratch(), out = dir.appending(path: "out"); defer { try? FileManager.default.removeItem(at: dir) }
        let room = Darkroom(transcriber: Fixed(words: ["C0002": "Last two, XPan."]), ledger: Ledger(file: dir.appending(path: "ledger.json")), work: dir.appending(path: "work"), shelf: FilmShelf(folder: dir))
        func jobs() async throws -> [Job] { try await room.readNotes(from: SharedCard.url).notes.compactMap { if $0.clip.id == "C0002", case .ready(let j) = $0.outcome { j } else { nil } } }
        let both = try await jobs()
        #expect(both.map { $0.frames.map(\.name) } == [["DSC00003"], ["DSC00004"]])
        _ = try await room.accept(try await room.develop(both[0], position: 0.5), saver: Saver(folder: out))
        #expect(try await jobs().map(\.id) == [both[1].id])                                                    // the finished one stays finished
        try await room.delete(both[1])
        #expect(try await room.readNotes(from: SharedCard.url).notes.filter { $0.clip.id == "C0002" }.map(\.outcome) == [.alreadyDone])
    }

    /// Three overlapping photos of a made-up place, as files on a card.
    func panorama(in dir: URL, moved: Double = 0) throws -> [Frame] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let shots = StitchTests().sweep(50, overlap: 0.3, count: 3), world = try MadeUpWorld(detail: shots[0].focal)
        return try shots.enumerated().map { i, shot in
            let url = dir.appending(path: "DSC0020\(i).HIF")
            try PhotoFile.write(world.photo(shot, parallax: i == 1 ? moved : 0), to: url, metadata: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifFocalLenIn35mmFilm: 50]], context: StitchTests.context)
            return Frame(id: "100MSDCF/DSC0020\(i)", heif: url, capturedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(i)))
        }
    }

    @Test func stitchThenXPanWithAFilmLook() async throws {
        let dir = scratch(), out = dir.appending(path: "out"); defer { try? FileManager.default.removeItem(at: dir) }
        try shelve("ACROS", in: dir)
        let room = darkroom(dir), frames = try panorama(in: dir)
        guard case .ready(let j) = room.plan(frames, saying: "stitch, XPan, Acros") else { Issue.record("not understood"); return }
        let made = try await room.develop(j)
        let s = try size(made.after).compactMap { $0 }
        #expect(abs(Double(s[0]) / Double(s[1]) - 65.0 / 24) < 0.01 && s[0] > 1500 && s[2] == 10)
        #expect(made.frames == frames && made.strip != nil && made.warnings.count == 1 && made.warnings[0].contains("not exact"))
        #expect(try await room.accept(made, saver: Saver(folder: out)).count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path) == ["DSC00202-Stitch-XPan-Acros.heic"])
        #expect(await room.untouched(frames).count == 3)                                                       // the frames can still be saved on their own
    }

    /// The quick version is only for the screen.
    @Test func aPreviewIsNeverSaved() async throws {
        let dir = scratch(), out = dir.appending(path: "out"); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir), frames = try panorama(in: dir)
        guard case .ready(let j) = room.plan(frames, saying: "stitch, XPan") else { Issue.record("not understood"); return }
        let preview = try await room.develop(j, quick: true)
        await #expect(throws: DarkroomError.self) { _ = try await room.accept(preview, saver: Saver(folder: out)) }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: out.path))?.isEmpty ?? true)
        #expect(try await room.accept(try await room.develop(j), saver: Saver(folder: out)).count == 1)
    }

    @Test func badJoinGivesTheSeparatePhotosBack() async throws {
        let dir = scratch(), out = dir.appending(path: "out"); defer { try? FileManager.default.removeItem(at: dir) }
        let room = darkroom(dir), frames = try panorama(in: dir, moved: 13)
        guard case .ready(let j) = room.plan(frames, saying: "stitch") else { Issue.record("not understood"); return }
        await #expect(throws: Stitcher.Failure.badJoin) { try await room.develop(j) }
        #expect(try await room.keepOriginals(j, saver: Saver(folder: out)).count == 3)
    }

    func red(_ image: CIImage, fromTop row: Double) -> Double {
        var px = [Float](repeating: 0, count: 4)
        let at = CGRect(x: (image.extent.width / 2).rounded(), y: image.extent.height - row - 1, width: 1, height: 1)
        CIContext().render(image, toBitmap: &px, rowBytes: 16, bounds: at, format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
        return Double(px[0])
    }
}
