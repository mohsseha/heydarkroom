import CoreImage
import Foundation
import ImageIO
import Testing
import Vision
@testable import HeyDarkroomCore

/// "Show it": what leaves the phone, and whether what the model points at is found again.
@Suite struct GlanceTests {
    let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
    /// Gray, with a red square a third of the way in from the left and near the top, and a green one bottom right. It knows when and where it was taken.
    static let red = CGRect(x: 0.27, y: 0.62, width: 0.09, height: 0.12)          // from the bottom left
    func photo(_ dir: URL) throws -> Frame {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); let w = 1800.0, h = 1200.0, file = dir.appending(path: "Our secret.heic")
        func patch(_ r: CGRect, _ c: CIColor) -> CIImage { CIImage(color: c).cropped(to: CGRect(x: r.minX * w, y: r.minY * h, width: r.width * w, height: r.height * h)) }
        let page = patch(Self.red, CIColor(red: 0.9, green: 0.05, blue: 0.05)).composited(over: patch(CGRect(x: 0.8, y: 0.1, width: 0.1, height: 0.1), CIColor(red: 0.05, green: 0.7, blue: 0.05))).composited(over: patch(.unit, CIColor(red: 0.5, green: 0.5, blue: 0.5)))
        try PhotoFile.write(page, to: file, metadata: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:24 10:00:00", kCGImagePropertyExifLensModel: "Our lens"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.0, kCGImagePropertyGPSLatitudeRef: "S", kCGImagePropertyGPSLongitude: 20.0, kCGImagePropertyGPSLongitudeRef: "E"], kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Our camera"]], context: context)
        return Frame(id: "Our secret", heif: file, capturedAt: .now)
    }
    /// The box around one color, as a model would give it: from the top left, down first, in thousandths. Nil when it isn't there.
    func box(_ image: CIImage, isRed: Bool = true) -> [Double]? {
        let e = image.extent.integral, w = Int(e.width), h = Int(e.height); var px = [UInt8](repeating: 0, count: w * h * 4), x = (w, -1), y = (h, -1)
        context.render(image, toBitmap: &px, rowBytes: w * 4, bounds: e, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        for r in 0..<h { for c in 0..<w { let i = (r * w + c) * 4, on = Int(px[i + (isRed ? 0 : 1)]), off = Int(px[i + (isRed ? 1 : 0)]); if on - off > 70 { x = (min(x.0, c), max(x.1, c)); y = (min(y.0, r), max(y.1, r)) } } }
        return x.1 < 0 ? nil : [Double(y.0) / Double(h), Double(x.0) / Double(w), Double(y.1 + 1) / Double(h), Double(x.1 + 1) / Double(w)].map { ($0 * 1000).rounded() }
    }
    func room(_ dir: URL) -> Darkroom { ToolTests().room(dir) }
    /// The camera held upright: the file lies on its side and says so.
    @Test(arguments: [6, 8, 3]) func pointsRightWhenTheCameraWasTurned(_ tag: Int) async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = room(dir), upright = try PhotoFile.open(photo(dir).heif!), back = [6: 8, 8: 6, 3: 3][tag]!, lying = upright.oriented(forExifOrientation: Int32(back)), file = dir.appending(path: "turned.jpg")
        let out = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil)), pixels = try #require(context.createCGImage(lying, from: lying.extent))
        CGImageDestinationAddImage(out, pixels, [kCGImagePropertyOrientation: tag] as CFDictionary); #expect(CGImageDestinationFinalize(out)); #expect((pixels.width > pixels.height) == (tag == 3), "the file itself lies on its side")
        let frame = Frame(id: "turned", jpeg: file, capturedAt: .now), glance = try await room.glance(at: file), seen = try #require(CIImage(data: glance.jpeg)); #expect(seen.extent.width > seen.extent.height)
        let there = try #require(box(seen)), spot = try #require(glance.spot(there, "red square")); #expect(abs(spot.box.midX - Self.red.midX) < 0.012 && abs(spot.box.midY - Self.red.midY) < 0.012, "\(spot)")
        let close = try await room.develop(Job(id: "t", frames: [frame], steps: [.closeOn(spot, 70)]), quick: true), at = try #require(try box(PhotoFile.open(close.after))); #expect(abs((at[1] + at[3]) / 2 - 500) < 60 && abs((at[0] + at[2]) / 2 - 500) < 60, "\(at)")
    }

    /// Whatever has been done to it, a thing pointed at on screen is the same thing in the photo as it was taken.
    @Test(arguments: [[], [.turn(12)], [.turn(-97)], [.mirror], [.turn(8), .mirror, .closer(.everything, 20)], [.turn(90), .mirror, .xpan], [.crop(.square)], [.turn(-6), .closer(.everything, 15), .crop(.fourByFive), .tune(Tweak(.light, .everything, 15))]] as [[Step]])
    func pointsAtTheSameThing(_ steps: [Step]) async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = room(dir), frame = try photo(dir); var job = Job(id: "g", frames: [frame], steps: steps.inOrder)
        let made = steps.isEmpty ? nil : try await room.develop(job, quick: true)
        // Also when you've moved the crop since it was made.
        for position in made?.strip == nil ? [nil] : [nil, 0.2, 0.35] {
            let glance = try await room.glance(at: made?.after ?? frame.heif!, made, position: position), seen = try #require(CIImage(data: glance.jpeg))
            guard let there = box(seen) else { continue }
            let spot = try #require(glance.spot(there, "the red square in the corner")); #expect(spot.name == "red square")
            #expect(abs(spot.box.midX - Self.red.midX) < 0.012 && abs(spot.box.midY - Self.red.midY) < 0.012, "\(steps) at \(position ?? -1): \(spot)")
            // And going in on it puts it in the middle, whatever was done before.
            job.take([.step(.closeOn(spot, 70))]); let close = try await room.develop(job, quick: true), at = try #require(try box(PhotoFile.open(close.after)))
            #expect(abs((at[1] + at[3]) / 2 - 500) < 60 && abs((at[0] + at[2]) / 2 - 500) < 60 && max(at[2] - at[0], at[3] - at[1]) > 290, "\(steps): \(at)"); #expect(close.warnings.isEmpty, "\(close.warnings)")
            job.steps = steps.inOrder
        }
    }
    /// It saw the camera's picture, and a film starts from the raw: both have to be about the same spot.
    @Test(.enabled(if: FilmChangeTests.ready), arguments: [9394, 9388, 9366]) func theRawIsCutInTheSamePlace(_ number: Int) async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = room(dir), frame = try #require(FilmChangeTests().frames([number]).first), spot = Spot(CGRect(x: 0.62, y: 0.3, width: 0.12, height: 0.15), "spot")
        func cut(_ start: Job.Start, _ aside: Double = 0) async throws -> (image: CGImage, isFromRaw: Bool) { var job = Job(id: "c-\(start)", frames: [frame], steps: [.closeOn(Spot(spot.box.offsetBy(dx: aside, dy: 0), "spot"), 50), .tune(Tweak(.contrast, .everything, 1))].inOrder); job.start = start
            let made = try await room.develop(job, quick: true), image = PhotoFile.shrink(try PhotoFile.open(made.after), to: 900); return (try #require(context.createCGImage(image, from: image.extent.integral)), made.isFromRaw) }
        let a = try await cut(.picture), b = try await cut(.raw); #expect(!a.isFromRaw && b.isFromRaw); #expect(abs(a.image.width - b.image.width) <= 8 && abs(a.image.height - b.image.height) <= 8)
        func apart(_ a: CGImage, _ b: CGImage) throws -> Double { let ask = VNTranslationalImageRegistrationRequest(targetedCGImage: b); try VNImageRequestHandler(cgImage: a).perform([ask]); let off = try #require(ask.results?.first).alignmentTransform; return hypot(off.tx, off.ty) }
        let wrong = try await cut(.raw, 0.02), off = try apart(a.image, b.image), far = try apart(a.image, wrong.image); #expect(off < 10 && far > 20, "\(number): \(off) of 900 apart, and \(far) when it should be"); print("RAW AND PICTURE \(number): \(off), moved: \(far)")
    }
    /// You cropped somebody out: then nobody is shown them. And the file says nothing about when, where or with what.
    @Test func showsOnlyWhatYouSee() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = room(dir), frame = try photo(dir), made = try await room.develop(Job(id: "s", frames: [frame], steps: [.xpan]), position: 0, quick: true)
        for (position, hasRed, hasGreen) in [(0.0, true, false), (1.0, false, true)] {
            let seen = try #require(CIImage(data: try await room.glance(at: made.after, made, position: position).jpeg)); #expect((box(seen) != nil) == hasRed && (box(seen, isRed: false) != nil) == hasGreen, "at \(position)")
            #expect(abs(seen.extent.width / seen.extent.height - XPan.ratio) < 0.03)
        }
        for glance in [try await room.glance(at: frame.heif!), try await room.glance(at: made.after, made)] {
            let source = try #require(CGImageSourceCreateWithData(glance.jpeg as CFData, nil)), all = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(all[kCGImagePropertyGPSDictionary] == nil && all[kCGImagePropertyIPTCDictionary] == nil, "\(all)"); let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            #expect(Set(exif.keys.map { $0 as String }).isSubset(of: ["PixelXDimension", "PixelYDimension", "ColorSpace"]), "\(exif)"); #expect(tiff[kCGImagePropertyTIFFModel] == nil && tiff[kCGImagePropertyTIFFDateTime] == nil, "\(tiff)")
            for word in ["2026:", "Our ", "secret"] { #expect(glance.jpeg.range(of: Data(word.utf8)) == nil, "\(word)") }
            #expect(max(all[kCGImagePropertyPixelWidth] as? Int ?? 9999, all[kCGImagePropertyPixelHeight] as? Int ?? 9999) <= 1024)
        }
    }
    /// The picture is in the request only when you showed it, and then nobody else is asked: not the phone's model, not a guess from plain words.
    @Test func sendsItOnlyWhenShown() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = room(dir), frame = try photo(dir), glance = try await room.glance(at: frame.heif!), gemini = GeminiReader(model: "m", key: "k")
        func sent(_ glance: Glance?) throws -> (kinds: [String], text: String) { let data = try #require(try PhotoEditor.request(["square"], Talk(), glance, before: nil, from: gemini).httpBody), body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(body["store"] as? Bool == false); return ((body["input"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String }, String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)) }
        let blind = try sent(nil), seeing = try sent(glance); #expect(blind.kinds == ["text"] && seeing.kinds == ["image", "text"]); #expect(!blind.text.contains("box_2d") && !blind.text.contains("YOU SEE") && blind.text.contains("YOU DON'T SEE") && seeing.text.contains("box_2d") && !seeing.text.contains("YOU DON'T SEE")); #expect(!seeing.text.contains("secret"))
        #expect(try await room.wishes(["square"]) == [.step(.crop(.square))]); await #expect(throws: ReaderTrouble.badKey("Gemini")) { try await room.wishes(["square"], showing: glance) }
    }
    /// You left the photo before it went out: then it doesn't.
    @Test func leavingStopsIt() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let said = FilmChangeTests.Lines(), frame = try photo(dir); var room = room(dir); room.onEvent = { line in said.all.withLock { $0.append(line) } }
        let glance = try await room.glance(at: frame.heif!), here = room, asking = Task { while !Task.isCancelled { await Task.yield() }; return try await here.wishes(["square"], gemini: "k", showing: glance) }
        asking.cancel(); await #expect(throws: CancellationError.self) { try await asking.value }; #expect(!said.all.withLock { $0 }.contains { $0.contains("showing") || $0.contains("said, in") || $0.contains("failed") })
    }
    @Test func whatItPointedAt() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = room(dir), frame = try photo(dir), glance = try await room.glance(at: frame.heif!), it = Spot(CGRect(x: 0.2, y: 0.5, width: 0.2, height: 0.3), "girl")
        func answer(_ tools: String) throws -> [Wish] { try PhotoEditor.wishes(PhotoEditor.read(#"{"tools":[\#(tools)]}"#), about: glance) }
        func line(_ tool: String, _ more: String = "") -> String { #"{"tool":"\#(tool)","part":"everything","amount":"aLot","degrees":0\#(more)}"# }
        let girl = #","box_2d":[200,200,500,400],"name":"The girl in red""#; func isGirl(_ spot: Spot) -> Bool { spot.name == "girl" && abs(spot.x - 0.2) < 0.001 && abs(spot.y - 0.5) < 0.001 && abs(spot.width - 0.2) < 0.001 && abs(spot.height - 0.3) < 0.001 }
        // Pointed at once, for both. A box on another tool means nothing, and a broken one is left out.
        for tools in [line("closer", girl) + "," + line("keep"), line("closer") + "," + line("keep", girl)] { let got = try answer(tools); #expect(got.count == 2); if case .step(.closeOn(let a, 70)) = got[0], case .hold(let b) = got[1] { #expect(isGirl(a) && isGirl(b)) } else { Issue.record("\(got)") } }
        for (said, name) in [("The girl in red", "girl"), ("their faces", "faces"), ("Her", "subject"), ("little red boat near the pier", "little red boat"), ("", ""), (" ", "")] { #expect(Spot.name(said, or: "subject") == name, "\(said)") }
        // With a shape it means: that shape, with her in it.
        for (tools, count) in [(line("xpan", girl), 2), (line("closer", girl) + "," + line("xpan"), 3), (line("xpan", girl) + "," + line("keep"), 2)] { let got = try answer(tools); #expect(got.count == count && got.contains(.step(.xpan)) && got.contains { if case .hold(let spot) = $0 { isGirl(spot) } else { false } }, "\(got)") }
        #expect(try answer(line("xpan")) == [.step(.xpan)]); #expect(try answer(line("darker", girl)) == [.step(.tune(Tweak(.light, .everything, -70)))])
        for broken in ["[]", "[1,2]", "[500,200,200,400]", "[0,0,2000,400]"] { #expect(try answer(line("closer", #","box_2d":\#(broken),"name":"x""#)) == [.step(.closer(.everything, 70))], "\(broken)") }
        // It never saw the picture: then it can't point, only say what it would have to see. All or nothing, or half of it would be done twice.
        func blind(_ tools: String) throws -> [Wish] { try PhotoEditor.wishes(PhotoEditor.read(#"{"tools":[\#(tools)]}"#), about: nil) }
        let house = #","name":"The little house on the left""#
        for tools in [line("closer", house), line("warmer") + "," + line("closer", house), line("square") + "," + line("keep", house), line("square", house), line("closer", girl).replacing("girl in red", with: "little house")] { #expect(try blind(tools) == [.see("little house")], "\(tools)") }
        #expect(try blind(line("closer", #","name":"it""#)) == [.see("subject")], "no guess at what it is"); #expect(try blind(line("closer", #","name":"""#)) == [.step(.closer(.everything, 70))]); #expect(try blind(line("darker", house)) == [.step(.tune(Tweak(.light, .everything, -70)))])
        #expect(try blind(line("closer", house).replacing("everything", with: "people")) == [.step(.closer(.face, 70))], "people the phone finds by itself"); #expect(try answer(line("closer", house)) == [.step(.closer(.everything, 70))], "it saw the picture, so there's nothing to ask for")
        var same = Job(id: "s", frames: [frame], steps: [.xpan]); same.take([.see("house")]); #expect(same.steps == [.xpan])
        // Closer still stays on her. Another thing takes her place. The whole photo is the whole photo.
        var job = Job(id: "w", frames: [frame], steps: [.xpan]); job.take([.step(.closeOn(it, 35)), .hold(it)]); #expect(job.steps == [.closeOn(it, 35), .xpan] && job.held == it && job.log.contains("Closer on the girl 35"))
        job.take([.step(.closer(.everything, 15))]); #expect(job.steps == [.closeOn(it, 50), .xpan]); job.take([.keep(.keepTop)]); #expect(job.held == nil); job.take([.hold(it)]); #expect(job.placement == .automatic)
        #expect(try JSONDecoder().decode(Job.self, from: JSONEncoder().encode(job)) == job); job.take([.wholePhoto]); #expect(job.steps.isEmpty); job.take([.startOver]); #expect(job.held == nil)
        // A strip that has to hold her, on a photo that was mirrored.
        let red = Spot(Self.red, "red square"), strip = try await room.develop(Job(id: "h", frames: [frame], steps: [.mirror, .xpan]).holding(red), quick: true); #expect(strip.strip?.reason == "Kept the red square"); let at = try #require(try box(PhotoFile.open(strip.after))); #expect(abs((at[0] + at[2]) / 2 - 500) < 60, "\(at)")
    }
}
private extension Job { func holding(_ spot: Spot) -> Job { var job = self; job.held = spot; return job } }
