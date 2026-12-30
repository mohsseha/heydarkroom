import XCTest

/// Opens the app from its icon, as you would, and does the everyday things with the sample pictures.
@MainActor final class EverydayUITests: AppCase {
    func testOpensReadyToPlay() {
        see(text("Sample pictures"), 30); see(text("16 photos")); see(button("Review 3 voice notes")); keep("home")
        app.terminate(); app.launch(); see(text("Sample pictures"), 30)
    }
    func testHowItWorks() { see(app.buttons["How it works"], 30); app.buttons["How it works"].tap(); see(text("Cover the lens, press record, say what you want")); see(text("Choose MSC, not MTP")); keep("how it works"); app.buttons["Close"].tap(); see(button("Review 3")) }
    func testReviewEverything() {
        let review = button("Review 3 voice notes"); see(review, 30); review.tap()
        for n in 1...3 { see(app.navigationBars["\(n) of 3"]); let k = app.buttons["Keep"]; waitFor("Keep \(n)", k, "isEnabled == true"); keep("voice note \(n)"); k.tap() }
        see(app.navigationBars["Last check"]); keep("last check"); XCTAssert(app.buttons["Save 3 to Photos"].exists); save()
        expectNews("Saved 3 pictures to Photos"); XCTAssertFalse(button("Review").exists); keep("after saving")
        XCTAssertEqual(value("Boudin"), "Saved"); XCTAssertEqual(value("Cole"), "")
    }
    func testEditOnePhoto() {
        open("Monet, Waterloo"); XCTAssertEqual(summary, "As shot"); XCTAssertFalse(app.buttons["Show original"].exists)
        app.buttons["Wide (XPan)"].tap(); let strip = app.otherElements["Panorama strip"]; see(strip, 40); let was = strip.value as? String; keep("wide")
        strip.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: strip.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.95)))
        let moved = strip.value as? String; XCTAssertNotEqual(moved, was)
        app.buttons["Muted"].tap(); XCTAssertEqual(summary, "XPan · Classic Chrome")
        waitFor("developed", button("Save to Photos"), "isEnabled == true"); XCTAssertEqual(strip.value as? String, moved, "the strip stays where I put it"); keep("wide, moved, Classic Chrome")
        app.buttons["Show original"].tap(); see(app.buttons["Show edit"]); XCTAssertFalse(strip.exists); keep("the original"); app.buttons["Show edit"].tap()
        save(); expectNews("Saved 1 picture to Photos"); XCTAssertEqual(value("Monet, Waterloo"), "Saved")
    }
    /// Five looks to choose from; the films that are nearly the same are one more tap away.
    func testNearTwins() {
        open("Monet, Poppy"); for look in ["As shot", "Natural", "Vivid", "Muted", "Gritty", "B&W"] { waitFor("\(look) is on screen", app.buttons[look], "isHittable == true", 3) }          // the page slides in first
        app.buttons["Natural"].tap(); XCTAssertEqual(summary, "Reala Ace"); app.buttons["Natural"].tap(); let astia = button("Astia"); see(astia); keep("near twins"); astia.tap()
        waitFor("changed", app.staticTexts["summary"], "label == 'Astia'"); XCTAssertEqual(app.buttons["Natural"].value as? String, "Astia")
        app.buttons["Vivid"].tap(); XCTAssertEqual(summary, "Velvia"); app.buttons["Vivid"].tap(); for (film, maker) in [("Velvia", "Fujifilm"), ("Kodachrome", "Kodak"), ("Ektachrome", "Kodak"), ("Ektar", "Kodak")] { see(app.buttons[film]); XCTAssertEqual(app.buttons[film].value as? String, maker) }; sleep(1); keep("the vivid ones")
        app.buttons["Kodachrome"].tap(); XCTAssertEqual(summary, "Kodachrome"); XCTAssert(app.buttons["Ektar"].waitForNonExistence(timeout: 5), "the pictures close"); waitFor("developed", button("Save to Photos"), "isEnabled == true"); keep("Kodachrome"); app.buttons["As shot"].tap(); XCTAssertEqual(summary, "As shot")
        app.buttons["B&W"].tap(); XCTAssertEqual(summary, "Acros"); app.buttons["B&W"].tap(); for (film, maker) in [("Acros", "Fujifilm"), ("Acros Red", "Fujifilm"), ("Tri-X", "Kodak"), ("HP5", "Ilford")] { see(app.buttons[film]); XCTAssert(app.buttons[film].isHittable, film); XCTAssertEqual(app.buttons[film].value as? String, maker) }; sleep(1); keep("the black and white ones"); XCTAssertLessThan(app.buttons["HP5"].frame.maxY, app.buttons["B&W"].frame.minY, "above the row, so Save stays in sight")
        app.buttons["Tri-X"].tap(); XCTAssertEqual(summary, "Tri-X"); waitFor("developed", button("Save to Photos"), "isEnabled == true"); sleep(1); keep("Tri-X"); app.buttons["As shot"].tap()
    }
    /// Asks the real services, with made-up keys.
    func testBackupInSettings() {
        see(app.buttons["More"], 30); app.buttons["More"].tap(); app.buttons["Settings"].tap(); see(app.navigationBars["Settings"]); button("Ask me").tap(); button("Apple").tap(); keep("settings")
        let apple = button("Apple"), other = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gemini' AND NOT label CONTAINS 'Flash'")).firstMatch; XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        other.tap(); XCTAssert(other.isSelected); XCTAssertEqual(app.secureTextFields.count, 1, "asks for a key"); keep("Gemini listens"); apple.tap(); XCTAssert(apple.isSelected); XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        for (choice, company) in [("Claude Haiku 5.5", "Claude"), ("Gemini 3.5 Flash-Lite", "Gemini")] {
            sleep(1); button(choice).tap(); XCTAssert(button(choice).isSelected, choice); let key = app.secureTextFields.firstMatch; for _ in 0..<3 where !key.exists || !key.isHittable { app.swipeUp() }; see(key); key.tap(); sleep(1); keep("\(company), a place for the key"); key.typeText("made-up-key"); app.buttons["Check it works"].tap()
            let verdict = app.descendants(matching: .any)["verdict"].firstMatch; see(verdict, 45); XCTAssert(verdict.label.hasPrefix("\(company) didn't accept the key") || verdict.label.hasPrefix("Couldn't reach \(company)"), verdict.label); keep("\(company), wrong key")
            for _ in 0..<4 where !button("Apple").isHittable { app.swipeDown() }
        }
        app.buttons["Close"].tap(); app.terminate(); app.launch(); see(app.buttons["More"], 30); app.buttons["More"].tap(); app.buttons["Settings"].tap()
        let gemini = button("Gemini 3.5 Flash-Lite"); see(gemini); XCTAssert(gemini.isSelected, "remembered"); let none = button("Ask me"); none.tap(); XCTAssert(none.isSelected); XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        // Debug asks both, so Gemini's key can be put in even while the phone listens.
        let debug = app.switches["Debug"]; for _ in 0..<4 where !debug.isHittable { app.swipeUp() }; sleep(1)
        if debug.value as? String == "1" { debug.switches.firstMatch.tap(); waitFor("debug starts off", debug, "value == '0'", 5) }          // left on by a run that was cut short
        debug.switches.firstMatch.tap(); waitFor("debug is on", debug, "value == '1'", 5); keep("debug on")
        for _ in 0..<3 where !app.secureTextFields.firstMatch.exists { app.swipeUp() }; XCTAssertEqual(app.secureTextFields.count, 1, "a place for the key"); keep("debug, a place for the key")
        for _ in 0..<3 where !debug.isHittable { app.swipeDown() }; sleep(1); debug.switches.firstMatch.tap(); waitFor("debug is off", debug, "value == '0'", 5)
    }
    func testClosingThrowsTheEditAway() {
        open("Cole"); app.buttons["B&W"].tap(); waitFor("developed", button("Save to Photos"), "isEnabled == true"); app.buttons["Cancel"].tap()
        see(button("Review 3 voice notes")); XCTAssertEqual(value("Cole"), ""); open("Cole"); XCTAssertEqual(summary, "As shot")
    }
    func testDeleteAndUndo() {
        open("Kandinsky"); app.buttons["Delete"].tap(); expectNews("Deleted 1 photo"); keep("deleted")
        app.buttons["Undo"].tap(); XCTAssert(text("Deleted 1 photo").waitForNonExistence(timeout: 10)); XCTAssertEqual(value("Kandinsky"), "")
        select(["Monet, Boats", "Boudin"]); app.buttons["Delete"].tap(); expectNews("Deleted 2 photos"); XCTAssertEqual(value("Boudin"), "Deleted"); see(button("Review 2 voice notes"), 15, "a note about a deleted photo goes with it")
        open("Boudin"); save(); expectNews("Saved 1 picture"); XCTAssertEqual(value("Boudin"), "Saved", "you can change your mind about a deleted photo")
    }
}

