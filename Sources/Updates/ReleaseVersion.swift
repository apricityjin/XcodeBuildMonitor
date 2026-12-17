import Foundation

/// SemVer precedence; two-component versions are normalized for the app's 1.0-style version.
struct ReleaseVersion: Comparable, Sendable {
    private let core: [String]
    let prerelease: [String]

    init?(_ value: String) {
        let version = value.hasPrefix("v") || value.hasPrefix("V") ? String(value.dropFirst()) : value
        let metadata = version.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = metadata.first else { return nil }
        if metadata.count == 2, !Self.validIdentifiers(metadata[1], allowLeadingZeros: true) { return nil }

        let chunks = first.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let base = chunks.first else { return nil }
        let numbers = base.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(numbers.count),
              numbers.allSatisfy({ Self.isDigits($0) && Self.hasValidLeadingDigit($0) }) else { return nil }
        if chunks.count == 2 {
            guard Self.validIdentifiers(chunks[1], allowLeadingZeros: false) else { return nil }
            prerelease = chunks[1].split(separator: ".").map(String.init)
        } else {
            prerelease = []
        }
        core = numbers.map(String.init) + (numbers.count == 2 ? ["0"] : [])
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        for (left, right) in zip(lhs.core, rhs.core) where left != right {
            return numberIsLess(left, right)
        }
        if lhs.prerelease.isEmpty != rhs.prerelease.isEmpty { return !lhs.prerelease.isEmpty }
        for (left, right) in zip(lhs.prerelease, rhs.prerelease) where left != right {
            let leftNumeric = isDigits(left)
            let rightNumeric = isDigits(right)
            if leftNumeric != rightNumeric { return leftNumeric }
            return leftNumeric ? numberIsLess(left, right) : left < right
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    private static func numberIsLess(_ left: String, _ right: String) -> Bool {
        left.count == right.count ? left < right : left.count < right.count
    }

    private static func hasValidLeadingDigit<S: StringProtocol>(_ value: S) -> Bool {
        value.count == 1 || value.first != "0"
    }

    private static func isDigits<S: StringProtocol>(_ value: S) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func validIdentifiers(_ field: Substring, allowLeadingZeros: Bool) -> Bool {
        field.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { identifier in
            !identifier.isEmpty && identifier.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
            } && (allowLeadingZeros || !isDigits(identifier) || hasValidLeadingDigit(identifier))
        }
    }
}
