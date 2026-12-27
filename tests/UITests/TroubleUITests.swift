import XCTest

/// Things that go wrong when you're out.
@MainActor final class UnpluggedUITests: AppCase {
    private let card = FileManager.default.temporaryDirectory.appending(path: "unplug-\(UUID().uuidString)")
    override var arguments: [String] { ["-fixtureCard", card.path, "-scripted", "YES", "-fresh", "YES"] }
    override func setUp() async throws {
        guard let from = ProcessInfo.processInfo.environment["CARD"] else { throw XCTSkip("Set TEST_RUNNER_CARD to a pretend card.") }
        try FileManager.default.copyItem(at: URL(filePath: from), to: card); try await super.setUp()
    }
    /// The cable comes out while you're editing, and goes back in.
    func testCableComesOut() throws {
        let dcim = card.appending(path: "DCIM"), away = card.appending(path: "gone"); defer { try? FileManager.default.removeItem(at: card) }
        find("DSC00006", 60); open("DSC00006"); try FileManager.default.moveItem(at: dcim, to: away)
        app.buttons["Natural"].tap(); see(app.staticTexts["Couldn't make this one"], 30); see(text("Check the cable")); keep("unplugged while editing"); XCTAssertFalse(button("Save to Photos").isEnabled)
        try FileManager.default.moveItem(at: away, to: dcim); app.buttons["Try again"].tap(); waitFor("works again", button("Save to Photos"), "isEnabled == true"); try FileManager.default.moveItem(at: dcim, to: away)
        app.buttons["Cancel"].tap(); app.buttons["Select"].tap(); see(app.buttons["Select all"]); app.buttons["Select all"].tap(); save(); let alert = app.alerts.firstMatch; see(alert, 60, "must say it failed"); see(text("Check the cable")); keep("unplugged while saving"); alert.buttons.firstMatch.tap()
        XCTAssertFalse(text("Saved 6").exists); try FileManager.default.moveItem(at: away, to: dcim)
        app.buttons["Select"].tap(); app.buttons["Select all"].tap(); save(); expectNews("Saved 6 pictures to Photos")
    }
}
@MainActor final class KilledUITests: AppCase {
    private let ledger = UUID().uuidString
    override var arguments: [String] { ["-fixtureCard", ProcessInfo.processInfo.environment["BIGCARD"] ?? "", "-ledger", ledger] }
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment["BIGCARD"] == nil, "Set TEST_RUNNER_BIGCARD."); try await super.setUp() }
    /// iOS stops the app halfway through a big save. What went in stays marked, and saving the rest doesn't do any twice.
    func testKilledWhileSaving() {
        see(text("400 photos"), 60); app.buttons["Select"].tap(); app.buttons["Select all"].tap(); save(); see(app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "Saving (1[2-9]|[2-9][0-9]|[1-3][0-9][0-9]) of 400")).firstMatch, 60); app.terminate(); app.launch()
        see(app.staticTexts["counts"], 60); let line = app.staticTexts["counts"].label, n = line.split(separator: " ").first.flatMap { Int($0) } ?? 0; keep("after being killed"); print("KILLED: \(line)")
        XCTAssert(n >= 10 && n < 400, line); XCTAssert(line.contains("\(400 - n) left"), line)
        app.buttons["Select"].tap(); app.buttons["All unsaved"].tap(); see(app.navigationBars["\(400 - n) selected"])
        XCTAssertFalse(app.buttons["Stitch"].isEnabled, "24 at most")
    }
}
/// Taps whatever is there, at random. Prints its seed, so a crash can be repeated.
@MainActor final class MonkeyUITests: AppCase {
    func testMonkey() {
        var state = UInt64(ProcessInfo.processInfo.environment["SEED"] ?? "") ?? UInt64.random(in: 1...999_999); print("MONKEY seed \(state)")
        func roll(_ n: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 33) % UInt64(n)) }
        let leave = ["Connect my camera", "Open Photos", "Open Settings", "Choose the folder", "Choose the camera", "Open Fujifilm's page"], end = Date().addingTimeInterval(100); var taps = 0
        see(button("Review"), 30)
        while Date() < end {
            XCTAssertEqual(app.state, .runningForeground, "the app stopped after \(taps) taps")
            let size = app.frame.size
            switch roll(10) {
            case 0: app.swipeUp(velocity: .fast)
            case 1: app.swipeDown(velocity: .fast)
            case 2: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: CGFloat(roll(10)) / 10, dy: 0.5)))
            case 3...5: app.coordinate(withNormalizedOffset: .init(dx: 0.05 + CGFloat(roll(90)) / 100, dy: 0.12 + CGFloat(roll(80)) / 100)).tap()
            default:
                guard let tree = try? app.snapshot() else { continue }
                var frames: [CGRect] = []
                func walk(_ s: any XCUIElementSnapshot) { if s.elementType == .button, s.isEnabled, !leave.contains(s.label), s.frame.width > 20, s.frame.minY > 40, s.frame.maxY < size.height, s.frame.minX >= 0, s.frame.maxX <= size.width { frames.append(s.frame) }; s.children.forEach(walk) }
                walk(tree); guard !frames.isEmpty else { continue }
                let f = frames[roll(frames.count)]; app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).tap()
            }
            taps += 1
            if app.state != .runningForeground { app.activate() }          // a random tap may open another app; a crash shows up in the log
        }
        print("MONKEY did \(taps) things"); keep("where the monkey ended")
    }
}
