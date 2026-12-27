import Foundation
import Testing
@testable import HeyDarkroomCore

@Suite struct ParserTests {
    let parser = NoteParser()

    /// Every example on the app's "How it works" page must really work.
    @Test(arguments: [
        ("Last one, XPan", ParsedNote.Selection.last(1), [Step.xpan]),
        ("Last one, XPan, keep the sky", .last(1), [.xpan]),
        ("Last four, stitch", .last(4), [.stitch]),
        ("Last five, good eyes", .last(5), [.pickEyes]),
        ("Last one, Reala Ace", .last(1), [.look(.realaAce)]),
        ("Last one, vivid", .last(1), [.look(.velvia)]),
        ("Last one, Kodachrome", .last(1), [.look(.kodachrome)]),
        ("Last two, XPan, Ektachrome", .last(2), [.xpan, .look(.ektachrome)]),
        ("Next one, Ektar", .next(1), [.look(.ektar)]),
        ("Last one, natural", .last(1), [.look(.realaAce)]),
        ("Last one, muted", .last(1), [.look(.classicChrome)]),
        ("Last one, gritty", .last(1), [.look(.classicNeg)]),
        ("Last one, black and white", .last(1), [.look(.acros)]),
        ("Last two, HP five", .last(2), [.look(.hp5)]), ("last 2 hp5", .last(2), [.look(.hp5)]), ("Last one, Tri-X, XPan", .last(1), [.xpan, .look(.triX)]), ("last three tri x", .last(3), [.look(.triX)]),
        ("Last one, Acros red", .last(1), [.look(.acrosRed)]), ("last one, Acros with a red filter", .last(1), [.look(.acrosRed)]),
        ("Last one, Classic Chrome", .last(1), [.look(.classicChrome)]),
        ("Next two, XPan", .next(2), [.xpan]),
        ("last four, stitch, XPan, muted", .last(4), [.stitch, .xpan, .look(.classicChrome)]),
    ])
    func examplesInTheAppWork(_ text: String, _ selection: ParsedNote.Selection, _ steps: [Step]) {
        let note = parser.parse(text); #expect(note.selection == selection); #expect(note.steps == steps)
    }

    @Test(arguments: [
        ("Last one, XPan.", ParsedNote.Selection.last(1), [Step.xpan]),
        ("Hey darkroom, last two, stitch, X-Pan, Reala Ace", .last(2), [.stitch, .xpan, .look(.realaAce)]),
        ("those three stitch them", .last(3), [.stitch]),
        ("Last seven, find the good eyes.", .last(7), [.pickEyes]),
        ("last 3 stitch then x pan", .last(3), [.stitch, .xpan]),
        ("XPan classic chrome", .unspecified, [.xpan, .look(.classicChrome)]),
        ("all of those, good eyes", .sinceLastNote, [.pickEyes]),
        ("stitch those", .sinceLastNote, [.stitch]),
        ("XPan, last two, stitch", .last(2), [.stitch, .xpan]),
        ("the last couple, stitch", .last(2), [.stitch]),
        ("Next picture, Reala film.", .next(1), [.look(.realaAce)]),
        ("next two, stitch, XPan", .next(2), [.stitch, .xpan]),
        ("Last twenty, find the good eyes.", .last(20), [.pickEyes]),
        ("merge last 3 images", .last(3), [.stitch]),
        ("make the next one XPan", .next(1), [.xpan]),
    ])
    func understands(_ text: String, _ selection: ParsedNote.Selection, _ steps: [Step]) {
        let note = parser.parse(text)
        #expect(note.unknown == [], "\(text)")
        #expect(note.selection == selection, "\(text)")
        #expect(note.steps == steps, "\(text)")
    }

    @Test func placement() {
        #expect(parser.parse("last one xpan keep the sky").placement == .keepTop)
        #expect(parser.parse("last one xpan less sky").placement == .keepBottom)
        #expect(parser.parse("last one xpan keep the grass").placement == .keepBottom)
        #expect(parser.parse("last one xpan").placement == .automatic)
    }

