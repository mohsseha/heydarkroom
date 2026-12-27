import CoreImage
import Foundation
import Synchronization

/// Pictures as they are before a film look goes on, so that going from one film to the next only redoes the colours.
/// For previews only: what gets saved is always made afresh, at full size.
final class LightShelf: Sendable {
    /// What photos are opened as: the finished picture, the raw developed as Photos would, or the raw as plain light for a film look.
    enum Kind: Sendable { case picture, developed, light }
    /// The very files it was made from, how they were opened, and the size asked for.
    struct Key: Hashable, Sendable { let files: [String], kind: Kind, longest: Double
        init(_ files: [URL], _ kind: Kind, _ longest: Double) { self.files = files.map(\.path); self.kind = kind; self.longest = longest }
    }
    struct Kept: Sendable { let image: CIImage; var warnings: [String] = [] }

    /// One as shot and one from the raws. They live in files, not in memory, but a wide join still takes 100 MB or more.
    static let most = 2
    private let kept = Mutex<[(key: Key, light: Kept)]>([])

    func find(_ key: Key) -> Kept? {
        kept.withLock { all in
            guard let i = all.firstIndex(where: { $0.key == key }) else { return nil }
            let found = all.remove(at: i); all.append(found)          // the one used longest ago goes first
            return found.light
        }
    }
    func keep(_ light: Kept, for key: Key) {
        kept.withLock { all in all.removeAll { $0.key == key }; all.append((key, light)); if all.count > Self.most { all.removeFirst(all.count - Self.most) } }
    }
    /// Everything made from working copies in this folder.
    func drop(in folder: URL) { kept.withLock { $0.removeAll { $0.key.files.contains { $0.hasPrefix(folder.path + "/") } } } }
    var count: Int { kept.withLock { $0.count } }
}

/// One copy off the card at a time: it's no faster side by side, and two copies of the same photo would get in each other's way.
final class CopyLine: Sendable {
    private let turn = Mutex(())
    func inTurn<T: Sendable>(_ copy: () throws -> T) throws -> T { try turn.withLock { _ in try copy() } }
}
