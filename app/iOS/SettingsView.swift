import HeyDarkroomCore
import Security
import SwiftUI

/// Who works out what you say. The phone, unless you choose somebody else and give it your own key.
struct SettingsView: View {
    @Environment(DarkroomModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var listener = Listener.chosen
    @State private var backup = Backup.chosen
    @AppStorage(PhotoLibrary.fillsPlaces) private var fillsPlaces = true
    @AppStorage(Listener.debugs) private var debugs = false
    @State private var eye = GeminiModel.chosen

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Listener.allCases, id: \.self) { choice in row(choice.title, choice.detail, isOn: listener == choice) { listener = choice } }
                } header: { Text("When you say what to do") } footer: { Text("“Say it” sends what you and Gemini said about this photo and what was done to it, never the photo. “Say it + photo” sends a small copy too, then the result, so Gemini can check its own work.") }
                if listener == .gemini {
                    Section { ForEach(GeminiModel.allCases, id: \.self) { choice in row(choice.title, choice.detail, isOn: eye == choice) { eye = choice } } } header: { Text("Who looks at a photo you show") }
                }
                if listener == .gemini { KeySection(company: .gemini, model: backup.company == .gemini ? backup : .geminiLight) }
                Section {
                    ForEach(Backup.allCases, id: \.self) { choice in row(choice.title, choice.detail, isOn: backup == choice) { backup = choice } }
                } header: { Text("When a note isn't clear") } footer: {
                    Text("The phone listens first. When a note isn't clear, a backup gets its words, those of other dark videos next to it, and the times and camera settings of the photos around it. Gemini gets the sound too. Never a photo. If you type a note yourself, it gets that. Every short, dark video counts as a note. Any other stays on the phone, unless something is asked in it.")
                }
                if let company = backup.company, !(company == .gemini && listener == .gemini) { KeySection(company: company, model: backup).id(company) }          // one place for one key
                Section { Toggle("Fill in missing places", isOn: $fillsPlaces).tint(Color.safelight) } footer: {
                    Text("Worked out on this phone, from other photos you took around the same time.")
                }
                Section { Toggle("Debug", isOn: $debugs).tint(Color.safelight) } footer: {
                    Text("Asks both Gemini and Apple what you meant, so what you say and what you've done to the photo go to Google even if you picked Apple. Both answers are written down on this phone. You still get the one you picked. While you edit, tap what was done to see each look it took: what it saw, what it thought and which tools it used.")
                }
                if debugs, listener != .gemini, backup.company != .gemini { KeySection(company: .gemini, model: .geminiLight) }
            }
            .scrollContentBackground(.hidden).background(Color.room)
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.tint(.white) } }
            .onChange(of: backup) { Backup.chosen = backup; model.useBackup() }
            .onChange(of: listener) { Listener.chosen = listener }
            .onChange(of: eye) { GeminiModel.chosen = eye }
        }
    }
    private func row(_ title: String, _ detail: String, isOn: Bool, choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            HStack {
                VStack(alignment: .leading, spacing: 2) { Text(title); Text(detail).font(.subheadline).foregroundStyle(Color.quiet) }
                Spacer(); if isOn { Image(systemName: "checkmark").foregroundStyle(Color.safelight) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A place for one company's key.
private struct KeySection: View {
    @Environment(DarkroomModel.self) private var room
    let company: Backup.Company
    /// The one to try it with.
    let model: Backup
    @State private var key = ""
    @State private var verdict: (text: String, isGood: Bool)?
    @State private var checking = false

    var body: some View {
        Section {
            SecureField("Paste your \(company.rawValue) key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.password)
            Button(checking ? "Checking…" : "Check it works") { check() }.disabled(key.isEmpty || checking)
            if let verdict { Label(verdict.text, systemImage: verdict.isGood ? "checkmark.circle" : "exclamationmark.triangle").foregroundStyle(verdict.isGood ? .green : .orange).accessibilityIdentifier("verdict") }
            Link("Get a key", destination: company.keys)
        } footer: { Text("Paste it, or fill it in from Passwords. It stays on this phone and goes only to \(company.rawValue). Each time costs about a cent, or less.\(company == .gemini ? " On a free key, Google may read what it gets, photos you show it too, and use it to improve its products. On a paid one it doesn't." : "")") }
        .onAppear { key = Keychain.key(for: company) ?? "" }
        .onChange(of: model) { verdict = nil }
        .onChange(of: key) { old, new in guard new != Keychain.key(for: company) ?? "" else { return }; Keychain.save(new, for: company); verdict = nil; room.useBackup() }
    }
    /// Sends one made-up note.
    private func check() {
        guard let reader = model.reader(key: key) else { return }
        checking = true; verdict = nil
        Task {
            do {
                let steps = try await reader.read(Heard(versions: ["Last two, stitch, X fan.", "Last two stitch XPan"])).note.steps
                verdict = steps == [.stitch, .xpan] ? ("It works.", true) : ("It answered, but didn't understand a simple note.", false)
            } catch { verdict = (error.localizedDescription, false) }
            checking = false
        }
    }
}

extension Listener {
    static let debugs = "debugsListening"
    static var chosen: Listener {
        get { UserDefaults.standard.string(forKey: "listener").flatMap(Listener.init) ?? .apple }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "listener") }
    }
    var title: String { self == .apple ? "Apple" : "Gemini" }
    var detail: String { self == .apple ? "On this phone, free" : "Gets your words, and what you show it" }
}

extension GeminiModel {
    /// Who looks at a photo you show. Words alone are easy, and go to the quickest.
    static var chosen: GeminiModel {
        get { UserDefaults.standard.string(forKey: "eye").flatMap(GeminiModel.init) ?? .middle }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "eye") }
    }
    var detail: String { switch self { case .light: "Quickest"; case .middle: "A better eye"; case .heavy: "The strongest, and the slowest" } }
}

extension Backup {
    static var chosen: Backup {
        get { UserDefaults.standard.string(forKey: "backup").flatMap(Backup.init) ?? .none }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "backup") }
    }
    /// Nil until there is a key.
    static var ready: (any NoteReader)? { chosen.reader(key: chosen.company.flatMap(Keychain.key)) }
    var detail: String {
        switch self {
        case .none: "Notes stay on the phone"
        case .claudeLight, .geminiLight: "Quick and cheap"
        case .geminiMiddle: "Smarter"
        case .claudeHeavy: "Smarter, slower"
        case .geminiHeavy: "The strongest, and the slowest"
        }
    }
}
extension Backup.Company {
    var keys: URL { URL(string: self == .claude ? "https://platform.claude.com/settings/keys" : "https://aistudio.google.com/apikey")! }
}

/// Keys live here and nowhere else: not in settings files, not in backups, not in the code.
enum Keychain {
    private static func query(_ company: Backup.Company) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "ai.chbird.heydarkroom.backup", kSecAttrAccount: company.rawValue] }
    static func key(for company: Backup.Company) -> String? {
        var found: CFTypeRef?
        guard SecItemCopyMatching(query(company).merging([kSecReturnData: true]) { $1 } as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func save(_ key: String, for company: Backup.Company) {
        SecItemDelete(query(company) as CFDictionary)
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        SecItemAdd(query(company).merging([kSecValueData: Data(key.utf8), kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 } as CFDictionary, nil)
    }
}
