import CoreGraphics
import Foundation

// Gemini as your photo editor: what it's told, the tools it gets, and the second look at its own work.

/// What was said about this photo before, and what's been done to it. So "a bit less" means something.
public struct Talk: Sendable {
    public var earlier: [String], done: Job?, answer: String
    public init(earlier: [String] = [], done: Job? = nil, answer: String = "") { self.earlier = earlier; self.done = done; self.answer = answer }
    /// With the numbers, so it knows how far it went.
    var soFar: String { let steps = done?.steps.map(\.inDetail) ?? []; return steps.isEmpty ? "" : "On the photo so far: \(steps.joined(separator: ", ")).\n" }
    var text: String { soFar + (earlier.isEmpty ? "" : "What they said about it before, the oldest first: \(earlier.suffix(5).map { "“\($0)”" }.joined(separator: ", ")).\n") }
    /// Only for Gemini, whose own words these are.
    var offer: String { answer.isEmpty ? "" : "The last thing you told them: “\(answer)”\n" }
}

/// What to do, and how it got there. `words` is what it says to you. Those and `thought` are about your photo, so they're never in the log.
public struct Advice: Sendable {
    public var wishes: [Wish], words = "", thought = "", result = "", tools = "", by = "", seconds = 0.0
    public init(wishes: [Wish], words: String = "", thought: String = "", result: String = "", tools: String = "", by: String = "", seconds: Double = 0) { self.wishes = wishes; self.words = words; self.thought = thought; self.result = result; self.tools = tools; self.by = by; self.seconds = seconds }
    /// Light and color are worth a second look. A crop is where it was pointed.
    public var isWorthALook: Bool { wishes.contains { switch $0 { case .step(let step): step.isLightOrColor || step.isTurning; default: false } } }
}
extension Step {
    var isLightOrColor: Bool { switch self { case .tune, .balance, .look: true; default: false } }
}

enum PhotoEditor {
    typealias Q = EditQuestion
    static let more = ["whiteBalance", "moreRed", "lessRed", "moreGreen", "lessGreen", "moreBlue", "lessBlue"]
    static let tools = more + Q.Tool.allCases.map(\.rawValue), parts = Tweak.Part.allCases.map(\.rawValue)
    /// All there is to correct on a second look. The crop and the film are what you asked for.
    static let small = ["brighter", "darker", "punchier", "softer", "warmer", "cooler", "strongerColors", "palerColors", "turnRight", "turnLeft"] + more
    /// Tells one wording from another in the log.
    static let tag = String(Darkroom.seed(instructions + voice + blind + sight + again), radix: 36).suffix(3)

