import Darwin
import Foundation

public enum WhisperLocalError: LocalizedError {
    case binaryNotFound
    case modelNotDownloaded(String)
    case processFailed(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "whisper.cpp binary (whisper-cli / whisper-server) not found. Run: brew install whisper-cpp"
        case .modelNotDownloaded(let name):
            return "Model '\(name)' is not downloaded yet. Open Settings to download it, or switch to Apple Built-in Speech."
        case .processFailed(let details):
            return "Whisper transcription failed: \(details)"
        }
    }
}

public final class WhisperLocalEngine {
    private let stateLock = NSLock()
    private var serverProcess: Process?
    private var serverModelPath: String?
    private var serverPort: Int = 0
    private var idleTimer: DispatchSourceTimer?
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private let idleShutdownSeconds: TimeInterval = 120

    public init() {
        setupMemoryPressureMonitor()
    }

    deinit {
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        stopServer()
    }

    public static func resolveCliBinary(customPath: String) -> String? {
        let candidates = [
            customPath.trimmingCharacters(in: .whitespacesAndNewlines),
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli",
            "/opt/homebrew/bin/whisper-cpp"
        ].filter { !$0.isEmpty }

        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public static func resolveServerBinary() -> String? {
        let candidates = [
            "/opt/homebrew/bin/whisper-server",
            "/usr/local/bin/whisper-server"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public func stopServer() {
        let proc = detachServerProcess()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    private func detachServerProcess() -> Process? {
        stateLock.withLock {
            idleTimer?.cancel()
            idleTimer = nil
            let p = serverProcess
            serverProcess = nil
            serverModelPath = nil
            serverPort = 0
            return p
        }
    }

    private func stopServerAndWait() async {
        guard let proc = detachServerProcess(), proc.isRunning else { return }
        proc.terminate()

        // Wait up to 2 seconds for Metal/RAM release before escalating or starting CLI
        for _ in 0..<40 {
            if !proc.isRunning { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        if proc.isRunning {
            Darwin.kill(proc.processIdentifier, SIGKILL)
            for _ in 0..<10 {
                if !proc.isRunning { return }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
    }

    public func transcribe(
        audioURL: URL,
        modelURL: URL,
        modelDisplayName: String,
        languageCode: String,
        prompt: String?,
        customBinaryPath: String
    ) async throws -> String {
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw WhisperLocalError.modelNotDownloaded(modelDisplayName)
        }

        await acquireTurn()
        defer { releaseTurn() }

        stateLock.withLock {
            idleTimer?.cancel()
            idleTimer = nil
        }

        // Prefer persistent whisper-server if available so the model stays warm in Metal memory,
        // but always stop the server before any CLI fallback so we never load two models at once.
        if let serverBin = Self.resolveServerBinary() {
            do {
                let text = try await transcribeViaServer(
                    serverBin: serverBin,
                    audioURL: audioURL,
                    modelURL: modelURL,
                    languageCode: languageCode,
                    prompt: prompt
                )
                scheduleIdleShutdown()
                return text
            } catch {
                await stopServerAndWait()
                if error is CancellationError {
                    throw error
                }
            }
        }

        guard let cliBin = Self.resolveCliBinary(customPath: customBinaryPath) else {
            throw WhisperLocalError.binaryNotFound
        }

        return try await transcribeViaCLI(
            cliBin: cliBin,
            audioURL: audioURL,
            modelURL: modelURL,
            languageCode: languageCode,
            prompt: prompt
        )
    }

    // MARK: - Turn Serialization

    private func acquireTurn() async {
        let shouldWait: Bool = stateLock.withLock {
            if !isBusy {
                isBusy = true
                return false
            }
            return true
        }
        if !shouldWait { return }

        await withCheckedContinuation { continuation in
            let resumeImmediately: Bool = stateLock.withLock {
                if !isBusy {
                    isBusy = true
                    return true
                }
                waiters.append(continuation)
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    private func releaseTurn() {
        let next: CheckedContinuation<Void, Never>? = stateLock.withLock {
            if waiters.isEmpty {
                isBusy = false
                return nil
            }
            return waiters.removeFirst()
        }
        next?.resume()
    }

    // MARK: - Resource Tuning & Lifecycle

    private static func optimalDecodingParameters() -> (beamSize: Int, bestOf: Int, threads: Int) {
        let totalRAMBytes = ProcessInfo.processInfo.physicalMemory
        let isConstrainedMemory = totalRAMBytes <= 9 * 1024 * 1024 * 1024 // <= ~8-9 GB Macs (e.g. 8 GB M1)
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let threads = max(2, min(4, cores / 2))
        if isConstrainedMemory {
            // Greedy / light best-of avoids GPU stalls & swap thrashing on 8 GB unified memory
            return (beamSize: 2, bestOf: 2, threads: threads)
        }
        return (beamSize: 5, bestOf: 5, threads: max(4, cores / 2))
    }

    private func setupMemoryPressureMonitor() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let canStop = self.stateLock.withLock { !self.isBusy && self.serverProcess != nil }
            if canStop {
                self.stopServer()
            }
        }
        source.resume()
        self.memoryPressureSource = source
    }

    private func scheduleIdleShutdown() {
        stateLock.withLock {
            idleTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + idleShutdownSeconds)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let canStop = self.stateLock.withLock { !self.isBusy }
                if canStop {
                    self.stopServer()
                }
            }
            timer.resume()
            idleTimer = timer
        }
    }

    // MARK: - CLI Transcription

    private func transcribeViaCLI(
        cliBin: String,
        audioURL: URL,
        modelURL: URL,
        languageCode: String,
        prompt: String?
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let tuning = Self.optimalDecodingParameters()
                let process = Process()
                process.executableURL = URL(fileURLWithPath: cliBin)

                var args = [
                    "-m", modelURL.path,
                    "-f", audioURL.path,
                    "-l", languageCode,
                    "-nt",           // no timestamps
                    "-np",           // no extra prints
                    "-sns",          // suppress non-speech tokens
                    "-bs", "\(tuning.beamSize)",
                    "-bo", "\(tuning.bestOf)",
                    "-t", "\(tuning.threads)"
                ]
                if let prompt, !prompt.isEmpty {
                    args.append(contentsOf: ["--prompt", prompt])
                }
                process.arguments = args

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: WhisperLocalError.processFailed(error.localizedDescription))
                    return
                }

                // Drain both pipes concurrently before waitUntilExit() so >64KB stderr/stdout cannot deadlock
                var stdoutData = Data()
                var stderrData = Data()
                let readGroup = DispatchGroup()

                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }

                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }

                process.waitUntilExit()
                readGroup.wait()

                let stdoutStr = String(data: stdoutData, encoding: .utf8) ?? ""
                let stderrStr = String(data: stderrData, encoding: .utf8) ?? ""

                if process.terminationStatus != 0 {
                    let msg = stderrStr.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: WhisperLocalError.processFailed(msg.isEmpty ? "exit \(process.terminationStatus)" : msg))
                    return
                }

                continuation.resume(returning: stdoutStr)
            }
        }
    }

    // MARK: - Server Transcription

    private func transcribeViaServer(
        serverBin: String,
        audioURL: URL,
        modelURL: URL,
        languageCode: String,
        prompt: String?
    ) async throws -> String {
        let port = try await ensureServerRunning(serverBin: serverBin, modelURL: modelURL)

        let url = URL(string: "http://127.0.0.1:\(port)/inference")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120

        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let audioData = try Data(contentsOf: audioURL)
        var body = Data()

        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n".data(using: .utf8)!)

        appendField("response_format", "json")
        appendField("temperature", "0.0")
        appendField("language", languageCode)
        if let prompt, !prompt.isEmpty {
            appendField("prompt", prompt)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw WhisperLocalError.processFailed("whisper-server returned HTTP error")
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            return text
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func ensureServerRunning(serverBin: String, modelURL: URL) async throws -> Int {
        let existing: (Process, Int)? = stateLock.withLock {
            if let proc = serverProcess, proc.isRunning, serverModelPath == modelURL.path, serverPort > 0 {
                return (proc, serverPort)
            }
            return nil
        }

        if let (_, port) = existing, await isServerHealthy(port: port) {
            return port
        }

        await stopServerAndWait()

        let port = Self.findAvailableLocalPort() ?? 48721
        let tuning = Self.optimalDecodingParameters()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: serverBin)
        proc.arguments = [
            "--host", "127.0.0.1",
            "--port", "\(port)",
            "-m", modelURL.path,
            "-bs", "\(tuning.beamSize)",
            "-bo", "\(tuning.bestOf)",
            "-sns",
            "-t", "\(tuning.threads)"
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        stateLock.withLock {
            self.serverProcess = proc
            self.serverModelPath = modelURL.path
            self.serverPort = port
        }

        // Wait up to 25 seconds for Metal model load
        for _ in 0..<125 {
            if Task.isCancelled {
                stopServer()
                throw CancellationError()
            }
            if !proc.isRunning {
                stopServer()
                throw WhisperLocalError.processFailed("whisper-server exited unexpectedly")
            }
            if await isServerHealthy(port: port) {
                return port
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        stopServer()
        throw WhisperLocalError.processFailed("Timed out waiting for whisper-server")
    }

    private func isServerHealthy(port: Int) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 0.5
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse) != nil
        } catch {
            return false
        }
    }

    private static func findAvailableLocalPort() -> Int? {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }

        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        guard nameResult == 0 else { return nil }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}
