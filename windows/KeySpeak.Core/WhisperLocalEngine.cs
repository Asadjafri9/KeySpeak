using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace KeySpeak.Core;

public enum WhisperLocalErrorCode
{
    BinaryNotFound,
    ModelNotDownloaded,
    ProcessFailed
}

public sealed class WhisperLocalException : Exception
{
    public WhisperLocalErrorCode Code { get; }

    public WhisperLocalException(WhisperLocalErrorCode code, string message) : base(message)
    {
        Code = code;
    }
}

public sealed class WhisperLocalEngine : IDisposable
{
    private readonly SemaphoreSlim _turnLock = new(1, 1);
    private readonly object _serverLock = new();
    private readonly HttpClient _httpClient;

    private Process? _serverProcess;
    private IntPtr _jobHandle = IntPtr.Zero;
    private string? _serverModelPath;
    private int _serverPort;
    private Timer? _idleTimer;

    private static readonly TimeSpan IdleShutdownDelay = TimeSpan.FromSeconds(120);

    public WhisperLocalEngine()
    {
        _httpClient = new HttpClient
        {
            Timeout = TimeSpan.FromSeconds(120)
        };
    }

    public static string? ResolveCliBinary(string customPath, string binDirectory)
        => ResolveBinary(["whisper-cli.exe", "whisper-cpp.exe", "main.exe"], customPath, binDirectory);

    public static string? ResolveServerBinary(string customPath, string binDirectory)
        => ResolveBinary(["whisper-server.exe", "server.exe"], customPath, binDirectory);

    private static string? ResolveBinary(string[] fileNames, string customPath, string binDirectory)
    {
        var trimmedCustom = customPath?.Trim() ?? "";
        if (trimmedCustom.Length > 0)
        {
            if (File.Exists(trimmedCustom))
            {
                var customName = Path.GetFileName(trimmedCustom);
                if (fileNames.Any(n => string.Equals(n, customName, StringComparison.OrdinalIgnoreCase)))
                {
                    return trimmedCustom;
                }
                var siblingDir = Path.GetDirectoryName(trimmedCustom);
                if (!string.IsNullOrEmpty(siblingDir))
                {
                    foreach (var name in fileNames)
                    {
                        var sibling = Path.Combine(siblingDir, name);
                        if (File.Exists(sibling)) return sibling;
                    }
                }
            }
            else if (Directory.Exists(trimmedCustom))
            {
                foreach (var name in fileNames)
                {
                    var candidate = Path.Combine(trimmedCustom, name);
                    if (File.Exists(candidate)) return candidate;
                }
            }
        }

        var searchDirs = new List<string>
        {
            binDirectory,
            Path.Combine(AppContext.BaseDirectory, "bin"),
            AppContext.BaseDirectory
        };

        var pathEnv = Environment.GetEnvironmentVariable("PATH");
        if (!string.IsNullOrEmpty(pathEnv))
        {
            searchDirs.AddRange(pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries));
        }

        foreach (var dir in searchDirs.Where(d => !string.IsNullOrWhiteSpace(d)))
        {
            foreach (var name in fileNames)
            {
                try
                {
                    var full = Path.Combine(dir.Trim(), name);
                    if (File.Exists(full)) return full;
                }
                catch
                {
                    // Ignore invalid PATH segments
                }
            }
        }

