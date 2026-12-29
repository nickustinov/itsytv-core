import XCTest
@testable import ItsytvCore

/// Which Apple TV a Bluetooth signal belongs to: by the address in its beacon (macOS), or by its
/// name (iOS, which hides the beacon from apps).
final class SignalSourceTests: XCTestCase {

    private func ids(_ deviceIDs: [String], _ addresses: [String: [String]] = [:]) -> [String: String] {
        DeviceDiscovery.idsBySignalSource(deviceIDs: deviceIDs, addresses: addresses)
    }

    func testAnAppleTVIsKnownByItsNameAndEveryAddress() {
        XCTAssertEqual(
            ids(["Office TV"], ["Office TV": ["192.168.0.18", "192.168.0.19"]]),
            ["Office TV": "Office TV", "192.168.0.18": "Office TV", "192.168.0.19": "Office TV"]
        )
    }

    /// Bonjour adds the suffix on the network; the Apple TV's own name stays the same.
    func testABonjourSuffixIsNotPartOfTheName() {
        XCTAssertEqual(ids(["Office TV (2)"])["Office TV"], "Office TV (2)")
    }

    func testTheExactNameWinsOverOneWithASuffix() {
        XCTAssertEqual(ids(["Office TV (2)", "Office TV"])["Office TV"], "Office TV")
        XCTAssertEqual(ids(["Office TV", "Office TV (2)"])["Office TV"], "Office TV")
    }

    func testAddressesOfDevicesThatAreNotAppleTVsAreLeftOut() {
        XCTAssertEqual(ids([], ["MacBook": ["192.168.0.5"]]), [:])
    }
}
