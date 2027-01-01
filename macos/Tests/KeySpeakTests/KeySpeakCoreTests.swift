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
}
