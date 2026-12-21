import XCTest
@testable import ItsytvCore

final class OpenLinkTests: XCTestCase {

    /// A link goes where an app's bundle ID would, under its own key, and unchanged: the query is
    /// what tells the Apple TV app which title to open.
    func testTheLinkIsSentAsItIs() throws {
        let link = "https://watch.amazon.com/detail?gti=amzn1.dv.gti.0000&territory=US&r=web"
        let content = CompanionConnection.launchContent(link: try XCTUnwrap(URL(string: link)))
        XCTAssertEqual(content, .dictionary([("_urlS", .string(link))]))
    }

    func testAnAppIsSentByItsBundleID() {
        XCTAssertEqual(
            CompanionConnection.launchContent(bundleID: "com.amazon.aiv.AIVApp"),
            .dictionary([("_bundleID", .string("com.amazon.aiv.AIVApp"))])
        )
    }

    // MARK: - The Apple TV's answer (both captured from tvOS 27.3)

    func testAnEmptyAnswerMeansTheLinkOpened() {
        let answer = OPACK.Value.dictionary([
            ("_x", .int(7643)), ("_rT", .int(346)), ("_c", .dict([])), ("_t", .int(3)),
        ])
        XCTAssertTrue(CompanionConnection.launched(answer))
    }

    func testAnErrorMeansNoAppTookTheLink() {
        let answer = OPACK.Value.dictionary([
            ("_eu", .dictionary([("_ec", .int(115)), ("_ed", .string("LSApplicationWorkspaceErrorDomain"))])),
            ("_t", .int(3)),
        ])
        XCTAssertFalse(CompanionConnection.launched(answer))
    }
}
