using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using KeySpeak.Core;
using Microsoft.Win32;

namespace KeySpeak.App;

public partial class SettingsWindow : Window
{
    private sealed record LanguageOption(string Code, string Name);

    private static readonly LanguageOption[] Languages =
    [
        new("en", "English"),
        new("auto", "Auto-Detect Language"),
        new("ur", "Urdu"),
        new("hi", "Hindi"),
        new("ar", "Arabic"),
        new("es", "Spanish"),
        new("fr", "French"),
        new("de", "German"),
        new("zh", "Chinese"),
        new("ja", "Japanese")
    ];

    private readonly AppCoordinator _coordinator;
    private bool _isBindingUI;
    private bool _forceClosing;

    public SettingsWindow(AppCoordinator coordinator)
    {
        InitializeComponent();
        _coordinator = coordinator;
        PresetsList.ItemsSource = HotkeyBinding.Presets;
        LanguageCombo.ItemsSource = Languages;

        _coordinator.PropertyChanged += OnCoordinatorPropertyChanged;
        _coordinator.History.CollectionChanged += (_, _) => Dispatcher.BeginInvoke(RefreshHistory);

        RefreshAll();
    }

    public void ForceClose()
    {
        _forceClosing = true;
        Close();
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        if (!_forceClosing)
        {
            e.Cancel = true;
            Hide();
            return;
        }
        base.OnClosing(e);
    }

