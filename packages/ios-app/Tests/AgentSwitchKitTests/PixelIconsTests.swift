import XCTest
@testable import AgentSwitchKit
@testable import AgentSwitchLive

final class PixelIconsTests: XCTestCase {
    func testAll92IconsHaveValidRectangularOddGridsAndAllowedGlyphs() {
        XCTAssertEqual(PixelIcon.allCases.count, 92)
        let allowed: Set<Character> = [".", "#", ":"]
        for icon in PixelIcon.allCases {
            XCTAssertFalse(icon.rows.isEmpty, icon.rawValue)
            XCTAssertEqual(icon.width, icon.height, "\(icon.rawValue) must be square")
            XCTAssertTrue([7, 9, 11, 12, 13].contains(icon.width), "\(icon.rawValue) unexpected width \(icon.width)")
            XCTAssertTrue(icon.rows.allSatisfy { $0.count == icon.width }, "\(icon.rawValue) ragged row")
            for ch in icon.rows.joined() {
                XCTAssertTrue(allowed.contains(ch), "\(icon.rawValue) illegal char \(ch)")
            }
            XCTAssertFalse(icon.cells.isEmpty, "\(icon.rawValue) has no lit cells")
        }
    }

    func testAllSixAgentsMapToMonochromeCLIMarks() {
        let pairs: [(String, PixelIcon)] = [
            ("claude-code", .agentClaude),
            ("claude", .agentClaude),
            ("codex", .agentCodex),
            ("opencode", .agentOpencode),
            ("pi", .agentPi),
            ("grok", .agentGrok),
            ("agy", .agentAgy),
        ]
        for (harness, expected) in pairs {
            XCTAssertEqual(PixelIcon.agent(for: harness), expected, harness)
            if let shaded = ShadedSprite.agents[harness] {
                XCTAssertEqual(PixelIcon.forShaded(shaded), expected, harness)
            }
            if let rows = PixelArt.agents[harness] {
                XCTAssertEqual(PixelIcon.standing(forPixelArt: rows), expected, harness)
            }
        }
    }

    func testMobileLeaksAndGlyphsMapCleanly() {
        XCTAssertEqual(PixelIcon.forGlyph("›", symbol: "chevron.right"), .chevronRight)
        XCTAssertEqual(PixelIcon.forGlyph("›", symbol: "chevron.forward"), .forward)
        XCTAssertEqual(PixelIcon.forGlyph("‹", symbol: "chevron.backward"), .back)
        XCTAssertEqual(PixelIcon.forGlyph("", symbol: "wifi.slash"), .wifiSlash)
        XCTAssertEqual(PixelIcon.forGlyph("", symbol: "keyboard.chevron.compact.down"), .keyboardHide)
        XCTAssertEqual(PixelIcon.forGlyph("", symbol: "hand.raised.fill"), .handRaised)
        XCTAssertEqual(PixelIcon.forGlyph("", symbol: "pause.fill"), .pause)
        XCTAssertEqual(PixelIcon.forGlyph("", symbol: "line.3.horizontal.decrease.circle.fill"), .filter)
        XCTAssertEqual(PixelIcon.forGlyph("⧗", symbol: ""), .clock)
        XCTAssertEqual(PixelIcon.forGlyph("⚠", symbol: ""), .warning)
        XCTAssertEqual(PixelIcon.forGlyph("↺", symbol: ""), .rewind)
        XCTAssertEqual(PixelIcon.forGlyph("↓", symbol: ""), .arrowDown)
        XCTAssertEqual(PixelIcon.forGlyph("↘", symbol: ""), .export)
        XCTAssertEqual(PixelIcon.standing(forPixelArt: PixelArt.share), .share)
        XCTAssertEqual(PixelIcon.standing(forPixelArt: PixelArt.trash), .trash)
        XCTAssertEqual(PixelIcon.standing(forPixelArt: PixelArt.lock), .lock)
    }

    func testPhysicalPixelSnappingLandsOnExactWholePixels() {
        for scale in [1.0, 2.0, 3.0] {
            for tier in [PixelIcon.Tier.nav, .bar, .inline, .micro, .hero] {
                let pt = PixelIcon.cell(scale: scale, points: tier.targetPoints)
                let physicalPx = pt * scale
                XCTAssertEqual(physicalPx, physicalPx.rounded(), accuracy: 1e-9, "scale \(scale) tier \(tier)")
                XCTAssertGreaterThanOrEqual(physicalPx, 1.0)
            }
        }
        // On 3x iPhone: nav/bar = 5px (1.667pt), inline = 4px (1.333pt), hero = 9px (3.0pt).
        XCTAssertEqual(PixelIcon.cell(scale: 3.0, points: PixelIcon.Tier.nav.targetPoints) * 3.0, 5.0, accuracy: 1e-9)
        XCTAssertEqual(PixelIcon.cell(scale: 3.0, points: PixelIcon.Tier.inline.targetPoints) * 3.0, 4.0, accuracy: 1e-9)
        XCTAssertEqual(PixelIcon.cell(scale: 3.0, points: PixelIcon.Tier.hero.targetPoints) * 3.0, 9.0, accuracy: 1e-9)
    }
}
