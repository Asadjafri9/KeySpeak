using System.Collections.ObjectModel;
using System.Diagnostics;
using System.IO;
using System.Media;
using System.Windows;
using System.Windows.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using KeySpeak.Core;

namespace KeySpeak.App;

public sealed partial class AppCoordinator : ObservableObject, IDisposable
{
    private readonly SettingsStore _store = new();
    private readonly AudioRecorder _recorder = new();
    private readonly WhisperLocalEngine _whisperEngine = new();
    private readonly ModelDownloader _modelDownloader = new();
    private readonly WhisperBinaryInstaller _binaryInstaller = new();
    private readonly HotkeyManager _hotkeyManager;
    private readonly FloatingHudWindow _hudWindow;
    private readonly Dispatcher _dispatcher;

    private SettingsWindow? _settingsWindow;

    [ObservableProperty] private AppSettings _settings;
    [ObservableProperty] private bool _isRecording;
    [ObservableProperty] private bool _isTranscribing;
    [ObservableProperty] private bool _isCapturingHotkey;

    [ObservableProperty] private bool _microphoneAvailable;
    [ObservableProperty] private bool _whisperBinaryAvailable;
    [ObservableProperty] private string _detectedWhisperBinaryPath = "";
    [ObservableProperty] private bool _hotkeyHookActive;

    [ObservableProperty] private string? _downloadingModelId;
    [ObservableProperty] private double _downloadProgress;
    [ObservableProperty] private string? _downloadErrorMessage;

    [ObservableProperty] private bool _isInstallingBinary;
    [ObservableProperty] private double _binaryInstallProgress;
    [ObservableProperty] private string? _binaryInstallErrorMessage;

    public ObservableCollection<TranscriptEntry> History { get; } = [];

    public event Action? StateChanged;

    public string StatusBadge
    {
        get
        {
            if (IsRecording) return "Listening...";
            if (IsTranscribing) return "Transcribing...";
            return "Ready";
        }
    }

    public AppCoordinator()
    {
        _dispatcher = Dispatcher.CurrentDispatcher;
        _settings = _store.LoadSettings();
        foreach (var entry in _store.LoadHistory())
        {
            History.Add(entry);
        }

        _hudWindow = new FloatingHudWindow();
        _hotkeyManager = new HotkeyManager(
            _settings.Hotkey,
            _settings.HotkeyMode,
            _settings.HoldLockDuration
        );

        SetupCallbacks();
        RefreshPermissionsAndBinaries();
        HotkeyHookActive = _hotkeyManager.Start();
    }

    partial void OnIsRecordingChanged(bool value)
    {
        OnPropertyChanged(nameof(StatusBadge));
        StateChanged?.Invoke();
    }

    partial void OnIsTranscribingChanged(bool value)
    {
        OnPropertyChanged(nameof(StatusBadge));
        StateChanged?.Invoke();
    }

    public void OpenSettingsWindow()
    {
        if (_settingsWindow is null)
        {
            _settingsWindow = new SettingsWindow(this);
        }
        RefreshPermissionsAndBinaries();
        _settingsWindow.Show();
        if (_settingsWindow.WindowState == WindowState.Minimized)
        {
            _settingsWindow.WindowState = WindowState.Normal;
        }
        _settingsWindow.Activate();
    }

    public void Shutdown()
    {
        _hotkeyManager.Stop();
        _whisperEngine.StopServer();
        _hudWindow.Close();
        _settingsWindow?.ForceClose();
    }

    public bool IsModelDownloaded(WhisperModelPreset preset)
        => _store.IsModelDownloaded(preset);

    public void RefreshPermissionsAndBinaries()
    {
        MicrophoneAvailable = AudioRecorder.HasMicrophoneDevice();

        var server = WhisperLocalEngine.ResolveServerBinary(Settings.CustomWhisperBinaryPath, _store.BinDirectory);
        if (!string.IsNullOrEmpty(server))
        {
            WhisperBinaryAvailable = true;
            DetectedWhisperBinaryPath = server;
        }
        else
        {
            var cli = WhisperLocalEngine.ResolveCliBinary(Settings.CustomWhisperBinaryPath, _store.BinDirectory);
            if (!string.IsNullOrEmpty(cli))
            {
                WhisperBinaryAvailable = true;
                DetectedWhisperBinaryPath = cli;
            }
            else
            {
                WhisperBinaryAvailable = false;
                DetectedWhisperBinaryPath = "";
            }
        }
        StateChanged?.Invoke();
    }

    public static void OpenWindowsMicSettings()
    {
        try
        {
            Process.Start(new ProcessStartInfo("ms-settings:privacy-microphone") { UseShellExecute = true });
        }
        catch { }
    }