    private void OnCoordinatorPropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        Dispatcher.BeginInvoke(() =>
        {
            switch (e.PropertyName)
            {
                case nameof(AppCoordinator.IsRecording):
                    UpdateTestButton();
                    break;
                case nameof(AppCoordinator.IsCapturingHotkey):
                    UpdateHotkeySection();
                    break;
                case nameof(AppCoordinator.MicrophoneAvailable):
                case nameof(AppCoordinator.WhisperBinaryAvailable):
                case nameof(AppCoordinator.DetectedWhisperBinaryPath):
                    UpdateSetupSection();
                    break;
                case nameof(AppCoordinator.DownloadingModelId):
                case nameof(AppCoordinator.DownloadProgress):
                case nameof(AppCoordinator.DownloadErrorMessage):
                    RefreshModels();
                    break;
                case nameof(AppCoordinator.IsInstallingBinary):
                case nameof(AppCoordinator.BinaryInstallProgress):
                case nameof(AppCoordinator.BinaryInstallErrorMessage):
                    UpdateBinaryInstallProgress();
                    break;
                case nameof(AppCoordinator.Settings):
                    RefreshAll();
                    break;
            }
        });
    }

    private void RefreshAll()
    {
        _isBindingUI = true;
        try
        {
            UpdateTestButton();
            UpdateSetupSection();
            UpdateBinaryInstallProgress();
            UpdateHotkeySection();

            var s = _coordinator.Settings;
            ModeHoldLockRadio.IsChecked = s.HotkeyMode == HotkeyMode.LongPressToToggle;
            ModeHoldTalkRadio.IsChecked = s.HotkeyMode == HotkeyMode.HoldToTalk;
            ModeTapToggleRadio.IsChecked = s.HotkeyMode == HotkeyMode.ToggleToTalk;

            Delay10Radio.IsChecked = Math.Abs(s.HoldLockDuration - 1.0) < 0.05;
            Delay15Radio.IsChecked = Math.Abs(s.HoldLockDuration - 1.5) < 0.05;
            Delay20Radio.IsChecked = Math.Abs(s.HoldLockDuration - 2.0) < 0.05;
            Delay30Radio.IsChecked = Math.Abs(s.HoldLockDuration - 3.0) < 0.05;
            HoldDelayPanel.Visibility = s.HotkeyMode == HotkeyMode.LongPressToToggle ? Visibility.Visible : Visibility.Collapsed;

            AutoPasteCheck.IsChecked = s.AutoPaste;
            RestoreClipboardCheck.IsChecked = s.RestoreClipboardAfterPaste;
            RestoreClipboardCheck.IsEnabled = s.AutoPaste;
            SoundEffectsCheck.IsChecked = s.PlaySoundEffects;

            LanguageCombo.SelectedValue = s.LanguageCode;
            if (VocabularyBox.Text != s.CustomVocabulary)
            {
                VocabularyBox.Text = s.CustomVocabulary;
            }
        }
        finally
        {
            _isBindingUI = false;
        }

        RefreshModels();
        RefreshRules();
        RefreshHistory();
    }

    private void UpdateTestButton()
    {
        TestMicButton.Content = _coordinator.IsRecording ? "Stop Recording" : "Test Microphone";
        TestMicButton.Background = new SolidColorBrush(_coordinator.IsRecording
            ? Color.FromRgb(220, 38, 38)
            : Color.FromRgb(37, 99, 235));
    }

    private void UpdateSetupSection()
    {
        MicStatusText.Text = _coordinator.MicrophoneAvailable
            ? "✓ Microphone detected and ready"
            : "⚠ No microphone detected — check Windows Mic Privacy settings";
        MicStatusText.Foreground = new SolidColorBrush(_coordinator.MicrophoneAvailable
            ? Color.FromRgb(22, 163, 74)
            : Color.FromRgb(217, 119, 6));

        WhisperStatusText.Text = _coordinator.WhisperBinaryAvailable
            ? $"✓ whisper.cpp ready ({_coordinator.DetectedWhisperBinaryPath})"
            : "✕ whisper.cpp not installed yet — click Install whisper.cpp";
        WhisperStatusText.Foreground = new SolidColorBrush(_coordinator.WhisperBinaryAvailable
            ? Color.FromRgb(22, 163, 74)
            : Color.FromRgb(220, 38, 38));
    }

    private void UpdateBinaryInstallProgress()
    {
        InstallWhisperButton.IsEnabled = !_coordinator.IsInstallingBinary;
        BinaryInstallProgressPanel.Visibility = _coordinator.IsInstallingBinary ? Visibility.Visible : Visibility.Collapsed;
        BinaryInstallProgressBar.Value = _coordinator.BinaryInstallProgress;
        BinaryInstallPercentText.Text = $"{(int)(_coordinator.BinaryInstallProgress * 100)}%";

        if (!string.IsNullOrWhiteSpace(_coordinator.BinaryInstallErrorMessage))
        {
            BinaryInstallErrorText.Text = _coordinator.BinaryInstallErrorMessage;
            BinaryInstallErrorText.Visibility = Visibility.Visible;
        }
        else
        {
            BinaryInstallErrorText.Visibility = Visibility.Collapsed;
        }
    }

    private void UpdateHotkeySection()
    {
        ActiveHotkeyText.Text = _coordinator.IsCapturingHotkey
            ? "Press any key or shortcut now... (Esc to cancel)"
            : _coordinator.Settings.Hotkey.DisplayName;
        CaptureHotkeyButton.Content = _coordinator.IsCapturingHotkey ? "Cancel" : "Set Custom Key";

        var keyName = _coordinator.Settings.Hotkey.DisplayName;
        var secs = _coordinator.Settings.HoldLockDuration.ToString("0.#");
        ModeHelpText.Text = _coordinator.Settings.HotkeyMode switch
        {
            HotkeyMode.LongPressToToggle =>
                $"Press {keyName} to start listening immediately. Release early to transcribe right away, or keep holding for {secs}s to lock hands-free and keep listening until you press again.",
            HotkeyMode.HoldToTalk =>
                $"Hold {keyName} while speaking and release to transcribe.",
            HotkeyMode.ToggleToTalk =>
                $"Press {keyName} once to start listening, and press again to stop.",
            _ => ""
        };
    }

    private void RefreshModels()
    {
        ModelsContainer.Children.Clear();
        foreach (var preset in WhisperModelPreset.AllPresets)
        {
            var isSelected = _coordinator.Settings.SelectedModelId == preset.Id;
            var downloaded = _coordinator.IsModelDownloaded(preset);
            var isDownloading = _coordinator.DownloadingModelId == preset.Id;

            var row = new DockPanel { Margin = new Thickness(0, 4, 0, 4) };

            if (isDownloading)
            {
                var progPanel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                progPanel.Children.Add(new ProgressViewStub(_coordinator.DownloadProgress));
                progPanel.Children.Add(new TextBlock
                {
                    Text = $" {(int)(_coordinator.DownloadProgress * 100)}%",
                    FontSize = 12,
                    VerticalAlignment = VerticalAlignment.Center
                });
                DockPanel.SetDock(progPanel, Dock.Right);
                row.Children.Add(progPanel);
            }
            else if (downloaded)
            {
                var label = new TextBlock
                {
                    Text = "Downloaded",
                    Foreground = new SolidColorBrush(Color.FromRgb(22, 163, 74)),
                    FontSize = 12,
                    VerticalAlignment = VerticalAlignment.Center
                };
                DockPanel.SetDock(label, Dock.Right);
                row.Children.Add(label);
            }
            else
            {
                var dlBtn = new Button { Content = "Download", Padding = new Thickness(10, 3, 10, 3), VerticalAlignment = VerticalAlignment.Center };
                dlBtn.Click += async (_, _) => await _coordinator.DownloadModelAsync(preset);
                DockPanel.SetDock(dlBtn, Dock.Right);
                row.Children.Add(dlBtn);
            }

            var radio = new RadioButton
            {
                GroupName = "WhisperModel",
                IsChecked = isSelected,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 8, 0)
            };
            radio.Checked += (_, _) => _coordinator.SelectModel(preset.Id);
            DockPanel.SetDock(radio, Dock.Left);
            row.Children.Add(radio);

            var info = new StackPanel();
            info.Children.Add(new TextBlock
            {
                Text = $"{preset.DisplayName}  ({preset.SizeDescription})",
                FontWeight = isSelected ? FontWeights.SemiBold : FontWeights.Normal,
                FontSize = 13
            });
            info.Children.Add(new TextBlock
            {
                Text = preset.AccuracyNote,
                FontSize = 11,
                Foreground = new SolidColorBrush(Color.FromRgb(107, 114, 128))
            });
            row.Children.Add(info);

            ModelsContainer.Children.Add(row);
        }

        if (!string.IsNullOrWhiteSpace(_coordinator.DownloadErrorMessage))
        {
            ModelErrorText.Text = _coordinator.DownloadErrorMessage;
            ModelErrorText.Visibility = Visibility.Visible;
        }
        else
        {
            ModelErrorText.Visibility = Visibility.Collapsed;
        }
    }

    private sealed class ProgressViewStub : ProgressBar
    {
        public ProgressViewStub(double value)
        {
            Width = 90;
            Height = 10;
            Minimum = 0;
            Maximum = 1;
            Value = value;
        }
    }

    private void RefreshRules()
    {
        RulesContainer.Children.Clear();
        foreach (var rule in _coordinator.Settings.ReplacementRules)
        {
            var row = new DockPanel { Margin = new Thickness(0, 2, 0, 2) };
            var delBtn = new Button { Content = "Remove", Padding = new Thickness(8, 2, 8, 2), FontSize = 11 };
            var ruleId = rule.Id;
            delBtn.Click += (_, _) =>
            {
                _coordinator.RemoveReplacementRule(ruleId);
                RefreshRules();
            };
            DockPanel.SetDock(delBtn, Dock.Right);
            row.Children.Add(delBtn);

            row.Children.Add(new TextBlock
            {
                Text = $"\"{rule.Find}\" → \"{rule.ReplaceWith}\"",
                FontSize = 12,
                VerticalAlignment = VerticalAlignment.Center
            });
            RulesContainer.Children.Add(row);
        }
    }

    private void RefreshHistory()
    {
        HistoryContainer.Children.Clear();
        if (_coordinator.History.Count == 0)
        {
            HistoryContainer.Children.Add(new TextBlock
            {
                Text = "No recordings yet. Press your hotkey and speak!",
                FontSize = 12,
                Foreground = new SolidColorBrush(Color.FromRgb(107, 114, 128))
            });
            return;
        }

        foreach (var entry in _coordinator.History.Take(10))
        {
            var row = new DockPanel { Margin = new Thickness(0, 4, 0, 4) };
            var copyBtn = new Button { Content = "Copy", Padding = new Thickness(10, 2, 10, 2), VerticalAlignment = VerticalAlignment.Top };
            var text = entry.Text;
            copyBtn.Click += (_, _) => _coordinator.CopyToClipboard(text);
            DockPanel.SetDock(copyBtn, Dock.Right);
            row.Children.Add(copyBtn);

            var details = new StackPanel { Margin = new Thickness(0, 0, 8, 0) };
            details.Children.Add(new TextBlock { Text = entry.Text, TextWrapping = TextWrapping.Wrap, FontSize = 13 });
            details.Children.Add(new TextBlock
            {
                Text = $"{entry.EngineName} • {entry.DurationSeconds:0.1}s",
                FontSize = 11,
                Foreground = new SolidColorBrush(Color.FromRgb(107, 114, 128))
            });
            row.Children.Add(details);

            HistoryContainer.Children.Add(row);
            HistoryContainer.Children.Add(new Separator { Margin = new Thickness(0, 4, 0, 0) });
        }
    }

    private void OnToggleTestMicClick(object sender, RoutedEventArgs e)
        => _coordinator.ToggleManualRecording();

    private void OnOpenMicSettingsClick(object sender, RoutedEventArgs e)
        => AppCoordinator.OpenWindowsMicSettings();

    private async void OnInstallWhisperClick(object sender, RoutedEventArgs e)
        => await _coordinator.InstallWhisperBinariesAsync();

    private void OnBrowseBinaryClick(object sender, RoutedEventArgs e)
    {
        var dialog = new OpenFileDialog
        {
            Title = "Select whisper-server.exe or whisper-cli.exe",
            Filter = "Whisper Executables (*.exe)|*.exe|All Files (*.*)|*.*"
        };
        if (dialog.ShowDialog() == true)
        {
            _coordinator.UpdateCustomBinaryPath(dialog.FileName);
        }
    }

    private void OnRefreshClick(object sender, RoutedEventArgs e)
        => _coordinator.RefreshPermissionsAndBinaries();

    private void OnCaptureHotkeyClick(object sender, RoutedEventArgs e)
    {
        if (_coordinator.IsCapturingHotkey) _coordinator.CancelHotkeyCapture();
        else _coordinator.StartHotkeyCapture();
    }

    private void OnPresetClick(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: HotkeyBinding preset })
        {
            _coordinator.UpdateHotkey(preset);
        }
    }

    private void OnModeChanged(object sender, RoutedEventArgs e)
    {
        if (_isBindingUI) return;
        if (ModeHoldLockRadio.IsChecked == true) _coordinator.UpdateHotkeyMode(HotkeyMode.LongPressToToggle);
        else if (ModeHoldTalkRadio.IsChecked == true) _coordinator.UpdateHotkeyMode(HotkeyMode.HoldToTalk);
        else if (ModeTapToggleRadio.IsChecked == true) _coordinator.UpdateHotkeyMode(HotkeyMode.ToggleToTalk);
    }

    private void OnDelayChanged(object sender, RoutedEventArgs e)
    {
        if (_isBindingUI) return;
        if (Delay10Radio.IsChecked == true) _coordinator.UpdateHoldLockDuration(1.0);
        else if (Delay15Radio.IsChecked == true) _coordinator.UpdateHoldLockDuration(1.5);
        else if (Delay20Radio.IsChecked == true) _coordinator.UpdateHoldLockDuration(2.0);
        else if (Delay30Radio.IsChecked == true) _coordinator.UpdateHoldLockDuration(3.0);
    }

    private void OnBehaviorChanged(object sender, RoutedEventArgs e)
    {
        if (_isBindingUI) return;
        _coordinator.UpdateAutoPaste(AutoPasteCheck.IsChecked == true);
        _coordinator.UpdateRestoreClipboard(RestoreClipboardCheck.IsChecked == true);
        _coordinator.UpdateSoundEffects(SoundEffectsCheck.IsChecked == true);
    }

    private void OnLanguageChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_isBindingUI) return;
        if (LanguageCombo.SelectedValue is string code)
        {
            _coordinator.UpdateLanguage(code);
        }
    }

    private void OnVocabularyChanged(object sender, TextChangedEventArgs e)
    {
        if (_isBindingUI) return;
        _coordinator.UpdateCustomVocabulary(VocabularyBox.Text);
    }

    private void OnAddRuleClick(object sender, RoutedEventArgs e)
    {
        _coordinator.AddReplacementRule(NewRuleFindBox.Text, NewRuleReplaceBox.Text);
        NewRuleFindBox.Text = "";
        NewRuleReplaceBox.Text = "";
        RefreshRules();
    }
}
