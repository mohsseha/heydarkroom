import Foundation

public enum FilmError: LocalizedError, Equatable {
    case badCube(String, String), notAFilm(String), wrongLog(String), stillZipped, nothingFound(String)
    case missing(Film), unsupportedRaw(String), graphics(String)

    public var errorDescription: String? {
        switch self {
        case .badCube(let file, let why): "\(file) isn't a usable colour table: \(why)"
        case .notAFilm(let file): "\(file) isn't one of Fuji's film looks. Choose a file from the F-Log2 folder, such as FLog2_to_ASTIA."
        case .wrongLog(let file): "\(file) is the F-Log2 C version. Choose the one in Fuji's F-Log2 folder instead."
        case .stillZipped: "Unzip Fuji's download first (tap it in Files), then choose the folder."
        case .nothingFound(let folder): "No Fuji film looks for F-Log2 in \(folder)."
        case .missing(let film): "\(film.title) hasn't been imported yet."
        case .unsupportedRaw(let file): "This version of iOS can't develop \(file) the way the film looks need."
        case .graphics(let why): "The film look couldn't run on this device: \(why)"
        }
    }
}

/// A 3D colour table in the .cube text format. Red changes fastest, then green, then blue.
public struct CubeFile: Sendable, Equatable {
    public let size: Int
    public let values: [Float]         // size³ × RGB
    public let notes: [String]         // the "#…" lines, where Fuji says which log and gamut it expects

    public init(contentsOf url: URL) throws {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard bytes < 40_000_000 else { throw FilmError.badCube(url.lastPathComponent, "it's far too big") }
        guard let data = try? Data(contentsOf: url) else { throw FilmError.badCube(url.lastPathComponent, "it couldn't be read") }
        try self.init(data, name: url.lastPathComponent)
    }

    public init(_ data: Data, name: String = "The file") throws {
        func bad(_ why: String) -> FilmError { .badCube(name, why) }
        var size = 0, values: [Float] = [], notes: [String] = [], number = 0
        for raw in data.split(whereSeparator: { $0 == 10 || $0 == 13 }) {
            number += 1
            guard let first = raw.first(where: { $0 != 32 && $0 != 9 }) else { continue }
            if first == UInt8(ascii: "#") { notes.append(String(decoding: raw, as: UTF8.self)); continue }
            if first >= UInt8(ascii: "A") {                      // a keyword, not numbers
                let words = String(decoding: raw, as: UTF8.self).split(whereSeparator: \.isWhitespace)
                switch words[0].uppercased() {
                case "LUT_3D_SIZE":
                    guard words.count == 2, let n = Int(words[1]), (2...65).contains(n) else { throw bad("the grid size isn't between 2 and 65") }
                    guard size == 0 else { throw bad("it gives its size twice") }
                    size = n; values.reserveCapacity(n * n * n * 3)
                case "LUT_1D_SIZE": throw bad("it's a 1D table, and film looks need a 3D one")
                case "DOMAIN_MIN": guard words.dropFirst().compactMap({ Float($0) }) == [0, 0, 0] else { throw bad("its input doesn't start at 0") }
                case "DOMAIN_MAX": guard words.dropFirst().compactMap({ Float($0) }) == [1, 1, 1] else { throw bad("its input doesn't end at 1") }
                case "TITLE": break
                default: throw bad("line \(number) isn't understood")
                }
                continue
            }
            guard size > 0 else { throw bad("there's no LUT_3D_SIZE before the numbers") }
            guard values.count < size * size * size * 3 else { throw bad("it has more colours than its size says") }
            guard let (r, g, b) = Self.triple(raw) else { throw bad("line \(number) isn't three numbers") }
            values.append(r); values.append(g); values.append(b)
        }
        guard size > 0 else { throw bad("there's no LUT_3D_SIZE line") }
        guard values.count == size * size * size * 3 else { throw bad("it has \(values.count / 3) colours instead of \(size * size * size)") }
        self.size = size; self.values = values; self.notes = notes
    }

    /// The same table with every colour it gives changed.
    func changed(by recipe: Recipe) -> CubeFile {
        var new = values
        let light = (0..<size).map { FilmLook.decode(Double($0) / Double(size - 1)) }
        for i in stride(from: 0, to: new.count, by: 3) {
            var colour = SIMD3(Double(values[i]), Double(values[i + 1]), Double(values[i + 2]))
            if let sees = recipe.sees { let at = i / 3; colour = grey(at: Self.code(.init(light[at % size], light[at / size % size], light[at / size / size]), sees)) }
            let out = recipe(colour)
            for c in 0..<3 { new[i + c] = Float(out[c]) }
        }
        return CubeFile(size: size, values: new, notes: notes)
    }
    /// How bright a black and white film finds this light, as F-Log2. It never strays as much as two stops from how bright the
    /// eye finds it, and gets there gently: a filter that cut deeper would leave hard edges and noise in strong colours.
    static func code(_ light: SIMD3<Double>, _ sees: SIMD3<Double>) -> Double {
        let eye = FilmLook.encode((light * SIMD3(0.2627, 0.6780, 0.0593)).sum()), film = FilmLook.encode((light * sees).sum()), most = 0.12
        return eye + most * tanh((film - eye) / most)
    }
    /// What the table makes of a grey.
    private func grey(at code: Double) -> SIMD3<Double> {
        let p = min(max(code, 0), 1) * Double(size - 1), i = min(Int(p), size - 2), f = p - Double(i), step = (1 + size + size * size) * 3
        func entry(_ k: Int) -> SIMD3<Double> { .init(Double(values[k * step]), Double(values[k * step + 1]), Double(values[k * step + 2])) }
        return entry(i) * (1 - f) + entry(i + 1) * f
    }
    private init(size: Int, values: [Float], notes: [String]) { self.size = size; self.values = values; self.notes = notes }

