import Darwin
import Foundation
import os
import PortavozCore

internal protocol AskWebHostResolving: Sendable {
    func resolve(host: String, port: UInt16) async throws -> [AskWebIPAddress]
}

/// System `getaddrinfo` resolver off the cooperative pool. `ai_flags = 0` keeps
/// AAAA records visible on IPv4-only hosts and works with local `/etc/hosts`.
internal struct SystemAskWebHostResolver: AskWebHostResolving {
    func resolve(host: String, port: UInt16) async throws -> [AskWebIPAddress] {
        try Task.checkCancellation()
        let singleShot = AskWebSingleShotResume<[AskWebIPAddress]>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                singleShot.install(continuation)
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let addresses = try Self.resolveBlocking(host: host, port: port)
                        singleShot.finish(.success(addresses))
                    } catch {
                        singleShot.finish(.failure(error))
                    }
                }
            }
        } onCancel: {
            singleShot.finish(.failure(CancellationError()))
        }
    }

    private static func resolveBlocking(host: String, port: UInt16) throws -> [AskWebIPAddress] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = 0

        var resultPointer: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &resultPointer)
        guard status == 0, let head = resultPointer else {
            throw AskWebRetrievalError.transport
        }
        defer { freeaddrinfo(head) }

        var addresses: [AskWebIPAddress] = []
        var seen: Set<AskWebIPAddress> = []
        var current: UnsafeMutablePointer<addrinfo>? = head
        while let entry = current {
            if let address = try parseAddress(entry.pointee), seen.insert(address).inserted {
                addresses.append(address)
            }
            current = entry.pointee.ai_next
        }
        guard !addresses.isEmpty else {
            throw AskWebRetrievalError.transport
        }
        return addresses
    }

    private static func parseAddress(_ info: addrinfo) throws -> AskWebIPAddress? {
        guard let rawAddress = info.ai_addr else { return nil }
        switch info.ai_family {
        case AF_INET:
            guard info.ai_addrlen >= MemoryLayout<sockaddr_in>.size else { return nil }
            let ipv4 = rawAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                UInt32(bigEndian: pointer.pointee.sin_addr.s_addr)
            }
            return .ipv4(ipv4)
        case AF_INET6:
            guard info.ai_addrlen >= MemoryLayout<sockaddr_in6>.size else { return nil }
            let scopedAndBytes = rawAddress.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in
                let scopeID = pointer.pointee.sin6_scope_id
                let bytes = withUnsafeBytes(of: pointer.pointee.sin6_addr) { Array($0) }
                return (scopeID, bytes)
            }
            // Scoped IPv6 addresses reference a local interface/zone and fail closed.
            guard scopedAndBytes.0 == 0 else {
                throw DataEgressGatewayError.blockedDestination
            }
            return AskWebIPAddress(ipv6Bytes: scopedAndBytes.1)
        default:
            return nil
        }
    }
}

/// Runs DNS resolution bounded by a monotonic deadline without awaiting a hung
/// resolver task (unlike `withThrowingTaskGroup`, which waits for children).
internal func resolveAskWebHostWithDeadline(
    resolver: any AskWebHostResolving,
    host: String,
    port: UInt16,
    deadline: ContinuousClock.Instant
) async throws -> [AskWebIPAddress] {
    try Task.checkCancellation()
    guard ContinuousClock.now < deadline else {
        throw AskWebRetrievalError.transport
    }
    let singleShot = AskWebSingleShotResume<[AskWebIPAddress]>()
    let resolveTask = Task {
        do {
            let addresses = try await resolver.resolve(host: host, port: port)
            singleShot.finish(.success(addresses))
        } catch {
            singleShot.finish(.failure(error))
        }
    }
    let timeoutTask = Task {
        do {
            try await ContinuousClock().sleep(until: deadline)
            singleShot.finish(.failure(AskWebRetrievalError.transport))
        } catch {
            // Cancelled before deadline.
        }
    }
    defer {
        resolveTask.cancel()
        timeoutTask.cancel()
    }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            singleShot.install(continuation)
        }
    } onCancel: {
        singleShot.finish(.failure(CancellationError()))
        resolveTask.cancel()
        timeoutTask.cancel()
    }
}

/// Ensures a `CheckedContinuation` resumed across concurrent callbacks, timers,
/// and cancellation handlers completes exactly once regardless of ordering.
internal final class AskWebSingleShotResume<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, any Error>?
        var pending: Result<Value, any Error>?
        var finished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func install(_ continuation: CheckedContinuation<Value, any Error>) {
        let pending = state.withLock { current -> Result<Value, any Error>? in
            if let result = current.pending {
                current.pending = nil
                return result
            }
            current.continuation = continuation
            return nil
        }
        if let pending {
            continuation.resume(with: pending)
        }
    }

    func finish(_ result: Result<Value, any Error>) {
        let continuation = state.withLock { current -> CheckedContinuation<Value, any Error>? in
            guard !current.finished else { return nil }
            current.finished = true
            if let active = current.continuation {
                current.continuation = nil
                return active
            }
            current.pending = result
            return nil
        }
        continuation?.resume(with: result)
    }
}
