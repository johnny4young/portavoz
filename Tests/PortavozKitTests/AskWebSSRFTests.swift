import Darwin
import Foundation
@testable import IntegrationsKit
import Network
import os
import PortavozCore
import Security
import XCTest

final class AskWebSSRFTests: XCTestCase {
    func testIPAddressClassifierRejectsAllNonGlobalRangesAndAllowsPublic() {
        let blocked: [AskWebIPAddress] = [
            .init(ipv4: 0, 0, 0, 0),
            .init(ipv4: 0, 1, 2, 3),
            .init(ipv4: 10, 0, 0, 1),
            .init(ipv4: 100, 64, 0, 1),
            .init(ipv4: 100, 127, 255, 254),
            .init(ipv4: 127, 0, 0, 1),
            .init(ipv4: 127, 255, 255, 254),
            .init(ipv4: 169, 254, 169, 254),
            .init(ipv4: 172, 16, 0, 0),
            .init(ipv4: 172, 31, 255, 255),
            .init(ipv4: 192, 0, 0, 1),
            .init(ipv4: 192, 0, 2, 1),
            .init(ipv4: 192, 88, 99, 1),
            .init(ipv4: 192, 168, 0, 1),
            .init(ipv4: 198, 18, 0, 1),
            .init(ipv4: 198, 19, 255, 254),
            .init(ipv4: 198, 51, 100, 1),
            .init(ipv4: 203, 0, 113, 1),
            .init(ipv4: 224, 0, 0, 1),
            .init(ipv4: 240, 0, 0, 1),
            .init(ipv4: 255, 255, 255, 255),
            ipv6("::"),
            ipv6("::1"),
            ipv6("100::1"),
            ipv6("fc00::1"),
            ipv6("fd12:3456:789a::1"),
            ipv6("fe80::1"),
            ipv6("fec0::1"),
            ipv6("ff02::1"),
            ipv6("::ffff:127.0.0.1"),
            ipv6("::ffff:169.254.169.254"),
            ipv6("::ffff:10.0.0.1"),
            ipv6("64:ff9b::127.0.0.1"),
            ipv6("64:ff9b::169.254.169.254"),
            ipv6("64:ff9b:1::93.184.216.34"),
            ipv6("2001::1"),
            ipv6("2001:2::1"),
            ipv6("2001:10::1"),
            ipv6("2001:20::1"),
            ipv6("2001:1ff::1"),
            ipv6("2001:db8::1"),
            ipv6("2002:7f00:0001::"),
            ipv6("3fff::1"),
            ipv6("3fff:0fff:ffff::1"),
            ipv6("4000::1"),
        ]
        for address in blocked {
            XCTAssertFalse(address.isGloballyRoutable, "expected blocked: \(address)")
        }

        let allowed: [AskWebIPAddress] = [
            .init(ipv4: 1, 1, 1, 1),
            .init(ipv4: 8, 8, 8, 8),
            .init(ipv4: 93, 184, 216, 34),
            .init(ipv4: 100, 63, 255, 255),
            .init(ipv4: 100, 128, 0, 0),
            .init(ipv4: 172, 15, 255, 255),
            .init(ipv4: 172, 32, 0, 0),
            .init(ipv4: 198, 17, 255, 255),
            .init(ipv4: 198, 20, 0, 0),
            ipv6("2606:2800:220:1:248:1893:25c8:1946"),
            ipv6("2001:200::1"),
            ipv6("2001:4860:4860::8888"),
            ipv6("3fff:1000::1"),
            ipv6("::ffff:93.184.216.34"),
            ipv6("64:ff9b::93.184.216.34"),
        ]
        for address in allowed {
            XCTAssertTrue(address.isGloballyRoutable, "expected allowed: \(address)")
        }

        XCTAssertEqual(
            ipv6("::ffff:93.184.216.34").connectionAddress,
            .init(ipv4: 93, 184, 216, 34))
        XCTAssertEqual(
            ipv6("64:ff9b::93.184.216.34").connectionAddress,
            ipv6("64:ff9b::93.184.216.34"))
    }

