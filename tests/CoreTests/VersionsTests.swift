import Foundation
import Synchronization
import Testing
@testable import HeyDarkroomCore

/// Pictures in Photos that have a raw: what's said about them, and when the raw is used.
@Suite struct VersionsTests {
    static let arw = "com.sony.arw-raw-image", dng = "com.adobe.raw-image", jpg = "public.jpeg", heic = "public.heic"
    typealias Part = Versions.Part

    @Test func saysWhatThereIs() {
        let pair = Versions([Part(.main, type: Self.jpg, name: "DSC1.JPG"), Part(.alternate, type: Self.arw, name: "DSC1.ARW")])
        #expect(pair.badge == "RAW + JPG" && pair.useful == "arw" && !pair.isEdited)
        #expect(Versions([Part(.main, type: Self.arw, name: "DSC1.ARW"), Part(.alternate, type: Self.heic, name: "dsc1.HIF")]).badge == "RAW + HEIC")          // "Use RAW as original"
        let only = Versions([Part(.main, type: Self.arw, name: "DSC1.ARW")])
        #expect(only.badge == "RAW" && only.useful == "arw" && only.picture == nil)
        #expect(Versions([Part(.main, type: Self.jpg, name: "IMG_1.JPG")]).badge == nil)
    }
    /// The raw of an edited picture would bring back what you cropped away.
    @Test func anEditIsNeverReplacedByItsRaw() {
        let inPhotos = Versions([Part(.main, type: Self.jpg, name: "DSC1.JPG"), Part(.alternate, type: Self.arw, name: "DSC1.ARW"), Part(.edited, type: Self.jpg, name: "FullSizeRender.jpg")])
        #expect(inPhotos.isEdited && inPhotos.hasRaw && inPhotos.useful == nil)
        // This app's own, as Photos tells it: the raw goes by the picture's name.
        for done in ["XPan", "Acros", "XPan-ClassicChrome", "ProNegStd", "Stitch-XPan", "TriX", "XPan-HP5", "AcrosRed"] {
            let ours = Versions([Part(.main, type: Self.heic, name: "DSC1-\(done).heic"), Part(.alternate, type: Self.arw, name: "DSC1-\(done).ARW")])
            #expect(ours.isEdited && ours.useful == nil, "\(done)")
        }
        #expect(!Versions([Part(.main, type: Self.jpg, name: "trip-acropolis-1.JPG"), Part(.alternate, type: Self.arw, name: "trip-acropolis-1.ARW")]).isEdited)
        // Someone else's crop, or the camera set to 16:9. Upright or not makes no difference.
        let crop = Versions([Part(.main, type: Self.jpg, name: "DSC1.JPG", width: 7008, height: 3944), Part(.alternate, type: Self.arw, name: "DSC1.ARW", width: 7008, height: 4672)])
        #expect(!crop.isEdited && crop.useful == nil && crop.raw == "arw")
        #expect(Versions([Part(.main, type: Self.jpg, name: "DSC1.JPG", width: 4000, height: 6000), Part(.alternate, type: Self.arw, name: "DSC1.ARW", width: 6048, height: 4024)]).useful == "arw")
        #expect(Versions([Part(.main, type: Self.arw, name: "DSC1.ARW"), Part(.edited, type: Self.jpg, name: "FullSizeRender.jpg")]).useful == nil)
    }
    @Test func iPhoneRawsAreShownButNotUsed() {
        let one = Versions([Part(.main, type: Self.dng, name: "IMG_1.DNG")])
        #expect(one.badge == "RAW" && one.useful == nil)
        #expect(source([one], film: false) == "RAW" && source([one], film: true) == "from the phone's version")
    }
    /// Photos in Photos, by what they have. A usable raw comes with a place to put it.
    func source(_ all: [Versions?], film: Bool, wantsRaw: Bool = false, fromRaw: Bool = false) -> String? {
        let frames = all.enumerated().map { i, one in Frame(id: "\(i)", raw: (one?.useful ?? (one?.picture == nil ? nil : one?.raw)).map { URL(filePath: "/x/\(i).\($0)") }, heif: URL(filePath: "/x/\(i).heic"), capturedAt: .now, versions: one) }
        return Versions.source(frames, film: film, wantsRaw: wantsRaw, fromRaw: fromRaw)?.text
    }
    @Test func theCaptionSaysWhichOneYouSee() {
        let pair = Versions([Part(.main, type: Self.jpg, name: "DSC1.JPG"), Part(.alternate, type: Self.arw, name: "DSC1.ARW")])
        let edit = Versions([Part(.main, type: Self.heic, name: "DSC1-XPan.heic"), Part(.alternate, type: Self.arw, name: "DSC1-XPan.ARW")])
        // With both there's a switch, which says it all, unless the raw should have worked and didn't.
        #expect(source([pair], film: false) == nil && source([pair], film: true, wantsRaw: true, fromRaw: true) == nil && source([edit, pair], film: true) == nil)
        #expect(source([pair], film: true, wantsRaw: true) == "RAW unavailable")
        #expect(source([pair, nil, nil], film: false) == "1 of 3 have RAW" && source([nil], film: false) == nil && source([nil], film: true) == nil)
        #expect(source([edit, nil], film: true) == "from the finished pictures")
        let both = Frame(id: "a", raw: URL(filePath: "/x/1.ARW"), heif: URL(filePath: "/x/1.HIF"), capturedAt: .now), only = Frame(id: "a", raw: URL(filePath: "/x/1.ARW"), capturedAt: .now)
        #expect(both.hasBoth && both.prefersRaw && both.pictureName == "HEIC" && !only.hasBoth && only.prefersRaw)
        #expect(Versions.source([only], film: false, wantsRaw: false, fromRaw: false) == nil && Versions.source([only], film: true, wantsRaw: true, fromRaw: true)?.text == "from RAW")
    }
    /// The switch: what a photo offers, and what it does when you leave it alone.
    @Test func youChooseWhatToWorkFrom() {
        func frame(_ parts: [Part]) -> Frame { let v = Versions(parts); return Frame(id: "1", raw: (v.useful ?? (v.picture == nil ? nil : v.raw)).map { URL(filePath: "/x/1.\($0)") }, heif: URL(filePath: "/x/1.heic"), capturedAt: .now, versions: v) }
        let jpg = Part(.main, type: Self.jpg, name: "DSC1.JPG"), arw = Part(.alternate, type: Self.arw, name: "DSC1.ARW")
        let pair = frame([jpg, arw]), edit = frame([jpg, arw, Part(.edited, type: Self.jpg, name: "FullSizeRender.jpg")]), phone = frame([Part(.main, type: Self.dng, name: "IMG_1.DNG"), Part(.edited, type: Self.jpg, name: "FullSizeRender.jpg")])
        let rawOnly = frame([Part(.main, type: Self.dng, name: "IMG_1.DNG")]), plain = frame([jpg])
        #expect(pair.hasBoth && pair.pictureName == "JPG" && pair.prefersRaw)
        #expect(edit.hasBoth && edit.pictureName == "Edited" && !edit.prefersRaw)          // the raw would undo your edit, so only when you say so
        #expect(phone.hasBoth && phone.raw?.pathExtension == "dng" && !phone.prefersRaw)
        #expect(!rawOnly.hasBoth && !plain.hasBoth)
        func from(_ frame: Frame, _ steps: [Step], _ start: Job.Start? = nil) -> Bool { var job = Job(id: "1", frames: [frame], steps: steps); job.start = start; return job.startsFromRaw }
        #expect(!from(pair, []) && !from(pair, [.xpan]) && from(pair, [.look(.velvia)]) && !from(edit, [.look(.velvia)]))          // left alone
        #expect(from(pair, [], .raw) && from(pair, [.xpan], .raw) && from(edit, [.look(.velvia)], .raw) && !from(plain, [], .raw))
        #expect(!from(pair, [], .picture) && !from(pair, [.look(.velvia)], .picture))
        var note = Job(id: "1", frames: [pair, edit], steps: [.xpan]); note.start = .raw
        #expect(note.split.allSatisfy { $0.start == .raw })
    }
    /// A raw can take a minute to come from iCloud. Cancel, and the next photo mustn't wait for it.
    @Test(.timeLimit(.minutes(1))) func givingUpOnASlowRawFreesYouAtOnce() async throws {
        // It can't finish until the end of this test, so waiting for it would hang here.
        let (arrival, arrive) = AsyncStream<Void>.makeStream(), work = Task<Void, any Error> { for await _ in arrival {} }
        let you = Task { try await work.orGiveUp() }
        try await Task.sleep(for: .seconds(0.1)); you.cancel()
        await #expect(throws: CancellationError.self) { try await you.value }
        arrive.finish(); try await work.orGiveUp()          // someone who stays gets it
        await #expect(throws: DarkroomError.self) { try await Task<Void, any Error> { throw DarkroomError.unreadable("x") }.orGiveUp() }
    }

