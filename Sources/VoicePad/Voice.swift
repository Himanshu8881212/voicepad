import AVFoundation
import PhononCoreML

/// Speech recognition, fully on-device: mic → 16 kHz mono → Phonon-2 (Core ML, Neural Engine).
/// The mic runs only while recording. Model work happens on one serial queue, so a transcription
/// requested while the model is still loading simply waits for it.
final class Voice {
    private let queue = DispatchQueue(label: "voicepad.voice", qos: .userInteractive)
    private var transcriber: Transcriber?             // queue-confined
    private var engine = AVAudioEngine()
    private var deviceChange: NSObjectProtocol?
    private var mono = Mono16k()
    private let lock = NSLock()
    private var samples: [Float] = []
    private(set) var recording = false
    /// Loudness of the latest buffer, 0…1, for the on-screen meter. Written on the audio thread.
    var level: Float { lock.lock(); defer { lock.unlock() }; return _level }
    private var _level: Float = 0

    static var micAllowed: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    static func requestMic(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
    }

    /// Loads Phonon-2 from the app bundle. The first launch on a Mac prepares it for the Neural Engine (~1 min).
    func load(_ done: @escaping (Error?) -> Void) {
        guard let url = Bundle.main.url(forResource: "Phonon-2", withExtension: nil) else {
            done(NSError(domain: "VoicePad", code: 1, userInfo: [NSLocalizedDescriptionKey: "Voice model missing from the app"])); return
        }
        queue.async {
            var o = Transcriber.Options()
            // Only the 5/10/15 s encoders: longer dictations run as 15 s windows (Phonon's own long-audio mode,
            // ~40 ms a window). The 35 s encoder took minutes to load on the Neural Engine and stalled long dictations.
            o.functions = [5, 10, 15]
            o.singleShotMaxSeconds = 15
            o.eagerFunctions = [15]
            o.backgroundLoad = true          // 5 s and 10 s: short clips, loaded in the background
            do {
                self.transcriber = try Transcriber(bundle: url, options: o)
                _ = try? self.transcriber?.transcribe([Float](repeating: 0, count: 16000))
                DispatchQueue.main.async { done(nil) }
            } catch { DispatchQueue.main.async { done(error) } }
        }
    }

    init() {
        // The input format changes under a running engine when the device changes (AirPods, a USB mic) or a
        // call app turns on voice processing (the mic then shows up as 3+ channels). A tap left on the old
        // format records nothing, so move to a fresh engine and keep recording, with what was heard so far.
        deviceChange = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] n in
            guard let self, (n.object as AnyObject?) === self.engine else { return }
            NSLog("VoicePad: audio input changed: %@", self.engine.inputNode.outputFormat(forBus: 0))
            self.engine.inputNode.removeTap(onBus: 0); self.engine.stop()
            self.engine = AVAudioEngine()
            if self.recording && !self.begin() { self.recording = false }
        }
    }

    @discardableResult func start() -> Bool {
        guard !recording else { return true }
        guard Self.micAllowed else { return false }
        lock.lock(); samples.removeAll(keepingCapacity: true); _level = 0; lock.unlock()
        guard begin() else { return false }
        recording = true
        warmUp()
        return true
    }

    private func begin() -> Bool {
        let input = engine.inputNode, inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0 else { return false }
        mono = Mono16k()
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in self?.append(buffer) }
        do { try engine.start() } catch { input.removeTap(onBus: 0); return false }
        return true
    }

    /// The Neural Engine powers down when idle, so the first transcription after a quiet spell is slow.
    /// Wake it with a throwaway second of silence while the user is still talking.
    private func warmUp() {
        queue.async { _ = try? self.transcriber?.transcribe([Float](repeating: 0, count: 16000)) }
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        let chunk = mono(buffer)
        var sum: Float = 0; for s in chunk { sum += s * s }
        let rms = chunk.isEmpty ? 0 : (sum / Float(chunk.count)).squareRoot()
        lock.lock(); samples.append(contentsOf: chunk); _level = min(1, rms * 12); lock.unlock()
    }

    /// Stops the mic and returns what was recorded.
    func stop() -> [Float] {
        guard recording else { return [] }
        recording = false
        engine.inputNode.removeTap(onBus: 0); engine.stop()
        lock.lock(); defer { samples.removeAll(); _level = 0; lock.unlock() }
        return samples
    }
    func cancel() { _ = stop() }

    func transcribe(_ audio: [Float]) async throws -> String {
        guard audio.count >= 4000 else { return "" }       // < 0.25 s: nothing said
        return try await withCheckedThrowingContinuation { c in
            queue.async {
                c.resume(with: Result {
                    guard let t = self.transcriber else {
                        throw NSError(domain: "VoicePad", code: 2, userInfo: [NSLocalizedDescriptionKey: "Voice model unavailable"])
                    }
                    return try t.transcribe(audio).text.trimmingCharacters(in: .whitespacesAndNewlines)
                })
            }
        }
    }
}

/// Any audio → 16 kHz mono Float32, one instance per stream (the converter keeps state between buffers).
/// Channels are mixed down by hand: AVAudioConverter turns 3+ channel input into silence.
final class Mono16k {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private var conv: AVAudioConverter?

    func callAsFunction(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let rate = buffer.format.sampleRate
        if conv?.inputFormat.sampleRate != rate {
            conv = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1).flatMap { AVAudioConverter(from: $0, to: Self.format) }
        }
        guard let conv, let src = buffer.floatChannelData,
              let mono = AVAudioPCMBuffer(pcmFormat: conv.inputFormat, frameCapacity: buffer.frameLength),
              let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 16000 / rate) + 64)
        else { return [] }
        let channels = Int(buffer.format.channelCount), frames = Int(buffer.frameLength), m = mono.floatChannelData![0]
        let interleaved = buffer.format.isInterleaved
        for i in 0..<frames {
            var sum: Float = 0
            for c in 0..<channels { sum += interleaved ? src[0][i * channels + c] : src[c][i] }
            m[i] = sum / Float(channels)
        }
        mono.frameLength = buffer.frameLength
        var fed = false
        conv.convert(to: out, error: nil) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return mono
        }
        guard let data = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
    }
}