    func testAskWebURLValidatorEnforcesStrictASCIILDH() throws {
        for accepted in [
            "https://example.com/article",
            "https://xn--mnchen-3ya.de/article",
            "https://example.com./article",
            "https://a-1.example.co/path",
        ] {
            XCTAssertNoThrow(
                try AskWebURLValidator.validate(XCTUnwrap(URL(string: accepted)), policy: .publicHTTPS),
                accepted)
        }
        let longLabel = String(repeating: "a", count: 64)
        let longHost = Array(repeating: String(repeating: "a", count: 60), count: 5).joined(separator: ".")
        for rejected in [
            "https://127.0.0.1%00.example.com/article",
            "https://a..b.example.com/article",
            "https://.example.com/article",
            "https://-bad.example.com/article",
            "https://bad-.example.com/article",
            "https://münchen.de/article",
            "https://\(longLabel).example.com/article",
            "https://\(longHost)/article",
            "https://bad_host.example.com/article",
            "https://example.com../article",
        ] {
            XCTAssertThrowsError(
                try AskWebURLValidator.validate(XCTUnwrap(URL(string: rejected)), policy: .publicHTTPS),
                rejected
            ) { error in
                XCTAssertEqual(error as? AskWebRetrievalError, .blockedURL, rejected)
            }
        }
    }

    func testGatewayRejectsPublicHostnameResolvingToPrivateOrMixedAddresses() async throws {
        let cases: [[AskWebIPAddress]] = [
            [.init(ipv4: 127, 0, 0, 1)],
            [.init(ipv4: 169, 254, 169, 254)],
            [.init(ipv4: 10, 0, 0, 1)],
            [ipv6("::1")],
            [ipv6("fc00::1")],
            [ipv6("fe80::1")],
            [ipv6("::ffff:127.0.0.1")],
            [ipv6("64:ff9b::127.0.0.1")],
            [.init(ipv4: 93, 184, 216, 34), .init(ipv4: 127, 0, 0, 1)],
            [ipv6("2606:2800:220:1:248:1893:25c8:1946"), ipv6("::1")],
        ]
        for addresses in cases {
            let events = EventTimeline()
            let resolver = FakeHostResolver(responses: [.success(addresses)])
            let transport = FakePinnedTransport(events: events)
            let recorder = FakeReceiptRecorder(events: events)
            let gateway = URLSessionDataEgressGateway(
                receiptRecorder: recorder,
                webHostResolver: resolver,
                pinnedWebTransport: transport)
            let retriever = URLSessionAskWebSourceRetrieval(gateway: gateway, policy: .publicHTTPS)
            do {
                _ = try await retriever.retrieve(XCTUnwrap(URL(string: "https://rebind.example/secret")))
                XCTFail("expected blockedURL for \(addresses)")
            } catch {
                XCTAssertEqual(error as? AskWebRetrievalError, .blockedURL, "\(addresses)")
            }
            XCTAssertEqual(resolver.callCount, 1)
            XCTAssertTrue(events.snapshot.isEmpty, "expected zero receipts and transport calls for \(addresses)")
        }
    }

