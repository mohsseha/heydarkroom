import CoreImage
import Fixtures
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HeyDarkroomCore

@Suite struct PlaceTests {
    let noon = Date(timeIntervalSince1970: 1_790_000_000), tower = Place(latitude: 48.8584, longitude: 2.2945, altitude: 100), louvre = Place(latitude: 48.8606, longitude: 2.3376, altitude: 40)
    func at(_ minutes: Double, _ place: Place) -> Place.Known { (noon + minutes * 60, place) }

    @Test func distancesAreRight() {
        #expect(abs(tower.distance(to: louvre) - 3160) < 30 && tower.distance(to: tower) == 0)
        #expect(abs(Place(latitude: 0, longitude: 0).distance(to: Place(latitude: 0, longitude: 1)) - 111_195) < 10)
        #expect(!Place(latitude: 0, longitude: 0).isReal && !Place(latitude: 91, longitude: 0).isReal && tower.isReal)
    }
    @Test func inBetweenGoesByTime() throws {
        // A quarter of the time gone, a quarter of the way there.
        let got = try #require(Place.guess(at: noon, before: at(-10, tower), after: at(30, louvre)))
        #expect(abs(got.place.distance(to: tower) - tower.distance(to: louvre) / 4) < 5 && abs(got.place.altitude! - 85) < 0.01)
        #expect(got.accuracy > 700 && got.accuracy < 1500, "honest about it: \(got.accuracy)")
        #expect(try #require(Place.guess(at: noon, before: at(0, tower), after: at(30, louvre))).place.distance(to: tower) < 0.1)
        #expect(Place.guess(at: noon, before: at(0, tower), after: at(0, tower))?.place == tower)
        // Across the date line it's a short hop, not the whole way round.
        let fiji = try #require(Place.guess(at: noon, before: at(-10, Place(latitude: -17, longitude: 179.9)), after: at(10, Place(latitude: -17, longitude: -179.9))))
        #expect(abs(abs(fiji.place.longitude) - 180) < 0.001 && fiji.place.altitude == nil)
    }
    @Test func oneSideCountsWhenItWasClose() {
        #expect(Place.guess(at: noon, before: at(-20, tower), after: nil)?.place == tower && Place.guess(at: noon, before: nil, after: at(50, louvre))?.place == louvre)
        #expect(Place.guess(at: noon, before: at(-20, tower), after: at(300, louvre))?.place == tower, "five hours later says nothing")
    }
    @Test func nothingIsBetterThanWrong() {
        #expect(Place.guess(at: noon, before: nil, after: nil) == nil && Place.guess(at: noon, before: at(-61, tower), after: nil) == nil)
        #expect(Place.guess(at: noon, before: at(-200, tower), after: at(200, louvre)) == nil)
        #expect(Place.guess(at: noon, before: at(-200, tower), after: at(200, tower))?.place == tower, "back at the same spot")
        #expect(Place.guess(at: noon, before: at(-400, tower), after: at(200, tower)) == nil)
        // Paris and New York an hour apart: one of them is wrong, and the nearer in time wins only because it's near.
        let york = Place(latitude: 40.7, longitude: -74)
        #expect(Place.guess(at: noon, before: at(-50, york), after: at(10, tower))?.place == tower && Place.guess(at: noon, before: at(-70, york), after: at(65, tower)) == nil)
    }

    // MARK: What the finished picture knows

    /// Keeps a copy, because the working files are cleaned up afterwards.
    actor Shelf: ResultSaver { let copy: URL; var got: FinishedPhoto?
        init(_ copy: URL) { self.copy = copy }
        func save(_ photo: FinishedPhoto) async throws -> String { got = photo; if let edited = photo.edited { try FileManager.default.copyItem(at: edited, to: copy) }; return "1" } }
    /// Edits a small photo that says it was taken at the tower, and gives back what would be saved.
    func edited(_ change: (inout Frame) -> Void = { _ in }, gps: Bool = true) async throws -> (FinishedPhoto, [CFString: Any]) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-place-\(UUID().uuidString)"), file = dir.appending(path: "a.heic"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var details: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "A lens", kCGImagePropertyExifDateTimeOriginal: "2026:06:01 12:00:05"], kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "A camera"]]
        if gps { details[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 10.0, kCGImagePropertyGPSLatitudeRef: "S", kCGImagePropertyGPSLongitude: 20.0, kCGImagePropertyGPSLongitudeRef: "W", kCGImagePropertyGPSImgDirection: 211.0] as [CFString: Any] }
        let context = CIContext(); try PhotoFile.write(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300)), to: file, metadata: details, context: context)
        var frame = Frame(id: "x/Jun 1 12.00.05", heif: file, capturedAt: noon); change(&frame)
        let room = Darkroom(transcriber: ScriptedTranscriber(), ledger: Ledger(file: dir.appending(path: "ledger.json")), work: dir.appending(path: "work")), copy = dir.appending(path: "copy.heic"), shelf = Shelf(copy)
        _ = try await room.accept(room.develop(Job(id: "j", transcript: "", frames: [frame], steps: [.xpan])), saver: shelf)
        return (try #require(await shelf.got), PhotoFile.metadata(copy))
    }
    @Test func aCardPhotoKeepsItsOwnPlace() async throws {
        let (photo, details) = try await edited()
        #expect(photo.place == Place(latitude: -10, longitude: -20) && !photo.mayGuessPlace && PhotoFile.place(details) == photo.place)
        #expect((details[kCGImagePropertyGPSDictionary] as? [CFString: Any])?[kCGImagePropertyGPSImgDirection] as? Double == 211)
        #expect((details[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] as? String == "A lens" && (details[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "A camera")
        let (plain, _) = try await edited(gps: false); #expect(plain.place == nil && plain.mayGuessPlace, "a Sony: nobody knows")
    }
    @Test func photosKnowsBetterThanTheFile() async throws {
        let (moved, inFile) = try await edited { $0.isInPhotos = true; $0.place = tower }          // you corrected it there
        #expect(moved.place == tower && PhotoFile.place(inFile) == nil)
        let (added, _) = try await edited({ $0.isInPhotos = true; $0.place = tower }, gps: false); #expect(added.place == tower && !added.mayGuessPlace)
        let (removed, clean) = try await edited { $0.isInPhotos = true }          // you took it away, so it stays away
        #expect(removed.place == nil && !removed.mayGuessPlace && PhotoFile.place(clean) == nil)
        let (same, kept) = try await edited { $0.isInPhotos = true; $0.place = Place(latitude: -10, longitude: -20) }
        #expect(same.place != nil && PhotoFile.place(kept) != nil && same.source?.name == "Jun 1 12.00.05")
    }
}
