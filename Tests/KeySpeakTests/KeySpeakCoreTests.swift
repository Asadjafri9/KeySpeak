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
        settings.hotkeyMode = .toggleToTalk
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
}
