import Foundation
import ImageIO
import Testing
@testable import HeyDarkroomCore

@Suite struct PhotoFactsTests {
    func facts(_ make: String = "SONY", _ model: String = "ILCE-7M4", lens: Double? = 135, exif: [CFString: Any] = [:], focus: CameraFocus? = nil) -> PhotoFacts {
        var all = exif; all[kCGImagePropertyExifFocalLenIn35mmFilm] = lens
        return PhotoFacts([kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: make, kCGImagePropertyTIFFModel: model] as [CFString: Any], kCGImagePropertyExifDictionary: all,
                           kCGImagePropertyPixelWidth: 7008, kCGImagePropertyPixelHeight: 4672], focus: focus)
    }

    @Test func saysItLikeAPhotographer() {
        let one = facts(exif: [kCGImagePropertyExifFNumber: 1.8, kCGImagePropertyExifExposureTime: 0.008, kCGImagePropertyExifISOSpeedRatings: [100], kCGImagePropertyExifExposureBiasValue: 0.3,
                         kCGImagePropertyExifLensModel: "FE 135mm F1.8 GM", kCGImagePropertyExifFlash: 16], focus: CameraFocus(isManual: true))
        #expect(one.line == "135 mm  f/1.8  1/125  ISO 100")
        #expect(one.camera == "Sony A7 IV" && one.glass == "FE 135mm F1.8 GM" && one.how == "Manual focus · +0.3 EV" && one.file == "33 MP")
        #expect(one.warning == nil && one.hasPlace == nil)
        #expect(facts(exif: [kCGImagePropertyExifExposureBiasValue: -1.0, kCGImagePropertyExifFlash: 9]).how == "−1 EV · Flash")
        #expect([0.0001799, 0.25, 0.5, 2, 30].map(PhotoFacts.speed) == ["1/5559", "1/4", "0.5 s", "2 s", "30 s"])
    }
    @Test func leavesOutWhatIsNotThere() {
        let none = PhotoFacts([:])
        #expect(none.line == nil && none.camera == nil && none.how == nil && none.warning == nil)
        #expect(PhotoFacts([kCGImagePropertyPixelWidth: 4000, kCGImagePropertyPixelHeight: 3000]).line == "12 MP")          // a screenshot, say
        #expect(facts(lens: 0, exif: [kCGImagePropertyExifFNumber: 0.0, kCGImagePropertyExifLensModel: "----"]).line == "33 MP")          // an old lens the camera can't talk to
        #expect(facts("Apple", "iPhone 12 Pro", exif: [kCGImagePropertyExifLensModel: "iPhone 12 Pro back triple camera 4.2mm f/1.6"]).glass == nil)
    }
    @Test func warnsOnlyWhenItIsReallySlow() {
        #expect(facts(exif: [kCGImagePropertyExifExposureTime: 1.0 / 60]).warning == "1/60 is slow at 135 mm. Check for blur.")
        #expect(facts(exif: [kCGImagePropertyExifExposureTime: 1.0 / 125]).warning == nil && facts(lens: 35, exif: [kCGImagePropertyExifExposureTime: 1.0 / 60]).warning == nil)
        #expect(facts("Apple", "iPhone 12 Pro", lens: 26, exif: [kCGImagePropertyExifExposureTime: 0.5]).warning == nil)
    }
    /// The camera's own files, straight off the card. They never go into git, so elsewhere this is skipped.
    static let real = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../test_photos/shoot/DSC09385").standardizedFileURL
    @Test(.enabled(if: FileManager.default.fileExists(atPath: real.appendingPathExtension("HIF").path))) func readsARealOne() async throws {
        let raw = Self.real.appendingPathExtension("ARW"), heif = Self.real.appendingPathExtension("HIF")
        let both = PhotoFacts(Frame(id: "1/DSC09385", raw: raw, heif: heif, capturedAt: .now), heif), only = PhotoFacts(Frame(id: "1/DSC09385", raw: raw, capturedAt: .now), raw)
        for one in [both, only] { #expect(one.line == "135 mm  f/1.8  1/125  ISO 100" && one.camera == "Sony A7 IV" && one.glass == "FE 135mm F1.8 GM" && one.how?.contains("focus") == true, "\(one)") }
        #expect(both.file == "33 MP · RAW + HEIC" && only.file == "33 MP · RAW", "\(both.file ?? "") | \(only.file ?? "")")
        print("REAL:", both.how ?? "-", "|", only.how ?? "-")
    }
    @Test func knowsCamerasByTheirNames() {
        let names = [("SONY", "ILCE-7M4", "Sony A7 IV"), ("SONY", "ILCE-7RM5", "Sony A7R V"), ("SONY", "ILCE-7CM2", "Sony A7C II"), ("SONY", "ILCE-1", "Sony A1"), ("SONY", "ILCE-6700", "Sony A6700"), ("SONY", "DSC-RX100M7", "Sony RX100 VII"),
                     ("SONY", "ZV-E10", "Sony ZV-E10"), ("Apple", "iPhone 18 Pro Max", "iPhone 18 Pro Max"), ("NIKON CORPORATION", "NIKON Z 6", "NIKON Z 6"), ("FUJIFILM", "X-T5", "Fujifilm X-T5"), ("Canon", "Canon EOS R5", "Canon EOS R5")]
        for (make, model, name) in names { #expect(PhotoFacts.camera(make, model) == name) }
    }
}
