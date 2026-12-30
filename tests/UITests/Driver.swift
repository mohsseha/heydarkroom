import XCTest

/// Everything the tests know about the screens, in one place. Simulator only: they save into Photos.
@MainActor class AppCase: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "ai.chbird.heydarkroom")          // by name, so the tests also run without Xcode
    /// The made-up pictures, unless a test brings its own. Without this the app opens the simulator's Photos.
    var arguments: [String] { ["-samples", "YES"] }
    override func setUp() async throws { continueAfterFailure = false; app.launchArguments = arguments; XCUIDevice.shared.orientation = .portrait; app.launch() }

    func keep(_ name: String) {
        let picture = XCUIScreen.main.screenshot(), shot = XCTAttachment(screenshot: picture); shot.name = name; shot.lifetime = .keepAlways; add(shot)
        if let folder = ProcessInfo.processInfo.environment["SHOTS"] { try? picture.pngRepresentation.write(to: URL(filePath: folder).appending(path: "\(Int(Date.now.timeIntervalSince1970 * 1000))_\(name.replacing("/", with: "-")).png")) }
    }
    func text(_ part: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch }
    func button(_ start: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch }
    func photo(_ start: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "photo-" + start)).firstMatch }
    func see(_ element: XCUIElement, _ seconds: Double = 15, _ why: String = "", line: UInt = #line) { XCTAssert(element.waitForExistence(timeout: seconds), why.isEmpty ? "never saw \(element)" : why, line: line) }
    func waitFor(_ what: String, _ element: XCUIElement, _ format: String, _ seconds: Double = 40, line: UInt = #line) {
        let done = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)], timeout: seconds)
        XCTAssertEqual(done, .completed, what, line: line)
    }

    /// Scrolls until the photo is clear of the bars, a little at a time.
    func reach(_ name: String, line: UInt = #line) -> XCUIElement {
        let cell = photo(name), low = app.frame.height * 0.77
        for _ in 0..<14 {
            if cell.exists, cell.frame.midY > 170, cell.frame.midY < low { return cell }
            let up = !cell.exists || cell.frame.midY >= low
            app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: up ? 0.6 : 0.4)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: up ? 0.42 : 0.58)), withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTFail("couldn't reach \(name)", line: line); return cell
    }
    /// The card is open and this photo is on it. Notices and voice notes come first, so it may be further down.
    func find(_ name: String, _ seconds: Double = 30, _ why: String = "", line: UInt = #line) { see(app.buttons["Select"], seconds, why, line: line); _ = reach(name, line: line) }
    func open(_ name: String, line: UInt = #line) { reach(name, line: line).tap(); see(button("Save to Photos"), line: line) }
    func select(_ names: [String], line: UInt = #line) { app.buttons["Select"].tap(); see(app.buttons["Cancel"], line: line); for name in names { reach(name, line: line).tap() }; see(app.navigationBars["\(names.count) selected"], line: line) }
    func save(line: UInt = #line) { let b = button("Save"); waitFor("Save should come on", b, "isEnabled == true", line: line); b.tap() }
    func expectNews(_ words: String, line: UInt = #line) { see(text(words), 60, "should say: \(words)", line: line) }
    func value(_ name: String) -> String { reach(name).value as? String ?? "" }
    var summary: String { app.staticTexts["summary"].label }
}
