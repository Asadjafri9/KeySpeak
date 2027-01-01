using KeySpeak.Core;
using Xunit;

namespace KeySpeak.Tests;

public sealed class KeySpeakCoreTests
{
    [Fact]
    public void TextPostProcessorRemovesWhisperArtifactsAndAppliesRules()
    {
        var raw = "  [BLANK_AUDIO] hello   key speak   team (inaudible)  [MUSIC] ";
        var rules = new[]
        {
            new ReplacementRule(null, "key speak", "KeySpeak", caseSensitive: false)
        };

        var cleaned = TextPostProcessor.Clean(raw, rules);
        Assert.Equal("hello KeySpeak team", cleaned);
    }

    [Fact]
    public void BuildWhisperPromptHandlesEmptyAndNonEmptyVocabulary()
    {
        Assert.Null(TextPostProcessor.BuildWhisperPrompt("   \n "));
        Assert.Equal(
            "Vocabulary and proper spellings: KeySpeak, Asad, PostgreSQL.",
            TextPostProcessor.BuildWhisperPrompt("KeySpeak, Asad, PostgreSQL")
        );
    }

    [Fact]
    public void SettingsStoreRoundTrip()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"KeySpeakTests-{Guid.NewGuid():N}");
        try
        {
            var store = new SettingsStore(tempDir);
            var defaults = new AppSettings();
            Assert.Equal(HotkeyMode.LongPressToToggle, defaults.HotkeyMode);
            Assert.Equal(1.5, defaults.HoldLockDuration);

            var modified = defaults with
            {
                HotkeyMode = HotkeyMode.ToggleToTalk,
                HoldLockDuration = 2.0,
                LanguageCode = "auto",
                CustomVocabulary = "KeySpeak, Swift",
                ReplacementRules = [new ReplacementRule(null, "swift ui", "SwiftUI")]
            };

            store.SaveSettings(modified);
            var loaded = store.LoadSettings();
            Assert.Equal(modified.HotkeyMode, loaded.HotkeyMode);
            Assert.Equal(modified.HoldLockDuration, loaded.HoldLockDuration);
            Assert.Equal(modified.LanguageCode, loaded.LanguageCode);
            Assert.Equal(modified.CustomVocabulary, loaded.CustomVocabulary);
            Assert.Single(loaded.ReplacementRules);
            Assert.Equal("SwiftUI", loaded.ReplacementRules[0].ReplaceWith);

            var fixedTime = DateTimeOffset.FromUnixTimeSeconds(1_700_000_000);
            var entries = new[]
            {
                new TranscriptEntry(null, "Testing KeySpeak", fixedTime, "Whisper", 1.4)
            };
            store.SaveHistory(entries);
            var loadedHistory = store.LoadHistory();
            Assert.Single(loadedHistory);
            Assert.Equal("Testing KeySpeak", loadedHistory[0].Text);
        }
        finally
        {
            try { if (Directory.Exists(tempDir)) Directory.Delete(tempDir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void LegacyMacAppSettingsDecodingUsesDefaultsForNewFields()
    {
        const string legacyJson = """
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
        """;

        var tempDir = Path.Combine(Path.GetTempPath(), $"KeySpeakTests-{Guid.NewGuid():N}");
        try
        {
            var store = new SettingsStore(tempDir);
            File.WriteAllText(Path.Combine(tempDir, "settings.json"), legacyJson);
            var decoded = store.LoadSettings();

            Assert.Equal(HotkeyMode.HoldToTalk, decoded.HotkeyMode);
            Assert.Equal(1.5, decoded.HoldLockDuration);
            Assert.Equal("large-v3-turbo-q5_0", decoded.SelectedModelId);
        }
        finally
        {
            try { if (Directory.Exists(tempDir)) Directory.Delete(tempDir, recursive: true); } catch { }
        }
    }

    [Fact]
    public void HotkeyDescriptionFormatsModifiersAndKeys()
    {
        Assert.Equal("Right Alt", HotkeyManager.DescribeShortcut(0xA5, 0, true));
        Assert.Equal("Alt + Space", HotkeyManager.DescribeShortcut(0x20, HotkeyBinding.ModifierAlt, false));
        Assert.Equal("Ctrl + F5", HotkeyManager.DescribeShortcut(0x74, HotkeyBinding.ModifierControl, false));
    }

    [Fact]
    public async Task HotkeyManagerHoldToLockSupportsEarlyReleaseAndLockedContinue()
    {
        using var manager = new HotkeyManager(HotkeyBinding.DefaultRightAlt, HotkeyMode.LongPressToToggle, holdLockDuration: 0.25);
        var active = false;
        var starts = 0;
        var stops = 0;
        var locks = 0;

        manager.IsSessionActive = () => active;
        manager.OnPressStart += () => { active = true; starts++; };
        manager.OnReleaseStop += () => { active = false; stops++; };
        manager.OnHoldLocked += () => locks++;

        // 1. Short hold (< 0.25s) -> starts immediately and stops on release
        Assert.False(manager.ProcessKeyEvent(0xA5, isKeyDown: true, isKeyUp: false, 0));
        Assert.Equal(1, starts);
        Assert.True(active);

        Assert.False(manager.ProcessKeyEvent(0xA5, isKeyDown: false, isKeyUp: true, 0));
        Assert.Equal(1, stops);
        Assert.False(active);

        // 2. Long hold (>= 0.25s) -> locks hands-free; release keeps active; next press stops
        Assert.False(manager.ProcessKeyEvent(0xA5, isKeyDown: true, isKeyUp: false, 0));
        Assert.Equal(2, starts);
        await Task.Delay(350);
        Assert.Equal(1, locks);

        // Release after lock must NOT stop
        Assert.False(manager.ProcessKeyEvent(0xA5, isKeyDown: false, isKeyUp: true, 0));
        Assert.Equal(1, stops);
        Assert.True(active);

        // Next press stops and suppresses its own release
        Assert.False(manager.ProcessKeyEvent(0xA5, isKeyDown: true, isKeyUp: false, 0));
        Assert.Equal(2, stops);
        Assert.False(active);
        Assert.False(manager.ProcessKeyEvent(0xA5, isKeyDown: false, isKeyUp: true, 0));
        Assert.Equal(2, stops);
    }

    [Fact]
    public void WhisperBinaryResolutionPrefersCustomAndBinDir()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"KeySpeakBinTest-{Guid.NewGuid():N}");
        try
        {
            Directory.CreateDirectory(tempDir);
            var serverExe = Path.Combine(tempDir, "whisper-server.exe");
            File.WriteAllText(serverExe, "stub");

            var resolved = WhisperLocalEngine.ResolveServerBinary("", tempDir);
            Assert.Equal(serverExe, resolved);
        }
        finally
        {
            try { if (Directory.Exists(tempDir)) Directory.Delete(tempDir, recursive: true); } catch { }
        }
    }
}
