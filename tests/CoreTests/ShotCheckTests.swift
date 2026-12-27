import CoreImage
import Foundation
@testable import HeyDarkroomCore
import Testing

/// What went wrong while shooting: blur, and focus that moved.
struct ShotCheckTests {
    typealias Facts = ShotCheck.Facts
    func shots(_ n: Int, lens: Double? = 135, aperture: Double = 1.8, seconds: Double = 1.0 / 500, focus: (Int) -> CameraFocus? = { _ in nil }) -> [Facts] {
        (0..<n).map { Facts(name: "DSC0\(9001 + $0)", lens: lens, aperture: aperture, seconds: seconds, focus: focus($0)) }
    }
    func pair(_ a: Int, _ b: Int, _ middle: Double, _ first: Double = 0, _ second: Double = 0, share: Double = 0.4) -> PairLook {
        PairLook(first: a, second: b, spots: 300, middle: middle, firstSharper: first, secondSharper: second, share: share)
    }

    // MARK: The camera's own record

    @Test func aRingThatTurnedIsFound() {
        let check = ShotCheck.look(shots(14) { CameraFocus(isManual: true, position: $0 < 11 ? 236 : 243) }, [])
        #expect(check.refocused == [11] && check.blurry.isEmpty)
        #expect(check.warnings == ["The focus moved at 09012. Set it once, then leave it."])
    }
    /// The same seven steps show at f/1.8, but not at f/4.5.
    @Test func aCreepTooSmallToSeeIsLeftAlone() {
        let creep = { CameraFocus(isManual: true, position: 241 + min($0, 7)) }
        #expect(ShotCheck.look(shots(13, aperture: 4.5, focus: creep), []).warnings.isEmpty)
        #expect(!ShotCheck.look(shots(13, aperture: 1.8, focus: creep), []).refocused.isEmpty)
    }
    @Test func autofocusGetsOtherAdvice() {
        let once = ShotCheck.look(shots(4) { CameraFocus(isManual: false, position: $0 == 3 ? 180 : 230) }, []).warnings
        #expect(once == ["The focus moved at 09004. Focus once, then switch to manual."])
        let often = ShotCheck.look(shots(4) { CameraFocus(isManual: false, position: [230, 180, 230, 180][$0]) }, []).warnings
        #expect(often.count == 1 && often[0].hasPrefix("The focus moved 3 times."))
    }

    // MARK: What the pictures show

    @Test func focusIsFoundWithoutTheCamerasHelp() {
        let looks = [pair(0, 1, 0), pair(2, 3, 0.1), pair(1, 2, 0, 0.3, 0.2), pair(0, 2, 0.1, 0.25, 0.2)]
        #expect(ShotCheck.look(shots(4), looks).refocused == [2])
        #expect(ShotCheck.look(shots(4), looks + [pair(0, 3, 0, 0.2, 0.2), pair(0, 1, 0, 0.2, 0.2)]).isMixed)
    }
    @Test func blurIsNamedAndExplained() {
        let looks = [pair(0, 1, 0.6), pair(1, 2, -0.7), pair(0, 2, 0.1), pair(2, 3, 0.9, share: 0.04)]
        #expect(ShotCheck.look(shots(4, seconds: 1.0 / 50), looks).warnings == ["09002 is blurry. Try 1/250 at 135 mm."])
        #expect(ShotCheck.look(shots(4, seconds: 1.0 / 1000), looks).warnings == ["09002 is blurry. Something moved, or the focus missed."])
        #expect(ShotCheck.look(shots(4, lens: nil), looks).warnings == ["09002 is blurry. Something moved, or the focus missed."])
        #expect(ShotCheck.look(shots(4, lens: 24, seconds: 1.0 / 60), looks).warnings == ["09002 is blurry. Something moved, or the focus missed."])
    }
    /// A brighter shot of the same thing has less detail in its highlights. That takes more to be called blur.
    @Test func brightnessIsNotBlur() {
        var look = pair(0, 1, 0.55); #expect(look.softer == 1)
        look.stops = 1; #expect(look.softer == nil)
        look.middle = 0.9; #expect(look.softer == 1)
    }
    @Test func goodShotsGetNoComment() {
        #expect(ShotCheck.look(shots(3, seconds: 1.0 / 50), [pair(0, 1, 0.2), pair(1, 2, -0.3, 0.02, 0.2)]) == ShotCheck())          // a slow shutter alone is no reason
        #expect(ShotCheck.look(shots(1), []) == ShotCheck() && ShotCheck.look([], []) == ShotCheck())
    }

    // MARK: Reading the file

