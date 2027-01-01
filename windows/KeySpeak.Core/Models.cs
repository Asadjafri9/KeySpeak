using System.Text.Json;
using System.Text.Json.Serialization;

namespace KeySpeak.Core;

[JsonConverter(typeof(HotkeyModeJsonConverter))]
public enum HotkeyMode
{
    LongPressToToggle,
    HoldToTalk,
    ToggleToTalk
}

public static class HotkeyModeExtensions
{
    public static string ToWireValue(this HotkeyMode mode) => mode switch
    {
        HotkeyMode.LongPressToToggle => "long_press_toggle",
        HotkeyMode.HoldToTalk => "hold",
        HotkeyMode.ToggleToTalk => "toggle",
        _ => "long_press_toggle"
    };

    public static HotkeyMode FromWireValue(string? value) => value switch
    {
        "long_press_toggle" => HotkeyMode.LongPressToToggle,
        "hold" => HotkeyMode.HoldToTalk,
        "toggle" => HotkeyMode.ToggleToTalk,
        _ => HotkeyMode.LongPressToToggle
    };

    public static string DisplayName(this HotkeyMode mode) => mode switch
    {
        HotkeyMode.LongPressToToggle => "Hold to Lock",
        HotkeyMode.HoldToTalk => "Hold to Talk",
        HotkeyMode.ToggleToTalk => "Tap Toggle",
        _ => "Hold to Lock"
    };
}

public sealed class HotkeyModeJsonConverter : JsonConverter<HotkeyMode>
{
    public override HotkeyMode Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        => HotkeyModeExtensions.FromWireValue(reader.GetString());

    public override void Write(Utf8JsonWriter writer, HotkeyMode value, JsonSerializerOptions options)
        => writer.WriteStringValue(value.ToWireValue());
}

[JsonConverter(typeof(STTEngineKindJsonConverter))]
public enum STTEngineKind
{
    WhisperLocal,
    AppleSpeech
}

public static class STTEngineKindExtensions
{
    public static string ToWireValue(this STTEngineKind engine) => engine switch
    {
        STTEngineKind.WhisperLocal => "whisper_local",
        STTEngineKind.AppleSpeech => "apple_speech",
        _ => "whisper_local"
    };

    public static STTEngineKind FromWireValue(string? value) => value switch
    {
        "apple_speech" => STTEngineKind.AppleSpeech,
        _ => STTEngineKind.WhisperLocal
    };
}

public sealed class STTEngineKindJsonConverter : JsonConverter<STTEngineKind>
{
    public override STTEngineKind Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        => STTEngineKindExtensions.FromWireValue(reader.GetString());

    public override void Write(Utf8JsonWriter writer, STTEngineKind value, JsonSerializerOptions options)
        => writer.WriteStringValue(value.ToWireValue());
}

public sealed record WhisperModelPreset(
    string Id,
    string DisplayName,
    string FileName,
    string SizeDescription,
    string AccuracyNote,
    string DownloadURLString)
{
    public Uri DownloadUri => new(DownloadURLString);

    public static IReadOnlyList<WhisperModelPreset> AllPresets { get; } =
    [
        new(
            Id: "large-v3-turbo-q5_0",
            DisplayName: "Large v3 Turbo (Quantized)",
            FileName: "ggml-large-v3-turbo-q5_0.bin",
            SizeDescription: "~574 MB",
            AccuracyNote: "Recommended: very high accuracy & fast",
            DownloadURLString: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"
        ),
        new(
            Id: "large-v3-turbo",
            DisplayName: "Large v3 Turbo (Full)",
            FileName: "ggml-large-v3-turbo.bin",
            SizeDescription: "~1.62 GB",
            AccuracyNote: "Excellent accuracy and speed",
            DownloadURLString: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin"
        ),
        new(
            Id: "large-v3",
            DisplayName: "Large v3 (Maximum Accuracy)",
            FileName: "ggml-large-v3.bin",
            SizeDescription: "~3.10 GB",
            AccuracyNote: "Best possible accuracy for difficult accents & terms",
            DownloadURLString: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin"
        ),
        new(
            Id: "medium.en",
            DisplayName: "Medium (English)",
            FileName: "ggml-medium.en.bin",
            SizeDescription: "~1.53 GB",
            AccuracyNote: "Strong English-only model",
            DownloadURLString: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.en.bin"
        ),
        new(
            Id: "base.en",
            DisplayName: "Base (English Fast)",
            FileName: "ggml-base.en.bin",
            SizeDescription: "~148 MB",
            AccuracyNote: "Lightweight & ultra-fast",
            DownloadURLString: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin"
        )
    ];

    public static WhisperModelPreset PresetFor(string? id)
        => AllPresets.FirstOrDefault(p => p.Id == id) ?? AllPresets[0];
}

public sealed record HotkeyBinding
{
    public const ulong ModifierShift = 1UL << 0;
    public const ulong ModifierControl = 1UL << 1;
    public const ulong ModifierAlt = 1UL << 2;
    public const ulong ModifierWin = 1UL << 3;

    [JsonPropertyName("keyCode")]
    public ushort KeyCode { get; init; }

    [JsonPropertyName("modifierFlags")]
    public ulong ModifierFlags { get; init; }