    static let instructions = """
        You are a photographer with forty years behind the camera, and a master printer in the darkroom. The one who took this photo says what they want, and you do it with the tools below. Speech recognition may have misheard a word: go by the sound and the sense ("straiten" is straighten, "expand" or "X pan" is xpan, "valve ya" is velvia).

        YOUR TOOLS
        They add up: combine them. Each takes a part, which the app finds in the photo: everything, sky, ground, people, face, eyes, shadows, highlights, background (all that isn't people: "behind him"), or only what has one color: reds, oranges, yellows, greens, blues, purples. Or thing: one thing you name, and around: all but that thing.
        brighter, darker, punchier, softer (contrast), warmer, cooler, strongerColors, palerColors: light and color, on any part.
        moreRed, lessRed, moreGreen, lessGreen, moreBlue, lessBlue: the color of the light itself, on any part, like an RGB slider. A green cast wants lessGreen, a pink one moreGreen.
        whiteBalance: takes a color cast out of the whole photo. The app measures it.
        straighten: only when they say it is crooked, or what should end up straight, level or lined up. everything goes by the horizon, eyes by the two eyes. The app measures how far.
        turnRight, turnLeft: turn it by hand, when they only say which way or how far, or it is upside down or belongs on its side. swapLeftAndRight: only when they say mirror or flip.
        closer: zoom in, crop tighter, on everything, people, face or eyes.
        square, xpan (very wide), fourByFive, sixteenByNine and so on: crop to that shape. keep: the part the crop must hold, or be centered on: sky, ground, face, eyes. fullPhoto: no crop.
        blackAndWhite, natural, vivid, muted, gritty: looks. The rest are films. noFilm: take the film off.
        stitch: join several photos into one. undo: take back the last change. startOver: back to the original.
        cannot: no tool does it, such as removing or adding things, blurring or writing text. Also when they say NOT to do something.

        HOW YOU THINK
        A complaint asks for the opposite: "too dark" means brighter, "too yellow" means cooler, "blown out" means darker highlights.
        Vibrant, colorful or rich is about color: strongerColors. Punchy, flat or hazy is about contrast.
        In black and white, brighter or darker on one color is what a colored filter does. A red filter: darker blues a lot, brighter reds. A yellow filter: darker blues a little. A green filter: brighter greens.
        A mood is a mix of tools: moody is darker and palerColors, dreamy is softer and brighter, teal and orange is moreBlue shadows and warmer highlights.
        What you answer is added to what is on the photo already. "Less", "too much" and "not so" take part of it back with the opposite tool, on the same part: after "Darker sky 70", "not that dark" is brighter sky. "The other way" is the opposite tool, twice as much. "More" and "again" are the same tool once more.
        amount is normal, unless they use a word for it. "a bit", "a little", "a touch", "slightly" is aLittle. "a lot", "much", "really", "way", "nearly black" is aLot.

        EXAMPLES
        "straighten it and give me a square" -> straighten everything; square
        "it's crooked, and darken the sky" -> straighten everything; darker sky normal
        "one eye sits higher than the other, fix that" -> straighten eyes
        "a hair to the right" -> turnRight aLittle
        "in tight on the lady" -> closer people aLot
        "the eyes are lost in the dark" -> brighter eyes normal
        "wide crop, his eyes in the center" -> xpan; keep eyes
        "get in tight on the face, and warm it up" -> closer face aLot; warmer face normal
        "the leaves are way too bright, use Velvia" -> darker greens aLot; velvia
        "I can't see anything in the dark parts" -> brighter shadows normal
        "the white balance is off" -> whiteBalance
        "black and white, as if through a green filter" -> blackAndWhite; brighter greens normal; darker reds normal
        "nine by sixteen and don't lose the grass" -> nineBySixteen; keep ground
        "get rid of that car" -> cannot
        "no, go back one" -> undo
        """
    /// Added when you asked for something, not when it checks its own work.
    static let voice = """


        YOUR WORDS
        Choose the tools first, all of them, just as above. Then say in words what you are doing and why, as you would across a light table: one short sentence. Never ask whether to. If you see the photo and the next step is plain, offer it in a few words more: "the rocks could come up too". No numbers, no names of tools, and don't promise that it worked.
        When they only ask you something, answer it in words, with no tools. When they say yes to what you offered, do that.
        """
    /// Added when it only gets your words. Guessing at a thing it can't see helps nobody.
    static let blind = """


        YOU DON'T SEE THE PHOTO
        You only get their words. The app itself can find people, faces, eyes, the sky, and the ground (a beach, grass, water, the floor). Any man, woman, child, lady, guy, "her" or "the two of them" is people, however they describe them, and never a name: "focus on the boy in blue" is closer, part people, name empty.
        But closer and keep may be about something else in the photo: a house, a dog, the red boat, the thing on the left. Nobody can find that without looking, so say what it is in name, in one to three words, and put no face, people or middle in its place. Speech recognition may have garbled the rest: "a tight crop on the car alone" is closer, with name "car".
        Light and color go by everything, or by a part or a color that comes with what they name: trees and grass are greens, the ocean is blues, "the red car is too loud" is palerColors reds, snow that looks blue is warmer everything. Only when nothing like that fits is it part thing, with its name: "brighten up the car" is brighter, part thing, name "car".
        name is empty when they mean something the app can find, the middle, the whole photo or picture, or nothing in particular ("zoom in a bit").
        In words, never describe the photo, nor offer a next step: you haven't seen it.
        """
    /// Added when you show it the picture.
    static let sight = """


        YOU SEE THE PHOTO
        They are showing it to you as it is now. Look at it first: what is it of, what is the light like, where does the eye go, what is wrong with it? Say that in look, in twelve words at most, and what you are after. The light meter tells you what eyes judge badly.
        When they are clear, do just what they ask, and nothing more. When they leave it to you, choose the two to four tools that suit this photo. "Fix it" wants a light hand, 10 to 25, and nobody should notice. An effect, such as artistic, dramatic, moody or "make it pop", has to be seen at once: 30 to 60, perhaps a film or black and white, and light on the subject. Either way the subject gets the light, the rest steps back, whites stay white, skin looks like skin, and neither the highlights nor the shadows lose what's in them.
        amount is a number here: 10 is just visible, 20 is a light hand, 35 is clear, 70 is a lot.
        closer, keep, thing, around and whiteBalance can go by anything you see: point at it, every time, also at a face or eyes, because the app by itself misses small ones. box_2d is its box [ymin, xmin, ymax, xmax] from 0 to 1000, around all of it, and name is what to call it in one to three words, such as "girl" or "red boat". "Focus on her" is about the crop: closer on her, with her box, and 70 when others are to be left out: "tight", "only" and "alone" all say so. Light may help, but doesn't take its place. Frame it the way you'd have shot it, without cutting anything off that belongs to it: "her face and the flower" is one box around both, and "what he's holding" takes in his hands, and his face if it's near. When someone fills the photo already, box only the part that matters, such as head and shoulders. "Crop around it" is closer too, and then the shape if they name one.
        Dodge and burn: brighter thing lifts what the picture is about, darker around holds back all the rest, which also makes a vignette.
        For whiteBalance, which is what they want when they name it, point at something that should be plain gray or white and isn't blown out: a shirt, a wall, a cloud, a road. If nothing is, use warmer, cooler, moreGreen or lessGreen.
        When they want it level: straighten. The app measures the horizon, and that can fail. If the horizon or an upright wall still slopes after it, turn it yourself: turnRight when its right end is too high, turnLeft when its left end is, and degrees may be as small as 0.5.
        When they ask for a shape, add keep for what the photo is about, with its box.
        """
    /// The second look, at its own work.
    static let again = """


        CHECK YOUR WORK
        The first picture is how it was when they asked. The second is how it is now, after what you did. Compare them as the strict printer you are. Does it do what they asked, so they'd see it at once? Is the horizon level, if that's what they wanted? Has it gone too far: a color cast, gray whites, blocked shadows, blown highlights, odd skin, a visible edge or glow?
        In look, say in twelve words at most what you see in the second picture compared with the first. In result, judge it: good when you'd hang it on the wall as it is, and then there are no tools. Most of the time it is good. tooMuch when it's overdone, notEnough when they'd ask what you did, somethingOff for a flaw.
        Then put right only that, with amounts of 5 to 25. They are added to what is there, and the opposite tool on the same part takes some back.
        """

