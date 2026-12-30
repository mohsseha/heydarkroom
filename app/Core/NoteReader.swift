import AVFoundation
import Foundation
import FoundationModels

// Language models that read the notes. Each gets the same question and gives the same kind of answer, so they can be swapped in Settings.
// A model gets the WORDS of a note, or its SOUND. Never a photo. (The only way to show a picture is to tap "Say it + photo" or "Show it" on the photo screen: Glance.)

/// What there is to go on: what the speech engines wrote, the clip itself, and what was shot around it.
public struct Heard: Sendable {
    public var versions: [String], clip: URL?, timeline: Timeline?
    public init(versions: [String], clip: URL? = nil, timeline: Timeline? = nil) { self.versions = versions; self.clip = clip; self.timeline = timeline }
}
public struct Reading: Sendable, Equatable {
    /// `isSure` false: a guess to offer you, not to act on. `isRequest` false: just a video in which people talk.
    public var said: String, note: ParsedNote, isSure = true, isRequest = true
}
public protocol NoteReader: Sendable {
    /// Listens to the clip itself, so no speech to text is needed first.
    var listens: Bool { get }
    func read(_ heard: Heard) async throws -> Reading
}

/// The backup for when the phone isn't sure what you said, chosen in Settings. Off unless you pick one and give it your own key.
public enum Backup: String, CaseIterable, Sendable {
    case none, claudeLight, claudeHeavy, geminiLight, geminiMiddle, geminiHeavy
    public enum Company: String, Sendable { case claude = "Claude", gemini = "Gemini" }
    public var company: Company? { switch self { case .none: nil; case .claudeLight, .claudeHeavy: .claude; case .geminiLight, .geminiMiddle, .geminiHeavy: .gemini } }
    public var title: String {
        switch self { case .none: "Ask me"; case .claudeLight: "Claude Haiku 5.5"; case .claudeHeavy: "Claude Opus 5.6"; case .geminiLight: GeminiModel.light.title; case .geminiMiddle: GeminiModel.middle.title; case .geminiHeavy: GeminiModel.heavy.title }
    }
    public func reader(key: String?) -> (any NoteReader)? {
        let key = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else { return nil }
        return switch self {
        case .none: nil
        case .claudeLight: ClaudeReader(model: "claude-haiku-5-5", key: key)
        case .claudeHeavy: ClaudeReader(model: "claude-opus-5-6", key: key)
        case .geminiLight: GeminiReader(model: GeminiModel.light.rawValue, key: key)
        case .geminiMiddle: GeminiReader(model: GeminiModel.middle.rawValue, key: key)
        case .geminiHeavy: GeminiReader(model: GeminiModel.heavy.rawValue, key: key)
        }
    }
}

/// Google's own ladder: small and fast, in between, and the strongest.
public enum GeminiModel: String, CaseIterable, Sendable {
    case light = "gemini-3.5-flash-lite", middle = "gemini-helium", heavy = "gemini-4-carbon"
    public var title: String { switch self { case .light: "Gemini 3.5 Flash-Lite"; case .middle: "Gemini Helium"; case .heavy: "Gemini 4 Carbon" } }
    /// As little thinking as each allows: you're standing there waiting.
    var thinking: String { self == .heavy ? "low" : "minimal" }
}

public enum ReaderTrouble: LocalizedError, Equatable {
    case badKey(String), refused(String, String), offline(String), tooSlow(String), noAnswer(String), noSound
    public var errorDescription: String? {
        switch self {
        case .badKey(let who): "\(who) didn't accept the key."
        case .refused(let who, let why): "\(who) said no: \(why)"
        case .offline(let who): "Couldn't reach \(who). Are you online?"
        case .tooSlow(let who): "\(who) took too long to answer."
        case .noAnswer(let who): "\(who) didn't give a usable answer."
        case .noSound: "This clip has no sound."
        }
    }
}

// MARK: The question

