import Foundation

public final class SettingsStore {
    public let baseDirectory: URL
    public let modelsDirectory: URL
    private let settingsURL: URL
    private let historyURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(baseDirectory: URL? = nil) {
        let resolvedBase = baseDirectory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KeySpeak", isDirectory: true)
        self.baseDirectory = resolvedBase
        self.modelsDirectory = resolvedBase.appendingPathComponent("models", isDirectory: true)
        self.settingsURL = resolvedBase.appendingPathComponent("settings.json")
        self.historyURL = resolvedBase.appendingPathComponent("history.json")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        try? FileManager.default.createDirectory(at: resolvedBase, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
    }

    public func loadSettings() -> AppSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let decoded = try? decoder.decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    public func saveSettings(_ settings: AppSettings) {
        guard let data = try? encoder.encode(settings) else { return }
        try? data.write(to: settingsURL, options: .atomic)
    }

    public func loadHistory() -> [TranscriptEntry] {
        guard let data = try? Data(contentsOf: historyURL),
              let decoded = try? decoder.decode([TranscriptEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    public func saveHistory(_ entries: [TranscriptEntry]) {
        let capped = Array(entries.prefix(50))
        guard let data = try? encoder.encode(capped) else { return }
        try? data.write(to: historyURL, options: .atomic)
    }

    public func modelFileURL(for preset: WhisperModelPreset) -> URL {
        modelsDirectory.appendingPathComponent(preset.fileName)
    }

    public func isModelDownloaded(_ preset: WhisperModelPreset) -> Bool {
        let url = modelFileURL(for: preset)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 1_000_000
    }
}
