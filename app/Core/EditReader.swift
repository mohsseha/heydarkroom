import Foundation
import FoundationModels

// "Straighten it, make the sky darker and make it square": works out which tools that takes. Only the words are read, unless you tap "Say it + photo" or "Show it".

/// Who works it out. Apple's model is on the phone and free. Gemini understands more. It gets your words, and the picture only when you show it.
public enum Listener: String, CaseIterable, Sendable { case apple, gemini }

enum EditQuestion {
    /// Every tool there is, in plain words. The first eight work on any part of the photo.
    @Generable enum Tool: String, CaseIterable, Codable {
        case brighter, darker, punchier, softer, warmer, cooler, strongerColors, palerColors
        case straighten, turnRight, turnLeft, swapLeftAndRight, closer, square, xpan, fourByFive, threeByTwo, sixteenByNine, nineBySixteen, fullPhoto, keep
        case blackAndWhite, natural, vivid, muted, gritty, astia, realaAce, classicChrome, acros, velvia, provia, classicNeg, proNeg, eterna, bleachBypass, kodachrome, ektachrome, ektar, acrosRed, triX, hp5, noFilm
        case stitch, undo, startOver, cannot
    }
    @Generable enum Part: String, CaseIterable, Codable { case everything, sky, ground, people, shadows, highlights, reds, oranges, yellows, greens, blues, purples, face, eyes, background }
    @Generable enum Amount: String, CaseIterable, Codable { case aLittle, normal, aLot }
    @Generable struct Line: Codable {
        @Guide(description: "The tool") var tool: Tool
        @Guide(description: "What it works on: everything, unless they name a part or a color") var part: Part
        @Guide(description: "How much: normal unless they say") var amount: Amount
    }
    @Generable struct Lines { @Guide(description: "One line for each thing they asked for, in the order they said it", .maximumCount(6)) var tools: [Line] }
    @Generable struct Turning { @Guide(description: degreesMeaning, .range(0...180)) var degrees: Int }
    static let degreesMeaning = "The number of degrees they say. 90 for a quarter turn or on its side, 180 for upside down. 0 when they give no number"