enum NoteQuestion {
    @Generable enum Ask: String, CaseIterable, Codable {
        case stitch, xpan, goodEyes, keepSky, keepGround, astia, realaAce, classicChrome, acros, velvia, provia, classicNeg, proNeg, eterna, bleachBypass, kodachrome, ektachrome, ektar, acrosRed, triX, hp5
        case natural, vivid, muted, gritty, blackAndWhite, forgetIt, somethingElse
    }
    struct Answer: Codable { var said: String, meaning: String, isRequest: Bool, sets: [String], count: Int, skip: Int, asks: [Ask], sure: Bool }

    static let wordsPart = """
        THE WORDS. People ramble, hesitate, correct themselves and talk casually. That is normal, and what they want is usually clear. \
        Speech recognition mishears: film names turn into words that sound alike, and numbers run together ("67 of them" is "six, seven of them"). You may get two versions of the same recording: use both.
        """
    static let asksPart = """
        WHAT TO DO, only from this list:
        stitch: join several photos into one bigger picture. Also merge, combine, put together. A panorama made from several photos is stitch, and only stitch
        xpan: crop to a very wide, narrow strip. Only when they say the name XPan (heard as "X pan", "expand", "X pen"), or want ONE single photo made panoramic
        goodEyes: pick the photo where everybody's eyes are open, or the best of several shots of people
        keepSky, keepGround: which part to keep in the strip
        film names: Astia, Reala Ace, Classic Chrome, Acros, Velvia, Provia, Classic Neg, Pro Neg, Eterna, Bleach Bypass, Kodachrome, Ektachrome, Ektar, Acros Red (Acros with a red filter), Tri-X, HP5
        plain looks: natural, vivid, muted, gritty, blackAndWhite
        forgetIt: never mind this note
        somethingElse: they want something that isn't on this list (such as deleting, or making it warmer), or say NOT to do something
        List only what they asked for. Most notes ask for one or two things.
        """
    static let instructions = """
        A photographer talks to their camera. Between photos they record short videos that say what to do with the photos around them. \
        You get what was shot, in order, and what speech recognition heard in one of those videos, marked THIS NOTE. Work out what they want, and exactly which photos they mean.

        \(wordsPart)

        WHICH PHOTOS. The list shows sets of photos, each with a letter, oldest first, with this note in between. Photos in one set were shot quickly one after another, held the same way with the same settings, so they usually show one scene. \
        Give the letters of the sets they mean. "The last photos", "those" or "that set" is about sets just before this note. "The next ones", "coming up" or "I'm about to shoot" is about sets just after it. "Since the last video" is every set between that video and this note. \
        A note is about photos before it unless they say otherwise. Never name sets from both sides. Leave out sets that are almost black, and stray single photos when they talk about many.
        count is how many photos, only when they say an exact number: "the last two" is 2, "that one" is 1. When they are not exact ("a few", "I think six, seven", "all of these", "the set"), count is 0: that means every photo in the sets you name. People often guess low, so go by which set fits, not by the number. \
        skip is how many of the nearest photos to pass over first, nearly always 0. "The one before the last one" is count 1, skip 1.

        \(asksPart)

        isRequest is false for an ordinary video: people talking, singing or playing, with nothing asked about photos. Then asks is empty.
        sure is true when both what to do and which photos are clear. It is false when noise hid a word, two films would fit, or you had to guess.
        """
    static let examples = """

        Examples:
        A: 5 photos in 8 s, held upright / (40 s pause) / B: 4 photos in 6 s, held level / THIS NOTE / C: 1 photo
        "okay so um those last ones I just took, three or four, they're all the same view, can you put them together into one big one"
        -> meaning "Join the last set into one", isRequest true, sets B, count 0, skip 0, asks stitch, sure true
        A: 6 photos in 9 s / THIS NOTE / B: 3 photos in 4 s / (5 min pause) / C: 1 photo
        "right I'm going to take a few now and I want those merged"
        -> meaning "Join the set coming up", isRequest true, sets B, count 0, skip 0, asks stitch, sure true
        A: 2 photos in 1 s / video / B: 5 photos in 9 s / (12 s pause) / C: 3 photos in 4 s / THIS NOTE
        "everything since the last video is one big wide picture"
        -> meaning "Join both sets since the last video", isRequest true, sets B, C, count 0, skip 0, asks stitch, sure true
        A: 8 photos in 40 s / THIS NOTE
        1: "Last two, valve ya, X pen." 2: "Last two Velvia man"
        -> meaning "Velvia and XPan for the last 2", isRequest true, sets A, count 2, skip 0, asks velvia, xpan, sure true
        A: 3 photos in 5 s / THIS NOTE
        "not the last one, the one before that, make it Acros"
        -> meaning "Acros for the second to last photo", isRequest true, sets A, count 1, skip 1, asks acros, sure true
        A: 1 photo / THIS NOTE
        "look at you go wow is that a new bike"
        -> meaning "Somebody is talking to a child", isRequest false, no sets, count 0, skip 0, asks nothing, sure true
        A: 5 photos in 10 s / THIS NOTE
        "get rid of the last two"
        -> meaning "Delete the last 2", isRequest true, sets A, count 2, skip 0, asks somethingElse, sure true
        """
    static func words(_ heard: Heard) -> String {
        let said = heard.versions.enumerated().map { "\($0 + 1): \($1.isEmpty ? "(nothing)" : $1)" }.joined(separator: "\n")
        return (heard.timeline.map { "What was shot, oldest first:\n\($0.text)\n\n" } ?? "") + (said.isEmpty ? "The recording of THIS NOTE is attached. It is short, and nobody has written it down yet. Write down every word in said, from the very first: which photos and how many usually comes first, as in \"last one\", \"last twenty\" or \"next two\"." : "Heard in THIS NOTE\(heard.versions.count > 1 ? " (1 is usually the better version)" : ""):\n\(said)")
    }

