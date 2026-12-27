import XCTest

/// The way from the samples to your own photos, through iOS's real folder picker.
/// Needs "Sony A7 IV" (a pretend card) and "Holiday scans" (no photos) in the simulator's On My iPhone: TEST_RUNNER_PICKER=1.
@MainActor final class ConnectUITests: AppCase {
    override var arguments: [String] { super.arguments + ["-scripted", "YES", "-ledger", Self.ledger] }
    private static let ledger = UUID().uuidString
    override func setUp() async throws { try XCTSkipIf(ProcessInfo.processInfo.environment["PICKER"] == nil, "Set TEST_RUNNER_PICKER."); try await super.setUp() }

    private func pick(_ folder: String, inside: String? = nil) {
        let cell = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", folder)).firstMatch
        if !cell.waitForExistence(timeout: 8) {          // it may open somewhere else
            let browse = app.buttons["Browse"].firstMatch; if browse.exists { browse.tap() }
            let phone = app.cells.matching(NSPredicate(format: "label CONTAINS 'On My iPhone'")).firstMatch; if phone.waitForExistence(timeout: 5) { phone.tap() }
        }
        see(cell); cell.tap(); if let inside { let more = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", inside)).firstMatch; see(more); more.tap() }; let open = app.buttons["Open"].firstMatch; see(open); sleep(1); keep("inside \(folder)"); open.tap()
    }
    func testFromSamplesToYourCard() {
        see(app.buttons["Connect my camera"], 30); app.buttons["Connect my camera"].tap(); see(text("Tap the camera, then Open")); see(text("Choose MSC, not MTP")); keep("connect"); app.buttons["Choose the camera"].tap(); pick("Sony A7 IV")
        waitFor("the samples should go", text("Sample pictures"), "exists == false"); find("DSC00006", 30, "the card's photos should show"); keep("my card")
        open("DSC00006"); app.buttons["Wide (XPan)"].tap(); save(); expectNews("Saved 1 picture to Photos")
        // Next time it opens the same card by itself, and remembers what was saved.
        app.terminate(); app.launch(); find("DSC00006", 30, "the card should open again"); see(text("1 saved")); keep("opened again")
        // A folder that isn't a card says so, and there's a way back.
        app.buttons["More"].tap(); app.buttons["Choose another card"].tap(); app.buttons["Choose the camera"].tap(); pick("Holiday scans"); see(text("This isn't a camera card"), 20); keep("not a card")
        // A folder inside the card would lose the voice notes, so it says that.
        app.buttons["Choose again"].tap(); app.buttons["Choose the camera"].tap(); pick("Sony A7 IV", inside: "DCIM"); see(text("You opened a folder inside the card"), 20); keep("inside the card")
        app.buttons["More"].tap(); app.buttons["Play with sample pictures"].tap(); see(text("Sample pictures"), 30)
    }
}
