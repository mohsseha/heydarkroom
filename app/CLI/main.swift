#if os(macOS)
import CoreImage
import Fixtures
import Foundation
import ImageIO
import HeyDarkroomCore

/// The app without the phone, for testing on the Mac.
///   heydarkroom fixture <folder>                  build a pretend camera card
///   heydarkroom looks <raw or HEIF> --films <Fuji's folder> --out <folder>   small samples of every look, to compare by eye
///   heydarkroom say "<note>" <photo> [<photo> ...] --out <folder> [--films <Fuji's folder>]   do one typed note on loose photos
///   heydarkroom eyes <folder>                    whose eyes are shut, photo by photo
///   heydarkroom hear <folder of sound clips>    what each of Apple's two speech engines wrote
///   heydarkroom read <file saved from hear> [--backup claudeLight]    what a language model makes of those words (--sound <folder>: Gemini hears the clips)
///   heydarkroom notes <card> [--scripted]         list what the notes ask for
///   heydarkroom run <card> --out <folder> [--scripted] [--films <Fuji's folder>]   do the work and keep every result
struct FolderSaver: ResultSaver {
    let folder: URL
    func save(_ photo: FinishedPhoto) async throws -> String {
        guard let file = photo.edited ?? photo.original else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: file.lastPathComponent)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: file, to: target)
        try FileManager.default.setAttributes([.creationDate: photo.capturedAt], ofItemAtPath: target.path)
        return target.lastPathComponent
    }
}

/// --deaf: speech recognition doesn't work, as in the simulator, so a backup has only the sound to go by.
struct NoSpeech: Transcriber { func transcribe(_ clip: URL) async throws -> [String] { throw SpeechTrouble.modelMissing } }
let args = Array(CommandLine.arguments.dropFirst())
func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
/// "light sky -35; straighten; square; velvia; balance"
func steps(_ text: String) -> [Step] {
    text.split(separator: ";").compactMap { let w = $0.split(separator: " ").map(String.init)
        if let knob = Tweak.Knob(rawValue: w[0]), w.count == 7 { let b = w[3...].map { Double($0)! / 1000 }; return .tune(Tweak(knob, Tweak.Part(rawValue: w[1])!, Int(w[2])!, at: Spot(CGRect(x: b[1], y: 1 - b[2], width: b[3] - b[1], height: b[2] - b[0]), "it"))) }          // with its box, as a model gives it
        if let knob = Tweak.Knob(rawValue: w[0]) { return .tune(Tweak(knob, Tweak.Part(rawValue: w[1])!, Int(w[2])!)) }
        return w[0] == "balance" ? .balance(nil) : w[0] == "straighten" ? .straighten : w[0] == "eyes" ? .levelEyes : w[0] == "mirror" ? .mirror : w[0] == "closer" ? .closer(Tweak.Part(rawValue: w[1])!, Int(w[2])!) : w[0] == "turn" ? .turn(Double(w[1])!) : w[0] == "xpan" ? .xpan : Crop(rawValue: w[0]).map(Step.crop) ?? Film(rawValue: w[0]).map(Step.look) }.inOrder
}
guard args.count >= 2 else { print("usage: heydarkroom fixture|notes|run <folder> [--out <folder>] [--scripted]"); exit(2) }
let card = URL(filePath: args[1])

