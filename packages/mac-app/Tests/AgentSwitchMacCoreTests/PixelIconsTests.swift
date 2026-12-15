import XCTest
@testable import AgentSwitchMacCore

final class PixelIconsTests: XCTestCase {
    func testEveryIconIsRectangularValidAndNonEmpty() {
        let allowed: Set<Character> = [".", "#", ":"]
        for icon in PixelIcon.allCases {
            XCTAssertFalse(icon.rows.isEmpty, "\(icon.rawValue) has no rows")
            let expectedWidth = icon.width
            XCTAssertGreaterThan(expectedWidth, 0, "\(icon.rawValue) has zero width")
            for (rowIdx, row) in icon.rows.enumerated() {
                XCTAssertEqual(row.count, expectedWidth, "\(icon.rawValue) row \(rowIdx) width mismatch")
                for ch in row {
                    XCTAssertTrue(allowed.contains(ch), "\(icon.rawValue) has disallowed glyph '\(ch)'")
                }
            }
            XCTAssertFalse(icon.cells.isEmpty, "\(icon.rawValue) has no lit cells")
        }
    }

    func testAllSixAgentsMapToOriginal11x11Marks() {
        let expected: [(String, PixelIcon)] = [
            ("claude-code", .agentClaude),
            ("codex", .agentCodex),
            ("opencode", .agentOpencode),
            ("pi", .agentPi),
            ("grok", .agentGrok),
            ("agy", .agentAgy),
        ]
        for (harness, icon) in expected {
            XCTAssertEqual(PixelIcon.agent(for: harness), icon)
            XCTAssertEqual(icon.width, 11, "\(harness) width")
            XCTAssertEqual(icon.height, 11, "\(harness) height")
            XCTAssertEqual(PixelIcon.standing(for: PixelArt.agents[harness]!), icon)
        }
    }

    func testShadedAndPixelArtStandingMappingsCoverCoreChrome() {
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.railTerminals), .terminals)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.railDispatch), .dispatch)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.railRooms), .rooms)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.railBrowser), .browser)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.railClash), .clash)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.railPasswords), .passwords)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.toolbarSettings), .settings)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.toolbarList), .list)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.toolbarFiles), .files)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.toolbarSide), .side)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.toolbarNew), .new)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.toolbarPeople), .people)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.lock), .lock)
        XCTAssertEqual(PixelIcon.standing(for: PixelArt.lock, shaded: .lockSmall), .lock)
        XCTAssertEqual(PixelIcon.standing(for: [], shaded: .search), .search)
        XCTAssertEqual(PixelIcon.standing(for: [], shaded: .more), .more)
    }

    func testGlyphMappingsCoverAllKnownPainPoints() {
        XCTAssertEqual(PixelIcon.forGlyph("«", symbol: "chevron.left.2"), .collapse)
        XCTAssertEqual(PixelIcon.forGlyph("▾", symbol: "chevron.down"), .chevronDown)
        XCTAssertEqual(PixelIcon.forGlyph("▸", symbol: "chevron.right"), .chevronRight)
        XCTAssertEqual(PixelIcon.forGlyph("↩", symbol: "arrowshape.turn.up.left"), .reply)
        XCTAssertEqual(PixelIcon.forGlyph("≡", symbol: "bubble.left.and.text.bubble.right"), .topicInline)
        XCTAssertEqual(PixelIcon.forGlyph("⎘", symbol: "paperclip"), .attach)
        XCTAssertEqual(PixelIcon.forGlyph("⊤", symbol: "pin.fill"), .pin)
        XCTAssertEqual(PixelIcon.forGlyph("×", symbol: "xmark"), .close)
        XCTAssertEqual(PixelIcon.forGlyph("+", symbol: "plus"), .plus)
    }
}
