import Foundation

public enum TextPostProcessor {
    private static let artifactPatterns: [String] = [
        #"\[BLANK_AUDIO\]"#,
        #"\[MUSIC\]"#,
        #"\[APPLAUSE\]"#,
        #"\[LAUGHTER\]"#,
        #"\[SILENCE\]"#,
        #"\(inaudible\)"#,
        #"\(silence\)"#,
        #"\[inaudible\]"#
    ]

    public static func clean(
        _ rawText: String,
        replacementRules: [ReplacementRule] = []
    ) -> String {
        var text = rawText

        for pattern in artifactPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
            }
        }

        // Collapse multiple spaces/newlines cleanly while preserving deliberate single spaces
        text = text
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\n+\s*"#, with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        for rule in replacementRules {
            let needle = rule.find.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { continue }
            let options: String.CompareOptions = rule.caseSensitive ? [] : [.caseInsensitive]
            text = text.replacingOccurrences(of: needle, with: rule.replaceWith, options: options)
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func buildWhisperPrompt(from customVocabulary: String) -> String? {
        let trimmed = customVocabulary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return "Vocabulary and proper spellings: \(trimmed)."
    }
}
