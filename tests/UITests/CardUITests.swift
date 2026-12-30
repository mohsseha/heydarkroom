import XCTest

/// Needs a pretend camera card: TEST_RUNNER_CARD=<card> (made by `heydarkroom fixture <card>`).
@MainActor class CardCase: AppCase {
    class var variable: String { "CARD" }
    override var arguments: [String] { ["-fixtureCard", ProcessInfo.processInfo.environment[Self.variable] ?? "", "-scripted", "YES", "-fresh", "YES"] }
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment[Self.variable] == nil, "Set TEST_RUNNER_\(Self.variable) to a pretend card."); try await super.setUp() }
    func reviewAll() -> Int {
        let review = button("Review "); see(review, 60); review.tap(); var n = 0
        if button("Save to Photos").waitForExistence(timeout: 2) { save(); return 1 }
        while !app.navigationBars["Last check"].exists { if !app.buttons["Keep"].isEnabled { _ = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: app.buttons["Keep"])], timeout: 25) }
            // Plain test pictures can't be joined; the app offers to keep them separate.
            let apart = button("Keep the 3 photos separate"); if apart.exists { keep("offers separate photos"); apart.tap(); n += 2 }
            waitFor("Keep", app.buttons["Keep"], "isEnabled == true", 60); app.buttons["Keep"].tap(); n += 1; _ = app.navigationBars["Last check"].waitForExistence(timeout: 1) }
        keep("last check, camera card"); save(); return n
    }
}
@MainActor final class CardUITests: CardCase {
    func testReviewAndSave() { see(button("Review "), 60); keep("home, camera card"); let n = reviewAll(); expectNews("Saved \(n) "); XCTAssertFalse(app.alerts.firstMatch.exists) }
    func testQuestions() {
        see(text("You said the last 20"), 60); keep("questions"); let ignore = app.buttons.matching(NSPredicate(format: "label == 'Ignore'")); let before = ignore.count; ignore.firstMatch.tap()
        waitFor("one fewer", app, "exists == true"); XCTAssert(NSPredicate(format: "count == %d", before - 1).evaluate(with: ignore) || ignore.count == before - 1)
    }
}
@MainActor final class LeftOutUITests: CardCase {
    override var arguments: [String] { super.arguments + ["-refuseOriginals", "YES"] }
    /// The one warning that protects your originals.
    func testSaysWhenAnOriginalWasLeftOut() {
        _ = reviewAll(); let alert = app.alerts["Don't wipe the card yet"]; see(alert, 60); keep("don't wipe the card"); alert.buttons["OK"].tap(); expectNews("Saved")
    }
}
/// An original is left out and another photo fails, both at once. Two alerts would hide each other.
@MainActor final class LeftOutAndFailedUITests: CardCase {
    override var arguments: [String] { super.arguments + ["-refuseOriginals", "YES", "-refusePlain", "YES"] }
    func testSaysBoth() {
        _ = reviewAll(); let alert = app.alerts["Something went wrong"]; see(alert, 60); keep("both troubles in one"); see(text("Don't wipe the card yet")); alert.buttons.firstMatch.tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 3), "only one message")
    }
}
/// Real raws from the camera: TEST_RUNNER_RAWCARD.
@MainActor final class RawCardUITests: CardCase {
    override class var variable: String { "RAWCARD" }
    func testRaw() {
        see(button("Review "), 60); let n = reviewAll(); expectNews("Saved \(n) ")
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-'")).firstMatch.tap(); see(button("Save to Photos"))
        let start = Date(); app.buttons["Natural"].tap(); waitFor("developed", button("Save to Photos"), "isEnabled == true", 60); print("RAW LOOK \(Date().timeIntervalSince(start)) s"); XCTAssertEqual(summary, "Reala Ace · from RAW"); keep("raw, Reala Ace"); save(); expectNews("Saved 1 picture")
    }
}
/// Hundreds of photos: TEST_RUNNER_BIGCARD.
@MainActor final class BigCardUITests: CardCase {
    override class var variable: String { "BIGCARD" }
    func testHundreds() {
        see(text("400 photos"), 60); keep("400 photos"); for _ in 0..<12 { app.swipeUp(velocity: .fast) }; keep("scrolled far"); for _ in 0..<3 { app.swipeDown(velocity: .fast) }
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-'")).allElementsBoundByIndex.first { $0.frame.midY > 200 && $0.frame.midY < 600 }!.tap(); see(button("Save to Photos")); app.buttons["Close"].tap()
        app.buttons["Select"].tap(); app.buttons["Select all"].tap(); see(app.navigationBars["400 selected"]); app.buttons["Cancel"].tap()
    }
}
/// The real Gemini listening to a pretend card's spoken notes: TEST_RUNNER_REAL=1, after one launch with GEMINI_KEY in its environment.
@MainActor final class RealGeminiUITests: CardCase {
    override var arguments: [String] { ["-fixtureCard", ProcessInfo.processInfo.environment["CARD"] ?? "", "-fresh", "YES"] }
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment["REAL"] == nil, "Only with a real key."); try await super.setUp() }
    func testCheckItWorks() {
        see(app.buttons["More"], 60); app.buttons["More"].tap(); app.buttons["Settings"].tap(); XCTAssert(button("Gemini 3.5 Flash-Lite").isSelected); let check = app.buttons["Check it works"]; see(check); check.tap()
        let verdict = app.descendants(matching: .any)["verdict"].firstMatch; see(verdict, 45); XCTAssertEqual(verdict.label, "It works."); keep("a real key works")
    }
    /// Questions first, then a backup set up in Settings: it reads what is open, without starting over.
    func testBackupSetUpLater() {
        func settings(_ choice: String) { see(app.buttons["More"], 60); app.buttons["More"].tap(); app.buttons["Settings"].tap(); button(choice).tap(); app.buttons["Close"].tap() }
        settings("Ask me"); app.terminate(); app.launch(); see(text("I couldn't listen to this note"), 60); XCTAssertFalse(button("Review ").exists); keep("before: only questions")
        settings("Gemini 3.5 Flash-Lite"); see(button("Review 4 voice notes"), 60); XCTAssert(text("I couldn't listen to this note").waitForNonExistence(timeout: 40)); see(text("You said the last 20")); keep("after: Gemini read them")
    }
    func testGeminiListens() {
        see(button("Review "), 90); keep("notes heard by Gemini"); XCTAssertFalse(text("The phone read your notes by itself").exists)
        let n = reviewAll(); expectNews("Saved \(n) ")
    }
}
/// The very first save, when iOS asks: TEST_RUNNER_ASK=1, after `simctl privacy <sim> reset photos-add ai.chbird.heydarkroom`.
@MainActor final class FirstSaveUITests: AppCase {
    func testAsksOnceThenSaves() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["ASK"] == nil, "Only after resetting the permission."); open("Cole"); save()
        let ask = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch; see(ask, 30, "iOS should ask"); keep("iOS asks"); XCTAssert(ask.label.contains("add photos and videos to your photo library"), ask.label)
        ask.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Allow' OR label == 'OK'")).firstMatch.tap(); expectNews("Saved 1 picture to Photos")
        open("Turner"); save(); expectNews("Saved 1 picture to Photos"); XCTAssertFalse(ask.exists, "asks only once")
    }
}
/// Photos switched off in Settings: TEST_RUNNER_DENIED=1, after `simctl privacy <sim> revoke photos-add ai.chbird.heydarkroom`.
@MainActor final class DeniedUITests: AppCase {
    func testSaysHowToFixIt() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["DENIED"] == nil, "Only after switching Photos off."); open("Cole"); save()
        let alert = app.alerts["Photos is switched off"]; see(alert); keep("Photos is switched off"); XCTAssert(alert.buttons["Open Settings"].exists); alert.buttons["Not now"].tap(); XCTAssert(button("Save to Photos").isEnabled, "nothing is lost")
    }
}

