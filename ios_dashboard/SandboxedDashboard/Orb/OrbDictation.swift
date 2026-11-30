@preconcurrency import AVFoundation
import SwiftUI
import Observation
import Combine

/// The input tap runs on AVAudioEngine's audio thread. Keep its PCM until the
/// user accepts or cancels, so the exact same samples can go to Spark on failure.
private final class OrbDictationCapture: @unchecked Sendable {
    static let bytesPerSecond = 32_000
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var pcm = Data()
    private var amplitude: CGFloat = 0.05
    private var captureFailed = false
    private var installed = false

    // AVAudioConverter may ask for input more than once per conversion.
    // Each input block is synchronous and belongs to a single tap callback.
    private final class Input: @unchecked Sendable {
        var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    }

    func start() throws {
        let node = engine.inputNode
        let source = node.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: output) else {
            throw URLError(.cannotDecodeContentData)
        }
        pcm.reserveCapacity(Self.bytesPerSecond * 120)
        node.installTap(onBus: 0, bufferSize: 2048, format: source) { [weak self] input, _ in
            guard let self else { return }
            let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * output.sampleRate / source.sampleRate)) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else {
                self.lock.withLock { self.captureFailed = true }; return
            }
            let chunk = Input(input)
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, state in
                guard let buffer = chunk.buffer else { state.pointee = .noDataNow; return nil }
                chunk.buffer = nil
                state.pointee = .haveData
                return buffer
            }
            guard status != .error, error == nil else {
                self.lock.withLock { self.captureFailed = true }; return
            }
            guard let samples = converted.int16ChannelData?[0], converted.frameLength > 0 else { return }
            let count = Int(converted.frameLength)
            var peak = 0
            for index in stride(from: 0, to: count, by: 8) { peak = max(peak, abs(Int(samples[index]))) }
            self.lock.withLock {
                let room = Self.bytesPerSecond * 120 - self.pcm.count
                if room > 0 {
                    self.pcm.append(UnsafeRawPointer(samples).assumingMemoryBound(to: UInt8.self),
                                    count: min(room, count * 2))
                }
                self.amplitude = max(0.05, CGFloat(peak) / 32_768)
            }
        }
        installed = true
        engine.prepare()
        do { try engine.start() } catch { stop(); throw error }
    }

    func stop() {
        engine.stop()
        if installed { engine.inputNode.removeTap(onBus: 0); installed = false }
    }

    var meter: (elapsed: Double, amplitude: CGFloat, healthy: Bool) {
        lock.withLock { (Double(pcm.count) / Double(Self.bytesPerSecond), amplitude, !captureFailed && engine.isRunning) }
    }

    // Hold 80 ms back so the final commit carries microphone audio.
    func chunk(offset: Int, finishing: Bool) -> (audio: Data, final: Bool)? {
        lock.withLock {
            let available = pcm.count - offset - (finishing ? 0 : 2560)
            guard available > 0 else { return nil }
            let length = min(available, 6400)
            return (pcm.subdata(in: offset..<(offset + length)), finishing && length == available)
        }
    }

    func wav() -> Data {
        let samples = lock.withLock { pcm }
        var data = Data("RIFF".utf8)
        func integer<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        integer(UInt32(36 + samples.count))
        data.append(Data("WAVEfmt ".utf8)); integer(UInt32(16)); integer(UInt16(1)); integer(UInt16(1))
        integer(UInt32(16_000)); integer(UInt32(Self.bytesPerSecond)); integer(UInt16(2)); integer(UInt16(16))
        data.append(Data("data".utf8)); integer(UInt32(samples.count)); data.append(samples)
        return data
    }
}

/// Match each ordered manual commit to one acknowledgement. A previous segment
/// can still be in flight when the user taps Stop.
struct OrbDictationSegments {
    private var segmentBytes = 0
    private var outstanding = 0
    private var sentFinal = false
    private var segments = [String]()