    func testGatewayResolvesOncePinsIPAndSharesDeadline() async throws {
        let events = EventTimeline()
        let publicIP = AskWebIPAddress(ipv4: 93, 184, 216, 34)
        let resolver = FakeHostResolver(responses: [
            .success([publicIP]),
            .success([.init(ipv4: 127, 0, 0, 1)]),
        ])
        let transport = FakePinnedTransport(events: events)
        let recorder = FakeReceiptRecorder(events: events)
        let gateway = URLSessionDataEgressGateway(
            receiptRecorder: recorder,
            webHostResolver: resolver,
            pinnedWebTransport: transport)
        let retriever = URLSessionAskWebSourceRetrieval(gateway: gateway, policy: .publicHTTPS)

        let citation = try await retriever.retrieve(XCTUnwrap(URL(string: "https://example.com./article")))
        XCTAssertTrue(citation.text.contains("Pinned OK"))
        XCTAssertEqual(resolver.callCount, 1)
        XCTAssertEqual(resolver.lastHost, "example.com")
        XCTAssertEqual(transport.lastHostname, "example.com")
        XCTAssertEqual(transport.lastAddresses, [publicIP])
        XCTAssertEqual(events.snapshot, ["receipt:example.com.:remote", "transport:example.com"])

        // Hung non-cancelling resolver trips the shared deadline without waiting forever.
        let hungResolver = HungHostResolver()
        let hungGateway = URLSessionDataEgressGateway(
            receiptRecorder: recorder,
            webHostResolver: hungResolver,
            pinnedWebTransport: transport)
        var shortRequest = URLRequest(url: try XCTUnwrap(URL(string: "https://slow.example/a")))
        shortRequest.httpMethod = "GET"
        shortRequest.timeoutInterval = 0.2
        let metadata = DataEgressRequest(
            operation: .webSourceRetrieval,
            destination: DataEgressDestination(url: try XCTUnwrap(shortRequest.url)),
            dataClassification: .publicWebSourceRequest,
            meetingID: nil,
            consentSource: .explicitWebAsk,
            providerDisclosure: DataEgressProviderDisclosure(providerID: "slow.example"))
        let started = ContinuousClock.now
        do {
            _ = try await hungGateway.perform(shortRequest, metadata: metadata)
            XCTFail("expected timeout error")
        } catch {
            XCTAssertEqual(error as? AskWebRetrievalError, .transport)
        }
        XCTAssertLessThan(started.duration(to: .now), .seconds(2))

        // Task cancellation unwinds promptly even when the resolver ignores cancellation.
        let cancelTask = Task {
            let url = URL(string: "https://slow.example/cancel")!
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 8
            let meta = DataEgressRequest(
                operation: .webSourceRetrieval,
                destination: DataEgressDestination(url: url),
                dataClassification: .publicWebSourceRequest,
                meetingID: nil,
                consentSource: .explicitWebAsk,
                providerDisclosure: DataEgressProviderDisclosure(providerID: "slow.example"))
            return try await hungGateway.perform(req, metadata: meta)
        }
        try await Task.sleep(for: .milliseconds(50))
        let cancelStart = ContinuousClock.now
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
            XCTFail("expected CancellationError")
        } catch {
            XCTAssertTrue(error is CancellationError, "unexpected: \(error)")
        }
        XCTAssertLessThan(cancelStart.duration(to: .now), .seconds(2))