/// The closed-eyes page, with every face found counted as a blink (the simulator can't judge eyelids).
@MainActor final class ClosedEyesUITests: AppCase {
    override var arguments: [String] { ["-fixtureCard", ProcessInfo.processInfo.environment["FACECARD"] ?? "", "-scripted", "YES", "-fresh", "YES", "-allBlink", "YES"] }
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment["FACECARD"] == nil, "Set TEST_RUNNER_FACECARD."); try await super.setUp() }
    private func count(_ label: String) -> Int { label.split(separator: " ").compactMap { Int($0) }.first ?? 0 }
    func testLookKeepOneDeleteTheRest() {
        see(app.buttons["Check"], 60, "never starts by itself"); app.buttons["Check"].tap()
        let line = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "with closed eyes")).firstMatch; see(line, 90, "the check should finish"); let n = count(line.label); XCTAssertGreaterThan(n, 2)
        app.buttons["Look"].tap(); see(app.navigationBars["Closed eyes"]); let delete = button("Delete"); see(delete); XCTAssertEqual(count(delete.label), n); sleep(3); keep("closed eyes")
        let cells = app.buttons.matching(NSPredicate(format: "value == %@", "Will be deleted")); let first = cells.firstMatch.label; cells.firstMatch.tap(); waitFor("one spared", delete, "label CONTAINS '\(n - 1)'"); keep("one kept"); delete.tap()
        expectNews("Deleted \(n - 1) photo"); keep("after deleting the blinks"); XCTAssertFalse(app.buttons["Look"].exists, "the one I kept must not come back")
        XCTAssertEqual(value(first), ""); app.buttons["Undo"].tap(); see(app.buttons["Look"], 20, "undo brings them back")
    }
}