@MainActor final class SeveralUITests: AppCase {
    func testStitch() {
        select(["Coast 4", "Coast 3", "Coast 2", "Coast 1"]); keep("four selected"); app.buttons["Stitch"].tap()
        waitFor("joined", button("Save to Photos"), "isEnabled == true"); XCTAssertEqual(summary, "4 joined"); keep("joined"); XCTAssertFalse(app.buttons["Delete"].exists)
        app.buttons["Joined, wide"].tap(); see(app.otherElements["Panorama strip"], 40); app.buttons["B&W"].tap(); keep("joined, wide, Acros")
        save(); expectNews("Saved 1 picture to Photos")
    }
    func testPhotosThatDontJoin() {
        select(["Monet, Poppy", "Cole"]); app.buttons["Stitch"].tap(); see(app.staticTexts["Couldn't make this one"], 40); XCTAssertFalse(button("Save to Photos").isEnabled); keep("can't be joined")
        button("Keep the 2 photos separate").tap(); XCTAssertEqual(summary, "2 separate"); save(); expectNews("Saved 2 pictures to Photos")
    }
    func testBestOne() {
        select(["Monet, Poppy", "Cole", "Turner"]); app.buttons["Best one"].tap(); waitFor("found", button("Save to Photos"), "isEnabled == true"); keep("best one")
        let other = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Turner' OR label BEGINSWITH 'Cole' OR label BEGINSWITH 'Monet'")).allElementsBoundByIndex.first { $0.isEnabled }!; other.tap()
        waitFor("switched", button("Save to Photos"), "isEnabled == true"); XCTAssert(other.isSelected); save(); expectNews("Saved 1 picture to Photos")
    }
    func testSaveManyAtOnce() {
        app.buttons["Select"].tap(); see(app.buttons["Select all"]); app.buttons["Select all"].tap(); see(app.navigationBars["16 selected"]); XCTAssert(app.buttons["Stitch"].isEnabled, "up to 24 can be joined"); keep("all selected")
        save(); expectNews("Saved 16 pictures to Photos"); see(text("16 saved, 0 left"))
    }
    /// Up close you see the photo you picked, not the one you looked at before it.
    func testBestOfUpClose() {
        select(["Cole", "Turner"]); app.buttons["Stitch"].tap(); see(app.buttons["say"], 20); app.buttons["say"].tap(); let field = app.textFields.firstMatch; see(field); field.typeText("good eyes, Acros"); app.buttons["Do it"].tap()
        waitFor("the best one", button("Save to Photos"), "isEnabled == true", 60); keep("best of two")
        let picture = app.images["picture"], glass = app.scrollViews.containing(.image, identifier: "picture").firstMatch, spinner = app.descendants(matching: .any)["getting closer"]
        func shape() -> Double { picture.frame.width / picture.frame.height }
        func upClose(_ name: String) -> Double {
            let before = shape(); glass.doubleTap(); waitFor("closer", picture, "value != 'Fit'", 5); sleep(1); waitFor("the detail", spinner, "exists == false", 60); sleep(1); keep(name)
            XCTAssertEqual(shape(), before, accuracy: 0.02, "the same photo up close"); return before
        }
        let first = upClose("best of, up close"), others = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Cole' OR label CONTAINS 'Turner'")), other = others.allElementsBoundByIndex.first { !$0.isSelected && $0.isHittable }
        XCTAssertNotNil(other); other?.tap(); waitFor("the other one", button("Save to Photos"), "isEnabled == true", 60); sleep(1)
        if picture.value as? String != "Fit" { glass.doubleTap(); waitFor("back out", picture, "value == 'Fit'", 5) }
        XCTAssertNotEqual(shape(), first, accuracy: 0.03, "two paintings of different shapes"); let second = upClose("the other, up close"); glass.doubleTap(); waitFor("back out", picture, "value == 'Fit'", 5)
        // The same with an XPan strip on it: the strip has to be on the photo you picked.
        app.buttons["Wide (XPan)"].tap(); let strip = app.otherElements["Panorama strip"]; see(strip, 40); waitFor("the strip", button("Save to Photos"), "isEnabled == true", 60); sleep(1); XCTAssertEqual(shape(), second, accuracy: 0.02)
        others.allElementsBoundByIndex.first { !$0.isSelected && $0.isHittable }?.tap(); waitFor("the first one again", button("Save to Photos"), "isEnabled == true", 60); sleep(2); XCTAssertEqual(shape(), first, accuracy: 0.02, "the strip is on the photo you picked"); keep("best of, XPan")
    }
    func testEditEach() {
        select(["Cole", "Turner"]); app.buttons["Edit each"].tap(); see(app.navigationBars["1 of 2"]); app.buttons["Wide (XPan)"].tap()
        waitFor("one", app.buttons["Keep"], "isEnabled == true"); app.buttons["Keep"].tap(); see(app.navigationBars["2 of 2"]); app.buttons["Delete"].tap()
        see(app.navigationBars["Last check"]); see(app.buttons["Save 1, delete 1"]); keep("save one, delete one"); app.buttons["Back"].tap(); see(app.navigationBars["2 of 2"]); app.buttons["Later"].tap(); see(text("1 stays for later")); keep("one kept, one later")
        save(); expectNews("Saved 1 picture to Photos"); XCTAssertEqual(value("Turner"), "")
    }
}

