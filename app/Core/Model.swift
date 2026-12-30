import CoreGraphics
import Foundation

/// One press of the shutter. RAW, HEIF and JPEG files with the same name are ONE frame.
public struct Frame: Identifiable, Hashable, Sendable, Codable {
    public let id: String              // "100MSDCF/DSC00123"
    public var raw: URL?
    public var heif: URL?
    public var jpeg: URL?
    public let capturedAt: Date
    public var shot: Shot?
    /// For pictures in Photos: what's there.
    public var versions: Versions?
    /// For pictures in Photos: where Photos says it was taken. You can move or remove that there, so it counts for more than what's in the file.
    public var place: Place?
    public var isInPhotos = false

    /// Camera settings, to see which photos were shot as a set.
    public struct Shot: Hashable, Sendable, Codable {
        public var isUpright = false, lens: Int?, aperture: Double?, iso: Int?, seconds: Double?
        public init(isUpright: Bool = false, lens: Int? = nil, aperture: Double? = nil, iso: Int? = nil, seconds: Double? = nil) { self.isUpright = isUpright; self.lens = lens; self.aperture = aperture; self.iso = iso; self.seconds = seconds }
        /// How much light the settings let in, in stops.
        var stops: Double? { if let aperture, let iso, let seconds, aperture > 0, iso > 0, seconds > 0 { log2(seconds * Double(iso) / (aperture * aperture)) } else { nil } }
    }

    public init(id: String, raw: URL? = nil, heif: URL? = nil, jpeg: URL? = nil, capturedAt: Date, shot: Shot? = nil, versions: Versions? = nil, place: Place? = nil, isInPhotos: Bool = false) {
        self.versions = versions; self.place = place; self.isInPhotos = isInPhotos; self.id = id; self.raw = raw; self.heif = heif; self.jpeg = jpeg; self.capturedAt = capturedAt; self.shot = shot
    }
    public var name: String { id.split(separator: "/").last.map(String.init) ?? id }
    /// The camera's own finished colour first; RAW only when that is all there is.
    public var finished: URL? { heif ?? jpeg ?? raw }
    /// There's a raw and a finished picture, so you can choose which one to work from.
    public var hasBoth: Bool { raw != nil && (heif ?? jpeg) != nil && (versions == nil || versions?.picture != nil) }
    /// Film looks and knobs start from the raw without being told.
    public var prefersRaw: Bool { raw != nil && (versions == nil || versions?.useful != nil) }
    /// What to call the finished picture: "JPG", "HEIC", or "Edited" when you changed it in Photos or it was made here.
    public var pictureName: String { versions.map { $0.isEdited ? "Edited" : $0.picture ?? "HEIC" } ?? (heif != nil ? "HEIC" : "JPG") }

    /// Stable even after the card is formatted and numbering starts again.
    public var key: String { "frame|\(id)|\(Int(capturedAt.timeIntervalSince1970 * 100))" }
    public var files: [URL] { [raw, heif, jpeg].compactMap { $0 } }
}

/// A movie clip on the card. `proxy` is the small copy, which is all we need for a voice note.
public struct Clip: Identifiable, Hashable, Sendable, Codable {
    public let id: String              // "C0001"
    public var main: URL?
    public var proxy: URL?
    public let startedAt: Date
    public let duration: Double

    public init(id: String, main: URL? = nil, proxy: URL? = nil, startedAt: Date, duration: Double) {
        self.id = id; self.main = main; self.proxy = proxy; self.startedAt = startedAt; self.duration = duration
    }
    public var listenTo: URL? { proxy ?? main }
    /// Stable even after the card is formatted and the camera starts again at C0001.
    public var key: String { "\(id)|\(Int(startedAt.timeIntervalSince1970))|\(Int((duration * 10).rounded()))" }
}