/// Four 33 MP photos joined and saved through the app: TEST_RUNNER_WIDECARD. The size in Photos is checked from outside.
@MainActor final class WideUITests: AppCase {
    override var arguments: [String] { ["-fixtureCard", ProcessInfo.processInfo.environment["WIDECARD"] ?? "", "-fresh", "YES"] }
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment["WIDECARD"] == nil, "Set TEST_RUNNER_WIDECARD."); try await super.setUp() }
    func testFullSizePanorama() {
        see(photo("DSC00013"), 60); app.buttons["Select"].tap(); see(app.buttons["Select all"]); app.buttons["Select all"].tap(); app.buttons["Stitch"].tap(); let start = Date()
        waitFor("joined", button("Save to Photos"), "isEnabled == true", 120); print("WIDE preview \(Date().timeIntervalSince(start)) s"); keep("four full-size photos joined")
        app.buttons["Joined, wide"].tap(); waitFor("wide", button("Save to Photos"), "isEnabled == true", 60); let saving = Date(); save(); expectNews("Saved 1 picture to Photos"); print("WIDE save \(Date().timeIntervalSince(saving)) s"); keep("saved")
    }
}
/// A real set of photos that were shaken and refocused: TEST_RUNNER_SHAKYCARD is a card with nothing else on it.
@MainActor final class ShakyCardUITests: AppCase {
    override var arguments: [String] { ["-fixtureCard", ProcessInfo.processInfo.environment["SHAKYCARD"] ?? "", "-fresh", "YES"] }
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment["SHAKYCARD"] == nil, "Set TEST_RUNNER_SHAKYCARD."); try await super.setUp() }
    /// The join is made as asked, and the page says what went wrong while shooting before anything is saved.
    func testSaysWhatWentWrong() {
        see(app.buttons["Select"], 60); app.buttons["Select"].tap(); see(app.buttons["Select all"]); app.buttons["Select all"].tap(); app.buttons["Stitch"].tap()
        see(text("are blurry"), 120); see(text("The focus moved at")); keep("what went wrong"); XCTAssert(button("Save to Photos").isHittable); XCTAssert(button("Show original").isHittable, "the warnings leave room for the buttons")
        // Up close the whole join is made at full size, which is the most this app ever does. Leave halfway, and the next one mustn't wait for it.
        let glass = app.scrollViews.containing(.image, identifier: "picture").firstMatch, spinner = app.descendants(matching: .any)["getting closer"]
        glass.doubleTap(); see(spinner, 10); let start = Date(); waitFor("the join up close", spinner, "exists == false", 150); print("JOIN UP CLOSE \(Date().timeIntervalSince(start)) s"); sleep(1); keep("a join up close")
        // The first two taps came before anyone knew how large the join would be. Two more go as close as it's sharp, and the label is honest: a join this large is made a little smaller.
        let picture = app.images["picture"]; func percent() -> Int { Int((picture.value as? String ?? "").prefix { $0.isNumber }) ?? 0 }
        let first = percent(); see(text("\(first)%"), 5, "the label"); glass.doubleTap(); sleep(2); let second = percent(); print("JOIN AT \(first)%, THEN \(second)%"); see(text("\(second)%"), 5, "the label"); keep("a join, as close as it's sharp")
        XCTAssertGreaterThan(second, first * 2); XCTAssertGreaterThan(second, 60); XCTAssertLessThan(second, 100); glass.doubleTap(); waitFor("back out", picture, "value == 'Fit'", 5); glass.doubleTap(); waitFor("straight in", picture, "value == '\(second) percent'", 5)
        app.buttons["Natural"].tap(); waitFor("film", button("Save to Photos"), "isEnabled == true", 90); see(spinner, 10); app.buttons["Cancel"].firstMatch.tap(); see(app.buttons["Select"], 20)
        let again = Date(); app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-'")).firstMatch.tap(); see(app.buttons["Vivid"]); app.buttons["Vivid"].tap(); waitFor("the next photo", button("Save to Photos"), "isEnabled == true", 60)
        print("NEXT PHOTO AFTER LEAVING \(Date().timeIntervalSince(again)) s"); keep("the next photo")
    }
}
/// Three real raws that join: TEST_RUNNER_FILMCARD is a card with nothing else on it.
@MainActor final class FilmsOnAJoinUITests: CardCase {
    override class var variable: String { "FILMCARD" }
    /// The join is made once, and going from film to film only changes the colours.
    func testFilmAfterFilm() {
        see(app.buttons["Select"], 60); app.buttons["Select"].tap(); see(app.buttons["Select all"]); app.buttons["Select all"].tap(); app.buttons["Stitch"].tap()
        see(app.buttons["Natural"], 60); waitFor("joined", button("Save to Photos"), "isEnabled == true", 90)
        for (i, name) in ["Natural", "Vivid", "B&W"].enumerated() {
            let start = Date(); app.buttons[name].tap(); waitFor(name, button("Save to Photos"), "isEnabled == true", 90); print("FILM \(i + 1) \(Date().timeIntervalSince(start)) s")
        }
        keep("third film on a join"); XCTAssert(summary.contains("3 joined") && summary.contains("Acros"), summary)
        // Changing your mind quickly: the last one asked for is the one that counts.
        for name in ["Natural", "As shot", "Muted", "Vivid"] { app.buttons[name].tap() }
        waitFor("the last one", button("Save to Photos"), "isEnabled == true", 90); XCTAssert(summary.contains("Velvia"), summary); keep("after tapping fast")
        save(); expectNews("Saved ")
    }
}
/// Your own photos, as the app opens. TEST_RUNNER_PHOTOS: the simulator's Photos has been filled, and showing them is allowed.
@MainActor final class PhotosUITests: AppCase {
    override var arguments: [String] { [] }
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment["PHOTOS"] == nil, "Set TEST_RUNNER_PHOTOS."); try await super.setUp() }

    /// Opens on your photos, joins three of them with a film look, and saves. (What was added is counted from outside.)
    func testOpensOnYourPhotos() {
        see(photo(""), 30); XCTAssertFalse(text("Sample pictures").exists); XCTAssertFalse(text("folder inside the card").exists); keep("home, your photos")
        app.buttons["Select"].tap(); see(app.buttons["Cancel"]); XCTAssertFalse(app.buttons["Delete"].isEnabled, "nothing picked yet"); XCTAssertFalse(button("Save").exists)
        let cells = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-'")); see(cells.element(boundBy: 2))
        for i in 0..<3 { cells.element(boundBy: i).tap() }
        keep("picked"); app.buttons["Stitch"].tap(); see(text("3 joined"), 60); waitFor("the join", button("Save to Photos"), "isEnabled == true", 60)
        app.buttons["B&W"].tap(); waitFor("the film", button("Save to Photos"), "isEnabled == true", 60); keep("joined"); XCTAssertFalse(button("Delete").exists)
        save(); expectNews("Saved 1 picture to Photos"); keep("saved")
    }
    /// One photo: nothing to save until you change it.
    func testOnePhoto() {
        let cells = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-'"))
        see(cells.element(boundBy: 5), 30); cells.element(boundBy: 5).tap(); see(button("Already in Photos"))          // not one of the newest three, which the other test joins
        XCTAssertFalse(button("Already in Photos").isEnabled); keep("one photo")
        app.buttons["Vivid"].tap(); waitFor("the film", button("Save to Photos"), "isEnabled == true", 60); keep("one photo, film"); save(); expectNews("Saved 1 picture to Photos")
    }
    /// Deletes exactly four, by the three ways there are, and nothing when you tell iOS no. Never a photo with a raw, or the newest three: other tests need those.
    func testDelete() {
        let cells = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-' AND NOT value CONTAINS 'RAW'")), ios = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        func answer(_ yes: Bool, _ name: String) { see(ios, 20, "iOS should ask"); keep(name); ios.buttons.matching(NSPredicate(format: yes ? "label == 'Delete'" : "label BEGINSWITH 'Don'")).firstMatch.tap(); waitFor("answered", ios, "exists == false") }
        func isGone(_ name: String) { waitFor("\(name) is gone", app.descendants(matching: .any)[name], "exists == false", 20) }
        see(cells.element(boundBy: 5), 30); let all = (0..<min(16, cells.count)).map { cells.element(boundBy: $0).identifier }, names = Array(all.dropFirst(3).filter { name in all.count { $0 == name } == 1 }.prefix(5)); XCTAssertEqual(names.count, 5)          // an edit has the time of its original
        // The one you're looking at. Say no and you still are.
        app.descendants(matching: .any)[names[0]].tap(); see(app.buttons["Delete"]); keep("a photo, with Delete"); app.buttons["Delete"].tap(); answer(false, "iOS asks about one"); see(app.buttons["Delete"]); XCTAssert(app.buttons["Delete"].isEnabled)
        app.buttons["Delete"].tap(); answer(true, "iOS asks again"); expectNews("Deleted 1 photo (in Recently Deleted)"); XCTAssertFalse(app.buttons["Undo"].exists); isGone(names[0]); keep("one deleted")
        // Two at once, one question. Say no and they're still picked.
        app.buttons["Select"].tap(); see(app.buttons["Cancel"]); for name in names[1...2] { app.descendants(matching: .any)[name].tap() }
        keep("two picked"); app.buttons["Delete"].tap(); answer(false, "iOS asks about two"); see(app.navigationBars["2 selected"])
        app.buttons["Delete"].tap(); answer(true, "iOS asks about two again"); expectNews("Deleted 2 photos (in Recently Deleted)"); isGone(names[1]); isGone(names[2]); see(app.descendants(matching: .any)[names[3]])
        // One edited, one deleted: the last screen says so, and the edit is saved first.
        app.buttons["Select"].tap(); see(app.buttons["Cancel"]); for name in names[3...4] { app.descendants(matching: .any)[name].tap() }
        app.buttons["Edit each"].tap(); see(app.navigationBars["1 of 2"]); app.buttons["Delete"].tap(); see(app.navigationBars["2 of 2"]); app.buttons["Vivid"].tap(); waitFor("the film", app.buttons["Keep"], "isEnabled == true", 60); app.buttons["Keep"].tap()
        see(app.navigationBars["Last check"]); see(text("go to Recently Deleted")); keep("last check"); button("Save 1, delete 1").tap(); answer(true, "iOS asks at the end"); expectNews("Saved 1 picture to Photos, deleted 1 photo (in Recently Deleted)"); keep("saved one, deleted one")
    }
}

