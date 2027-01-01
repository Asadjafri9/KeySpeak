import Foundation

public enum TextPostProcessor {
    private static let artifactPatterns: [String] = [
        #"\[BLANK[ _]AUDIO\]"#,
        #"\(blank[ _]audio\)"#,
        #"\[NO[ _]SPEECH\]"#,
        #"\[MUSIC\]"#,
        #"\(music\)"#,
        #"\[APPLAUSE\]"#,
        #"\[LAUGHTER\]"#,
        #"\[SILENCE\]"#,
        #"\(inaudible\)"#,
        #"\(silence\)"#,
        #"\[inaudible\]"#
    ]

    private static let silenceHallucinations: Set<String> = [
        "thank you",
        "thanks",
        "thank you very much",
        "thank you so much",
        "thanks for watching",
        "thank you for watching",
        "thank you for listening",
        "thanks for listening",
        "you",
        "bye",
        "bye bye",
        "goodbye",
        "see you"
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

    /// Returns true when the transcript consists solely of common Whisper silence/noise hallucinations
    /// (e.g. "Thank you." / "Thank you.\nThank you.") and should be discarded when audio energy is near-silent.
    public static func isLikelySilenceHallucination(_ text: String) -> Bool {
        let segments = text
            .components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
            .map { segment in
                segment
                    .lowercased()
                    .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            }
            .filter { !$0.isEmpty }

        guard !segments.isEmpty else { return true }
        return segments.allSatisfy { silenceHallucinations.contains($0) }
    }
}