        // Huge finite timeoutInterval clamps safely without Int overflow.
        let hugeTimeoutTransport = FakePinnedTransport(events: EventTimeline())
        let hugeGateway = URLSessionDataEgressGateway(
            receiptRecorder: recorder,
            webHostResolver: FakeHostResolver(responses: [.success([publicIP])]),
            pinnedWebTransport: hugeTimeoutTransport)
        var hugeRequest = URLRequest(url: try XCTUnwrap(URL(string: "https://example.com/huge-timeout")))
        hugeRequest.httpMethod = "GET"
        hugeRequest.timeoutInterval = 1e100
        let hugeMetadata = DataEgressRequest(
            operation: .webSourceRetrieval,
            destination: DataEgressDestination(url: try XCTUnwrap(hugeRequest.url)),
            dataClassification: .publicWebSourceRequest,
            meetingID: nil,
            consentSource: .explicitWebAsk,
            providerDisclosure: DataEgressProviderDisclosure(providerID: "example.com"))
        _ = try await hugeGateway.perform(hugeRequest, metadata: hugeMetadata)
        let recordedTimeout = try XCTUnwrap(hugeTimeoutTransport.lastTimeout)
        XCTAssertGreaterThan(recordedTimeout, 0)
        XCTAssertLessThanOrEqual(recordedTimeout, 60)
    }

    func testHTTP1CodecFramingEncodingInterimAndSmuggling() throws {
        // Request encoding: bare domain -> '/', percent-encoding preserved.
        let bareURL = try XCTUnwrap(URL(string: "https://example.com"))
        let bareEncoded = String(
            decoding: try AskWebHTTP1Codec.encodeRequest(URLRequest(url: bareURL), hostname: "example.com"),
            as: UTF8.self)
        XCTAssertTrue(bareEncoded.hasPrefix("GET / HTTP/1.1\r\n"))
        XCTAssertTrue(bareEncoded.contains("Host: example.com\r\n"))
        XCTAssertTrue(bareEncoded.contains("Accept-Encoding: identity\r\n"))
        XCTAssertTrue(bareEncoded.contains("Connection: close\r\n"))

        let encodedURL = try XCTUnwrap(URL(string: "https://example.com/a%20b%2Fc?x=1"))
        let pathEncoded = String(
            decoding: try AskWebHTTP1Codec.encodeRequest(URLRequest(url: encodedURL), hostname: "example.com"),
            as: UTF8.self)
        XCTAssertTrue(pathEncoded.hasPrefix("GET /a%20b%2Fc?x=1 HTTP/1.1\r\n"))
        XCTAssertThrowsError(
            try AskWebHTTP1Codec.encodeRequest(URLRequest(url: bareURL), hostname: "example.com\r\nX: y"))

        // 103 Early Hints skipped before 200 OK.
        let hints = "HTTP/1.1 103 Early Hints\r\nLink: </a.css>; rel=preload\r\n\r\n"
            + "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Type: text/plain\r\n\r\nhello"
        let hintsResponse = try decodeAll(hints, max: 1_024)
        XCTAssertEqual(hintsResponse.statusCode, 200)
        XCTAssertEqual(String(decoding: hintsResponse.data, as: UTF8.self), "hello")

        // Rejected interim/encoding/smuggling responses.
        for bad in [
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n\r\n",
            "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 2\r\n\r\nok",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip, chunked\r\n\r\n0\r\n\r\n",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Length: 0\r\n\r\n0\r\n\r\n",
            "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nContent-Length: 3\r\n\r\nok",
            "HTTP/1.1 200 OK\r\nContent-Length: 2\nX: 1\r\n\r\nok",
            String(repeating: "HTTP/1.1 100 Continue\r\n\r\n", count: 6)
                + "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n",
        ] {
            XCTAssertThrowsError(try decodeAll(bad, max: 1_024), bad)
        }

        // Chunked with extension and trailers.
        let chunked = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
            + "5;ext=val\r\nhello\r\n6\r\n world\r\n0\r\nX-Trailer: ok\r\n\r\n"
        let chunkedResponse = try decodeAll(chunked, max: 1_024)
        XCTAssertEqual(String(decoding: chunkedResponse.data, as: UTF8.self), "hello world")

        // Exact cap passes; cap + 1 throws responseTooLarge.
        let cap = 512 * 1_024
        let exactBody = String(repeating: "a", count: cap)
        XCTAssertEqual(
            try decodeAll("HTTP/1.1 200 OK\r\nContent-Length: \(cap)\r\n\r\n\(exactBody)", max: cap).data.count,
            cap)
        XCTAssertThrowsError(
            try decodeAll("HTTP/1.1 200 OK\r\nContent-Length: \(cap + 1)\r\n\r\n\(exactBody)a", max: cap)
        ) { error in
            XCTAssertEqual(error as? DataEgressGatewayError, .responseTooLarge(actualBytes: cap + 1, maximumBytes: cap))
        }

        // Premature EOF fails on Content-Length and chunked; succeeds on EOF-delimited.
        var truncatedFixed = AskWebHTTP1ResponseDecoder(maximumBodyBytes: 1_024)
        _ = try truncatedFixed.append(Data("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc".utf8))
        XCTAssertThrowsError(try truncatedFixed.finishOnEOF())

        var truncatedChunked = AskWebHTTP1ResponseDecoder(maximumBodyBytes: 1_024)
        _ = try truncatedChunked.append(Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhel".utf8))
        XCTAssertThrowsError(try truncatedChunked.finishOnEOF())

        var eofDecoder = AskWebHTTP1ResponseDecoder(maximumBodyBytes: 1_024)
        _ = try eofDecoder.append(Data("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\neof-body".utf8))
        XCTAssertEqual(String(decoding: try eofDecoder.finishOnEOF().data, as: UTF8.self), "eof-body")

        // 204, 304, 302 return immediately (even with keep-alive / trailing data).
        XCTAssertEqual(try decodeAll("HTTP/1.1 204 No Content\r\n\r\n", max: 1_024).statusCode, 204)
        XCTAssertEqual(try decodeAll("HTTP/1.1 304 Not Modified\r\n\r\n", max: 1_024).statusCode, 304)
        let redirect = try decodeAll(
            "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1/admin\r\n\r\n",
            max: 1_024)
        XCTAssertEqual(redirect.statusCode, 302)
        XCTAssertEqual(redirect.headers["location"], "http://127.0.0.1/admin")

        // Oversized headers and trailers fail closed.
        let bigHeader = String(repeating: "x", count: AskWebHTTP1Codec.maximumHeaderBytes + 1)
        XCTAssertThrowsError(try decodeAll("HTTP/1.1 200 OK\r\nX-Big: \(bigHeader)\r\n\r\n", max: 1_024))
        let bigTrailer = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0\r\nX-Big: \(bigHeader)\r\n\r\n"
        XCTAssertThrowsError(try decodeAll(bigTrailer, max: 1_024))

        // Chunk-size line cap, cumulative extension budget, and control-byte rejection.
        let bigChunkExt = String(repeating: "e", count: AskWebHTTP1Codec.maximumHeaderBytes + 1)
        let bigChunkLine = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0;\(bigChunkExt)\r\n\r\n"
        XCTAssertThrowsError(try decodeAll(bigChunkLine, max: 1_024))
        let halfChunkExt = String(repeating: "e", count: (AskWebHTTP1Codec.maximumHeaderBytes / 2) + 10)
        let cumulativeChunkLines = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
            + "1;\(halfChunkExt)\r\na\r\n1;\(halfChunkExt)\r\nb\r\n0\r\n\r\n"
        XCTAssertThrowsError(try decodeAll(cumulativeChunkLines, max: 1_024))
        for badExt in [
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1;ext=\nval\r\na\r\n0\r\n\r\n",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1;ext=\rval\r\na\r\n0\r\n\r\n",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1;ext=\u{00}\r\na\r\n0\r\n\r\n",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1;ext=\u{7F}\r\na\r\n0\r\n\r\n",
        ] {
            XCTAssertThrowsError(try decodeAll(badExt, max: 1_024), badExt)
        }
        let validTabExt = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1;ext=\tval\r\na\r\n0\r\n\r\n"
        XCTAssertEqual(String(decoding: try decodeAll(validTabExt, max: 1_024).data, as: UTF8.self), "a")
    }

    func testNWConnectionTransportLoopbackTLSFailoverTimeoutAndCancellation() async throws {
        let fixture = try LoopbackTLSTestFixture.load()
        let verifyDate = Date(timeIntervalSince1970: 1_800_000_000)

        // Matching hostname succeeds and sends SNI = "example.com".
        let server = try LoopbackHTTPSServer(identity: fixture.identity, mode: .respondOK)
        defer { server.stop() }
        let port = try await server.start()
        let trusted = NWConnectionAskWebTransport(trustAnchors: [fixture.certificate], verifyDate: verifyDate)
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://example.com/page")))
        let response = try await trusted.perform(
            request: request,
            hostname: "example.com",
            port: port,
            addresses: [.init(ipv4: 127, 0, 0, 1)],
            maximumResponseBytes: 64 * 1_024,
            timeout: 5)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(String(decoding: response.data, as: UTF8.self), "Loopback TLS OK")
        XCTAssertEqual(server.observedSNI, "example.com")

        // Wrong hostname fails closed and never falls back to a second address.
        let wrongHostServer = try LoopbackHTTPSServer(identity: fixture.identity, mode: .respondOK)
        defer { wrongHostServer.stop() }
        let wrongPort = try await wrongHostServer.start()
        do {
            _ = try await trusted.perform(
                request: request,
                hostname: "wrong.example.com",
                port: wrongPort,
                addresses: [.init(ipv4: 127, 0, 0, 1), .init(ipv4: 127, 0, 0, 1)],
                maximumResponseBytes: 64 * 1_024,
                timeout: 5)
            XCTFail("expected TLS hostname mismatch failure")
        } catch {
            XCTAssertEqual(error as? AskWebRetrievalError, .transport)
        }
        XCTAssertEqual(wrongHostServer.connectionCount, 1)

        // Default production trust store rejects the self-signed certificate.
        let productionTransport = NWConnectionAskWebTransport()
        do {
            _ = try await productionTransport.perform(
                request: request,
                hostname: "example.com",
                port: port,
                addresses: [.init(ipv4: 127, 0, 0, 1)],
                maximumResponseBytes: 64 * 1_024,
                timeout: 5)
            XCTFail("expected untrusted certificate rejection")
        } catch {
            XCTAssertEqual(error as? AskWebRetrievalError, .transport)
        }

        // Failover from refused IPv6 ::1 to IPv4 127.0.0.1 on the same port.
        let failoverResponse = try await trusted.perform(
            request: request,
            hostname: "example.com",
            port: port,
            addresses: [ipv6("::1"), .init(ipv4: 127, 0, 0, 1)],
            maximumResponseBytes: 64 * 1_024,
            timeout: 5)
        XCTAssertEqual(failoverResponse.statusCode, 200)

        // Silent server times out.
        let silentServer = try LoopbackHTTPSServer(identity: fixture.identity, mode: .silent)
        defer { silentServer.stop() }
        let silentPort = try await silentServer.start()
        let timeoutStart = ContinuousClock.now
        do {
            _ = try await trusted.perform(
                request: request,
                hostname: "example.com",
                port: silentPort,
                addresses: [.init(ipv4: 127, 0, 0, 1)],
                maximumResponseBytes: 64 * 1_024,
                timeout: 0.3)
            XCTFail("expected timeout")
        } catch {
            XCTAssertEqual(error as? AskWebRetrievalError, .transport)
        }
        XCTAssertLessThan(timeoutStart.duration(to: .now), .seconds(3))

        // Huge finite timeout clamps safely without Int overflow.
        let hugeResponse = try await trusted.perform(
            request: request,
            hostname: "example.com",
            port: port,
            addresses: [.init(ipv4: 127, 0, 0, 1)],
            maximumResponseBytes: 64 * 1_024,
            timeout: 1e100)
        XCTAssertEqual(hugeResponse.statusCode, 200)

        // Task cancellation unwinds promptly.
        let cancelTask = Task {
            try await trusted.perform(
                request: request,
                hostname: "example.com",
                port: silentPort,
                addresses: [.init(ipv4: 127, 0, 0, 1)],
                maximumResponseBytes: 64 * 1_024,
                timeout: 8)
        }
        try await Task.sleep(for: .milliseconds(100))
        let cancelStart = ContinuousClock.now
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
            XCTFail("expected CancellationError")
        } catch {
            XCTAssertTrue(error is CancellationError, "unexpected: \(error)")
        }
        XCTAssertLessThan(cancelStart.duration(to: .now), .seconds(3))
    }

    func testSystemHostResolverResolvesLocalhost() async throws {
        let resolver = SystemAskWebHostResolver()
        let addresses = try await resolver.resolve(host: "localhost", port: 443)
        XCTAssertFalse(addresses.isEmpty)
        XCTAssertTrue(addresses.allSatisfy { !$0.isGloballyRoutable })
    }

    private func decodeAll(_ text: String, max: Int) throws -> DataEgressResponse {
        var decoder = AskWebHTTP1ResponseDecoder(maximumBodyBytes: max)
        switch try decoder.append(Data(text.utf8)) {
        case .complete(let response):
            return response
        case .needMoreData:
            return try decoder.finishOnEOF()
        }
    }

    private func ipv6(_ literal: String) -> AskWebIPAddress {
        var address = in6_addr()
        let ok = inet_pton(AF_INET6, literal, &address)
        precondition(ok == 1, "invalid IPv6 literal: \(literal)")
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        return AskWebIPAddress(ipv6Bytes: bytes)!
    }
}

