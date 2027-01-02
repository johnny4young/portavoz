@testable import IntegrationsKit
import XCTest

final class AskWebPublicAddressTests: XCTestCase {
    /// First and last address of each blocked range.
    func testLocalAndReservedAddressesAreNotPublic() {
        for address in [
            "0.0.0.0", "0.255.255.255", "10.0.0.0", "10.255.255.255",
            "100.64.0.0", "100.127.255.255", "127.0.0.1", "127.255.255.255",
            "169.254.0.0", "169.254.169.254", "172.16.0.0", "172.31.255.255",
            "192.0.0.1", "192.0.2.1", "192.88.99.1", "192.168.0.0", "192.168.255.255",
            "198.19.0.0", "198.19.249.2", "198.51.100.1", "203.0.113.1", "224.0.0.1", "240.0.0.1", "255.255.255.255",
            "::", "::1", "fc00:4000::1", "fd00::1", "fdff::1", "fe80::1", "fe80::1%lo0", "ff02::1",
            "::ffff:127.0.0.1", "::ffff:192.168.1.1", "::127.0.0.1",
            "64:ff9b::10.0.0.1", "64:ff9b::a9fe:a9fe", "64:ff9b:1::1",
            "2001::1", "2001:1ff::1", "2001:db8::1", "2002:7f00:1::1", "3fff::1", "3fff:fff::1",
            "", "example.com"
        ] {
            XCTAssertFalse(AskWebPublicAddress.isPublic(address), address)
        }
    }

    /// The neighbours of those ranges, so a prefix that is one bit short fails.
    func testPublicAddressesArePublic() {
        for address in [
            "1.1.1.1", "9.255.255.255", "11.0.0.0", "100.63.255.255", "100.128.0.0",
            "126.255.255.255", "128.0.0.0", "169.253.255.255", "169.255.0.0",
            "172.15.255.255", "172.32.0.0", "192.0.1.1", "192.167.255.255", "192.169.0.0",
            "223.255.255.255", "198.18.0.1", "198.18.255.255", "198.20.0.0", "fc00::1", "fc00:3fff::1",
            "::ffff:1.1.1.1", "64:ff9b::1.1.1.1",
            "2001:200::1", "2001:db7::1", "2003::1", "2606:4700::1111", "3fff:1000::1"
        ] {
            XCTAssertTrue(AskWebPublicAddress.isPublic(address), address)
        }
    }

    func testEveryPeerMustBePublicUnlessAProxyChoseTheRoute() {
        typealias Peer = AskWebPeerObserver.Peer
        let publicPeer = Peer(address: "1.1.1.1", isProxy: false)
        let localPeer = Peer(address: "192.168.1.1", isProxy: false)

        XCTAssertTrue(AskWebPeerObserver.arePublic([publicPeer]))
        XCTAssertTrue(AskWebPeerObserver.arePublic([Peer(address: "127.0.0.1", isProxy: true)]))
        XCTAssertFalse(AskWebPeerObserver.arePublic([publicPeer, localPeer]))
        XCTAssertFalse(AskWebPeerObserver.arePublic([Peer(address: nil, isProxy: false)]))
        XCTAssertFalse(AskWebPeerObserver.arePublic([]))
    }

    func testProxyIsReadFromTheSettingsThatApplyToTheLink() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/page"))
        let https: [String: Any] = ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 8080]
        let cases: [(name: String, settings: [String: Any], expected: Bool)] = [
            ("none", [:], false),
            ("HTTPS", https, true),
            ("excluded host", https.merging(["ExceptionsList": ["example.com"]]) { $1 }, false),
            ("SOCKS", ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 1080], true),
            ("PAC", ["ProxyAutoConfigEnable": 1, "ProxyAutoConfigURLString": "http://127.0.0.1/p.pac"], true)
        ]
        for item in cases {
            XCTAssertEqual(
                AskWebPublicAddress.usesProxy(for: url, settings: item.settings as CFDictionary),
                item.expected, item.name)
        }
    }

    func testSystemLookupReturnsNumericAddresses() async {
        let addresses = await AskWebPublicAddress.systemAddresses(of: "localhost")
        XCTAssertTrue(addresses.contains("127.0.0.1"), "\(addresses)")
        XCTAssertFalse(addresses.contains(where: AskWebPublicAddress.isPublic), "\(addresses)")
    }
}
