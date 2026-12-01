//
//  TextPostProcessor.swift
//  Whistral
//
//  Post-processes a finalized transcript before insertion:
//    1. Snippet expansion   — user-defined abbreviations → full text
//    2. Voice commands      — "new paragraph", "bullet", "comma", ... → formatting
//    3. Polish              — spacing, punctuation, capitalization cleanup
//
//  All three passes are rule-based and run on-device. They compose with the
//  optional LLM Smart Correction (which runs earlier in the pipeline): the
//  LLM removes fillers and self-corrections, then this pipeline applies
//  structural formatting and snippets on the cleaned text.
//

import Foundation

/// A user-defined text expansion: typing `abbreviation` expands to `expansion`.
struct Snippet: Codable, Identifiable, Equatable {
    var id: UUID
    var abbreviation: String
    var expansion: String

    init(id: UUID = UUID(), abbreviation: String, expansion: String) {
        self.id = id
        self.abbreviation = abbreviation
        self.expansion = expansion
    }
}

enum TextPostProcessor {

    /// Runs the full post-processing pipeline on `text`.
    /// Order matters: snippets first (so a snippet expansion can contain
    /// punctuation that the later passes then normalize), then voice commands
    /// (structural), then polish (cosmetic).
    static func process(_ text: String, snippetsEnabled: Bool, snippets: [Snippet], voiceCommandsEnabled: Bool) -> String {
        var result = text
        if snippetsEnabled {
            result = expandSnippets(result, snippets: snippets)
        }
        if voiceCommandsEnabled {
            result = applyVoiceCommands(result)
        }
        result = polish(result)
        return result
    }

    // MARK: - 1. Snippet expansion

    /// Replaces whole-word occurrences of each snippet's abbreviation with its
    /// expansion. Matching is case-insensitive on the abbreviation but preserves
    /// the case pattern of the matched text when the abbreviation was typed in
    /// all-caps or Title Case (so "Sig" → "Signature" keeps capital, "SIG" →
    /// "SIGNATURE" shouts).
    static func expandSnippets(_ text: String, snippets: [Snippet]) -> String {
        guard !snippets.isEmpty else { return text }
        var result = text
        for snippet in snippets {
            let abbr = snippet.abbreviation.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !abbr.isEmpty else { continue }
            result = replaceWholeWord(result, word: abbr, with: snippet.expansion)
        }
        return result
    }

    /// Replaces whole-word, case-insensitive matches of `word` in `text` with
    /// `replacement`, preserving the case pattern of the matched text.
    private static func replaceWholeWord(_ text: String, word: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "(?i)(?<!\\p{L})\\Q\(word)\\E(?!\\p{L})") else {
            return text
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        // Apply replacements from right to left so earlier ranges stay valid.
        var result = text
        for match in matches.reversed() {
            let matched = nsText.substring(with: match.range)
            let adapted = adaptCase(of: matched, to: replacement)
            result = (result as NSString).replacingCharacters(in: match.range, with: adapted)
        }
        return result
    }

    /// Adapts `replacement` to match the case pattern of `matched`:
    /// all-caps → uppercase, Title Case → capitalized first letter, else as-is.
    private static func adaptCase(of matched: String, to replacement: String) -> String {
        if matched == matched.uppercased() && matched.count > 1 {
            return replacement.uppercased()
        }
        if let first = matched.first, first.isUppercase, matched.dropFirst().allSatisfy({ !$0.isLetter || !$0.isUppercase }) {
            return replacement.prefix(1).uppercased() + replacement.dropFirst()
        }
        return replacement
    }

    // MARK: - 2. Voice formatting commands

    /// A spoken command phrase mapped to the text it should produce.
    private struct VoiceCommand {
        let phrases: [String]   // lowercase, matched case-insensitively as whole phrases
        let replacement: String // inserted in place of the command phrase
        /// If true, consume one space before the phrase (for closing markers).
        let consumeLeadingSpace: Bool
        /// If true, consume one space after the phrase (for opening markers).
        let consumeTrailingSpace: Bool

        init(phrases: [String], replacement: String, consumeLeadingSpace: Bool = false, consumeTrailingSpace: Bool = false) {
            self.phrases = phrases
            self.replacement = replacement
            self.consumeLeadingSpace = consumeLeadingSpace
            self.consumeTrailingSpace = consumeTrailingSpace
        }
    }