    /// No lists of mishearings here: words that aren't plain are for a language model, or for you.
    @Test(arguments: ["last one expand", "last to stitch", "last to XPan", "last too, stich, then expand", "last one Asia", "last one Rihanna Ace", "make next picture ruella film", "last one, good ice", "last one Valvia"])
    func neverGuessesAtGarble(_ text: String) { #expect(!parser.parse(text).isClear) }

    /// Anything it can't place must surface, never vanish.
    @Test(arguments: ["last one, clean up the background", "last one don't stitch, XPan", "last one, extend it", "last few, stitch", "last one XPan and make it brighter"])
    func admitsConfusion(_ text: String) {
        #expect(!parser.parse(text).isClear, "\(text)")
    }

    @Test func cancelling() { #expect(parser.parse("never mind").cancelled) }
    @Test func lastFilmWins() { #expect(parser.parse("last one Astia Acros").steps == [.look(.acros)]) }
}

@Suite struct PlannerTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func frame(_ n: Int, _ seconds: Double) -> Frame { Frame(id: "100MSDCF/DSC\(n)", heif: URL(filePath: "/x/DSC\(n).HIF"), capturedAt: t0 + seconds) }
    func clip(_ seconds: Double) -> Clip { Clip(id: "C0001", proxy: URL(filePath: "/x.mp4"), startedAt: t0 + seconds, duration: 4) }
    func plan(_ text: String, _ frames: [Frame], at s: Double, previous: Clip? = nil) -> Outcome {
        Planner().plan(NoteParser().parse(text), transcript: text, clip: clip(s), frames: frames, previousNote: previous)
    }
    func names(_ o: Outcome) -> [String]? { if case .ready(let j) = o { j.frames.map(\.name) } else { nil } }

    @Test func takesTheShotsJustBefore() {
        #expect(names(plan("last two stitch", [frame(1, 0), frame(2, 10), frame(3, 20), frame(4, 60)], at: 30)) == ["DSC2", "DSC3"])
    }
    @Test func nextTakesTheShotsJustAfter() {
        let shots = [frame(1, 0), frame(2, 10), frame(3, 40), frame(4, 50), frame(5, 60)]
        #expect(names(plan("next two stitch", shots, at: 30)) == ["DSC3", "DSC4"])
        #expect(names(plan("next picture xpan", [frame(1, 40)], at: 30)) == ["DSC1"])     // nothing before it
        #expect(names(plan("next three stitch", [frame(1, 0), frame(2, 40)], at: 30)) == nil)
        #expect(names(plan("next one xpan", [frame(1, 0)], at: 30)) == nil)
    }
    @Test func notesMadeLaterUseThePickedPhotos() {
        let parse = NoteParser().parse
        #expect(names(Planner().plan(parse("stitch, xpan"), transcript: "stitch, xpan", id: "app|1", picked: [frame(4, 60), frame(2, 10)])) == ["DSC2", "DSC4"])
        #expect(names(Planner().plan(parse("stitch"), transcript: "stitch", id: "app|2", picked: [frame(4, 60)])) == nil)
    }
    @Test func sameSecondStillCounts() { #expect(names(plan("last one xpan", [frame(1, 5.7)], at: 5)) == ["DSC1"]) }
    @Test func asksWhenThereAreTooFew() {
        guard case .question(let q, _) = plan("last seven good eyes", (1...5).map { frame($0, Double($0)) }, at: 30) else { Issue.record("should ask"); return }
        #expect(q.contains("7") && q.contains("5"))
    }
    @Test func asksWhenPhotosAreHoursApart() {
        guard case .question(_, let suggestion) = plan("last two stitch", [frame(1, 0), frame(2, 90_000)], at: 90_005) else { Issue.record("should ask"); return }
        #expect(suggestion?.frames.count == 2)
    }
    @Test func stitchNeedsACount() { #expect(names(plan("stitch", [frame(1, 0), frame(2, 1)], at: 5)) == nil) }
    @Test func thoseMeansSinceTheLastNote() {
        #expect(names(plan("stitch those", [frame(1, 0), frame(2, 20), frame(3, 21)], at: 30, previous: clip(10))) == ["DSC2", "DSC3"])
    }
}
