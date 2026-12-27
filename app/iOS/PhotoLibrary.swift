import HeyDarkroomCore
import ImageIO
import Photos
import Synchronization
import UIKit
import UniformTypeIdentifiers

/// Your own pictures in Photos, to look at and to edit. Nothing in Photos is changed: an edit is saved as a new picture. Deleting only happens when you tap Delete, and iOS asks again.
/// Everything happens on the phone. A photo only becomes a file here when you open it.
final class PhotoLibrary: Sendable {
    static let shared = PhotoLibrary()
    /// The newest ones. Drawing every photo of many years would make the page slow.
    static let most = 1000

    enum Problem: LocalizedError {
        case gone, locked, notHere(String)
        var errorDescription: String? {
            switch self {
            case .gone: "That photo isn't in Photos any more."
            case .locked: "Photos doesn't let apps delete that one. Nothing was deleted."
            case .notHere(let why): "Couldn't get that photo out of Photos. If it's in iCloud, check your connection and try again. (\(why))"
            }
        }
    }

    static let folder = URL.temporaryDirectory.appending(path: "work/from-photos")
    private let assets = Mutex<[String: PHAsset]>([:])
    private let fetching = Mutex<[String: Task<Void, any Error>]>([:])
    /// What each picture has, by its name and when it last changed.
    private let known = Mutex<[String: Versions]>([:])

    /// Asks once; after that iOS answers by itself. True for all photos, and for just the ones you picked.
    static func ask() async -> Bool { isAllowed(await PHPhotoLibrary.requestAuthorization(for: .readWrite)) }
    static var isAllowed: Bool { isAllowed(PHPhotoLibrary.authorizationStatus(for: .readWrite)) }
    private static func isAllowed(_ status: PHAuthorizationStatus) -> Bool { status == .authorized || status == .limited }

