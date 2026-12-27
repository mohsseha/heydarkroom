import Accelerate
import Foundation
import ImageIO

/// What the camera wrote down about focus. Sony keeps it in its own part of the file.
struct CameraFocus: Hashable, Sendable {
    var isManual: Bool
    /// Where the lens was focused, as Sony counts: higher is farther, 255 is as far as it goes.
    /// It can't be trusted as a distance in metres, so only changes between photos are used.
    var position: Int?

    static func read(_ url: URL) -> CameraFocus? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        return (try? file.read(upToCount: 1 << 18)).flatMap(read)
    }

    /// From the start of a raw, HEIF or JPEG file.
    static func read(_ data: Data) -> CameraFocus? {
        let b = [UInt8](data), starts: [[UInt8]] = [[0x49, 0x49, 42, 0, 8, 0, 0, 0], [0x4D, 0x4D, 0, 42, 0, 0, 0, 8]]
        guard b.count > 64, let base = (0..<b.count - 8).first(where: { i in (b[i] == 0x49 || b[i] == 0x4D) && starts.contains(Array(b[i..<i + 8])) }) else { return nil }
        let little = b[base] == 0x49
        func number(_ at: Int, _ size: Int) -> Int? {
            guard at >= 0, at + size <= b.count else { return nil }
            return (0..<size).reduce(0) { $0 | Int(b[at + $1]) << (8 * (little ? $1 : size - 1 - $1)) }
        }
        /// Where a tag's value is, and how many bytes of it there are.
        func find(_ tag: Int, in directory: Int?) -> (at: Int, count: Int)? {
            guard let directory, let entries = number(directory, 2), entries < 1000 else { return nil }
            for e in 0..<entries {
                let at = directory + 2 + 12 * e
                guard number(at, 2) == tag, let type = number(at + 2, 2), let count = number(at + 4, 4), count < b.count else { continue }
                let bytes = count * ([3: 2, 4: 4, 5: 8, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8][type] ?? 1)
                guard let start = bytes <= 4 ? at + 8 : number(at + 8, 4).map({ base + $0 }), start + bytes <= b.count else { return nil }
                return (start, bytes)
            }
            return nil
        }
        func pointer(_ tag: Int, in directory: Int?) -> Int? { find(tag, in: directory).flatMap { number($0.at, 4) }.map { base + $0 } }
        let main = base + 8
        guard let make = find(0x010F, in: main), String(decoding: b[make.at..<make.at + make.count], as: UTF8.self).uppercased().hasPrefix("SONY"),
              let notes = find(0x927C, in: pointer(0x8769, in: main)) else { return nil }
        // JPEG and HEIF files have twelve bytes of name in front.
        let directory = notes.count > 12 && b[notes.at..<notes.at + 4].elementsEqual("SONY".utf8) ? notes.at + 12 : notes.at
        guard let mode = find(0x201B, in: directory).map({ Int(b[$0.at]) }) else { return nil }
        var focus = CameraFocus(isManual: mode == 0)
        // This block is lightly scrambled. The mode is in it too: if that doesn't agree, this camera keeps things elsewhere.
        if let block = find(0x9402, in: directory), block.count > 0x2D, Int(plain[Int(b[block.at + 0x16])] & 0x7F) == mode {
            let position = Int(plain[Int(b[block.at + 0x2D])])
            if position > 0 { focus.position = position }
        }
        return focus
    }
    /// Sony writes byte x as x cubed, modulo 249.
    static let plain: [UInt8] = {
        var table = (0...255).map(UInt8.init)
        for x in 0..<249 { table[x * x * x % 249] = UInt8(x) }
        return table
    }()

    /// How blurred, as a part of the picture's long side, something sharp at one focus looks at the other.
    func blur(to other: CameraFocus, lens: Double, aperture: Double) -> Double? {
        guard let position, let there = other.position, lens > 0, aperture > 0 else { return nil }
        func size(_ p: Int) -> Double { p >= 255 ? 0 : exp2(5 - Double(p) / 16) }          // how large things come out on the sensor
        return lens * abs(size(position) - size(there)) / (36 * aperture)
    }
}

/// How much fine detail each part of a photo has, measured near full size: at the size of a preview, blur hardly shows.
struct DetailMap: Sendable {
    /// Pixels of the half-size copy in one block.
    static let block = 32, smallest = 2400
    let columns: Int, rows: Int
    /// Averages over 3 x 3 blocks.
    private let near: [Float]

