import AVFoundation
import CoreAudio
import FluidAudio

/// Meeting notes. Two tracks are recorded: the mic ("Me", or everyone in the room) and everything the Mac plays
/// ("Them": the other side of a call). A live transcript is written as people talk. When the meeting ends, each
/// track is split by speaker (pyannote, on the Neural Engine through FluidAudio), transcribed again per speaker turn,
/// and LFM3 turns the transcript into linked notes (Notes.swift). Everything stays on the Mac.
final class Meeting: ObservableObject {
    enum State: Equatable { case idle, recording(Date), processing(String), done(URL), failed(String) }
    static var vault: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Documents/Meetings") }

    @Published private(set) var state = State.idle { didSet { onChange?() } }
    var onChange: (() -> Void)?
    /// Shows the Meetings window, at this meeting's notes if given.
    var onOpen: ((URL?) -> Void)?
    private let voice: Voice, asker: Asker
    private var folder: URL?, started = Date()
    private var tracks: [Track] = []
    private var mic: AVAudioEngine?
    private let system = SystemAudio()
    private var live: Task<Void, Never>?            // live lines, transcribed in order

    init(voice: Voice, asker: Asker) { self.voice = voice; self.asker = asker }

    var recording: Bool { if case .recording = state { true } else { false } }

    /// True while this meeting is being recorded or its notes are being written: its files must stay where they are.
    func writes(_ name: String) -> Bool { state.busy != .idle && name.hasPrefix(Self.stamp(started)) }

