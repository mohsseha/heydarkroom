import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import HeyDarkroomCore

@Suite struct EyeTests {
    /// Six points like Vision's: corner, two on the upper lid, corner, two on the lower lid.
    private func eye(width: Double, height: Double, turned degrees: Double = 0) -> [CGPoint] {
        let flat = [(0, 0), (width / 3, height / 2), (width * 2 / 3, height / 2), (width, 0), (width * 2 / 3, -height / 2), (width / 3, -height / 2)]
        let a = degrees * .pi / 180
        return flat.map { CGPoint(x: 300 + $0.0 * cos(a) - $0.1 * sin(a), y: 200 + $0.0 * sin(a) + $0.1 * cos(a)) }
    }
    private func decide(_ looks: Bool?..., openness: Double? = 0.1, width: Double = 600, yaw: Double = 0, pitch: Double = 0) -> EyeReport.State {
        EyeRules.decide(EyeReading(faceWidth: width, yaw: yaw, pitch: pitch, left: openness, right: openness, looks: looks))
    }
    private func report(_ states: EyeReport.State..., quality: Float = 0.5, sharpness: Double = 0.5) -> EyeReport {
        EyeReport(faces: states.map { .init(box: CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1), state: $0, quality: quality) }, sharpness: sharpness)
    }

    // MARK: Geometry

    @Test func opennessIsHeightOverWidth() throws {
        let value = try #require(EyeRules.openness(eye(width: 90, height: 27)))
        #expect(abs(value - 0.3) < 1e-9)
    }
    @Test(arguments: [-60.0, -20, 15, 45, 90, 180]) func tiltingTheHeadChangesNothing(degrees: Double) throws {
        let value = try #require(EyeRules.openness(eye(width: 90, height: 27, turned: degrees)))
        #expect(abs(value - 0.3) < 1e-9)
    }
    @Test func brokenPointsGiveNoAnswer() {
        #expect(EyeRules.openness([]) == nil)
        #expect(EyeRules.openness(Array(repeating: CGPoint(x: 5, y: 5), count: 6)) == nil)
    }
    @Test func strangersInTheBackgroundAreIgnored() {
        let size = CGSize(width: 7008, height: 4672)
        func box(_ w: Double) -> CGRect { CGRect(x: 0, y: 0, width: w, height: w * size.width / size.height) }
        #expect(EyeRules.mainFaces([box(0.02), box(0.2), box(0.12)], in: size) == [1, 2])
        #expect(EyeRules.mainFaces([], in: size) == [])
    }

    // MARK: Decision

    @Test func closedNeedsBothLooks() {
        #expect(decide(true, true) == .closed)
        #expect(decide(true, false) == .unsure)
        #expect(decide(true, nil) == .unsure)
        #expect(decide(nil, nil) == .unsure)
        #expect(decide(false, false) == .open)
        #expect(decide(nil, false) == .open)
    }
    @Test func eyelidsCanOnlyOverruleClosed() {
        #expect(decide(true, true, openness: EyeRules.openAbove + 0.01) == .unsure)
        #expect(decide(true, true, openness: nil) == .unsure)
        #expect(decide(false, false, openness: 0.02) == .open)      // laughing: narrow, but open
        #expect(decide(false, false, openness: nil) == .open)
    }
    @Test func hardFacesAreNeverCalledClosed() {
        #expect(decide(true, true, width: EyeRules.minFaceWidth - 1) == .unsure)
        #expect(decide(true, true, yaw: EyeRules.maxYaw + 1) == .unsure)
        #expect(decide(true, true, yaw: -EyeRules.maxYaw - 1) == .unsure)
        #expect(decide(true, true, pitch: EyeRules.maxPitchDown + 1) == .unsure)
        #expect(decide(true, true, pitch: -EyeRules.maxPitchUp - 1) == .unsure)
    }

    // MARK: Ranking

    @Test func anyClosedEyeRanksBelowAllOpen() {
        let worstOpen = report(.open, .open, quality: 0, sharpness: 0), bestClosed = report(.open, .closed, quality: 1, sharpness: 1)
        #expect(worstOpen.score > bestClosed.score)
        #expect(report(.unsure, quality: 0, sharpness: 0).score > bestClosed.score)
        #expect(bestClosed.someoneBlinked && !worstOpen.someoneBlinked)
        #expect(report(.closed, .open).score > report(.closed, .closed).score)
    }
    @Test func qualityThenSharpness() {
        #expect(report(.open, quality: 0.8).score > report(.open, quality: 0.4).score)
        #expect(report(.open, sharpness: 0.8).score > report(.open, sharpness: 0.4).score)
        #expect(report(.open).score > report(.unsure).score)
    }
    @Test func noFaceSitsBetweenOpenAndClosed() {
        let nobody = EyeReport(faces: [], sharpness: 1)
        #expect(!nobody.someoneBlinked)
        #expect(nobody.score < report(.open, quality: 0, sharpness: 0).score)
        #expect(EyeReport(faces: []).score > report(.closed, quality: 1, sharpness: 1).score)
    }
    @Test func rankingIsBestFirstAndKeepsTiesInOrder() {
        func frame(_ n: Int) -> Frame { Frame(id: "100MSDCF/DSC0000\(n)", capturedAt: Date(timeIntervalSince1970: Double(n))) }
        let list = EyeChecker.ranked([(frame(1), report(.closed)), (frame(2), report(.open)), (frame(3), report(.open)), (frame(4), report(.open, quality: 0.9))])
        #expect(list.map(\.frame.name) == ["DSC00004", "DSC00002", "DSC00003", "DSC00001"])
    }

    // MARK: Files

    private func withPicture(orientation: Int = 1, _ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "eyes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "plain.jpg")
        let picture = CIImage(color: CIColor(red: 0.3, green: 0.5, blue: 0.7)).cropped(to: CGRect(x: 0, y: 0, width: 1500, height: 1000))
            .settingProperties([kCGImagePropertyOrientation as String: orientation])
        try CIContext().writeJPEGRepresentation(of: picture, to: url, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        try await body(url)
    }
    @Test func aPictureWithNobodyInItIsEmpty() async throws {
        try await withPicture { url in
            let report = try await EyeChecker().check(url)
            #expect(report.faces.isEmpty && !report.someoneBlinked)
        }
    }
    @Test func sizeIsUpright() async throws {
        try await withPicture(orientation: 6) { url in
            let photo = try EyePhoto(url)
            #expect(photo.size == CGSize(width: 1000, height: 1500))
            #expect(photo.small.height > photo.small.width)
            #expect(try photo.full().extent.size == photo.size)
        }
    }
    @Test func unreadableFilesThrowButDoNotSpoilAGroup() async throws {
        let missing = Frame(id: "100MSDCF/DSC00009", jpeg: URL(filePath: "/nowhere/DSC00009.JPG"), capturedAt: .distantPast)
        await #expect(throws: DarkroomError.self) { try await EyeChecker().best(of: [missing]) }
        try await withPicture { url in
            let good = Frame(id: "100MSDCF/DSC00001", jpeg: url, capturedAt: .distantPast)
            let list = try await EyeChecker().best(of: [missing, good])
            #expect(list.map(\.frame) == [good])
        }
    }
}