    /// From the camera's own picture. Nil when it's too small to tell.
    init?(_ url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, max(w, h) >= Self.smallest,
              let half = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: max(w, h) / 2] as CFDictionary) else { return nil }
        self.init(half)
    }

    init?(_ half: CGImage) {
        let w = half.width, h = half.height
        var gray = [Float](repeating: 0, count: w * h)
        let drawn = gray.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            context.draw(half, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        guard drawn else { return nil }
        self.init(gray: gray, width: w, height: h)
    }

    /// `gray` runs from 0 to 1, as it looks on screen.
    init?(gray: [Float], width w: Int, height h: Int) {
        let n = Self.block
        columns = w / n; rows = h / n
        guard columns >= 3, rows >= 3, gray.count == w * h else { return nil }
        // Smooth away the noise in single pixels, then keep what changes from one pixel to the next.
        var gray = gray, smooth = [Float](repeating: 0, count: w * h), fine = smooth
        let taps = (-4...4).map { exp(-Float($0 * $0) / 2) }, total = taps.reduce(0, +), soft = taps.map { $0 / total }
        let edges: [Float] = [0, 1, 0, 1, -4, 1, 0, 1, 0].map { $0 * 255 }
        let isDone = gray.withUnsafeMutableBytes { g in smooth.withUnsafeMutableBytes { s in fine.withUnsafeMutableBytes { f in
            func plane(_ p: UnsafeMutableRawBufferPointer) -> vImage_Buffer { vImage_Buffer(data: p.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4) }
            var a = plane(g), b = plane(s), c = plane(f); let extend = vImage_Flags(kvImageEdgeExtend)
            return vImageConvolve_PlanarF(&a, &c, nil, 0, 0, soft, 1, 9, 0, extend) == kvImageNoError && vImageConvolve_PlanarF(&c, &b, nil, 0, 0, soft, 9, 1, 0, extend) == kvImageNoError
                && vImageConvolve_PlanarF(&b, &c, nil, 0, 0, edges, 3, 3, 0, extend) == kvImageNoError
        } } }
        guard isDone else { return nil }
        let columns = columns, rows = rows
        var blocks = [Float](repeating: 0, count: columns * rows)
        fine.withUnsafeBufferPointer { f in
            for r in 0..<rows { for y in r * n..<(r + 1) * n { for c in 0..<columns {
                var sum: Float = 0
                vDSP_svesq(f.baseAddress! + y * w + c * n, 1, &sum, vDSP_Length(n)); blocks[r * columns + c] += sum / Float(n * n)
            } } }
        }
        near = (0..<rows * columns).map { i in
            let r = i / columns, c = i % columns; var sum: Float = 0, count: Float = 0
            for y in max(0, r - 1)...min(rows - 1, r + 1) { for x in max(0, c - 1)...min(columns - 1, c + 1) { sum += blocks[y * columns + x]; count += 1 } }
            return sum / count
        }
    }

    /// The detail around a spot, given as 0...1 across and down. Nil too close to the edge.
    func around(_ p: SIMD2<Double>) -> Double? {
        let x = p.x * Double(columns) - 0.5, y = p.y * Double(rows) - 0.5
        guard x >= 1, y >= 1, x <= Double(columns - 2), y <= Double(rows - 2) else { return nil }
        let c = min(Int(x), columns - 2), r = min(Int(y), rows - 2), fx = Float(x - Double(c)), fy = Float(y - Double(r))
        func at(_ r: Int, _ c: Int) -> Float { near[r * columns + c] }
        return Double((at(r, c) * (1 - fx) + at(r, c + 1) * fx) * (1 - fy) + (at(r + 1, c) * (1 - fx) + at(r + 1, c + 1) * fx) * fy)
    }
}

/// Two photos of a join, compared wherever both show the same thing.
struct PairLook: Sendable, Equatable {
    var first: Int, second: Int, spots: Int
    /// How much sharper the first is in the middle of the range: 1 is twice as sharp, -1 half.
    var middle: Double
    /// The part of the spots where each is much sharper than the other.
    var firstSharper: Double, secondSharper: Double
    /// How much of the photo they share. A sliver along the edge proves nothing: lenses are softest there.
    var share: Double
    /// How differently they were exposed. A camera draws bright and dark parts with less detail, which isn't blur.
    var stops = 0.0

    /// Each is the sharper one somewhere, so they were focused at different distances.
    var isRefocused: Bool { min(firstSharper, secondSharper) > 0.12 }
    /// One is softer everywhere: it moved, or missed its focus.
    var softer: Int? { isRefocused || abs(middle) <= 0.4 + 0.3 * stops ? nil : middle > 0 ? second : first }
}

/// What went wrong while shooting a set of photos, in words that help the next time.
public struct ShotCheck: Sendable, Equatable {
    struct Facts: Sendable, Equatable {
        var name: String, lens: Double?, aperture: Double?, seconds: Double?, pixels = 7008.0, focus: CameraFocus?
    }
    /// Softer all over than another photo of the same place.
    public internal(set) var blurry: [Int] = []
    /// The photos from which the focus was different.
    public internal(set) var refocused: [Int] = []
    /// Focused at different distances, but not simply from one photo on.
    public internal(set) var isMixed = false
    public internal(set) var warnings: [String] = []