    /// Tells one wording of the instructions from another in the log.
    static let tag = String(Darkroom.seed(instructions + blind + sight("")), radix: 36).suffix(3)
    static let instructions = """
        You are a master darkroom printer. A photographer looks at one photo and says what they want. You do it with a few general tools, and you decide how to combine them. Speech recognition may have misheard a word: go by the sound and the sense ("straiten" is straighten, "expand" or "X pan" is xpan, "valve ya" is velvia).

        TOOLS
        Every tool takes a part. You name it, and the app finds it in the photo and does all the measuring. The parts: everything, sky, ground, people, face, eyes, background, shadows, highlights, or only things of one color: reds, oranges, yellows, greens, blues, purples.
        brighter, darker, punchier, softer (contrast), warmer, cooler, strongerColors, palerColors: light and color, on any part.
        straighten: only when they say it is crooked, or what should end up straight, level or lined up. everything goes by the horizon, eyes by the two eyes. The app measures how far.
        turnRight, turnLeft: turn it by hand, when they only say which way or how far, or it is upside down or belongs on its side. swapLeftAndRight: only when they say mirror or flip.
        closer: zoom in, crop tighter, on everything, people, face or eyes.
        square, xpan (very wide), fourByFive, sixteenByNine and so on: crop to that shape. keep: the part the crop must hold, or be centered on: sky, ground, face, eyes. fullPhoto: no crop.
        blackAndWhite, natural, vivid, muted, gritty: looks. The rest are films. noFilm: take the film off.
        stitch: join several photos into one. undo: take back the last change. startOver: back to the original.
        cannot: no tool does it, such as removing or adding things, blurring or writing text. Also when they say NOT to do something.

        HOW TO THINK
        A complaint asks for the opposite: "too dark" means brighter, "too yellow" means cooler, "blown out" means darker highlights.
        Vibrant, colorful or rich is about color: strongerColors. Punchy, flat or hazy is about contrast.
        In black and white, brighter or darker on one color is what a colored filter does. A red filter: darker blues a lot, brighter reds. A yellow filter: darker blues a little. A green filter: brighter greens.
        A mood is a mix of tools: moody is darker and palerColors, dreamy is softer and brighter.
        amount is normal, unless they use a word for it. "a bit", "a little", "a touch", "slightly" is aLittle. "a lot", "much", "really", "way", "nearly black" is aLot.

        EXAMPLES
        "straighten it and give me a square" -> straighten everything; square
        "fix the tilt, brighten the ground and crop it four by five" -> straighten everything; brighter ground normal; fourByFive
        "it's crooked, and darken the sky" -> straighten everything; darker sky normal
        "one eye sits higher than the other, fix that" -> straighten eyes
        "a hair to the right" -> turnRight aLittle
        "the eyes are lost in the dark" -> brighter eyes normal
        "wide crop, his eyes in the center" -> xpan; keep eyes
        "get in tight on the face, and warm it up" -> closer face aLot; warmer face normal
        "the leaves are way too bright, use Velvia" -> darker greens aLot; velvia
        "a touch warmer please" -> warmer everything aLittle
        "I can't see anything in the dark parts" -> brighter shadows normal
        "black and white, as if through a green filter" -> blackAndWhite; brighter greens normal; darker reds normal
        "the red car is too loud" -> palerColors reds normal
        "nine by sixteen and don't lose the grass" -> nineBySixteen; keep ground
        "HP5, softer, and make her face brighter" -> hp5; softer everything normal; brighter face normal
        "get rid of that car" -> cannot
        "no, go back one" -> undo
        """
    /// Added for Gemini when it only gets your words. Guessing at a thing it can't see helps nobody.
    static let blind = """


        YOU DON'T SEE THE PHOTO
        You only get their words. The app itself can find people, faces, eyes, the sky, and the ground (a beach, grass, water, the floor). Anyone they mention is people, however they describe them: "focus on the boy in blue" is closer, part people, name empty. But closer and keep may be about something else in the photo: a house, a dog, the red boat, the thing on the left. Nobody can find that without looking, so say what it is in name, in one to three words, and put no face, people or middle in its place. Speech recognition may have garbled the rest: "a tight crop on the car alone" is closer, with name "car".
        This is only about closer and keep. Light and color work as above, complaints too: "it looks yellow" is cooler, "it looks blue" is warmer.
        name is empty with every other tool, and when they mean something the app can find, the middle, the whole photo or picture, or nothing in particular ("zoom in a bit").
        """
    /// Added when you show it the picture.
    static func sight(_ done: String) -> String { """


        YOU SEE THE PHOTO
        They are showing you the photo as it is now\(done.isEmpty ? "" : ", after these changes: \(done). What you add comes on top of them"). Look at it first: what is it of, what is the light like, what is wrong with it? Then choose the tools, parts and amounts that suit this photo. That matters most when they leave it to you: "make it artistic", "fix it", "make it pop". Then use two or three tools that work together, with a light hand: aLittle or normal, never aLot.
        closer and keep can go by anything you see, not only faces. When they mean one person or one thing, point at it: box_2d is its box [ymin, xmin, ymax, xmax] from 0 to 1000, around all of it, and name is what to call it in one to three words, such as "girl" or "red boat". "Focus on her" means closer on her, with her box, and aLot when others are to be left out: "tight", "only" and "alone" all say so. "Crop around it" is closer too, and then the shape if they name one.
        When they ask for a shape, add keep for what the photo is about, with its box.
        When they are clear, do just what they ask, and nothing more.
        """ }
    static func isShape(_ tool: Tool) -> Bool { Crop(rawValue: tool.rawValue) != nil }
    static func isTurn(_ tool: Tool) -> Bool { tool == .turnRight || tool == .turnLeft }
    /// Two speech engines heard the same words. Where they differ, both are worth knowing.
    static func words(_ said: [String]) -> String { "They said: “\(said.first ?? "")”" + said.dropFirst().map { "\nOr it may have been: “\($0)”" }.joined() }
    /// What speech recognition should be ready for.
    static let vocabulary = NoteParser.vocabulary + ["straighten", "square", "four by five", "sixteen by nine", "make the sky darker", "darker sky", "brighter", "warmer", "cooler", "more contrast", "shadows", "highlights", "eyes level", "her eyes", "the face", "closer", "zoom in", "rotate", "mirror", "background", "undo", "start over", "red filter"]

