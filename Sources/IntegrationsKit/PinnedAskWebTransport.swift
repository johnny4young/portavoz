import Foundation
import Network
import os
import PortavozCore
import Security

internal protocol AskWebPinnedTransport: Sendable {
    func perform(
        request: URLRequest,
        hostname: String,
        port: UInt16,
        addresses: [AskWebIPAddress],
        maximumResponseBytes: Int,
        timeout: TimeInterval
    ) async throws -> DataEgressResponse
}

/// Direct IP-pinned HTTPS/1.1 transport built on `Network.framework` so TLS SNI,
/// certificate hostname verification, and proxy rejection stay bound to the
/// exact validated addresses without re-resolving DNS.
internal struct NWConnectionAskWebTransport: AskWebPinnedTransport {
    private let trustAnchorsDER: [Data]?
    private let verifyDate: Date?

    init(trustAnchors: [SecCertificate]? = nil, verifyDate: Date? = nil) {
        self.trustAnchorsDER = trustAnchors?.map { SecCertificateCopyData($0) as Data }
        self.verifyDate = verifyDate
    }

    func perform(
        request: URLRequest,
        hostname: String,
        port: UInt16,
        addresses: [AskWebIPAddress],
        maximumResponseBytes: Int,
        timeout: TimeInterval
    ) async throws -> DataEgressResponse {
        guard !addresses.isEmpty,
              let nwPort = NWEndpoint.Port(rawValue: port),
              timeout > 0, timeout.isFinite
        else {
            throw AskWebRetrievalError.transport
        }
        let requestData = try AskWebHTTP1Codec.encodeRequest(request, hostname: hostname)
        let clampedTimeout = min(timeout, 60)
        let deadline = ContinuousClock.now + .milliseconds(max(1, Int((clampedTimeout * 1_000).rounded(.down))))

        for (index, rawAddress) in addresses.enumerated() {
            try Task.checkCancellation()
            let remaining = Self.remainingDuration(until: deadline)
            guard remaining > .zero else {
                throw AskWebRetrievalError.transport
            }
            let hasMoreAddresses = index + 1 < addresses.count
            let connectCap = hasMoreAddresses ? min(remaining, .seconds(2)) : remaining
            guard let host = Self.endpointHost(for: rawAddress.connectionAddress) else {
                continue
            }
            let attempt = Attempt(
                endpoint: .hostPort(host: host, port: nwPort),
                hostname: hostname,
                requestData: requestData,
                maximumResponseBytes: maximumResponseBytes,
                hasMoreAddresses: hasMoreAddresses,
                trustAnchorsDER: trustAnchorsDER,
                verifyDate: verifyDate)
            do {
                return try await attempt.run(connectDeadline: ContinuousClock.now + connectCap, deadline: deadline)
            } catch AttemptFailure.retryNextIP {
                continue
            } catch AttemptFailure.abort(let error) {
                throw error
            }
        }
        throw AskWebRetrievalError.transport
    }

    private static func remainingDuration(until deadline: ContinuousClock.Instant) -> Duration {
        ContinuousClock.now.duration(to: deadline)
    }

    private static func endpointHost(for address: AskWebIPAddress) -> NWEndpoint.Host? {
        switch address {
        case .ipv4:
            guard let ipv4 = IPv4Address(Data(address.bytes)) else { return nil }
            return .ipv4(ipv4)
        case .ipv6:
            guard let ipv6 = IPv6Address(Data(address.bytes)) else { return nil }
            return .ipv6(ipv6)
        }
    }
}

private enum AttemptFailure: Error {
    case retryNextIP
    case abort(any Error)
}

private final class Attempt: @unchecked Sendable {
    private let connection: NWConnection
    private let ioQueue = DispatchQueue(label: "com.portavoz.ask-web.io")
    private let verifyQueue = DispatchQueue(label: "com.portavoz.ask-web.tls-verify")
    private let requestData: Data
    private let hasMoreAddresses: Bool
    private let singleShot = AskWebSingleShotResume<DataEgressResponse>()
    private let lock = OSAllocatedUnfairLock(initialState: AttemptState())

