import XCTest
@testable import ItsytvCore

final class AirPlayBeaconTests: XCTestCase {

    private func data(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        })
    }

    // MARK: - Advertisement

    /// Captured from an Apple TV 4K (AppleTV11,1): AirPlay target with a port, then a type 0x16 message.
    func testReadsTheAddressAnAppleTV4KSends() {
        let beacon = AirPlayBeacon(manufacturerData: data("4c000908137ac0a800121b581608006f87a0db639a90"))
        XCTAssertEqual(beacon?.address, "192.168.0.18")
    }

    func testReadsTheShorterFormWithoutAPort() {
        XCTAssertEqual(AirPlayBeacon(manufacturerData: data("4c0009060330c0a801fd"))?.address, "192.168.1.253")
    }

    func testFindsTheBeaconAfterAnotherAppleMessage() {
        XCTAssertEqual(AirPlayBeacon(manufacturerData: data("4c001002010209060330c0a801fd"))?.address, "192.168.1.253")
    }

    func testReadsASliceThatDoesNotStartAtZero() {
        let slice = data("ffff4c0009060330c0a801fd").dropFirst(2)
        XCTAssertEqual(AirPlayBeacon(manufacturerData: slice)?.address, "192.168.1.253")
    }

    func testIgnoresOtherAppleMessages() {
        XCTAssertNil(AirPlayBeacon(manufacturerData: data("4c0010050b1c8f3a21")))
    }

    func testIgnoresOtherManufacturers() {
        XCTAssertNil(AirPlayBeacon(manufacturerData: data("590009060330c0a801fd")))
    }

    func testIgnoresCutOffData() {
        XCTAssertNil(AirPlayBeacon(manufacturerData: data("4c0009060330c0a8")))
        XCTAssertNil(AirPlayBeacon(manufacturerData: data("4c0009020330")))
        XCTAssertNil(AirPlayBeacon(manufacturerData: data("4c0009")))
        XCTAssertNil(AirPlayBeacon(manufacturerData: Data()))
    }

    // MARK: - Bonjour address

    func testReadsTheIPv4AddressBonjourResolved() {
        XCTAssertEqual(SocketAddress.ipv4(data("1002c001c0a800120000000000000000")), "192.168.0.18")
    }

    func testIgnoresIPv6AndCutOffSocketAddresses() {
        XCTAssertNil(SocketAddress.ipv4(data("1c1ec00100000000fe80000000000000000000000000000100000000")))
        XCTAssertNil(SocketAddress.ipv4(data("1002c001")))
    }
}