do {
    if args[0] == "many" { try SamplePictures.many(Int(value("--count") ?? "400") ?? 400, at: card, from: URL(filePath: "test_photos")); print("Made a big card at \(card.path)"); exit(0) }
    if args[0] == "samples" { try SamplePictures.make(at: card, from: URL(filePath: "test_photos")); print("Made the sample pictures at \(card.path)"); exit(0) }
    if args[0] == "fixture", let raw = value("--raw") { try await FixtureCard.make(at: card, raw: URL(filePath: raw)); print("Made a raw card at \(card.path)"); exit(0) }
    if args[0] == "fixture" { try FixtureCard.make(at: card); print("Made a pretend card at \(card.path)"); exit(0) }
    if args[0] == "eyes" {
        let files = try FileManager.default.contentsOfDirectory(at: card, includingPropertiesForKeys: nil).filter { ["JPG", "HIF", "ARW"].contains($0.pathExtension.uppercased()) }
        for file in files.sorted(by: { $0.path < $1.path }) {
            do { let r = try await EyeChecker().check(file); print("\(file.lastPathComponent)  \(r.someoneBlinked ? "CLOSED" : "-")  \(r.faces.map { "\($0.state.rawValue) \($0.openness.map { String(format: "%.2f", $0) } ?? "?")" }.joined(separator: ", "))") }
            catch { print("\(file.lastPathComponent)  ! \(error.localizedDescription)") }
        }
        exit(0)
    }
    if args[0] == "wishes" {          // requests, one a line, with what each should take: tests/edits.tsv. Then what's done already, and what was said before (tests/followups.tsv). --every 4 --from 0 does a quarter of them
        let key = args.contains("--gemini") ? ProcessInfo.processInfo.environment["GEMINI_API_KEY"] : nil, every = Int(value("--every") ?? "1")!, from = Int(value("--from") ?? "0")!; var good = 0, count = 0
        var room = Darkroom(transcriber: NoSpeech(), ledger: Ledger(file: URL(filePath: NSTemporaryDirectory()).appending(path: "wishes.json")), work: URL(filePath: NSTemporaryDirectory()))
        if args.contains("--log") { room.onEvent = { print("  " + $0) } }
        for (i, line) in try String(contentsOf: card, encoding: .utf8).split(separator: "\n").filter({ !$0.hasPrefix("#") }).enumerated() where i % every == from {
            let part = line.split(separator: "\t").map(String.init), heard = value("--clips") == nil ? [part[0]] : (try? await AppleTranscriber.forEdits.transcribe(URL(filePath: value("--clips")!).appending(path: "\(i).m4a"))) ?? [], began = Date.now, talk = Talk(earlier: part.count > 3 ? part[3].split(separator: "|").map(String.init) : [], done: part.count > 2 ? Job(id: "t", frames: [], steps: steps(part[2])) : nil, answer: part.count > 4 ? part[4] : ""), advice = try? await room.advice(heard, talk, gemini: key, by: value("--model") ?? GeminiModel.light.rawValue, debug: args.contains("--debug") ? ProcessInfo.processInfo.environment["GEMINI_API_KEY"] : nil), got = advice?.wishes ?? []
            if args.contains("--say") { print("“\(part[0])”  ->  \(advice?.tools ?? "")\n      “\(advice?.words ?? "")”") }
            let words = got.map(\.inDetail)
            // Each part finds its own tool, and nothing may be left over.
            var left = words, isRight = part.count < 2; let wanted = part.count < 2 ? [] : part[1].split(separator: ";").map(String.init), extra = wanted.filter { $0 == "?" }.count
            let missing = wanted.filter { $0 != "?" }.filter { want in guard let at = left.firstIndex(where: { try! $0.contains(Regex(want)) }) else { return true }; left.remove(at: at); return false }
            if !isRight { isRight = missing.isEmpty && left.count <= extra }
            count += 1; if isRight { good += 1 }; if !isRight || part.count < 2 { print("\(part[0])  \(heard == [part[0]] ? "" : "heard \(heard)")  ->  \(words.joined(separator: ", "))   \(String(format: "%.1f", Date.now.timeIntervalSince(began))) s") }
        }
        if args.contains("--debug") { try await Task.sleep(for: .seconds(8)) }          // the other one may still be thinking
        print("\(good) of \(count)"); exit(0)
    }
    if args[0] == "see", let out = value("--out") {          // photos and what you say about them, one a line: photo, words, where it should point ("0.45 0.47", from the top left). --looks 3: it checks its own work, and every round is kept
        let key = ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? "", model = value("--model") ?? GeminiModel.light.rawValue, every = Int(value("--every") ?? "1")!, from = Int(value("--from") ?? "0")!, looks = Int(value("--looks") ?? "1")!, blind = args.contains("--blind")
        let shelf = FilmShelf(folder: FileManager.default.temporaryDirectory.appending(path: "heydarkroom-edit-films")); if shelf.available.isEmpty, let films = value("--films") { try shelf.import(from: URL(filePath: films)) }
        let work = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-see-\(UUID().uuidString)"); var room = Darkroom(transcriber: NoSpeech(), ledger: Ledger(file: work.appending(path: "l.json")), work: work, shelf: shelf); defer { try? FileManager.default.removeItem(at: work) }
        room.onEvent = { if $0.contains("failed") { print("   " + $0) } }; try FileManager.default.createDirectory(at: URL(filePath: out), withIntermediateDirectories: true)
        for (i, line) in try String(contentsOf: card, encoding: .utf8).split(separator: "\n").filter({ !$0.hasPrefix("#") }).enumerated() where i % every == from {
            let part = line.split(separator: "\t").map(String.init), photo = URL(filePath: part[0]), isRaw = ["ARW", "DNG", "NEF", "CR2", "RAF"].contains(photo.pathExtension.uppercased()); var frame = Frame(id: "see-\(i)", capturedAt: .now); if isRaw { frame.raw = photo } else { frame.jpeg = photo }
            func keep(_ file: URL, _ round: Int) throws { let to = URL(filePath: out).appending(path: String(format: "%02d-%d.jpg", i, round)); try? FileManager.default.removeItem(at: to); try CIContext().writeJPEGRepresentation(of: PhotoFile.open(file, fitting: 1200), to: to, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) }
            var job = Job(id: "see-\(i)", frames: [frame], steps: []); if isRaw { job.start = .raw }
            print("\(i)  \(photo.lastPathComponent)  “\(part[1])”")
            do {
                var made = isRaw ? try await room.develop(job, quick: true) : nil; let first = made?.after ?? photo; try keep(first, 0)
                let before = try await room.glance(at: first, made); var advice = try await room.advice([part[1]], gemini: key, showing: blind ? nil : before, by: model), round = 1
                while true {
                    print("   \(round): “\(advice.thought)” \(advice.result)  \(advice.tools.isEmpty ? "good as it is" : advice.tools)  \(String(format: "%.1f", advice.seconds)) s"); if advice.wishes.isEmpty { break }
                    job.take(advice.wishes); made = try await room.develop(job, quick: true); try keep(made!.after, round)
                    if round == 1 {
                        let pointed = job.steps.compactMap { if case .closeOn(let spot, _) = $0 { spot } else { nil } }.first ?? job.held, want = part.count > 2 ? part[2].split(separator: " ").compactMap { Double($0) } : []
                        if want.count == 2 { print("   \(pointed.map { $0.x < want[0] && $0.x + $0.width > want[0] && 1 - $0.y - $0.height < want[1] && 1 - $0.y > want[1] ? "RIGHT" : "WRONG" } ?? "NOTHING")") }
                    }
                    guard round < looks, round > 1 || advice.isWorthALook else { break }
                    advice = try await room.check([part[1]], Talk(done: job), gemini: key, was: before, now: room.glance(at: made!.after, made), by: value("--second") ?? model); round += 1
                }
                print("   = \(job.steps.map(\.inDetail).joined(separator: ", ")) \(made?.warnings.joined(separator: " ") ?? "")")
            } catch { print("   ! \(error.localizedDescription)") }
        }
        exit(0)
    }
    if args[0] == "judge", let out = value("--out") {          // tests/checks.tsv: does it see when an edit went wrong, and does it make it better?
        let key = ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? "", model = value("--model") ?? GeminiModel.light.rawValue, every = Int(value("--every") ?? "1")!, from = Int(value("--from") ?? "0")!
        let shelf = FilmShelf(folder: FileManager.default.temporaryDirectory.appending(path: "heydarkroom-edit-films")), work = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-judge-\(UUID().uuidString)"), room = Darkroom(transcriber: NoSpeech(), ledger: Ledger(file: work.appending(path: "l.json")), work: work, shelf: shelf); defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: URL(filePath: out), withIntermediateDirectories: true)
        for (i, line) in try String(contentsOf: card, encoding: .utf8).split(separator: "\n").filter({ !$0.hasPrefix("#") }).enumerated() where i % every == from {
            let part = line.split(separator: "\t").map(String.init), photo = URL(filePath: part[0]); var job = Job(id: "judge-\(i)", frames: [Frame(id: "judge-\(i)", jpeg: photo, capturedAt: .now)], steps: steps(part[2]))
            func keep(_ file: URL, _ round: Int) throws { let to = URL(filePath: out).appending(path: String(format: "%02d-%d.jpg", i, round)); try? FileManager.default.removeItem(at: to); try CIContext().writeJPEGRepresentation(of: PhotoFile.open(file, fitting: 1200), to: to, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) }
            print("\(i)  \(photo.lastPathComponent)  “\(part[1])”")
            do {
                let made = try await room.develop(job, quick: true); try keep(photo, 0); try keep(made.after, 1)
                let advice = try await room.check([part[1]], Talk(done: job), gemini: key, was: room.glance(at: photo), now: room.glance(at: made.after, made), by: model)
                print("   \(part[3].split(separator: "|").contains(Substring(advice.result)) ? "RIGHT" : "WRONG") \(part[2]) -> \(advice.result)  “\(advice.thought)”  \(advice.wishes.map(\.inDetail).joined(separator: ", "))  \(String(format: "%.1f", advice.seconds)) s")
                if !advice.wishes.isEmpty { job.take(advice.wishes); let better = try await room.develop(job, quick: true); try keep(better.after, 2) }
            } catch { print("   ! \(error.localizedDescription)") }
        }
        exit(0)
    }
    if args[0] == "edit", let out = value("--out") {          // "light sky -35; straighten; square; velvia" on one or more photos
        let steps = steps(args[1])
        let shelf = FilmShelf(folder: FileManager.default.temporaryDirectory.appending(path: "heydarkroom-edit-films")); if shelf.available.isEmpty, let films = value("--films") { try shelf.import(from: URL(filePath: films)) }
        let work = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-edit-\(UUID().uuidString)"), room = Darkroom(transcriber: NoSpeech(), ledger: Ledger(file: work.appending(path: "l.json")), work: work, shelf: shelf)
        defer { try? FileManager.default.removeItem(at: work) }
        let photos = args.dropFirst(2).prefix { !$0.hasPrefix("--") }
        for photo in photos {
            let file = URL(filePath: photo), name = file.deletingPathExtension().lastPathComponent, isRaw = ["ARW", "DNG"].contains(file.pathExtension.uppercased())
            var frame = Frame(id: name, capturedAt: .now); if isRaw { frame.raw = file } else if file.pathExtension.uppercased() == "JPG" { frame.jpeg = file } else { frame.heif = file }
            var seen: Double?          // where the crop sat in the small one, as the app hands it on
            for quick in args.contains("--both") ? [true, false] : [!args.contains("--full")] {
                let began = Date.now, made = try await room.develop(Job(id: "edit-\(name)", frames: [frame], steps: steps), position: seen, quick: quick); seen = made.strip?.position
                try FileManager.default.createDirectory(at: URL(filePath: out), withIntermediateDirectories: true)
                let to = URL(filePath: out).appending(path: "\(name)\(quick ? "" : "-full").heic"); try? FileManager.default.removeItem(at: to); try FileManager.default.copyItem(at: made.after, to: to)
                print("\(to.lastPathComponent)  \(made.warnings.joined(separator: " "))  \(String(format: "%.1f", Date.now.timeIntervalSince(began))) s")
            }
        }
        exit(0)
    }
    // Which model helps when the Mac isn't sure: --backup claudeLight, with the key in the environment (never as an argument, where it would be kept in the shell's history).
    let choice = Backup(rawValue: value("--backup") ?? "none") ?? .none, environment = ProcessInfo.processInfo.environment
    let backup = choice.reader(key: choice.company == .claude ? environment["ANTHROPIC_API_KEY"] : environment["GEMINI_API_KEY"])
    if args[0] == "hear" {
        setvbuf(stdout, nil, _IOLBF, 0)
        for clip in try FileManager.default.contentsOfDirectory(at: card, includingPropertiesForKeys: nil).filter({ $0.pathExtension == "m4a" }).sorted(by: { $0.path < $1.path }) {
            print(([clip.deletingPathExtension().lastPathComponent] + ((try? await AppleTranscriber().transcribe(clip)) ?? ["", ""])).joined(separator: "\t"))
        }
        exit(0)
    }
    if args[0] == "read" {
        setvbuf(stdout, nil, _IOLBF, 0)
        let temporary = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-read"), room = Darkroom(transcriber: ScriptedTranscriber(), backup: backup, phone: args.contains("--plain") ? nil : PhoneReader(), ledger: Ledger(file: temporary.appending(path: "ledger.json")), work: temporary)
        let every = Int(value("--every") ?? "1") ?? 1, from = Int(value("--from") ?? "0") ?? 0
        for (i, line) in try String(contentsOf: card, encoding: .utf8).split(separator: "\n").enumerated() where i % every == from {
            let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init), start = Date(), clip = value("--sound").map { URL(filePath: $0).appending(path: "\(c[0]).m4a") }, got = try await room.understand(c[1...2].filter { !$0.isEmpty }, clip: clip)
            let meaning = got.note.flatMap { $0.isClear ? "\($0.selection) \($0.steps.map(\.title).joined(separator: "+"))" : nil } ?? "?"
            print((c[0...2] + [meaning, got.isSure ? "sure" : "suggested", String(format: "%.1f", Date().timeIntervalSince(start)), got.problem ?? "", got.said, got.note?.cancelled == true ? "forget" : ""]).joined(separator: "\t"))
        }
        exit(0)
    }
    if args[0] == "facts" {          // camera settings of these photos; no picture, no place
        for file in args.dropFirst().map({ URL(filePath: $0) }) {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any], let e = all["{Exif}"] as? [String: Any] else { continue }
            func n(_ key: String) -> Double { e[key] as? Double ?? 0 }
            print(file.lastPathComponent, "1/\(Int((1 / max(n("ExposureTime"), 1e-6)).rounded()))", "f\(n("FNumber"))", "iso \((e["ISOSpeedRatings"] as? [Int])?.first ?? 0)", "\(n("FocalLenIn35mmFilm"))mm", all["ProfileName"] ?? "no profile", "\(all["Depth"] ?? 0) bit", "wb \(e["WhiteBalance"] ?? "?")", "turned \(all["Orientation"] ?? "?")")
        }
        exit(0)
    }
    if args[0] == "think" {          // rambling notes with a made-up shoot around them: does the model pick the right photos and steps?
        setvbuf(stdout, nil, _IOLBF, 0)
        let every = Int(value("--every") ?? "1") ?? 1, from = Int(value("--from") ?? "0") ?? 0, reader: any NoteReader = backup ?? PhoneReader()
        for (i, line) in try String(contentsOf: card, encoding: .utf8).split(separator: "\n").filter({ !$0.hasPrefix("#") }).enumerated() where i % every == from {
            let c = line.split(separator: "\t").map(String.init), shoot = Shoot(c[0]), began = Date()
            var got = "failed"
            do {
                let r = try await reader.read(Heard(versions: Array(c[2...]), timeline: Timeline(around: shoot.note, frames: shoot.frames, clips: shoot.clips)))
                got = Shoot.short(r) + (r.isSure ? "" : " ?")
            } catch { got = "failed: \(error.localizedDescription)" }
            let right = c[1].split(separator: "|").map(String.init).contains(got.replacing(" ?", with: ""))
            print("\(right ? "ok   " : "WRONG")  \(got)\t(want \(c[1]))\t\(String(format: "%.1f", Date().timeIntervalSince(began)))s\t\(c[2].prefix(90))")
            if args.contains("--show") { print(Timeline(around: shoot.note, frames: shoot.frames, clips: shoot.clips).text + "\n") }
        }
        exit(0)
    }
    if args[0] == "links" {          // heydarkroom links <first photo> <more photos>: which show the same place
        let files = args.dropFirst().filter { !$0.hasPrefix("--") }.map { URL(filePath: $0) }, began = Date(), links = try await Stitcher.links(files)
        for (i, row) in links.enumerated() { print(files[i].deletingPathExtension().lastPathComponent, row.map { String(format: "%4d", $0) }.joined()) }
        print(String(format: "%.1f s", Date().timeIntervalSince(began))); exit(0)
    }
    if args[0] == "looks" {
        let out = URL(filePath: value("--out") ?? "."), shelf = FilmShelf(folder: value("--shelf").map { URL(filePath: $0) } ?? FileManager.default.temporaryDirectory.appending(path: "heydarkroom-work/Films"))
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if let films = value("--films") { try shelf.import(from: URL(filePath: films)) }
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false]), name = card.deletingPathExtension().lastPathComponent
        func save(_ image: CIImage, _ look: String) throws {
            let s = 1400 / max(image.extent.width, image.extent.height), file = out.appending(path: "\(name)-\(look).jpg")
            try context.writeJPEGRepresentation(of: image.transformed(by: .init(scaleX: s, y: s)), to: file, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            print(file.path)
        }
        try save(PhotoFile.open(card), "0-Apple")
        for (i, film) in shelf.available.enumerated() {
            let plain = card.pathExtension.uppercased() == "ARW" ? try FilmLook.develop(raw: card, film: film, shelf: shelf) : try FilmLook.approximate(finished: card, film: film, shelf: shelf)
            try save(Grain.add(to: plain, strength: film.grain, seed: 1, monochrome: film.isMonochrome), "\(i + 1)-\(film.title.replacing(" ", with: ""))")
        }
        exit(0)
    }
    let out = URL(filePath: value("--out") ?? NSTemporaryDirectory() + "heydarkroom")
    let ledger = Ledger(file: out.appending(path: "ledger.json"))
    let work = FileManager.default.temporaryDirectory.appending(path: "heydarkroom-work")
    let shelf = FilmShelf(folder: work.appending(path: "Films"))
    if let films = value("--films") { print("Film looks: \(try shelf.import(from: URL(filePath: films)).films.map(\.title).joined(separator: ", "))") }
    let ears: any Transcriber = if args.contains("--deaf") { NoSpeech() } else if args.contains("--scripted") { ScriptedTranscriber() } else { AppleTranscriber() }
    let darkroom = Darkroom(transcriber: ears, backup: backup, phone: PhoneReader(), ledger: ledger, work: work, shelf: shelf)
    if args[0] == "say" {
        let files = args.dropFirst(2).prefix { !$0.hasPrefix("--") }.map { URL(filePath: $0) }
        let frames = files.enumerated().map { i, file in
            var frame = Frame(id: file.deletingPathExtension().path, capturedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)))
            if file.pathExtension.uppercased() == "ARW" { frame.raw = file } else { frame.heif = file }
            return frame
        }
        if args.contains("--speed") {          // the same photos as shot, then in film A, B and A again, as when you tap from one to the next
            var room = darkroom; room.onTimes = { print("  " + $0) }
            var pairs: [Frame] = []
            for frame in frames { if let i = pairs.firstIndex(where: { $0.id == frame.id }) { pairs[i].raw = pairs[i].raw ?? frame.raw; pairs[i].heif = pairs[i].heif ?? frame.heif } else { pairs.append(frame) } }
            let base: [Step] = (pairs.count > 1 ? [.stitch] : []) + (args.contains("--wide") ? [.xpan] : []), films = Array(shelf.available.prefix(2)); let id = "app|\(UUID().uuidString)"
            guard films.count == 2 else { print("Needs two film looks."); exit(1) }
            for (name, steps, quick) in [("as shot", base, true), ("film A", base + [.look(films[0])], true), ("film B", base + [.look(films[1])], true), ("film A again", base + [.look(films[0])], true)]
                + (args.contains("--full") ? [("film B, to save", base + [.look(films[1])], false)] : []) where !steps.isEmpty {
                print(name); _ = try await room.develop(Job(id: id, frames: pairs, steps: steps), quick: quick)
                if name == "as shot", args.contains("--ready") { print("meanwhile"); try await room.getReady(Job(id: id, frames: pairs, steps: steps)) }
            }
            print("small ones"); _ = await room.filmSamples(of: pairs[0])
            exit(0)
        }
        guard case .ready(let whole) = darkroom.plan(frames, saying: args[1]) else { print("? \(darkroom.plan(frames, saying: args[1]))"); exit(1) }
        for job in whole.split {
            let began = Date.now, done = try await darkroom.develop(job, quick: args.contains("--quick"))
            for w in done.warnings { print("! \(w)") }
            if args.contains("--quick") { print("  a preview only, \(String(format: "%.1f", Date.now.timeIntervalSince(began))) s: \(done.after.path)"); continue }
            let saved = try await darkroom.accept(done, saver: FolderSaver(folder: out))
            print("+ \(saved.joined(separator: ", "))  \(done.strip?.reason ?? "")  \(String(format: "%.1f", Date.now.timeIntervalSince(began))) s")
        }
        exit(0)
    }
    var room = darkroom; if args.contains("--today") { room.scanner.since = Calendar.current.startOfDay(for: Date()) }
    let reading = try await room.readNotes(from: card)
    if args.contains("--report") { print(reading.report.joined(separator: "\n")) }
    if args.contains("--show") {          // exactly what a language model is told, and what each one answers
        for clip in reading.clips {
            guard let said = reading.said[clip.key] else { continue }
            let heard = Heard(versions: (try? await AppleTranscriber().transcribe(clip.listenTo!)) ?? [said], timeline: Timeline(around: clip, frames: reading.frames, clips: reading.clips, said: reading.said))
            print("=====\n\(heard.timeline!.text)\n\(heard.versions.enumerated().map { "\($0 + 1): \($1)" }.joined(separator: "\n"))")
            for reader in [PhoneReader(), backup].compactMap({ $0 }) as [any NoteReader] {
                for _ in 1..<(Int(value("--times") ?? "1") ?? 1) {          // the engines never write quite the same thing twice
                    let again = Heard(versions: (try? await AppleTranscriber().transcribe(clip.listenTo!)) ?? [said], timeline: heard.timeline), began = Date()
                    do { let r = try await reader.read(again); print("-> \(Shoot.short(r))\(r.isSure ? "" : " ?")\(r.note.isRough ? " (roughly)" : "") \(String(format: "%.1f", Date().timeIntervalSince(began)))s") } catch { print("-> failed: \(error)") }
                }
                do { let r = try await reader.read(heard); print("-> \(type(of: reader)): \(Shoot.short(r))\(r.isSure ? "" : " ?")\(r.note.isRough ? " (roughly)" : "")") } catch { print("-> \(type(of: reader)) failed: \(error)") }
            }
        }
        exit(0)
    }
    for w in reading.warnings { print("! \(w)") }
    for note in reading.notes {
        print("\(note.clip.id)  “\(note.transcript)”")
        switch note.outcome {
        case .question(let q, _): print("   ? \(q)")
        case .cancelled: print("   - cancelled")
        case .alreadyDone: print("   = already done")
        case .ready(let job):
            print("   > \(job.frames.map(\.name).joined(separator: ", ")): \(job.steps.map(\.title).joined(separator: " > "))")
            guard args[0] == "run" else { continue }
            do {
                let done = try await darkroom.develop(job, quick: args.contains("--quick"))
                let saved = try await darkroom.accept(done, saver: FolderSaver(folder: out))
                for w in done.warnings { print("   ! \(w)") }
                print("   + \(saved.joined(separator: ", "))  (\(done.strip?.reason ?? ""))")
            } catch { print("   ! \(error.localizedDescription)") }
        }
    }
} catch { print("Failed: \(error.localizedDescription)"); exit(1) }
#endif
