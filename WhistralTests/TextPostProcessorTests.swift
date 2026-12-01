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