private final class EventTimeline: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [String]())
    func append(_ entry: String) { lock.withLock { $0.append(entry) } }
    var snapshot: [String] { lock.withLock { $0 } }
}

private final class FakeHostResolver: AskWebHostResolving, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: (responses: [Result<[AskWebIPAddress], any Error>](), count: 0, lastHost: ""))

    init(responses: [Result<[AskWebIPAddress], any Error>]) {
        self.lock.withLock { $0.responses = responses }
    }

    var callCount: Int { lock.withLock { $0.count } }
    var lastHost: String { lock.withLock { $0.lastHost } }

    func resolve(host: String, port: UInt16) async throws -> [AskWebIPAddress] {
        let result: Result<[AskWebIPAddress], any Error> = lock.withLock { state in
            let index = min(state.count, max(0, state.responses.count - 1))
            state.count += 1
            state.lastHost = host
            return state.responses[index]
        }
        return try result.get()
    }
}

private struct HungHostResolver: AskWebHostResolving {
    func resolve(host: String, port: UInt16) async throws -> [AskWebIPAddress] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[AskWebIPAddress], any Error>) in
            // Ignores task cancellation and finishes well after the test deadline/cancel assertions.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4) {
                continuation.resume(throwing: AskWebRetrievalError.transport)
            }
        }
    }
}