    func start() {
        guard case .idle = state.busy else { return }
        started = Date()
        let dir = Self.vault.appending(path: Self.stamp(started))
        do {
            try FileManager.default.createDirectory(at: dir.appending(path: "transcripts"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: dir.appending(path: "audio"), withIntermediateDirectories: true)
            // Written live, then replaced by the one with speakers.
            try "# Transcript\n\n".write(to: dir.appending(path: "transcripts/transcript.md"), atomically: true, encoding: .utf8)
            let me = try Track("Me", dir.appending(path: "audio/me.caf")) { [weak self] in self?.heard($0, $1, $2) }
            let them = try Track("Them", dir.appending(path: "audio/them.caf")) { [weak self] in self?.heard($0, $1, $2) }
            tracks = [me, them]
            let engine = AVAudioEngine(), input = engine.inputNode
            // Echo cancellation: on speakers, the call would otherwise be heard twice (as Them, and again through the mic).
            try? input.setVoiceProcessingEnabled(true)
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            input.installTap(onBus: 0, bufferSize: 4096, format: input.outputFormat(forBus: 0)) { b, _ in me.feed(b) }
            try engine.start(); mic = engine
            if !system.start({ them.feed($0) }) { NSLog("VoicePad: meeting: system audio unavailable, mic only") }
            folder = dir; state = .recording(started)
        } catch {
            NSLog("VoicePad: meeting: \(error)"); stopAudio(); state = .failed("Couldn't start: \(error.localizedDescription)")
        }
    }

    func stop() {
        guard recording, let folder else { return }
        stopAudio()
        state = .processing("Finding who spoke")
        let tracks = tracks, live = live, voice = voice, asker = asker, started = started
        self.tracks = []
        Task { @MainActor in
            await live?.value
            do {
                let out = try await Self.process(folder: folder, tracks: tracks.map { ($0.label, $0.url) }, when: started, voice: voice, asker: asker) {
                    status in Task { @MainActor in self.state = .processing(status) }
                }
                self.state = .done(out)
            } catch {
                NSLog("VoicePad: meeting: \(error)")
                self.state = .failed("Notes failed: \(error.localizedDescription). The audio is kept in the meeting's folder.")
            }
        }
    }

    func dismiss() { if case .idle = state.busy { state = .idle } }

    private func stopAudio() {
        mic?.inputNode.removeTap(onBus: 0); mic?.stop(); mic = nil
        system.stop()
        tracks.forEach { $0.close() }
    }

    /// A pause ended a phrase on one track: transcribe it and add it to the live transcript.
    private func heard(_ label: String, _ at: Double, _ audio: [Float]) {
        DispatchQueue.main.async { [self] in
            guard let file = folder?.appending(path: "transcripts/transcript.md") else { return }
            let previous = live, voice = voice
            live = Task {
                await previous?.value
                guard let text = try? await voice.transcribe(audio), !text.isEmpty else { return }
                Self.append("**\(label)** \(Self.clock(at)) \(text)\n\n", to: file)
            }
        }
    }

    // MARK: After the meeting

    /// Speakers, transcript and notes for a recorded meeting. Also `VoicePad --meeting me.wav [them.wav]`.
    static func process(folder: URL, tracks: [(label: String, url: URL)], when: Date, voice: Voice, asker: Asker,
                        status: @escaping (String) -> Void = { _ in }) async throws -> URL {
        var config = OfflineDiarizerConfig.default
        config.postProcessing.exclusiveSegments = true            // one speaker at a time, to attribute the words
        let diarizer = OfflineDiarizerManager(config: config)
        var turns: [(at: Double, who: String, text: String)] = []
        for (label, url) in tracks {
            let audio = try read(url)
            guard audio.count > 16000, rms(audio[...]) > 0.002 else { continue }      // nothing said on this side
            var spans: [(who: String, range: Range<Int>)] = []
            do {
                status("Finding who spoke")
                try await diarizer.prepareModels()              // downloads the models (~30 MB) the first time
                let segments = try await diarizer.process(audio: audio).segments
                let ids = segments.map(\.speakerId).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                func who(_ id: String) -> String {
                    ids.count < 2 ? label : "\(label == "Me" ? "Speaker" : "Remote") \((ids.firstIndex(of: id) ?? 0) + 1)"
                }
                spans = segments.map { (who($0.speakerId), Int($0.startTimeSeconds * 16000) ..< Int($0.endTimeSeconds * 16000)) }
            } catch {
                NSLog("VoicePad: meeting: speakers unavailable (\(error)), one speaker per side")
                spans = stride(from: 0, to: audio.count, by: 20 * 16000).map { (label, $0 ..< min($0 + 20 * 16000, audio.count)) }
            }
            status("Transcribing")
            for span in merge(spans) {
                let r = max(0, span.range.lowerBound) ..< min(audio.count, span.range.upperBound)
                guard r.count > 4000 else { continue }
                let text = try await voice.transcribe(Array(audio[r]))
                if !text.isEmpty { turns.append((Double(r.lowerBound) / 16000, span.who, text)) }
            }
        }
        turns.sort { $0.at < $1.at }
        let speakers = turns.map(\.who).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let plain = turns.map { "\($0.who): \($0.text)" }.joined(separator: "\n")

        status("Writing notes")
        let e = turns.isEmpty ? Notes.Extract() : try await extract(plain, asker: asker)

        // The folder takes the meeting's title, so it reads well in Finder and in links.
        let fm = FileManager.default
        var dir = folder
        if !e.title.isEmpty {
            let named = folder.deletingLastPathComponent().appending(path: "\(stamp(when)) \(Notes.name(e.title))")
            if !fm.fileExists(atPath: named.path), (try? fm.moveItem(at: folder, to: named)) != nil { dir = named }
        }
        let name = dir.lastPathComponent, vault = dir.deletingLastPathComponent()
        try fm.createDirectory(at: dir.appending(path: "notes"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appending(path: "transcripts"), withIntermediateDirectories: true)
        let transcript = "# Transcript\n\n[[\(name)/notes/summary|Notes]]\n\n"
            + (turns.isEmpty ? "_Nothing was heard._\n" : turns.map { "**\($0.who)** \(clock($0.at)) \($0.text)\n\n" }.joined())
        try transcript.write(to: dir.appending(path: "transcripts/transcript.md"), atomically: true, encoding: .utf8)
        let when = DateFormatter.localizedString(from: when, dateStyle: .medium, timeStyle: .short)
        for (file, text) in Notes.meetingFiles(e, folder: name, when: when, speakers: speakers) {
            try text.write(to: dir.appending(path: "notes/\(file)"), atomically: true, encoding: .utf8)
        }
        for (kind, folderName, names) in [("Person", "People", e.people), ("Topic", "Topics", e.topics)] {
            let d = vault.appending(path: folderName)
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
            for n in names where !n.isEmpty {
                let f = d.appending(path: "\(n).md")
                let page = Notes.entityPage(try? String(contentsOf: f, encoding: .utf8), entity: n, kind: kind, folder: name, title: e.title, e)
                try page.write(to: f, atomically: true, encoding: .utf8)
            }
        }
        let ontology = vault.appending(path: "Ontology.md")
        if !fm.fileExists(atPath: ontology.path) { try Notes.ontology.write(to: ontology, atomically: true, encoding: .utf8) }
        try? fm.removeItem(at: dir.appending(path: "audio"))     // the transcript is what's kept
        return dir.appending(path: "notes/summary.md")
    }

    /// LFM3 reads the transcript once and answers Notes.questions about it; a short second pass links the names.
    static func extract(_ transcript: String, asker: Asker) async throws -> Notes.Extract {
        if !(await asker.loaded) { try await asker.load() }
        let answers = try await asker.interview(Notes.context(transcript), Notes.questions.map { ($0.ask, $0.start) }, maxTokens: 400)
        if CommandLine.arguments.contains("--notes") { for (q, a) in zip(Notes.questions, answers) { print("[\(q.section)]\n\(a)") } }
        var e = Notes.assemble(answers, transcript: transcript)
        if let p = Notes.linkPrompt(e) {
            Notes.parseLinks(try await asker.interview(p.notes, [(p.ask, "- ")], maxTokens: 300)[0], into: &e)
        }
        Notes.joinMentions(&e)
        return e
    }

    /// Neighbouring turns of one speaker become one, up to a minute (fewer, longer pieces transcribe better).
    static func merge(_ spans: [(who: String, range: Range<Int>)]) -> [(who: String, range: Range<Int>)] {
        var out: [(who: String, range: Range<Int>)] = []
        for s in spans.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            if let last = out.last, last.who == s.who, s.range.lowerBound - last.range.upperBound < 24000,
               s.range.upperBound - last.range.lowerBound < 60 * 16000 {
                out[out.count - 1].range = last.range.lowerBound ..< max(last.range.upperBound, s.range.upperBound)
            } else { out.append(s) }
        }
        return out
    }

    static func read(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.length > 0, let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: buf)
        if file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1 {
            return Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
        }
        return Mono16k()(buf)
    }