/// Photos that have a raw say so, and say which version you're looking at. TEST_RUNNER_PAIRS is a folder with two JPGs and their raws, a cropped JPG of one, and an iPhone raw.
@MainActor final class VersionsUITests: AppCase {
    private var folder: String? { ProcessInfo.processInfo.environment["PAIRS"] }
    override var arguments: [String] { ["-addPairs", folder ?? ""] }
    override func setUp() async throws { try XCTSkipIf(folder == nil, "Set TEST_RUNNER_PAIRS."); try await super.setUp() }

    func testSaysWhichVersionYouSee() {
        see(photo(""), 60)
        let cells = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-'")), line = app.staticTexts["summary"], jpg = app.buttons["from-picture"], raw = app.buttons["from-raw"]
        see(cells.element(boundBy: 3)); sleep(2); keep("home with raws")
        XCTAssertEqual((0..<4).map { cells.element(boundBy: $0).value as? String }, ["RAW", "RAW + JPG", "RAW + JPG", "RAW + JPG"])          // the iPhone raw, 09386, 09385, and the crop

        func close() { app.buttons["Cancel"].tap(); waitFor("closed", button("Save to Photos"), "exists == false"); see(app.buttons["Select"]); sleep(1) }
        func film(_ caption: String) { app.buttons["Vivid"].tap(); waitFor("the film", button("Save to Photos"), "isEnabled == true", 60); waitFor(caption, line, "label == '\(caption.replacing("'", with: "\\'"))'", 5) }
        cells.element(boundBy: 1).tap(); waitFor("a pair", jpg, "isSelected == true"); XCTAssertFalse(raw.isSelected); XCTAssertEqual(jpg.label, "JPG"); XCTAssertFalse(button("Already in Photos").isEnabled); keep("a pair")
        let facts = app.buttons["facts"]; waitFor("how it was taken", facts, "value == '135 mm  f/1.8  1/125  ISO 100'"); facts.tap()
        see(text("Sony A7 IV")); see(text("FE 135mm F1.8 GM")); see(text("33 MP · RAW + JPG")); sleep(1); keep("how it was taken"); app.buttons["Already in Photos"].firstMatch.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: -3)).tap()
        waitFor("the card closes", text("Sony A7 IV"), "exists == false")
        // The raw as it is. There's something to save now, and turning the page is still one swipe.
        raw.tap(); waitFor("the raw", raw, "isSelected == true"); waitFor("something to save", button("Save to Photos"), "isEnabled == true", 60); XCTAssertFalse(jpg.isSelected); XCTAssertFalse(button("Show original").exists); sleep(1); keep("a pair, the raw")
        jpg.tap(); see(button("Already in Photos"), 10, "nothing to save"); XCTAssert(jpg.isSelected)
        film("Velvia"); XCTAssertEqual(raw.isSelected, false); sleep(1); keep("a pair, film on the JPG")          // you said JPG, so it stays JPG
        raw.tap(); waitFor("the same film on the raw", button("Save to Photos"), "isEnabled == true", 60); XCTAssert(raw.isSelected); XCTAssertEqual(line.label, "Velvia"); sleep(1); keep("a pair, film")
        sleep(3); app.buttons["Vivid"].tap(); for one in ["Velvia", "Kodachrome", "Ektachrome", "Ektar"] { see(app.buttons[one]) }; sleep(1); keep("a pair, vivid ones")          // from the raw, so in colour though the JPG isn't
        app.buttons["Ektar"].tap(); waitFor("another film", line, "label == 'Ektar'", 60)
        app.buttons["Gritty"].tap(); waitFor("gritty", line, "label == 'Classic Neg'", 60); app.buttons["Gritty"].tap(); see(app.buttons["Bleach Bypass"]); sleep(1); keep("a pair, gritty ones")
        app.buttons["Bleach Bypass"].tap(); waitFor("the other gritty one", line, "label == 'Bleach Bypass'", 60)
        button("Show original").tap(); waitFor("the original", line, "label == 'Original JPG'"); XCTAssert(raw.isSelected, "the edit is still on the raw"); keep("a pair, the original"); button("Show edit").tap(); waitFor("the edit", line, "label == 'Bleach Bypass'"); XCTAssert(raw.isSelected); close()
        cells.element(boundBy: 2).tap(); see(jpg); film("Velvia"); XCTAssert(raw.isSelected, "left alone, a film starts from the raw"); close()

        cells.element(boundBy: 3).tap(); waitFor("an edit", jpg, "label == 'Edited'"); XCTAssert(jpg.isSelected)
        film("Velvia"); XCTAssert(jpg.isSelected, "the raw would undo your edit"); keep("an edited one, film")
        raw.tap(); waitFor("the raw behind it", button("Save to Photos"), "isEnabled == true", 60); XCTAssert(raw.isSelected); keep("an edited one, film on the raw"); close()

        cells.element(boundBy: 0).tap(); waitFor("an iPhone raw", line, "label == 'RAW'"); XCTAssertFalse(raw.exists)
        film("Velvia · from the phone's version"); keep("an iPhone raw, film"); close()

        app.buttons["Select"].tap(); see(app.buttons["Cancel"]); for i in 1...2 { cells.element(boundBy: i).tap() }
        app.buttons["Stitch"].tap(); waitFor("the join", button("Save to Photos"), "isEnabled == true", 60); waitFor("a join", line, "label == '2 joined'"); XCTAssert(jpg.isSelected); keep("a join")
        raw.tap(); waitFor("the raws joined", button("Save to Photos"), "isEnabled == true", 90); XCTAssert(raw.isSelected); keep("a join, raws")
        app.buttons["Vivid"].tap(); waitFor("a join, film", button("Save to Photos"), "isEnabled == true", 90); waitFor("its name", line, "label == '2 joined · Velvia'"); XCTAssert(raw.isSelected); keep("a join, film"); close()
    }
}

