/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import XCTest
@testable import Atoll

final class YRCParserTests: XCTestCase {

    func testReadsEachWordsTiming() throws {
        let lines = YRCParser.parse("[19590,3570](19590,1770,0)Fly (21360,330,0)me (21690,300,0)to")

        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.timestamp, 19.59, accuracy: 0.0001)
        XCTAssertEqual(line.text, "Fly me to")
        let words = try XCTUnwrap(line.words)
        XCTAssertEqual(words.map(\.text), ["Fly ", "me ", "to"])
        XCTAssertEqual(words[0].start, 19.59, accuracy: 0.0001)
        XCTAssertEqual(words[0].end, 21.36, accuracy: 0.0001)
    }

    func testCreditLinesAreSkipped() {
        let yrc = """
        {"t":0,"c":[{"tx":"作词: "},{"tx":"Bart Howard"}]}
        [19590,3570](19590,1770,0)Fly (21360,330,0)me
        """
        XCTAssertEqual(YRCParser.parse(yrc).map(\.text), ["Fly me"])
    }

    func testLongSilenceGetsAnInstrumentalMarker() {
        let yrc = """
        [1000,1000](1000,1000,0)One
        [20000,1000](20000,1000,0)Two
        """
        let lines = YRCParser.parse(yrc)
        XCTAssertEqual(lines.map(\.text), ["One", "", "Two"])
        XCTAssertEqual(lines[1].timestamp, 2, accuracy: 0.0001)
    }

    func testOrdinaryParenthesesStayInTheWord() throws {
        let lines = YRCParser.parse("[1000,3000](1000,1500,0)Hello (2500,1500,0)(again)")
        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.text, "Hello (again)")
        XCTAssertEqual(line.words?.map(\.text), ["Hello ", "(again)"])
    }
}
