/// Parsed IPv4 or IPv6 address used to enforce RFC 6890 and RFC 9637 global
/// routability before a remote Web Ask connection is opened.
public enum AskWebIPAddress: Equatable, Hashable, Sendable {
    case ipv4(UInt32)
    case ipv6(high: UInt64, low: UInt64)

    public init(ipv4 first: UInt8, _ second: UInt8, _ third: UInt8, _ fourth: UInt8) {
        let value = (UInt32(first) << 24)
            | (UInt32(second) << 16)
            | (UInt32(third) << 8)
            | UInt32(fourth)
        self = .ipv4(value)
    }

    public init?(ipv4Bytes bytes: [UInt8]) {
        guard bytes.count == 4 else { return nil }
        self = .init(ipv4: bytes[0], bytes[1], bytes[2], bytes[3])
    }

    public init?(ipv6Bytes bytes: [UInt8]) {
        guard bytes.count == 16 else { return nil }
        var high: UInt64 = 0
        var low: UInt64 = 0
        for index in 0..<8 {
            high = (high << 8) | UInt64(bytes[index])
            low = (low << 8) | UInt64(bytes[index + 8])
        }
        self = .ipv6(high: high, low: low)
    }

    /// Raw network-byte-order octets (4 bytes for IPv4, 16 bytes for IPv6).
    public var bytes: [UInt8] {
        switch self {
        case .ipv4(let value):
            return [
                UInt8((value >> 24) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8(value & 0xFF)
            ]
        case .ipv6(let high, let low):
            var result = [UInt8](repeating: 0, count: 16)
            for index in 0..<8 {
                let shift = UInt64((7 - index) * 8)
                result[index] = UInt8((high >> shift) & 0xFF)
                result[index + 8] = UInt8((low >> shift) & 0xFF)
            }
            return result
        }
    }

    /// Address to dial: unwraps IPv4-mapped IPv6 (`::ffff:0:0/96`) to IPv4 so
    /// connections avoid dual-stack quirks, while keeping NAT64 (`64:ff9b::/96`)
    /// as IPv6 so DNS64/NAT64 networks stay reachable.
    public var connectionAddress: AskWebIPAddress {
        switch self {
        case .ipv4:
            return self
        case .ipv6(let high, let low):
            if Self.isIPv4Mapped(high: high, low: low) {
                return .ipv4(UInt32(truncatingIfNeeded: low))
            }
            return self
        }
    }

    /// Returns `true` only for globally routable unicast addresses under
    /// RFC 6890 and RFC 9637. All ambiguous or reserved ranges fail closed.
    public var isGloballyRoutable: Bool {
        switch self {
        case .ipv4(let value):
            return Self.isGloballyRoutableIPv4(value)
        case .ipv6(let high, let low):
            return Self.isGloballyRoutableIPv6(high: high, low: low)
        }
    }

    private static let blockedIPv4Prefixes: [(mask: UInt32, prefix: UInt32)] = [
        (0xFF00_0000, 0x0000_0000), // 0.0.0.0/8 (unspecified / "this network")
        (0xFF00_0000, 0x0A00_0000), // 10.0.0.0/8 (RFC 1918)
        (0xFFC0_0000, 0x6440_0000), // 100.64.0.0/10 (RFC 6598 CGNAT)
        (0xFF00_0000, 0x7F00_0000), // 127.0.0.0/8 (loopback)
        (0xFFFF_0000, 0xA9FE_0000), // 169.254.0.0/16 (link-local / cloud metadata)
        (0xFFF0_0000, 0xAC10_0000), // 172.16.0.0/12 (RFC 1918)
        (0xFFFF_FF00, 0xC000_0000), // 192.0.0.0/24 (IETF protocol assignments)
        (0xFFFF_FF00, 0xC000_0200), // 192.0.2.0/24 (TEST-NET-1)
        (0xFFFF_FF00, 0xC058_6300), // 192.88.99.0/24 (deprecated 6to4 relay)
        (0xFFFF_0000, 0xC0A8_0000), // 192.168.0.0/16 (RFC 1918)
        (0xFFFE_0000, 0xC612_0000), // 198.18.0.0/15 (benchmarking)
        (0xFFFF_FF00, 0xC633_6400), // 198.51.100.0/24 (TEST-NET-2)
        (0xFFFF_FF00, 0xCB00_7100), // 203.0.113.0/24 (TEST-NET-3)
        (0xF000_0000, 0xE000_0000), // 224.0.0.0/4 (multicast)
        (0xF000_0000, 0xF000_0000) // 240.0.0.0/4 (reserved + 255.255.255.255)
    ]

    private static let blockedGlobalIPv6HighPrefixes: [(mask: UInt64, prefix: UInt64)] = [
        (0xFFFF_FE00_0000_0000, 0x2001_0000_0000_0000), // 2001::/23 (IETF protocol, Teredo, ORCHID)
        (0xFFFF_FFFF_0000_0000, 0x2001_0DB8_0000_0000), // 2001:db8::/32 (documentation)
        (0xFFFF_0000_0000_0000, 0x2002_0000_0000_0000), // 2002::/16 (6to4)
        (0xFFFF_F000_0000_0000, 0x3FFF_0000_0000_0000) // 3fff::/20 (RFC 9637 documentation)
    ]

    private static func isGloballyRoutableIPv4(_ value: UInt32) -> Bool {
        !blockedIPv4Prefixes.contains { (value & $0.mask) == $0.prefix }
    }

    private static func isGloballyRoutableIPv6(high: UInt64, low: UInt64) -> Bool {
        if isIPv4Mapped(high: high, low: low) {
            return isGloballyRoutableIPv4(UInt32(truncatingIfNeeded: low))
        }
        // NAT64 well-known prefix (64:ff9b::/96, RFC 6052) embeds an IPv4 address.
        if high == 0x0064_FF9B_0000_0000 && (low >> 32) == 0 {
            return isGloballyRoutableIPv4(UInt32(truncatingIfNeeded: low))
        }
        // NAT64 local-use prefix (64:ff9b:1::/48) is never globally routable.
        if (high & 0xFFFF_FFFF_FFFF_0000) == 0x0064_FF9B_0001_0000 {
            return false
        }
        // Only global unicast space (2000::/3) is admitted; everything else fails closed.
        guard (high & 0xE000_0000_0000_0000) == 0x2000_0000_0000_0000 else {
            return false
        }
        return !blockedGlobalIPv6HighPrefixes.contains { (high & $0.mask) == $0.prefix }
    }

    private static func isIPv4Mapped(high: UInt64, low: UInt64) -> Bool {
        high == 0 && (low >> 32) == 0x0000_FFFF
    }
}
