import XCTest
@testable import KeySpeakCore

final class KeySpeakCoreTests: XCTestCase {
    func testTextPostProcessorRemovesWhisperArtifactsAndAppliesRules() {
        let raw = "  [BLANK_AUDIO] hello   key speak   team (inaudible)  [MUSIC] "
        let rules = [
            ReplacementRule(find: "key speak", replaceWith: "KeySpeak", caseSensitive: false)
        ]

        let cleaned = TextPostProcessor.clean(raw, replacementRules: rules)
        XCTAssertEqual(cleaned, "hello KeySpeak team")
    }

    func testBuildWhisperPromptHandlesEmptyAndNonEmptyVocabulary() {
        XCTAssertNil(TextPostProcessor.buildWhisperPrompt(from: "   \n "))
        XCTAssertEqual(
            TextPostProcessor.buildWhisperPrompt(from: "KeySpeak, Asad, PostgreSQL"),
            "Vocabulary and proper spellings: KeySpeak, Asad, PostgreSQL."
        )
    }

    func testSettingsStoreRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeySpeakTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SettingsStore(baseDirectory: tempDir)
        var settings = AppSettings()
        XCTAssertEqual(settings.hotkeyMode, .longPressToToggle)
        XCTAssertEqual(settings.holdLockDuration, 1.5)

        settings.hotkeyMode = .toggleToTalk
        settings.holdLockDuration = 2.0
        settings.languageCode = "auto"
        settings.customVocabulary = "KeySpeak, Swift"
        settings.replacementRules = [ReplacementRule(find: "swift ui", replaceWith: "SwiftUI")]