    /// Voice commands in English and German. Phrases are matched as whole
    /// word-boundary, case-insensitive substrings. Longer phrases must come
    /// first so they win over shorter overlapping ones (e.g. "new paragraph"
    /// before "paragraph").
    private static let voiceCommands: [VoiceCommand] = [
        // ── Structure (EN) ──
        VoiceCommand(phrases: ["new paragraph", "new para", "paragraph break", "neuer absatz", "neuer paragraph"], replacement: "\n\n"),
        VoiceCommand(phrases: ["new line", "line break", "neue zeile"], replacement: "\n"),
        VoiceCommand(phrases: ["bullet list", "bulleted list", "start bullet list", "bullet points", "aufzählung", "punktliste"], replacement: "\n• "),
        VoiceCommand(phrases: ["new bullet", "next bullet", "bullet point", "new item", "next item", "neuer punkt", "nächster punkt", "aufzählungspunkt"], replacement: "\n• "),
        VoiceCommand(phrases: ["end list", "end bullet list", "end bullets", "liste beenden"], replacement: "\n"),
        // ── Punctuation (EN) ──
        VoiceCommand(phrases: ["full stop", "period"], replacement: "."),
        VoiceCommand(phrases: ["comma"], replacement: ","),
        VoiceCommand(phrases: ["question mark"], replacement: "?"),
        VoiceCommand(phrases: ["exclamation mark", "exclamation point"], replacement: "!"),
        VoiceCommand(phrases: ["colon"], replacement: ":"),
        VoiceCommand(phrases: ["semicolon"], replacement: ";"),
        VoiceCommand(phrases: ["dash", "hyphen", "minus sign"], replacement: " – "),
        VoiceCommand(phrases: ["ellipsis", "three dots"], replacement: "…"),
        VoiceCommand(phrases: ["open quote", "opening quote"], replacement: "\""),
        VoiceCommand(phrases: ["close quote", "closing quote", "end quote"], replacement: "\""),
        VoiceCommand(phrases: ["open parenthesis", "open paren", "opening parenthesis"], replacement: "("),
        VoiceCommand(phrases: ["close parenthesis", "close paren", "closing parenthesis"], replacement: ")"),
        VoiceCommand(phrases: ["open bracket", "opening bracket"], replacement: "["),
        VoiceCommand(phrases: ["close bracket", "closing bracket"], replacement: "]"),
        // ── Punctuation (DE) ──
        VoiceCommand(phrases: ["komma"], replacement: ","),
        VoiceCommand(phrases: ["fragezeichen"], replacement: "?"),
        VoiceCommand(phrases: ["ausrufezeichen"], replacement: "!"),
        VoiceCommand(phrases: ["doppelpunkt"], replacement: ":"),
        VoiceCommand(phrases: ["semikolon"], replacement: ";"),
        VoiceCommand(phrases: ["bindestrich"], replacement: "-"),
        VoiceCommand(phrases: ["punkt am ende", "schluss punkt"], replacement: "."),
        VoiceCommand(phrases: ["gedankenstrich"], replacement: " – "),
        VoiceCommand(phrases: ["auslassungspunkte", "drei punkte"], replacement: "…"),
        VoiceCommand(phrases: ["anführungszeichen auf", "quote auf"], replacement: "\""),
        VoiceCommand(phrases: ["anführungszeichen zu", "quote zu"], replacement: "\""),
        VoiceCommand(phrases: ["klammer auf"], replacement: "("),
        VoiceCommand(phrases: ["klammer zu"], replacement: ")"),
        // ── Case / style (EN) ── — markdown bold, works in many modern apps
        VoiceCommand(phrases: ["make it bold", "bold that", "make that bold"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommand(phrases: ["end bold", "stop bold"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommand(phrases: ["make it italic", "italicize that", "make that italic"], replacement: "*", consumeTrailingSpace: true),
        VoiceCommand(phrases: ["end italic", "stop italic"], replacement: "*", consumeLeadingSpace: true),
        // ── Case / style (DE) ──
        VoiceCommand(phrases: ["fett", "mach das fett"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommand(phrases: ["nicht mehr fett", "fett aus"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommand(phrases: ["kursiv", "mach das kursiv"], replacement: "*", consumeTrailingSpace: true),
        VoiceCommand(phrases: ["nicht mehr kursiv", "kursiv aus"], replacement: "*", consumeLeadingSpace: true),
    ]

    /// Applies voice formatting commands: finds spoken command phrases in the
    /// transcript and replaces them with the corresponding formatting text.
    static func applyVoiceCommands(_ text: String) -> String {
        var result = text
        for command in voiceCommands {
            for phrase in command.phrases {
                result = replacePhrase(result, phrase: phrase, replacement: command.replacement,
                                       consumeLeadingSpace: command.consumeLeadingSpace,
                                       consumeTrailingSpace: command.consumeTrailingSpace)
            }
        }
        // Clean up double spaces left where a command was removed between words.
        result = result.replacingOccurrences(of: "  ", with: " ")
        return result
    }

    /// Replaces whole-word, case-insensitive occurrences of `phrase` in `text`.
    /// Word boundaries exclude letters AND hyphens so "comma-separated" or
    /// "dot-matrix" don't false-match. `consumeLeadingSpace` /
    /// `consumeTrailingSpace` eat one adjacent space so inline markers (e.g.
    /// `**`) hug the text they wrap.
    private static func replacePhrase(_ text: String, phrase: String, replacement: String,
                                      consumeLeadingSpace: Bool = false, consumeTrailingSpace: Bool = false) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: phrase)
        var pattern = "(?i)"
        if consumeLeadingSpace { pattern += " ?" }
        pattern += "(?<![\\p{L}-])\(escaped)(?![\\p{L}-])"
        if consumeTrailingSpace { pattern += " ?" }
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: replacement)
    }

    // MARK: - 3. Polish

    /// Lightweight rule-based cleanup that runs regardless of LLM correction:
    /// collapse multiple spaces, fix space-before-punctuation, capitalize
    /// sentence starts, trim trailing whitespace per line.
    static func polish(_ text: String) -> String {
        var result = text

        // Collapse 3+ newlines to 2 (keep intentional paragraph breaks).
        while result.contains("\n\n\n") {
            result = result.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }

        // Collapse multiple spaces (but not newlines) to one.
        result = result.replacingOccurrences(of: "[ \t]{2,}", with: " ", options: .regularExpression)

        // Remove space before punctuation.
        result = result.replacingOccurrences(of: " ([.,!?;:…])", with: "$1", options: .regularExpression)

        // Ensure single space after punctuation when it's clearly a missing
        // word boundary: only for , ; : followed by a letter (never touches
        // URLs, emails, decimals which use '.'). For . ! ? only add a space
        // when followed by an UPPERCASE letter (sentence boundary), so
        // "example.com" and "3.14" stay intact but "wow!Great" → "wow! Great".
        result = result.replacingOccurrences(of: "([,;:])([\\p{L}])", with: "$1 $2", options: .regularExpression)
        result = result.replacingOccurrences(of: "([.!?])([\\p{Lu}])", with: "$1 $2", options: .regularExpression)

        // Capitalize the first letter of the text and after sentence-ending
        // punctuation + space. Does NOT capitalize after bare newlines (would
        // break URLs at line start and hard-wrapped mid-sentence lines).
        result = capitalizeSentences(result)

        // Trim trailing whitespace on each line and overall.
        result = result.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t")) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return result
    }

    /// Capitalizes the first letter of the whole text and the first letter
    /// after `. `, `! `, `? ` (sentence-ending punctuation followed by space
    /// and a lowercase letter). Deliberately does NOT capitalize after bare
    /// newlines — that would break URLs and hard-wrapped lines.
    private static func capitalizeSentences(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var chars = Array(text)
        var capitalizeNext = true
        var i = 0
        while i < chars.count {
            if capitalizeNext, chars[i].isLowercase {
                chars[i] = String(chars[i]).uppercased().first ?? chars[i]
                capitalizeNext = false
                i += 1
            } else if chars[i] == "." || chars[i] == "!" || chars[i] == "?" {
                // Only treat as sentence end if followed by space + lowercase letter.
                if i + 2 < chars.count, chars[i + 1] == " ", chars[i + 2].isLowercase {
                    capitalizeNext = true
                }
                i += 1
            } else {
                if chars[i].isLetter { capitalizeNext = false }
                i += 1
            }
        }
        return String(chars)
    }
}
