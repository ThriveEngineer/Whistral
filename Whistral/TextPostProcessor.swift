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

    /// Voice commands in all 13 supported languages: EN, DE, ES, FR, IT, PT,
    /// NL, AR, KO, JA, RU, ZH, TR. Phrases are matched as whole
    /// word-boundary, case-insensitive substrings. Longer phrases must come
    /// first so they win over shorter overlapping ones (e.g. "new paragraph"
    /// before "paragraph", "punto y coma" before "punto").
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
        // ── Structure (ES) ──
        VoiceCommandDef(phrases: ["nuevo párrafo", "nuevo parrafo", "salto de párrafo", "salto de parrafo"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["nueva línea", "nueva linea", "salto de línea", "salto de linea"], replacement: "\n"),
        VoiceCommandDef(phrases: ["lista de viñetas", "lista de vinetas", "nueva viñeta", "nueva vineta", "viñeta", "vineta"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["fin de lista", "fin de la lista", "terminar lista"], replacement: "\n"),
        // ── Punctuation (ES) ──
        VoiceCommandDef(phrases: ["punto y coma"], replacement: ";"),
        VoiceCommandDef(phrases: ["signo de interrogación", "signo de interrogacion", "interrogación", "interrogacion"], replacement: "?"),
        VoiceCommandDef(phrases: ["signo de exclamación", "signo de exclamacion", "exclamación", "exclamacion"], replacement: "!"),
        VoiceCommandDef(phrases: ["dos puntos"], replacement: ":"),
        VoiceCommandDef(phrases: ["coma"], replacement: ","),
        VoiceCommandDef(phrases: ["raya larga", "raya", "guion", "guión"], replacement: " – "),
        VoiceCommandDef(phrases: ["puntos suspensivos", "punto suspensivo", "tres puntos"], replacement: "…"),
        VoiceCommandDef(phrases: ["punto final", "punto"], replacement: "."),
        VoiceCommandDef(phrases: ["comillas"], replacement: "\""),
        VoiceCommandDef(phrases: ["abre paréntesis", "abre parentesis", "paréntesis abierto", "parentesis abierto"], replacement: "("),
        VoiceCommandDef(phrases: ["cierra paréntesis", "cierra parentesis", "paréntesis cerrado", "parentesis cerrado"], replacement: ")"),
        // ── Case / style (ES) ──
        VoiceCommandDef(phrases: ["fin de negrita", "fin de la negrita", "quitar negrita", "terminar negrita"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["hazlo en negrita", "hazlo negrita", "haz lo negrita", "poner en negrita", "negrita"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["fin de cursiva", "fin de la cursiva", "quitar cursiva", "terminar cursiva"], replacement: "*", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["hazlo en cursiva", "hazlo cursiva", "haz lo cursiva", "poner en cursiva", "cursiva"], replacement: "*", consumeTrailingSpace: true),
        // ── Structure (FR) ──
        VoiceCommandDef(phrases: ["nouveau paragraphe", "saut de paragraphe"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["nouvelle ligne", "saut de ligne"], replacement: "\n"),
        VoiceCommandDef(phrases: ["liste à puces", "liste a puces", "nouvelle puce", "puce"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["fin de liste", "fin de la liste", "terminer la liste"], replacement: "\n"),
        // ── Punctuation (FR) ──
        VoiceCommandDef(phrases: ["point-virgule"], replacement: ";"),
        VoiceCommandDef(phrases: ["point d'interrogation", "point d’interrogation"], replacement: "?"),
        VoiceCommandDef(phrases: ["point d'exclamation", "point d’exclamation"], replacement: "!"),
        VoiceCommandDef(phrases: ["points de suspension", "point de suspension"], replacement: "…"),
        VoiceCommandDef(phrases: ["deux-points"], replacement: ":"),
        VoiceCommandDef(phrases: ["virgule"], replacement: ","),
        VoiceCommandDef(phrases: ["tiret"], replacement: " – "),
        VoiceCommandDef(phrases: ["point final", "point"], replacement: "."),
        VoiceCommandDef(phrases: ["guillemets"], replacement: "\""),
        VoiceCommandDef(phrases: ["ouvre parenthèse", "ouvre parenthese", "parenthèse ouverte", "parenthese ouverte"], replacement: "("),
        VoiceCommandDef(phrases: ["ferme parenthèse", "ferme parenthese", "parenthèse fermée", "parenthese fermee"], replacement: ")"),
        // ── Case / style (FR) ──
        VoiceCommandDef(phrases: ["fin du gras", "fin de gras", "arrête le gras", "stoppe le gras"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["mets en gras", "met en gras", "mettre en gras", "gras"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["fin de l'italique", "fin de l’italique", "fin italique", "arrête l'italique", "arrête l’italique"], replacement: "*", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["mets en italique", "met en italique", "mettre en italique", "italique"], replacement: "*", consumeTrailingSpace: true),
        // ── Structure (IT) ──
        VoiceCommandDef(phrases: ["nuovo paragrafo", "salto di paragrafo"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["nuova riga", "salto di riga", "a capo"], replacement: "\n"),
        VoiceCommandDef(phrases: ["elenco puntato", "nuovo punto elenco", "nuovo punto", "punto elenco"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["fine elenco", "fine dell'elenco", "fine dell’elenco", "fine lista", "chiudi elenco"], replacement: "\n"),
        // ── Punctuation (IT) ──
        VoiceCommandDef(phrases: ["punto e virgola"], replacement: ";"),
        VoiceCommandDef(phrases: ["punto interrogativo"], replacement: "?"),
        VoiceCommandDef(phrases: ["punto esclamativo"], replacement: "!"),
        VoiceCommandDef(phrases: ["due punti"], replacement: ":"),
        VoiceCommandDef(phrases: ["virgola"], replacement: ","),
        VoiceCommandDef(phrases: ["trattino"], replacement: " – "),
        VoiceCommandDef(phrases: ["puntini di sospensione", "puntini sospensivi", "punti di sospensione"], replacement: "…"),
        VoiceCommandDef(phrases: ["punto finale", "punto"], replacement: "."),
        VoiceCommandDef(phrases: ["virgolette", "apici"], replacement: "\""),
        VoiceCommandDef(phrases: ["apri parentesi", "parentesi aperta"], replacement: "("),
        VoiceCommandDef(phrases: ["chiudi parentesi", "parentesi chiusa"], replacement: ")"),
        // ── Case / style (IT) ──
        VoiceCommandDef(phrases: ["fine grassetto", "fine del grassetto", "chiudi grassetto", "togli grassetto"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["metti in grassetto", "in grassetto", "grassetto"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["fine corsivo", "fine del corsivo", "chiudi corsivo", "togli corsivo"], replacement: "*", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["metti in corsivo", "in corsivo", "corsivo"], replacement: "*", consumeTrailingSpace: true),
        // ── Structure (PT) ──
        VoiceCommandDef(phrases: ["novo parágrafo", "novo paragrafo", "salto de parágrafo", "salto de paragrafo"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["nova linha", "salto de linha"], replacement: "\n"),
        VoiceCommandDef(phrases: ["lista com marcadores", "novo marcador", "marcador"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["fim da lista de marcadores", "fim da lista", "terminar lista"], replacement: "\n"),
        // ── Punctuation (PT) ──
        VoiceCommandDef(phrases: ["ponto e vírgula", "ponto e virgula"], replacement: ";"),
        VoiceCommandDef(phrases: ["ponto de interrogação", "ponto de interrogacao"], replacement: "?"),
        VoiceCommandDef(phrases: ["ponto de exclamação", "ponto de exclamacao"], replacement: "!"),
        VoiceCommandDef(phrases: ["dois pontos"], replacement: ":"),
        VoiceCommandDef(phrases: ["vírgula", "virgula"], replacement: ","),
        VoiceCommandDef(phrases: ["ponto final", "ponto"], replacement: "."),
        VoiceCommandDef(phrases: ["travessão", "travessao"], replacement: " – "),
        VoiceCommandDef(phrases: ["reticências", "reticencias", "três pontos", "tres pontos"], replacement: "…"),
        VoiceCommandDef(phrases: ["aspas"], replacement: "\""),
        VoiceCommandDef(phrases: ["abre parênteses", "abre parenteses", "parêntese aberto", "parenteses aberto"], replacement: "("),
        VoiceCommandDef(phrases: ["fecha parênteses", "fecha parenteses", "parêntese fechado", "parenteses fechado"], replacement: ")"),
        // ── Case / style (PT) ──
        VoiceCommandDef(phrases: ["fim do negrito", "tirar negrito", "remover negrito"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["deixa em negrito", "deixar em negrito", "coloca em negrito", "em negrito", "negrito"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["fim do itálico", "fim do italico", "tirar itálico", "tirar italico"], replacement: "*", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["deixa em itálico", "deixa em italico", "em itálico", "em italico", "itálico", "italico"], replacement: "*", consumeTrailingSpace: true),
        // ── Structure (NL) ──
        VoiceCommandDef(phrases: ["nieuwe alinea"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["nieuwe regel"], replacement: "\n"),
        VoiceCommandDef(phrases: ["puntlijst", "nieuwe punt", "nieuwe bullet"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["einde lijst", "einde van de lijst", "lijst afsluiten"], replacement: "\n"),
        // ── Punctuation (NL) ──
        VoiceCommandDef(phrases: ["puntkomma"], replacement: ";"),
        VoiceCommandDef(phrases: ["vraagteken"], replacement: "?"),
        VoiceCommandDef(phrases: ["uitroepteken"], replacement: "!"),
        VoiceCommandDef(phrases: ["dubbele punt"], replacement: ":"),
        VoiceCommandDef(phrases: ["komma"], replacement: ","),
        VoiceCommandDef(phrases: ["gedachtestreepje", "koppelteken", "streepje"], replacement: " – "),
        VoiceCommandDef(phrases: ["beletselteken", "drie puntjes"], replacement: "…"),
        VoiceCommandDef(phrases: ["punt"], replacement: "."),
        VoiceCommandDef(phrases: ["aanhalingstekens"], replacement: "\""),
        VoiceCommandDef(phrases: ["open haakje", "haakje openen"], replacement: "("),
        VoiceCommandDef(phrases: ["sluit haakje", "haakje sluiten", "haakje dicht"], replacement: ")"),
        // ── Case / style (NL) ──
        VoiceCommandDef(phrases: ["einde vet", "vet uit", "niet meer vet"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["maak het vet", "maak vet", "vet"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["einde cursief", "cursief uit", "niet meer cursief"], replacement: "*", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["maak het cursief", "maak cursief", "cursief"], replacement: "*", consumeTrailingSpace: true),
        // ── Structure (AR) ──
        VoiceCommandDef(phrases: ["فقرة جديدة"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["سطر جديد"], replacement: "\n"),
        VoiceCommandDef(phrases: ["قائمة نقاط", "نقطة جديدة", "قائمة"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["نهاية القائمة", "إنهاء القائمة"], replacement: "\n"),
        // ── Punctuation (AR) ──
        VoiceCommandDef(phrases: ["فاصلة منقوطة"], replacement: ";"),
        VoiceCommandDef(phrases: ["علامة استفهام", "استفهام"], replacement: "?"),
        VoiceCommandDef(phrases: ["علامة تعجب", "تعجب"], replacement: "!"),
        VoiceCommandDef(phrases: ["نقطتان فوق بعضهما", "نقطتان"], replacement: ":"),
        VoiceCommandDef(phrases: ["فاصلة"], replacement: ","),
        VoiceCommandDef(phrases: ["ثلاث نقاط", "نقاط"], replacement: "…"),
        VoiceCommandDef(phrases: ["نقطة"], replacement: "."),
        VoiceCommandDef(phrases: ["شرطة"], replacement: " – "),
        VoiceCommandDef(phrases: ["علامة اقتباس", "اقتباس"], replacement: "\""),
        VoiceCommandDef(phrases: ["فتح قوس", "قوس فتح"], replacement: "("),
        VoiceCommandDef(phrases: ["غلق قوس", "قوس غلق"], replacement: ")"),
        // ── Case / style (AR) ──
        VoiceCommandDef(phrases: ["نهاية عريض", "إيقاف عريض", "أوقف عريض"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["اجعلها عريضة", "اجعلها غامقة", "خط عريض", "عريض"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["نهاية مائل", "إيقاف مائل"], replacement: "*", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["اجعلها مائلة", "خط مائل", "مائل"], replacement: "*", consumeTrailingSpace: true),
        // ── Structure (KO) ──
        VoiceCommandDef(phrases: ["새 문단"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["새 줄"], replacement: "\n"),
        VoiceCommandDef(phrases: ["글머리 기호 목록", "불릿 목록", "새 불릿", "새 항목"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["목록 끝", "목록 종료"], replacement: "\n"),
        // ── Punctuation (KO) ──
        VoiceCommandDef(phrases: ["세미콜론"], replacement: ";"),
        VoiceCommandDef(phrases: ["물음표"], replacement: "?"),
        VoiceCommandDef(phrases: ["느낌표"], replacement: "!"),
        VoiceCommandDef(phrases: ["콜론"], replacement: ":"),
        VoiceCommandDef(phrases: ["쉼표"], replacement: ","),
        VoiceCommandDef(phrases: ["마침표"], replacement: "."),
        VoiceCommandDef(phrases: ["대시"], replacement: " – "),
        VoiceCommandDef(phrases: ["줄임표"], replacement: "…"),
        VoiceCommandDef(phrases: ["따옴표"], replacement: "\""),
        VoiceCommandDef(phrases: ["열린 괄호", "괄호 열기"], replacement: "("),
        VoiceCommandDef(phrases: ["닫힌 괄호", "괄호 닫기"], replacement: ")"),
        // ── Case / style (KO) ──
        VoiceCommandDef(phrases: ["굵게 끝", "굵게 종료"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["굵게 해줘", "굵게"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["기울임 끝", "기울임 종료"], replacement: "*", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["기울여 줘", "기울여줘", "기울임"], replacement: "*", consumeTrailingSpace: true),
        // ── Structure (JA) ──
        VoiceCommandDef(phrases: ["新しい段落", "新段落"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["新しい行", "新しいライン"], replacement: "\n"),
        VoiceCommandDef(phrases: ["箇条書き", "新しい項目", "新しい箇条", "新項目"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["リスト終了", "箇条書き終了"], replacement: "\n"),
        // ── Punctuation (JA) ──
        VoiceCommandDef(phrases: ["セミコロン"], replacement: ";"),
        VoiceCommandDef(phrases: ["疑問符"], replacement: "?"),
        VoiceCommandDef(phrases: ["感嘆符"], replacement: "!"),
        VoiceCommandDef(phrases: ["コロン"], replacement: ":"),
        VoiceCommandDef(phrases: ["読点"], replacement: ","),
        VoiceCommandDef(phrases: ["句点"], replacement: "."),
        VoiceCommandDef(phrases: ["ダッシュ"], replacement: " – "),
        VoiceCommandDef(phrases: ["省略記号", "三点リーダー"], replacement: "…"),
        VoiceCommandDef(phrases: ["引用符", "ダブルクォート"], replacement: "\""),
        VoiceCommandDef(phrases: ["開き括弧", "開きカッコ"], replacement: "("),
        VoiceCommandDef(phrases: ["閉じ括弧", "閉じカッコ"], replacement: ")"),
        // ── Case / style (JA) ──
        VoiceCommandDef(phrases: ["太字終了"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["太字にして", "太字"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["斜体終了"], replacement: "*", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["斜体にして", "斜体"], replacement: "*", consumeTrailingSpace: true),
        // ── Structure (RU) ──
        VoiceCommandDef(phrases: ["новый абзац"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["новая строка"], replacement: "\n"),
        VoiceCommandDef(phrases: ["маркированный список", "новый элемент списка", "новый пункт"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["конец списка"], replacement: "\n"),
        // ── Punctuation (RU) ──
        VoiceCommandDef(phrases: ["точка с запятой"], replacement: ";"),
        VoiceCommandDef(phrases: ["вопросительный знак"], replacement: "?"),
        VoiceCommandDef(phrases: ["восклицательный знак"], replacement: "!"),
        VoiceCommandDef(phrases: ["двоеточие"], replacement: ":"),
        VoiceCommandDef(phrases: ["запятая"], replacement: ","),
        VoiceCommandDef(phrases: ["тире"], replacement: " – "),
        VoiceCommandDef(phrases: ["многоточие"], replacement: "…"),
        VoiceCommandDef(phrases: ["точка"], replacement: "."),
        VoiceCommandDef(phrases: ["кавычки"], replacement: "\""),
        VoiceCommandDef(phrases: ["открывающая скобка", "открывающаяся скобка"], replacement: "("),
        VoiceCommandDef(phrases: ["закрывающая скобка", "закрывающаяся скобка"], replacement: ")"),
        // ── Case / style (RU) ──
        VoiceCommandDef(phrases: ["конец жирного", "конец жирного шрифта", "выключи жирный"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["сделай жирным", "жирным", "жирный"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["конец курсива", "выключи курсив"], replacement: "*", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["сделай курсивом", "курсивом", "курсив"], replacement: "*", consumeTrailingSpace: true),
        // ── Structure (ZH) ──
        VoiceCommandDef(phrases: ["新段落"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["新行"], replacement: "\n"),
        VoiceCommandDef(phrases: ["项目符号列表", "项目符号", "新项目"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["结束列表"], replacement: "\n"),
        // ── Punctuation (ZH) ──
        VoiceCommandDef(phrases: ["分号"], replacement: ";"),
        VoiceCommandDef(phrases: ["问号"], replacement: "?"),
        VoiceCommandDef(phrases: ["叹号"], replacement: "!"),
        VoiceCommandDef(phrases: ["冒号"], replacement: ":"),
        VoiceCommandDef(phrases: ["逗号"], replacement: ","),
        VoiceCommandDef(phrases: ["句号"], replacement: "."),
        VoiceCommandDef(phrases: ["破折号"], replacement: " – "),
        VoiceCommandDef(phrases: ["省略号"], replacement: "…"),
        VoiceCommandDef(phrases: ["引号"], replacement: "\""),
        VoiceCommandDef(phrases: ["左括号", "开括号"], replacement: "("),
        VoiceCommandDef(phrases: ["右括号", "闭括号"], replacement: ")"),
        // ── Case / style (ZH) ──
        VoiceCommandDef(phrases: ["结束加粗"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["加粗"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["结束斜体"], replacement: "*", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["斜体"], replacement: "*", consumeTrailingSpace: true),
        // ── Structure (TR) ──
        VoiceCommandDef(phrases: ["yeni paragraf"], replacement: "\n\n"),
        VoiceCommandDef(phrases: ["yeni satır", "yeni satir"], replacement: "\n"),
        VoiceCommandDef(phrases: ["madde işaretli liste", "madde isaretli liste", "yeni madde", "madde işareti"], replacement: "\n• "),
        VoiceCommandDef(phrases: ["liste sonu", "listeyi bitir", "listenin sonu"], replacement: "\n"),
        // ── Punctuation (TR) ──
        VoiceCommandDef(phrases: ["noktalı virgül", "noktali virgül"], replacement: ";"),
        VoiceCommandDef(phrases: ["soru işareti", "soru isareti"], replacement: "?"),
        VoiceCommandDef(phrases: ["ünlem işareti", "ünlem isareti"], replacement: "!"),
        VoiceCommandDef(phrases: ["iki nokta üst üste", "iki nokta ust uste"], replacement: ":"),
        VoiceCommandDef(phrases: ["üç nokta", "uc nokta"], replacement: "…"),
        VoiceCommandDef(phrases: ["virgül", "virgul"], replacement: ","),
        VoiceCommandDef(phrases: ["nokta"], replacement: "."),
        VoiceCommandDef(phrases: ["tire"], replacement: " – "),
        VoiceCommandDef(phrases: ["tırnak işareti", "tırnak isareti", "tırnak"], replacement: "\""),
        VoiceCommandDef(phrases: ["aç parantez", "parantez aç"], replacement: "("),
        VoiceCommandDef(phrases: ["kapat parantez", "parantez kapat"], replacement: ")"),
        // ── Case / style (TR) ──
        VoiceCommandDef(phrases: ["kalın sonu", "kalın bitsin", "kalın kapansın"], replacement: "**", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["kalın yap", "kalın"], replacement: "**", consumeTrailingSpace: true),
        VoiceCommandDef(phrases: ["italik sonu", "italik bitsin"], replacement: "*", consumeLeadingSpace: true),
        VoiceCommandDef(phrases: ["italik yap", "italik"], replacement: "*", consumeTrailingSpace: true),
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