    /// Photos in the order they were taken.
    static func look(_ shots: [Facts], _ pairs: [PairLook]) -> ShotCheck {
        var check = ShotCheck()
        guard shots.count > 1 else { return check }
        let pairs = pairs.filter { $0.share >= 0.1 }
        // The camera's own record of focus comes first. A change counts once it would show at full size.
        let blurs = { (a: Facts, b: Facts) -> Double? in
            guard let lens = a.lens, let aperture = a.aperture, let there = b.focus else { return nil }
            return a.focus?.blur(to: there, lens: lens, aperture: aperture).map { $0 * a.pixels }
        }
        let isRecorded = shots.dropFirst().allSatisfy { blurs(shots[0], $0) != nil }
        var group = [Int](repeating: 0, count: shots.count)
        if isRecorded {
            var start = 0
            for i in shots.indices.dropFirst() {
                if blurs(shots[start], shots[i])! > 2.5 { start = i; check.refocused.append(i) }
                group[i] = check.refocused.count
            }
        } else {
            // Without it, the pictures tell. One change shows as photos on either side of it disagreeing, and none on the same side.
            let moved = pairs.filter(\.isRefocused)
            if !moved.isEmpty {
                let changes = shots.indices.dropFirst().filter { k in moved.allSatisfy { $0.first < k && $0.second >= k } }
                if changes.isEmpty { check.isMixed = true } else {
                    // Several places can fit. Take the one that the photos seen as alike disagree with least.
                    let k = changes.min { a, b in cost(a, pairs) < cost(b, pairs) }!
                    check.refocused = [k]; for i in k..<shots.count { group[i] = 1 }
                }
            }
        }
        check.blurry = Set(pairs.filter { group[$0.first] == group[$0.second] }.compactMap(\.softer)).sorted()
        check.warnings = [check.blurSentence(shots), check.focusSentence(shots)].compactMap { $0 }
        return check
    }
    private static func cost(_ k: Int, _ pairs: [PairLook]) -> Int { pairs.count { !$0.isRefocused && $0.first < k && $0.second >= k } }

    private func blurSentence(_ shots: [Facts]) -> String? {
        guard !blurry.isEmpty else { return nil }
        let names = blurry.map { Self.short(shots[$0].name) }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        var text = blurry.count == 1 ? "\(names) is blurry. " : blurry.count > 4 ? "\(blurry.count) of \(shots.count) are blurry. " : "\(names) are blurry. "
        // The rule of thumb, for looking closely at a sharp sensor: one over twice the lens length.
        let slow = blurry.compactMap { i in shots[i].lens.flatMap { lens in shots[i].seconds.flatMap { $0 * lens * 2 > 1.15 ? (lens, $0) : nil } } }
        if let (lens, _) = slow.max(by: { $0.0 < $1.0 }), slow.count * 2 >= blurry.count {
            let safe = [30, 60, 125, 250, 500, 1000, 2000, 4000].first { Double($0) >= lens * 1.8 } ?? 4000
            text += "Try 1/\(safe) at \(Int(lens.rounded())) mm."
        } else { text += "Something moved, or the focus missed." }
        return text
    }

    private func focusSentence(_ shots: [Facts]) -> String? {
        guard isMixed || !refocused.isEmpty else { return nil }
        let isManual = shots.compactMap(\.focus).count == shots.count && shots.allSatisfy { $0.focus!.isManual }
        let hint = isManual ? "Set it once, then leave it." : "Focus once, then switch to manual."
        if refocused.count == 1, let k = refocused.first { return "The focus moved at \(Self.short(shots[k].name)). \(hint)" }
        return (isMixed ? "The focus kept moving. " : "The focus moved \(refocused.count) times. ") + hint
    }

    /// "DSC09362" is 09362 to anyone reading the back of the camera.
    static func short(_ name: String) -> String { let digits = name.reversed().prefix { $0.isNumber }; return digits.count >= 3 ? String(digits.reversed()) : name }
}

/// Measured once for each photo, as it takes a moment, and a picture is often made more than once.
actor DetailShelf {
    private var known: [String: DetailMap?] = [:]
    func maps(_ files: [URL?]) async -> [DetailMap?] {
        let began = Date.now; defer { if Stitcher.showsNumbers { print("  check: looked at \(files.count) photos in \(String(format: "%.1f", Date.now.timeIntervalSince(began))) s") } }
        for some in stride(from: 0, to: files.count, by: 2).map({ files[$0..<min($0 + 2, files.count)] }) {          // two at a time: each takes some 70 MB
            guard !Task.isCancelled else { break }
            let missing = some.compactMap { $0 }.filter { known[$0.path] == nil }
            let new = await withTaskGroup(of: (String, DetailMap?).self, returning: [(String, DetailMap?)].self) { group in
                for file in missing { group.addTask { (file.path, autoreleasepool { DetailMap(file) }) } }
                var all: [(String, DetailMap?)] = []
                for await one in group { all.append(one) }
                return all
            }
            for (path, map) in new { known[path] = .some(map) }
        }
        return files.map { file in file.flatMap { known[$0.path] ?? nil } }
    }
}
