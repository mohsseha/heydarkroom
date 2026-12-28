import AVFoundation
import HeyDarkroomCore
import Observation

/// Listens to one request: from the tap until you stop talking, or tap again. The recording stays on the phone, and goes as soon as it's in words.
@MainActor @Observable final class Ear {
    private(set) var isListening = false
    /// How the last time went, for the log. And whether anyone spoke.
    @ObservationIgnored private(set) var account = ""
    @ObservationIgnored private(set) var spoke = false
    private enum End { case enough, never }
    @ObservationIgnored private var end: End?

    /// The simulator can't turn speech into words. There you type.
    static var canListen: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }
    struct Trouble: LocalizedError { let errorDescription: String? }

    /// Nil when you'd rather type.
    func listen() async throws -> URL? {
        guard !isListening else { return nil }
        guard await AVAudioApplication.requestRecordPermission() else { throw Trouble(errorDescription: "The microphone is off for HeyDarkroom. Turn it on in Settings.") }
        let session = AVAudioSession.sharedInstance(), file = URL.temporaryDirectory.appending(path: "said-\(UUID().uuidString).m4a")
        try session.setCategory(.record); try session.setActive(true)
        defer { try? session.setActive(false, options: .notifyOthersOnDeactivation) }          // your music comes back
        let recorder = try AVAudioRecorder(url: file, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue])
        recorder.isMeteringEnabled = true
        guard recorder.record() else { throw Trouble(errorDescription: "The microphone is busy. Try again.") }
        end = nil; isListening = true; defer { isListening = false }
        var pause = Pause()
        while end == nil, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50)); recorder.updateMeters()
            guard recorder.isRecording else { break }          // a phone call took the microphone
            if pause.hears(Double(recorder.averagePower(forChannel: 0)), at: recorder.currentTime) { break }
        }
        spoke = pause.spoke; account = String(format: "listened %.1f s, ", recorder.currentTime) + (spoke ? "heard a voice" : "heard no voice"); recorder.stop()
        guard end != .never, !Task.isCancelled else { Self.forget(file); return nil }
        return file          // even if it seemed quiet: whether anyone spoke is for the speech engines to say
    }
    #if DEBUG
    /// For the simulator: looks as if it listens, until you tap.
    func pretend() async -> Bool { spoke = false; account = "pretended to listen"; end = nil; isListening = true; defer { isListening = false }; while end == nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }; return end == .enough }
    #endif
    /// You're done talking.
    func stop() { end = .enough }
    /// You'd rather type, or left.
    func drop() { end = .never }
    static func forget(_ file: URL) { try? FileManager.default.removeItem(at: file) }
}