/// The ways it gets used by someone in a hurry.
@MainActor final class RoughUITests: AppCase {
    func testTappingFast() {
        open("Monet, Poppy"); for _ in 0..<3 { for name in ["Wide (XPan)", "Vivid", "Natural", "Full photo", "Muted", "Gritty", "B&W"] { app.buttons[name].tap() } }
        XCTAssertEqual(summary, "Acros"); waitFor("settles", button("Save to Photos"), "isEnabled == true"); XCTAssertFalse(app.descendants(matching: .any)["working"].exists); keep("after fast tapping")
        app.buttons["Wide (XPan)"].tap(); app.buttons["Cancel"].tap(); open("Monet, Poppy"); XCTAssertEqual(summary, "As shot"); save(); expectNews("Saved 1 picture")          // closed while it was still working
    }
    func testSayIt() {
        open("Cole"); XCTAssertFalse(app.buttons["show"].exists, "Apple's model is on the phone, so there's nobody to show it to"); app.buttons["say"].tap(); let field = app.textFields.firstMatch; see(field); field.typeText("XPan, keep the sky, Acros"); app.buttons["Do it"].tap()
        let asked = Date.now; waitFor("done as asked", app.staticTexts["summary"], "label == 'XPan · Acros'", 10); print("SAID AND DONE \(Date.now.timeIntervalSince(asked)) s"); let strip = app.otherElements["Panorama strip"]; see(strip, 40); XCTAssertLessThan(Int((strip.value as? String ?? "").prefix { $0.isNumber }) ?? 99, 15, "the sky is at the top")
        app.buttons["say"].tap(); see(field); field.typeText("blur the background"); app.buttons["Do it"].tap(); see(app.descendants(matching: .any)["problem"], 40); keep("asked for something it can't do")
        XCTAssertEqual(summary, "XPan · Acros", "a request it can't do changes nothing")
    }
    /// What you say goes on top of what's there, the buttons still work, and Undo goes back one step at a time.
    func testSayMore() {
        func say(_ words: String) { app.buttons["say"].tap(); let field = app.textFields.firstMatch; see(field); field.typeText(words); app.buttons["Do it"].tap() }
        func shows(_ words: String, line: UInt = #line) { waitFor(words, app.staticTexts["summary"], "label == '\(words)'", 60, line: line); waitFor("made", button("Save to Photos"), "isEnabled == true", 60, line: line) }
        open("Coast 4"); XCTAssertFalse(app.buttons["Undo"].exists); app.buttons["Vivid"].tap(); shows("Velvia"); say("straiten it and make the sky darker and make it square"); shows("Straight · Square · Darker sky · Velvia"); keep("straight, darker sky, square")
        XCTAssertFalse(app.descendants(matching: .any)["problem"].exists); XCTAssert(app.buttons["Square"].isSelected); XCTAssertFalse(app.buttons["Full photo"].isSelected)
        let crop = app.otherElements["Crop"]; see(crop, 40); let start = crop.value as? String; crop.swipeLeft(velocity: .slow); XCTAssertNotEqual(crop.value as? String, start, "the square can be moved"); keep("moved the square")
        app.buttons["Wide (XPan)"].tap(); shows("Straight · XPan · Darker sky · Velvia"); see(app.otherElements["Panorama strip"], 40); app.buttons["B&W"].tap(); shows("Straight · XPan · Darker sky · Acros"); keep("the buttons still work")
        let undo = app.buttons["Undo"]; undo.tap(); shows("Straight · XPan · Darker sky · Velvia"); undo.tap(); shows("Straight · Square · Darker sky · Velvia"); undo.tap(); shows("Velvia"); undo.tap(); XCTAssertEqual(summary, "As shot"); XCTAssertFalse(undo.exists); keep("all undone")
        say("make the sky darker"); shows("Darker sky"); save(); expectNews("Saved 1 picture to Photos")
    }
    func testSavesOnlyWhatItShows() {
        let review = button("Review 3"); see(review, 30); review.tap(); waitFor("one", app.buttons["Keep"], "isEnabled == true"); app.buttons["Keep"].tap(); see(app.navigationBars["2 of 3"]); app.buttons["Close"].tap(); see(app.buttons["Go to the last check"]); keep("leaving halfway"); app.buttons["Leave without saving"].tap()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Last one, Acros'")).firstMatch; see(card); card.tap(); save(); expectNews("Saved 1 picture to Photos"); see(button("Review 2"))
    }
    func testStoppingHalfway() {
        let review = button("Review 3"); see(review, 30); review.tap(); waitFor("one", app.buttons["Keep"], "isEnabled == true"); app.buttons["Keep"].tap(); see(app.navigationBars["2 of 3"]); app.buttons["Close"].tap()
        app.buttons["Go to the last check"].tap(); see(app.navigationBars["Last check"]); see(text("2 stay for later")); save(); expectNews("Saved 1 picture to Photos"); see(button("Review 2"))
    }
    func testLeavingWhileItSaves() {
        app.buttons["Select"].tap(); app.buttons["Select all"].tap(); save(); XCUIDevice.shared.press(.home); sleep(3); app.activate(); expectNews("Saved 16 pictures to Photos")
    }
    func testSideways() {
        open("Monet, Poppy"); app.buttons["Wide (XPan)"].tap(); see(app.otherElements["Panorama strip"], 40); XCUIDevice.shared.orientation = .landscapeLeft; sleep(2); keep("sideways")
        app.buttons["B&W"].tap(); sleep(1); app.buttons["B&W"].tap(); see(app.buttons["HP5"]); sleep(1); keep("sideways, the black and white ones"); let screen = app.windows.firstMatch.frame; for film in ["Acros", "Acros Red", "Tri-X", "HP5"] { let at = app.buttons[film]; XCTAssert(at.isHittable && screen.contains(at.frame), film); XCTAssertGreaterThan(at.frame.height, 100, "\(film) isn't cut off") }; app.buttons["HP5"].tap(); XCTAssert(app.buttons["Acros Red"].waitForNonExistence(timeout: 5))
        XCTAssertGreaterThan(button("Save to Photos").frame.minX, app.frame.width / 2); XCTAssert(button("Save to Photos").isHittable); XCUIDevice.shared.orientation = .portrait
    }
    func testSwipingThrough() {
        open("Monet, Waterloo"); app.swipeLeft(velocity: .slow); see(app.navigationBars["Cole, Niagara Falls"]); app.swipeRight(velocity: .slow); see(app.navigationBars["Monet, Waterloo Bridge"])
        app.buttons["B&W"].tap(); app.swipeLeft(velocity: .slow); see(app.buttons["Go on without it"], 5, "never leaves an edit by accident"); sleep(1); keep("an edit that isn't saved"); XCTAssert(app.navigationBars["Monet, Waterloo Bridge"].exists)
        let stay = app.buttons["Keep editing"]; if stay.exists { stay.tap() } else { app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.2)).tap() }; XCTAssert(app.buttons["Go on without it"].waitForNonExistence(timeout: 5)); XCTAssertEqual(summary, "Acros")
        app.swipeLeft(velocity: .slow); see(app.buttons["Go on without it"], 5); app.buttons["Go on without it"].tap(); see(app.navigationBars["Cole, Niagara Falls"]); XCTAssertEqual(summary, "As shot")
    }
    /// Back in the grid you're at the photo you ended on, not the one you started from.
    func testTheGridComesAlong() {
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'photo-'")).firstMatch; see(first, 30); let start = first.identifier; reach(String(start.dropFirst(6))).tap(); see(app.buttons["facts"])
        for _ in 0..<12 { app.swipeLeft(velocity: .fast); usleep(400_000) }; sleep(1); let last = app.buttons["facts"].label; XCTAssertNotEqual("photo-" + last, start); app.buttons["Close"].tap()
        waitFor("where I left off", photo(last), "isHittable == true", 5); keep("the grid came along")
    }
}