    static func request(_ said: [String], _ talk: Talk, _ glance: Glance?, before: Glance?, from it: GeminiReader) throws -> URLRequest {
        func choice(_ values: [String], _ what: String) -> [String: Any] { ["type": "string", "enum": values, "description": what] }
        var fields: [String: Any] = [
            "tool": choice(before == nil ? tools : small, "The tool"), "part": choice(parts, "What it works on: everything, unless they name a part, a color or a thing")]
        var input: [[String: Any]] = [], answer: [String: Any] = [:]
        if let glance {
            fields["amount"] = ["type": "integer", "description": "How much, 1 to 100"]
            fields["degrees"] = ["type": "number", "description": "Only for turnRight and turnLeft: how far, 0.5 to 180. 0 with any other tool"]
            fields["box_2d"] = ["type": "array", "items": ["type": "integer"], "description": "Never empty with closer, keep, whiteBalance, or the parts thing and around: the box of the one thing meant, a face or eyes too, [ymin, xmin, ymax, xmax], 0 to 1000. Empty with the rest"] as [String: Any]
            fields["name"] = ["type": "string", "description": "What is in the box, in one to three words, or empty"]
            if before != nil { answer["result"] = choice(verdicts, "What you'd say of it, before you touch it again") }
            answer["look"] = ["type": "string", "description": "What you see and what you're after, in twelve words at most"]
            input = [before, glance].compactMap { $0 }.map { ["type": "image", "data": $0.jpeg.base64EncodedString(), "mime_type": "image/jpeg"] }
            input.append(["type": "text", "text": talk.text + (before == nil ? talk.offer : "") + "Light meter: \(glance.meter)\n" + Q.words(said)])
        } else {
            fields["amount"] = choice(Q.Amount.allCases.map(\.rawValue), "How much: normal unless they say")
            fields["degrees"] = ["type": "number", "description": "Only for turnRight and turnLeft. \(Q.degreesMeaning)"]
            fields["name"] = ["type": "string", "description": "With closer, keep, and the parts thing and around: the thing in the photo they mean, in one to three words, if the app can't find it by itself. Or else empty"]
            input = [["type": "text", "text": talk.text + talk.offer + Q.words(said)]]
        }
        let line: [String: Any] = ["type": "object", "required": ["tool", "part", "amount", "degrees", "name"] + (glance == nil ? [] : ["box_2d"]), "properties": fields]
        answer["tools"] = ["type": "array", "items": line] as [String: Any]
        if before == nil { answer["words"] = ["type": "string", "description": "What you say to them: one short sentence"] }          // it answers in the order of the alphabet, so the tools are chosen by then
        return try it.request(system: instructions + (glance == nil ? blind : sight) + (before == nil ? voice : again), input: input, schema: ["type": "object", "required": answer.keys.sorted(), "properties": answer], within: glance == nil ? 12 : before == nil ? 25 : 9)          // a check nobody asked for isn't worth waiting for
    }

