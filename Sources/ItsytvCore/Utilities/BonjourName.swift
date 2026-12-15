import Foundation

/// Helpers for handling Bonjour mDNS collision suffixes such as `"Living Room (2)"`.
public enum BonjourName {
    /// Strips a trailing Bonjour collision suffix `" (N)"` where `N >= 2`.
    /// Returns the original string unchanged when no collision suffix is present.
    public static func baseName(of name: String) -> String {
        guard name.hasSuffix(")"),
              let openRange = name.range(of: " (", options: .backwards),
              openRange.lowerBound > name.startIndex else {
            return name
        }

        let numberStart = openRange.upperBound
        let numberEnd = name.index(before: name.endIndex)
        let digits = name[numberStart..<numberEnd]
        guard !digits.isEmpty,
              digits.allSatisfy(\.isASCII),
              let number = Int(digits),
              number >= 2,
              String(number) == digits else {
            return name
        }

        return String(name[..<openRange.lowerBound])
    }

    /// Whether two Bonjour service names refer to the same base name (either exact match
    /// or differing only by a Bonjour `" (N)"` collision suffix).
    public static func matches(_ lhs: String, _ rhs: String) -> Bool {
        lhs == rhs || baseName(of: lhs) == baseName(of: rhs)
    }

    /// Returns stored device IDs that could hold credentials for `deviceID` after a Bonjour
    /// collision rename (e.g. `"Living Room"` ↔ `"Living Room (2)"`), excluding exact `deviceID`.
    /// Prefers the bare base name first, followed by any suffixed variants in sorted order.
    public static func fallbackCandidateIDs(for deviceID: String, among existingIDs: [String]) -> [String] {
        let base = baseName(of: deviceID)
        let matching = existingIDs.filter { $0 != deviceID && baseName(of: $0) == base }
        return matching.sorted { lhs, rhs in
            if lhs == base && rhs != base { return true }
            if rhs == base && lhs != base { return false }
            return lhs < rhs
        }
    }
}