    private struct AttemptState {
        var reachedReady = false
        var finished = false
        var decoder: AskWebHTTP1ResponseDecoder
        init(maximumResponseBytes: Int = 0) {
            self.decoder = AskWebHTTP1ResponseDecoder(maximumBodyBytes: maximumResponseBytes)
        }
    }

    init(
        endpoint: NWEndpoint,
        hostname: String,
        requestData: Data,
        maximumResponseBytes: Int,
        hasMoreAddresses: Bool,
        trustAnchorsDER: [Data]?,
        verifyDate: Date?
    ) {
        self.requestData = requestData
        self.hasMoreAddresses = hasMoreAddresses
        self.lock.withLock { $0.decoder = AskWebHTTP1ResponseDecoder(maximumBodyBytes: maximumResponseBytes) }

        let tlsOptions = Self.makeTLSOptions(
            hostname: hostname,
            trustAnchorsDER: trustAnchorsDER,
            verifyDate: verifyDate,
            verifyQueue: verifyQueue)
        let parameters = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        parameters.preferNoProxies = true
        self.connection = NWConnection(to: endpoint, using: parameters)
    }

    func run(
        connectDeadline: ContinuousClock.Instant,
        deadline: ContinuousClock.Instant
    ) async throws -> DataEgressResponse {
        try Task.checkCancellation()
        let connectTimer = Task { [weak self] in
            do {
                try await ContinuousClock().sleep(until: connectDeadline)
                self?.handleConnectTimeout()
            } catch {
                // Cancelled.
            }
        }
        let deadlineTimer = Task { [weak self] in
            do {
                try await ContinuousClock().sleep(until: deadline)
                self?.finish(.failure(AttemptFailure.abort(AskWebRetrievalError.transport)))
            } catch {
                // Cancelled.
            }
        }
        defer {
            connectTimer.cancel()
            deadlineTimer.cancel()
            connection.cancel()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                singleShot.install(continuation)
                connection.stateUpdateHandler = { [weak self] state in
                    self?.handleState(state, connectTimer: connectTimer)
                }
                guard !lock.withLock({ $0.finished }) else { return }
                connection.start(queue: ioQueue)
            }
        } onCancel: {
            self.finish(.failure(AttemptFailure.abort(CancellationError())))
        }
    }

    private func handleState(_ state: NWConnection.State, connectTimer: Task<Void, Never>) {
        switch state {
        case .ready:
            let shouldProceed = lock.withLock { current -> Bool in
                guard !current.finished, !current.reachedReady else { return false }
                current.reachedReady = true
                return true
            }
            guard shouldProceed else { return }
            connectTimer.cancel()
            verifyDirectConnectionAndSend()
        case .waiting(let error):
            handleConnectError(error)
        case .failed(let error):
            handleConnectError(error)
        case .cancelled:
            finish(.failure(AttemptFailure.abort(CancellationError())))
        default:
            break
        }
    }

    private func handleConnectError(_ error: NWError) {
        if case .tls = error {
            finish(.failure(AttemptFailure.abort(AskWebRetrievalError.transport)))
            return
        }
        let canRetry = lock.withLock { !$0.reachedReady } && hasMoreAddresses
        finish(.failure(canRetry ? AttemptFailure.retryNextIP : AttemptFailure.abort(AskWebRetrievalError.transport)))
    }

    private func handleConnectTimeout() {
        let shouldFail = lock.withLock { !$0.finished && !$0.reachedReady }
        guard shouldFail else { return }
        finish(.failure(
            hasMoreAddresses ? AttemptFailure.retryNextIP : AttemptFailure.abort(AskWebRetrievalError.transport)))
    }

    private func verifyDirectConnectionAndSend() {
        connection.requestEstablishmentReport(queue: ioQueue) { [weak self] report in
            guard let self else { return }
            guard let report, !report.usedProxy else {
                self.finish(.failure(AttemptFailure.abort(AskWebRetrievalError.transport)))
                return
            }
            guard !self.lock.withLock({ $0.finished }) else { return }
            self.connection.send(content: self.requestData, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if error != nil {
                    self.finish(.failure(AttemptFailure.abort(AskWebRetrievalError.transport)))
                    return
                }
                self.receiveNext()
            })
        }
    }

    private func receiveNext() {
        guard !lock.withLock({ $0.finished }) else { return }
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 65_536
        ) { [weak self] content, _, isComplete, error in
            self?.handleReceive(content: content, isComplete: isComplete, error: error)
        }
    }

    private func handleReceive(content: Data?, isComplete: Bool, error: NWError?) {
        // Process any bytes delivered alongside isComplete before finishing on EOF.
        if let content, !content.isEmpty, handleReceivedChunk(content) {
            return
        }
        if isComplete {
            handleEOF()
            return
        }
        if error != nil {
            finish(.failure(AttemptFailure.abort(AskWebRetrievalError.transport)))
            return
        }
        receiveNext()
    }

    private func handleReceivedChunk(_ content: Data) -> Bool {
        let result = lock.withLock { state -> Result<AskWebHTTP1ResponseDecoder.Step, any Error>? in
            guard !state.finished else { return nil }
            return Result { try state.decoder.append(content) }
        }
        switch result {
        case .success(.complete(let response)):
            finish(.success(response))
            return true
        case .failure(let decodeError):
            finish(.failure(AttemptFailure.abort(decodeError)))
            return true
        case .success(.needMoreData):
            return false
        case nil:
            return true
        }
    }

    private func handleEOF() {
        let eofResult = lock.withLock { state -> Result<DataEgressResponse, any Error>? in
            guard !state.finished else { return nil }
            return Result { try state.decoder.finishOnEOF() }
        }
        switch eofResult {
        case .success(let response):
            finish(.success(response))
        case .failure(let eofError):
            finish(.failure(AttemptFailure.abort(eofError)))
        case nil:
            break
        }
    }

    private func finish(_ result: Result<DataEgressResponse, any Error>) {
        let shouldFinish = lock.withLock { state -> Bool in
            guard !state.finished else { return false }
            state.finished = true
            return true
        }
        guard shouldFinish else { return }
        connection.cancel()
        singleShot.finish(result)
    }

    private static func makeTLSOptions(
        hostname: String,
        trustAnchorsDER: [Data]?,
        verifyDate: Date?,
        verifyQueue: DispatchQueue
    ) -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let securityOptions = options.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(securityOptions, .TLSv12)
        sec_protocol_options_set_tls_server_name(securityOptions, hostname)
        sec_protocol_options_add_tls_application_protocol(securityOptions, "http/1.1")
        sec_protocol_options_set_verify_block(securityOptions, { _, secTrust, completion in
            let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
            let policy = SecPolicyCreateSSL(true, hostname as CFString)
            guard SecTrustSetPolicies(trust, policy) == errSecSuccess else {
                completion(false)
                return
            }
            if let anchorsDER = trustAnchorsDER {
                var anchors: [SecCertificate] = []
                for data in anchorsDER {
                    guard let cert = SecCertificateCreateWithData(nil, data as CFData) else {
                        completion(false)
                        return
                    }
                    anchors.append(cert)
                }
                guard SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,
                      SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess
                else {
                    completion(false)
                    return
                }
            }
            if let date = verifyDate, SecTrustSetVerifyDate(trust, date as CFDate) != errSecSuccess {
                completion(false)
                return
            }
            SecTrustEvaluateAsyncWithError(trust, verifyQueue) { _, trusted, _ in
                completion(trusted)
            }
        }, verifyQueue)
        return options
    }
}
