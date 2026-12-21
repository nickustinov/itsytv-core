import XCTest
@testable import ItsytvCore

final class BeaconReadingsTests: XCTestCase {
    private let office = "192.168.0.18"
    private let kitchen = "192.168.0.153"
    private let start = Date(timeIntervalSinceReferenceDate: 0)
    private var appleTVs: [String: String] { [office: "Office TV", kitchen: "Kitchen TV"] }

    private func readings(_ signals: [String: [Int]]) -> BeaconReadings {
        var readings = BeaconReadings()
        for (address, values) in signals {
            for rssi in values { readings.heard(address, rssi: rssi) }
        }
        return readings
    }

    func testNothingHeardMeansNoNearest() {
        XCTAssertNil(BeaconReadings().nearest(among: appleTVs, at: start))
    }

    func testTheOnlyAppleTVHeardIsTheNearest() {
        XCTAssertEqual(readings([office: [-60, -58, -61]]).nearest(among: appleTVs, at: start), "Office TV")
    }

    func testTheClearlyStrongerAppleTVIsTheNearest() {
        let readings = readings([office: [-75, -76, -74], kitchen: [-55, -54, -56]])
        XCTAssertEqual(readings.nearest(among: appleTVs, at: start), "Kitchen TV")
    }

    func testTwoSimilarSignalsGiveNoNearest() {
        let readings = readings([office: [-60, -60, -60], kitchen: [-64, -64, -64]])
        XCTAssertNil(readings.nearest(among: appleTVs, at: start))
    }

    func testOneStraySpikeDoesNotDecide() {
        let readings = readings([office: [-60, -61, -60], kitchen: [-80, -30, -81]])
        XCTAssertEqual(readings.nearest(among: appleTVs, at: start), "Office TV")
    }

    func testAFewSignalsAreNotEnough() {
        XCTAssertNil(readings([office: [-60, -60]]).nearest(among: appleTVs, at: start))
    }

    /// CoreBluetooth reports 127 when it has no reading.
    func testMissingReadingsDoNotCount() {
        XCTAssertNil(readings([office: [127, 127, 127, -60]]).nearest(among: appleTVs, at: start))
    }

    /// Macs, speakers and a neighbour's Apple TV send the same beacon.
    func testDevicesThatAreNotOurAppleTVsAreIgnored() {
        let readings = readings(["192.168.0.99": [-30, -30, -30], office: [-60, -60, -60]])
        XCTAssertEqual(readings.nearest(among: appleTVs, at: start), "Office TV")
    }

    /// Ethernet and Wi-Fi on one Apple TV must not compete with each other.
    func testTwoAddressesOfOneAppleTVCountAsOne() {
        let both = [office: "Office TV", "192.168.0.19": "Office TV"]
        let readings = readings([office: [-60, -60, -60], "192.168.0.19": [-61, -61, -61]])
        XCTAssertEqual(readings.nearest(among: both, at: start), "Office TV")
    }

    // MARK: - Rounds of listening

    func testAFinishedRoundCountsWhileTheNextOneIsStillListening() {
        var readings = readings([office: [-60, -60, -60]])
        readings.finishRound(at: start)
        readings.heard(kitchen, rssi: -50)
        XCTAssertEqual(readings.nearest(among: appleTVs, at: start.addingTimeInterval(12)), "Office TV")
    }

    func testMovingToAnotherRoomShowsAfterTheNextRound() {
        var readings = readings([office: [-60, -60, -60]])
        readings.finishRound(at: start)
        for _ in 0..<3 { readings.heard(kitchen, rssi: -55) }
        readings.finishRound(at: start.addingTimeInterval(15))
        XCTAssertEqual(readings.nearest(among: appleTVs, at: start.addingTimeInterval(16)), "Kitchen TV")
    }

    func testAnOldRoundIsNotUsed() {
        var readings = readings([office: [-60, -60, -60]])
        readings.finishRound(at: start)
        XCTAssertNil(readings.nearest(among: appleTVs, at: start.addingTimeInterval(BeaconReadings.maxAge + 1)))
    }
}