/// Looking closely. TEST_RUNNER_PAIRS is only there to say the pairs were added before.
@MainActor final class LoupeUITests: AppCase {
    override var arguments: [String] { [] }
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment["PAIRS"] == nil, "Set TEST_RUNNER_PAIRS."); try await super.setUp() }

    private var cells: XCUIElementQuery { app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-'")) }
    private var pair: XCUIElement { cells.matching(NSPredicate(format: "value CONTAINS 'RAW + JPG'")).firstMatch }
    private var picture: XCUIElement { app.images["picture"] }
    private var glass: XCUIElement { app.scrollViews.containing(.image, identifier: "picture").firstMatch }
    private var spinner: XCUIElement { app.descendants(matching: .any)["getting closer"] }
    private var isAt: String { picture.value as? String ?? "" }
    private func openPair() { see(app.buttons["Select"], 60); see(pair, 15, "no pair in Photos"); pair.tap(); see(picture); XCTAssertEqual(isAt, "Fit"); sleep(2) }
    private func closer() { glass.doubleTap(); sleep(2); print("CLOSER \(isAt)"); waitFor("closer", picture, "value == '100 percent'", 5) }
    private func backOut() { glass.doubleTap(); waitFor("back out", picture, "value == 'Fit'", 5) }
    private func ready(_ what: String) { waitFor(what, button("Save to Photos"), "isEnabled == true", 60) }

    func testZoomStaysWhereYouPutIt() {
        let raw = app.buttons["from-raw"], jpg = app.buttons["from-picture"]
        func detailed(_ name: String) { see(text("100%"), 60, "the real thing"); XCTAssertFalse(spinner.exists); XCTAssertEqual(isAt, "100 percent", name); keep(name) }
        openPair(); closer(); detailed("close, JPG")
        raw.tap(); ready("the raw"); detailed("close, RAW")
        glass.swipeRight(velocity: .slow); sleep(1); XCTAssert(raw.exists, "a drag up close moves the picture, not the page"); XCTAssertEqual(isAt, "100 percent"); keep("close, moved")
        app.buttons["Vivid"].tap(); waitFor("the film", app.staticTexts["summary"], "label == 'Velvia'"); ready("the film"); sleep(1); detailed("close, Velvia")
        button("Show original").tap(); sleep(1); detailed("close, original"); button("Show edit").tap(); detailed("close, Velvia again")

        // One tap: nothing but the photo, just as close. Another brings everything back.
        let small = glass.frame.height; glass.tap(); XCTAssert(button("Save to Photos").waitForNonExistence(timeout: 5)); sleep(1); XCTAssertGreaterThan(glass.frame.height, small * 1.3); XCTAssertEqual(isAt, "100 percent"); XCTAssertFalse(app.buttons["Cancel"].exists); keep("only the photo, close")
        backOut(); sleep(1); keep("only the photo"); glass.tap(); see(button("Save to Photos")); sleep(1); XCTAssertEqual(isAt, "Fit")

        glass.pinch(withScale: 3, velocity: 3); sleep(2); let held = isAt; XCTAssertNotEqual(held, "Fit", "it stays after you let go"); sleep(1); XCTAssertEqual(isAt, held); keep("pinched")
        glass.pinch(withScale: 0.1, velocity: -3); waitFor("pinched back out", picture, "value == 'Fit'", 5)

        // With an XPan strip on it: up close you move the picture, and zoomed out the strip.
        app.buttons["Wide (XPan)"].tap(); let strip = app.otherElements["Panorama strip"]; see(strip, 60); sleep(1); let was = strip.value as? String
        closer(); glass.swipeUp(velocity: .slow); sleep(1); keep("close, strip"); XCTAssertEqual(strip.value as? String, was); backOut()
        strip.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: strip.coordinate(withNormalizedOffset: .init(dx: 0.35, dy: 0.5)))          // an upright photo's strip goes sideways
        XCTAssertNotEqual(strip.value as? String, was); keep("strip moved")
        app.buttons["Full photo"].tap(); app.buttons["As shot"].tap(); jpg.tap(); sleep(1)
        let facts = app.buttons["facts"], title = facts.label
        glass.pinch(withScale: 2.5, velocity: 3); sleep(1); glass.pinch(withScale: 0.1, velocity: -3); sleep(1); glass.pinch(withScale: 0.3, velocity: -2); sleep(1); XCTAssertEqual(facts.label, title, "a pinch never turns the page")
        app.swipeRight(velocity: .slow); waitFor("the next photo", raw, "exists == false", 10)
        app.buttons["Close"].firstMatch.tap(); see(app.buttons["Select"])
    }
    /// What you looked at closely was made at full size already, and that's what gets saved.
    func testSavesWhatYouLookedAt() {
        openPair(); app.buttons["Vivid"].tap(); ready("the film"); closer(); see(text("100%"), 60)
        let start = Date(); save(); expectNews("Saved 1 picture to Photos"); print("SAVED AFTER A CLOSE LOOK \(Date().timeIntervalSince(start)) s")
    }
    /// Whatever you do while it's saving, what you saw when you tapped Save is what's saved.
    func testNothingGetsBetweenYouAndASave() {
        openPair(); app.buttons["from-raw"].tap(); ready("the raw"); save(); app.swipeRight(velocity: .fast)          // no film, so a swipe would turn the page
        expectNews("Saved 1 picture to Photos"); XCTAssertFalse(app.alerts.firstMatch.exists); see(app.buttons["Select"], 10, "the page closes by itself")
        sleep(2); pair.tap(); see(picture); app.buttons["Vivid"].tap(); ready("the film"); glass.doubleTap(); let other = app.buttons["B&W"].coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)), line = app.staticTexts["summary"]
        save(); other.tap(); if line.exists { XCTAssertEqual(line.label, "Velvia", "too late to change it") }; expectNews("Saved 1 picture to Photos")
    }
}

