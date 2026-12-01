//
//  TextPostProcessorTests.swift
//  WhistralTests
//
//  Golden input/output tests for the rule-based text post-processing
//  pipeline (snippets → voice commands → polish). TextPostProcessor and
//  Snippet are internal to the app module, hence @testable import.
//

import XCTest
@testable import Whistral

final class TextPostProcessorTests: XCTestCase {

    private let sig = Snippet(abbreviation: "sig", expansion: "best regards")

    // MARK: - Snippet expansion

    func testSnippetBasicExpansion() {
        XCTAssertEqual(
            TextPostProcessor.process("my sig is", snippetsEnabled: true, snippets: [sig], voiceCommandsEnabled: false),
            "My best regards is"
        )
    }

    func testSnippetTitleCasePreserved() {
        XCTAssertEqual(
            TextPostProcessor.process("my Sig is", snippetsEnabled: true, snippets: [sig], voiceCommandsEnabled: false),
            "My Best regards is"
        )
    }

    func testSnippetAllCapsPreserved() {
        XCTAssertEqual(
            TextPostProcessor.process("my SIG is", snippetsEnabled: true, snippets: [sig], voiceCommandsEnabled: false),
            "My BEST REGARDS is"
        )
    }

    func testSnippetWholeWordOnly() {
        // "signal" and "v2sig" must NOT expand; only the standalone "sig".
        XCTAssertEqual(
            TextPostProcessor.process("signal v2sig sig", snippetsEnabled: true, snippets: [sig], voiceCommandsEnabled: false),
            "Signal v2sig best regards"
        )
    }

    // MARK: - Voice commands (EN)

    func testVoiceNewParagraph() {
        XCTAssertEqual(process("first new paragraph second"), "First\n\nsecond")
    }

    func testVoiceNewLine() {
        XCTAssertEqual(process("first new line second"), "First\nsecond")
    }

    func testVoiceBulletList() {
        XCTAssertEqual(process("todo bullet list milk"), "Todo\n• milk")
    }

    func testVoiceNewBullet() {
        XCTAssertEqual(process("milk new bullet eggs"), "Milk\n• eggs")
    }

    func testVoiceComma() {
        XCTAssertEqual(process("hello comma world"), "Hello, world")
    }

    func testVoicePeriod() {
        XCTAssertEqual(process("this is done period"), "This is done.")
    }

    func testVoiceQuestionMark() {
        XCTAssertEqual(process("is this ok question mark"), "Is this ok?")
    }

    func testVoiceColon() {
        XCTAssertEqual(process("note colon important"), "Note: important")
    }

    func testVoiceSemicolon() {
        XCTAssertEqual(process("alpha semicolon beta"), "Alpha; beta")
    }

    func testVoiceDash() {
        XCTAssertEqual(process("one dash two"), "One – two")
    }

    func testVoiceEllipsis() {
        XCTAssertEqual(process("wait ellipsis"), "Wait…")
    }

    func testVoiceQuotes() {
        XCTAssertEqual(process("open quote hello close quote"), "\" Hello \"")
    }

    func testVoiceParens() {
        XCTAssertEqual(process("open parenthesis note close parenthesis"), "( Note )")
    }

    func testVoiceBoldMarkdown() {
        XCTAssertEqual(process("make it bold hello end bold"), "**Hello**")
    }

    func testVoiceItalicMarkdown() {
        XCTAssertEqual(process("make it italic hi end italic"), "*Hi*")
    }

    // MARK: - Voice commands (DE)

    func testVoiceDENewParagraph() {
        XCTAssertEqual(process("eins neuer absatz zwei"), "Eins\n\nzwei")
    }

    func testVoiceDEComma() {
        XCTAssertEqual(process("hallo komma welt"), "Hallo, welt")
    }

    func testVoiceDEQuestionMark() {
        XCTAssertEqual(process("alles klar fragezeichen"), "Alles klar?")
    }

    func testVoiceDEBold() {
        XCTAssertEqual(process("fett hallo"), "**Hallo")
    }

    // MARK: - Voice commands (ES / FR / IT / PT / NL / AR / KO / JA / RU / ZH / TR)

    func testVoiceES() {
        XCTAssertEqual(process("hola nuevo párrafo mundo"), "Hola\n\nmundo")
        XCTAssertEqual(process("hola coma mundo"), "Hola, mundo")
        XCTAssertEqual(process("hazlo negrita hola fin de negrita"), "**Hola**")
    }

    func testVoiceFR() {
        XCTAssertEqual(process("bonjour nouveau paragraphe monde"), "Bonjour\n\nmonde")
        XCTAssertEqual(process("bonjour virgule monde"), "Bonjour, monde")
        XCTAssertEqual(process("mets en gras bonjour fin du gras"), "**Bonjour**")
    }

    func testVoiceIT() {
        XCTAssertEqual(process("ciao nuovo paragrafo mondo"), "Ciao\n\nmondo")
        XCTAssertEqual(process("ciao virgola mondo"), "Ciao, mondo")
        XCTAssertEqual(process("metti in grassetto ciao fine grassetto"), "**Ciao**")
    }