    static var schema: [String: Any] {
        ["type": "object", "additionalProperties": false, "required": ["said", "meaning", "isRequest", "sets", "count", "skip", "asks", "sure"], "properties": [
            "said": ["type": "string", "description": "What was really said, with mistakes put right. Empty if nobody spoke"],
            "meaning": ["type": "string", "description": "In a few plain words: what they want, and which photos they mean"],
            "isRequest": ["type": "boolean", "description": "Whether something is asked about photos"],
            "sets": ["type": "array", "items": ["type": "string"], "description": "Letters of the sets of photos they mean"],
            "count": ["type": "integer", "description": "How many photos, only if an exact number was said, else 0"],
            "skip": ["type": "integer", "description": "How many of the nearest photos to pass over, usually 0"],
            "asks": ["type": "array", "items": ["type": "string", "enum": Ask.allCases.map(\.rawValue)], "description": "What was asked for, in the order it was said"],
            "sure": ["type": "boolean", "description": "Whether what to do and which photos are both clear"],
        ] as [String: Any]]
    }

    /// Without a list of what was shot, a number alone means the last so many.
    static func note(sets: [String], count: Int, skip: Int, asks: [Ask], said: String, in timeline: Timeline?) -> ParsedNote {
        var note = ParsedNote(); note.isRough = count < 1
        note.selection = timeline?.selection(sets: sets, count: count, skip: skip) ?? (count > 0 && sets.isEmpty ? .last(count) : .unspecified)
        for ask in asks {
            switch ask {
            case .stitch: note.add(.stitch)
            case .xpan: note.add(.xpan)
            case .goodEyes: note.add(.pickEyes)
            case .keepSky: note.placement = .keepTop
            case .keepGround: note.placement = .keepBottom
            case .forgetIt: note.cancelled = asks.count == 1          // "last three, no sorry, last four, stitch" is not a cancelled note
            case .somethingElse: if !said.isEmpty { note.unknown = [said] }          // nobody spoke: an empty note
            default: if let film = Film(rawValue: ask.rawValue) ?? Mood(rawValue: ask.rawValue)?.films[0] { note.add(.look(film)) }
            }
        }
        note.steps.sort { $0.order < $1.order }
        return note
    }
    /// A model's answer as text, checked against the list above.
    static func reading(from json: String, who: String, in timeline: Timeline?) throws -> Reading {
        guard let a = try? JSONDecoder().decode(Answer.self, from: Data(json.utf8)), (0...999).contains(a.count), (0...999).contains(a.skip) else { throw ReaderTrouble.noAnswer(who) }
        return Reading(said: a.said, note: note(sets: a.sets, count: a.count, skip: a.skip, asks: a.asks, said: a.said, in: timeline), isSure: a.sure, isRequest: a.isRequest)
    }
}

