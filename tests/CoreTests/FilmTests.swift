import CoreImage
import Foundation
import Testing
@testable import HeyDarkroomCore

/// Uses made-up tables only. Fuji's own files are never needed, or included, here.
@Suite struct FilmTests {
    /// Two CC0 A7 IV raws, kept out of git. Set FILM_SAMPLES to use another folder.
    static let raws: [URL] = {
        let folder = ProcessInfo.processInfo.environment["FILM_SAMPLES"].map { URL(filePath: $0) }
            ?? URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../test_photos/public_samples").standardizedFileURL
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "ARW" }
    }()

    // The same settings Darkroom uses.
    let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
    let folder = FileManager.default.temporaryDirectory.appending(path: "film-\(UUID().uuidString)")

    // MARK: Helpers
    func cubeText(_ n: Int, notes: String = "", _ f: (Double, Double, Double) -> (Double, Double, Double)) -> String {
        var text = notes + "\nLUT_3D_SIZE \(n)\n\n"; let m = Double(n - 1)
        for b in 0..<n { for g in 0..<n { for r in 0..<n { let c = f(Double(r) / m, Double(g) / m, Double(b) / m); text += "\(Float(c.0)) \(Float(c.1)) \(Float(c.2))\n" } } }
        return text
    }
    func table(_ n: Int = 33, _ f: (Double, Double, Double) -> (Double, Double, Double)) throws -> FilmTable { .init(try CubeFile(Data(cubeText(n, f).utf8))) }
    func write(_ text: String, _ path: String) throws -> URL {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }
    /// A picture made of exact linear Rec.2020 numbers.
    func picture(_ width: Int, _ height: Int, _ f: (Int, Int) -> SIMD3<Double>) -> CIImage {
        var px = [Float](); px.reserveCapacity(width * height * 4)
        for y in 0..<height { for x in 0..<width { let c = f(x, y); px += [Float(c.x), Float(c.y), Float(c.z), 1] } }
        return CIImage(bitmapData: px.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16, size: .init(width: width, height: height), format: .RGBAf, colorSpace: FilmLook.linear2020)
    }
    func pixels(_ image: CIImage, _ space: CGColorSpace = FilmLook.linear2020, _ rect: CGRect? = nil) -> [SIMD4<Float>] {
        let r = rect ?? image.extent; var out = [SIMD4<Float>](repeating: .zero, count: Int(r.width * r.height))
        out.withUnsafeMutableBytes { context.render(image, toBitmap: $0.baseAddress!, rowBytes: Int(r.width) * 16, bounds: r, format: .RGBAf, colorSpace: space) }
        return out
    }
    func to2020(_ c: SIMD3<Double>) -> SIMD3<Double> {
        [0.6274038959 * c.x + 0.3292830384 * c.y + 0.0433130657 * c.z, 0.0690972894 * c.x + 0.9195403951 * c.y + 0.0113623156 * c.z, 0.0163914389 * c.x + 0.0880133079 * c.y + 0.8955952532 * c.z]
    }

    // MARK: Table files
    @Test func readsTables() throws {
        let cube = try CubeFile(Data(cubeText(33, notes: "#Gamut:F-Gamut to ITU-R BT.709") { ($0, $1, $2) }.replacing("\n", with: "\r\n").utf8))
        #expect(cube.size == 33 && cube.values.count == 33 * 33 * 33 * 3 && cube.notes.count == 1)
        #expect(cube.values[3] == 1 / 32 && cube.values[33 * 3 + 1] == 1 / 32)         // red first, then green
    }
    @Test(arguments: [("LUT_3D_SIZE 2\n0 0 0\n", "1 colours instead of 8"), ("0 0 0\n", "no LUT_3D_SIZE"), ("LUT_3D_SIZE 99\n", "between 2 and 65"),
                      ("LUT_1D_SIZE 4\n", "1D"), ("LUT_3D_SIZE 2\n0 0\n", "three numbers"), ("LUT_3D_SIZE 2\n0 nan 0\n", "three numbers"),
                      ("LUT_3D_SIZE 2\n0 0 0 0\n", "three numbers"), ("LUT_3D_SIZE 2\nDOMAIN_MAX 2 2 2\n", "end at 1"), ("", "no LUT_3D_SIZE"), ("<html>", "LUT_3D_SIZE")])
    func explainsBadTables(_ text: String, _ why: String) {
        do { _ = try CubeFile(Data(text.utf8), name: "x.cube"); Issue.record("accepted \(text)") }
        catch { #expect(error.localizedDescription.contains(why) && error.localizedDescription.contains("x.cube"), "\(error.localizedDescription)") }
    }

    // MARK: The shelf
    @Test func importsFujisPackage() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = cubeText(2, notes: "#Gamma:F-Log2 to X\n#Gamut:F-Gamut to ITU-R BT.709") { ($0, $1, $2) }
        for (grid, log, look) in [("65", "F-Log2", "FLog2_to_ASTIA"), ("33", "F-Log2", "FLog2_to_ASTIA"), ("33", "F-Log2", "FLog2_to_REALA-ACE"), ("65", "F-Log2", "FLog2_to_ACROS"),
                                  ("65", "F-Log2C", "FLog2C_to_CLASSIC-CHROME"), ("65", "F-Log2", "FLog2_to_CLASSIC-Neg."), ("65", "F-Log2", "FLog2_to_PRO-Neg.Std"), ("65", "F-Log2", "FLog2_to_ETERNA-BB"),
                                  ("65", "F-Log", "FLog_to_ETERNA"), ("65", "F-Log2C", "FLog2C_to_ETERNA"), ("65", "F-Log2", "FLog2_to_FLog2-709"), ("65", "F-Log2", "FLog2_to_WDR-709")] {
            _ = try write(plain, "pkg/\(grid)Grid/\(log)/\(look)_\(grid)grid_V.1.00.cube")
        }
        let shelf = FilmShelf(folder: folder.appending(path: "shelf"))
        #expect(shelf.available.isEmpty && shelf.missing == Film.allCases)
        let done = try shelf.import(from: folder.appending(path: "pkg"))
        #expect(done.films == [.astia, .realaAce, .acros, .classicNeg, .proNeg, .bleachBypass] && done.problems.isEmpty)
        #expect(shelf.available == done.films + [.ektar, .acrosRed, .triX, .hp5] && shelf.missing == [.classicChrome, .velvia, .provia, .eterna, .kodachrome, .ektachrome], "Ektar is made from Reala Ace, the other two in colour from Provia, and the black and white ones from Acros")
        #expect(shelf.file(for: .bleachBypass)?.lastPathComponent == "FLog2_to_ETERNA-BB_65grid_V.1.00.cube")
        #expect(Set(Mood.allCases.flatMap(\.films)) == Set(Film.allCases) && Mood.allCases.flatMap(\.films).count == Film.allCases.count, "every film is in exactly one group")
        #expect(shelf.file(for: .astia)?.lastPathComponent == "FLog2_to_ASTIA_65grid_V.1.00.cube")
        #expect(try Data(contentsOf: #require(shelf.file(for: .astia))) == Data(plain.utf8))
        #expect(try shelf.import(from: folder.appending(path: "pkg")) == done)                      // again is harmless
        #expect(throws: FilmError.missing(.classicChrome)) { try shelf.cube(for: .classicChrome) }
    }
    @Test func refusesTheWrongFiles() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = FilmShelf(folder: folder.appending(path: "shelf")), text = cubeText(2) { ($0, $1, $2) }
        let c = try write(text, "FLog2C_to_ASTIA_65grid_V.1.00.cube"), other = try write(text, "Portra.cube"), zip = try write("PK", "gfx.zip")
        let disguised = try write("#Gamut:F-GamutC to ITU-R BT.709\n" + text, "a/FLog2_to_ASTIA_65grid_V.1.00.cube")
        #expect(throws: FilmError.wrongLog(c.lastPathComponent)) { try shelf.import(from: c) }
        #expect(throws: FilmError.wrongLog(disguised.lastPathComponent)) { try shelf.import(from: disguised) }
        #expect(throws: FilmError.notAFilm("Portra.cube")) { try shelf.import(from: other) }
        #expect(throws: FilmError.stillZipped) { try shelf.import(from: zip) }
        #expect(shelf.available.isEmpty)
        #expect(FilmShelf.recognise("XT5_FLog2_FGamut_to_ACROS_BT.709_33grid_V.1.00.cube")?.film == .acros)
        #expect(FilmShelf.recognise("FLog2_to_ACROS+R_65grid.cube") == nil)
    }

    // MARK: The look, against the published formula
    @Test func followsFujisDataSheet() {
        for (light, code) in [(0.0, 95.0), (0.18, 400), (0.9, 570)] { #expect(abs(FilmLook.encode(light) * 1023 - code) < 0.6) }
        for x in stride(from: 0.0, through: 50, by: 0.37) { #expect(abs(FilmLook.decode(FilmLook.encode(x)) - x) < 1e-5 * max(x, 1)) }
    }
    @Test func identityTableRoundTrips() throws {
        let lights = (0..<256).map { 0.002 * pow(2, Double($0) / 256 * 13) }                                   // to 16× white
        let image = picture(256, 3) { x, y in let v = lights[x]; return y == 0 ? [v, v, v] : y == 1 ? [v, v * 0.5, v * 0.25] : [v * 0.3, v * 0.6, v] }
        let out = pixels(try FilmLook.apply(to: image, table: table { ($0, $1, $2) }, clip: nil))
        var worst = 0.0
        for y in 0..<3 { for x in 0..<256 {
            let v = lights[x], light: SIMD3<Double> = y == 0 ? [v, v, v] : y == 1 ? [v, v * 0.5, v * 0.25] : [v * 0.3, v * 0.6, v]
            let screen = SIMD3(pow(FilmLook.encode(light.x), 2.2), pow(FilmLook.encode(light.y), 2.2), pow(FilmLook.encode(light.z), 2.2))
            let want = to2020(screen), got = out[y * 256 + x]
            for c in 0..<3 { worst = max(worst, abs(Double(got[c]) / want[c] - 1)) }
            if y == 0 { #expect(abs(FilmLook.decode(pow(Double(got.y), 1 / 2.2)) / v - 1) < 0.02) }          // and back to the light we started with
        } }
        print("identity table: worst relative error \(worst)")
        #expect(worst < 0.003)
    }
    @Test func mixesChannelsTheRightWayRound() throws {
        // A straight-line recipe, which tetrahedral lookup must reproduce exactly.
        let f: (Double, Double, Double) -> (Double, Double, Double) = { r, g, b in (0.8 * g + 0.1, 0.5 * b + 0.2 * r, 0.9 * r) }
        let lights: [SIMD3<Double>] = [[0.18, 0.18, 0.18], [1, 0.1, 0.02], [0.02, 0.7, 0.2], [0.05, 0.1, 3], [0, 0, 0]]
        let out = pixels(try FilmLook.apply(to: picture(5, 1) { x, _ in lights[x] }, table: table(17, f), clip: nil))
        for (i, l) in lights.enumerated() {
            let c = f(FilmLook.encode(l.x), FilmLook.encode(l.y), FilmLook.encode(l.z)), want = to2020([pow(c.0, 2.2), pow(c.1, 2.2), pow(c.2, 2.2)])
            for k in 0..<3 { #expect(abs(Double(out[i][k]) - want[k]) < 0.0015, "patch \(i) channel \(k)") }
        }
    }
    @Test func blownHighlightsReachWhite() throws {
        let top = FilmLook.white(), image = picture(200, 1) { x, _ in let v = 0.18 * pow(top / 0.18, Double(x) / 199); return [v, v, v] }
        let identity = try table { ($0, $1, $2) }
        let with = pixels(try FilmLook.apply(to: image, table: identity, clip: top)), without = pixels(try FilmLook.apply(to: image, table: identity, clip: nil))
        #expect(abs(Double(with[199].y) - pow(FilmLook.encode(0.18 * exp2(6.4)), 2.2)) < 0.003 && with[199].y > without[199].y)
        #expect(abs(with[20].y - without[20].y) < 1e-4)                                                     // mid tones untouched
        #expect(zip(with, with.dropFirst()).allSatisfy { $0.y < $1.y })
    }
    /// A ramp written by PhotoFile as a 10-bit picture must not fall into 256 steps.
    @Test func smoothRampHasNoBanding() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let n = 8192, ramp = picture(n, 64) { x, _ in let v = FilmLook.decode(0.0929 + 0.9 * Double(x) / Double(n - 1)); return [v, v, v] }
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        // Range chosen so the output covers black to white.
        let look = try FilmLook.apply(to: ramp, table: table(65) { let f = { min(max(($0 - 0.0929) / 0.9, 0), 1) }; return (f($0), f($1), f($2)) }, clip: nil)
        let row = CGRect(x: 0, y: 32, width: n, height: 1)
        let exact = Set(pixels(look, p3, row).map { Int(($0.y * 1023).rounded()) }).count
        let file = folder.appending(path: "ramp.heic")
        try PhotoFile.write(look, to: file, metadata: [:], context: context)
        #expect((CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(file as CFURL, nil)!, 0, nil) as? [CFString: Any])?[kCGImagePropertyDepth] as? Int == 10)
        let saved = Set(pixels(try PhotoFile.open(file), p3, row).map { Int(($0.y * 1023).rounded()) }).count
        print("ramp: \(exact) of 1024 levels before saving, \(saved) after")
        #expect(exact > 1000 && saved > 800)
    }
    @Test func croppingAndTilesDontMatter() throws {
        let image = picture(700, 500) { x, y in [Double(x) / 300, Double(y) / 200, Double((x * 7 + y * 3) % 97) / 60] }
        let table = try table { ($1, $0, $2) }
        func finish(_ i: CIImage) throws -> CIImage { try Grain.add(to: FilmLook.apply(to: i, table: table, clip: 5), seed: 9) }
        let whole = pixels(try finish(image)), rect = CGRect(x: 123, y: 77, width: 301, height: 199)
        let part = pixels(try finish(image), FilmLook.linear2020, rect)
        for y in 0..<199 { for x in 0..<301 { #expect(whole[(500 - 77 - 199 + y) * 700 + 123 + x] == part[y * 301 + x]) } }
        // The same picture moved elsewhere gets the same result.
        let moved = pixels(try finish(image.transformed(by: .init(translationX: 1000, y: -300))))
        #expect(moved == whole)
    }

    /// ITU-R BT.2408 puts an 18 % grey card at 38 % HLG, so it must reach Fuji's table as mid grey.
    @Test func hlgPicturesPutMidGreyInPlace() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = FilmShelf(folder: folder.appending(path: "shelf")), hlg = CGColorSpace(name: CGColorSpace.itur_2100_HLG)!
        try shelf.import(from: write(cubeText(33) { ($0, $1, $2) }, "FLog2_to_ASTIA_33grid.cube"))
        var signal = [UInt16](); for _ in 0..<256 { for x in 0..<256 { let v = UInt16((x < 128 ? 0.38 : 0.2) * 65535); signal += [v, v, v, 65535] } }
        let image = CIImage(bitmapData: signal.withUnsafeBytes { Data($0) }, bytesPerRow: 256 * 8, size: .init(width: 256, height: 256), format: .RGBA16, colorSpace: hlg)
        let file = folder.appending(path: "hlg.heic")
        try context.writeHEIF10Representation(of: image, to: file, colorSpace: hlg, options: [:])
        let look = try FilmLook.approximate(finished: file, film: .astia, shelf: shelf), row = pixels(look, FilmLook.linear2020, .init(x: 0, y: 128, width: 256, height: 1))
        for (x, light) in [(60, 0.18), (200, 0.05)] {
            let got = pow(Double(row[x].y), 1 / 2.2)
            print("HLG \(light): code \(got), wanted \(FilmLook.encode(light))")
            #expect(abs(got - FilmLook.encode(light)) < 0.01)
        }
        let none = pixels(try FilmLook.approximate(finished: file, film: .astia, shelf: shelf, strength: 0), FilmLook.linear2020, .init(x: 60, y: 128, width: 1, height: 1))
        let original = pixels(try PhotoFile.open(file), FilmLook.linear2020, .init(x: 60, y: 128, width: 1, height: 1))
        #expect(abs(none[0].y - original[0].y) < 0.002)
    }

    // MARK: Grain
    func screen(_ image: CIImage) -> [SIMD4<Float>] { pixels(image, CGColorSpace(name: CGColorSpace.extendedDisplayP3)!) }
    func spread(_ v: [Float]) -> (mean: Double, spread: Double) {
        let m = v.reduce(0.0) { $0 + Double($1) } / Double(v.count)
        return (m, (v.reduce(0.0) { $0 + pow(Double($1) - m, 2) } / Double(v.count)).squareRoot())
    }
    func flat(_ v: Double, _ w: Int = 1600, _ h: Int = 700) -> CIImage {
        CIImage(color: CIColor(red: v, green: v, blue: v, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)!).cropped(to: .init(x: 0, y: 0, width: w, height: h))
    }
    @Test func grainHasTheRightStrength() throws {
        for (level, share) in [(0.5, 1.0), (0.2, pow(0.64, 0.7)), (0.85, pow(4 * 0.85 * 0.15, 0.7))] {
            let g = spread(screen(try Grain.add(to: flat(level), strength: 0.03, seed: 1)).map(\.y))
            print("grain at \(level): mean \(g.mean), spread \(g.spread), wanted \(0.03 * share)")
            #expect(abs(g.mean - level) < 0.001 && abs(g.spread / (0.03 * share) - 1) < 0.04)
        }
        for end in [0.0, 1.0] { #expect(spread(screen(try Grain.add(to: flat(end), seed: 1)).map(\.y)).spread < 1e-3) }
    }
    @Test func grainScalesWithThePicture() throws {
        func measure(_ width: Int) throws -> (spread: Double, neighbour: Double) {
            let px = screen(try Grain.add(to: flat(0.5, width, 400), strength: 0.03, seed: 4)).map { Double($0.y) - 0.5 }
            var same = 0.0, next = 0.0
            for i in 0..<px.count where i % width < width - 1 { same += px[i] * px[i]; next += px[i] * px[i + 1] }
            return ((same / Double(px.count)).squareRoot(), next / same)
        }
        let small = try measure(2000), large = try measure(8000)
        print("grain 2000 px: \(small), 8000 px: \(large)")
        #expect(abs(small.spread - large.spread) < 0.0015 && large.neighbour > 0.85 && small.neighbour < 0.7)
    }
    @Test func grainFollowsItsSeed() throws {
        func run(_ seed: UInt32, mono: Bool = false) throws -> [SIMD4<Float>] { screen(try Grain.add(to: flat(0.5, 600, 400), seed: seed, monochrome: mono)) }
        let a = try run(7)
        #expect(try run(7) == a)
        #expect(try run(8) != a)
        #expect(a.contains { abs($0.x - $0.y) > 0.002 })
        #expect(try run(7, mono: true).allSatisfy { abs($0.x - $0.y) < 0.001 && abs($0.z - $0.y) < 0.001 })
    }

    // MARK: Real raws (skipped when the public samples aren't here)
    @Test(.enabled(if: !raws.isEmpty)) func developsARealRaw() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = FilmShelf(folder: folder.appending(path: "shelf"))
        try shelf.import(from: write(cubeText(33) { ($0, $1, $2) }, "FLog2_to_ASTIA_33grid.cube"))
        for raw in Self.raws {
            let light = try FilmLook.linear(raw: raw), look = try FilmLook.develop(raw: raw, film: .astia, shelf: shelf)
            #expect(look.extent == CGRect(x: 0, y: 0, width: 7008, height: 4672))
            #expect(pixels(light, FilmLook.linear2020, .init(x: 0, y: 4100, width: 7008, height: 572)).contains { $0.y > 1.5 })   // nothing cut off at 1
            let strip = Crop.xpan.crop(look, position: 0.5), file = folder.appending(path: raw.lastPathComponent + ".heic")
            try PhotoFile.write(strip, to: file, metadata: PhotoFile.metadata(raw), context: context)
            let back = try PhotoFile.open(file)
            #expect(back.extent.size == strip.extent.size)
        }
    }
    @Test(.enabled(if: !raws.isEmpty)) func finishedFilesAreOnlyApproximate() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = FilmShelf(folder: folder.appending(path: "shelf")), raw = Self.raws[0]
        try shelf.import(from: write(cubeText(33) { ($0, $1, $2) }, "FLog2_to_ASTIA_33grid.cube"))
        let camera = try #require(CIRAWFilter(imageURL: raw)?.previewImage), file = folder.appending(path: "camera.heic")
        try PhotoFile.write(camera, to: file, metadata: [:], context: context)
        func middle(_ image: CIImage) -> Float {
            let small = image.transformed(by: .init(scaleX: 600 / image.extent.width, y: 600 / image.extent.width), highQualityDownsample: true)
            return pixels(small, CGColorSpace(name: CGColorSpace.displayP3)!, .init(x: 20, y: 20, width: 560, height: 360)).map(\.y).sorted()[560 * 180]
        }
        let guess = middle(try FilmLook.approximate(finished: file, film: .astia, shelf: shelf)), real = middle(try FilmLook.develop(raw: raw, film: .astia, shelf: shelf))
        print("middle brightness: \(real) from raw, \(guess) from the camera's JPEG")
        #expect(abs(guess - real) < 0.05)
    }

    // MARK: Our own films

    private static func apart(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        func lab(_ c: SIMD3<Double>) -> SIMD3<Double> { Oklab.from(.init(pow(c.x, 2.2), pow(c.y, 2.2), pow(c.z, 2.2))) }
        let d = lab(a) - lab(b); return (d * d).sum().squareRoot()
    }
    /// Whatever they do to colours, black, white and the order of the greys stay, nothing leaves the screen, and a small step in stays a small step out.
    @Test(arguments: [Film.kodachrome, .ektachrome, .ektar]) func ourOwnFilmsBehave(film: Film) throws {
        let recipe = try #require(film.recipe); var last = -1.0, worst = 0.0, isOnScreen = true
        #expect(recipe.base.recipe == nil, "made from one of Fuji's")
        for i in 0...40 {
            let v = Double(i) / 40, out = recipe(.init(repeating: v)), mean = (out.x + out.y + out.z) / 3
            #expect(mean > last && out.max() - out.min() < 0.06, "grey \(v) became \(out)"); last = mean
        }
        #expect(recipe(.zero).max() < 0.004 && recipe(.one).min() > 0.996)
        for r in 0...32 { for g in 0...32 { for b in 0...32 {
            let at = SIMD3(Double(r), Double(g), Double(b)) / 32, out = recipe(at); isOnScreen = isOnScreen && out.min() >= 0 && out.max() <= 1 && !out.x.isNaN
            // Judged as the eye does, in Oklab. 0.02 is about what can just be seen; a hard edge in a neon blue was 0.07.
            for step in [SIMD3(0.01, 0, 0), .init(0, 0.01, 0), .init(0, 0, 0.01)] where (at + step).max() <= 1 {
                worst = max(worst, Self.apart(out, recipe(at + step)))
            }
        } } }
        print("STEP \(film.title): at most \(worst)"); #expect(worst < 0.032 && isOnScreen)
        // Oklab there and back.
        let c = SIMD3(0.2, 0.5, 0.7), same = Oklab.light(Oklab.from(c)) - c; #expect(max(abs(same.x), abs(same.y), abs(same.z)) < 1e-6)
    }

    /// A film that's like Acros: grey, from how bright the eye finds the light, with a curve of its own.
    private func acrosLike(_ n: Int = 33) throws -> CubeFile {
        try CubeFile(Data(cubeText(n) { r, g, b in
            let v = FilmLook.encode((SIMD3(FilmLook.decode(r), FilmLook.decode(g), FilmLook.decode(b)) * SIMD3(0.2627, 0.6780, 0.0593)).sum()), s = min(max((v - 0.09) / 0.8, 0), 1); let out = s * s * (3 - 2 * s); return (out, out, out)
        }.utf8))
    }
    /// Our own black and white films see colours their own way. Greys keep their order, black stays black and white stays white.
    @Test(arguments: [Film.acrosRed, .triX, .hp5]) func ourOwnBlackAndWhiteBehaves(film: Film) throws {
        let recipe = try #require(film.recipe), sees = try #require(recipe.sees), n = 33, plain = try acrosLike(n), made = plain.changed(by: recipe); #expect(recipe.base == .acros && film.isMonochrome && abs(sees.sum() - 1) < 1e-9)
        func at(_ cube: CubeFile, _ r: Int, _ g: Int, _ b: Int) -> SIMD3<Double> { let i = (r + n * (g + n * b)) * 3; return .init(Double(cube.values[i]), Double(cube.values[i + 1]), Double(cube.values[i + 2])) }
        var last = -1.0, tint = 0.0, step = 0.0, plainStep = 0.0
        for i in 0..<n { let grey = at(made, i, i, i); #expect(grey.x >= last && abs(grey.x - recipe(at(plain, i, i, i)).x) < 1e-5, "greys only get the film's contrast"); last = grey.x }
        #expect(at(made, 0, 0, 0).x < 0.004 && at(made, n - 1, n - 1, n - 1).x > 0.996)
        for r in 0..<n { for g in 0..<n { for b in 0..<n {
            let c = at(made, r, g, b); tint = max(tint, c.max() - c.min()); #expect(c.min() >= 0 && c.max() <= 1 && !c.x.isNaN)
            for (x, y, z) in [(1, 0, 0), (0, 1, 0), (0, 0, 1)] where max(r + x, g + y, b + z) < n {
                step = max(step, abs(at(made, r + x, g + y, b + z).x - c.x)); plainStep = max(plainStep, abs(at(plain, r + x, g + y, b + z).x - at(plain, r, g, b).x))
            }
        } } }
        print("B&W \(film.title): steepest step \(step), Acros \(plainStep)"); #expect(tint < 1e-4 && step < plainStep * 2.5, "no hard edges between neighbouring colours")
    }
    /// What a red filter is for: a blue sky goes dark and red things go light, by less than two stops.
    @Test func theRedFilterDarkensTheSky() throws {
        let red = try #require(Film.acrosRed.recipe?.sees), sky = to2020([0.12, 0.27, 0.60]), brick = to2020([0.40, 0.12, 0.07]), skin = to2020([0.55, 0.33, 0.24])
        func stops(_ light: SIMD3<Double>) -> Double { log2(FilmLook.decode(CubeFile.code(light, red)) / (light * SIMD3(0.2627, 0.6780, 0.0593)).sum()) }
        print("RED FILTER sky \(stops(sky)), brick \(stops(brick)), skin \(stops(skin)) stops"); #expect(stops(sky) < -0.8 && stops(brick) > 0.8 && (0.1...0.8).contains(stops(skin)))
        #expect(abs(stops([0.18, 0.18, 0.18])) < 1e-6 && CubeFile.code([0, 0, 40], red) > FilmLook.encode(40 * 0.0593) - 0.1201, "greys stay, and nothing falls off a cliff")
    }

    // MARK: Fuji's real tables, when they're on this machine
    static let fuji = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../test_photos/fuji_luts/gfx-eterna-55-3d-lut-v110").standardizedFileURL
    static var haveFuji: Bool { FileManager.default.fileExists(atPath: fuji.path) && !raws.isEmpty }

    @Test(.enabled(if: haveFuji)) func fujisOwnTablesOnARealRaw() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = FilmShelf(folder: folder.appending(path: "shelf")), done = try shelf.import(from: Self.fuji)
        #expect(done.films == Film.allCases.filter { $0.fujis == $0 } && done.problems.isEmpty && shelf.missing.isEmpty)
        let light = try FilmLook.linear(raw: Self.raws[0]), srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        var seen: [Film: [SIMD4<Float>]] = [:]
        for film in Film.allCases {
            #expect(try shelf.cube(for: film).size == 65)
            let small = try FilmLook.apply(to: light, film: film, shelf: shelf).transformed(by: .init(scaleX: 1 / 32, y: 1 / 32))
            let px = pixels(small, srgb, CGRect(x: 2, y: 2, width: 200, height: 130))
            var total = SIMD4<Float>.zero, colour: Float = 0
            for p in px { total += p; colour += max(p.x, p.y, p.z) - min(p.x, p.y, p.z) }
            let mean = total / Float(px.count); colour /= Float(px.count)
            let bright = px.map(\.y).sorted()
            print("FUJI \(film.title): mean \(mean.x) \(mean.y) \(mean.z)  median \(bright[bright.count / 2])  colourfulness \(colour)")
            #expect(bright[bright.count / 2] > 0.1 && bright[bright.count / 2] < 0.85)
            if film.isMonochrome { #expect(colour < 0.004) } else { #expect(colour > 0.01) }
            seen[film] = px
        }
        // Each look really is a different look.
        for (a, b) in [(Film.astia, Film.realaAce), (.astia, .classicChrome), (.realaAce, .classicChrome)] {
            let one = seen[a]!, two = seen[b]!
            var gap: Float = 0
            for i in one.indices { let d = one[i] - two[i]; gap += max(abs(d.x), abs(d.y), abs(d.z)) }
            gap /= Float(one.count)
            print("FUJI \(a.title) vs \(b.title): \(gap)"); #expect(gap > 0.005)
        }
    }
}
