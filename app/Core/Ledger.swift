import Foundation

/// Remembers every finished note, so running twice never makes duplicates.
public actor Ledger {
    public struct Entry: Codable, Sendable, Hashable {
        public enum State: String, Codable, Sendable { case accepted, original, deleted }
        public var state: State
        public var savedAs: [String]
        public var date: Date
    }
    private var entries: [String: Entry]
    private let file: URL
    /// The record was there but unreadable. It is set aside, not overwritten.
    public nonisolated let wasDamaged: Bool

    public init(file: URL) {
        self.file = file
        let old = try? Data(contentsOf: file), read = old.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) }
        entries = read ?? [:]
        wasDamaged = old != nil && read == nil
        if wasDamaged { try? FileManager.default.moveItem(at: file, to: file.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date.now.timeIntervalSince1970)).json")) }
    }
    public func entry(for key: String) -> Entry? { entries[key] }
    public var count: Int { entries.count }

    public func record(_ key: String, _ state: Entry.State, savedAs: [String] = []) throws {
        entries[key] = Entry(state: state, savedAs: savedAs, date: .now)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }
    /// Lets you redo a note.
    public func forget(_ key: String) throws {
        entries[key] = nil
        try JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }
}
