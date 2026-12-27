import CoreImage
import Fixtures
import Foundation
import Synchronization
import Testing
@testable import HeyDarkroomCore

/// Going from one film to the next starts from what's kept. It must look exactly as if it had been made from scratch.
@Suite(.serialized) struct FilmChangeTests {
    static let shoot = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../test_photos/shoot").standardizedFileURL
    static var ready: Bool { FilmTests.haveFuji && [9394, 9395, 9396].allSatisfy { FileManager.default.fileExists(atPath: shoot.appending(path: "DSC0\($0).ARW").path) } }

    /// A darkroom of its own, and every line it writes about how long things took.
    final class Lines: Sendable { let all = Mutex<[String]>([]) }
    func room(_ dir: URL, _ lines: Lines = Lines()) throws -> Darkroom {
        let shelf = FilmShelf(folder: dir.appending(path: "films")); if shelf.available.isEmpty { try shelf.import(from: FilmTests.fuji) }
        var room = Darkroom(transcriber: ScriptedTranscriber(), ledger: Ledger(file: dir.appending(path: "ledger.json")), work: dir.appending(path: "work-\(UUID().uuidString)"), shelf: shelf)
        room.onTimes = { line in lines.all.withLock { $0.append(line) } }
        return room
    }
    func scratch() -> URL { let dir = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-test-\(UUID().uuidString)"); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); return dir }
    func frames(_ numbers: [Int], raw: Bool = true) -> [Frame] {
        numbers.map { n in
            var f = Frame(id: "S/\(n)", capturedAt: Date(timeIntervalSince1970: Double(n)))
            f.heif = Self.shoot.appending(path: "DSC0\(n).HIF"); if raw { f.raw = Self.shoot.appending(path: "DSC0\(n).ARW") }
            return f
        }
    }
    func pixels(_ url: URL) throws -> (size: CGSize, px: [SIMD4<Float>]) {
        let image = try PhotoFile.open(url)
        return (image.extent.size, FilmTests().pixels(image, CGColorSpace(name: CGColorSpace.displayP3)!, image.extent))
    }
    func farthest(_ a: [SIMD4<Float>], _ b: [SIMD4<Float>]) -> Float { zip(a, b).reduce(0) { max($0, abs($1.0.x - $1.1.x), abs($1.0.y - $1.1.y), abs($1.0.z - $1.1.z)) } }

    @Test(.enabled(if: ready), arguments: [(steps: [Step.stitch], count: 3, raw: true), ([.stitch], 2, false), ([], 1, true)])
    func theNextFilmMatchesOneMadeFresh(steps: [Step], count: Int, raw: Bool) async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let photos = frames(Array([9394, 9395, 9396].prefix(count)), raw: raw), lines = Lines(), used = try room(dir, lines), fresh = try room(dir)
        func job(_ film: Film) -> Job { Job(id: "j", frames: photos, steps: steps + [.look(film)]) }
        _ = try await used.develop(job(.classicChrome), quick: true)
        let next = try await used.develop(job(.velvia), quick: true), alone = try await fresh.develop(job(.velvia), quick: true)
        let a = try pixels(next.after), b = try pixels(alone.after)
        #expect(a.size == b.size && a.px.count > 1_000_000 && farthest(a.px, b.px) < 0.004)
        #expect(next.warnings == alone.warnings)
        #expect(used.lights.count == 1)
        let last = try #require(lines.all.withLock { $0.last }); print("NEXT FILM \(last)")
        #expect(!last.contains("open") && !last.contains("join") && !last.contains("fit"), "nothing but the colours is done again")
    }

