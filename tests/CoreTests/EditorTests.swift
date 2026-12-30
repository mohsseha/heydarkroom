import CoreImage
import Foundation
import Testing
@testable import HeyDarkroomCore

/// The photo editor's tools and manners: white balance, red, green and blue, dodge and burn, what was said before, and the second look.
struct EditorTests {
    private let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
    private func patch(_ r: Double, _ g: Double, _ b: Double, _ box: CGRect = CGRect(x: 0, y: 0, width: 600, height: 400)) -> CIImage { CIImage(color: CIColor(red: r, green: g, blue: b, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)!).cropped(to: box) }
    private func color(_ image: CIImage, at x: Double = 300, _ y: Double = 200) -> SIMD3<Float> {
        var p = [Float](repeating: 0, count: 4); context.render(image, toBitmap: &p, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!); return [p[0], p[1], p[2]]
    }
    private func light(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }

    /// Each moves its own color, the opposite moves it back the other way, and it doesn't get much brighter or darker.
    @Test(arguments: [(Tweak.Knob.red, 0), (.green, 1), (.blue, 2)], [false, true]) func redGreenAndBlue(_ which: (Tweak.Knob, Int), _ isLight: Bool) throws {
        let gray = patch(0.18, 0.18, 0.18), others = [0, 1, 2].filter { $0 != which.1 }
        for amount in [35, -35] {
            let now = color(try Tuning.apply([Tweak(which.0, .everything, amount)], to: gray, isLight: isLight, scene: Scene())), apart = others.map { now[which.1] / now[$0] }
            for a in apart { #expect(amount > 0 ? a > 1.08 && a < 1.8 : a < 0.93 && a > 0.55, "\(which.0) \(amount): \(now)") }; #expect(abs(log2(light(now) / 0.18)) < 0.2, "\(which.0) \(amount): \(now)")
        }
    }
    /// A gray wall under a warm lamp is gray again when it's pointed at. A slight cast it finds by itself.
    @Test func whiteBalance() async throws {
        for (wall, spot) in [(patch(0.36, 0.28, 0.2), Spot(CGRect(x: 0.5, y: 0.3, width: 0.3, height: 0.4), "wall")), (patch(0.32, 0.29, 0.26), nil)] {
            let photo = patch(0.1, 0.03, 0.02, CGRect(x: 0, y: 0, width: 150, height: 400)).composited(over: wall); var scene = Scene(); scene.weigh(.balance(spot), in: photo, context); let now = color(try Tuning.apply([], to: photo, isLight: false, scene: scene), at: 450)
            #expect(max(now.x, now.y, now.z) / min(now.x, now.y, now.z) < 1.06, "\(String(describing: spot)): \(now)"); #expect(abs(log2(light(now) / 0.29)) < 0.25, "\(now)")
        }
        var none = Scene(); none.weigh(.balance(nil), in: patch(0.6, 0.02, 0.02), context); #expect(none.gray == nil, "nothing gray in it")
    }
    /// It works on the light as it was: the tints you gave the whole photo go, all else stays, and there's only ever one.
    @Test func balanceTakesTheTintsAway() {
        let spot = Spot(CGRect(x: 0, y: 0, width: 0.1, height: 0.1), "wall"); var job = Job(id: "b", frames: [], steps: [.xpan]); let sky = Step.tune(Tweak(.warmth, .sky, -20)), bright = Step.tune(Tweak(.light, .everything, 20))
        job.take([.step(.tune(Tweak(.warmth, .everything, 35))), .step(.tune(Tweak(.green, .everything, -10))), .step(sky), .step(bright), .step(.balance(nil)), .step(.balance(spot))])
        #expect(job.balance == .balance(spot) && Set(job.steps.map { "\($0)" }) == Set([Step.xpan, sky, bright, .balance(spot)].map { "\($0)" }), "\(job.steps)"); job.take([.step(.tune(Tweak(.warmth, .everything, 10)))]); #expect(job.balance != nil && job.tweaks.count == 3)
    }
    /// Light on one thing, dark around it, and nothing beside it.
    @Test func dodgeAndBurn() throws {
        let gray = patch(0.18, 0.18, 0.18), spot = Spot(CGRect(x: 0.4, y: 0.35, width: 0.2, height: 0.3), "vase")
        func stops(_ tweak: Tweak, _ x: Double, _ y: Double = 200) throws -> Float { log2(light(color(try Tuning.apply([tweak], to: gray, isLight: false, scene: Scene()), at: x, y)) / 0.18) }
        let up = Tweak(.light, .thing, 50, at: spot), down = Tweak(.light, .around, -50, at: spot)
        #expect(try stops(up, 300) > 0.4 && abs(stops(up, 20)) < 0.03 && abs(stops(up, 590, 390)) < 0.03); #expect(try abs(stops(down, 300)) < 0.03 && stops(down, 10, 10) < -0.4)
        // Along its outline when that's known: a corner of the box isn't the thing.
        var scene = Scene(); scene.things = [(spot, CIImage(color: .white).cropped(to: CGRect(x: 240, y: 140, width: 60, height: 120)).composited(over: CIImage(color: .black).cropped(to: gray.extent)))]
        let now = try Tuning.apply([up], to: gray, isLight: false, scene: scene); #expect(light(color(now, at: 270)) > 0.23 && abs(light(color(now, at: 340)) - 0.18) < 0.01)
        // Said twice, with another box around the same thing, it's one and the same. Another thing is another.
        var job = Job(id: "d", frames: [], steps: []); job.take([.step(.tune(up)), .step(.tune(Tweak(.light, .thing, 10, at: Spot(CGRect(x: 0.41, y: 0.33, width: 0.2, height: 0.3), "vase")))), .step(.tune(Tweak(.light, .thing, 10, at: Spot(CGRect(x: 0.8, y: 0.1, width: 0.1, height: 0.1), "cup"))))])
        #expect(job.tweaks.map(\.amount) == [60, 10] && job.tweaks.first?.spot == spot)
    }
    /// "Not that much" only means something when it knows what was said, and how far it went.
    @Test func knowsWhatCameBefore() throws {
        let done = Job(id: "Our secret", frames: [], steps: [.tune(Tweak(.light, .sky, -70)), .xpan]), talk = Talk(earlier: ["make the sky nearly black", "and wide"], done: done)
        let sent = try #require(try PhotoEditor.request(["not that dark"], talk, nil, before: nil, from: GeminiReader(model: "m", key: "k")).httpBody), body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any]), text = try #require((body["input"] as? [[String: String]])?.first?["text"])
        for part in ["Darker sky -70", "XPan", "“make the sky nearly black”, “and wide”", "They said: “not that dark”"] { #expect(text.contains(part), "\(part): \(text)") }; #expect(!text.contains("secret")); #expect(Talk().text.isEmpty)
        let answer = try PhotoEditor.read(#"{"tools":[{"tool":"brighter","part":"sky","amount":"normal","degrees":0,"name":""}]}"#); var job = done; job.take(PhotoEditor.wishes(answer, about: nil)); #expect(job.tweaks == [Tweak(.light, .sky, -35)])
    }
    /// Undo takes back what you said only if that's what you undid. Showing it afterwards is still the same request.
    @Test func remembersWhatYouKept() {
        let a = Job(id: "m", frames: [], steps: []); var b = a, c = a, d = a; b.take([.step(.tune(Tweak(.light, .sky, -35)))]); c = b; c.take([.step(.look(.velvia))]); d.take([.step(.xpan)])
        var memory = Memory(); memory.hear("darker sky", before: a, after: b); #expect(memory.earlier() == ["darker sky"])
        memory.undid(to: b); #expect(memory.earlier() == ["darker sky"], "only the film you tapped since"); memory.undid(to: a); #expect(memory.earlier() == ["darker sky (then took that back)"])
        memory.hear("closer on the house", before: a, after: a); memory.undid(to: a); #expect(memory.earlier() == ["darker sky (then took that back)", "closer on the house"], "it did nothing, so there was nothing to take back"); #expect(memory.earlier(again: "closer on the house").count == 1)
        memory.hear("closer on the house", before: a, after: d, again: true); #expect(memory.earlier().count == 2 && memory.earlier().last == "closer on the house"); #expect(memory.earlier(again: "something else").count == 2)
        for i in 0..<9 { memory.hear("\(i)", before: a, after: a) }; #expect(memory.earlier() == ["4", "5", "6", "7", "8"])
    }
    /// What you can read back says what really happened: not what it tried, and also what you took back or what failed.
    @Test func theConversationIsTrue() throws {
        func job(_ steps: Step...) -> Job { Job(id: "m", frames: [], steps: steps) }
        func said(_ words: String, _ wishes: Wish...) -> Advice { Advice(wishes: wishes, words: words) }
        let sky = Step.tune(Tweak(.light, .sky, -70)), less = Step.tune(Tweak(.light, .sky, -45)), start = job(), dark = job(sky); var memory = Memory(note: "darker sky", dark)
        #expect(memory.turns[0].isNote && memory.turns[0].did(0) == ["Darker sky"] && memory.earlier().isEmpty, "a camera note is there to read, and isn't sent")
        // "Not that dark" is brighter, though what's left of it is still a darker sky.
        memory.hear("not that dark", before: dark, after: job(less), said("The sky comes back up.")); #expect(memory.turns[1].did(0) == ["Brighter sky"] && memory.answer() == "The sky comes back up.")
        // It looked for something level and there was none. Then it saw for itself.
        memory.hear("level it", shown: true, before: job(less), after: job(.straighten, less), said("I'll level the pier."), seen: Data([1])); #expect(memory.turns[2].did(0) == ["Straight"])
        memory.missed([.straighten], was: job(.straighten, less), now: job(less), trouble: "Nothing level."); #expect(memory.turns[2].did(0).isEmpty && memory.turns[2].trouble == "Nothing level.")
        memory.checked(Advice(wishes: [.step(.turn(2))], thought: "It still slopes."), seen: Data([2]), after: job(.turn(2), less), isSettled: true); #expect(memory.turns[2].trouble.isEmpty && memory.turns[2].did(0).isEmpty && memory.turns[2].did(1) == [Step.turn(2).title])
        memory.undid(to: job(less)); #expect(memory.turns[2].isBack && !memory.turns[1].isBack && memory.answer().isEmpty)
        // No signal: you can read why, and it isn't sent. With the photo it's still the same request.
        memory.hear("closer on the boat", before: job(less), after: job(less), nil, trouble: "No signal."); #expect(memory.turns.count == 4 && memory.turns[3].trouble == "No signal." && memory.earlier() == ["not that dark", "level it (then took that back)"])
        memory.hear("closer on the boat", shown: true, before: job(less), after: job(.closer(.everything, 35), less), said("In on the boat."), again: true); #expect(memory.turns.count == 4 && memory.turns[3].wasShown && memory.turns[3].trouble.isEmpty && memory.earlier().last == "closer on the boat")
        memory.hear("undo", before: job(.closer(.everything, 35), less), after: job(less), said("", .undo)); #expect(memory.turns[4].did(0) == ["Took that back"]); memory.hear("start over", before: job(less), after: start, said("", .startOver)); #expect(memory.turns[5].did(0) == ["Back to the original"])
        memory.hear("remove the car", before: start, after: start, said("That I can't take out.", .cannot), trouble: "That I can't take out."); #expect(memory.turns[6].trouble.isEmpty, "said once is enough")
        // The words all stay, however long you talk. Of the pictures it saw, the last ones.
        for i in 0..<20 { memory.hear("\(i)", shown: true, before: start, after: start, said("ok"), seen: Data([3])) }; #expect(memory.turns.count == 27 && memory.turns[0].said == "darker sky" && Set(memory.turns.map(\.id)).count == 27 && memory.turns.flatMap(\.looks).count { $0.seen != nil } == 12 && memory.earlier().count == 5)
        #expect(job(.look(.velvia)).changes(since: job(.xpan, .look(.acros))) == ["Velvia", "Full photo"] && start.changes(since: job(.look(.velvia))) == ["Took off Velvia"] && start.changes(since: job(.turn(-5))) == ["Turned back"])
    }
    /// Its last words go along, so "yes, do that" means something. They go to Gemini, whose words they are, and nowhere else. Checking its work it has nothing to say.
    @Test func answersInWords() async throws {
        let talk = Talk(earlier: ["darker sky"], answer: "The rocks could come up too."), it = GeminiReader(model: "m", key: "k"), dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let glance = try await GlanceTests().room(dir).glance(at: GlanceTests().photo(dir).heif!)
        func sent(_ glance: Glance?, _ before: Glance?) throws -> String { String(decoding: try #require(try PhotoEditor.request(["yes, do that"], talk, glance, before: before, from: it).httpBody), as: UTF8.self) }
        for text in [try sent(nil, nil), try sent(glance, nil)] { #expect(text.contains("The last thing you told them: “The rocks could come up too.”") && text.contains("YOUR WORDS")) }
        let check = try sent(glance, glance); #expect(!check.contains("The rocks could come up too.”") && !check.contains("YOUR WORDS")); #expect(!talk.text.contains("rocks"), "Apple's model doesn't get it")
        let answer = try PhotoEditor.read(#"{"tools":[],"words":"It needs nothing."}"#); #expect(answer.words == "It needs nothing." && PhotoEditor.wishes(answer, about: nil).isEmpty)
    }
    /// Checking its own work it may only put right small things: no other crop, no film, nothing at all when it's good.
    @Test func secondLook() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let maker = GlanceTests(), room = maker.room(dir), glance = try await room.glance(at: maker.photo(dir).heif!)
        let sent = try #require(try PhotoEditor.request(["pop"], Talk(), glance, before: glance, from: GeminiReader(model: "m", key: "k")).httpBody), body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect((body["input"] as? [[String: Any]])?.compactMap { $0["type"] as? String } == ["image", "image", "text"] && body["store"] as? Bool == false); let all = String(decoding: sent, as: UTF8.self); #expect(all.contains("CHECK YOUR WORK") && all.contains("somethingOff") && !all.contains("Our "))
        func check(_ result: String, _ tools: String) throws -> [Wish] { try PhotoEditor.wishes(PhotoEditor.read(#"{"look":"x","result":"\#(result)","tools":[\#(tools)]}"#), about: glance, isCheck: true) }
        func line(_ tool: String, _ amount: Int, _ degrees: Double = 0) -> String { #"{"tool":"\#(tool)","part":"everything","amount":\#(amount),"degrees":\#(degrees),"box_2d":[],"name":""}"# }
        #expect(try check("good", line("darker", 20)).isEmpty); #expect(try check("tooMuch", [line("darker", 90), line("closer", 50), line("velvia", 20), line("turnLeft", 5), line("turnRight", 20, 0.7)].joined(separator: ",")) == [.step(.tune(Tweak(.light, .everything, -35))), .step(.turn(0.7))])
        #expect(Advice(wishes: [.step(.look(.velvia))]).isWorthALook && Advice(wishes: [.step(.straighten)]).isWorthALook && !Advice(wishes: [.step(.xpan), .step(.closer(.face, 35))]).isWorthALook)
        await #expect(throws: ReaderTrouble.badKey("Gemini")) { try await room.check(["pop"], Talk(), gemini: "", was: glance, now: glance, by: "m") }
    }
    /// You cropped somebody out, showed the rest, and the new crop would have them back in: then it isn't shown again.
    @Test func neverMoreThanYouShowed() async throws {
        let dir = CardTests().scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let maker = GlanceTests(), room = maker.room(dir), frame = try maker.photo(dir), whole = try await room.glance(at: frame.heif!, of: frame), strip = try await room.develop(Job(id: "a", frames: [frame], steps: [.xpan]), position: 0, quick: true)
        let left = try await room.glance(at: strip.after, strip, position: 0), right = try await room.glance(at: strip.after, strip, position: 1), turned = try await room.develop(Job(id: "b", frames: [frame], steps: [.turn(4), .tune(Tweak(.light, .everything, 20))]), quick: true), level = try await room.glance(at: turned.after, turned)
        #expect(!left.showsMore(than: whole) && !left.showsMore(than: left) && !level.showsMore(than: whole) && !whole.showsMore(than: whole)); #expect(right.showsMore(than: left) && whole.showsMore(than: left) && whole.showsMore(than: level))
        // You showed one shot, and now it's made from another, or from both. Or the camera's JPG was cut to 16:9, and the raw wasn't.
        let twin = Frame(id: "Another", heif: frame.heif, capturedAt: .now), next = try await room.develop(Job(id: "c", frames: [twin], steps: [.tune(Tweak(.light, .everything, 20))]), quick: true)
        let made = try await room.glance(at: next.after, next), plain = try await room.glance(at: twin.heif!, of: twin); #expect(made.showsMore(than: whole) && plain.showsMore(than: whole))
        let wide = dir.appending(path: "wide.heic"); try PhotoFile.write(PhotoFile.open(frame.heif!).cropped(toShare: CGRect(x: 0, y: 0.08, width: 1, height: 0.84)), to: wide, metadata: [:], context: maker.context)
        let cut = try await room.glance(at: wide, of: frame); #expect(level.showsMore(than: cut))
    }
    /// Its own words are about your photo, so you read them and the log doesn't get them. What the app says itself is there.
    @Test func ownWordsStayOutOfTheLog() {
        let own = Reply(ownWords: "The two people by the boat are lost in the shade.", needsPhoto: true), ours = Reply(text: "That needs at least two photos.")
        #expect(own.text.contains("boat") && own.needsPhoto); #expect(!own.inLog.isEmpty && !own.text.lowercased().split(separator: " ").filter { $0.count > 3 }.contains { own.inLog.contains($0) }, "\(own.inLog)")
        #expect(ours.inLog == ours.text && !ours.needsPhoto)
    }
    /// However close you go, enough of the photo is left to look at.
    @Test func neverTooClose() {
        let nut = CGRect(x: 0.5, y: 0.5, width: 0.05, height: 0.06); #expect(Scene.window(on: nut, isThing: true, 100, least: 0.2).width >= 0.2 && Scene.window(on: nut, isThing: true, 100).width < 0.12)
        // Someone who fills the photo from top to bottom: then the sides go, and the shape changes.
        let singer = CGRect(x: 0.04, y: 0, width: 0.62, height: 0.84), near = Scene.frame(on: singer, 70, aspect: 1.5, least: 0.2); #expect(near.width < 0.75 && near.contains(singer) && CGRect.unit.contains(near), "\(near)")
        let tower = Scene.frame(on: CGRect(x: 0.5, y: 0.05, width: 0.05, height: 0.9), 70, aspect: 1.5, least: 0.2); #expect(abs(tower.width * 1.5 / tower.height - 2.0 / 3) < 0.01, "never a strip: \(tower)"); #expect(Scene.frame(on: nut, 70, aspect: 1.5, least: 0.2) == Scene.window(on: nut, isThing: true, 70, least: 0.2), "a small thing keeps the photo's shape")
        for file in [SharedCard.url.appending(path: "nothing.jpg")] { #expect(Scene.least(of: file) == 0.1) }
    }
}