/// With Gemini picked there are two buttons: one sends your words, the other the picture too. The key is made up, so nothing gets further than Google's door.
@MainActor final class ShowUITests: AppCase {
    override var arguments: [String] { super.arguments + ["-listener", "gemini"] }
    override func setUp() async throws { app.launchEnvironment["GEMINI_KEY"] = "made-up-key"; try await super.setUp() }
    override func tearDown() async throws { app.launchEnvironment["GEMINI_KEY"] = ""; app.launch(); app.terminate() }
    func testShowIt() {
        let shown = app.descendants(matching: .any)["shown"], show = app.buttons["show"], field = app.textFields.firstMatch
        open("Cole"); see(show); waitFor("ready to show", show, "isEnabled == true"); XCTAssertFalse(shown.exists); keep("two buttons")
        app.buttons["say"].tap(); see(field); XCTAssertFalse(shown.exists, "only words"); XCTAssertFalse(text("Gemini sees this photo").exists); keep("say it"); app.buttons["Cancel"].firstMatch.tap()
        show.tap(); see(field); see(text("Gemini sees this photo")); XCTAssert(shown.exists); keep("show it"); app.alerts.buttons["Cancel"].tap(); XCTAssert(shown.waitForNonExistence(timeout: 5), "not shown after all")
        let photo = app.descendants(matching: .any)["picture"].firstMatch; photo.doubleTap(); waitFor("zoomed in", photo, "value != 'Fit'", 10)
        show.tap(); see(field); XCTAssertEqual(photo.value as? String, "Fit", "you see all of what it sees"); app.buttons["Do it"].tap(); XCTAssert(shown.waitForNonExistence(timeout: 5), "said nothing, so nothing is shown"); keep("said nothing")
        app.buttons["Wide (XPan)"].tap(); see(app.otherElements["Panorama strip"], 40); waitFor("ready again", show, "isEnabled == true"); see(app.buttons["Undo"]); keep("an edit, two buttons"); XCUIDevice.shared.orientation = .landscapeLeft; sleep(2); keep("two buttons, sideways"); XCUIDevice.shared.orientation = .portrait; sleep(1)
        show.tap(); see(field); field.typeText("focus on the two people"); app.buttons["Do it"].tap(); see(app.descendants(matching: .any)["problem"], 45); XCTAssert(shown.waitForNonExistence(timeout: 5)); keep("said why not")
        XCTAssertEqual(summary, "XPan", "nobody guessed instead"); XCTAssert(app.buttons["show it"].exists, "one tap tries again")
        app.buttons["Cancel"].tap(); see(app.buttons["Select"])
    }
    /// It can't be done without seeing the photo: then it isn't in the edit, it's said once, and one tap shows the photo with the same words.
    func testShowItAfterAll() {
        let problem = app.descendants(matching: .any).matching(identifier: "problem"), again = app.buttons["show it"], shown = app.descendants(matching: .any)["shown"], field = app.textFields.firstMatch
        func say(_ words: String) { app.buttons["say"].tap(); see(field); field.typeText(words); app.buttons["Do it"].tap() }
        open("Coast 4"); waitFor("ready to show", app.buttons["show"], "isEnabled == true"); say("zoom in on her face"); see(again, 60); keep("no face, so show it?")
        XCTAssertEqual(problem.count, 1); XCTAssert(problem.firstMatch.label.contains("zoom in on her face") && problem.firstMatch.label.contains("Couldn't find a face"), problem.firstMatch.label)
        XCTAssertEqual(summary, "As shot", "what wasn't done isn't listed"); XCTAssertFalse(app.buttons["Undo"].exists, "nothing to undo"); XCTAssertFalse(app.buttons["Show original"].exists); see(app.buttons["Close"])
        again.tap(); waitFor("an answer", problem.firstMatch, "label CONTAINS 'key'", 45); XCTAssert(shown.waitForNonExistence(timeout: 5)); XCTAssertEqual(problem.count, 1); XCTAssert(problem.firstMatch.label.contains("zoom in on her face"), "the same words, not said again"); XCTAssertEqual(summary, "As shot"); keep("showed it, wrong key")
        app.buttons["Vivid"].tap(); waitFor("the film", app.staticTexts["summary"], "label == 'Velvia'"); XCTAssertFalse(again.exists, "you went on, so that's over"); XCTAssertEqual(problem.count, 0)
        // Half of it worked: that half stays, and can be undone.
        say("zoom in on her face and make it square"); waitFor("the half that worked", app.staticTexts["summary"], "label == 'Square · Velvia'", 60); see(again, 30); keep("half of it")
        // You move the crop first, to leave something out. It stays where you put it.
        let strip = app.otherElements["Crop"]; see(strip); let middle = strip.value as? String; strip.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: strip.coordinate(withNormalizedOffset: .init(dx: 0.8, dy: 0.5))); sleep(1); let moved = strip.value as? String; XCTAssertNotEqual(moved, middle); XCTAssert(again.exists, "moving it isn't going on to something else")
        again.tap(); waitFor("an answer", problem.firstMatch, "label CONTAINS 'key'", 45); waitFor("that half is still there", app.staticTexts["summary"], "label == 'Square · Velvia'", 10); see(strip); XCTAssertEqual(strip.value as? String, moved); XCTAssert(again.exists); app.buttons["Undo"].tap(); waitFor("undone", app.staticTexts["summary"], "label == 'Velvia'", 5); XCTAssertFalse(again.exists)
    }
}
/// "Closer" that finds nothing takes nothing away: not where you put the crop, nor how close you were.
@MainActor final class NothingLostUITests: AppCase {
    func testACloserThatFindsNothing() {
        let line = app.staticTexts["summary"], problem = app.descendants(matching: .any)["problem"], field = app.textFields.firstMatch, strip = app.otherElements["Panorama strip"]
        func say(_ words: String) { app.buttons["say"].tap(); see(field); field.typeText(words); app.buttons["Do it"].tap() }
        open("Coast 4"); app.buttons["Wide (XPan)"].tap(); waitFor("XPan", line, "label == 'XPan'"); see(strip, 60); waitFor("made", button("Save to Photos"), "isEnabled == true", 60); let first = strip.value as? String
        strip.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: strip.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.9))); sleep(1); let moved = strip.value as? String; XCTAssertNotEqual(moved, first)
        say("zoom in on her face"); see(problem, 60); XCTAssert(problem.label.contains("Couldn't find a face"), problem.label); waitFor("still there", strip, "value == '\(moved ?? "")'", 5); XCTAssertEqual(summary, "XPan"); keep("the crop stayed")
        say("zoom in on her face and make it black and white"); waitFor("the half that worked", line, "label == 'XPan · Acros'", 60); see(problem, 30); waitFor("still there, too", strip, "value == '\(moved ?? "")'", 5)
        app.buttons["Undo"].tap(); waitFor("one step back", line, "label == 'XPan'", 5); XCTAssertEqual(strip.value as? String, moved)
        app.buttons["Full photo"].tap(); waitFor("whole", line, "label == 'As shot'", 5); say("zoom in a bit"); waitFor("closer", line, "label BEGINSWITH 'Closer'", 60); waitFor("made", button("Save to Photos"), "isEnabled == true", 60); let closer = summary
        say("zoom in on her face"); see(problem, 60); XCTAssert(problem.label.contains("Couldn't find a face"), problem.label); XCTAssertEqual(summary, closer); keep("just as close as before")
        // Tap what was done, and the whole conversation is there. It says what came of each, not what was tried.
        let talk = app.scrollViews["conversation"], turns = app.descendants(matching: .any).matching(identifier: "turn"); line.tap(); see(talk); waitFor("four things said", turns.element(boundBy: 3), "exists == true", 5); keep("the conversation"); XCTAssertFalse(app.buttons["Vivid"].exists, "in place of the films")
        let said = (0..<4).map { turns.element(boundBy: $0).label }; XCTAssert(said[0].contains("zoom in on her face") && said[0].contains("Couldn't find a face") && !said[0].contains("Closer"), said[0]); XCTAssert(said[1].contains("Acros") && said[1].contains("You took this back"), said[1]); XCTAssert(said[2].contains("Closer"), said[2])
        say("brighter"); waitFor("you can go on talking", turns.element(boundBy: 4), "label CONTAINS 'Brighter'", 60); waitFor("made", button("Save to Photos"), "isEnabled == true", 60); keep("still talking"); line.tap(); see(app.buttons["Vivid"]); XCTAssertFalse(talk.exists)
    }
}
/// By voice: the frame is there from the first word until the answer, and not a moment longer.
@MainActor final class ShowTalkingUITests: AppCase {
    override var arguments: [String] { super.arguments + ["-listener", "gemini", "-hear", "focus on the two people"] }
    override func setUp() async throws { app.launchEnvironment["GEMINI_KEY"] = "made-up-key"; try await super.setUp() }
    override func tearDown() async throws { app.launchEnvironment["GEMINI_KEY"] = ""; app.launch(); app.terminate() }
    func testShowAndTalk() {
        let shown = app.descendants(matching: .any)["shown"], done = app.buttons["Done talking"]; open("Cole"); waitFor("ready to show", app.buttons["show"], "isEnabled == true")
        app.buttons["say"].tap(); see(done); XCTAssertFalse(shown.exists, "only words"); app.buttons["Type"].tap(); see(app.textFields.firstMatch); app.alerts.buttons["Cancel"].tap()
        app.buttons["show"].tap(); see(done); app.buttons["Type"].tap(); see(app.textFields.firstMatch); see(text("Gemini sees this photo")); XCTAssert(shown.exists, "typing instead still shows it"); app.alerts.buttons["Cancel"].tap(); XCTAssert(shown.waitForNonExistence(timeout: 5))
        app.buttons["show"].tap(); see(done); XCTAssert(shown.exists); keep("showing and talking")
        for button in ["Wide (XPan)", "Vivid", "B&W"] { app.buttons[button].coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap() }; sleep(1); XCTAssertEqual(summary, "As shot", "while it's shown it stays as it is"); XCTAssert(shown.exists)
        app.buttons["Close"].tap(); open("Cole"); waitFor("ready again", app.buttons["show"], "isEnabled == true"); XCTAssertFalse(shown.exists, "you left, so that's over"); XCTAssertFalse(done.exists); app.buttons["show"].tap(); see(done)
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(2); XCTAssert(shown.exists && done.exists, "turning the phone isn't leaving"); keep("turned while talking"); XCUIDevice.shared.orientation = .portrait; sleep(2); XCTAssert(shown.exists && done.exists); done.tap(); see(app.descendants(matching: .any)["problem"], 45); XCTAssert(shown.waitForNonExistence(timeout: 5)); XCTAssertEqual(summary, "As shot")
    }
}
/// The same with a real key and real answers: TEST_RUNNER_REAL=1, after givekey.sh. The pictures are paintings.
@MainActor final class RealShowUITests: AppCase {
    override var arguments: [String] { super.arguments + ["-listener", "gemini"] }
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment["REAL"] == nil, "Only with a real key."); try await super.setUp() }
    func testItSees() {
        let show = app.buttons["show"], field = app.textFields.firstMatch
        func ask(_ words: String) { waitFor("ready to show", show, "isEnabled == true"); show.tap(); see(field); field.typeText(words); app.buttons["Do it"].tap(); usleep(700_000); keep("asking: \(words)"); XCTAssert(app.descendants(matching: .any)["shown"].waitForNonExistence(timeout: 40)); waitFor("made", button("Save to Photos"), "isEnabled == true", 60) }
        open("Cole"); ask("focus on the two people"); XCTAssert(summary.hasPrefix("Closer on the"), summary); keep("the two people"); app.buttons["Wide (XPan)"].tap(); see(app.otherElements["Panorama strip"], 40); keep("a strip of them"); ask("make it moody"); XCTAssert(summary.contains("Closer on the") && summary.contains("XPan"), summary); keep("moody")
        app.buttons["Undo"].tap(); app.buttons["Undo"].tap(); app.buttons["Undo"].tap(); XCTAssertEqual(summary, "As shot")
    }
    /// It looks at its own work, you can watch and stop it, and "a bit less" is about what you said before. One Undo for each thing you said.
    func testSecondLook() {
        let show = app.buttons["show"], field = app.textFields.firstMatch, line = app.staticTexts["summary"], enough = app.buttons["enough"], shown = app.descendants(matching: .any)["shown"]
        func ask(_ words: String) { waitFor("ready to show", show, "isEnabled == true"); show.tap(); see(field); field.typeText(words); app.buttons["Do it"].tap() }
        open("Cole"); line.tap(); XCTAssertFalse(app.scrollViews["conversation"].exists, "nothing said yet"); ask("make the sky really dark and dramatic"); see(enough, 40); XCTAssertNotEqual(summary, "As shot", "the first try is there while it looks again"); keep("checking its work"); XCTAssert(shown.waitForNonExistence(timeout: 40)); waitFor("made", button("Save to Photos"), "isEnabled == true", 60); let dark = summary; XCTAssert(dark.contains("sky"), dark); keep("dark sky")
        let turns = app.descendants(matching: .any).matching(identifier: "turn"); line.tap(); see(app.scrollViews["conversation"]); sleep(1); keep("the conversation"); XCTAssert(turns.firstMatch.label.contains("Checked"), turns.firstMatch.label); see(show)          // it stays open while you go on
        ask("a bit less of that"); XCTAssert(shown.waitForExistence(timeout: 10)); if enough.waitForExistence(timeout: 30) { enough.tap() }; XCTAssert(shown.waitForNonExistence(timeout: 20)); waitFor("made", button("Save to Photos"), "isEnabled == true", 60); XCTAssert(summary.contains("sky"), "still some of it: \(summary)"); keep("a bit less"); XCTAssertEqual(turns.count, 2)
        app.buttons["Undo"].tap(); waitFor("back to dark", line, "label == '\(dark)'", 10); app.buttons["Undo"].tap(); waitFor("back to the start", line, "label == 'As shot'", 10); XCTAssertFalse(app.buttons["Undo"].exists)
    }
    /// The phone finds nothing level in a misty painting. Gemini sees that it still slopes, and turns it by eye. One Undo takes that back.
    func testHorizonByEye() {
        let show = app.buttons["show"], field = app.textFields.firstMatch, line = app.staticTexts["summary"], shown = app.descendants(matching: .any)["shown"], problem = app.descendants(matching: .any).matching(identifier: "problem")
        func ask(_ words: String) { waitFor("ready to show", show, "isEnabled == true"); show.tap(); see(field); field.typeText(words); app.buttons["Do it"].tap(); XCTAssert(shown.waitForExistence(timeout: 10)); XCTAssert(shown.waitForNonExistence(timeout: 60)); waitFor("made", button("Save to Photos"), "isEnabled == true", 60) }
        app.terminate(); app.launchArguments += ["-debugsListening", "YES"]; app.launch()          // with the details
        open("Monet, Waterloo"); ask("turn it five degrees to the left"); let crooked = summary; XCTAssert(crooked.contains("Turned"), crooked); keep("crooked")
        ask("straighten it, the bridge slopes"); keep("by eye"); XCTAssertEqual(problem.count, 0, "it's done, so nothing is wrong"); line.tap(); sleep(1); keep("how it got level"); XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "turn").count, 2)
        app.buttons["Undo"].tap(); waitFor("one step back", line, "label == '\(crooked)'", 10)
        app.buttons["Undo"].tap(); waitFor("back to the start", line, "label == 'As shot'", 10); XCTAssertFalse(app.buttons["Undo"].exists)
    }
    /// Said without the photo, about a thing in it. One tap, and it's done with the same words.
    func testOneTapShowsIt() {
        let problem = app.descendants(matching: .any)["problem"], again = app.buttons["show it"], field = app.textFields.firstMatch, line = app.staticTexts["summary"]
        open("Cole"); for (words, done) in [("Crop in titan the waterfall, nothing else.", "label == 'Closer on the waterfall'"), ("zoom in on the waterfall and warm it up", "label CONTAINS 'Closer on the waterfall' AND label CONTAINS 'Warmer'")] {
            waitFor("ready", app.buttons["show"], "isEnabled == true"); app.buttons["say"].tap(); see(field); field.typeText(words); app.buttons["Do it"].tap(); see(again, 30); XCTAssert(problem.label.contains("Gemini can't see the waterfall"), problem.label); XCTAssertEqual(summary, "As shot"); XCTAssertFalse(app.buttons["Undo"].exists); keep("can't see it")
            again.tap(); waitFor("done with the same words", line, done, 40); XCTAssertFalse(problem.exists); waitFor("made", button("Save to Photos"), "isEnabled == true", 60); sleep(1); keep("one tap later"); app.buttons["Undo"].tap(); waitFor("one step back", line, "label == 'As shot'", 5)
        }
        // The phone looked for a face and there was none, but the film worked. Seen, it's all done afresh: one step, not two.
        waitFor("ready", app.buttons["show"], "isEnabled == true"); app.buttons["say"].tap(); see(field); field.typeText("get in tight on their faces and make it black and white"); app.buttons["Do it"].tap(); see(again, 30); XCTAssert(problem.label.contains("Couldn't find a face"), problem.label); XCTAssertEqual(summary, "Acros")
        again.tap(); waitFor("all of it", line, "label CONTAINS 'Closer on the' AND label CONTAINS 'Acros'", 40); waitFor("made", button("Save to Photos"), "isEnabled == true", 60); sleep(1); keep("the whole request"); app.buttons["Undo"].tap(); waitFor("one step back", line, "label == 'As shot'", 5); XCTAssertFalse(app.buttons["Undo"].exists)
    }
}