    /// `spots` are what it pointed at, one for each line, if it saw the picture. `unseen` are the things it would have to see to find.
    static func wishes(_ lines: [Line], degrees: Int, spots: [Spot?] = [], unseen: [String] = []) -> [Wish] {
        // People, sky and ground the app finds by itself. For the rest it's all or nothing: half of it would be done twice once the photo is shown.
        if let thing = zip(lines, unseen).first(where: { ([.closer, .keep].contains($0.tool) || isShape($0.tool)) && [.everything, .background].contains($0.part) && !$1.isEmpty })?.1 { return [.see(thing)] }
        // It sometimes points only once, for "closer" and "keep" together.
        let only = Set(spots.compactMap(\.self)).count == 1 ? spots.compactMap(\.self).first : nil, pointed = lines.enumerated().map { i, line in (line, (spots.indices.contains(i) ? spots[i] : nil) ?? only) }
        // "Sixteen by nine" isn't also the whole photo. And "turn it a bit so it's level" is one wish: how far is measured, not guessed.
        let isCropped = lines.contains { isShape($0.tool) }, isLevel = degrees == 0 && lines.contains { $0.tool == .straighten }
        let kept: [Tweak.Part: Placement] = [.sky: .keepTop, .ground: .keepBottom, .face: .face, .people: .face, .eyes: .eyes]
        // Pointing at something with a shape means: this shape, with that in it.
        let framed = lines.contains { $0.tool == .keep } ? [] : pointed.compactMap { isShape($0.0.tool) ? $0.1 : nil }.prefix(1).map(Wish.hold)
        return pointed.filter { !(isCropped && $0.0.tool == .fullPhoto) && !(isLevel && isTurn($0.0.tool)) }.map { line, spot in
            let part = Tweak.Part(rawValue: line.part.rawValue)!, amount = switch line.amount { case .aLittle: 15; case .normal: 35; case .aLot: 70 }
            func turn(_ knob: Tweak.Knob, _ way: Int) -> Wish { .step(.tune(Tweak(knob, part, way * amount))) }
            if let spot { if line.tool == .closer { return .step(.closeOn(spot, amount)) }; if line.tool == .keep { return .hold(spot) } }
            return switch line.tool {
            case .brighter: turn(.light, 1)
            case .darker: turn(.light, -1)
            case .punchier: turn(.contrast, 1)
            case .softer: turn(.contrast, -1)
            case .warmer: turn(.warmth, 1)
            case .cooler: turn(.warmth, -1)
            case .strongerColors: turn(.color, 1)
            case .palerColors: turn(.color, -1)
            case .straighten: .step([.eyes, .face].contains(part) ? .levelEyes : .straighten)
            // Without a number: a nudge if they said so, or else a quarter turn, as in any photo app.
            case .turnRight, .turnLeft: .step(.turn((line.tool == .turnLeft ? -1 : 1) * (degrees != 0 ? Double(abs(degrees)) : line.amount == .aLittle ? 2 : line.amount == .aLot ? 10 : 90)))
            case .swapLeftAndRight: .step(.mirror)
            case .closer: .step(.closer(part == .people ? .face : [.face, .eyes].contains(part) ? part : .everything, amount))
            case .xpan: .step(.xpan)
            case .fullPhoto: .wholePhoto
            case .keep: .keep(kept[part] ?? .center)
            case .noFilm: .noFilm
            case .stitch: .step(.stitch)
            case .undo: .undo
            case .startOver: .startOver
            case .cannot: .cannot
            default: if let shape = Crop(rawValue: line.tool.rawValue) { .step(.crop(shape)) } else if let film = Film(rawValue: line.tool.rawValue) ?? Mood(rawValue: line.tool.rawValue)?.films[0] { .step(.look(film)) } else { .cannot }
            }
        } + framed
    }
}

extension NoteParser {
    /// Words that can only mean one thing need no model. One word it doesn't know, and it leaves the whole sentence alone:
    /// "keep the sky" is about the crop, but "make the sky darker" isn't.
    func wishes(_ text: String) -> [Wish]? {
        let note = parse(text), words = Set(Self.tokens(text))
        guard note.isClear, !note.cancelled, note.selection == .unspecified, words.isDisjoint(with: ["no", "less"]) else { return nil }
        guard note.placement == .automatic || !words.isDisjoint(with: ["keep"]) else { return nil }
        return note.steps.map(Wish.step) + (note.placement == .automatic ? [] : [.keep(note.placement)])
    }
}

extension AppleTranscriber {
    /// For what you say about the picture on screen.
    public static let forEdits = AppleTranscriber(vocabulary: EditQuestion.vocabulary)
}

