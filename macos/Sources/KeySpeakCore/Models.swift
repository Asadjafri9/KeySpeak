import Foundation

public enum HotkeyMode: String, Codable, CaseIterable, Identifiable {
    case longPressToToggle = "long_press_toggle"
    case holdToTalk = "hold"
    case toggleToTalk = "toggle"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .longPressToToggle: return "Hold to Lock"
        case .holdToTalk: return "Hold to Talk"
        case .toggleToTalk: return "Tap Toggle"
        }
    }
}

public enum STTEngineKind: String, Codable, CaseIterable, Identifiable {
    case whisperLocal = "whisper_local"
    case appleSpeech = "apple_speech"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .whisperLocal: return "Whisper Local (Highest Accuracy, Free)"
        case .appleSpeech: return "Apple Built-in Speech (Zero Download, Free)"
        }
    }
}

public struct WhisperModelPreset: Identifiable, Hashable, Codable {
    public let id: String
    public let displayName: String
    public let fileName: String
    public let sizeDescription: String
    public let accuracyNote: String
    public let downloadURLString: String

    public var downloadURL: URL {
        URL(string: downloadURLString)!
    }

    public static let allPresets: [WhisperModelPreset] = [
        WhisperModelPreset(
            id: "large-v3-turbo-q5_0",
            displayName: "Large v3 Turbo (Quantized)",
            fileName: "ggml-large-v3-turbo-q5_0.bin",
            sizeDescription: "~574 MB",
            accuracyNote: "Recommended: very high accuracy & fast on Apple Silicon",
            downloadURLString: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"
        ),
        WhisperModelPreset(
            id: "large-v3-turbo",
            displayName: "Large v3 Turbo (Full)",
            fileName: "ggml-large-v3-turbo.bin",
            sizeDescription: "~1.62 GB",
            accuracyNote: "Excellent accuracy and speed",
            downloadURLString: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin"
        ),
        WhisperModelPreset(
            id: "large-v3",
            displayName: "Large v3 (Maximum Accuracy)",
            fileName: "ggml-large-v3.bin",
            sizeDescription: "~3.10 GB",
            accuracyNote: "Best possible accuracy for difficult accents & terms",
            downloadURLString: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin"
        ),
        WhisperModelPreset(
            id: "medium.en",
            displayName: "Medium (English)",
            fileName: "ggml-medium.en.bin",
            sizeDescription: "~1.53 GB",
            accuracyNote: "Strong English-only model",
            downloadURLString: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.en.bin"
        ),
        WhisperModelPreset(
            id: "base.en",
            displayName: "Base (English Fast)",
            fileName: "ggml-base.en.bin",
            sizeDescription: "~148 MB",
            accuracyNote: "Lightweight & ultra-fast",
            downloadURLString: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin"
        )
    ]

    public static func preset(for id: String) -> WhisperModelPreset {
        allPresets.first { $0.id == id } ?? allPresets[0]
    }
}

public struct HotkeyBinding: Codable, Equatable {
    public var keyCode: UInt16
    public var modifierFlags: UInt64
    public var isModifierOnly: Bool
    public var displayName: String

    public init(keyCode: UInt16, modifierFlags: UInt64, isModifierOnly: Bool, displayName: String) {
        self.keyCode = keyCode
        self.modifierFlags = modifierFlags
        self.isModifierOnly = isModifierOnly
        self.displayName = displayName
    }

    // Default: Right Option key (keyCode 61), classic push-to-talk key on Mac
    public static let defaultRightOption = HotkeyBinding(
        keyCode: 61,
        modifierFlags: 0,
        isModifierOnly: true,
        displayName: "Right Option (⌥)"
    )

    public static let presets: [HotkeyBinding] = [
        .defaultRightOption,
        HotkeyBinding(keyCode: 54, modifierFlags: 0, isModifierOnly: true, displayName: "Right Command (⌘)"),
        HotkeyBinding(keyCode: 63, modifierFlags: 0, isModifierOnly: true, displayName: "Fn / Globe"),
        HotkeyBinding(keyCode: 96, modifierFlags: 0, isModifierOnly: false, displayName: "F5"),
        HotkeyBinding(
            keyCode: 49,
            modifierFlags: 1 << 19, // NX_ALTERNATEMASK / CGEventFlags.maskAlternate
            isModifierOnly: false,
            displayName: "Option + Space"
        )
    ]
}

