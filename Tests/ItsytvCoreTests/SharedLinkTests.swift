import XCTest
@testable import ItsytvCore

final class SharedLinkTests: XCTestCase {

    private func appleTV(_ link: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        SharedLink.forAppleTV(try XCTUnwrap(URL(string: link), file: file, line: line)).absoluteString
    }

    // MARK: - YouTube

    /// tvOS refuses YouTube's web links and takes the app's own scheme.
    func testEveryKindOfYouTubeVideoLinkOpensTheVideo() throws {
        let video = "youtube://www.youtube.com/watch?v=aqz-KE-bpKQ"
        XCTAssertEqual(try appleTV("https://youtu.be/aqz-KE-bpKQ?si=Xy12"), video)
        XCTAssertEqual(try appleTV("https://www.youtube.com/watch?v=aqz-KE-bpKQ&feature=share"), video)
        XCTAssertEqual(try appleTV("https://m.youtube.com/watch?app=desktop&v=aqz-KE-bpKQ"), video)
        XCTAssertEqual(try appleTV("https://youtube.com/shorts/aqz-KE-bpKQ?si=Xy12"), video)
        XCTAssertEqual(try appleTV("https://www.youtube.com/live/aqz-KE-bpKQ"), video)
    }

    func testOtherYouTubePagesOpenInTheApp() throws {
        XCTAssertEqual(try appleTV("https://www.youtube.com/@BlenderOfficial"), "youtube://www.youtube.com/@BlenderOfficial")
    }

    // MARK: - Prime Video

    /// The website's address is refused, the one the app shares isn't. Both carry the same title ID.
    func testAPrimeVideoWebsiteLinkBecomesTheAppsOwn() throws {
        let fallout = "https://watch.amazon.com/detail?gti=amzn1.dv.gti.8276269a-402e-4ece-a2b0-4eb5e2504a05"
        XCTAssertEqual(try appleTV("https://www.primevideo.com/detail/amzn1.dv.gti.8276269a-402e-4ece-a2b0-4eb5e2504a05/ref=atv_sr"), fallout)
        XCTAssertEqual(try appleTV("https://www.primevideo.com/detail/GTI/amzn1.dv.gti.8276269a-402e-4ece-a2b0-4eb5e2504a05"), fallout)
        XCTAssertEqual(try appleTV("https://www.amazon.co.uk/gp/video/detail/amzn1.dv.gti.8276269a-402e-4ece-a2b0-4eb5e2504a05?tag=x"), fallout)
    }

    func testThePrimeVideoAppsLinkStaysAsItIs() throws {
        let link = "https://watch.amazon.com/detail?gti=amzn1.dv.gti.8276269a-402e-4ece-a2b0-4eb5e2504a05&territory=PT&ref_=share_ios_season&r=web"
        XCTAssertEqual(try appleTV(link), link)
    }

    // MARK: - Everything else

    func testOtherLinksStayAsTheyAre() throws {
        for link in [
            "https://www.disneyplus.com/series/the-mandalorian/3jLIGMDYINqD",
            "https://tv.apple.com/us/show/ted-lasso/umc.cmc.vtoh0mn0xn7t3c643xqonfzy",
            "https://www.netflix.com/title/80057281",
            "https://notyoutube.com/watch?v=aqz-KE-bpKQ",
        ] {
            XCTAssertEqual(try appleTV(link), link)
        }
    }

    // MARK: - Links in text

    /// Some apps share a sentence with the link in it.
    func testFindsTheLinkInASharedMessage() {
        XCTAssertEqual(
            SharedLink.first(in: "Check out Fallout on Prime Video! https://watch.amazon.com/detail?gti=amzn1.dv.gti.1")?.absoluteString,
            "https://watch.amazon.com/detail?gti=amzn1.dv.gti.1"
        )
    }

    func testTextWithoutAWebLinkHasNone() {
        XCTAssertNil(SharedLink.first(in: "Watch Fallout tonight"))
        XCTAssertNil(SharedLink.first(in: "Write to me@example.com"))
    }
}
