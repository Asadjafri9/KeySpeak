import AVFoundation
import Foundation

public enum AudioRecorderError: LocalizedError {
    case permissionDenied
    case failedToStart(String)
    case recordingTooShort
    case noAudioCaptured
    case silentAudio

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Microphone permission denied. Enable KeySpeak in System Settings > Privacy & Security > Microphone."
        case .failedToStart(let reason):
            return "Could not start recording: \(reason)"
        case .recordingTooShort:
            return "Recording was too short. Hold the key a little longer while speaking."
        case .noAudioCaptured:
            return "No audio file was recorded."
        case .silentAudio:
            return "No microphone audio detected. Check your Microphone permission, input device, or mute state (and relaunch KeySpeak if recently updated)."
        }
    }
}

public struct AudioSignalMetrics: Equatable {
    public let sampleCount: Int
    public let peakAmplitude: Float
    public let rmsAmplitude: Float

    public init(sampleCount: Int, peakAmplitude: Float, rmsAmplitude: Float) {
        self.sampleCount = sampleCount
        self.peakAmplitude = peakAmplitude
        self.rmsAmplitude = rmsAmplitude
    }

    /// True when the audio stream contains no usable signal (digital zero / muted or blocked mic).
    public var isDeadSignal: Bool {
        sampleCount == 0 || peakAmplitude < 0.0005
    }

    /// True when the audio contains only very quiet background noise without clear speech.
    public var isLowSpeechEnergy: Bool {
        peakAmplitude < 0.008 && rmsAmplitude < 0.0025
    }
}

public final class AudioRecorder: NSObject {
    private var recorder: AVAudioRecorder?
    private var meterTimer: Timer?
    private var currentFileURL: URL?
    private var startedAt: Date?

    public var onAudioLevel: ((Float) -> Void)?

    public static func authorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public static func requestPermission() async -> Bool {
        let status = authorizationStatus()
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    public func startRecording() throws -> URL {
        guard Self.authorizationStatus() == .authorized else {
            throw AudioRecorderError.permissionDenied
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeySpeakAudio", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let fileURL = tempDir.appendingPathComponent("recording-\(UUID().uuidString).wav")

        // 16 kHz, 16-bit, mono Linear PCM WAV — native input format for whisper.cpp and SFSpeechRecognizer
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]

        let audioRecorder = try AVAudioRecorder(url: fileURL, settings: settings)
        audioRecorder.isMeteringEnabled = true

        guard audioRecorder.prepareToRecord(), audioRecorder.record() else {
            audioRecorder.stop()
            try? FileManager.default.removeItem(at: fileURL)
            throw AudioRecorderError.failedToStart("AVAudioRecorder failed to initialize input device.")
        }

        self.recorder = audioRecorder
        self.currentFileURL = fileURL
        self.startedAt = Date()

        startMetering()
        return fileURL
    }

    public func stopRecording() throws -> (url: URL, duration: TimeInterval) {
        let result = try stopRecordingWithMetrics()
        return (result.url, result.duration)
    }

    public func stopRecordingWithMetrics() throws -> (url: URL, duration: TimeInterval, metrics: AudioSignalMetrics?) {
        stopMetering()

        guard let recorder = self.recorder, let url = self.currentFileURL else {
            throw AudioRecorderError.noAudioCaptured
        }

        let duration = Date().timeIntervalSince(startedAt ?? Date())
        recorder.stop()
        self.recorder = nil
        self.currentFileURL = nil
        self.startedAt = nil

        if duration < 0.25 {
            try? FileManager.default.removeItem(at: url)
            throw AudioRecorderError.recordingTooShort
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AudioRecorderError.noAudioCaptured
        }

        let metrics = Self.analyzePCM16WAV(at: url)
        if let metrics, metrics.isDeadSignal {
            try? FileManager.default.removeItem(at: url)
            throw AudioRecorderError.silentAudio
        }

        return (url, duration, metrics)
    }

    /// Inspects a 16-bit little-endian PCM WAV file's `data` chunk and returns peak/RMS amplitude metrics.
    public static func analyzePCM16WAV(at url: URL) -> AudioSignalMetrics? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count >= 12 else {
            return nil
        }

        let riff = String(data: data[0..<4], encoding: .ascii)
        let wave = String(data: data[8..<12], encoding: .ascii)
        guard riff == "RIFF", wave == "WAVE" else {
            return nil
        }

        var offset = 12
        while offset + 8 <= data.count {
            let chunkID = String(data: data[offset..<(offset + 4)], encoding: .ascii)
            let chunkSize = Int(
                UInt32(data[offset + 4]) |
                (UInt32(data[offset + 5]) << 8) |
                (UInt32(data[offset + 6]) << 16) |
                (UInt32(data[offset + 7]) << 24)
            )
            offset += 8

            if chunkID == "data" {
                let remaining = max(0, data.count - offset)
                let byteCount = min(max(0, chunkSize), remaining)
                let sampleCount = byteCount / 2
                guard sampleCount > 0 else {
                    return AudioSignalMetrics(sampleCount: 0, peakAmplitude: 0, rmsAmplitude: 0)
                }

                var peak: Double = 0
                var sumSquares: Double = 0
                data.withUnsafeBytes { rawBuffer in
                    guard let base = rawBuffer.baseAddress else { return }
                    let bytes = base.assumingMemoryBound(to: UInt8.self)
                    for i in 0..<sampleCount {
                        let idx = offset + i * 2
                        let lo = UInt16(bytes[idx])
                        let hi = UInt16(bytes[idx + 1]) << 8
                        let sample = Int16(bitPattern: lo | hi)
                        let norm = Double(sample) / 32768.0
                        let absNorm = abs(norm)
                        if absNorm > peak {
                            peak = absNorm
                        }
                        sumSquares += norm * norm
                    }
                }
                let rms = sqrt(sumSquares / Double(sampleCount))
                return AudioSignalMetrics(
                    sampleCount: sampleCount,
                    peakAmplitude: Float(peak),
                    rmsAmplitude: Float(rms)
                )
            }

            // RIFF subchunks are padded to even byte boundaries
            let paddedSize = chunkSize + (chunkSize & 1)
            if paddedSize < 0 || offset > data.count - paddedSize {
                break
            }
            offset += paddedSize
        }

        return AudioSignalMetrics(sampleCount: 0, peakAmplitude: 0, rmsAmplitude: 0)
    }

    public func cancelRecording() {
        stopMetering()
        recorder?.stop()
        recorder = nil
        if let url = currentFileURL {
            try? FileManager.default.removeItem(at: url)
        }
        currentFileURL = nil
        startedAt = nil
    }

    private func startMetering() {
        let schedule = { [weak self] in
            guard let self, self.recorder != nil else { return }
            self.meterTimer?.invalidate()
            self.meterTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
                guard let self, let recorder = self.recorder, recorder.isRecording else { return }
                recorder.updateMeters()
                let power = recorder.averagePower(forChannel: 0) // -160 dB to 0 dB
                let minDb: Float = -55.0
                let clamped = max(minDb, min(0.0, power))
                let normalized = (clamped - minDb) / -minDb
                self.onAudioLevel?(normalized)
            }
        }
        if Thread.isMainThread {
            schedule()
        } else {
            DispatchQueue.main.async(execute: schedule)
        }
    }

    private func stopMetering() {
        let invalidate = { [weak self] in
            self?.meterTimer?.invalidate()
            self?.meterTimer = nil
            self?.onAudioLevel?(0)
        }
        if Thread.isMainThread {
            invalidate()
        } else {
            DispatchQueue.main.async(execute: invalidate)
        }
    }
}