    private void SetupCallbacks()
    {
        _recorder.OnAudioLevel += level =>
        {
            _dispatcher.BeginInvoke(() => _hudWindow.UpdateAudioLevel(level));
        };

        _hotkeyManager.OnPressStart += StartRecording;
        _hotkeyManager.OnReleaseStop += StopRecordingAndTranscribe;
        _hotkeyManager.OnHoldLocked += MarkHandsFreeLocked;
        _hotkeyManager.OnToggle += ToggleManualRecording;
        _hotkeyManager.IsSessionActive = () => IsRecording;
        _hotkeyManager.OnCaptureCancelled += () =>
        {
            IsCapturingHotkey = false;
        };
    }

    public void ToggleManualRecording()
    {
        if (IsRecording)
        {
            StopRecordingAndTranscribe();
        }
        else if (!IsTranscribing)
        {
            StartRecording();
        }
    }

    public void StartRecording()
    {
        if (IsRecording || IsTranscribing || IsCapturingHotkey) return;

        try
        {
            _recorder.StartRecording();
            IsRecording = true;
            PlayCueSound(isStart: true);

            var secs = Settings.HoldLockDuration.ToString("0.#");
            var hint = Settings.HotkeyMode switch
            {
                HotkeyMode.LongPressToToggle => $"Release to transcribe, or hold {secs}s to lock hands-free",
                HotkeyMode.HoldToTalk => $"Release {Settings.Hotkey.DisplayName} to transcribe",
                HotkeyMode.ToggleToTalk => $"Press {Settings.Hotkey.DisplayName} to stop",
                _ => ""
            };
            _hudWindow.UpdateState(HudState.Recording, hint);
        }
        catch (Exception ex)
        {
            IsRecording = false;
            _hudWindow.UpdateState(HudState.Error, ex.Message);
        }
    }

    public void MarkHandsFreeLocked()
    {
        if (!IsRecording) return;
        PlayCueSound(isStart: true);
        _hudWindow.UpdateState(
            HudState.Recording,
            $"Hands-free locked — release key & speak, press {Settings.Hotkey.DisplayName} to stop"
        );
    }

    public async void StopRecordingAndTranscribe()
    {
        if (!IsRecording) return;
        IsRecording = false;

        (string FilePath, TimeSpan Duration) captured;
        try
        {
            captured = _recorder.StopRecording();
        }
        catch (Exception ex)
        {
            _hudWindow.UpdateState(HudState.Error, ex.Message);
            return;
        }

        PlayCueSound(isStart: false);
        IsTranscribing = true;
        _hudWindow.UpdateState(HudState.Transcribing);

        var activeSettings = Settings;
        var preset = WhisperModelPreset.PresetFor(activeSettings.SelectedModelId);
        var modelPath = _store.ModelFilePath(preset);

        try
        {
            var prompt = TextPostProcessor.BuildWhisperPrompt(activeSettings.CustomVocabulary);
            var rawText = await _whisperEngine.TranscribeAsync(
                captured.FilePath,
                modelPath,
                preset.DisplayName,
                activeSettings.LanguageCode,
                prompt,
                activeSettings.CustomWhisperBinaryPath,
                _store.BinDirectory
            );

            var cleaned = TextPostProcessor.Clean(rawText, activeSettings.ReplacementRules);
            IsTranscribing = false;

            if (string.IsNullOrWhiteSpace(cleaned))
            {
                _hudWindow.UpdateState(HudState.Error, "Didn't catch any words. Try speaking closer to the mic.");
                return;
            }

            var pasteResult = PasteService.DeliverText(
                cleaned,
                activeSettings.AutoPaste,
                activeSettings.RestoreClipboardAfterPaste
            );

            var entry = new TranscriptEntry(
                Guid.NewGuid(),
                cleaned,
                DateTimeOffset.UtcNow,
                $"Whisper ({preset.Id})",
                captured.Duration.TotalSeconds
            );
            History.Insert(0, entry);
            while (History.Count > 50)
            {
                History.RemoveAt(History.Count - 1);
            }
            _store.SaveHistory(History);
            StateChanged?.Invoke();

            _hudWindow.UpdateState(
                HudState.Done,
                pasteResult == PasteResult.PastedAndCopied ? cleaned : $"Copied: {cleaned}"
            );
        }
        catch (Exception ex)
        {
            IsTranscribing = false;
            _hudWindow.UpdateState(HudState.Error, ex.Message);
        }
        finally
        {
            try { if (File.Exists(captured.FilePath)) File.Delete(captured.FilePath); } catch { }
        }
    }

    public void CopyToClipboard(string text)
        => PasteService.TrySetClipboardText(text);

    // MARK: - Hotkey Capture