/// The fullest the screen gets: a raw and a JPG to choose from, a shape you asked for, and both buttons to talk to Gemini. Only words are sent here, never the photo.
@MainActor final class PairAndGeminiUITests: AppCase {
    override var arguments: [String] { ["-listener", "gemini"] }
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment["PAIRS"] == nil, "Set TEST_RUNNER_PAIRS."); app.launchEnvironment["GEMINI_KEY"] = "made-up-key"; try await super.setUp() }
    override func tearDown() async throws { app.launchEnvironment["GEMINI_KEY"] = ""; app.launch(); app.terminate() }
    func testEverythingFits() {
        func say(_ words: String) { app.buttons["say"].tap(); let field = app.textFields.firstMatch; see(field); field.typeText(words); app.buttons["Do it"].tap() }
        let pair = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-' AND value CONTAINS 'RAW + JPG'")).firstMatch, again = app.buttons["show it"], line = app.staticTexts["summary"]
        see(app.buttons["Select"], 60); see(pair, 15, "no pair in Photos"); pair.tap(); waitFor("ready to show", app.buttons["show"], "isEnabled == true"); XCTAssertEqual(summary, "As shot"); keep("a pair, untouched")
        say("zoom in on her face"); see(again, 60); XCTAssertEqual(summary, "As shot"); XCTAssertFalse(app.buttons["Undo"].exists); keep("a pair, asks to see it")
        say("square"); waitFor("square", line, "label == 'Square'"); XCTAssertFalse(again.exists); say("zoom in on her face"); see(again, 60); XCTAssertEqual(summary, "Square"); keep("a pair, everything at once")
        func fits(_ how: String) { for name in ["Undo", "Show original", "Full photo", "Wide (XPan)", "Square", "from-picture", "from-raw", "say", "show", "show it"] { let one = app.buttons[name]; XCTAssert(one.exists && one.frame.width > 30 && app.windows.firstMatch.frame.contains(one.frame), "\(name), \(how)") } }
        fits("upright"); XCTAssert(button("Save to Photos").isHittable); XCUIDevice.shared.orientation = .landscapeLeft; sleep(2); keep("a pair, everything, sideways"); XCUIDevice.shared.orientation = .portrait; sleep(1)
        app.buttons["Cancel"].firstMatch.tap(); see(app.buttons["Select"])
    }
}
/// A raw that's still in iCloud. TEST_RUNNER_PAIRS is only there to say the pairs were added before.
@MainActor final class SlowRawUITests: AppCase {
    override var arguments: [String] { ["-slowRaws", "25"] }
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment["PAIRS"] == nil, "Set TEST_RUNNER_PAIRS."); try await super.setUp() }

    func testCancellingASlowRawFreesTheNextPhoto() {
        let cells = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-'")), pill = app.descendants(matching: .any)["working"]
        // Found by their label, whatever else is newer.
        let pair = cells.matching(NSPredicate(format: "value CONTAINS 'RAW + JPG'")).firstMatch, phone = cells.matching(NSPredicate(format: "value == 'RAW'")).firstMatch
        see(app.buttons["Select"], 60); see(pair, 15, "no pair in Photos"); see(phone, 15, "no iPhone raw in Photos")
        pair.tap(); see(app.buttons["Vivid"]); app.buttons["Vivid"].tap()
        see(text("Getting the RAW")); keep("waiting for the raw")
        app.buttons["Cancel"].tap(); waitFor("closed", button("Save to Photos"), "exists == false"); sleep(1)
        phone.tap(); see(app.buttons["Vivid"]); app.buttons["Vivid"].tap()          // an iPhone raw, which films don't start from
        waitFor("the next photo shouldn't wait", button("Save to Photos"), "isEnabled == true", 9); XCTAssertFalse(pill.exists)
        app.buttons["Cancel"].tap(); waitFor("closed", button("Save to Photos"), "exists == false"); sleep(1)
        pair.tap(); see(app.buttons["Vivid"]); app.buttons["Vivid"].tap(); see(text("Getting the RAW"))          // asked for again, and this time you stay
        waitFor("the raw arrives", button("Save to Photos"), "isEnabled == true", 45); XCTAssert(app.buttons["from-raw"].isSelected); keep("the raw arrived")
    }
}