    /// Oldest first, like a card. Each has its own file name: two photos called IMG_0001 must never be taken for one another.
    @concurrent func newest() async -> [Frame] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = Self.most
        var frames: [Frame] = [], found: [String: PHAsset] = [:]
        let versions = versions(options)
        let time = DateFormatter(); time.locale = Locale(identifier: "en_US_POSIX"); time.dateFormat = "MMM d HH.mm.ss"
        PHAsset.fetchAssets(with: .image, options: options).enumerateObjects { asset, _, _ in
            let key = Self.key(asset.localIdentifier), date = asset.creationDate ?? .distantPast
            found[key] = asset
            let has = versions[asset.localIdentifier]
            frames.append(Frame(id: "\(key)/\(time.string(from: date))", raw: (has?.useful ?? (has?.picture == nil ? nil : has?.raw)).map { Self.folder.appending(path: "\(key).\($0)") },
                                heif: Self.folder.appending(path: "\(key).heic"), capturedAt: date, versions: has, place: Self.place(asset), isInPhotos: true))
        }
        assets.withLock { $0 = found }
        return frames.reversed()
    }
    /// What the pictures with a raw have. Photos keeps an album of those, so only they need a closer look, which takes a moment each.
    /// When you've allowed just some photos, that album may not be there, and they're few.
    private func versions(_ options: PHFetchOptions) -> [String: Versions] {
        var some: [PHAsset] = []
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited { PHAsset.fetchAssets(with: .image, options: options).enumerateObjects { asset, _, _ in some.append(asset) } }
        else if let album = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRAW, options: nil).firstObject {
            PHAsset.fetchAssets(in: album, options: options).enumerateObjects { asset, _, _ in if asset.mediaType == .image { some.append(asset) } }
        }
        let assets = some, seen = known.withLock { $0 }, all = Mutex<[String: Versions]>([:])
        let names = assets.map { "\($0.localIdentifier) \($0.modificationDate?.timeIntervalSince1970 ?? 0)" }
        DispatchQueue.concurrentPerform(iterations: assets.count) { i in
            let one = assets[i], has = seen[names[i]] ?? Versions(PHAssetResource.assetResources(for: one).compactMap { file in
                let place: Versions.Part.Place? = switch file.type { case .photo: .main case .alternatePhoto: .alternate case .fullSizePhoto: .edited default: nil }
                return place.map { Versions.Part($0, type: file.uniformTypeIdentifier, name: file.filename ?? "", width: file.pixelWidth, height: file.pixelHeight) }
            })
            all.withLock { $0[one.localIdentifier] = has }
        }
        let found = all.withLock { $0 }
        known.withLock { for (asset, name) in zip(assets, names) { $0[name] = found[asset.localIdentifier] } }
        return found.filter { $0.value.hasRaw }
    }
    private static func key(_ id: String) -> String { id.replacing(/[^A-Za-z0-9-]/, with: "_") }
    private func asset(_ url: URL) -> PHAsset? { assets.withLock { $0[url.deletingPathExtension().lastPathComponent] } }

    /// One of ours that hasn't been needed as a file yet.
    static func isOnlyInPhotos(_ url: URL) -> Bool { url.path.contains("/work/from-photos/") && !FileManager.default.fileExists(atPath: url.path) }

    // MARK: Names and places

    private static func place(_ asset: PHAsset) -> Place? {
        guard let at = asset.location else { return nil }
        let place = Place(latitude: at.coordinate.latitude, longitude: at.coordinate.longitude, altitude: at.verticalAccuracy >= 0 ? at.altitude : nil)
        return place.isReal ? place : nil
    }
    /// What the photo was called before: "DSC09386". On these pages photos go by their time.
    func originalName(_ frame: Frame) -> String? {
        guard let asset = frame.heif.flatMap(asset) else { return nil }
        let files = PHAssetResource.assetResources(for: asset), name = (files.first { $0.type == .photo } ?? files.first)?.filename.map { ($0 as NSString).deletingPathExtension }
        return name?.isEmpty == false ? name : nil
    }

    static let fillsPlaces = "fillsPlaces", guessed = "guessedPlaces"
    /// Where a photo without a place was probably taken, going by what else you took around that time, videos too. Looked up on this phone.
    func guessPlace(at date: Date) -> Place.Guess? {
        guard Self.isAllowed, UserDefaults.standard.object(forKey: Self.fillsPlaces) as? Bool ?? true else { return nil }
        let ours = Set(UserDefaults.standard.stringArray(forKey: Self.guessed) ?? [])          // a guess built on guesses would drift
        func nearest(from: Date, to: Date, newestFirst: Bool) -> Place.Known? {
            let options = PHFetchOptions(); options.includeAssetSourceTypes = .typeUserLibrary
            options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@", from as NSDate, to as NSDate)
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: !newestFirst)]
            var found: Place.Known?
            PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, stop in
                if let place = Self.place(asset), let taken = asset.creationDate, !ours.contains(asset.localIdentifier) { found = (taken, place); stop.pointee = true }
            }
            return found
        }
        return Place.guess(at: date, before: nearest(from: date - Place.reach, to: date, newestFirst: true), after: nearest(from: date, to: date + Place.reach, newestFirst: false))
    }
    /// An edit of an edit has its place from the first.
    func isGuessed(_ frame: Frame) -> Bool { frame.heif.flatMap(asset).map { (UserDefaults.standard.stringArray(forKey: Self.guessed) ?? []).contains($0.localIdentifier) } ?? false }
    static func rememberGuess(_ id: String) { UserDefaults.standard.set(((UserDefaults.standard.stringArray(forKey: guessed) ?? []) + [id]).suffix(5000).map(\.self), forKey: guessed) }

    // MARK: Looking

    /// A small one, straight from Photos. It has these ready, so the page fills quickly.
    func image(_ url: URL, _ size: Int) async -> CGImage? {
        guard let asset = asset(url) else { return nil }
        return await image(asset, CGSize(width: size, height: size), size > 400 ? .aspectFit : .aspectFill)
    }
    private func image(_ asset: PHAsset, _ size: CGSize, _ mode: PHImageContentMode) async -> CGImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat; options.resizeMode = .fast; options.isNetworkAccessAllowed = true
        let answer = Answer()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiting in
                guard answer.wait(waiting) else { return }
                let id = PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: mode, options: options) { image, _ in answer.give(image.flatMap(Self.upright)) }
                answer.asked(id)
            }
        } onCancel: { answer.cancel() }
    }
    private static func upright(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up { return image.cgImage }
        let format = UIGraphicsImageRendererFormat(); format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(at: .zero) }.cgImage
    }
    /// Answers exactly once, whether Photos calls back, calls back twice, or you've scrolled on.
    private final class Answer: Sendable {
        private struct State { var waiting: CheckedContinuation<CGImage?, Never>?, request: PHImageRequestID?, isOver = false }
        private let state = Mutex(State())
        func wait(_ continuation: CheckedContinuation<CGImage?, Never>) -> Bool {
            let isOver = state.withLock { if !$0.isOver { $0.waiting = continuation }; return $0.isOver }
            if isOver { continuation.resume(returning: nil) }
            return !isOver
        }
        func asked(_ id: PHImageRequestID) { if state.withLock({ $0.request = id; return $0.isOver }) { PHImageManager.default().cancelImageRequest(id) } }
        func give(_ image: CGImage?) {
            let waiting = state.withLock { let one = $0.waiting; $0.waiting = nil; $0.isOver = true; return one }
            waiting?.resume(returning: image)
        }
        func cancel() {
            if let id = state.withLock({ $0.request }) { PHImageManager.default().cancelImageRequest(id) }
            give(nil)
        }
    }

    // MARK: Deleting

    /// Into Recently Deleted, all in one go, so iOS asks once. False: you told iOS no. A photo with a raw goes as one, raw and all.
    func delete(_ frames: [Frame]) async throws -> Bool {
        let doomed = frames.filter(\.isInPhotos).compactMap { $0.heif.flatMap(asset) }
        guard !doomed.isEmpty, doomed.count == frames.count else { throw Problem.gone }
        guard doomed.allSatisfy({ $0.canPerform(.delete) }) else { throw Problem.locked }
        do { try await PHPhotoLibrary.shared().performChanges { @Sendable in PHAssetChangeRequest.deleteAssets(doomed as NSArray) }; return true }
        catch let error as PHPhotosError where error.code == .userCancelled { return false }
    }

    // MARK: Fetching

    /// Makes the file this photo stands for, from the picture as you see it in Photos, or from its raw. Asked for twice at once, it's still fetched once.
    func fetch(_ frame: Frame, _ want: Darkroom.Want) async throws {
        guard let url = want == .picture ? frame.heif : frame.raw, Self.isOnlyInPhotos(url) else { return }
        guard let asset = asset(url) else { throw Problem.gone }
        let key = "\(url.lastPathComponent)\(want == .rawIfHere ? " if here" : "")"
        // One that's being copied just in case may be nearly there.
        if want == .raw, let now = fetching.withLock({ $0["\(key) if here"] }) { try? await now.orGiveUp(); try Task.checkCancellation() }
        let work = fetching.withLock { all in
            if let now = all[key] { return now }
            let new = Task {
                defer { if !Task.isCancelled { fetching.withLock { $0[key] = nil } } }          // called off, its place may be taken already
                if Self.isOnlyInPhotos(url) { try await write(asset, to: url, want) }
            }
            all[key] = new; return new
        }
        try await work.orGiveUp()
    }
    private func write(_ asset: PHAsset, to url: URL, _ want: Darkroom.Want) async throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let partial = url.appendingPathExtension(UUID().uuidString), isRaw = want != .picture
        defer { try? FileManager.default.removeItem(at: partial) }
        let all = PHAssetResource.assetResources(for: asset)
        let best = (isRaw ? [.photo, .alternatePhoto] : [PHAssetResourceType.fullSizePhoto, .photo, .alternatePhoto]).lazy.compactMap { type in
            all.first { $0.type == type && (UTType($0.uniformTypeIdentifier)?.conforms(to: .rawImage) == true) == isRaw }
        }.first
        do {
            if isRaw, best == nil { throw Problem.gone }
            #if DEBUG
            // `-slowRaws 20` plays a raw that's still in iCloud. Like the real thing, it can't be hurried or stopped.
            let slow = UserDefaults.standard.double(forKey: "slowRaws")
            if isRaw, slow > 0 { if want == .rawIfHere { throw Problem.gone }; await withCheckedContinuation { done in DispatchQueue.global().asyncAfter(deadline: .now() + slow) { done.resume() } } }
            #endif
            if let best {
                let options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = want != .rawIfHere
                try await PHAssetResourceManager.default().writeData(for: best, toFile: partial, options: options)
            } else {
                // Only a raw: Photos develops it, as it does on its own screen.
                guard let picture = await image(asset, PHImageManagerMaximumSize, .default),
                      let out = CGImageDestinationCreateWithURL(partial as CFURL, UTType.heic.identifier as CFString, 1, nil) else { throw Problem.notHere("no picture") }
                // What the camera wrote down is only in the raw.
                var details: [CFString: Any] = [:]
                if let raw = all.first(where: { UTType($0.uniformTypeIdentifier)?.conforms(to: .rawImage) == true }) {
                    let copy = partial.appendingPathExtension((raw.filename as NSString?)?.pathExtension ?? "dng"), options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = true
                    defer { try? FileManager.default.removeItem(at: copy) }
                    // Can't be had just now? The picture itself is here, and that matters more.
                    do { try await PHAssetResourceManager.default().writeData(for: raw, toFile: copy, options: options); details = PhotoFile.metadata(copy) } catch { try Task.checkCancellation() }
                }
                details[kCGImagePropertyOrientation] = 1; details[kCGImageDestinationLossyCompressionQuality] = 0.95
                CGImageDestinationAddImage(out, picture, details as CFDictionary)
                guard CGImageDestinationFinalize(out) else { throw Problem.notHere("couldn't write it") }
            }
        } catch let known as Problem { throw known } catch { throw Problem.notHere(error.localizedDescription) }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: partial, to: url)
    }
    #if DEBUG && targetEnvironment(simulator)
    /// `-addPairs <folder>` puts each picture there into Photos together with its raw, as importing from a camera does. DSC1.JPG and DSC1-Acros.JPG both go with DSC1.ARW, and a DNG goes in alone.
    static func addPairs(from folder: URL) async {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for (i, picture) in files.filter({ $0.pathExtension != "ARW" }).sorted(by: { $0.path < $1.path }).enumerated() {
            let base = picture.deletingPathExtension().lastPathComponent.split(separator: "-")[0], raw = files.first { $0.lastPathComponent == "\(base).ARW" }
            try? await PHPhotoLibrary.shared().performChanges { @Sendable in
                let request = PHAssetCreationRequest.forAsset(); request.creationDate = .now.addingTimeInterval(Double(i))
                for (type, file) in [(PHAssetResourceType.photo, picture), (.alternatePhoto, raw)] { if let file {
                    let options = PHAssetResourceCreationOptions(); options.originalFilename = file.lastPathComponent; request.addResource(with: type, fileURL: file, options: options)
                } }
            }
        }
    }
    #endif
    /// You turned the page. Raws are big, and leafing through many would fill the phone.
    func forgetRaws(_ frames: [Frame]) {
        for raw in frames.compactMap(\.raw) where raw.path.contains("/work/from-photos/") {
            fetching.withLock { all in for key in [raw.lastPathComponent, "\(raw.lastPathComponent) if here"] { all.removeValue(forKey: key)?.cancel() } }
            try? FileManager.default.removeItem(at: raw)
        }
    }
    /// The files are only copies. Photos still has the pictures.
    static func tidy() { try? FileManager.default.removeItem(at: folder) }
}
