import XCTest
@testable import ItsytvCore

final class AppIconFetcherTests: XCTestCase {

    /// The Apple TV calls it com.apple.TVWatchList, the App Store com.apple.tv.
    func testApplesTVAppIsLookedUpUnderItsAppStoreID() {
        XCTAssertEqual(AppIconFetcher.appStoreID(for: "com.apple.TVWatchList"), "com.apple.tv")
    }

    func testApplesTVAppKeepsItsSymbolForWhenTheIconCannotBeLoaded() {
        XCTAssertNotNil(AppIconFetcher.builtInSymbols["com.apple.TVWatchList"])
    }

    func testABuiltInAppWithoutAnAppStorePageIsNotLookedUp() {
        XCTAssertNil(AppIconFetcher.appStoreID(for: "com.apple.TVSettings"))
    }

    func testAnyOtherAppIsLookedUpUnderItsOwnID() {
        XCTAssertEqual(AppIconFetcher.appStoreID(for: "com.netflix.Netflix"), "com.netflix.Netflix")
    }
}