    mutating func shouldCommit(bytes: Int, final: Bool) -> Bool {
        segmentBytes += bytes
        guard final || segmentBytes >= 24 * 32_000 else { return false }
        sentFinal = final
        segmentBytes = 0
        outstanding += 1
        return true
    }

    func preview(partial: String) -> String {
        (segments + [partial]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    mutating func acknowledge(_ text: String) -> Bool {
        if !text.isEmpty { segments.append(text) }
        outstanding = max(0, outstanding - 1)
        return sentFinal && outstanding == 0
    }
}

/// One short recording at a time. Cancellation fences permission and network callbacks.
@Observable
@MainActor
final class OrbDictation {
    enum Phase: Equatable { case idle, permission, recording, transcribing, failed }
    /// Stored dictation language. Empty means "use the device language".
    static let languageKey = "orb.dictationLanguage"
    /// The user's preferred iOS language. `Locale.current` is not used: it follows
    /// the app's own localizations, so it reports English on a French iPhone.
    static var deviceLanguage: String {
        let code = Locale.preferredLanguages.first.map { Locale(identifier: $0).language.languageCode?.identifier ?? "" } ?? ""
        return languages.contains(where: { $0.0 == code }) ? code : "en"
    }
    static func resolve(_ stored: String) -> String {
        languages.contains(where: { $0.0 == stored }) ? stored : deviceLanguage
    }
    static func name(_ code: String) -> String { languages.first(where: { $0.0 == code })?.1 ?? code }
    static let languages: [(String, String)] = [("en", "English"), ("fr", "Français"), ("de", "Deutsch"), ("es", "Español"), ("it", "Italiano"), ("pt", "Português"), ("nl", "Nederlands"), ("pl", "Polski"), ("el", "Ελληνικά"), ("ar", "العربية"), ("ja", "日本語"), ("zh", "中文"), ("vi", "Tiếng Việt"), ("ko", "한국어")]
    private(set) var phase: Phase = .idle
    private(set) var levels = Array(repeating: CGFloat(0.05), count: 36)
    private(set) var elapsed: TimeInterval = 0
    private(set) var error = ""
    private(set) var microphoneDenied = false
    var active: Bool { phase != .idle }
    nonisolated static func audioNotifications(_ name: Notification.Name) -> AnyPublisher<Notification, Never> {
        // Audio route changes arrive on a system thread. SwiftUI callbacks are
        // MainActor-isolated, so hop before invoking them (including their guards).
        NotificationCenter.default.publisher(for: name)
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }
    private let requestPermission: @MainActor () async -> Bool
    private var ownsAudioSession = false
    init(requestPermission: @escaping @MainActor () async -> Bool = { await AVAudioApplication.requestRecordPermission() }) {
        self.requestPermission = requestPermission
    }
    static let sparkOnlyKey = "orb.dictationSparkOnly"
    private(set) var preview = ""
    private var capture: OrbDictationCapture?
    private var streamSession: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var liveTask: Task<Void, Never>?
    private var senderTask: Task<Void, Never>?
    private var finalTimeout: Task<Void, Never>?
    private var segments = OrbDictationSegments()
    private(set) var usingSpark = false
    private var connectionGeneration = 0
    private var sameConnection: Bool {
        endpoint == OrbCore.shared.endpoint && connectionGeneration == OrbCore.shared.connectionGeneration
    }
    private var file: URL?
    private var meterTask: Task<Void, Never>?
    private var requestTask: Task<Void, Never>?
    private var generation = 0
    private var endpoint = ""
    private var language = "en"
    private var accept: ((String) -> Void)?

    func start(language: String, accept: @escaping (String) -> Void) {
        cancel()
        phase = .permission
        self.language = language
        self.accept = accept
        endpoint = OrbCore.shared.endpoint
        connectionGeneration = OrbCore.shared.connectionGeneration
        #if DEBUG
        // Deterministic recorder fixture, available only in debug builds against loopback.
        if UserDefaults.standard.bool(forKey: "orb_dictation_fixture"),
           URL(string: endpoint)?.host == "127.0.0.1" {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("orb-dictation-\(UUID()).wav")
            var wav = Data("RIFF".utf8)
            func integer<T: FixedWidthInteger>(_ value: T) { var little = value.littleEndian; withUnsafeBytes(of: &little) { wav.append(contentsOf: $0) } }
            integer(UInt32(3236)); wav.append(Data("WAVEfmt ".utf8)); integer(UInt32(16))
            integer(UInt16(1)); integer(UInt16(1)); integer(UInt32(16000)); integer(UInt32(32000)); integer(UInt16(2)); integer(UInt16(16))
            wav.append(Data("data".utf8)); integer(UInt32(3200)); wav.append(Data(repeating: 0, count: 3200))
            do { try wav.write(to: url); file = url; phase = .recording; elapsed = 6; levels = (0..<36).map { CGFloat(0.08 + abs(sin(Double($0) * 0.55)) * 0.8) } }
            catch { fail("Could not create fixture recording.") }
            return
        }
        #endif
        let current = generation
        requestTask = Task { [weak self] in
            guard let permission = self?.requestPermission else { return }
            let granted = await permission()
            guard let self, self.generation == current, !Task.isCancelled else { return }
            guard granted else {
                self.microphoneDenied = true
                self.fail("Allow microphone access in Settings to dictate.")
                return
            }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
                try session.setActive(true)
                self.ownsAudioSession = true
                let capture = OrbDictationCapture()
                try capture.start()
                self.capture = capture
                self.phase = .recording
                self.usingSpark = UserDefaults.standard.bool(forKey: Self.sparkOnlyKey)
                if !self.usingSpark {
                    self.startStream(capture, generation: current)
                }
                OrbHaptics.selection()
                self.meterTask = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(80))
                        guard let self, self.generation == current, self.phase == .recording else { return }
                        guard self.sameConnection else { self.cancel(); return }
                        let meter = capture.meter
                        guard meter.healthy else {
                            self.closeStream(); self.releaseRecorder(); self.capture = nil
                            self.fail("Recording was interrupted. Please try again.")
                            return
                        }
                        self.elapsed = meter.elapsed
                        if self.elapsed >= 10, self.liveTask != nil, self.senderTask == nil {
                            self.streamUnavailable()
                        }
                        self.levels.removeFirst()
                        self.levels.append(meter.amplitude)
                        if self.elapsed >= 120 { self.finish(); return }
                    }
                }
            } catch {
                self.releaseRecorder()
                self.removeFile()
                self.fail("Could not start the microphone. Please try again.")
            }
        }
    }

    private func startStream(_ capture: OrbDictationCapture, generation current: Int) {
        liveTask = Task { [weak self] in
            guard let self else { return }
            do {
                let response = try await OrbCore.shared.call("/api/voice/realtime-token", method: "POST")
                guard self.generation == current, !Task.isCancelled else { return }
                guard self.sameConnection else { self.cancel(); return }
                let token = response["token"].text
                var url = URLComponents()
                url.scheme = "wss"
                url.host = "api.elevenlabs.io"
                url.path = "/v1/speech-to-text/realtime"
                url.queryItems = [
                    URLQueryItem(name: "model_id", value: "scribe_v2_realtime"),
                    URLQueryItem(name: "token", value: token),
                    URLQueryItem(name: "audio_format", value: "pcm_16000"),
                    URLQueryItem(name: "language_code", value: self.language),
                    URLQueryItem(name: "commit_strategy", value: "manual")
                ]
                guard !token.isEmpty, let endpoint = url.url else { throw URLError(.badServerResponse) }
                let session = URLSession(configuration: .ephemeral)
                self.streamSession = session
                let connection = session.webSocketTask(with: endpoint)
                self.socket = connection
                connection.resume()
                while !Task.isCancelled {
                    let message = try await connection.receive()
                    guard self.generation == current, self.socket === connection, !Task.isCancelled else { return }
                    guard self.sameConnection else { self.cancel(); return }
                    let payload: Data
                    switch message {
                    case .data(let data): payload = data
                    case .string(let string): payload = Data(string.utf8)
                    @unknown default: throw URLError(.cannotParseResponse)
                    }
                    guard let event = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
                          let type = event["message_type"] as? String else { throw URLError(.cannotParseResponse) }
                    let text = (event["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    switch type {
                    case "session_started":
                        if self.senderTask == nil { self.sendAudio(capture, on: connection, generation: current) }
                    case "partial_transcript":
                        self.preview = self.segments.preview(partial: text)
                    case "committed_transcript":
                        let complete = self.segments.acknowledge(text)
                        self.preview = self.segments.preview(partial: "")
                        if complete {
                            guard !self.preview.isEmpty else { throw URLError(.zeroByteResource) }
                            self.complete(self.preview)
                            return
                        }
                    case "warning": break
                    default: throw URLError(.badServerResponse)
                    }
                }
            } catch {
                guard !Task.isCancelled, self.generation == current else { return }
                self.streamUnavailable()
            }
        }
    }

    private func sendAudio(_ capture: OrbDictationCapture, on connection: URLSessionWebSocketTask, generation current: Int) {
        senderTask = Task { [weak self] in
            var offset = 0
            do {
                while !Task.isCancelled {
                    guard let self, self.generation == current, self.socket === connection else { return }
                    guard self.sameConnection else { self.cancel(); return }
                    if let chunk = capture.chunk(offset: offset, finishing: self.phase == .transcribing) {
                        let commit = self.segments.shouldCommit(bytes: chunk.audio.count, final: chunk.final)
                        let payload: [String: Any] = ["message_type": "input_audio_chunk", "sample_rate": 16_000,
                                                     "audio_base_64": chunk.audio.base64EncodedString(), "commit": commit]
                        let data = try JSONSerialization.data(withJSONObject: payload)
                        try await connection.send(.string(String(decoding: data, as: UTF8.self)))
                        offset += chunk.audio.count
                        if chunk.final { return }
                    } else {
                        try await Task.sleep(for: .milliseconds(80))
                    }
                }
            } catch {
                guard !Task.isCancelled, let self, self.generation == current, self.socket === connection else { return }
                self.streamUnavailable()
            }
        }
    }

    private func closeStream() {
        finalTimeout?.cancel(); finalTimeout = nil
        senderTask?.cancel(); senderTask = nil
        liveTask?.cancel(); liveTask = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        streamSession?.invalidateAndCancel(); streamSession = nil
        segments = OrbDictationSegments()
        preview = ""
    }

    private func streamUnavailable() {
        closeStream()
        usingSpark = true
        if phase == .transcribing { transcribe() }
    }

    private func complete(_ text: String) {
        guard sameConnection else { cancel(); return }
        let insert = accept
        cancel()
        insert?(text)
        OrbHaptics.selection()
    }

    func finish() {
        guard phase == .recording else { return }
        releaseRecorder()
        elapsed = max(elapsed, capture?.meter.elapsed ?? 0)
        guard elapsed >= 0.2 else {
            closeStream(); capture = nil; removeFile()
            fail("Recording was too short. Cancel and record a longer message.")
            return
        }
        if liveTask != nil {
            phase = .transcribing
            let current = generation
            finalTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled, self.generation == current, self.phase == .transcribing else { return }
                self.streamUnavailable()
            }
        } else {
            transcribe()
        }
    }
    func retry() { guard canRetry else { return }; transcribe() }
    private func transcribe() {
        guard file != nil || capture != nil else { return }
        phase = .transcribing
        error = ""
        let current = generation
        requestTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard self.sameConnection else { throw CancellationError() }
                let audio: Data
                if let capture = self.capture { audio = capture.wav() }
                else if let file = self.file { audio = try Data(contentsOf: file) }
                else { throw CancellationError() }
                let result = try await OrbCore.shared.transcribe(audio, language: self.language)
                guard !Task.isCancelled, self.generation == current else { return }
                guard self.sameConnection else { self.cancel(); return }
                guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { self.fail("No speech detected. Cancel and try a new recording."); return }
                self.complete(result)
            } catch {
                guard !Task.isCancelled, self.generation == current else { return }
                if error is CancellationError { self.cancel(); return }
                self.fail(error is OrbHTTPError ? error.localizedDescription : "Transcription failed. Your recording is retained while this screen stays open; retry or cancel.")
            }
        }
    }
    private func fail(_ message: String) { error = message; phase = .failed }
    private func releaseRecorder() {
        meterTask?.cancel(); meterTask = nil
        capture?.stop()
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsAudioSession = false
        }
    }
    private func removeFile() { if let file { try? FileManager.default.removeItem(at: file) }; file = nil }
    func cancel() {
        generation += 1
        requestTask?.cancel(); requestTask = nil
        closeStream(); releaseRecorder(); capture = nil; removeFile()
        phase = .idle; elapsed = 0; error = ""; microphoneDenied = false; usingSpark = false
        levels = Array(repeating: 0.05, count: 36)
        accept = nil
    }
    var canRetry: Bool { phase == .failed && (file != nil || capture != nil) }
}

