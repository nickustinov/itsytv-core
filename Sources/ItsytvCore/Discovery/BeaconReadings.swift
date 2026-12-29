import Foundation

/// Signal strengths heard from Apple TV beacons, collected in rounds, and which Apple TV they make
/// the nearest.
///
/// Signal strength jumps around, so each Apple TV counts with its median, and the nearest one has
/// to lead clearly. Between two similar signals there is no nearest.
struct BeaconReadings {
    /// Signals an Apple TV needs in a round to count.
    static let minimumSignals = 3
    /// How much stronger (dB) the nearest has to be than the next one.
    static let clearLead = 8
    /// How long a finished round is used.
    static let maxAge: TimeInterval = 30
    /// What CoreBluetooth reports when it has no reading.
    private static let noReading = 127

    private var listening: [String: [Int]] = [:]
    private var finished: (strengths: [String: Int], at: Date)?

    mutating func heard(_ address: String, rssi: Int) {
        guard rssi != Self.noReading else { return }
        listening[address, default: []].append(rssi)
    }

    mutating func finishRound(at date: Date) {
        finished = (Self.medians(listening), date)
        listening = [:]
    }

    /// Median strength per address: the last finished round, or the first one while it's still going.
    func strengths(at now: Date) -> [String: Int] {
        guard let finished else { return Self.medians(listening) }
        return now.timeIntervalSince(finished.at) <= Self.maxAge ? finished.strengths : [:]
    }

    /// - Parameter appleTVs: Apple TV by address. Macs, speakers and other people's Apple TVs send
    ///   the same beacon, so only these count.
    func nearest(among appleTVs: [String: String], at now: Date) -> String? {
        var strongest: [String: Int] = [:]
        for (address, strength) in strengths(at: now) {
            guard let appleTV = appleTVs[address] else { continue }
            strongest[appleTV] = max(strength, strongest[appleTV] ?? .min)
        }
        let ranked = strongest.sorted { $0.value > $1.value }
        guard let first = ranked.first else { return nil }
        if ranked.count > 1, first.value - ranked[1].value < Self.clearLead { return nil }
        return first.key
    }

    private static func medians(_ signals: [String: [Int]]) -> [String: Int] {
        signals
            .filter { $0.value.count >= minimumSignals }
            .mapValues { $0.sorted()[$0.count / 2] }
    }
}