public enum Film: String, CaseIterable, Codable, Sendable {
    // In the order the app shows them.
    case astia, realaAce, classicChrome, acros, velvia, provia, classicNeg, proNeg, eterna, bleachBypass, kodachrome, ektachrome, ektar, acrosRed, triX, hp5
    public var title: String {
        switch self {
        case .astia: "Astia"
        case .realaAce: "Reala Ace"
        case .classicChrome: "Classic Chrome"
        case .acros: "Acros"
        case .velvia: "Velvia"
        case .provia: "Provia"
        case .classicNeg: "Classic Neg"
        case .proNeg: "Pro Neg Std"
        case .eterna: "Eterna"
        case .bleachBypass: "Bleach Bypass"
        case .kodachrome: "Kodachrome"
        case .ektachrome: "Ektachrome"
        case .ektar: "Ektar"
        case .acrosRed: "Acros Red"
        case .triX: "Tri-X"
        case .hp5: "HP5"
        }
    }
    public var isMonochrome: Bool { mood == .blackAndWhite }
}

/// The names are too many to choose from. Measured on the same photos they are really five looks, with films much alike inside each:
/// Reala Ace, Provia and Astia differ by about 2, where 2 is only just visible side by side. The first film stands for the look.
public enum Mood: String, CaseIterable, Sendable {
    case natural, vivid, muted, gritty, blackAndWhite
    public var title: String { self == .blackAndWhite ? "B&W" : rawValue.capitalized }
    public var films: [Film] {
        switch self {
        case .natural: [.realaAce, .provia, .astia]
        case .vivid: [.velvia, .kodachrome, .ektachrome, .ektar]
        case .muted: [.classicChrome, .proNeg, .eterna]
        case .gritty: [.classicNeg, .bleachBypass]
        case .blackAndWhite: [.acros, .acrosRed, .triX, .hp5]
        }
    }
    var spoken: [String] { self == .blackAndWhite ? ["black and white", "black white", "b and w", "monochrome"] : [rawValue] }
}
extension Film {
    public var mood: Mood { Mood.allCases.first { $0.films.contains(self) }! }
}

/// A thing in the photo that a model pointed at: its box, in shares of the photo as it was taken, from the bottom left. And what to call it.
public struct Spot: Hashable, Codable, Sendable {
    public var x: Double, y: Double, width: Double, height: Double, name: String
    public init(_ box: CGRect, _ name: String) { x = box.minX; y = box.minY; width = box.width; height = box.height; self.name = name }
    var box: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

public enum Step: Hashable, Codable, Sendable {
    case pickEyes, stitch, xpan, look(Film)
    /// Straighten goes by the horizon, levelEyes by the eyes: both measure how far to turn. Turn is by hand, in degrees, clockwise.
    case straighten, levelEyes, turn(Double), mirror, closer(Tweak.Part, Int), closeOn(Spot, Int), crop(Crop), tune(Tweak)
    /// Takes a color cast out, by something that should be gray or white: what a model pointed at, or what's nearly gray already.
    case balance(Spot?)

    public var title: String {
        switch self {
        case .pickEyes: "Good eyes"
        case .stitch: "Stitch"
        case .xpan: "XPan"
        case .look(let film): film.title
        case .straighten: "Straight"
        case .levelEyes: "Eyes level"
        case .turn: "Turned"
        case .mirror: "Mirrored"
        case .closer(let part, _): part == .everything ? "Closer" : "Closer on the \(part.rawValue)"
        case .closeOn(let spot, _): "Closer on the \(spot.name)"
        case .crop(let shape): shape.title
        case .tune(let tweak): tweak.title
        case .balance: "White balance"
        }
    }
    /// The title with its number, for the log and the command line: "Turned -4".
    public var inDetail: String { switch self { case .tune(let tweak): "\(title) \(tweak.amount)"; case .turn(let degrees): "Turned \(degrees.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US_POSIX"))))"; case .closer(_, let amount), .closeOn(_, let amount): "\(title) \(amount)"; case .balance(let spot?): "\(title) by the \(spot.name)"; default: title } }
    /// As it's written in the name of a finished picture, where a hyphen stands between two steps: "TriX".
    var fileName: String { switch self { case .tune, .balance: "Tuned"; case .closer, .closeOn: "Closer"; case .crop(let shape): shape == .square ? "Square" : "Crop"; default: title.filter { $0.isLetter || $0.isNumber } } }
    /// Moves things in the photo before it's cropped to a shape.
    var isMove: Bool { switch self { case .straighten, .levelEyes, .turn, .mirror, .closer, .closeOn: true; default: false } }
    /// Level by what's in the photo, or turned by hand.
    public var isLeveling: Bool { self == .straighten || self == .levelEyes }
    public var isTurning: Bool { if case .turn = self { true } else { isLeveling } }
    public var isCloser: Bool { switch self { case .closer, .closeOn: true; default: false } }
    /// Changes the photo in a way its file name doesn't tell.
    public var hasDetails: Bool { switch self { case .tune, .balance: true; default: isMove } }
    /// The work always happens in this order, whatever order it was said in.
    var order: Int {
        switch self { case .pickEyes: 0; case .stitch: 1; case .straighten, .levelEyes: 2; case .turn: 3; case .mirror: 4; case .closer, .closeOn: 5; case .xpan, .crop: 6; case .balance: 7; case .tune: 8; case .look: 9 }
    }
}