    /// Exactly three finite numbers. Done on bytes because the big tables have 275,000 lines.
    private static func triple(_ line: Data) -> (Float, Float, Float)? {
        var text = Array(line); text.append(0)
        return text.withUnsafeBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) { start in
                var at = UnsafeMutablePointer(mutating: start), out: [Float] = [0, 0, 0]
                for i in 0..<3 {
                    var end: UnsafeMutablePointer<CChar>? = nil
                    let v = strtof(at, &end)
                    guard let end, end != at, v.isFinite else { return nil }
                    out[i] = v; at = end
                }
                while at.pointee == 32 || at.pointee == 9 { at += 1 }
                return at.pointee == 0 ? (out[0], out[1], out[2]) : nil
            }
        }
    }
}

/// The looks you imported. Fuji's files are yours: the app copies them unchanged into its own folder and never ships them.
public struct FilmShelf: Sendable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }
    /// The app's own shelf.
    public static var standard: FilmShelf { .init(folder: .applicationSupportDirectory.appending(path: "Films", directoryHint: .isDirectory)) }

    public struct Imported: Sendable, Equatable {
        public var films: [Film] = []          // what this import added or replaced
        public var problems: [String] = []     // files that looked right but couldn't be used
    }

    public var available: [Film] { let have = best(); return Film.allCases.filter { have[$0.fujis] != nil } }
    public var missing: [Film] { let have = best(); return Film.allCases.filter { have[$0.fujis] == nil } }
    public func file(for film: Film) -> URL? { best()[film.fujis]?.url }
    public func cube(for film: Film) throws -> CubeFile {
        guard let url = file(for: film) else { throw FilmError.missing(film) }
        let table = try CubeFile(contentsOf: url)
        return film.recipe.map(table.changed) ?? table
    }

    /// Takes one .cube, any folder, or Fuji's whole unzipped package.
    @discardableResult public func `import`(from source: URL) throws -> Imported {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let name = source.lastPathComponent
        if source.pathExtension.lowercased() == "zip" { throw FilmError.stillZipped }

        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isFolder) else { throw FilmError.nothingFound(name) }
        if !isFolder.boolValue {
            guard let match = Self.recognise(name) else { throw Self.isLog2C(name) ? FilmError.wrongLog(name) : .notAFilm(name) }
            try take(source, as: match.film)
            return Imported(films: [match.film])
        }

        var found: [Film: (url: URL, grid: Int)] = [:]
        let walk = FileManager.default.enumerator(at: source, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        for case let url as URL in walk ?? .init() {
            guard let match = Self.recognise(url.lastPathComponent), match.grid > found[match.film]?.grid ?? -1 else { continue }
            found[match.film] = (url, match.grid)
        }
        guard !found.isEmpty else { throw FilmError.nothingFound(name) }
        var result = Imported()
        for film in Film.allCases {
            guard let url = found[film]?.url else { continue }
            do { try take(url, as: film); result.films.append(film) } catch { result.problems.append(error.localizedDescription) }
        }
        return result
    }

    /// Checks the table really works, then copies the file byte for byte.
    private func take(_ url: URL, as film: Film) throws {
        let cube = try CubeFile(contentsOf: url)
        if cube.notes.contains(where: { Self.isLog2C($0) }) { throw FilmError.wrongLog(url.lastPathComponent) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let home = folder.appending(path: url.lastPathComponent)
        guard home.standardizedFileURL != url.standardizedFileURL else { return }
        let new = folder.appending(path: ".new-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: new) }
        try FileManager.default.copyItem(at: url, to: new)
        _ = try FileManager.default.replaceItemAt(home, withItemAt: new)
    }

    private func best() -> [Film: (url: URL, grid: Int)] {
        var best: [Film: (url: URL, grid: Int)] = [:]
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] {
            guard let match = Self.recognise(url.lastPathComponent), match.grid > best[match.film]?.grid ?? -1 else { continue }
            best[match.film] = (url, match.grid)
        }
        return best
    }

    /// "FLog2_to_REALA-ACE_65grid_V.1.00.cube" is Reala Ace, 65. F-Log2 C, F-Log and Fuji's plain conversions (FLog2-709, WDR-709) are nil.
    static func recognise(_ name: String) -> (film: Film, grid: Int)? {
        let plain = name.uppercased().replacing(/[^A-Z0-9]/, with: "")
        guard name.lowercased().hasSuffix(".cube"),
              let m = plain.firstMatch(of: /FLOG2(?:FGAMUT)?TO([A-Z]+?)(?:BT709)?(?:(17|33|65)G[RI]+D|CUBE|V\d)/), let film = fujisNames[String(m.1)] else { return nil }
        return (film, m.2.flatMap { Int($0) } ?? 0)
    }
    /// What Fuji calls them in its file names, letters only.
    static let fujisNames: [String: Film] = ["ASTIA": .astia, "REALAACE": .realaAce, "CLASSICCHROME": .classicChrome, "ACROS": .acros, "VELVIA": .velvia, "PROVIA": .provia,
                                             "CLASSICNEG": .classicNeg, "PRONEGSTD": .proNeg, "ETERNA": .eterna, "ETERNABB": .bleachBypass]
    static func isLog2C(_ text: String) -> Bool { text.uppercased().replacing(/[^A-Z0-9]/, with: "").contains(/FLOG2C|FGAMUTC/) }
}
