import Foundation
import Speech

public enum AppleSpeechError: LocalizedError {
    case permissionDenied
    case recognizerUnavailable(String)
    case recognitionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Speech Recognition permission denied. Enable KeySpeak in System Settings > Privacy & Security > Speech Recognition."
        case .recognizerUnavailable(let locale):
            return "Apple Speech Recognizer is not available for locale '\(locale)'."
        case .recognitionFailed(let reason):
            return "Speech recognition failed: \(reason)"
        }
    }
}

public final class AppleSpeechEngine {
    public init() {}

    public static func authorizationStatus() -> SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    public static func requestPermission() async -> Bool {
        let current = authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }

        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    public func transcribe(
        audioURL: URL,
        languageCode: String,
        contextualVocabulary: [String]
    ) async throws -> String {
        let authorized = await Self.requestPermission()
        guard authorized else {
            throw AppleSpeechError.permissionDenied
        }

        let localeIdentifier = languageCode == "auto" ? Locale.current.identifier : languageCode
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)),
              recognizer.isAvailable else {
            throw AppleSpeechError.recognizerUnavailable(localeIdentifier)
        }

        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        if !contextualVocabulary.isEmpty {
            request.contextualStrings = contextualVocabulary
        }

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            var task: SFSpeechRecognitionTask?
            task = recognizer.recognitionTask(with: request) { result, error in
                if resumed { return }
                if let error {
                    resumed = true
                    task?.cancel()
                    continuation.resume(throwing: AppleSpeechError.recognitionFailed(error.localizedDescription))
                    return
                }
                if let result, result.isFinal {
                    resumed = true
                    continuation.resume(returning: result.bestTranscription.formattedString)
                }
            }
        }
    }
}