    /// A made-up Sony file: only the tags that matter, in the camera's own order.
    static func file(mode: UInt8, position: UInt8, inBlock: UInt8? = nil, make: String = "SONY", little: Bool = true, jpeg: Bool = false) -> Data {
        func n(_ v: Int, _ size: Int) -> [UInt8] { let b = (0..<size).map { UInt8(v >> (8 * $0) & 255) }; return little ? b : b.reversed() }
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: [UInt8]) -> [UInt8] { n(tag, 2) + n(type, 2) + n(count, 4) + value }
        func scrambled(_ x: UInt8) -> UInt8 { x < 249 ? UInt8(Int(x) * Int(x) * Int(x) % 249) : x }
        var block = [UInt8](repeating: 0, count: 64); block[0x16] = scrambled(inBlock ?? mode); block[0x2D] = scrambled(position)
        let name: [UInt8] = jpeg ? Array("SONY DSC ".utf8) + [0, 0, 0] : []
        let makeAt = 8 + 2 + 24 + 4, exifAt = makeAt + 8, notesAt = exifAt + 2 + 12 + 4, blockAt = notesAt + name.count + 2 + 24 + 4
        let notes = name + n(2, 2) + entry(0x201B, 1, 1, [mode, 0, 0, 0]) + entry(0x9402, 7, 64, n(blockAt, 4)) + n(0, 4) + block
        let main = n(2, 2) + entry(0x010F, 2, 5, n(makeAt, 4)) + entry(0x8769, 4, 1, n(exifAt, 4)) + n(0, 4)
        let tiff = (little ? [0x49, 0x49] : [0x4D, 0x4D]) + n(42, 2) + n(8, 4) + main + Array(make.utf8.prefix(7)) + [UInt8](repeating: 0, count: 8 - min(7, make.utf8.count))
            + n(1, 2) + entry(0x927C, 7, notes.count, n(notesAt, 4)) + n(0, 4) + notes
        return Data((jpeg ? [0xFF, 0xD8, 0xFF, 0xE1, 0, 0] + Array("Exif".utf8) + [0, 0] : []) + tiff)
    }
    @Test(arguments: [true, false]) func sonysRecordIsRead(little: Bool) {
        for jpeg in [false, true] {
            #expect(CameraFocus.read(Self.file(mode: 0, position: 236, little: little, jpeg: jpeg)) == CameraFocus(isManual: true, position: 236))
            #expect(CameraFocus.read(Self.file(mode: 3, position: 255, little: little, jpeg: jpeg)) == CameraFocus(isManual: false, position: 255))
        }
    }
    @Test func otherCamerasAndBrokenFilesAreLeftAlone() {
        #expect(CameraFocus.read(Self.file(mode: 0, position: 236, make: "NIKON")) == nil)
        // A Sony that keeps things elsewhere: the mode is known, the position isn't guessed.
        #expect(CameraFocus.read(Self.file(mode: 3, position: 236, inBlock: 2)) == CameraFocus(isManual: false, position: nil))
        let whole = Self.file(mode: 0, position: 236)
        for length in stride(from: 0, to: whole.count, by: 3) { _ = CameraFocus.read(whole.prefix(length)) }          // cut short anywhere: no crash
        for seed in 0..<300 { var b = [UInt8](whole); for k in 0..<4 { b[(seed * 37 + k * 101) % b.count] = UInt8((seed * 53 + k * 17) & 255) }; _ = CameraFocus.read(Data(b)) }
    }

    // MARK: From real pixels

    /// One photo of a sharp set is blurred, and it is that one that's named.
    @Test func aBlurredPhotoIsPickedOutOfAJoin() throws {
        let tests = StitchTests(), shots = tests.shots(50, [0, 13, 26], width: 1800, height: 1200, stops: [0, -1.0 / 3, 0.4]), world = try MadeUpWorld(detail: shots[0].focal)
        let made = try tests.stitch(shots, world)
        func looks(blurred: Int?) throws -> [PairLook] {
            Stitcher.compare(try shots.enumerated().map { i, s in
                // The made-up world is a hazy place, and haze has too little detail to judge.
                var photo = world.photo(s); let whole = photo.extent
                if i == blurred { photo = photo.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [kCIInputRadiusKey: 5, kCIInputAngleKey: 0.4]).cropped(to: whole) }
                var pixels = [Float](repeating: 0, count: s.width * s.height * 4)
                StitchTests.context.render(photo, toBitmap: &pixels, rowBytes: s.width * 16, bounds: whole, format: .RGBAf, colorSpace: PixelFile.space)
                return DetailMap(gray: stride(from: 1, to: pixels.count, by: 4).map { pixels[$0] * 4 }, width: s.width, height: s.height)
            }, made.frames, made.canvas)
        }
        let facts = self.shots(3)
        let sharp = try looks(blurred: nil)
        #expect(sharp.count >= 2 && ShotCheck.look(facts, sharp).warnings.isEmpty, "\(sharp)")
        let one = try looks(blurred: 1)
        #expect(ShotCheck.look(facts, one).blurry == [1], "\(one)")
    }
    @Test func tinyPicturesAreNotJudged() throws {
        #expect(DetailMap(gray: [Float](repeating: 0.5, count: 64 * 64), width: 64, height: 64) == nil)
        let flat = try #require(DetailMap(gray: [Float](repeating: 0.5, count: 320 * 256), width: 320, height: 256))
        #expect(flat.around([0.5, 0.5])! < 0.01 && flat.around([0.01, 0.5]) == nil && flat.around([0.5, 1.2]) == nil)
    }

    /// Photos past the eighth count when the edges are trimmed.
    @Test func aLongSweepKeepsAllOfItsPhotos() throws {
        let tests = StitchTests(), shots = (0..<10).map { MadeUpWorld.Shot(turn: turned(pan: Double($0) * 4), width: 600, height: 400, mm: 135) }
        let world = try MadeUpWorld(detail: shots[0].focal), made = try tests.stitch(shots, world)
        #expect(Double(made.area.width) > Double(made.canvas.width) * 0.95, "\(made.area) of \(made.canvas.width)")
    }
}
