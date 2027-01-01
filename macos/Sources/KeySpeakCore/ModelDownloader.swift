import Foundation

public final class ModelDownloader: NSObject, URLSessionDownloadDelegate {
    private var session: URLSession!
    private var destinationURL: URL?
    private var progressHandler: ((Double) -> Void)?
    private var completionHandler: ((Result<URL, Error>) -> Void)?
    private var activeTask: URLSessionDownloadTask?

    public override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }

    public func download(
        preset: WhisperModelPreset,
        to destinationURL: URL,
        onProgress: @escaping (Double) -> Void,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        cancel()
        self.destinationURL = destinationURL
        self.progressHandler = onProgress
        self.completionHandler = completion

        let task = session.downloadTask(with: preset.downloadURL)
        self.activeTask = task
        task.resume()
    }

    public func cancel() {
        activeTask?.cancel()
        activeTask = nil
        progressHandler = nil
        completionHandler = nil
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        progressHandler?(min(max(fraction, 0), 1))
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let destinationURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: destinationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: location, to: destinationURL)
            let completion = completionHandler
            clearCallbacks()
            completion?(.success(destinationURL))
        } catch {
            let completion = completionHandler
            clearCallbacks()
            completion?(.failure(error))
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let completion = completionHandler
        clearCallbacks()
        completion?(.failure(error))
    }

    private func clearCallbacks() {
        activeTask = nil
        progressHandler = nil
        completionHandler = nil
    }
}
