import XCTest
@testable import ItsytvCore

final class BonjourNameTests: XCTestCase {

    // MARK: - baseName

    func testBaseNameStripsCollisionSuffix() {
        XCTAssertEqual(BonjourName.baseName(of: "Living Room (2)"), "Living Room")
        XCTAssertEqual(BonjourName.baseName(of: "Living Room (3)"), "Living Room")
        XCTAssertEqual(BonjourName.baseName(of: "Apple TV (12)"), "Apple TV")
    }

    func testBaseNameKeepsPlainNameUnchanged() {
        XCTAssertEqual(BonjourName.baseName(of: "Living Room"), "Living Room")
        XCTAssertEqual(BonjourName.baseName(of: "Apple TV 4K"), "Apple TV 4K")
    }

    func testBaseNameIgnoresNonCollisionParentheses() {
        XCTAssertEqual(BonjourName.baseName(of: "Living Room (Office)"), "Living Room (Office)")
        XCTAssertEqual(BonjourName.baseName(of: "Living Room (1)"), "Living Room (1)")
        XCTAssertEqual(BonjourName.baseName(of: "Living Room (0)"), "Living Room (0)")
        XCTAssertEqual(BonjourName.baseName(of: "Living Room (02)"), "Living Room (02)")
        XCTAssertEqual(BonjourName.baseName(of: " (2)"), " (2)")
        XCTAssertEqual(BonjourName.baseName(of: "(2)"), "(2)")
    }

    // MARK: - matches

    func testMatchesAcrossCollisionSuffix() {
        XCTAssertTrue(BonjourName.matches("Living Room", "Living Room"))
        XCTAssertTrue(BonjourName.matches("Living Room", "Living Room (2)"))
        XCTAssertTrue(BonjourName.matches("Living Room (2)", "Living Room"))
        XCTAssertTrue(BonjourName.matches("Living Room (2)", "Living Room (3)"))
    }

    func testDoesNotMatchDifferentDevices() {
        XCTAssertFalse(BonjourName.matches("Living Room", "Bedroom"))
        XCTAssertFalse(BonjourName.matches("Living Room (2)", "Bedroom (2)"))
    }

    // MARK: - fallbackCandidateIDs

    func testFallbackPrefersBareBaseNameOverSuffixedVariants() {
        let candidates = BonjourName.fallbackCandidateIDs(
            for: "Living Room (3)",
            among: ["Bedroom", "Living Room (2)", "Living Room", "Living Room (3)"]
        )
        XCTAssertEqual(candidates, ["Living Room", "Living Room (2)"])
    }

    func testFallbackFromBareNameFindsSuffixedVariant() {
        let candidates = BonjourName.fallbackCandidateIDs(
            for: "Living Room",
            among: ["Bedroom", "Living Room (2)"]
        )
        XCTAssertEqual(candidates, ["Living Room (2)"])
    }

    func testFallbackExcludesExactMatchAndUnrelatedDevices() {
        let candidates = BonjourName.fallbackCandidateIDs(
            for: "Living Room",
            among: ["Living Room", "Bedroom (2)"]
        )
        XCTAssertEqual(candidates, [])
    }
}