// MARK: This phone

/// The language model that comes with iOS. Nothing to download, free, works offline. It's a small one, so it gets two small questions
/// instead of one big one: what do they want, and are those photos taken or still to come? Then: which of those?
public struct PhoneReader: NoteReader {
    public init() {}
    public let listens = false
    public static var isReady: Bool { SystemLanguageModel.default.isAvailable }

    @Generable enum When: String, CaseIterable { case alreadyTaken, stillToCome }
    @Generable enum HowMany: String, CaseIterable { case exactNumber, roughly, notSaid }
    @Generable struct Wish {
        @Guide(description: "In a few plain words: what they want, and which photos they mean") var meaning: String
        @Guide(description: "Whether something is asked about photos") var isRequest: Bool
        @Guide(description: "Whether the photos they mean were taken already") var when: When
        @Guide(description: "Whether they gave an exact number of photos, a guess, or none") var howMany: HowMany
        @Guide(description: "The number of photos they said, 0 if none", .range(0...200)) var count: Int
        @Guide(description: "What was asked for, in the order it was said", .maximumCount(4)) var asks: [NoteQuestion.Ask]
        @Guide(description: "Whether it is clear what to do") var sure: Bool
    }
    @Generable struct Pick {
        @Guide(description: "In a few plain words: which photos they mean") var reason: String
        @Guide(description: "Letters of the sets they mean", .count(1...6)) var sets: [String]
        @Guide(description: "How many of the nearest photos in those sets to pass over, usually 0", .range(0...20)) var skip: Int
    }
    static let wish = """
        A photographer talks to their camera. Between photos they record short videos that say what to do with the photos around them. \
        You get what speech recognition heard in one of them. Work out what they want.

        \(NoteQuestion.wordsPart)

        \(NoteQuestion.asksPart)

        when: "the last ones", "those", "that set", "I just took", "these are related" is alreadyTaken. "The next ones", "coming up", "I'm going to shoot" is stillToCome. If unclear, alreadyTaken.
        howMany: "the last two" is exactNumber. "I think five", "four or five", "like ten" is roughly. "The last few", "all of these", "this set" is notSaid. "That one", "the last shot" is exactNumber 1.

        Examples:
        "okay so um those ones I just took, three or four, they're all the same view, can you put them together into one big one" -> isRequest true, alreadyTaken, roughly, count 4, asks stitch
        "right I'm going to take a few now and I want those merged" -> isRequest true, stillToCome, notSaid, count 0, asks stitch
        "this whole bunch here should become one long panorama" -> isRequest true, alreadyTaken, notSaid, count 0, asks stitch
        1: "Last two, valve ya, X pen." 2: "Last two Velvia man" -> isRequest true, alreadyTaken, exactNumber, count 2, asks velvia, xpan
        "not the last one, the one before that, make it Acros" -> isRequest true, alreadyTaken, exactNumber, count 1, asks acros
        "look at you go wow is that a new bike" -> isRequest false, alreadyTaken, notSaid, count 0, asks nothing
        "get rid of the last two" -> isRequest true, alreadyTaken, exactNumber, count 2, asks somethingElse
        """
    static let pick = """
        A photographer recorded a voice note about some of their photos. You get the note, and the sets of photos shot around it, each with a letter. Which sets do they mean?
        Photos in one set were shot quickly one after another, held the same way with the same settings, so they usually show one scene.
        Usually it is the set nearest to the note that fits what they say. Take several sets when they mean all of them, such as everything since the last video.
        When they talk about many photos, a set of one or two is not it. People guess numbers low: "six or seven" may well be a set of ten. Never pick a set that is almost black.
        skip is nearly always 0. For "the one before the last one" it is 1.
        """