        store.saveSettings(settings)
        let loaded = store.loadSettings()
        XCTAssertEqual(loaded, settings)

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = [
            TranscriptEntry(text: "Testing KeySpeak", timestamp: fixedDate, engineName: "Whisper", durationSeconds: 1.4)
        ]
        store.saveHistory(entries)
        XCTAssertEqual(store.loadHistory(), entries)
    }

    func testLegacyAppSettingsDecodingUsesDefaultsForNewFields() throws {
        let legacyJSON = """
        {
          "hotkey": {
            "keyCode": 61,
            "modifierFlags": 0,
            "isModifierOnly": true,
            "displayName": "Right Option (⌥)"
          },
          "hotkeyMode": "hold",
          "engine": "whisper_local",
          "selectedModelId": "large-v3-turbo-q5_0",
          "languageCode": "en",
          "autoPaste": true,
          "restoreClipboardAfterPaste": false,
          "customVocabulary": "",
          "replacementRules": [],
          "playSoundEffects": true,
          "customWhisperBinaryPath": ""
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.hotkeyMode, .holdToTalk)
        XCTAssertEqual(decoded.holdLockDuration, 1.5)
    }

    func testHotkeyDescription() {
        XCTAssertEqual(
            HotkeyManager.describeShortcut(keyCode: 61, modifierFlags: 0, isModifierOnly: true),
            "Right Option (⌥)"
        )
        XCTAssertEqual(
            HotkeyManager.describeShortcut(
                keyCode: 49,
                modifierFlags: CGEventFlags.maskAlternate.rawValue,
                isModifierOnly: false
            ),
            "Option + Space"
        )
    }

    func testModifierKeyDownSideSpecificAndFallback() {
        let rightAltBit: UInt64 = 0x0000_0040
        let leftAltBit: UInt64 = 0x0000_0020
        let genericAlt = CGEventFlags.maskAlternate.rawValue

        // Right Option pressed alone
        XCTAssertTrue(HotkeyManager.isModifierKeyDown(keyCode: 61, flags: CGEventFlags(rawValue: rightAltBit | genericAlt)))
        // Right Option released while Left Option is still held -> must report false for Right Option
        XCTAssertFalse(HotkeyManager.isModifierKeyDown(keyCode: 61, flags: CGEventFlags(rawValue: leftAltBit | genericAlt)))
        // Left Option is true in that state
        XCTAssertTrue(HotkeyManager.isModifierKeyDown(keyCode: 58, flags: CGEventFlags(rawValue: leftAltBit | genericAlt)))
        // Virtual keyboard setting only generic maskAlternate (no side bits) falls back cleanly
        XCTAssertTrue(HotkeyManager.isModifierKeyDown(keyCode: 61, flags: CGEventFlags(rawValue: genericAlt)))
        // Released completely
        XCTAssertFalse(HotkeyManager.isModifierKeyDown(keyCode: 61, flags: CGEventFlags(rawValue: 0)))
    }

    func testSilenceHallucinationDetection() {
        XCTAssertTrue(TextPostProcessor.isLikelySilenceHallucination("Thank you."))
        XCTAssertTrue(TextPostProcessor.isLikelySilenceHallucination("Thank you.\nThank you."))
        XCTAssertTrue(TextPostProcessor.isLikelySilenceHallucination("Thank you. Thanks for watching!"))
        XCTAssertFalse(TextPostProcessor.isLikelySilenceHallucination("Thank you, Asad"))
        XCTAssertFalse(TextPostProcessor.isLikelySilenceHallucination("Please send that email"))
    }

    func testAnalyzePCM16WAVDetectsSilenceAndSignal() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeySpeakAudioTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let silentURL = tempDir.appendingPathComponent("silent.wav")
        try writeTestPCM16WAV(to: silentURL, samples: [Int16](repeating: 0, count: 1600), includeFillerChunk: true)
        let silentMetrics = try XCTUnwrap(AudioRecorder.analyzePCM16WAV(at: silentURL))
        XCTAssertEqual(silentMetrics.sampleCount, 1600)
        XCTAssertEqual(silentMetrics.peakAmplitude, 0)
        XCTAssertTrue(silentMetrics.isDeadSignal)
        XCTAssertTrue(silentMetrics.isLowSpeechEnergy)

        let speechSamples = (0..<1600).map { i -> Int16 in
            Int16(sin(Double(i) * 0.2) * 8000.0)
        }
        let speechURL = tempDir.appendingPathComponent("speech.wav")
        try writeTestPCM16WAV(to: speechURL, samples: speechSamples, includeFillerChunk: false)
        let speechMetrics = try XCTUnwrap(AudioRecorder.analyzePCM16WAV(at: speechURL))
        XCTAssertEqual(speechMetrics.sampleCount, 1600)
        XCTAssertFalse(speechMetrics.isDeadSignal)
        XCTAssertFalse(speechMetrics.isLowSpeechEnergy)
        XCTAssertGreaterThan(speechMetrics.peakAmplitude, 0.2)
    }

    private func writeTestPCM16WAV(to url: URL, samples: [Int16], includeFillerChunk: Bool) throws {
        var data = Data()
        func appendASCII(_ str: String) {
            data.append(contentsOf: str.utf8)
        }
        func appendUInt32(_ val: UInt32) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ val: UInt16) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        let pcmByteCount = UInt32(samples.count * 2)
        let fillerPayload = Data(repeating: 0, count: includeFillerChunk ? 16 : 0)
        let fillerTotal = includeFillerChunk ? UInt32(8 + fillerPayload.count) : 0
        let riffSize = UInt32(4 + 24 + fillerTotal + 8) + pcmByteCount

        appendASCII("RIFF")
        appendUInt32(riffSize)
        appendASCII("WAVE")

        appendASCII("fmt ")
        appendUInt32(16)
        appendUInt16(1) // PCM
        appendUInt16(1) // Mono
        appendUInt32(16000)
        appendUInt32(32000)
        appendUInt16(2)
        appendUInt16(16)

        if includeFillerChunk {
            appendASCII("FLLR")
            appendUInt32(UInt32(fillerPayload.count))
            data.append(fillerPayload)
        }

        appendASCII("data")
        appendUInt32(pcmByteCount)
        for sample in samples {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        try data.write(to: url)
    }
}
