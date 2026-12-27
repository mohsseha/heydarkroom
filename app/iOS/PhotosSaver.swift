import CoreLocation
import Foundation
import HeyDarkroomCore
import OSLog
import Photos
import Synchronization
import UniformTypeIdentifiers

let log = Logger(subsystem: "ai.chbird.heydarkroom", category: "photos")

/// Adds pictures to Photos, the file of record. Only ever adds: it never changes or deletes what's there.
final class PhotosSaver: ResultSaver {
    /// Photos whose original could not go in with the edit. Said out loud, because you may be about to wipe the card.
    private let leftOut = Mutex<[String]>([])
    func takeLeftOut() -> [String] { leftOut.withLock { let all = $0; $0 = []; return all } }

    enum Problem: LocalizedError {
        case notAllowed, nothingToSave
        var errorDescription: String? {
            switch self {
            case .notAllowed: "HeyDarkroom isn't allowed to add to Photos. You can change that in Settings > Apps > HeyDarkroom."
            case .nothingToSave: "There was no picture to save."
            }
        }
    }
    typealias Part = (type: PHAssetResourceType, file: URL)
    struct Recipe { let name: String, parts: [Part]; var edit: URL?; var losesOriginal = false }

    func save(_ photo: FinishedPhoto) async throws -> String {
        if !PhotoLibrary.isAllowed {          // whoever may look may also add, so that isn't asked twice
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { throw Problem.notAllowed }
        }
        var lastError: (any Error)?, photo = photo, guess: Place.Guess?
        if photo.place == nil, photo.mayGuessPlace { guess = PhotoLibrary.shared.guessPlace(at: photo.capturedAt) }
        // Back under the name it had. Here it went by its time.
        if let source = photo.source, source.isInPhotos, let name = PhotoLibrary.shared.originalName(source) { photo.name = name }
        var recipes = Self.recipes(photo)
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "refuseOriginals"), photo.edited != nil { recipes.removeAll { $0.name != "edit alone" } }      // to see the warning
        if UserDefaults.standard.bool(forKey: "refusePlain"), photo.edited == nil { recipes = [] }      // and a failure
        #endif
        for recipe in recipes where PHAssetCreationRequest.supportsAssetResourceTypes(recipe.parts.map { NSNumber(value: $0.type.rawValue) }) {
            do {
                let id = try await create(recipe, photo, guess)
                if guess != nil || photo.source.map(PhotoLibrary.shared.isGuessed) == true { PhotoLibrary.rememberGuess(id) }
                log.notice("saved \(recipe.name, privacy: .public)")
                if recipe.losesOriginal { leftOut.withLock { $0.append(photo.name) } }
                return id
            } catch {
                log.error("\(recipe.name, privacy: .public) refused: \(error.localizedDescription, privacy: .public)")
                lastError = error
            }
        }
        throw lastError ?? Problem.nothingToSave
    }

    /// Best first. The finished picture is what you see; the raw sits in the same item, so nothing is lost.
    static func recipes(_ photo: FinishedPhoto) -> [Recipe] {
        var list: [Recipe] = []
        if let edited = photo.edited {
            if let original = photo.original {
                if original.pathExtension.uppercased() == "ARW" { list.append(Recipe(name: "edit with raw", parts: [(.photo, edited), (.alternatePhoto, original)])) }
                else { list.append(Recipe(name: "edit over the original", parts: [(.photo, original)], edit: edited)) }      // "Revert" in Photos brings it back
            }
            list.append(Recipe(name: "edit alone", parts: [(.photo, edited)], losesOriginal: photo.original != nil))
        } else if let original = photo.original {
            if let camera = photo.camera { list.append(Recipe(name: "camera picture with raw", parts: [(.photo, camera), (.alternatePhoto, original)])) }
            list.append(Recipe(name: "original alone", parts: [(.photo, original)]))
        }
        return list
    }

    private func create(_ recipe: Recipe, _ photo: FinishedPhoto, _ guess: Place.Guess?) async throws -> String {
        let box = Box(), parts = recipe.parts, edit = recipe.edit, old = photo.source?.name ?? ""
        let place = photo.place ?? guess?.place, location = place.map { CLLocation(coordinate: .init(latitude: $0.latitude, longitude: $0.longitude), altitude: $0.altitude ?? 0, horizontalAccuracy: guess?.accuracy ?? 0, verticalAccuracy: $0.altitude == nil ? -1 : 0, timestamp: photo.capturedAt) }
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            let request = PHAssetCreationRequest.forAsset()
            for part in parts {
                let options = PHAssetResourceCreationOptions()
                let name = part.file.lastPathComponent
                options.originalFilename = !old.isEmpty && name.hasPrefix(old) ? photo.name + name.dropFirst(old.count) : name
                request.addResource(with: part.type, fileURL: part.file, options: options)
            }
            request.creationDate = photo.capturedAt
            if let location { request.location = location }
            box.id = request.placeholderForCreatedAsset?.localIdentifier ?? ""
            guard let edit, let placeholder = request.placeholderForCreatedAsset else { return }
            let output = PHContentEditingOutput(placeholderForCreatedAsset: placeholder)
            output.adjustmentData = PHAdjustmentData(formatIdentifier: "ai.chbird.heydarkroom", formatVersion: "1", data: photo.recipe)
            do {
                try FileManager.default.copyItem(at: edit, to: output.renderedContentURL(for: .heic))
                request.contentEditingOutput = output
            } catch { box.failure = error }
        }
        if let failure = box.failure { throw failure }
        return box.id
    }
    /// Photos runs the block once, before performChanges returns.
    private final class Box: @unchecked Sendable { var id = ""; var failure: (any Error)? }
}