    static func rms(_ s: ArraySlice<Float>) -> Float {
        guard !s.isEmpty else { return 0 }
        var sum: Float = 0; for x in s { sum += x * x }
        return (sum / Float(s.count)).squareRoot()
    }
    static func clock(_ s: Double) -> String {
        let t = Int(s); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
    }
    static func stamp(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmm"; return f.string(from: d)
    }
    private static func append(_ s: String, to url: URL) {
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile(); h.write(Data(s.utf8)); try? h.close()
    }
}

private extension Meeting.State {
    /// `.idle` when a new meeting may start (nothing recording or processing).
    var busy: Meeting.State { switch self { case .recording, .processing: self; default: .idle } }
}

/// One side of the meeting: its audio goes to a file, and each phrase (ended by a pause) to the live transcript.
final class Track {
    let label: String, url: URL
    private let file: AVAudioFile
    private let mono = Mono16k()
    private let lock = NSLock()
    private var phrase: [Float] = [], phraseStart = 0, total = 0, open = true
    private let onPhrase: (String, Double, [Float]) -> Void

    init(_ label: String, _ url: URL, onPhrase: @escaping (String, Double, [Float]) -> Void) throws {
        self.label = label; self.url = url; self.onPhrase = onPhrase
        file = try AVAudioFile(forWriting: url, settings: Mono16k.format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    /// Called on an audio thread.
    func feed(_ buffer: AVAudioPCMBuffer) {
        let s = mono(buffer)
        guard !s.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        guard open else { return }
        if let b = AVAudioPCMBuffer(pcmFormat: Mono16k.format, frameCapacity: AVAudioFrameCount(s.count)) {
            s.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: s.count) }
            b.frameLength = AVAudioFrameCount(s.count)
            try? file.write(from: b)
        }
        if phrase.isEmpty { phraseStart = total }
        phrase += s; total += s.count
        // ponytail: an energy threshold as the pause detector; Silero VAD (in FluidAudio) if noisy rooms cut badly.
        let paused = phrase.count > 3 * 16000 && Meeting.rms(phrase.suffix(9600)) < 0.008
        if paused || phrase.count > 20 * 16000 { emit() }
    }

    private func emit() {
        if Meeting.rms(phrase[...]) > 0.004 { onPhrase(label, Double(phraseStart) / 16000, phrase) }
        phrase = []
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        guard open else { return }
        open = false
        if !phrase.isEmpty { emit() }
        file.close()
    }
}

/// Everything the Mac plays, through a Core Audio process tap (macOS 14.2+; asks for "System Audio Recording").
final class SystemAudio {
    private var tap = AudioObjectID(kAudioObjectUnknown), device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var buffers = 0
    private let queue = DispatchQueue(label: "voicepad.system-audio", qos: .userInitiated)

    func start(_ onAudio: @escaping (AVAudioPCMBuffer) -> Void) -> Bool {
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID(); desc.isPrivate = true; desc.muteBehavior = .unmuted
        guard AudioHardwareCreateProcessTap(desc, &tap) == noErr else { return false }
        var asbd = AudioStreamBasicDescription()
        guard get(tap, kAudioTapPropertyFormat, &asbd), let format = AVAudioFormat(streamDescription: &asbd) else { stop(); return false }
        buffers = 0
        // The tap alone, without the output device: with the mic's echo cancellation on (or a headset's own mic) the
        // device adds its input streams in front of the tap's, and the buffers no longer match the tap's format.
        // It also keeps recording when the output changes mid-meeting.
        let agg: [String: Any] = [
            kAudioAggregateDeviceNameKey: "VoicePad meeting",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        guard AudioHardwareCreateAggregateDevice(agg as CFDictionary, &device) == noErr,
              AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue, { _, input, _, _, _ in
                  if let b = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) { self.buffers += 1; onAudio(b) }
              }) == noErr,
              AudioDeviceStart(device, proc) == noErr
        else { stop(); return false }
        return true
    }

    func stop() {
        if proc != nil { NSLog("VoicePad: meeting: system audio stopped after %d buffers", buffers) }
        if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
        proc = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device); device = kAudioObjectUnknown }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap); tap = kAudioObjectUnknown }
    }

    private func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr
    }
}