    /// What's saved is made at full size, whatever was kept for the screen.
    @Test(.enabled(if: ready)) func savingNeverStartsFromThePreview() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let room = try room(dir), job = Job(id: "j", frames: frames([9394, 9395]), steps: [.stitch, .look(.velvia)]), one = Job(id: "k", frames: frames([9396]), steps: [.look(.velvia)])
        for job in [job, one] {
            let quick = try await room.develop(job, quick: true), kept = room.lights.count
            let full = try await room.develop(job), small = try PhotoFile.open(quick.after).extent, big = try PhotoFile.open(full.after).extent
            #expect(big.width > small.width * 2.5 && big.height > small.height * 2.5)
            #expect(room.lights.count == kept, "the full size isn't kept: it would fill the phone")
        }
    }

    @Test(.enabled(if: ready)) func keptOnlyForTheSamePhotosAndNoLongerThanNeeded() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let lines = Lines(), room = try room(dir, lines), other = try self.room(dir)
        func job(_ numbers: [Int], _ film: Film) -> Job { Job(id: "j", frames: frames(numbers), steps: [.stitch, .look(film)]) }
        _ = try await room.develop(job([9394, 9395], .classicChrome), quick: true)
        // Other photos under the same note: joined again, not taken from the shelf.
        let changed = try await room.develop(job([9395, 9396], .classicChrome), quick: true), alone = try await other.develop(job([9395, 9396], .classicChrome), quick: true)
        let a = try pixels(changed.after), b = try pixels(alone.after)
        #expect(room.lights.count == 2 && a.size == b.size && farthest(a.px, b.px) < 0.004)
        // Never more than two, however many you look at.
        for n in [9394, 9395, 9396] { _ = try await room.develop(Job(id: "k", frames: frames([n]), steps: [.look(.velvia)]), quick: true) }
        #expect(room.lights.count == LightShelf.most)
        room.discard(Job(id: "j", frames: [], steps: [])); #expect(room.lights.count == 2)          // both are from the other one by now
        room.discard(Job(id: "k", frames: [], steps: [])); #expect(room.lights.count == 0)
    }

    /// Made ahead while you look at the plain join. Tapping something else must not have to wait for it.
    @Test(.enabled(if: ready)) func gettingReadyHelpsAndStopsWhenAsked() async throws {
        let dir = scratch(); defer { try? FileManager.default.removeItem(at: dir) }
        let lines = Lines(), events = Said(); var made = try room(dir, lines); made.onEvent = { events.add($0) }; let room = made, plain = Job(id: "j", frames: frames([9394, 9395, 9396]), steps: [.stitch])
        let work = Task { try await room.getReady(plain) }
        try await Task.sleep(for: .seconds(0.4)); work.cancel(); let asked = Date.now
        await #expect(throws: CancellationError.self) { try await work.value }
        print("STOPPED after \(String(format: "%.2f", Date.now.timeIntervalSince(asked))) s")
        #expect(room.lights.count == 0)
        try await room.getReady(plain); #expect(room.lights.count == 1)
        _ = try await room.develop(Job(id: "j", frames: plain.frames, steps: [.stitch, .look(.velvia)]), quick: true)
        #expect(try #require(lines.all.withLock { $0.last }).contains("join") == false)
        #expect(events.all.last?.contains("Stitch, Velvia") == true); for line in events.all { #expect(!line.contains("DSC") && !line.contains("939") && !line.contains("/"), "\(line)") }
        // The times can be read off the phone, so nothing about the photos may be in them.
        for line in lines.all.withLock({ $0 }) { #expect(!line.contains("DSC") && !line.contains("/") && !line.contains("Velvia"), "\(line)") }
    }

    @Test func theTimesFileStaysSmall() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "times-\(UUID().uuidString).txt"); defer { try? FileManager.default.removeItem(at: file) }
        for run in 0..<2 { let log = TimeLog(file: file); for i in 0..<200 { log.add("run \(run) line \(i)") } }
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == TimeLog.most && lines.last?.hasSuffix(" run 1 line 199") == true && lines.contains { $0.hasSuffix(" --- opened") })
        #expect(lines.allSatisfy { $0.range(of: #"^\d\d-\d\d \d\d:\d\d:\d\d "#, options: .regularExpression) != nil }, "\(lines[0])")
    }
}
