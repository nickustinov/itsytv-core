import XCTest
@testable import ItsytvCore

final class AppleTVProfileTests: XCTestCase {

    /// The Apple TV answers with account IDs and names.
    func testReadsTheProfilesInOrderOfTheirNames() {
        let answer = OPACK.Value.dictionary([
            ("_c", .dictionary([("B2", .string("Nick")), ("A1", .string("Anna"))])),
            ("_t", .int(3)),
        ])
        XCTAssertEqual(CompanionConnection.profiles(in: answer), [
            AppleTVProfile(id: "A1", name: "Anna"),
            AppleTVProfile(id: "B2", name: "Nick"),
        ])
    }

    func testAnAppleTVWithoutProfilesHasNone() {
        XCTAssertEqual(CompanionConnection.profiles(in: .dictionary([("_c", .dict([]))])), [])
        XCTAssertEqual(CompanionConnection.profiles(in: .dictionary([("_t", .int(3))])), [])
    }

    func testSwitchingSendsTheAccountID() {
        XCTAssertEqual(
            CompanionConnection.switchContent(to: AppleTVProfile(id: "B2", name: "Nick")),
            .dictionary([("SwitchAccountID", .string("B2"))])
        )
    }
}
