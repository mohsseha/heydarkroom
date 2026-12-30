import CoreImage
import Foundation
import Testing
@testable import HeyDarkroomCore

/// JPG or RAW: what you choose is what you see, what a film goes on, and what gets saved. In this shoot the camera's own pictures
/// are black and white and the raws are in colour, so the colour tells which of the two was really used.
@Suite struct StartTests {
    let context = CIContext(options: [.cacheIntermediates: false])
    /// How far red, green and blue are apart on average: about 0 for a black and white picture, and 3 or more here for one in colour.
    func colour(_ url: URL) throws -> Double {
        let image = try #require(CIImage(contentsOf: url)), scale = 64 / max(image.extent.width, image.extent.height), small = image.transformed(by: .init(scaleX: scale, y: scale))
        let w = Int(small.extent.width), h = Int(small.extent.height); var px = [UInt8](repeating: 0, count: w * h * 4)
        context.render(small, toBitmap: &px, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return stride(from: 0, to: px.count, by: 4).reduce(0.0) { $0 + Double(max(px[$1], px[$1 + 1], px[$1 + 2])) - Double(min(px[$1], px[$1 + 1], px[$1 + 2])) } / Double(w * h)
    }
    func job(_ frames: [Frame], _ steps: [Step], _ start: Job.Start?, id: String = "a") -> Job { var job = Job(id: id, frames: frames, steps: steps); job.start = start; return job }
    /// Reala Ace, with a table that changes nothing. (Acros would make everything grey.)
    func room(_ dir: URL, _ raws: VersionsTests.Raws = .fine) throws -> (Darkroom, [Frame], VersionsTests.Asked) { try CardTests().shelve("REALA-ACE", in: dir); return try VersionsTests().room(dir, raws) }

    @Test(.enabled(if: VersionsTests.hasShoot)) func whatYouChooseIsWhatYouGet() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (room, frames, asked) = try room(dir), one = [frames[0]]
        #expect(room.films.contains(.realaAce))
        let film = [Step.look(.realaAce)]
        let grey = try await room.develop(job(one, film, .picture), quick: true)
        try await room.getReady(job(one, [], .picture))
        #expect(asked.count(.raw) == 0 && asked.count(.rawIfHere) == 0 && grey.warnings.isEmpty)          // you chose it, so nothing to fetch and nothing to explain
        let auto = try await room.develop(job(one, film, nil), quick: true), raw = try await room.develop(job(one, film, .raw), quick: true)
        #expect(!grey.isFromRaw && auto.isFromRaw && raw.isFromRaw && auto.after == raw.after && grey.after != raw.after)
        // An ordinary pair has the same shape, so Gemini may check its work, also when that started from the raw.
        let first = try await room.glance(at: #require(one[0].heif ?? one[0].jpeg), of: one[0]), checked = try await room.glance(at: raw.after, raw); #expect(!checked.showsMore(than: first))
        #expect(grey.after.lastPathComponent == raw.after.lastPathComponent)          // the name it's saved under says what was done
        let colours = try [grey, raw].map { try colour($0.after) }
        #expect(colours[0] < 1 && colours[1] > 2, "\(colours)")

        // As shot, and an XPan strip: both the strip and the whole picture you move it over.
        let shot = try await room.develop(job(one, [], .raw), quick: true), wide = try await room.develop(job(one, [.xpan], .raw), quick: true), plain = try await room.develop(job(one, [.xpan], nil), quick: true)
        #expect(shot.isFromRaw && shot.after.lastPathComponent.contains("-RAW-quick") && wide.isFromRaw && !plain.isFromRaw && wide.after != plain.after)
        let more = try [shot.after, wide.after, wide.full, plain.after, plain.full].map { try colour($0) }
        #expect(more[0] > 2 && more[1] > 2 && more[2] > 2 && more[3] < 1 && more[4] < 1, "\(more)")
    }
    /// What goes into Photos is made again at full size.
    @Test(.enabled(if: VersionsTests.hasShoot)) func theSavedOneIsFromTheRawToo() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (room, frames, _) = try room(dir), made = try await room.develop(job([frames[0]], [], .raw))
        #expect(try CardTests().size(made.after).compactMap(\.self).max()! > 6900)
        let names = try await room.accept(made, saver: CardTests.Saver(folder: dir.appending(path: "saved")))
        #expect(names.count == 1 && names[0].hasSuffix("-RAW.heic"))
        #expect(try colour(dir.appending(path: "saved").appending(path: names[0])) > 2)
    }
    /// A join as shot and one for a film are made from the same raws, opened in different ways. Neither may be taken for the other.
    @Test(.enabled(if: VersionsTests.hasShoot)) func aJoinFollowsTheChoice() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (room, frames, _) = try room(dir), film = [Step.stitch, .look(.realaAce)]
        let shot = try await room.develop(job(frames, [.stitch], .raw), quick: true), after = try await room.develop(job(frames, film, .raw), quick: true)
        let fresh = try await room.develop(job(frames, film, .raw, id: "b"), quick: true), grey = try await room.develop(job(frames, [.stitch], .picture), quick: true)
        #expect(shot.isFromRaw && after.isFromRaw && !grey.isFromRaw && shot.after != grey.after)
        let c = try [shot, after, fresh, grey].map { try colour($0.after) }
        #expect(c[0] > 2 && c[1] > 2 && abs(c[1] - c[2]) < 0.1 && c[3] < 1, "\(c)")
    }
    /// You asked for the raw. Getting the JPG instead without a word would be worse than nothing.
    @Test(.enabled(if: VersionsTests.hasShoot)) func aRawYouAskedForIsNeverQuietlyReplaced() async throws {
        for (raws, error) in [(VersionsTests.Raws.notThere, DarkroomError.rawAway), (.broken, .badRaw)] {
            let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
            let (room, frames, _) = try room(dir, raws)
            for steps in [[], [Step.xpan], [.look(.realaAce)]] { await #expect(throws: error) { try await room.develop(job([frames[0]], steps, .raw), quick: true) } }
            await #expect(throws: error) { try await room.develop(job(frames, [.stitch, .look(.realaAce)], .raw), quick: true) }
            let auto = try await room.develop(job([frames[0]], [.look(.realaAce)], nil), quick: true)          // left to the app, the finished picture will do, and it's said
            #expect(!auto.isFromRaw && auto.inexact != nil)
        }
    }
    /// You saw the JPG's version because the raw couldn't be had. It arrives before you save: too late, you've already chosen what you saw.
    @Test(.enabled(if: VersionsTests.hasShoot)) func aRawThatArrivesLateChangesNothing() async throws {
        let dir = CardTests().scratch(), later = CardTests().scratch(); defer { for one in [dir, later] { try? FileManager.default.removeItem(at: one) } }
        let film = [Step.look(.realaAce)], (away, few, _) = try room(dir, .notThere), seen = try await away.develop(job([few[0]], film, nil), quick: true)
        #expect(!seen.isFromRaw && seen.asSeen.start == .picture)
        let (here, frames, asked) = try room(later); var now = seen.asSeen; now.frames = [frames[0]]
        let saved = try await here.develop(now, quick: true); #expect(!saved.isFromRaw && asked.count(.raw) == 0)
        #expect(try await here.develop(job([frames[0]], film, nil), quick: true).asSeen.start == .raw)
    }
    /// Another of the best three, or a photo with the same name: each has its own files, or you'd see one and save the other.
    @Test(.enabled(if: VersionsTests.hasShoot)) func twoPhotosNeverShareAFile() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (room, frames, _) = try room(dir), first = frames[0], twin = Frame(id: "other/\(first.name)", heif: frames[1].heif, jpeg: frames[1].jpeg, capturedAt: frames[1].capturedAt)
        let ask = job([first, twin], [.pickEyes, .xpan, .look(.realaAce)], .picture); var made: [Developed] = []
        for frame in ask.frames { made.append(try await room.develop(ask, position: 0.5, using: frame, quick: true)) }
        #expect(made[0].full != made[1].full && made[0].after != made[1].after && made[0].after.lastPathComponent == made[1].after.lastPathComponent)
        #expect(try Data(contentsOf: made[0].full) != Data(contentsOf: made[1].full))
    }
    /// An edited or cropped one: only when you say so. A raw that isn't a Sony's gets its look the way a finished picture does.
    @Test(.enabled(if: VersionsTests.hasShoot)) func theRawBehindAnEditIsThereWhenYouWantIt() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        var (room, frames, _) = try room(dir)
        frames[0].versions = Versions([.init(.main, type: "public.heic", name: "DSC1-XPan.heic"), .init(.alternate, type: "com.sony.arw-raw-image", name: "DSC1-XPan.ARW")])
        let auto = try await room.develop(job([frames[0]], [.look(.realaAce)], nil), quick: true), raw = try await room.develop(job([frames[0]], [.look(.realaAce)], .raw), quick: true)
        #expect(!auto.isFromRaw && raw.isFromRaw && raw.inexact == nil)
    }
    static let dng = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../test_photos/public_samples/proraw/IMG_1361.DNG").standardized
    @Test(.enabled(if: VersionsTests.hasShoot && FileManager.default.fileExists(atPath: dng.path))) func anIPhoneRawWorksToo() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let (room, frames, _) = try room(dir); var frame = frames[0]; frame.raw = dir.appending(path: "phone.dng"); try FileManager.default.copyItem(at: Self.dng, to: frame.raw!)          // with a black and white picture, to tell them apart
        frame.versions = Versions([.init(.main, type: "com.adobe.raw-image", name: "IMG_1.DNG"), .init(.edited, type: "public.heic", name: "FullSizeRender.heic")])
        let shot = try await room.develop(job([frame], [], .raw), quick: true), film = try await room.develop(job([frame], [.look(.realaAce)], .raw), quick: true), auto = try await room.develop(job([frame], [.look(.realaAce)], nil), quick: true)
        #expect(shot.isFromRaw && film.isFromRaw && film.inexact != nil && !auto.isFromRaw)
        let c = try [shot, film, auto].map { try colour($0.after) }; #expect(c[0] > 2 && c[1] > 2 && c[2] < 1, "\(c)")
    }
}
