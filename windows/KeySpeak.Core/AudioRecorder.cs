using NAudio.Wave;

namespace KeySpeak.Core;

public enum AudioRecorderErrorCode
{
    MicrophoneUnavailable,
    FailedToStart,
    RecordingTooShort,
    NoAudioCaptured
}

public sealed class AudioRecorderException : Exception
{
    public AudioRecorderErrorCode Code { get; }

    public AudioRecorderException(AudioRecorderErrorCode code, string message) : base(message)
    {
        Code = code;
    }
}

public sealed class AudioRecorder : IDisposable
{
    private readonly object _lock = new();
    private WaveInEvent? _waveIn;
    private WaveFileWriter? _writer;
    private ManualResetEventSlim? _stoppedEvent;
    private string? _currentFilePath;
    private DateTimeOffset? _startedAt;
    private long _lastMeterTickMs;

    public event Action<float>? OnAudioLevel;

    public static bool HasMicrophoneDevice()
    {
        try
        {
            return WaveInEvent.DeviceCount > 0;
        }
        catch
        {
            return false;
        }
    }

    public string StartRecording()
    {
        if (!HasMicrophoneDevice())
        {
            throw new AudioRecorderException(
                AudioRecorderErrorCode.MicrophoneUnavailable,
                "No active microphone detected. Connect a microphone and verify Windows Privacy > Microphone settings."
            );
        }

        lock (_lock)
        {
            CleanupLocked(deleteFile: true);

            var tempDir = Path.Combine(Path.GetTempPath(), "KeySpeakAudio");
            Directory.CreateDirectory(tempDir);
            var filePath = Path.Combine(tempDir, $"recording-{Guid.NewGuid():N}.wav");

            // 16 kHz, 16-bit, mono Linear PCM WAV — native input format for whisper.cpp
            var waveFormat = new WaveFormat(16_000, 16, 1);
            var waveIn = new WaveInEvent
            {
                WaveFormat = waveFormat,
                BufferMilliseconds = 50
            };
            var writer = new WaveFileWriter(filePath, waveFormat);
            var stoppedEvent = new ManualResetEventSlim(false);

            waveIn.DataAvailable += (_, args) =>
            {
                WaveFileWriter? activeWriter;
                lock (_lock)
                {
                    activeWriter = _writer;
                }
                if (activeWriter is null) return;

                activeWriter.Write(args.Buffer, 0, args.BytesRecorded);
                EmitLevelThrottled(args.Buffer, args.BytesRecorded);
            };

            waveIn.RecordingStopped += (_, _) =>
            {
                stoppedEvent.Set();
            };

            try
            {
                waveIn.StartRecording();
            }
            catch (Exception ex)
            {
                waveIn.Dispose();
                writer.Dispose();
                stoppedEvent.Dispose();
                try { if (File.Exists(filePath)) File.Delete(filePath); } catch { }
                throw new AudioRecorderException(
                    AudioRecorderErrorCode.FailedToStart,
                    $"Could not start recording: {ex.Message}"
                );
            }

            _waveIn = waveIn;
            _writer = writer;
            _stoppedEvent = stoppedEvent;
            _currentFilePath = filePath;
            _startedAt = DateTimeOffset.UtcNow;
            _lastMeterTickMs = 0;
            return filePath;
        }
    }

    public (string FilePath, TimeSpan Duration) StopRecording()
    {
        WaveInEvent? waveIn;
        WaveFileWriter? writer;
        ManualResetEventSlim? stoppedEvent;
        string? filePath;
        DateTimeOffset? startedAt;

        lock (_lock)
        {
            waveIn = _waveIn;
            writer = _writer;
            stoppedEvent = _stoppedEvent;
            filePath = _currentFilePath;
            startedAt = _startedAt;

            _waveIn = null;
            _writer = null;
            _stoppedEvent = null;
            _currentFilePath = null;
            _startedAt = null;
        }

        OnAudioLevel?.Invoke(0f);

        if (waveIn is null || writer is null || string.IsNullOrEmpty(filePath))
        {
            throw new AudioRecorderException(AudioRecorderErrorCode.NoAudioCaptured, "No audio file was recorded.");
        }

        var duration = DateTimeOffset.UtcNow - (startedAt ?? DateTimeOffset.UtcNow);

        try
        {
            waveIn.StopRecording();
            stoppedEvent?.Wait(TimeSpan.FromSeconds(1));
        }
        finally
        {
            waveIn.Dispose();
            writer.Dispose();
            stoppedEvent?.Dispose();
        }

        if (duration.TotalSeconds < 0.25)
        {
            try { if (File.Exists(filePath)) File.Delete(filePath); } catch { }
            throw new AudioRecorderException(
                AudioRecorderErrorCode.RecordingTooShort,
                "Recording was too short. Hold the key a little longer while speaking."
            );
        }

        if (!File.Exists(filePath))
        {
            throw new AudioRecorderException(AudioRecorderErrorCode.NoAudioCaptured, "No audio file was recorded.");
        }

        return (filePath, duration);
    }

    public void CancelRecording()
    {
        lock (_lock)
        {
            CleanupLocked(deleteFile: true);
        }
        OnAudioLevel?.Invoke(0f);
    }

    private void CleanupLocked(bool deleteFile)
    {
        try { _waveIn?.StopRecording(); } catch { }
        try { _stoppedEvent?.Wait(TimeSpan.FromMilliseconds(300)); } catch { }
        _waveIn?.Dispose();
        _writer?.Dispose();
        _stoppedEvent?.Dispose();

        if (deleteFile && !string.IsNullOrEmpty(_currentFilePath))
        {
            try { if (File.Exists(_currentFilePath)) File.Delete(_currentFilePath); } catch { }
        }

        _waveIn = null;
        _writer = null;
        _stoppedEvent = null;
        _currentFilePath = null;
        _startedAt = null;
    }

    private void EmitLevelThrottled(byte[] buffer, int bytesRecorded)
    {
        var now = Environment.TickCount64;
        if (now - _lastMeterTickMs < 60 || bytesRecorded < 2) return;
        _lastMeterTickMs = now;

        double sumSquares = 0;
        var sampleCount = bytesRecorded / 2;
        for (var i = 0; i + 1 < bytesRecorded; i += 2)
        {
            short sample = (short)(buffer[i] | (buffer[i + 1] << 8));
            double norm = sample / 32768.0;
            sumSquares += norm * norm;
        }

        if (sampleCount == 0) return;
        var rms = Math.Sqrt(sumSquares / sampleCount);
        var db = rms > 1e-6 ? 20.0 * Math.Log10(rms) : -160.0;
        const float minDb = -55.0f;
        var clamped = Math.Clamp((float)db, minDb, 0.0f);
        var normalized = (clamped - minDb) / -minDb;
        OnAudioLevel?.Invoke(normalized);
    }

    public void Dispose()
    {
        CancelRecording();
    }
}
