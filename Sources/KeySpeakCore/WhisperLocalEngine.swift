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
    private var serverProcess: Process?
    private var serverModelPath: String?
    private var serverPort: Int = 48721

    public init() {}

    deinit {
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
        if let proc = serverProcess, proc.isRunning {
            proc.terminate()
        }
        serverProcess = nil
        serverModelPath = nil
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

        // Prefer persistent whisper-server if available so the model stays warm in Metal memory
        if let serverBin = Self.resolveServerBinary() {
            if let text = try? await transcribeViaServer(
                serverBin: serverBin,
                audioURL: audioURL,
                modelURL: modelURL,
                languageCode: languageCode,
                prompt: prompt
            ) {
                return text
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

    private func transcribeViaCLI(
        cliBin: String,
        audioURL: URL,
        modelURL: URL,
        languageCode: String,
        prompt: String?
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: cliBin)

                var args = [
                    "-m", modelURL.path,
                    "-f", audioURL.path,
                    "-l", languageCode,
                    "-nt",           // no timestamps
                    "-np",           // no extra prints
                    "-sns",          // suppress non-speech tokens
                    "-bs", "5",      // beam search for higher accuracy
                    "-bo", "5",
                    "-t", "\(max(4, ProcessInfo.processInfo.activeProcessorCount / 2))"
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
                    process.waitUntilExit()
                } catch {
                    continuation.resume(throwing: WhisperLocalError.processFailed(error.localizedDescription))
                    return
                }

                let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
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

    private func transcribeViaServer(
        serverBin: String,
        audioURL: URL,
        modelURL: URL,
        languageCode: String,
        prompt: String?
    ) async throws -> String {
        try await ensureServerRunning(serverBin: serverBin, modelURL: modelURL)

        let url = URL(string: "http://127.0.0.1:\(serverPort)/inference")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45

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

    private func ensureServerRunning(serverBin: String, modelURL: URL) async throws {
        if let proc = serverProcess, proc.isRunning, serverModelPath == modelURL.path {
            if await isServerHealthy() {
                return
            }
        }

        stopServer()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: serverBin)
        proc.arguments = [
            "--host", "127.0.0.1",
            "--port", "\(serverPort)",
            "-m", modelURL.path,
            "-bs", "5",
            "-bo", "5",
            "-sns",
            "-t", "\(max(4, ProcessInfo.processInfo.activeProcessorCount / 2))"
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        self.serverProcess = proc
        self.serverModelPath = modelURL.path

        // Wait up to 20 seconds for Metal model load
        for _ in 0..<100 {
            if !proc.isRunning {
                throw WhisperLocalError.processFailed("whisper-server exited unexpectedly")
            }
            if await isServerHealthy() {
                return
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        stopServer()
        throw WhisperLocalError.processFailed("Timed out waiting for whisper-server")
    }

    private func isServerHealthy() async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(serverPort)/") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 0.5
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse) != nil
        } catch {
            return false
        }
    }
}