    func testVoicePT() {
        XCTAssertEqual(process("olá novo parágrafo mundo"), "Olá\n\nmundo")
        XCTAssertEqual(process("olá vírgula mundo"), "Olá, mundo")
        XCTAssertEqual(process("deixa em negrito olá fim do negrito"), "**Olá**")
    }

    func testVoiceNL() {
        XCTAssertEqual(process("hoi nieuwe alinea wereld"), "Hoi\n\nwereld")
        XCTAssertEqual(process("hoi komma wereld"), "Hoi, wereld")
        XCTAssertEqual(process("maak het vet hoi einde vet"), "**Hoi**")
    }

    func testVoiceAR() {
        XCTAssertEqual(process("مرحبا فقرة جديدة عالم"), "مرحبا\n\nعالم")
        XCTAssertEqual(process("مرحبا فاصلة عالم"), "مرحبا, عالم")
        XCTAssertEqual(process("اجعلها عريضة مرحبا نهاية عريض"), "**مرحبا**")
    }

    func testVoiceKO() {
        XCTAssertEqual(process("안녕 새 문단 세계"), "안녕\n\n세계")
        XCTAssertEqual(process("안녕 쉼표 세계"), "안녕, 세계")
        XCTAssertEqual(process("굵게 안녕 굵게 끝"), "**안녕**")
    }

    func testVoiceJA() {
        XCTAssertEqual(process("こんにちは 新しい段落 世界"), "こんにちは\n\n世界")
        XCTAssertEqual(process("こんにちは 読点 世界"), "こんにちは, 世界")
        XCTAssertEqual(process("太字にして こんにちは 太字終了"), "**こんにちは**")
    }

    func testVoiceRU() {
        XCTAssertEqual(process("привет новый абзац мир"), "Привет\n\nмир")
        XCTAssertEqual(process("привет запятая мир"), "Привет, мир")
        XCTAssertEqual(process("сделай жирным привет конец жирного"), "**Привет**")
    }

    func testVoiceZH() {
        XCTAssertEqual(process("你好 新段落 世界"), "你好\n\n世界")
        XCTAssertEqual(process("你好 逗号 世界"), "你好, 世界")
        XCTAssertEqual(process("加粗 你好 结束加粗"), "**你好**")
    }

    func testVoiceTR() {
        XCTAssertEqual(process("merhaba yeni paragraf dünya"), "Merhaba\n\ndünya")
        XCTAssertEqual(process("merhaba virgül dünya"), "Merhaba, dünya")
        XCTAssertEqual(process("kalın yap merhaba kalın sonu"), "**Merhaba**")
    }

    // MARK: - Polish safety

    func testPolishKeepsURL() {
        XCTAssertEqual(polishOnly("visit example.com today"), "Visit example.com today")
    }

    func testPolishKeepsDecimal() {
        XCTAssertEqual(polishOnly("pi is 3.14 ok"), "Pi is 3.14 ok")
    }

    func testPolishKeepsEmail() {
        XCTAssertEqual(polishOnly("mail john@example.com now"), "Mail john@example.com now")
    }

    func testPolishKeepsAcronym() {
        XCTAssertEqual(polishOnly("the U.S.A is big"), "The U.S.A is big")
    }

    func testPolishKeepsBrandName() {
        XCTAssertEqual(polishOnly("iPhone is nice"), "iPhone is nice")
    }

    func testPolishSpaceAfterExclamation() {
        XCTAssertEqual(polishOnly("wow!Great"), "Wow! Great")
    }

    func testPolishSpaceAfterComma() {
        XCTAssertEqual(polishOnly("hello,world"), "Hello, world")
    }

    func testPolishCollapsesDoubleSpace() {
        XCTAssertEqual(polishOnly("hello  world"), "Hello world")
    }

    func testPolishCapitalizesSentences() {
        XCTAssertEqual(polishOnly("hello world. this is nice"), "Hello world. This is nice")
    }

    // MARK: - Combined pipeline & pass-through

    func testCombinedSnippetVoicePolish() {
        XCTAssertEqual(
            TextPostProcessor.process("note sig new line bye", snippetsEnabled: true, snippets: [sig], voiceCommandsEnabled: true),
            "Note best regards\nbye"
        )
    }

    func testDisabledFeaturesPassThrough() {
        XCTAssertEqual(
            TextPostProcessor.process("sig comma", snippetsEnabled: false, snippets: [sig], voiceCommandsEnabled: false),
            "Sig comma"
        )
    }

    func testEmptyString() {
        XCTAssertEqual(
            TextPostProcessor.process("", snippetsEnabled: true, snippets: [sig], voiceCommandsEnabled: true),
            ""
        )
    }

    // MARK: - Helpers

    /// Full pipeline with snippets off and the default snippet list empty:
    /// voice commands + polish only.
    private func process(_ text: String) -> String {
        TextPostProcessor.process(text, snippetsEnabled: false, snippets: [], voiceCommandsEnabled: true)
    }

    /// Polish pass only.
    private func polishOnly(_ text: String) -> String {
        TextPostProcessor.process(text, snippetsEnabled: false, snippets: [], voiceCommandsEnabled: false)
    }
}
