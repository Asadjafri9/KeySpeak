using System.Text.RegularExpressions;

namespace KeySpeak.Core;

public static class TextPostProcessor
{
    private static readonly Regex[] ArtifactRegexes =
    [
        new(@"\[BLANK_AUDIO\]", RegexOptions.IgnoreCase | RegexOptions.Compiled),
        new(@"\[MUSIC\]", RegexOptions.IgnoreCase | RegexOptions.Compiled),
        new(@"\[APPLAUSE\]", RegexOptions.IgnoreCase | RegexOptions.Compiled),
        new(@"\[LAUGHTER\]", RegexOptions.IgnoreCase | RegexOptions.Compiled),
        new(@"\[SILENCE\]", RegexOptions.IgnoreCase | RegexOptions.Compiled),
        new(@"\(inaudible\)", RegexOptions.IgnoreCase | RegexOptions.Compiled),
        new(@"\(silence\)", RegexOptions.IgnoreCase | RegexOptions.Compiled),
        new(@"\[inaudible\]", RegexOptions.IgnoreCase | RegexOptions.Compiled)
    ];

    private static readonly Regex MultiSpaceRegex = new(@"[ \t]+", RegexOptions.Compiled);
    private static readonly Regex MultiNewlineRegex = new(@"\s*\n+\s*", RegexOptions.Compiled);

    public static string Clean(string rawText, IEnumerable<ReplacementRule>? replacementRules = null)
    {
        if (string.IsNullOrEmpty(rawText)) return "";

        var text = rawText;
        foreach (var regex in ArtifactRegexes)
        {
            text = regex.Replace(text, "");
        }

        text = MultiSpaceRegex.Replace(text, " ");
        text = MultiNewlineRegex.Replace(text, "\n").Trim();

        if (replacementRules is not null)
        {
            foreach (var rule in replacementRules)
            {
                var needle = rule.Find?.Trim() ?? "";
                if (needle.Length == 0) continue;
                var comparison = rule.CaseSensitive ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;
                text = text.Replace(needle, rule.ReplaceWith ?? "", comparison);
            }
        }

        return text.Trim();
    }

    public static string? BuildWhisperPrompt(string? customVocabulary)
    {
        var trimmed = customVocabulary?.Trim() ?? "";
        return trimmed.Length == 0 ? null : $"Vocabulary and proper spellings: {trimmed}.";
    }
}