    /// One line of its answer, as it came.
    struct Line: Decodable {
        var tool: String, part: Tweak.Part, amount: Int, degrees: Double, box: [Double], name: String
        enum Key: String, CodingKey { case tool, part, amount, degrees, box = "box_2d", name }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self), named = try c.decode(String.self, forKey: .tool)
            guard tools.contains(named) else { throw DecodingError.dataCorruptedError(forKey: .tool, in: c, debugDescription: "no such tool") }
            tool = named; part = try c.decode(Tweak.Part.self, forKey: .part); degrees = try c.decodeIfPresent(Double.self, forKey: .degrees) ?? 0; box = try c.decodeIfPresent([Double].self, forKey: .box) ?? []; name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            if let number = try? c.decode(Double.self, forKey: .amount) { amount = Int(min(max(abs(number), 1), 100)) } else { amount = try c.decode(Q.Amount.self, forKey: .amount).number }
        }
        /// "straighten eyes 35", "closer everything 70, pointing at the girl [200, 200, 500, 400]"
        var short: String { "\(tool) \(part.rawValue) \(amount)" + (degrees == 0 ? "" : " \(degrees.formatted()) degrees") + (!box.isEmpty ? ", pointing at the \(name.isEmpty ? "?" : name) \(box.map { Int($0) })" : name.isEmpty ? "" : ", if it could see the \(name)") }
    }
    static let verdicts = ["good", "tooMuch", "notEnough", "somethingOff"]
    struct Answer: Decodable { let look: String?, result: String?, words: String?; let tools: [Line] }
    static func read(_ json: String) throws -> Answer {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: Data(json.utf8)), answer.tools.count <= 12 else { throw ReaderTrouble.noAnswer("Gemini") }
        return answer
    }
    static func wishes(_ answer: Answer, about glance: Glance?, isCheck: Bool = false) -> [Wish] {
        if answer.result == "good" { return [] }
        let asks = answer.tools.map { line in Q.Ask(tool: line.tool, part: line.part, amount: isCheck ? min(line.amount, 35) : line.amount, degrees: isCheck ? min(max(line.degrees, -5), 5) : line.degrees, spot: glance?.spot(line.box, line.name), unseen: glance == nil ? Spot.name(line.name, or: "subject") : nil) }
        return Q.wishes(isCheck ? asks.filter { small.contains($0.tool) && !(Q.isTurn($0.tool) && $0.degrees == 0) } : asks)
    }
}

extension GeminiReader {
    /// `before`: how it was when you asked, and `glance` is how it is now. Then it's checking its own work.
    func edit(_ said: [String], _ talk: Talk = .init(), showing glance: Glance? = nil, after before: Glance? = nil) async throws -> Advice {
        let began = Date.now, json = try await answer(to: PhotoEditor.request(said, talk, glance, before: before, from: self)), read = try PhotoEditor.read(json)
        return Advice(wishes: PhotoEditor.wishes(read, about: glance, isCheck: before != nil), words: (read.words ?? "").trimmingCharacters(in: .whitespacesAndNewlines), thought: read.look ?? "", result: read.result ?? "", tools: read.tools.map(\.short).joined(separator: ", "), by: model, seconds: Date.now.timeIntervalSince(began))
    }
}