    [JsonPropertyName("isModifierOnly")]
    public bool IsModifierOnly { get; init; }

    [JsonPropertyName("displayName")]
    public string DisplayName { get; init; } = "";

    [JsonConstructor]
    public HotkeyBinding(ushort keyCode, ulong modifierFlags, bool isModifierOnly, string displayName)
    {
        KeyCode = keyCode;
        ModifierFlags = modifierFlags;
        IsModifierOnly = isModifierOnly;
        DisplayName = displayName ?? "";
    }

    // Default: Right Alt (VK_RMENU = 0xA5), Windows counterpart to Right Option
    public static HotkeyBinding DefaultRightAlt { get; } = new(
        keyCode: 0xA5,
        modifierFlags: 0,
        isModifierOnly: true,
        displayName: "Right Alt"
    );

    public static IReadOnlyList<HotkeyBinding> Presets { get; } =
    [
        DefaultRightAlt,
        new(0xA3, 0, true, "Right Ctrl"),
        new(0x5C, 0, true, "Right Win"),
        new(0x74, 0, false, "F5"),
        new(0x20, ModifierAlt, false, "Alt + Space")
    ];
}

public sealed record ReplacementRule
{
    [JsonPropertyName("id")]
    public Guid Id { get; init; } = Guid.NewGuid();

    [JsonPropertyName("find")]
    public string Find { get; init; } = "";

    [JsonPropertyName("replaceWith")]
    public string ReplaceWith { get; init; } = "";

    [JsonPropertyName("caseSensitive")]
    public bool CaseSensitive { get; init; }

    public ReplacementRule() { }

    [JsonConstructor]
    public ReplacementRule(Guid? id, string find, string replaceWith, bool caseSensitive = false)
    {
        Id = id ?? Guid.NewGuid();
        Find = find ?? "";
        ReplaceWith = replaceWith ?? "";
        CaseSensitive = caseSensitive;
    }
}

public sealed record TranscriptEntry
{
    [JsonPropertyName("id")]
    public Guid Id { get; init; } = Guid.NewGuid();

    [JsonPropertyName("text")]
    public string Text { get; init; } = "";

    [JsonPropertyName("timestamp")]
    public DateTimeOffset Timestamp { get; init; } = DateTimeOffset.UtcNow;

    [JsonPropertyName("engineName")]
    public string EngineName { get; init; } = "";

    [JsonPropertyName("durationSeconds")]
    public double DurationSeconds { get; init; }

    public TranscriptEntry() { }

    [JsonConstructor]
    public TranscriptEntry(
        Guid? id,
        string text,
        DateTimeOffset? timestamp,
        string engineName,
        double durationSeconds)
    {
        Id = id ?? Guid.NewGuid();
        Text = text ?? "";
        Timestamp = timestamp ?? DateTimeOffset.UtcNow;
        EngineName = engineName ?? "";
        DurationSeconds = durationSeconds;
    }
}

public sealed record AppSettings
{
    [JsonPropertyName("hotkey")]
    public HotkeyBinding Hotkey { get; init; } = HotkeyBinding.DefaultRightAlt;

    [JsonPropertyName("hotkeyMode")]
    public HotkeyMode HotkeyMode { get; init; } = HotkeyMode.LongPressToToggle;

    [JsonPropertyName("holdLockDuration")]
    public double HoldLockDuration { get; init; } = 1.5;

    [JsonPropertyName("engine")]
    public STTEngineKind Engine { get; init; } = STTEngineKind.WhisperLocal;

    [JsonPropertyName("selectedModelId")]
    public string SelectedModelId { get; init; } = "large-v3-turbo-q5_0";

    [JsonPropertyName("languageCode")]
    public string LanguageCode { get; init; } = "en";

    [JsonPropertyName("autoPaste")]
    public bool AutoPaste { get; init; } = true;

    [JsonPropertyName("restoreClipboardAfterPaste")]
    public bool RestoreClipboardAfterPaste { get; init; }

    [JsonPropertyName("customVocabulary")]
    public string CustomVocabulary { get; init; } = "";

    [JsonPropertyName("replacementRules")]
    public List<ReplacementRule> ReplacementRules { get; init; } = [];

    [JsonPropertyName("playSoundEffects")]
    public bool PlaySoundEffects { get; init; } = true;

    [JsonPropertyName("customWhisperBinaryPath")]
    public string CustomWhisperBinaryPath { get; init; } = "";

    /// <summary>
    /// Ensures any null fields deserialized from partial/legacy JSON fall back cleanly to defaults.
    /// </summary>
    public AppSettings WithNormalizedDefaults() => this with
    {
        Hotkey = Hotkey ?? HotkeyBinding.DefaultRightAlt,
        HoldLockDuration = HoldLockDuration > 0 ? HoldLockDuration : 1.5,
        SelectedModelId = string.IsNullOrWhiteSpace(SelectedModelId) ? "large-v3-turbo-q5_0" : SelectedModelId,
        LanguageCode = string.IsNullOrWhiteSpace(LanguageCode) ? "en" : LanguageCode,
        CustomVocabulary = CustomVocabulary ?? "",
        ReplacementRules = ReplacementRules ?? [],
        CustomWhisperBinaryPath = CustomWhisperBinaryPath ?? ""
    };
}