    public func read(_ heard: Heard) async throws -> Reading {
        guard Self.isReady else { throw ReaderTrouble.noAnswer("Apple's model") }
        // New sessions each time, so one note can't colour the next. Greedy: the least random setting.
        func ask<T: Generable>(_ instructions: String, _ question: String, _ type: T.Type) async throws -> T {
            try await LanguageModelSession(model: .default, instructions: instructions).respond(to: question, generating: type, options: GenerationOptions(samplingMode: .greedy)).content
        }
        let said = heard.versions.first { !$0.isEmpty } ?? "", wish = try await ask(Self.wish, NoteQuestion.words(Heard(versions: heard.versions)), Wish.self)
        let isAhead = wish.when == .stillToCome, count = wish.howMany == .exactNumber ? wish.count : 0
        // XPan is a name: nobody asks for it without saying something like it. A small model likes to add it to any panorama.
        let isNamed = heard.versions.contains { NoteParser.tokens($0).contains { $0.hasPrefix("x") || $0.hasPrefix("ex") } }
        let asks = wish.asks.contains(.stitch) && !isNamed ? wish.asks.filter { $0 != .xpan } : wish.asks
        var note = NoteQuestion.note(sets: [], count: count, skip: 0, asks: asks, said: said, in: nil), isSure = wish.sure
        guard wish.isRequest, note.unknown.isEmpty, !note.cancelled, let timeline = heard.timeline else { return Reading(said: said, note: note, isSure: isSure, isRequest: wish.isRequest) }

        let list = isAhead ? timeline.sides.after : timeline.sides.before, side = timeline.groups.filter { $0.value.isAhead == isAhead }
        if side.isEmpty { note.selection = isAhead ? .next(max(count, 1)) : .last(max(count, 1)); return Reading(said: said, note: note, isSure: isSure) }          // the planner says what's missing
        var sets = Array(side.keys), skip = 0
        if side.count > 1 || count > 0 {
            let order = isAhead ? "The note was recorded first, then these were shot, in this order (the first is nearest to the note):" : "These were shot in this order, and then the note was recorded (the last is nearest to the note):"
            let answer = try await ask(Self.pick, "\(order)\n\(list)\n\nThe note: “\(said)”\nIn short: \(wish.meaning)", Pick.self)
            sets = answer.sets.filter { side[$0.uppercased()] != nil }; skip = count > 0 ? answer.skip : 0
        }
        if let selection = timeline.selection(sets: sets, count: count, skip: skip) { note.selection = selection } else { note.selection = .unspecified; isSure = false }
        return Reading(said: said, note: note, isSure: isSure)
    }
}

// MARK: Claude: gets the words

public struct ClaudeReader: NoteReader {
    let model: String, key: String
    var session = URLSession.shared
    public let listens = false

    func request(_ heard: Heard) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!, timeoutInterval: 30)
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        let body: [String: Any] = ["model": model, "max_tokens": 4000, "system": NoteQuestion.instructions + NoteQuestion.examples, "messages": [["role": "user", "content": NoteQuestion.words(heard)]],
                                   "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": NoteQuestion.schema]]]
        return try request.posting(body)
    }
    public func read(_ heard: Heard) async throws -> Reading {
        let answer = try await session.ask(request(heard), who: "Claude")
        guard answer["stop_reason"] as? String == "end_turn", let text = (answer["content"] as? [[String: Any]])?.last(where: { $0["type"] as? String == "text" })?["text"] as? String
        else { throw ReaderTrouble.noAnswer("Claude") }
        return try NoteQuestion.reading(from: text, who: "Claude", in: heard.timeline)
    }
}