private final class FakePinnedTransport: AskWebPinnedTransport, @unchecked Sendable {
    private let events: EventTimeline
    private let lock = OSAllocatedUnfairLock(
        initialState: (hostname: "", addresses: [AskWebIPAddress](), timeout: TimeInterval?.none))

    init(events: EventTimeline) { self.events = events }

    var lastHostname: String { lock.withLock { $0.hostname } }
    var lastAddresses: [AskWebIPAddress] { lock.withLock { $0.addresses } }
    var lastTimeout: TimeInterval? { lock.withLock { $0.timeout } }

    func perform(
        request: URLRequest,
        hostname: String,
        port: UInt16,
        addresses: [AskWebIPAddress],
        maximumResponseBytes: Int,
        timeout: TimeInterval
    ) async throws -> DataEgressResponse {
        lock.withLock {
            $0.hostname = hostname
            $0.addresses = addresses
            $0.timeout = timeout
        }
        events.append("transport:\(hostname)")
        return DataEgressResponse(
            data: Data("<html><body>Pinned OK</body></html>".utf8),
            statusCode: 200,
            headers: ["content-type": "text/html"])
    }
}

private struct FakeReceiptRecorder: DataEgressEventRecorder {
    let events: EventTimeline
    func recordDataEgressEvent(_ event: DataEgressEvent) async throws {
        events.append("receipt:\(event.destinationHost):\(event.destinationScope.rawValue)")
    }
}