        return null;
    }

    public void StopServer()
    {
        var (proc, job) = DetachServer();
        if (proc is not null)
        {
            try
            {
                if (!proc.HasExited) proc.Kill(entireProcessTree: true);
            }
            catch { }
            proc.Dispose();
        }
        if (job != IntPtr.Zero)
        {
            CloseHandle(job);
        }
    }

    private (Process? Proc, IntPtr Job) DetachServer()
    {
        lock (_serverLock)
        {
            _idleTimer?.Dispose();
            _idleTimer = null;
            var proc = _serverProcess;
            var job = _jobHandle;
            _serverProcess = null;
            _jobHandle = IntPtr.Zero;
            _serverModelPath = null;
            _serverPort = 0;
            return (proc, job);
        }
    }

    private async Task StopServerAndWaitAsync()
    {
        var (proc, job) = DetachServer();
        if (proc is not null)
        {
            try
            {
                if (!proc.HasExited)
                {
                    proc.Kill(entireProcessTree: true);
                    using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(2));
                    try { await proc.WaitForExitAsync(cts.Token); } catch { }
                }
            }
            catch { }
            proc.Dispose();
        }
        if (job != IntPtr.Zero)
        {
            CloseHandle(job);
        }
    }

    public async Task<string> TranscribeAsync(
        string audioPath,
        string modelPath,
        string modelDisplayName,
        string languageCode,
        string? prompt,
        string customBinaryPath,
        string binDirectory,
        CancellationToken cancellationToken = default)
    {
        if (!File.Exists(modelPath))
        {
            throw new WhisperLocalException(
                WhisperLocalErrorCode.ModelNotDownloaded,
                $"Model '{modelDisplayName}' is not downloaded yet. Open Settings to download it."
            );
        }

        await _turnLock.WaitAsync(cancellationToken);
        try
        {
            lock (_serverLock)
            {
                _idleTimer?.Dispose();
                _idleTimer = null;
            }

            var serverBin = ResolveServerBinary(customBinaryPath, binDirectory);
            if (!string.IsNullOrEmpty(serverBin))
            {
                try
                {
                    var text = await TranscribeViaServerAsync(
                        serverBin,
                        audioPath,
                        modelPath,
                        languageCode,
                        prompt,
                        cancellationToken
                    );
                    ScheduleIdleShutdown();
                    return text;
                }
                catch (OperationCanceledException)
                {
                    await StopServerAndWaitAsync();
                    throw;
                }
                catch
                {
                    await StopServerAndWaitAsync();
                }
            }

            var cliBin = ResolveCliBinary(customBinaryPath, binDirectory);
            if (string.IsNullOrEmpty(cliBin))
            {
                throw new WhisperLocalException(
                    WhisperLocalErrorCode.BinaryNotFound,
                    "whisper.cpp binary (whisper-server.exe / whisper-cli.exe) not found. Click 'Install whisper.cpp' in Settings."
                );
            }

            return await TranscribeViaCliAsync(cliBin, audioPath, modelPath, languageCode, prompt, cancellationToken);
        }
        finally
        {
            _turnLock.Release();
        }
    }

    private static (int BeamSize, int BestOf, int Threads) OptimalDecodingParameters()
    {
        var totalRamBytes = GC.GetGCMemoryInfo().TotalAvailableMemoryBytes;
        var isConstrained = totalRamBytes > 0 && totalRamBytes <= 9L * 1024 * 1024 * 1024;
        var cores = Environment.ProcessorCount;
        if (isConstrained)
        {
            return (2, 2, Math.Clamp(cores / 2, 2, 4));
        }
        return (5, 5, Math.Max(4, cores / 2));
    }

    private void ScheduleIdleShutdown()
    {
        lock (_serverLock)
        {
            _idleTimer?.Dispose();
            _idleTimer = new Timer(_ =>
            {
                if (_turnLock.CurrentCount > 0)
                {
                    StopServer();
                }
            }, null, IdleShutdownDelay, Timeout.InfiniteTimeSpan);
        }
    }

    private async Task<string> TranscribeViaCliAsync(
        string cliBin,
        string audioPath,
        string modelPath,
        string languageCode,
        string? prompt,
        CancellationToken cancellationToken)
    {
        var (beamSize, bestOf, threads) = OptimalDecodingParameters();
        var psi = new ProcessStartInfo
        {
            FileName = cliBin,
            WorkingDirectory = Path.GetDirectoryName(cliBin) ?? AppContext.BaseDirectory,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };

        psi.ArgumentList.Add("-m");
        psi.ArgumentList.Add(modelPath);
        psi.ArgumentList.Add("-f");
        psi.ArgumentList.Add(audioPath);
        psi.ArgumentList.Add("-l");
        psi.ArgumentList.Add(languageCode);
        psi.ArgumentList.Add("-nt");
        psi.ArgumentList.Add("-np");
        psi.ArgumentList.Add("-sns");
        psi.ArgumentList.Add("-bs");
        psi.ArgumentList.Add(beamSize.ToString());
        psi.ArgumentList.Add("-bo");
        psi.ArgumentList.Add(bestOf.ToString());
        psi.ArgumentList.Add("-t");
        psi.ArgumentList.Add(threads.ToString());

        if (!string.IsNullOrWhiteSpace(prompt))
        {
            psi.ArgumentList.Add("--prompt");
            psi.ArgumentList.Add(prompt);
        }

        using var proc = new Process { StartInfo = psi };
        try
        {
            proc.Start();
        }
        catch (Exception ex)
        {
            throw new WhisperLocalException(WhisperLocalErrorCode.ProcessFailed, $"Whisper failed to start: {ex.Message}");
        }

        var stdoutTask = proc.StandardOutput.ReadToEndAsync(cancellationToken);
        var stderrTask = proc.StandardError.ReadToEndAsync(cancellationToken);

        await proc.WaitForExitAsync(cancellationToken);
        await Task.WhenAll(stdoutTask, stderrTask);

        if (proc.ExitCode != 0)
        {
            var err = stderrTask.Result.Trim();
            throw new WhisperLocalException(
                WhisperLocalErrorCode.ProcessFailed,
                string.IsNullOrEmpty(err) ? $"Whisper exited with code {proc.ExitCode}" : err
            );
        }

        return stdoutTask.Result;
    }

    private async Task<string> TranscribeViaServerAsync(
        string serverBin,
        string audioPath,
        string modelPath,
        string languageCode,
        string? prompt,
        CancellationToken cancellationToken)
    {
        var port = await EnsureServerRunningAsync(serverBin, modelPath, cancellationToken);

        using var content = new MultipartFormDataContent();
        await using var audioStream = File.OpenRead(audioPath);
        var fileContent = new StreamContent(audioStream);
        fileContent.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
        content.Add(fileContent, "file", "audio.wav");
        content.Add(new StringContent("json"), "response_format");
        content.Add(new StringContent("0.0"), "temperature");
        content.Add(new StringContent(languageCode), "language");
        if (!string.IsNullOrWhiteSpace(prompt))
        {
            content.Add(new StringContent(prompt), "prompt");
        }

        using var response = await _httpClient.PostAsync($"http://127.0.0.1:{port}/inference", content, cancellationToken);
        if (!response.IsSuccessStatusCode)
        {
            throw new WhisperLocalException(
                WhisperLocalErrorCode.ProcessFailed,
                $"whisper-server returned HTTP {(int)response.StatusCode}"
            );
        }

        var body = await response.Content.ReadAsStringAsync(cancellationToken);
        try
        {
            using var doc = JsonDocument.Parse(body);
            if (doc.RootElement.TryGetProperty("text", out var textProp) && textProp.ValueKind == JsonValueKind.String)
            {
                return textProp.GetString() ?? "";
            }
        }
        catch { }

        return body;
    }

    private async Task<int> EnsureServerRunningAsync(string serverBin, string modelPath, CancellationToken cancellationToken)
    {
        int existingPort = 0;
        lock (_serverLock)
        {
            if (_serverProcess is { HasExited: false } &&
                string.Equals(_serverModelPath, modelPath, StringComparison.OrdinalIgnoreCase) &&
                _serverPort > 0)
            {
                existingPort = _serverPort;
            }
        }

        if (existingPort > 0 && await IsServerHealthyAsync(existingPort, cancellationToken))
        {
            return existingPort;
        }

        await StopServerAndWaitAsync();

        var port = FindAvailableLocalPort();
        var (beamSize, bestOf, threads) = OptimalDecodingParameters();

        var psi = new ProcessStartInfo
        {
            FileName = serverBin,
            WorkingDirectory = Path.GetDirectoryName(serverBin) ?? AppContext.BaseDirectory,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        psi.ArgumentList.Add("--host");
        psi.ArgumentList.Add("127.0.0.1");
        psi.ArgumentList.Add("--port");
        psi.ArgumentList.Add(port.ToString());
        psi.ArgumentList.Add("-m");
        psi.ArgumentList.Add(modelPath);
        psi.ArgumentList.Add("-bs");
        psi.ArgumentList.Add(beamSize.ToString());
        psi.ArgumentList.Add("-bo");
        psi.ArgumentList.Add(bestOf.ToString());
        psi.ArgumentList.Add("-sns");
        psi.ArgumentList.Add("-t");
        psi.ArgumentList.Add(threads.ToString());

        var proc = new Process { StartInfo = psi };
        proc.OutputDataReceived += (_, _) => { };
        proc.ErrorDataReceived += (_, _) => { };
        proc.Start();
        proc.BeginOutputReadLine();
        proc.BeginErrorReadLine();

        var jobHandle = AttachKillOnCloseJob(proc);
        lock (_serverLock)
        {
            _serverProcess = proc;
            _jobHandle = jobHandle;
            _serverModelPath = modelPath;
            _serverPort = port;
        }

        for (var i = 0; i < 125; i++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (proc.HasExited)
            {
                await StopServerAndWaitAsync();
                throw new WhisperLocalException(WhisperLocalErrorCode.ProcessFailed, "whisper-server exited unexpectedly.");
            }
            if (await IsServerHealthyAsync(port, cancellationToken))
            {
                return port;
            }
            await Task.Delay(200, cancellationToken);
        }

        await StopServerAndWaitAsync();
        throw new WhisperLocalException(WhisperLocalErrorCode.ProcessFailed, "Timed out waiting for whisper-server.");
    }

    private async Task<bool> IsServerHealthyAsync(int port, CancellationToken cancellationToken)
    {
        try
        {
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            cts.CancelAfter(500);
            using var resp = await _httpClient.GetAsync($"http://127.0.0.1:{port}/", cts.Token);
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static int FindAvailableLocalPort()
    {
        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        return ((IPEndPoint)listener.LocalEndpoint).Port;
    }

    private static IntPtr AttachKillOnCloseJob(Process proc)
    {
        if (!OperatingSystem.IsWindows()) return IntPtr.Zero;
        try
        {
            var job = CreateJobObject(IntPtr.Zero, null);
            if (job == IntPtr.Zero) return IntPtr.Zero;

            var info = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION
            {
                BasicLimitInformation = new JOBOBJECT_BASIC_LIMIT_INFORMATION
                {
                    LimitFlags = 0x2000 // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
                }
            };

            int length = Marshal.SizeOf<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>();
            IntPtr ptr = Marshal.AllocHGlobal(length);
            try
            {
                Marshal.StructureToPtr(info, ptr, false);
                if (!SetInformationJobObject(job, 9, ptr, (uint)length) ||
                    !AssignProcessToJobObject(job, proc.Handle))
                {
                    CloseHandle(job);
                    return IntPtr.Zero;
                }
            }
            finally
            {
                Marshal.FreeHGlobal(ptr);
            }
            return job;
        }
        catch
        {
            return IntPtr.Zero;
        }
    }

    public void Dispose()
    {
        StopServer();
        _httpClient.Dispose();
        _turnLock.Dispose();
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_BASIC_LIMIT_INFORMATION
    {
        public long PerProcessUserTimeLimit;
        public long PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass;
        public uint SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IO_COUNTERS
    {
        public ulong ReadOperationCount;
        public ulong WriteOperationCount;
        public ulong OtherOperationCount;
        public ulong ReadTransferCount;
        public ulong WriteTransferCount;
        public ulong OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
        public IO_COUNTERS IoInfo;
        public UIntPtr ProcessMemoryLimit;
        public UIntPtr JobMemoryLimit;
        public UIntPtr PeakProcessMemoryUsed;
        public UIntPtr PeakJobMemoryUsed;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateJobObject(IntPtr lpJobAttributes, string? lpName);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(IntPtr hJob, int infoClass, IntPtr lpJobObjectInfo, uint cbJobObjectInfoLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);
}