/// The microphone's side of it. The simulator only pretends to listen: the words come from here.
@MainActor final class ListeningUITests: AppCase {
    override var arguments: [String] { super.arguments + ["-hear", "make the sky darker and make it square"] }
    func testListening() {
        open("Coast 4"); let listening = app.buttons["Done talking"]
        app.buttons["say"].tap(); see(listening); keep("listening"); XCTAssertFalse(app.buttons["say"].exists); app.buttons["Type"].tap()
        let field = app.textFields.firstMatch; see(field); XCTAssertFalse(listening.exists); field.typeText("Acros"); app.buttons["Do it"].tap(); waitFor("typed instead", app.staticTexts["summary"], "label == 'Acros'")
        app.buttons["say"].tap(); see(listening); listening.tap(); see(text("“make the sky darker"), 5, "shows what it heard"); keep("what it heard")
        waitFor("done", app.staticTexts["summary"], "label == 'Square · Darker sky · Acros'", 60); XCTAssertFalse(app.descendants(matching: .any)["problem"].exists)
        app.buttons["say"].tap(); see(listening); app.buttons["Cancel"].tap(); see(app.buttons["Select"])
    }
}
/// You tapped, and said nothing.
@MainActor final class SilenceUITests: AppCase {
    override var arguments: [String] { super.arguments + ["-hear", ""] }
    func testSayingNothing() {
        open("Coast 4"); app.buttons["say"].tap(); let done = app.buttons["Done talking"]; see(done); done.tap(); let problem = app.descendants(matching: .any)["problem"]; see(problem, 5); XCTAssertEqual(problem.label, "I didn't hear anything."); keep("said nothing at all"); XCTAssertEqual(summary, "As shot")
        app.buttons["say"].tap(); see(done); XCTAssertFalse(problem.exists, "gone while it listens")
        app.buttons["Type"].tap(); see(app.textFields.firstMatch); app.textFields.firstMatch.typeText("brighter"); app.buttons["Do it"].tap(); waitFor("done", app.staticTexts["summary"], "label == 'Brighter'", 60); app.staticTexts["summary"].tap(); see(app.scrollViews["conversation"]); keep("a short conversation")
        app.buttons["say"].tap(); see(done); done.tap(); see(problem, 5, "also while you're reading the conversation"); app.staticTexts["summary"].tap(); XCTAssertFalse(app.scrollViews["conversation"].exists)
    }
}
/// Text at one of the largest sizes.
@MainActor final class BigTextUITests: AppCase {
    override var arguments: [String] { super.arguments + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] }
    func testStillWorks() {
        see(button("Review 3"), 30); keep("home, big text"); open("Monet, Waterloo"); app.buttons["Wide (XPan)"].tap(); see(app.otherElements["Panorama strip"], 40); keep("photo, big text")
        save(); expectNews("Saved 1 picture"); app.buttons["Select"].tap(); app.buttons["All unsaved"].tap(); keep("select, big text")
    }
}
