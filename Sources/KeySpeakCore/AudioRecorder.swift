import AVFoundation
import Foundation

public enum AudioRecorderError: LocalizedError {
    case permissionDenied
    case failedToStart(String)
    case recordingTooShort
    case noAudioCaptured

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
        }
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

        return (url, duration)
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