/// Apple's model, on the phone. Free, and works offline.
struct PhoneEditReader {
    /// `answer` gets what the model said, before anything is made of it.
    func read(_ said: [String], answer: (String) -> Void = { _ in }) async throws -> [Wish] {
        guard PhoneReader.isReady else { throw ReaderTrouble.noAnswer("Apple's model") }
        // A new session each time, so one request can't color the next. Greedy: the least random setting.
        func ask<T: Generable>(_ instructions: String, _ question: String, _ type: T.Type) async throws -> T {
            try await LanguageModelSession(model: .default, instructions: instructions).respond(to: question, generating: type, options: GenerationOptions(samplingMode: .greedy)).content
        }
        let lines = try await ask(EditQuestion.instructions, EditQuestion.words(said), EditQuestion.Lines.self).tools; var degrees = 0
        if lines.contains(where: { EditQuestion.isTurn($0.tool) }) { degrees = try await ask("How far do they want the photo turned? \(EditQuestion.degreesMeaning), such as for \"a bit\".", said[0], EditQuestion.Turning.self).degrees }
        answer(lines.map { "\($0.tool.rawValue) \($0.part.rawValue) \($0.amount.rawValue)" }.joined(separator: ", ") + (degrees == 0 ? "" : ", \(degrees) degrees"))
        let wishes = EditQuestion.wishes(lines, degrees: degrees)
        return Self.withFilm(said.lazy.compactMap { NoteParser().parse($0).steps.first(where: Self.isFilm) }.first, wishes)
    }
    /// It mixes up films, and puts one on when it's lost. So the film is the one you said in so many words, or none.
    static func withFilm(_ named: Step?, _ wishes: [Wish]) -> [Wish] {
        if wishes.contains(.noFilm) { return wishes }
        let rest = wishes.filter { if case .step(let step) = $0 { !isFilm(step) } else { true } } + (named.map { [.step($0)] } ?? [])
        return rest.isEmpty ? [.cannot] : rest
    }
    private static func isFilm(_ step: Step) -> Bool { if case .look = step { true } else { false } }
}

extension GeminiReader {
    func editRequest(_ said: [String], showing glance: Glance? = nil) throws -> URLRequest {
        typealias Q = EditQuestion
        func choice(_ values: [String], _ what: String) -> [String: Any] { ["type": "string", "enum": values, "description": what] }
        var fields: [String: Any] = [
            "tool": choice(Q.Tool.allCases.map(\.rawValue), "The tool"), "part": choice(Q.Part.allCases.map(\.rawValue), "What it works on: everything, unless they name a part or a color"),
            "amount": choice(Q.Amount.allCases.map(\.rawValue), "How much: normal unless they say"), "degrees": ["type": "integer", "description": "Only for turnRight and turnLeft. \(Q.degreesMeaning)"]] as [String: Any]
        var input: [[String: Any]] = [["type": "text", "text": Q.words(said)]]
        if let glance {
            fields["box_2d"] = ["type": "array", "items": ["type": "integer"], "description": "With closer and keep: the box of the one thing they mean, [ymin, xmin, ymax, xmax], 0 to 1000. Empty with any other tool, or when they mean the whole photo"] as [String: Any]
            fields["name"] = ["type": "string", "description": "What is in the box, in one to three words, or empty"]
            input.insert(["type": "image", "data": glance.jpeg.base64EncodedString(), "mime_type": "image/jpeg"], at: 0)
        } else { fields["name"] = ["type": "string", "description": "With closer and keep: the thing in the photo they mean, in one to three words, if the app can't find it by itself. Or else empty"] }
        let line: [String: Any] = ["type": "object", "required": ["tool", "part", "amount", "degrees", "name"] + (glance == nil ? [] : ["box_2d"]), "properties": fields]
        return try request(system: Q.instructions + (glance.map { Q.sight($0.done) } ?? Q.blind), input: input, schema: ["type": "object", "required": ["tools"], "properties": ["tools": ["type": "array", "items": line]]], within: glance == nil ? 12 : 30)
    }
    func edits(_ said: [String], showing glance: Glance? = nil, answer saidIt: (String) -> Void = { _ in }) async throws -> [Wish] { let json = try await answer(to: editRequest(said, showing: glance)); saidIt(Self.short(json)); return try Self.wishes(from: json, about: glance) }
    /// "straighten eyes normal", or the start of whatever it said instead.
    static func short(_ json: String) -> String {
        guard let all = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], let tools = all["tools"] as? [[String: Any]] else { return "not usable: \(json.prefix(200))" }
        return tools.map { t in ["tool", "part", "amount"].compactMap { t[$0] as? String }.joined(separator: " ") + ((t["degrees"] as? Int).flatMap { $0 == 0 ? nil : " \($0) degrees" } ?? "") + ((t["box_2d"] as? [Int]).flatMap { $0.isEmpty ? nil : ", pointing at the \(t["name"] as? String ?? "?") \($0)" } ?? (t["name"] as? String).flatMap { $0.isEmpty ? nil : ", if it could see the \($0)" } ?? "") }.joined(separator: ", ")
    }
    static func wishes(from json: String, about glance: Glance? = nil) throws -> [Wish] {
        struct Answer: Decodable { struct Turn: Decodable { var degrees: Int?, box_2d: [Double]?, name: String? }; var tools: [EditQuestion.Line], turns: [Turn]; enum Key: CodingKey { case tools }
            init(from decoder: any Decoder) throws { let c = try decoder.container(keyedBy: Key.self); tools = try c.decode([EditQuestion.Line].self, forKey: .tools); turns = try c.decode([Turn].self, forKey: .tools) } }
        guard let a = try? JSONDecoder().decode(Answer.self, from: Data(json.utf8)), a.tools.count <= 12 else { throw ReaderTrouble.noAnswer("Gemini") }
        let degrees = zip(a.tools, a.turns).first { EditQuestion.isTurn($0.0.tool) }?.1.degrees ?? 0
        return EditQuestion.wishes(a.tools, degrees: min(max(degrees, -180), 180), spots: a.turns.map { turn in turn.box_2d.flatMap { glance?.spot($0, turn.name ?? "") } }, unseen: glance == nil ? a.turns.map { Spot.name($0.name ?? "", or: "subject") } : [])
    }
}