    // MARK: With real photos

    static let shoot = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../test_photos/shoot").standardized
    static let hasShoot = FileManager.default.fileExists(atPath: shoot.appending(path: "DSC09385.ARW").path)
    enum Raws { case fine, notThere, broken }

    /// A darkroom whose pictures come from a pretend Photos, and a list of what it asked for.
    func room(_ dir: URL, _ raws: Raws) throws -> (Darkroom, [Frame], Asked) {
        try CardTests().shelve("ACROS", in: dir)
        var room = CardTests().darkroom(dir); let asked = Asked(), inbox = dir.appending(path: "from-photos")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let pair = Versions([Part(.main, type: Self.heic, name: "DSC1.HIF"), Part(.alternate, type: Self.arw, name: "DSC1.ARW")])
        let frames = [9385, 9386].map { n in
            Frame(id: "\(n)/Jun 1 12.00.0\(n % 10)", raw: inbox.appending(path: "\(n).arw"), heif: inbox.appending(path: "\(n).heic"), capturedAt: Date(timeIntervalSince1970: Double(n)), versions: pair)
        }
        room.fetch = { frame, want in
            asked.add(want)
            let to = want == .picture ? frame.heif! : frame.raw!
            if FileManager.default.fileExists(atPath: to.path) { return }
            if want != .picture {
                if raws == .notThere { throw DarkroomError.unreadable("the cloud") }
                if raws == .broken { try Data("not a raw".utf8).write(to: to); return }
            }
            try FileManager.default.copyItem(at: Self.shoot.appending(path: "DSC0\(to.deletingPathExtension().lastPathComponent).\(want == .picture ? "HIF" : "ARW")"), to: to)
        }
        return (room, frames, asked)
    }
    final class Asked: Sendable {
        private let all = Mutex<[Darkroom.Want]>([])
        func add(_ want: Darkroom.Want) { all.withLock { $0.append(want) } }
        func count(_ want: Darkroom.Want) -> Int { all.withLock { all in all.count { $0 == want } } }
    }

