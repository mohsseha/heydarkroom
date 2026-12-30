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
    static let tag = String(Darkroom.seed(instructions), radix: 36).suffix(3)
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
    static func isTurn(_ tool: String) -> Bool { [Tool.turnRight, .turnLeft].map(\.rawValue).contains(tool) }
    /// Two speech engines heard the same words. Where they differ, both are worth knowing.
    static func words(_ said: [String]) -> String { "They said: “\(said.first ?? "")”" + said.dropFirst().map { "\nOr it may have been: “\($0)”" }.joined() }
    /// What speech recognition should be ready for.
    static let vocabulary = NoteParser.vocabulary + ["straighten", "square", "four by five", "sixteen by nine", "make the sky darker", "darker sky", "brighter", "warmer", "cooler", "more contrast", "shadows", "highlights", "eyes level", "her eyes", "the face", "closer", "zoom in", "rotate", "mirror", "background", "undo", "start over", "red filter", "white balance", "less green", "vignette"]

    /// One thing to do, whoever worked it out.
    struct Ask {
        var tool: String, part: Tweak.Part, amount: Int, degrees = 0.0
        /// What it pointed at, if it saw the picture.
        var spot: Spot?
        /// What it would have to see to find, or empty. Nil: it did see the picture.
        var unseen: String?
        var isShape: Bool { Crop(rawValue: tool) != nil }
        var isThing: Bool { part == .thing || part == .around }
    }
    static func wishes(_ lines: [Line], degrees: Int) -> [Wish] { wishes(lines.map { Ask(tool: $0.tool.rawValue, part: Tweak.Part(rawValue: $0.part.rawValue)!, amount: $0.amount.number, degrees: Double(degrees)) }) }
    static func wishes(_ asks: [Ask]) -> [Wish] {
        func isOne(_ ask: Ask, _ tools: Tool...) -> Bool { tools.map(\.rawValue).contains(ask.tool) }
        // People, sky and ground the app finds by itself. For the rest it's all or nothing: half of it would be done twice once the photo is shown.
        for ask in asks { if let thing = ask.unseen, ask.isThing || ((isOne(ask, .closer, .keep) || ask.isShape) && [.everything, .background].contains(ask.part) && !thing.isEmpty) { return [.see(thing.isEmpty ? "subject" : thing)] } }
        // It sometimes points only once, for "closer" and "keep" together. What's gray is another matter.
        let gray = "whiteBalance", spots = Set(asks.filter { $0.tool != gray }.compactMap(\.spot)), only = spots.count == 1 ? spots.first : nil
        // "Sixteen by nine" isn't also the whole photo. And "turn it a bit so it's level" is one wish: how far is measured, not guessed.
        let isCropped = asks.contains(where: \.isShape), isLevel = asks.contains { isOne($0, .straighten) }
        let kept: [Tweak.Part: Placement] = [.sky: .keepTop, .ground: .keepBottom, .face: .face, .people: .face, .eyes: .eyes]
        // Pointing at something with a shape means: this shape, with that in it.
        let framed = asks.contains { isOne($0, .keep) } ? [] : asks.compactMap { $0.isShape ? $0.spot ?? only : nil }.prefix(1).map(Wish.hold)
        return asks.filter { !(isCropped && isOne($0, .fullPhoto)) && !(isLevel && $0.degrees == 0 && isTurn($0.tool)) }.compactMap { ask -> Wish? in
            let part = ask.part, amount = ask.amount, degrees = min(abs(ask.degrees), 180), spot = ask.spot ?? only
            // A thing nobody pointed at can't be made brighter.
            func turn(_ knob: Tweak.Knob, _ way: Int) -> Wish? { ask.isThing && spot == nil ? nil : .step(.tune(Tweak(knob, part, way * amount, at: ask.isThing ? spot : nil))) }
            switch ask.tool {
            case gray: return .step(.balance(ask.spot))
            case "moreRed": return turn(.red, 1)
            case "lessRed": return turn(.red, -1)
            case "moreGreen": return turn(.green, 1)
            case "lessGreen": return turn(.green, -1)
            case "moreBlue": return turn(.blue, 1)
            case "lessBlue": return turn(.blue, -1)
            default: break
            }
            guard let tool = Tool(rawValue: ask.tool) else { return .cannot }
            if let spot { if tool == .closer { return .step(.closeOn(spot, amount)) }; if tool == .keep { return .hold(spot) } }
            switch tool {
            case .brighter: return turn(.light, 1)
            case .darker: return turn(.light, -1)
            case .punchier: return turn(.contrast, 1)
            case .softer: return turn(.contrast, -1)
            case .warmer: return turn(.warmth, 1)
            case .cooler: return turn(.warmth, -1)
            case .strongerColors: return turn(.color, 1)
            case .palerColors: return turn(.color, -1)
            case .straighten: return .step([.eyes, .face].contains(part) ? .levelEyes : .straighten)
            // Without a number: a nudge if they said so, or else a quarter turn, as in any photo app.
            case .turnRight, .turnLeft: return .step(.turn((tool == .turnLeft ? -1 : 1) * (degrees != 0 ? degrees : amount < 30 ? 2 : amount >= 70 ? 10 : 90)))
            case .swapLeftAndRight: return .step(.mirror)
            case .closer: return .step(.closer(part == .people ? .face : [.face, .eyes].contains(part) ? part : .everything, amount))
            case .xpan: return .step(.xpan)
            case .fullPhoto: return .wholePhoto
            case .keep: return .keep(kept[part] ?? .center)
            case .noFilm: return .noFilm
            case .stitch: return .step(.stitch)
            case .undo: return .undo
            case .startOver: return .startOver
            case .cannot: return .cannot
            default: return if let shape = Crop(rawValue: ask.tool) { .step(.crop(shape)) } else if let film = Film(rawValue: ask.tool) ?? Mood(rawValue: ask.tool)?.films[0] { .step(.look(film)) } else { .cannot }
            }
        } + framed
    }
}
extension EditQuestion.Amount { var number: Int { switch self { case .aLittle: 15; case .normal: 35; case .aLot: 70 } } }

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
    func read(_ said: [String], _ talk: Talk = .init(), answer: (String) -> Void = { _ in }) async throws -> [Wish] {
        guard PhoneReader.isReady else { throw ReaderTrouble.noAnswer("Apple's model") }
        // A new session each time, so one request can't color the next. Greedy: the least random setting.
        func ask<T: Generable>(_ instructions: String, _ question: String, _ type: T.Type) async throws -> T {
            try await LanguageModelSession(model: .default, instructions: instructions).respond(to: question, generating: type, options: GenerationOptions(samplingMode: .greedy)).content
        }
        let lines = try await ask(EditQuestion.instructions, talk.soFar + EditQuestion.words(said), EditQuestion.Lines.self).tools; var degrees = 0
        if lines.contains(where: { EditQuestion.isTurn($0.tool.rawValue) }) { degrees = try await ask("How far do they want the photo turned? \(EditQuestion.degreesMeaning), such as for \"a bit\".", said[0], EditQuestion.Turning.self).degrees }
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

extension Darkroom {
    /// What you want done to the picture on screen. Gemini only when you chose it, and then the phone still helps out when there's no signal.
    /// `versions` are what you typed, or what each speech engine heard. `talk` is what came before.
    /// `debug` is a Gemini key, or empty: then the one you didn't pick is asked as well, only for the log, to see which did better.
    /// `glance` is the picture, when you tapped "Say it + photo" or "Show it". Then only Gemini will do: nobody else sees it, and nobody guesses instead.
    public func advice(_ versions: [String], _ talk: Talk = .init(), gemini key: String? = nil, showing glance: Glance? = nil, by model: String = GeminiModel.light.rawValue, debug spare: String? = nil) async throws -> Advice {
        let said = Self.distinct(versions)
        guard let longest = said.map({ NoteParser.tokens($0).count }).max() else { return Advice(wishes: []) }
        onEvent?("you said " + said.map { "“\($0)”" }.joined(separator: " or ") + " (prompt \(key == nil ? EditQuestion.tag : PhotoEditor.tag))")
        // An engine that missed half of it may be left with words that are plain, but not all you said.
        if glance == nil, let known = said.lazy.filter({ NoteParser.tokens($0).count > longest - 2 }).compactMap(parser.wishes).first { onEvent?("plain words, no model needed"); return Advice(wishes: known, by: "plain words") }
        @Sendable func apple(_ note: String = "") async throws -> Advice {
            try await logged(note + "Apple") { let began = Date.now; var tools = ""; let wishes = try await PhoneEditReader().read(said, talk) { tools = $0 }; return Advice(wishes: wishes, tools: tools, by: "Apple", seconds: Date.now.timeIntervalSince(began)) }
        }
        @Sendable func gemini(_ key: String, _ note: String = "") async throws -> Advice { let it = GeminiReader(model: model, key: key); return try await logged(note + it.model) { try await it.edit(said, talk) } }
        if let glance {
            guard let key, !key.isEmpty else { throw ReaderTrouble.badKey("Gemini") }
            try Task.checkCancellation()          // you left the photo: then it isn't sent
            onEvent?("showing it the picture"); return try await logged(model) { try await GeminiReader(model: model, key: key).edit(said, talk, showing: glance) }
        }
        if let key, !key.isEmpty {
            do { let mine = try await gemini(key); if spare != nil { Task { _ = try? await apple("debug: ") } }; return mine } catch let stop as CancellationError { throw stop } catch { guard let mine = try? await apple() else { throw error }; return mine }
        }
        let mine = try await apple(); if let spare, !spare.isEmpty { Task { _ = try? await gemini(spare, "debug: ") } }
        return mine
    }
    /// It looks at its own work, and says what it would still put right. Nothing at all when it's good.
    /// Part of the same request, for the same photo: only after you showed it, and never once you've left.
    public func check(_ versions: [String], _ talk: Talk, gemini key: String, was before: Glance, now: Glance, by model: String = GeminiModel.light.rawValue) async throws -> Advice {
        try Task.checkCancellation(); onEvent?("showing it what it made")
        return try await logged(model) { try await GeminiReader(model: model, key: key).edit(Self.distinct(versions), talk, showing: now, after: before) }
    }
    public func wishes(_ versions: [String], _ talk: Talk = .init(), gemini key: String? = nil, showing glance: Glance? = nil, by model: String = GeminiModel.light.rawValue, debug spare: String? = nil) async throws -> [Wish] { try await advice(versions, talk, gemini: key, showing: glance, by: model, debug: spare).wishes }

    private static func distinct(_ versions: [String]) -> [String] { versions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.reduce(into: []) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } } }
    /// The log says which model it was, also when one had to step in for the other. What it thought of your photo stays out of it.
    private func logged(_ who: String, _ work: () async throws -> Advice) async throws -> Advice {
        let began = Date.now; func took() -> String { String(format: "%.1f s", Date.now.timeIntervalSince(began)) }
        do { let advice = try await work(); onEvent?("\(who) said, in \(took()): \(advice.tools.isEmpty ? "nothing to do" : advice.tools)"); return advice } catch { onEvent?("\(who) failed after \(took()): \(Self.kind(of: error))"); throw error }
    }
    /// "offline", "refused": the kind of trouble, without a word of what was sent or answered.
    static func kind(of error: any Error) -> String { String("\(error)".prefix { $0.isLetter }) }
}