private final class LoopbackHTTPSServer: @unchecked Sendable {
    enum Mode {
        case respondOK
        case silent
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.portavoz.test.loopback-https")
    private let mode: Mode
    private let lock = OSAllocatedUnfairLock(initialState: (sni: String?.none, count: 0, connections: [NWConnection]()))

    var observedSNI: String? { lock.withLock { $0.sni } }
    var connectionCount: Int { lock.withLock { $0.count } }

    init(identity: SecIdentity, mode: Mode) throws {
        self.mode = mode
        let tlsOptions = NWProtocolTLS.Options()
        guard let secIdentity = sec_identity_create(identity) else {
            throw XCTSkip("unable to create sec_identity")
        }
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)
        let parameters = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        self.listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        let singleShot = AskWebSingleShotResume<UInt16>()
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if let port = self?.listener.port?.rawValue {
                    singleShot.finish(.success(port))
                }
            case .failed(let error):
                singleShot.finish(.failure(error))
            default:
                break
            }
        }
        listener.start(queue: queue)
        return try await withCheckedThrowingContinuation { continuation in
            singleShot.install(continuation)
        }
    }

    func stop() {
        listener.cancel()
        let active = lock.withLock { state -> [NWConnection] in
            let current = state.connections
            state.connections.removeAll()
            return current
        }
        active.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock {
            $0.count += 1
            $0.connections.append(connection)
        }
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, case .ready = state else { return }
            if let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
               let rawSNI = sec_protocol_metadata_get_server_name(metadata.securityProtocolMetadata) {
                let sni = String(cString: rawSNI)
                self.lock.withLock { $0.sni = sni }
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] _, _, _, _ in
                guard let self, self.mode == .respondOK else { return }
                let body = "Loopback TLS OK"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
                    + "Content-Length: \(body.utf8.count)\r\nConnection: keep-alive\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in })
            }
        }
        connection.start(queue: queue)
    }
}

private enum LoopbackTLSTestFixture {
    // Embedded self-signed test-only PKCS#12 (CN/SAN: example.com, passphrase: "test").
    // Imported strictly in memory via kSecImportToMemoryOnly so no keychain is modified.
    private static let pkcs12Base64 = """
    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
    IbDQZHwo6kWXAgIIAA==
    """

    static func load() throws -> (identity: SecIdentity, certificate: SecCertificate) {
        let data = try XCTUnwrap(Data(base64Encoded: pkcs12Base64, options: .ignoreUnknownCharacters))
        var items: CFArray?
        let options: [String: Any] = [
            kSecImportExportPassphrase as String: "test",
            kSecImportToMemoryOnly as String: true,
        ]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
              let entries = items as? [[String: Any]],
              let first = entries.first,
              let rawIdentity = first[kSecImportItemIdentity as String]
        else {
            throw XCTSkip("SecPKCS12Import failed with status \(status)")
        }
        let identity = rawIdentity as! SecIdentity // swiftlint:disable:this force_cast
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
              let certificate
        else {
            throw XCTSkip("SecIdentityCopyCertificate failed")
        }
        return (identity, certificate)
    }
}