/// Which part of the photo stays when it's cropped, when you said so.
public enum Placement: String, Codable, Sendable { case automatic, keepTop, keepBottom, center, face, eyes }

/// What you asked for, tied to exact frames.
public struct Job: Identifiable, Hashable, Sendable, Codable {
    public let id: String              // the note's clip key
    public let transcript: String
    public var frames: [Frame]
    public var steps: [Step]
    public var placement: Placement
    /// What a crop is to be centered on, when a model that saw the photo pointed at it.
    public var held: Spot?
    /// What to work from, when you chose it yourself.
    public enum Start: String, Codable, Sendable { case picture, raw }
    public var start: Start?
    public init(id: String, transcript: String = "", frames: [Frame], steps: [Step], placement: Placement = .automatic) {
        self.id = id; self.transcript = transcript; self.frames = frames; self.steps = steps; self.placement = placement
    }
    /// "Last two, XPan" means each of them. Only stitching and picking the best use several photos for one picture.
    public var split: [Job] {
        guard frames.count > 1, !steps.contains(.stitch), !steps.contains(.pickEyes) else { return [self] }
        return frames.map { frame in var one = Job(id: "\(id)#\(frame.id)", transcript: transcript, frames: [frame], steps: steps, placement: placement); one.start = start; one.held = held; return one }
    }
    /// Whether film looks on these photos start from their raws: because you said so, or because that's where they're at their best.
    public func filmsStartFromRaw(_ frames: [Frame]) -> Bool {
        switch start { case .picture: false; case .raw: frames.allSatisfy { $0.raw != nil }; case nil: frames.allSatisfy(\.prefersRaw) }
    }
    /// So does turning a knob: the raw has more light and color to work with.
    public func startsFromRaw(_ frames: [Frame]) -> Bool { (film != nil || !tweaks.isEmpty || balance != nil || start == .raw) && filmsStartFromRaw(frames) }
    /// Whether this picture is to be made from the raws.
    public var startsFromRaw: Bool { startsFromRaw(frames) }

    /// The film look you named, if any.
    public var film: Film? { steps.lazy.compactMap { if case .look(let film) = $0 { film } else { nil } }.last }
}

public enum Outcome: Hashable, Sendable {
    case ready(Job)
    /// Needs you; never guessed, never dropped. `suggestion` is what a plain "yes" would do.
    case question(String, suggestion: Job? = nil)
    case cancelled                     // "never mind"
    case alreadyDone
}

/// One voice note and what became of it.
public struct NoteResult: Identifiable, Hashable, Sendable {
    public let clip: Clip
    public let transcript: String
    public let outcome: Outcome
    public let id: String
    public init(clip: Clip, transcript: String, outcome: Outcome, id: String? = nil) {
        self.clip = clip; self.transcript = transcript; self.outcome = outcome; self.id = id ?? clip.key
    }
}
