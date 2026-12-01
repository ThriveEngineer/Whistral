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

    /// Cache of compiled snippet regexes, keyed by abbreviation. Compiling an
    /// NSRegularExpression costs ~50–200 µs; with N snippets that was N
    /// compilations per transcript on the main thread. Cached once, reused
    /// forever (abbreviations are immutable per key).
    private static var snippetRegexCache: [String: NSRegularExpression] = [:]
    private static let snippetCacheLock = NSLock()

    private static func snippetRegex(for word: String) -> NSRegularExpression? {
        snippetCacheLock.lock()
        defer { snippetCacheLock.unlock() }
        if let cached = snippetRegexCache[word] { return cached }
        let regex = try? NSRegularExpression(pattern: "(?i)(?<![\\p{L}\\p{N}])\\Q\(word)\\E(?![\\p{L}\\p{N}])")
        if let regex { snippetRegexCache[word] = regex }
        return regex
    }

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
        guard let regex = snippetRegex(for: word) else {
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

    /// A spoken command phrase mapped to its pre-compiled regex and replacement.
    /// Regexes are compiled ONCE at type initialization — previously every
    /// phrase recompiled its NSRegularExpression on every transcript (~89
    /// compilations × 50–200 µs each ≈ 5–20 ms per 5k-char transcript on the
    /// main thread).
    private struct CompiledVoiceCommand {
        let regex: NSRegularExpression
        let replacement: String
    }

    /// A raw command definition before regex compilation.
    private struct VoiceCommandDef {
        let phrases: [String]
        let replacement: String
        let consumeLeadingSpace: Bool
        let consumeTrailingSpace: Bool

        init(phrases: [String], replacement: String, consumeLeadingSpace: Bool = false, consumeTrailingSpace: Bool = false) {
            self.phrases = phrases
            self.replacement = replacement
            self.consumeLeadingSpace = consumeLeadingSpace
            self.consumeTrailingSpace = consumeTrailingSpace
        }
    }

    private static func compileVoiceCommands(_ defs: [VoiceCommandDef]) -> [CompiledVoiceCommand] {
        var compiled: [CompiledVoiceCommand] = []
        compiled.reserveCapacity(defs.reduce(0) { $0 + $1.phrases.count })
        for def in defs {
            for phrase in def.phrases {
                let escaped = NSRegularExpression.escapedPattern(for: phrase)
                var pattern = "(?i)"
                if def.consumeLeadingSpace { pattern += " ?" }
                pattern += "(?<![\\p{L}-])\(escaped)(?![\\p{L}-])"
                if def.consumeTrailingSpace { pattern += " ?" }
                if let regex = try? NSRegularExpression(pattern: pattern) {
                    compiled.append(CompiledVoiceCommand(regex: regex, replacement: def.replacement))
                }
            }
        }
        return compiled
    }

    /// Voice commands in English and German. Phrases are matched as whole
    /// word-boundary, case-insensitive substrings. Longer phrases must come
    /// first so they win over shorter overlapping ones (e.g. "new paragraph"
    /// before "paragraph").
    private static let voiceCommandDefs: [VoiceCommandDef] = [
        // ── Structure (EN) ──
        VoiceCommandDef(phrases: ["new paragraph", "new para", "paragraph break", "neuer absatz", "neuer paragraph"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["new line", "line break", "neue zeile"], replacement: "\n"),
        VoiceCommandDef(phrases: ["bullet list", "bulleted list", "start bullet list", "bullet points", "aufzählung", "punktliste"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["new bullet", "next bullet", "bullet point", "new item", "next item", "neuer punkt", "nächster punkt", "aufzählungspunkt"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["end list", "end bullet list", "end bullets", "liste beenden"], replacement: "\n"),
        // ── Punctuation (EN) ──
        VoiceCommandDef(phrases: ["full stop", "period"], replacement: "."),
        VoiceCommandDef(phrases: ["comma"], replacement: ","),
        VoiceCommandDef(phrases: ["question mark"], replacement: "?"),
        VoiceCommandDef(phrases: ["exclamation mark", "exclamation point"], replacement: "!"),
        VoiceCommandDef(phrases: ["colon"], replacement: ":"),
        VoiceCommandDef(phrases: ["semicolon"], replacement: ";"),
        VoiceCommandDef(phrases: ["dash", "hyphen", "minus sign"], replacement: " – "),
        VoiceCommandDef(phrases: ["ellipsis", "three dots"], replacement: "…"),
        VoiceCommandDef(phrases: ["open quote", "opening quote"], replacement: "\""),
        VoiceCommandDef(phrases: ["close quote", "closing quote", "end quote"], replacement: "\""),
        VoiceCommandDef(phrases: ["open parenthesis", "open paren", "opening parenthesis"], replacement: "("),
        VoiceCommandDef(phrases: ["close parenthesis", "close paren", "closing parenthesis"], replacement: ")"),
        VoiceCommandDef(phrases: ["open bracket", "opening bracket"], replacement: "["),
        VoiceCommandDef(phrases: ["close bracket", "closing bracket"], replacement: "]"),
        // ── Punctuation (DE) ──
        VoiceCommandDef(phrases: ["komma"], replacement: ","),
        VoiceCommandDef(phrases: ["fragezeichen"], replacement: "?"),
        VoiceCommandDef(phrases: ["ausrufezeichen"], replacement: "!"),
        VoiceCommandDef(phrases: ["doppelpunkt"], replacement: ":"),
        VoiceCommandDef(phrases: ["semikolon"], replacement: ";"),
        VoiceCommandDef(phrases: ["bindestrich"], replacement: "-"),
        VoiceCommandDef(phrases: ["punkt am ende", "schluss punkt"], replacement: "."),
        VoiceCommandDef(phrases: ["gedankenstrich"], replacement: " – "),
        VoiceCommandDef(phrases: ["auslassungspunkte", "drei punkte"], replacement: "…"),
        VoiceCommandDef(phrases: ["anführungszeichen auf", "quote auf"], replacement: "\""),
        VoiceCommandDef(phrases: ["anführungszeichen zu", "quote zu"], replacement: "\""),
        VoiceCommandDef(phrases: ["klammer auf"], replacement: "("),
        VoiceCommandDef(phrases: ["klammer zu"], replacement: ")"),
        // ── Case / style (EN) ── — markdown bold, works in many modern apps
        VoiceCommandDef(phrases: ["make it bold", "bold that", "make that bold"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["end bold", "stop bold"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["make it italic", "italicize that", "make that italic"], replacement: "*", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["end italic", "stop italic"], replacement: "*", consumeLeadingSpace: true),
        // ── Case / style (DE) ──
        VoiceCommandDef(phrases: ["fett", "mach das fett"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["nicht mehr fett", "fett aus"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["kursiv", "mach das kursiv"], replacement: "*", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["nicht mehr kursiv", "kursiv aus"], replacement: "*", consumeLeadingSpace: true),
    ]

    /// Pre-compiled voice command regexes, built once at type init.
    private static let compiledVoiceCommands: [CompiledVoiceCommand] = compileVoiceCommands(voiceCommandDefs)

    /// Applies voice formatting commands: finds spoken command phrases in the
    /// transcript and replaces them with the corresponding formatting text.
    /// Uses pre-compiled regexes — no per-call compilation.
    static func applyVoiceCommands(_ text: String) -> String {
        var result = text
        for command in compiledVoiceCommands {
            let nsRange = NSRange(location: 0, length: (result as NSString).length)
            result = command.regex.stringByReplacingMatches(in: result, range: nsRange, withTemplate: command.replacement)
        }
        // Clean up double spaces left where a command was removed between words.
        result = result.replacingOccurrences(of: "  ", with: " ")
        return result
    }

    // MARK: - 3. Polish

    /// Pre-compiled regexes for the polish pass (compiled once, reused).
    private static let reCollapseSpaces = try! NSRegularExpression(pattern: "[ \t]{2,}")
    private static let reSpaceBeforePunct = try! NSRegularExpression(pattern: " ([.,!?;:…])")
    private static let reSpaceAfterComma = try! NSRegularExpression(pattern: "([,;:])([\\p{L}])")
    private static let reSpaceAfterSentence = try! NSRegularExpression(pattern: "([.!?])([\\p{Lu}])([\\p{Ll}])")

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
        result = reCollapseSpaces.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: " ")

        // Remove space before punctuation.
        result = reSpaceBeforePunct.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: "$1")

        // Ensure single space after punctuation when it's clearly a missing
        // word boundary: only for , ; : followed by a letter (never touches
        // URLs, emails, decimals which use '.'). For . ! ? only add a space
        // when followed by an UPPERCASE letter that starts a new word (i.e.
        // is itself followed by a lowercase letter), so "example.com", "3.14"
        // and all-caps acronyms like "U.S.A" stay intact but "wow!Great" →
        // "wow! Great".
        result = reSpaceAfterComma.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: "$1 $2")
        result = reSpaceAfterSentence.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: "$1 $2$3")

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
    ///
    /// A word start is only capitalized when its SECOND character is lowercase
    /// (or the word has no second character), so brand names like "iPhone"
    /// (second char uppercase) stay intact while "hello" → "Hello" and the
    /// single letter "i" → "I" still work.
    private static func capitalizeSentences(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var chars = Array(text)
        var capitalizeNext = true
        var i = 0
        while i < chars.count {
            if capitalizeNext, chars[i].isLowercase, shouldCapitalizeWordStart(chars, i) {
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

    /// Whether the word starting at `index` should be capitalized: yes when it
    /// has no second character (single-letter word like "i") or when its
    /// second character is lowercase ("hello"); no for camelCase brand names
    /// like "iPhone" whose second character is uppercase.
    private static func shouldCapitalizeWordStart(_ chars: [Character], _ index: Int) -> Bool {
        index + 1 >= chars.count || chars[index + 1].isLowercase
    }
}