    public void StartHotkeyCapture()
    {
        if (!HotkeyHookActive)
        {
            HotkeyHookActive = _hotkeyManager.Start();
        }
        IsCapturingHotkey = true;
        _hotkeyManager.StartCapturingHotkey(newBinding =>
        {
            IsCapturingHotkey = false;
            UpdateHotkey(newBinding);
        });
    }

    public void CancelHotkeyCapture()
    {
        IsCapturingHotkey = false;
        _hotkeyManager.CancelCapturingHotkey();
    }

    // MARK: - Settings Updates

    public void UpdateHotkey(HotkeyBinding binding)
    {
        Settings = Settings with { Hotkey = binding };
        _hotkeyManager.Binding = binding;
        _store.SaveSettings(Settings);
        StateChanged?.Invoke();
    }

    public void UpdateHotkeyMode(HotkeyMode mode)
    {
        Settings = Settings with { HotkeyMode = mode };
        _hotkeyManager.Mode = mode;
        _store.SaveSettings(Settings);
        StateChanged?.Invoke();
    }

    public void UpdateHoldLockDuration(double duration)
    {
        Settings = Settings with { HoldLockDuration = duration };
        _hotkeyManager.HoldLockDuration = duration;
        _store.SaveSettings(Settings);
    }

    public void UpdateLanguage(string code)
    {
        Settings = Settings with { LanguageCode = code };
        _store.SaveSettings(Settings);
    }

    public void UpdateAutoPaste(bool enabled)
    {
        Settings = Settings with { AutoPaste = enabled };
        _store.SaveSettings(Settings);
    }

    public void UpdateRestoreClipboard(bool enabled)
    {
        Settings = Settings with { RestoreClipboardAfterPaste = enabled };
        _store.SaveSettings(Settings);
    }

    public void UpdateSoundEffects(bool enabled)
    {
        Settings = Settings with { PlaySoundEffects = enabled };
        _store.SaveSettings(Settings);
    }

    public void UpdateCustomVocabulary(string text)
    {
        Settings = Settings with { CustomVocabulary = text };
        _store.SaveSettings(Settings);
    }

    public void UpdateCustomBinaryPath(string path)
    {
        Settings = Settings with { CustomWhisperBinaryPath = path.Trim() };
        _store.SaveSettings(Settings);
        RefreshPermissionsAndBinaries();
    }

    public void AddReplacementRule(string find, string replaceWith)
    {
        var cleanFind = find.Trim();
        if (cleanFind.Length == 0) return;
        var updated = new List<ReplacementRule>(Settings.ReplacementRules)
        {
            new(Guid.NewGuid(), cleanFind, replaceWith, caseSensitive: false)
        };
        Settings = Settings with { ReplacementRules = updated };
        _store.SaveSettings(Settings);
    }

    public void RemoveReplacementRule(Guid id)
    {
        var updated = Settings.ReplacementRules.Where(r => r.Id != id).ToList();
        Settings = Settings with { ReplacementRules = updated };
        _store.SaveSettings(Settings);
    }

    public void SelectModel(string modelId)
    {
        Settings = Settings with { SelectedModelId = modelId };
        _store.SaveSettings(Settings);
    }

    public async Task DownloadModelAsync(WhisperModelPreset preset)
    {
        DownloadErrorMessage = null;
        DownloadingModelId = preset.Id;
        DownloadProgress = 0;

        var dest = _store.ModelFilePath(preset);
        var progress = new Progress<double>(p => DownloadProgress = p);

        try
        {
            await _modelDownloader.DownloadAsync(preset, dest, progress);
            SelectModel(preset.Id);
        }
        catch (Exception ex)
        {
            DownloadErrorMessage = ex.Message;
        }
        finally
        {
            DownloadingModelId = null;
        }
    }

    public async Task InstallWhisperBinariesAsync()
    {
        if (IsInstallingBinary) return;
        BinaryInstallErrorMessage = null;
        IsInstallingBinary = true;
        BinaryInstallProgress = 0;

        var progress = new Progress<double>(p => BinaryInstallProgress = p);
        try
        {
            _whisperEngine.StopServer();
            await _binaryInstaller.InstallLatestAsync(_store.BinDirectory, progress);
            RefreshPermissionsAndBinaries();
        }
        catch (Exception ex)
        {
            BinaryInstallErrorMessage = ex.Message;
        }
        finally
        {
            IsInstallingBinary = false;
        }
    }

    private void PlayCueSound(bool isStart)
    {
        if (!Settings.PlaySoundEffects) return;
        try
        {
            if (isStart) SystemSounds.Asterisk.Play();
            else SystemSounds.Beep.Play();
        }
        catch { }
    }

    public void Dispose()
    {
        _hotkeyManager.Dispose();
        _recorder.Dispose();
        _whisperEngine.Dispose();
        _modelDownloader.Dispose();
        _binaryInstaller.Dispose();
    }
}