/// Saves an edit of three photos: one between two others that know where they were, one that knows itself, and an iPhone raw. (A script looks at what ended up in Photos.)
@MainActor final class PlaceUITests: AppCase {
    private var folder: String? { ProcessInfo.processInfo.environment["RAWALONE"] }
    override var arguments: [String] { ["-addPairs", folder ?? ""] }
    override func setUp() async throws { try XCTSkipIf(folder == nil, "Set TEST_RUNNER_RAWALONE."); try await super.setUp() }

    func testKeepsWhatThePhotoKnew() {
        let cells = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-'")); see(cells.element(boundBy: 3), 60); sleep(2); keep("home")
        XCTAssertEqual(cells.element(boundBy: 0).value as? String, "RAW")
        func edit(_ i: Int, _ film: String) {
            cells.element(boundBy: i).tap(); see(app.buttons[film]); app.buttons[film].tap(); waitFor("the film", button("Save to Photos"), "isEnabled == true", 60)
            save(); expectNews("Saved 1 picture to Photos"); see(app.buttons["Select"], 30); sleep(3)
        }
        func fill(_ isOn: Bool) {
            app.buttons["More"].tap(); app.buttons["Settings"].tap(); let one = app.switches["Fill in missing places"]; see(one)
            if (one.value as? String == "1") != isOn { one.switches.firstMatch.tap() }; waitFor("the switch", one, "value == '\(isOn ? 1 : 0)'", 5); keep("settings, \(isOn)")
            app.buttons["Close"].tap(); see(app.buttons["Select"]); sleep(1)
        }
        fill(false); edit(2, "B&W"); fill(true)          // first without a place, then with one
        // Oldest first: an edit has its photo's date, so it lands behind the ones still to do.
        for i in [2, 1, 0] { edit(i, "Vivid") }
    }
}