public struct ReplacementRule: Codable, Identifiable, Equatable {
    public var id: UUID
    public var find: String
    public var replaceWith: String
    public var caseSensitive: Bool

    public init(id: UUID = UUID(), find: String, replaceWith: String, caseSensitive: Bool = false) {
        self.id = id
        self.find = find
        self.replaceWith = replaceWith
        self.caseSensitive = caseSensitive
    }
}

public struct TranscriptEntry: Codable, Identifiable, Equatable {
    public var id: UUID
    public var text: String
    public var timestamp: Date
    public var engineName: String
    public var durationSeconds: Double

    public init(
        id: UUID = UUID(),
        text: String,
        timestamp: Date = Date(),
        engineName: String,
        durationSeconds: Double
    ) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.engineName = engineName
        self.durationSeconds = durationSeconds
    }
}

public struct AppSettings: Codable, Equatable {
    public var hotkey: HotkeyBinding
    public var hotkeyMode: HotkeyMode
    public var holdLockDuration: TimeInterval
    public var engine: STTEngineKind
    public var selectedModelId: String
    public var languageCode: String
    public var autoPaste: Bool
    public var restoreClipboardAfterPaste: Bool
    public var customVocabulary: String
    public var replacementRules: [ReplacementRule]
    public var playSoundEffects: Bool
    public var customWhisperBinaryPath: String

    public init(
        hotkey: HotkeyBinding = .defaultRightOption,
        hotkeyMode: HotkeyMode = .longPressToToggle,
        holdLockDuration: TimeInterval = 1.5,
        engine: STTEngineKind = .whisperLocal,
        selectedModelId: String = "large-v3-turbo-q5_0",
        languageCode: String = "en",
        autoPaste: Bool = true,
        restoreClipboardAfterPaste: Bool = false,
        customVocabulary: String = "",
        replacementRules: [ReplacementRule] = [],
        playSoundEffects: Bool = true,
        customWhisperBinaryPath: String = ""
    ) {
        self.hotkey = hotkey
        self.hotkeyMode = hotkeyMode
        self.holdLockDuration = holdLockDuration
        self.engine = engine
        self.selectedModelId = selectedModelId
        self.languageCode = languageCode
        self.autoPaste = autoPaste
        self.restoreClipboardAfterPaste = restoreClipboardAfterPaste
        self.customVocabulary = customVocabulary
        self.replacementRules = replacementRules
        self.playSoundEffects = playSoundEffects
        self.customWhisperBinaryPath = customWhisperBinaryPath
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.hotkey = try container.decodeIfPresent(HotkeyBinding.self, forKey: .hotkey) ?? .defaultRightOption
        self.hotkeyMode = try container.decodeIfPresent(HotkeyMode.self, forKey: .hotkeyMode) ?? .longPressToToggle
        self.holdLockDuration = try container.decodeIfPresent(TimeInterval.self, forKey: .holdLockDuration) ?? 1.5
        self.engine = try container.decodeIfPresent(STTEngineKind.self, forKey: .engine) ?? .whisperLocal
        self.selectedModelId = try container.decodeIfPresent(String.self, forKey: .selectedModelId) ?? "large-v3-turbo-q5_0"
        self.languageCode = try container.decodeIfPresent(String.self, forKey: .languageCode) ?? "en"
        self.autoPaste = try container.decodeIfPresent(Bool.self, forKey: .autoPaste) ?? true
        self.restoreClipboardAfterPaste = try container.decodeIfPresent(Bool.self, forKey: .restoreClipboardAfterPaste) ?? false
        self.customVocabulary = try container.decodeIfPresent(String.self, forKey: .customVocabulary) ?? ""
        self.replacementRules = try container.decodeIfPresent([ReplacementRule].self, forKey: .replacementRules) ?? []
        self.playSoundEffects = try container.decodeIfPresent(Bool.self, forKey: .playSoundEffects) ?? true
        self.customWhisperBinaryPath = try container.decodeIfPresent(String.self, forKey: .customWhisperBinaryPath) ?? ""
    }
}