    @Test(.enabled(if: hasShoot)) func aFilmStartsFromTheRawInPhotos() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (room, frames, asked) = try room(dir, .fine)
        _ = try await room.develop(Job(id: "a", frames: [frames[0]], steps: [.xpan]), quick: true)
        #expect(asked.count(.raw) == 0 && asked.count(.rawIfHere) == 0)          // no film, so 35 MB stay where they are
        try await room.getReady(Job(id: "a", frames: [frames[0]], steps: []))
        #expect(asked.count(.raw) == 0 && asked.count(.rawIfHere) == 1)          // just in case, but not from iCloud
        let one = try await room.develop(Job(id: "a", frames: [frames[0]], steps: [.look(.acros)]), quick: true)
        #expect(one.warnings.isEmpty && one.inexact == nil && asked.count(.raw) == 1)
        let both = try await room.develop(Job(id: "b", frames: frames, steps: [.stitch, .look(.acros)]), quick: true)
        #expect(!both.warnings.contains { $0.contains("not exact") })
    }
    /// In iCloud with no connection, or a file iOS can't read: the finished picture still gets its film look, and it's said.
    @Test(.enabled(if: hasShoot), arguments: [Raws.notThere, .broken]) func withoutTheRawTheFinishedPictureIsUsed(raws: Raws) async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (room, frames, _) = try room(dir, raws)
        let one = try await room.develop(Job(id: "a", frames: [frames[0]], steps: [.look(.acros)]), quick: true)
        #expect(one.warnings == ["Couldn't use the raw, so Acros is close, not exact."] && one.inexact == one.warnings[0])
        let both = try await room.develop(Job(id: "b", frames: frames, steps: [.stitch, .look(.acros)]), quick: true)
        #expect(both.warnings.contains("The raws couldn't be used, so Acros is close, not exact."))
        try? await room.getReady(Job(id: "c", frames: frames, steps: [.stitch]))
    }
    @Test(.enabled(if: hasShoot)) func anEditedOneNeverSaysItHasNoRaw() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        var (room, frames, asked) = try room(dir, .fine)
        frames[0].raw = nil; frames[0].versions = Versions([Part(.main, type: Self.heic, name: "DSC1-XPan.heic"), Part(.alternate, type: Self.arw, name: "DSC1-XPan.ARW")])
        let one = try await room.develop(Job(id: "a", frames: [frames[0]], steps: [.look(.acros)]), quick: true)
        #expect(one.warnings == ["This starts from the edited version, not the raw, so Acros is close, not exact."] && asked.count(.raw) == 0)
    }
}
