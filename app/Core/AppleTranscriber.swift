import AVFoundation
import OSLog
import Speech

/// Why a note could not be listened to, in words you can act on.
public enum SpeechTrouble: LocalizedError, Equatable {
    case notAllowed, notSupported, modelMissing, noSound
    public var errorDescription: String? {
        switch self {
        case .notAllowed: "Speech recognition is turned off for this app. Turn it on in Settings."
        case .notSupported: "This device can't turn English speech into text by itself."
        case .modelMissing: "The speech model isn't on this device yet. Connect to the internet once so it can download, then try again."
        case .noSound: "This clip has no sound."
        }
    }
}

/// Apple's speech to text, on the device. Two engines hear the same clip in one pass: the newer one copes
/// better with wind but can't be taught words; the dictation one can be primed with ours.
public struct AppleTranscriber: Transcriber {
    public var vocabulary: [String]
    public var locale = Locale(identifier: "en-US")
    public init(vocabulary: [String] = NoteParser.vocabulary) { self.vocabulary = vocabulary }

    /// False until Apple's English model has been downloaded. The first `transcribe` downloads it.
    public static var isInstalled: Bool {
        get async { await DictationTranscriber.installedLocales.contains { $0.identifier(.bcp47) == "en-US" } }
    }

    public func transcribe(_ clip: URL) async throws -> [String] {
        // These engines run on the device and don't need permission. Apple's question is for its older, online one and says
        // speech "will be sent to Apple", so it is only asked if the device refuses without it.
        let heard: (general: String, primed: String)
        do { heard = try await listen(to: clip) } catch let trouble as SpeechTrouble { throw trouble } catch let stop as CancellationError { throw stop } catch {
            Logger(subsystem: "ai.chbird.heydarkroom", category: "speech").error("refused at first: \(String(describing: error), privacy: .public)")
            // "Model not installed", even after installing. The simulator always says this: it has no speech models.
            if (error as NSError).domain == SFSpeechError.errorDomain, (error as NSError).code == 4 { throw SpeechTrouble.modelMissing }
            guard SFSpeechRecognizer.authorizationStatus() != .authorized else { throw error }
            try await Self.askPermission()
            heard = try await listen(to: clip)
        }
        return [heard.general, heard.primed]
    }

    /// What each engine made of the clip. `general` is empty on devices that only have dictation.
    public func listen(to clip: URL) async throws -> (general: String, primed: String) {
        let asset = AVURLAsset(url: clip)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw SpeechTrouble.noSound }

        guard let spoken = await DictationTranscriber.supportedLocale(equivalentTo: locale) else { throw SpeechTrouble.notSupported }
        let dictation = DictationTranscriber(locale: spoken, preset: .phrase)
        var modules: [any SpeechModule] = [dictation], general: SpeechTranscriber?
        if SpeechTranscriber.isAvailable, let same = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let module = SpeechTranscriber(locale: same, preset: .transcription)
            general = module; modules.append(module)
        }
        try await Self.install(modules)

        let context = AnalysisContext()
        context.contextualStrings[.general] = Array(vocabulary.prefix(100))   // Apple's limit
        let analyzer = SpeechAnalyzer(modules: modules)
        try await analyzer.setContext(context)

        // Neither preset sends drafts, so keep every result. Don't filter on isFinal: `.phrase` marks its only result false.
        async let primedText = dictation.results.reduce(into: "") { $0 += String($1.text.characters) }
        async let generalText = Self.words(from: general)
        // Reads AAC and PCM straight from an MP4. AVAudioFile can't open PCM in one.
        let audio = try await AssetInputSequenceProvider.provider(from: asset, compatibleWith: modules)
        if let end = try await analyzer.analyzeSequence(audio.analyzerInputs) { try await analyzer.finalizeAndFinish(through: end) }
        else { await analyzer.cancelAndFinishNow() }
        return try await (generalText.trimmingCharacters(in: .whitespacesAndNewlines), primedText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func words(from module: SpeechTranscriber?) async throws -> String {
        guard let module else { return "" }
        return try await module.results.reduce(into: "") { $0 += String($1.text.characters) }
    }

    /// Downloads Apple's English model the first time. Free, shared by all apps, needs a network once.
    static func install(_ modules: [any SpeechModule]) async throws {
        if await AssetInventory.status(forModules: modules) == .unsupported { throw SpeechTrouble.notSupported }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) { try await request.downloadAndInstall() }
        } catch is CancellationError { throw CancellationError() } catch { throw SpeechTrouble.modelMissing }
    }

    static func askPermission() async throws {
        var status = SFSpeechRecognizer.authorizationStatus()
        // Asking without the Info.plist sentence crashes, so command-line tools and tests skip the question.
        if status == .notDetermined, Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil {
            status = await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) } }
        }
        if status == .denied || status == .restricted { throw SpeechTrouble.notAllowed }
    }
}
