import Foundation

/// The "AirPlay target" message an Apple TV broadcasts over Bluetooth LE. It carries the Apple TV's
/// IPv4 address, which says which of the Apple TVs found over Bonjour a signal comes from.
///
/// Not documented by Apple. Layout as in https://github.com/furiousMAC/continuity: Apple's company
/// identifier, then messages of type, length and payload. This one is type 0x09, its payload flags,
/// a seed, four address bytes and, on newer models, a port.
struct AirPlayBeacon: Equatable {
    let address: String

    private static let appleCompanyID: [UInt8] = [0x4C, 0x00]
    private static let airPlayTarget: UInt8 = 0x09

    init?(manufacturerData: Data) {
        let bytes = [UInt8](manufacturerData)
        guard bytes.starts(with: Self.appleCompanyID) else { return nil }

        var index = Self.appleCompanyID.count
        while index + 1 < bytes.count {
            let type = bytes[index]
            let start = index + 2
            let end = start + Int(bytes[index + 1])
            guard end <= bytes.count else { return nil }
            if type == Self.airPlayTarget {
                guard end - start >= 6 else { return nil }
                address = bytes[(start + 2)..<(start + 6)].map(String.init).joined(separator: ".")
                return
            }
            index = end
        }
        return nil
    }
}

/// Reads the socket addresses Bonjour resolves (`NetService.addresses`).
enum SocketAddress {
    /// The dotted IPv4 address in a `sockaddr_in`; nil for IPv6.
    static func ipv4(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, bytes[1] == UInt8(AF_INET) else { return nil }
        return bytes[4..<8].map(String.init).joined(separator: ".")
    }
}
