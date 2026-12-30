import CoreImage
import Foundation
import Synchronization
import Testing
@testable import HeyDarkroomCore

/// The tools, and what's made of the ones you asked for. No model is asked anything here: tests/edits.tsv does that.
@Suite struct ToolTests {
    let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
    static let samples = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "app/iOS/Samples")
    static let hasSamples = FileManager.default.fileExists(atPath: samples.appending(path: "Coast 1.jpg").path)          // they aren't in git
    var coast: Frame { Frame(id: "Coast 1", jpeg: Self.samples.appending(path: "Coast 1.jpg"), capturedAt: .now) }
    func job(_ steps: [Step]) -> Job { Job(id: "tools", frames: [coast], steps: steps.inOrder) }
    func room(_ dir: URL) -> Darkroom { Darkroom(transcriber: SpeechTests.Garble(), ledger: Ledger(file: dir.appending(path: "ledger.json")), work: dir.appending(path: "work"), shelf: FilmShelf(folder: dir.appending(path: "films"))) }
    /// Average light of a piece, given in shares from the top left.
    func color(_ image: CIImage, _ part: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> SIMD3<Float> {
        let e = image.extent, box = CGRect(x: e.minX + part.minX * e.width, y: e.minY + (1 - part.maxY) * e.height, width: part.width * e.width, height: part.height * e.height).integral.intersection(e)
        var px = [Float](repeating: 0, count: 4); let dot = image.cropped(to: box).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: box)])
        context.render(dot, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)); return .init(px[0], px[1], px[2])
    }
    func light(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }

    @Test func whatYouSayGoesOnTop() {
        var job = job([.xpan, .look(.velvia)])
        job.take([.step(.straighten), .step(.tune(Tweak(.light, .sky, -35))), .step(.crop(.square))])
        #expect(job.steps == [.straighten, .crop(.square), .tune(Tweak(.light, .sky, -35)), .look(.velvia)], "the film stays, the square takes the strip's place")
        job.take([.step(.tune(Tweak(.light, .sky, -35))), .step(.tune(Tweak(.warmth, .everything, 15))), .step(.look(.acros)), .keep(.keepTop)])
        #expect(job.tweaks == [Tweak(.light, .sky, -70), Tweak(.warmth, .everything, 15)] && job.film == .acros && job.placement == .keepTop)
        job.take([.step(.tune(Tweak(.light, .sky, 70))), .wholePhoto, .noFilm]); #expect(job.steps == [.straighten, .tune(Tweak(.warmth, .everything, 15))])
        job.take([.step(.turn(5)), .step(.turn(-5))]); #expect(!job.steps.contains { if case .turn = $0 { true } else { false } })
        let before = job; job.take([.cannot]); #expect(job == before); job.take([.startOver]); #expect(job.steps.isEmpty && job.placement == .automatic)
        var joined = Job(id: "j", frames: [], steps: [.stitch]); joined.take([.step(.look(.acros)), .startOver]); #expect(joined.steps == [.stitch]); joined.take([.step(.pickEyes)]); #expect(joined.steps == [.pickEyes])
        #expect(Tweak(.light, .sky, -90).amount == -90 && Tweak(.light, .sky, -190).amount == -100)
    }
    @Test func onlyPlainWordsSkipTheModel() {
        let p = NoteParser()
        #expect(p.wishes("XPan, keep the sky, Acros") == [.step(.xpan), .step(.look(.acros)), .keep(.keepTop)]); #expect(p.wishes("Velvia") == [.step(.look(.velvia))])
        for said in ["make the sky darker", "black and white with a dark sky", "straiten it and make the sky darker and make it square", "no XPan", "Acros, less sky", "Acros sky", "XPan, but a bit warmer", "last two XPan"] { #expect(p.wishes(said) == nil, "\(said)") }
    }
    @Test func onlyTheFilmYouNamed() {
        let dark = Wish.step(.tune(Tweak(.light, .greens, -35))), velvia = Wish.step(.look(.velvia)), kodachrome = Step.look(.kodachrome)
        #expect(PhoneEditReader.withFilm(nil, [dark, velvia]) == [dark]); #expect(PhoneEditReader.withFilm(kodachrome, [velvia, dark]) == [dark, .step(kodachrome)])
        #expect(PhoneEditReader.withFilm(.look(.velvia), [.noFilm]) == [.noFilm], "take the Velvia off"); #expect(PhoneEditReader.withFilm(nil, [velvia]) == [.cannot])
        #expect(NoteParser().parse("3X, more contrast").steps == [.look(.triX)])
        #expect(EditQuestion.wishes([.init(tool: .sixteenByNine, part: .everything, amount: .normal), .init(tool: .fullPhoto, part: .everything, amount: .normal)], degrees: 0) == [.step(.crop(.sixteenByNine))])
    }
    @Test func cropsKeepTheirShape() {
        let wide = CGSize(width: 7008, height: 4672), tall = CGSize(width: 4672, height: 7008)
        #expect(Crop.square.rect(in: wide, position: 0) == CGRect(x: 0, y: 0, width: 4672, height: 4672)); #expect(Crop.square.rect(in: wide, position: 1).maxX == 7008); #expect(Crop.square.rect(in: tall, position: 1).maxY == 7008)
        #expect(Crop.fourByFive.rect(in: wide, position: 0.5).size == CGSize(width: 5840, height: 4672)); #expect(Crop.fourByFive.rect(in: tall, position: 0.5).size == CGSize(width: 4672, height: 5840))
        for size in [wide, tall, CGSize(width: 12000, height: 3000)] { for crop in Crop.allCases { let r = crop.rect(in: size, position: 0.3); #expect(CGRect(origin: .zero, size: size).contains(r) && r.width > 100 && r.height > 100, "\(crop) \(size)") } }
        #expect(abs(Crop.sixteenByNine.rect(in: tall, position: 0).width / Crop.sixteenByNine.rect(in: tall, position: 0).height - 16.0 / 9) < 0.01); #expect(abs(Crop.nineBySixteen.rect(in: wide, position: 0).height / Crop.nineBySixteen.rect(in: wide, position: 0).width - 16.0 / 9) < 0.01)
    }
    @Test(.enabled(if: hasSamples)) func itFindsWhatsLevel() async throws {
        for (name, slope) in [("Coast 1", 1.4), ("Coast 3", 0)] {          // the sea in the first really slopes
            let photo = try PhotoFile.open(Self.samples.appending(path: name + ".jpg")), level = try #require(await Scene.tilt(of: photo, context: context), "\(name)")
            #expect(abs(abs(level) - slope) < 0.4, "\(name) \(level)")
            for turn in [-3.0, 3.0] { let back = try #require(await Scene.tilt(of: photo.turned(turn), context: context)); #expect(abs(back + turn - level) < 0.5, "\(name) turned \(turn), found \(back)") }
        }
        #expect(await Scene.tilt(of: CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 1200, height: 800)), context: context) == nil)
        let photo = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 600, height: 400)); #expect(photo.turned(90).extent.size == CGSize(width: 400, height: 600)); #expect(photo.turned(0).extent == photo.extent)
        #expect(color(photo.turned(7), CGRect(x: 0, y: 0, width: 0.03, height: 0.03)).x > 0.9, "no empty corners")
    }
    /// The filter on the lens: blue goes dark, and what isn't blue stays as it was.
    @Test func oneColorAtATime() throws {
        func patch(_ r: Double, _ g: Double, _ b: Double) -> CIImage { CIImage(color: CIColor(red: r, green: g, blue: b, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 200)) }
        let sky = patch(0.35, 0.55, 0.85), rock = patch(0.6, 0.6, 0.6), brick = patch(0.7, 0.3, 0.2), leaf = patch(0.3, 0.5, 0.2)
        for isLight in [false, true] {
            func change(_ image: CIImage, _ t: Tweak) throws -> Float { log2(light(color(try Tuning.apply([t], to: image, isLight: isLight, scene: Scene()))) / light(color(image))) }
            let blue = Tweak(.light, .blues, -70); #expect(try change(sky, blue) < -1.2); for other in [rock, brick, leaf] { #expect(abs(try change(other, blue)) < 0.05) }
            #expect(try change(leaf, Tweak(.light, .greens, 70)) > 0.6 && abs(change(brick, Tweak(.light, .greens, 70))) < 0.1); #expect(try change(brick, Tweak(.light, .reds, 35)) > 0.3 && abs(change(sky, Tweak(.light, .reds, 35))) < 0.05)
            #expect(try change(rock, Tweak(.light, .everything, 35)) > 0.25 && change(rock, Tweak(.light, .everything, -35)) < -0.25); #expect(abs(try change(rock, Tweak(.light, .sky, -70))) < 0.01, "no sky, nothing to darken")
        }
        let warm = color(try Tuning.apply([Tweak(.warmth, .everything, 35)], to: rock, isLight: false, scene: Scene())), pale = color(try Tuning.apply([Tweak(.color, .everything, -100)], to: brick, isLight: false, scene: Scene()))
        #expect(warm.x > warm.z * 1.2 && abs(light(warm) - light(color(rock))) < 0.01); #expect(abs(pale.x - pale.z) < 0.01, "no color left")
        let white = patch(1, 1, 1); #expect(light(color(try Tuning.apply([Tweak(.light, .everything, 70)], to: white, isLight: false, scene: Scene()))) < 1.01)
    }
    /// The sentence that started it, small as on screen and at full size as saved.
    @Test(.enabled(if: hasSamples)) func straightDarkSkySquare() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = room(dir), steps: [Step] = [.straighten, .crop(.square), .tune(Tweak(.light, .sky, -35))]
        let quick = try await room.develop(job(steps), quick: true), full = try await room.develop(job(steps), position: quick.strip?.position), plain = try await room.develop(job([.crop(.square)]), position: quick.strip?.position, quick: true)
        #expect(quick.warnings.isEmpty, "\(quick.warnings)"); #expect(full.after.lastPathComponent == "Coast 1-Straight-Square-Tuned.heic")
        let a = try PhotoFile.open(quick.after), b = try PhotoFile.open(full.after), c = try PhotoFile.open(plain.after), top = CGRect(x: 0.05, y: 0.02, width: 0.9, height: 0.3), sea = CGRect(x: 0.05, y: 0.75, width: 0.9, height: 0.2)
        #expect(a.extent.width == a.extent.height && b.extent.width == b.extent.height)
        for part in [top, sea] { let d = color(a, part) - color(b, part); #expect(max(abs(d.x), abs(d.y), abs(d.z)) < 0.01, "what you see is what you save: \(d)") }
        #expect(light(color(a, top)) < 0.75 * light(color(c, top))); #expect(abs(light(color(a, sea)) / light(color(c, sea)) - 1) < 0.08, "the sea stays")
        // More of the same must not be taken for the one before, and what we made is known as ours.
        let more = try await room.develop(job([.straighten, .crop(.square), .tune(Tweak(.light, .sky, -70))]), quick: true); #expect(more.after != quick.after && more.full != quick.full)
        #expect(Versions.Part(.main, type: "public.heic", name: "DSC1-Straight-Square-Tuned.heic").isOurs)
    }
    /// "Turn it a bit so the eyes line up": what's level is measured, never guessed, and a turn by hand doesn't spoil it.
    @Test func turnsAsYouMeanIt() {
        func lines(_ list: [(EditQuestion.Tool, EditQuestion.Part, EditQuestion.Amount)], _ degrees: Int = 0) -> [Wish] { EditQuestion.wishes(list.map { .init(tool: $0.0, part: $0.1, amount: $0.2) }, degrees: degrees) }
        #expect(lines([(.turnRight, .everything, .aLittle), (.straighten, .eyes, .normal)]) == [.step(.levelEyes)]); #expect(lines([(.straighten, .everything, .normal)]) == [.step(.straighten)])
        #expect(lines([(.turnLeft, .everything, .aLittle)]) == [.step(.turn(-2))]); #expect(lines([(.turnRight, .everything, .normal)]) == [.step(.turn(90))]); #expect(lines([(.turnLeft, .everything, .aLittle)], 5) == [.step(.turn(-5))])
        #expect(lines([(.xpan, .everything, .normal), (.keep, .eyes, .normal)]) == [.step(.xpan), .keep(.eyes)])
        var one = job([.turn(92), .xpan]); one.take([.step(.straighten)]); #expect(one.steps == [.straighten, .turn(90), .xpan], "still on its side, but no longer crooked")
        one.take([.step(.levelEyes)]); #expect(one.steps == [.levelEyes, .xpan], "eyes know which way is up")
        one.take([.step(.closer(.eyes, 35)), .step(.closer(.eyes, 35)), .step(.mirror)]); #expect(one.steps == [.levelEyes, .mirror, .closer(.eyes, 70), .xpan]); one.take([.wholePhoto, .step(.mirror)]); #expect(one.steps == [.levelEyes])
    }
    /// The Face Research Lab London Set, by Lisa DeBruine and Benedict Jones (CC BY 4.0, doi.org/10.6084/m9.figshare.5047666). Not in git, so elsewhere this is skipped.
    static let faces = ((try? FileManager.default.contentsOfDirectory(at: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../test_photos/eyes_samples/london/neutral_front").standardizedFileURL, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "jpg" }.sorted { $0.path < $1.path }
    @Test(.enabled(if: !faces.isEmpty)) func levelsTheEyes() async throws {
        var worst = 0.0, sum = 0.0, count = 0
        for file in Self.faces.enumerated().filter({ $0.offset % 12 == 0 }).map(\.element) {
            let photo = try PhotoFile.open(file)
            func tilt(_ image: CIImage) async throws -> Double { try #require(await Scene.eyeTilt(of: image, context: context), "\(file.lastPathComponent)") }
            for turn in [-20.0, -8, -3, 3, 8, 93, 178, -90] {
                let crooked = photo.turned(turn), left = try await tilt(crooked.turned(tilt(crooked)))
                worst = max(worst, abs(left)); sum += abs(left); count += 1; if abs(left) > 1 { print("EYES \(file.lastPathComponent) turned \(turn): \(left) left") }
            }
        }
        print("EYES: \(count) photos, off by \(sum / Double(count)) degrees on average, \(worst) at worst"); #expect(worst < 1.5 && sum / Double(count) < 0.5)
    }
    /// A close-up with the forehead and chin cut off, also lying on its side, already turned by hand and made into a strip.
    @Test(.enabled(if: !faces.isEmpty)) func levelsACloseUp() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }; try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, file) in Self.faces.enumerated().filter({ $0.offset % 17 == 3 }) {
            let photo = try PhotoFile.open(file), e = photo.extent, own = try #require(await Scene.eyeTilt(of: photo, context: context)), f = try #require(await Scene.faces(in: photo, context: context).first)
            let l = CGPoint(x: e.minX + f.left.x * e.width, y: e.minY + f.left.y * e.height), r = CGPoint(x: e.minX + f.right.x * e.width, y: e.minY + f.right.y * e.height), d = hypot(l.x - r.x, l.y - r.y), tight = photo.cropped(to: CGRect(x: (l.x + r.x) / 2 - d, y: (l.y + r.y) / 2 - 1.35 * d, width: 2 * d, height: 1.9 * d).integral)
            for (way, turn) in [(CGImagePropertyOrientation.up, 0.0), (.right, -90), (.left, 90)] {
                let shot = tight.oriented(way), jpeg = dir.appending(path: "\(i)-\(turn).jpg"); try context.writeJPEGRepresentation(of: shot, to: jpeg, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                let found = try #require(await Scene.eyeTilt(of: shot, context: context), "\(file.lastPathComponent) \(turn)"); #expect(abs(found - own - turn) < 4, "\(file.lastPathComponent) \(turn): \(found), not \(own + turn)")
                var one = Job(id: "c\(i)\(turn)", frames: [Frame(id: "c\(i)\(turn)", jpeg: jpeg, capturedAt: .now)], steps: [.straighten, .turn(90), .xpan]); one.take([.step(.levelEyes)])
                let made = try await room(dir).develop(one, quick: true); #expect(made.warnings.isEmpty, "\(made.warnings)")
            }
        }
        // Lying on its side costs no more of the picture than standing up.
        let wide = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 900, height: 600)), a = wide.turned(5).extent, b = wide.turned(95).extent; #expect(abs(a.width * a.height / (b.width * b.height) - 1) < 0.02, "\(a) \(b)")
    }
    @Test(.enabled(if: !faces.isEmpty)) func goesInOnTheEyes() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = room(dir), frame = Frame(id: "face", jpeg: Self.faces[0], capturedAt: .now); func job(_ steps: [Step], _ keep: Placement = .automatic) -> Job { Job(id: "f", frames: [frame], steps: steps.inOrder, placement: keep) }
        func eyes(_ made: Developed) async throws -> CGPoint { let f = try #require(await Scene.faces(in: PhotoFile.open(made.after), context: context).first); return CGPoint(x: (f.left.x + f.right.x) / 2, y: (f.left.y + f.right.y) / 2) }
        let square = try await room.develop(job([.crop(.square)], .eyes), quick: true); #expect(abs(try await eyes(square).y - 0.5) < 0.05, "in the middle"); #expect(square.warnings.isEmpty)
        let close = try await room.develop(job([.closer(.eyes, 25)]), quick: true), full = try await room.develop(job([.closer(.eyes, 25)])), at = try await eyes(close), big = try await eyes(full)
        // So close that no whole face is left to find, and still the strip knows where the eyes are.
        let strip = try await room.develop(job([.levelEyes, .closer(.eyes, 70), .xpan]), quick: true); #expect(strip.warnings.isEmpty && abs((strip.strip?.position ?? 9) - 0.5) < 0.1, "\(strip.warnings) \(strip.strip?.position ?? 9)")
        #expect(abs(at.x - 0.5) < 0.06 && abs(at.y - 0.5) < 0.06, "\(at)"); #expect(abs(at.x - big.x) < 0.01 && abs(at.y - big.y) < 0.01, "what you see is what you save")
        // Only the eyes get brighter, and only what's behind the person gets darker.
        let plain = try PhotoFile.open(Self.faces[0]), found = try #require(await Scene.faces(in: plain, context: context).first), chin = CGRect(x: found.box.midX - 0.03, y: 1 - found.box.minY - 0.04, width: 0.06, height: 0.03), eye = CGRect(x: found.left.x - 0.01, y: 1 - found.left.y - 0.01, width: 0.02, height: 0.02), wall = CGRect(x: 0.01, y: 0.02, width: 0.05, height: 0.05)
        func change(_ made: Developed, _ part: CGRect) throws -> Float { log2(light(color(try PhotoFile.open(made.after), part)) / light(color(plain, part))) }
        let bright = try await room.develop(job([.tune(Tweak(.light, .eyes, 35))]), quick: true); #expect(try change(bright, eye) > 0.3 && abs(change(bright, chin)) < 0.03 && abs(change(bright, wall)) < 0.03)
        let behind = try await room.develop(job([.tune(Tweak(.light, .background, -35))]), quick: true); #expect(try change(behind, wall) < -0.3 && abs(change(behind, chin)) < 0.05)
        let face = try await room.develop(job([.tune(Tweak(.light, .face, 35))]), quick: true); #expect(try change(face, chin) > 0.1 && abs(change(face, wall)) < 0.03)
    }
    @Test func withoutASkyItSaysSo() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let wall = CIImage(color: CIColor(red: 0.9, green: 0.9, blue: 0.92)).cropped(to: CGRect(x: 0, y: 0, width: 900, height: 600)), file = dir.appending(path: "wall.jpg"); try context.writeJPEGRepresentation(of: wall, to: file, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let made = try await room(dir).develop(Job(id: "w", frames: [Frame(id: "wall", jpeg: file, capturedAt: .now)], steps: [.straighten, .tune(Tweak(.light, .sky, -70)), .tune(Tweak(.light, .people, 35))]), quick: true)
        #expect(made.warnings.count == 3 && made.missed == made.warnings && Set(made.idle) == Set(made.job.steps), "\(made.warnings)"); let none = try await room(dir).develop(Job(id: "x", frames: [Frame(id: "wall", jpeg: file, capturedAt: .now)], steps: [.levelEyes, .closer(.face, 35), .xpan], placement: .eyes), quick: true); #expect(none.warnings.count == 3 && !none.isUntouched, "\(none.warnings)"); #expect(none.idle == [.levelEyes, .closer(.face, 35)] && none.missed.count == 2, "the strip was cut all the same")
        let d = color(try PhotoFile.open(made.after)) - color(try PhotoFile.open(file)); #expect(abs(d.y) < 0.01, "and leaves it alone")
    }
    /// The log says what you asked, who understood it and what came of it, but not which photo it was, nor why a company said no.
    @Test func theLogTellsWhatHappened() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); let file = dir.appending(path: "Our secret.jpg"), events = Said(); var room = room(dir); room.onEvent = { events.add($0) }
        try context.writeJPEGRepresentation(of: CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 900, height: 600)), to: file, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        var job = Job(id: "Our secret", frames: [Frame(id: "Our secret", jpeg: file, capturedAt: .now)], steps: []); job.take(try await room.wishes(["Expand", "XPan"])); job.take([.step(.levelEyes), .step(.turn(-4))])
        _ = try await room.develop(job, quick: true); let log = events.all
        #expect(log.count == 3 && log[0] == "you said “Expand” or “XPan” (prompt \(EditQuestion.tag))" && log[1].hasPrefix("plain words"), "\(log)")
        for part in ["shown [", "Eyes level, Turned -4, XPan", "from picture", "no faces", "warning: Couldn't find any eyes", "crop at "] { #expect(log[2].contains(part), "\(part): \(log[2])") }
        #expect(!log.joined().contains("secret") && !log.joined().contains("/"), "\(log)")
        // A join names the photo that's blurry, or where the focus moved.
        let four = Job(id: "j", frames: ["DSC09001", "DSC09002", "Jun 1 12.00.05", "Jun 1 12.00.052"].map { Frame(id: "1/\($0)", jpeg: dir.appending(path: "\($0).jpg"), capturedAt: .now) }, steps: [.stitch])
        for (i, frame) in four.frames.enumerated() { #expect(four.unnamed("\(ShotCheck.short(frame.name)) is blurry. Try 1/250 at 135 mm.") == "photo \(i + 1) is blurry. Try 1/250 at 135 mm.") }
        #expect(four.unnamed("The focus moved at 09002. \(four.frames[2].id) \(four.frames[0].name)") == "The focus moved at photo 2. photo 3 photo 1"); #expect(four.unnamed("Something moved. Zoom in.") == "Something moved. Zoom in.")
        #expect(Darkroom.kind(of: ReaderTrouble.refused("Gemini", "your key abc")) == "refused" && Darkroom.kind(of: ReaderTrouble.offline("Gemini")) == "offline")
        #expect(try PhotoEditor.read(#"{"tools":[{"tool":"straighten","part":"eyes","amount":"normal","degrees":0},{"tool":"turnLeft","part":"everything","amount":"aLittle","degrees":3}]}"#).tools.map(\.short) == ["straighten eyes 35", "turnLeft everything 15 3 degrees"])
    }
    /// Gemini gets the words and the list of tools, nothing about the photo, and is told not to keep it.
    @Test func geminiGetsOnlyWords() throws {
        let sent = try #require(try PhotoEditor.request(["darker sky"], Talk(), nil, before: nil, from: GeminiReader(model: "m", key: "k")).httpBody), body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(Set(body.keys) == ["model", "store", "system_instruction", "input", "response_format"] && body["store"] as? Bool == false); #expect(body["input"] as? [[String: String]] == [["type": "text", "text": "They said: “darker sky”"]])
        #expect(try PhotoEditor.wishes(PhotoEditor.read(#"{"tools":[{"tool":"darker","part":"sky","amount":"aLot","degrees":0},{"tool":"turnLeft","part":"everything","amount":"normal","degrees":5},{"tool":"square","part":"everything","amount":"normal","degrees":0}]}"#), about: nil) == [.step(.tune(Tweak(.light, .sky, -70))), .step(.turn(-5)), .step(.crop(.square))])
        #expect(throws: ReaderTrouble.noAnswer("Gemini")) { _ = try PhotoEditor.read(#"{"tools":[{"tool":"delete","part":"sky","amount":"aLot","degrees":0}]}"#) }
        #expect(Set(EditQuestion.Part.allCases.map(\.rawValue)).isSubset(of: PhotoEditor.parts) && Set(PhotoEditor.parts).isSuperset(of: ["thing", "around"]))
        for tool in EditQuestion.Tool.allCases where tool != .cannot { #expect(EditQuestion.wishes([.init(tool: tool, part: .everything, amount: .normal)], degrees: 3) != [.cannot], "\(tool)") }
    }
    @Test func whatBothEnginesHeard() async throws {
        let dir = CardTests().scratch(), room = room(dir)
        #expect(try await room.wishes(["Valvia.", "Velvia"]) == [.step(.look(.velvia))]); #expect(try await room.wishes(["", " "]).isEmpty)
        #expect(EditQuestion.words(["a", "b"]) == "They said: “a”\nOr it may have been: “b”"); #expect(EditQuestion.vocabulary.count <= 100)
    }
    /// 24 spoken requests, each in a quiet room, on a street and in wind: never cut off, and rarely kept waiting.
    @Test func itNeverCutsYouOff() throws {
        let lines = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "pauses.tsv"), encoding: .utf8).split(separator: "\n").dropFirst(); var slow = 0
        for line in lines {
            let part = line.split(separator: "\t"), end = try #require(Double(part[1])); var pause = Pause(), at = 0.0
            for (i, level) in part[2].split(separator: " ").enumerated() { at = Double(i) * 0.05; if pause.hears(Double(level)!, at: at) { break } }
            #expect(at - end > 1, "\(part[0]) cut off at \(at), still talking until \(end)"); if at - end > 2.4 { slow += 1 }
        }
        #expect(lines.count == 72 && slow <= 3, "\(slow) kept waiting")
    }
    /// Loudness every 50 ms, as the microphone gives it.
    @Test func itKnowsWhenYoureDone() {
        func stops(_ level: (Double) -> Double) -> (at: Double, spoke: Bool) { var pause = Pause(), t = 0.0; while !pause.hears(level(t), at: t), t < 60 { t += 0.05 }; return (t, pause.spoke) }
        // A quiet room, a windy street, and gusts. The first readings are often nonsense: the microphone is still waking up.
        for (room, gust) in [(-60.0, 0.0), (-38, 0), (-40, 7)] { let level = { (t: Double) in t < 0.2 ? -160 : room + gust * sin(t * 5) * cos(t * 17) }
            let one = stops { $0 > 1 && $0 < 3 ? -16 + 6 * sin($0 * 31) : level($0) }; #expect(one.spoke && abs(one.at - 4.8) < 0.4, "\(room), \(gust): \(one)")
            let early = stops { $0 < 1 ? -16 + 6 * sin($0 * 31) : level($0) }; #expect(early.spoke && abs(early.at - 2.8) < 0.4, "talking already: \(early)")
            let nobody = stops(level); #expect(!nobody.spoke && nobody.at < 8.2, "\(room), \(gust): \(nobody)")
        }
        for room in [-60.0, -38] {
            let one = stops { $0 > 1 && $0 < 3 ? -18 : room + sin($0 * 9) * 2 }; #expect(one.spoke && abs(one.at - 4.8) < 0.3, "\(room): \(one)")
            let breath = stops { ($0 > 1 && $0 < 2) || ($0 > 3 && $0 < 4) ? -18 : room }; #expect(breath.spoke && abs(breath.at - 5.8) < 0.3, "a breath isn't the end: \(breath)")
            let nobody = stops { _ in room }; #expect(!nobody.spoke && abs(nobody.at - 8) < 0.2); let knock = stops { abs($0 - 1) < 0.03 ? -10 : room }; #expect(!knock.spoke)
        }
        let rambling = stops { _ in -15 + 0.0 }; #expect(rambling.at < 21)
    }
}

/// Keeps what the log was told.
final class Said: Sendable {
    private let lines = Mutex<[String]>([])
    var all: [String] { lines.withLock { $0 } }
    func add(_ line: String) { lines.withLock { $0.append(line) } }
}