struct OrbDictationCapsule: View {
    @Bindable var dictation: OrbDictation
    var body: some View {
        let levels = dictation.levels
        let isRecording = dictation.phase == .recording
        let statusText: String = {
            switch dictation.phase {
            case .permission: return "Microphone"
            case .failed: return "Try again"
            default: return "Transcribing"
            }
        }()
        VStack(spacing: 6) {
            if !dictation.preview.isEmpty {
                ScrollViewReader { reader in
                    ScrollView {
                        Text(dictation.preview)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("dictation.preview")
                            .id("live-transcript")
                    }
                    .frame(maxHeight: 100)
                    .onChange(of: dictation.preview) { _, _ in
                        reader.scrollTo("live-transcript", anchor: .bottom)
                    }
                }
            }
            HStack(spacing: 10) {
                Button { dictation.cancel() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(.white.opacity(0.09), in: Circle())
                }
                .accessibilityLabel("Cancel dictation")
                .accessibilityIdentifier("dictation.cancel")

                if isRecording {
                    HStack(spacing: 8) {
                        Canvas { context, size in
                            let pitch = size.width / CGFloat(levels.count)
                            for (i, level) in levels.enumerated() {
                                let height = max(3, level * 26)
                                let rect = CGRect(x: CGFloat(i) * pitch, y: (size.height - height) / 2, width: max(1.5, pitch * 0.55), height: height)
                                context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.white.opacity(0.35 + Double(level) * 0.6)))
                            }
                        }
                        .frame(height: 28)
                        .accessibilityHidden(true)

                        Text("\(Int(dictation.elapsed) / 60):\(String(format: "%02d", Int(dictation.elapsed) % 60))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(OrbStyle.textSecondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    Text(statusText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(OrbStyle.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .center)
                }

                HStack(spacing: 8) {
                    if isRecording {
                        Button { dictation.finish() } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .background(.white.opacity(0.09), in: Circle())
                        }
                        .accessibilityLabel("Stop recording and transcribe")
                        .accessibilityIdentifier("dictation.stop")
                    } else if dictation.canRetry {
                        Button { dictation.retry() } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .background(.white.opacity(0.09), in: Circle())
                        }
                        .accessibilityLabel("Retry transcription")
                    } else {
                        ZStack {
                            Circle()
                                .fill(.white.opacity(0.09))
                                .frame(width: 38, height: 38)
                            if dictation.phase != .failed {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            } else {
                                Image(systemName: "exclamationmark")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.75))
                            }
                        }
                        .accessibilityHidden(true)
                    }