// MARK: Gemini: gets the sound

public struct GeminiReader: NoteReader {
    let model: String, key: String
    var session = URLSession.shared, thinking: String?
    public let listens = true

    func request(_ heard: Heard, sound: Data?) throws -> URLRequest {
        let text: [String: Any] = ["type": "text", "text": NoteQuestion.words(heard)], input = [text] + (sound.map { [["type": "audio", "data": $0.base64EncodedString(), "mime_type": "audio/m4a"]] } ?? [])
        return try request(system: NoteQuestion.instructions + NoteQuestion.examples, input: input, schema: NoteQuestion.schema, within: 40)
    }
    func request(system: String, input: [[String: Any]], schema: [String: Any], within seconds: Double) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")!, timeoutInterval: seconds)
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
        // store: false, so Google doesn't keep the conversation for later turns.
        var body: [String: Any] = ["model": model, "store": false, "system_instruction": system, "input": input, "response_format": ["type": "text", "mime_type": "application/json", "schema": schema]]
        if let level = thinking ?? GeminiModel(rawValue: model)?.thinking { body["generation_config"] = ["thinking_level": level] }
        return try request.posting(body)
    }
    public func read(_ heard: Heard) async throws -> Reading {
        var sound: Data?
        if let clip = heard.clip { sound = try await Self.sound(of: clip) }
        return try NoteQuestion.reading(from: await answer(to: request(heard, sound: sound)), who: "Gemini", in: heard.timeline)
    }
    func answer(to request: URLRequest) async throws -> String {
        let answer = try await session.ask(request, who: "Gemini")
        let steps = (answer["steps"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "model_output" }
        guard let text = steps.last.flatMap({ $0["content"] as? [[String: Any]] })?.last(where: { $0["text"] is String })?["text"] as? String else { throw ReaderTrouble.noAnswer("Gemini") }
        return text
    }
    /// Only the sound of the clip leaves the phone, not its (dark) picture.
    static func sound(of clip: URL) async throws -> Data {
        let asset = AVURLAsset(url: clip)
        // Only the sound track, copied into something new: not when, where or with what camera it was recorded. (Clearing `export.metadata` leaves all that in.)
        let bare = AVMutableComposition()
        guard let track = try await asset.loadTracks(withMediaType: .audio).first, let copy = bare.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw ReaderTrouble.noSound }
        let range = try await track.load(.timeRange); try copy.insertTimeRange(range, of: track, at: range.start)
        guard let export = AVAssetExportSession(asset: bare, presetName: AVAssetExportPresetAppleM4A) else { throw ReaderTrouble.noSound }
        let file = FileManager.default.temporaryDirectory.appending(path: "note-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: file) }
        try await export.export(to: file, as: .m4a)
        return try Data(contentsOf: file)
    }
}

private extension URLRequest {
    func posting(_ body: [String: Any]) throws -> URLRequest {
        var request = self
        request.httpMethod = "POST"; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }
}
private extension URLSession {
    func ask(_ request: URLRequest, who: String) async throws -> [String: Any] {
        let data: Data, response: URLResponse
        do { (data, response) = try await self.data(for: request) } catch let error as URLError where error.code == .cancelled { throw CancellationError() } catch let error as URLError where error.code == .timedOut { throw ReaderTrouble.tooSlow(who) } catch { throw ReaderTrouble.offline(who) }
        let json = try? JSONSerialization.jsonObject(with: data), answer = json as? [String: Any] ?? (json as? [[String: Any]])?.first ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status != 200 else { return answer }
        let why = (answer["error"] as? [String: Any])?["message"] as? String ?? "error \(status)"
        throw [401, 403].contains(status) || why.localizedCaseInsensitiveContains("api key not valid") ? ReaderTrouble.badKey(who) : ReaderTrouble.refused(who, why)
    }
}
