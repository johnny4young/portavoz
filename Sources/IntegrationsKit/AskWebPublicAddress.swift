import CFNetwork
import Darwin
import Foundation
import Network
import os
import PortavozCore

/// Keeps remote Web Ask on the public Internet. A name is checked before the
/// request, and the connected peer is checked before its response is used,
/// because DNS can answer differently the second time.
enum AskWebPublicAddress {
    /// True when the system sends this URL to a proxy, which then resolves the
    /// name. A PAC script counts as one: if it picks a direct route, the peer
    /// check still applies.
    static func usesSystemProxy(for url: URL) -> Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() else { return false }
        return usesProxy(for: url, settings: settings)
    }

    static func usesProxy(for url: URL, settings: CFDictionary) -> Bool {
        let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]]
        guard let type = proxies?.first?[kCFProxyTypeKey as String] as? String else { return false }
        return type != kCFProxyTypeNone as String
    }

    /// Empty when the name does not resolve in the time a page request gets.
    static func systemAddresses(of host: String) async -> [String] {
        // `getaddrinfo` cannot be cancelled; iterating a stream can.
        let (results, continuation) = AsyncStream<[String]>.makeStream()
        let queue = DispatchQueue.global(qos: .userInitiated)
        queue.async {
            continuation.yield(lookUp(host))
            continuation.finish()
        }
        queue.asyncAfter(deadline: .now() + 8) { continuation.finish() }
        for await addresses in results { return addresses }
        return []
    }

    private static func lookUp(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var head: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &head) == 0 else { return [] }
        defer { freeaddrinfo(head) }
        var addresses: [String] = []
        var next = head
        while let entry = next?.pointee {
            next = entry.ai_next
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                entry.ai_addr, entry.ai_addrlen,
                &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            addresses.append(name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
        }
        return addresses
    }

    /// False for anything that is not a globally routable unicast address.
    static func isPublic(_ address: String) -> Bool {
        if let ipv4 = IPv4Address(address) { return isPublicIPv4(ipv4.rawValue) }
        guard let ipv6 = IPv6Address(address) else { return false }
        let bytes = ipv6.rawValue
        // IPv4-mapped and NAT64 addresses reach the IPv4 host in their last four bytes.
        let embedsIPv4 = [ipv4Mapped, nat64].contains { bytes.starts(with: $0) }
        if embedsIPv4 { return isPublicIPv4(bytes.suffix(4)) }
        if matches(bytes, fakeIPv6, bits: 18) { return true }
        return matches(bytes, [0x20], bits: 3)
            && !reservedIPv6.contains { matches(bytes, $0.prefix, bits: $0.bits) }
    }

    private static func isPublicIPv4(_ bytes: Data) -> Bool {
        !reservedIPv4.contains { matches(bytes, $0.prefix, bits: $0.bits) }
    }

    private static func matches(_ bytes: Data, _ prefix: [UInt8], bits: Int) -> Bool {
        zip(bytes, prefix).enumerated().allSatisfy { index, pair in
            let unused = max(0, (index + 1) * 8 - bits)
            return (pair.0 ^ pair.1) >> UInt8(unused) == 0
        }
    }

    private static let ipv4Mapped = [UInt8](repeating: 0, count: 10) + [0xFF, 0xFF]
    private static let nat64: [UInt8] = [0x00, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0]

    /// VPN clients answer every name from fc00::/18 or 198.18.0.0/16 and route by
    /// name. Real unique-local networks use fd00::/8.
    private static let fakeIPv6: [UInt8] = [0xFC, 0x00, 0x00]

    /// Half of the benchmarking range, 198.18.0.0/16, is left out on purpose.
    private static let reservedIPv4: [(prefix: [UInt8], bits: Int)] = [
        ([0], 8), // this network
        ([10], 8), // private
        ([100, 64], 10), // carrier-grade NAT
        ([127], 8), // loopback
        ([169, 254], 16), // link-local, cloud metadata
        ([172, 16], 12), // private
        ([192, 0, 0], 24), // protocol assignments
        ([192, 0, 2], 24), // documentation
        ([192, 88, 99], 24), // 6to4 relay
        ([192, 168], 16), // private
        ([198, 19], 16), // benchmarking, used by local virtual machines
        ([198, 51, 100], 24), // documentation
        ([203, 0, 113], 24), // documentation
        ([224], 3) // multicast, reserved, broadcast
    ]

    /// Exceptions inside 2000::/3, the only global unicast space.
    private static let reservedIPv6: [(prefix: [UInt8], bits: Int)] = [
        ([0x20, 0x01, 0x00], 23), // protocol assignments, Teredo
        ([0x20, 0x01, 0x0D, 0xB8], 32), // documentation
        ([0x20, 0x02], 16), // 6to4
        ([0x3F, 0xFF, 0x00], 20) // documentation
    ]
}

/// Blocks redirects like every egress request and remembers who answered.
final class AskWebPeerObserver: DataEgressRedirectBlocker, @unchecked Sendable {
    struct Peer: Equatable {
        let address: String?
        let isProxy: Bool
    }

    private let peers = OSAllocatedUnfairLock<[Peer]>(initialState: [])

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        let observed = metrics.transactionMetrics
            .filter { $0.resourceFetchType != .localCache }
            .map { Peer(address: $0.remoteAddress, isProxy: $0.isProxyConnection) }
        peers.withLock { $0 = observed }
    }

    /// URLSession delivers the metrics before it ends the body, so read this after it.
    func requirePublicPeers() throws {
        guard Self.arePublic(peers.withLock { $0 }) else {
            throw AskWebRetrievalError.blockedURL
        }
    }

    /// A proxy's own address says nothing about the page, and the proxy chose the route.
    static func arePublic(_ peers: [Peer]) -> Bool {
        !peers.isEmpty && peers.allSatisfy {
            $0.isProxy || $0.address.map(AskWebPublicAddress.isPublic) == true
        }
    }
}