                    Button {
                        if isRecording { dictation.finish() }
                        else if dictation.canRetry { dictation.retry() }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.black.opacity(isRecording || dictation.canRetry ? 1.0 : 0.65))
                            .frame(width: 38, height: 38)
                            .background(Color.white.opacity(isRecording || dictation.canRetry ? 1.0 : 0.85), in: Circle())
                    }
                    .disabled(!isRecording && !dictation.canRetry)
                    .accessibilityLabel("Use recording in draft")
                    .accessibilityIdentifier("dictation.use")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(OrbStyle.surface, in: Capsule())
            .overlay(Capsule().stroke(OrbStyle.borderStrong))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("dictation.capsule")

            if isRecording && dictation.usingSpark {
                Text("Spark will transcribe when you stop.")
                    .font(.caption).foregroundStyle(OrbStyle.textSecondary)
            }
            if !dictation.error.isEmpty {
                Text(dictation.error).font(.caption).foregroundStyle(OrbStyle.textSecondary)
                if dictation.microphoneDenied {
                    Button("Open microphone settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }.font(.caption)
                }
            }
        }
    }
}

struct OrbDictationButton: View {
    @Bindable var dictation: OrbDictation
    @Binding var text: String
    var onStart: () -> Void
    var onComplete: () -> Void
    @AppStorage(OrbDictation.languageKey) private var language = ""
    var body: some View {
        Button {
            onStart()
            dictation.start(language: OrbDictation.resolve(language)) { transcript in
                text += (text.isEmpty || text.last?.isWhitespace == true ? "" : " ") + transcript
                onComplete()
            }
        } label: {
            Image(systemName: "mic").font(.system(size: 18)).foregroundStyle(OrbStyle.textSecondary).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dictate message")
        .accessibilityHint("Touch and hold to choose the language. Current language: \(OrbDictation.name(OrbDictation.resolve(language)))")
        .accessibilityIdentifier("dictation.microphone")
        .contextMenu {
            Button { language = "" } label: {
                let title = "Device language (\(OrbDictation.name(OrbDictation.deviceLanguage)))"
                if language.isEmpty { Label(title, systemImage: "checkmark") } else { Text(title) }
            }
            ForEach(OrbDictation.languages, id: \.0) { code, label in
                Button { language = code } label: {
                    if language == code { Label(label, systemImage: "checkmark") } else { Text(label) }
                }
            }
        }
    }
}

/// Settings → Dictation: device language by default, or a fixed override.
struct OrbDictationSettingsView: View {
    @AppStorage(OrbDictation.languageKey) private var language = ""
    @AppStorage(OrbDictation.sparkOnlyKey) private var sparkOnly = false
    var body: some View {
        List {
            Section {
                Toggle("Use Spark only", isOn: $sparkOnly)
            } footer: {
                Text("Live dictation streams audio to ElevenLabs. Spark can transcribe the same recording if the connection fails. With Spark only, words appear after you stop.")
            }
            Section {
                Picker("Language", selection: $language) {
                    Text("Device language (\(OrbDictation.name(OrbDictation.deviceLanguage)))").tag("")
                    ForEach(OrbDictation.languages, id: \.0) { code, label in Text(label).tag(code) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .accessibilityIdentifier("settings.dictation.language")
            } header: {
                Text("Dictation language")
            } footer: {
                Text("Speech is transcribed in this language. Choose a fixed language if you dictate in a language other than your iPhone's. You can also change it by touching and holding the microphone.")
            }
        }
        .scrollContentBackground(.hidden).background(OrbStyle.background)
        .navigationTitle("Dictation").navigationBarTitleDisplayMode(.inline)
    }
}