extension Darkroom {
    /// What you want done to the picture on screen. Gemini only when you chose it, and then the phone still helps out when there's no signal.
    /// `versions` are what you typed, or what each speech engine heard.
    /// `debug` is a Gemini key, or empty: then the one you didn't pick is asked as well, only for the log, to see which did better.
    /// `glance` is the picture, when you tapped "Say it + photo" or "Show it". Then only Gemini will do: nobody else sees it, and nobody guesses instead.
    public func wishes(_ versions: [String], gemini key: String? = nil, showing glance: Glance? = nil, by model: String = "gemini-3.5-flash-lite", debug spare: String? = nil) async throws -> [Wish] {
        var said: [String] = []; for one in versions.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !one.isEmpty && !said.contains(one) { said.append(one) }
        guard let longest = said.map({ NoteParser.tokens($0).count }).max() else { return [] }
        onEvent?("you said " + said.map { "“\($0)”" }.joined(separator: " or ") + " (prompt \(EditQuestion.tag))")
        // An engine that missed half of it may be left with words that are plain, but not all you said.
        if glance == nil, let known = said.lazy.filter({ NoteParser.tokens($0).count > longest - 2 }).compactMap(parser.wishes).first { onEvent?("plain words, no model needed"); return known }
        // The log says which model it was, also when one had to step in for the other.
        @Sendable func by(_ who: String, _ work: ((String) -> Void) async throws -> [Wish]) async throws -> [Wish] {
            let began = Date.now; func took() -> String { String(format: "%.1f s", Date.now.timeIntervalSince(began)) }
            do { return try await work { onEvent?("\(who) said, in \(took()): \($0)") } } catch { onEvent?("\(who) failed after \(took()): \(Self.kind(of: error))"); throw error }
        }
        let words = said
        @Sendable func apple(_ note: String = "") async throws -> [Wish] { try await by(note + "Apple") { try await PhoneEditReader().read(words, answer: $0) } }
        @Sendable func gemini(_ key: String, _ note: String = "") async throws -> [Wish] { let it = GeminiReader(model: model, key: key); return try await by(note + it.model) { try await it.edits(words, answer: $0) } }
        if let glance {
            guard let key, !key.isEmpty else { throw ReaderTrouble.badKey("Gemini") }
            try Task.checkCancellation()          // you left the photo: then it isn't sent
            onEvent?("showing it the picture"); return try await by(model) { try await GeminiReader(model: model, key: key).edits(words, showing: glance, answer: $0) }
        }
        if let key, !key.isEmpty {
            do { let mine = try await gemini(key); if spare != nil { Task { _ = try? await apple("debug: ") } }; return mine } catch let stop as CancellationError { throw stop } catch { guard let mine = try? await apple() else { throw error }; return mine }
        }
        let mine = try await apple(); if let spare, !spare.isEmpty { Task { _ = try? await gemini(spare, "debug: ") } }
        return mine
    }
    /// "offline", "refused": the kind of trouble, without a word of what was sent or answered.
    static func kind(of error: any Error) -> String { String("\(error)".prefix { $0.isLetter }) }
}
