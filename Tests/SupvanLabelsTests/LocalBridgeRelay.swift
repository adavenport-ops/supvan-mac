// Ephemeral loopback-only HTTP/1.1 test relay implementing the shared
// `/bridge/v1/jobs`, `/claim` and `/receipt` contract over POSIX sockets.
// Binds strictly to 127.0.0.1 or ::1 on an ephemeral port (0). Works on macOS and Linux.

import Dispatch
import Foundation
import SupvanCore
import SupvanLabels
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class LocalBridgeRelay: @unchecked Sendable {
    enum BindAddress {
        case ipv4Loopback
        case ipv6Loopback
    }

    struct StoredJob {
        var wire: BridgeJobWire
        var ownerTenant: String
        var expiresAt: Date
        var claimed: Bool = false
        var receipts: [BridgeReceiptRequest] = []
    }

    struct RecordedRequest {
        let method: String
        let path: String
        let authorization: String?
        let body: Data
    }

    private let lock = NSLock()
    private let listenFD: Int32
    private var stopped = false
    public let port: UInt16
    public let baseURLString: String

    // Token -> tenant ID mapping (identity comes strictly from credential).
    private var tokensToTenant: [String: String] = [:]
    private var jobsByID: [String: StoredJob] = [:]
    private var jobOrder: [String] = []
    private var requests: [RecordedRequest] = []

    // Fault-injection knobs for tests.
    var redirectLocation: String?
    var rawJobsBodyOverride: Data?
    var dropClaimResponseAfterCommitting = false
    var failReceiptsRemaining = 0
    var now: () -> Date = { Date() }

    init(bind: BindAddress = .ipv4Loopback) throws {
        let family: Int32 = bind == .ipv4Loopback ? AF_INET : AF_INET6
        #if os(Linux)
        let fd = socket(family, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(family, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        switch bind {
        case .ipv4Loopback:
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let bindResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    DarwinOrGlibc.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindResult == 0 else { _ = close(fd); throw POSIXError(.EADDRINUSE) }
            var bound = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &bound) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(fd, $0, &len)
                }
            }
            self.port = UInt16(bigEndian: bound.sin_port)
            self.baseURLString = "http://127.0.0.1:\(self.port)"

        case .ipv6Loopback:
            var v6Only: Int32 = 1
            _ = setsockopt(fd, Int32(IPPROTO_IPV6), Int32(IPV6_V6ONLY), &v6Only, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in6()
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = 0
            addr.sin6_addr = in6addr_loopback
            let bindResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    DarwinOrGlibc.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
            guard bindResult == 0 else { _ = close(fd); throw POSIXError(.EADDRINUSE) }
            var bound = sockaddr_in6()
            var len = socklen_t(MemoryLayout<sockaddr_in6>.size)
            _ = withUnsafeMutablePointer(to: &bound) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(fd, $0, &len)
                }
            }
            self.port = UInt16(bigEndian: bound.sin6_port)
            self.baseURLString = "http://[::1]:\(self.port)"
        }

        guard DarwinOrGlibc.listen(fd, 16) == 0 else { _ = close(fd); throw POSIXError(.EIO) }
        self.listenFD = fd

        // Start accept loop on a dedicated background queue so tests never stall Swift concurrency.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop()
        }
    }

    deinit {
        stop()
    }

    func stop() {
        lock.lock()
        let already = stopped
        stopped = true
        lock.unlock()
        if !already {
            _ = shutdown(listenFD, Int32(SHUT_RDWR))
            _ = close(listenFD)
        }
    }

    func registerCredential(_ token: String, tenant: String) {
        lock.lock(); defer { lock.unlock() }
        tokensToTenant[token] = tenant
    }

    func enqueue(_ ticket: BridgeTicket, tenant: String) {
        enqueueWire(ticket.wireRepresentation(), expiresAt: ticket.expiresAt, tenant: tenant)
    }

    func enqueueWire(_ wire: BridgeJobWire, expiresAt: Date, tenant: String) {
        lock.lock(); defer { lock.unlock() }
        let key = wire.id.lowercased()
        jobsByID[key] = StoredJob(wire: wire, ownerTenant: tenant, expiresAt: expiresAt)
        if !jobOrder.contains(key) { jobOrder.append(key) }
    }

    func job(id: UUID) -> StoredJob? {
        lock.lock(); defer { lock.unlock() }
        return jobsByID[id.uuidString.lowercased()]
    }

    func recordedRequests() -> [RecordedRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }

    private func acceptLoop() {
        while true {
            var addr = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let clientFD = withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    DarwinOrGlibc.accept(listenFD, $0, &len)
                }
            }
            if clientFD < 0 {
                lock.lock()
                let isStopped = stopped
                lock.unlock()
                if isStopped { return }
                continue
            }
            handleConnection(clientFD)
        }
    }

    private func handleConnection(_ fd: Int32) {
        defer { _ = close(fd) }
        guard let (method, path, headers, body) = readHTTPRequest(fd) else { return }

        let authHeader = headers["authorization"]
        lock.lock()
        requests.append(RecordedRequest(method: method, path: path, authorization: authHeader, body: body))
        let redirect = redirectLocation
        lock.unlock()

        if let redirect {
            sendResponse(fd, status: 302, reason: "Found", extraHeaders: ["Location": redirect], body: Data())
            return
        }

        // Authenticate via Authorization: Bearer <token>
        guard let authHeader, authHeader.hasPrefix("Bearer ") else {
            sendJSON(fd, status: 401, reason: "Unauthorized", body: Data("{\"error\":\"missing_bearer\"}".utf8))
            return
        }
        let token = String(authHeader.dropFirst("Bearer ".count))
        lock.lock()
        let tenant = tokensToTenant[token]
        lock.unlock()
        guard let tenant else {
            sendJSON(fd, status: 401, reason: "Unauthorized", body: Data("{\"error\":\"invalid_token\"}".utf8))
            return
        }

        if method == "GET" && path == "/bridge/v1/jobs" {
            lock.lock()
            let overrideBody = rawJobsBodyOverride
            let currentNow = now()
            let matching: [BridgeJobWire] = jobOrder.compactMap { key in
                guard let job = jobsByID[key], job.ownerTenant == tenant, !job.claimed, job.receipts.isEmpty else { return nil }
                if job.expiresAt <= currentNow { return nil }
                return job.wire
            }
            lock.unlock()
            if let overrideBody {
                sendJSON(fd, status: 200, reason: "OK", body: overrideBody)
            } else {
                let payload = (try? JSONEncoder().encode(BridgeJobsResponseWire(jobs: matching))) ?? Data("{\"jobs\":[]}".utf8)
                sendJSON(fd, status: 200, reason: "OK", body: payload)
            }
            return
        }

        let parts = path.split(separator: "/").map(String.init)
        if method == "POST", parts.count == 4, parts[0] == "bridge", parts[1] == "v1", parts[2] == "jobs" {
            sendJSON(fd, status: 404, reason: "Not Found", body: Data("{}".utf8))
            return
        }

        if method == "POST", parts.count == 5, parts[0] == "bridge", parts[1] == "v1", parts[2] == "jobs" {
            let jobID = parts[3].lowercased()
            let action = parts[4]

            if action == "claim" {
                guard let claimReq = try? JSONDecoder().decode(BridgeClaimRequest.self, from: body) else {
                    sendJSON(fd, status: 400, reason: "Bad Request", body: Data("{\"error\":\"bad_claim\"}".utf8))
                    return
                }
                lock.lock()
                let currentNow = now()
                guard var stored = jobsByID[jobID], stored.ownerTenant == tenant else {
                    lock.unlock()
                    sendJSON(fd, status: 404, reason: "Not Found", body: Data("{\"error\":\"not_found\"}".utf8))
                    return
                }
                if stored.claimed || stored.expiresAt <= currentNow || stored.wire.digest != claimReq.digest || !stored.receipts.isEmpty {
                    lock.unlock()
                    sendJSON(fd, status: 409, reason: "Conflict", body: Data("{\"error\":\"already_claimed_or_invalid\"}".utf8))
                    return
                }
                stored.claimed = true
                jobsByID[jobID] = stored
                let drop = dropClaimResponseAfterCommitting
                lock.unlock()

                if drop {
                    // Simulate lost network response right after atomic claim commit!
                    return
                }
                sendJSON(fd, status: 200, reason: "OK", body: Data("{\"claimed\":true}".utf8))
                return
            }

            if action == "receipt" {
                guard let receipt = try? JSONDecoder().decode(BridgeReceiptRequest.self, from: body) else {
                    sendJSON(fd, status: 400, reason: "Bad Request", body: Data("{\"error\":\"bad_receipt\"}".utf8))
                    return
                }
                lock.lock()
                if failReceiptsRemaining > 0 {
                    failReceiptsRemaining -= 1
                    lock.unlock()
                    sendJSON(fd, status: 503, reason: "Service Unavailable", body: Data("{\"error\":\"retry\"}".utf8))
                    return
                }
                guard var stored = jobsByID[jobID], stored.ownerTenant == tenant else {
                    lock.unlock()
                    sendJSON(fd, status: 404, reason: "Not Found", body: Data("{\"error\":\"not_found\"}".utf8))
                    return
                }
                // Idempotent: accept duplicate identical receipts cleanly; allow decline before claim.
                stored.receipts.append(receipt)
                jobsByID[jobID] = stored
                lock.unlock()
                sendJSON(fd, status: 200, reason: "OK", body: Data("{\"ok\":true}".utf8))
                return
            }
        }

        sendJSON(fd, status: 404, reason: "Not Found", body: Data("{\"error\":\"not_found\"}".utf8))
    }

    private func readHTTPRequest(_ fd: Int32) -> (String, String, [String: String], Data)? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var headerEnd: Int?
        var expectedBodyLength = 0

        while true {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if headerEnd == nil, let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                headerEnd = range.upperBound
                let headerText = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
                for line in headerText.split(separator: "\r\n").dropFirst() {
                    let parts = line.split(separator: ":", maxSplits: 1)
                    if parts.count == 2 && parts[0].lowercased().trimmingCharacters(in: .whitespaces) == "content-length" {
                        expectedBodyLength = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
                    }
                }
            }
            if let end = headerEnd, buffer.count - end >= expectedBodyLength {
                break
            }
            if buffer.count > 4 * 1024 * 1024 { return nil }
        }

        guard let end = headerEnd else { return nil }
        let headerData = buffer[..<(end - 4)]
        let headerText = String(decoding: headerData, as: UTF8.self)
        let lines = headerText.split(separator: "\r\n", omittingEmptySubsequences: false).map(String.init)
        guard let requestLine = lines.first else { return nil }
        let requestParts = requestLine.split(separator: " ")
        guard requestParts.count >= 2 else { return nil }
        let method = String(requestParts[0])
        let path = String(requestParts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }
        let body = Data(buffer[end..<min(buffer.count, end + expectedBodyLength)])
        return (method, path, headers, body)
    }

    private func sendJSON(_ fd: Int32, status: Int, reason: String, body: Data) {
        sendResponse(fd, status: status, reason: reason, extraHeaders: ["Content-Type": "application/json"], body: body)
    }

    private func sendResponse(_ fd: Int32, status: Int, reason: String, extraHeaders: [String: String], body: Data) {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n"
        for (k, v) in extraHeaders { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < payload.count {
                let n = send(fd, base.advanced(by: sent), payload.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}

private enum DarwinOrGlibc {
    static func bind(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
        #if canImport(Darwin)
        return Darwin.bind(fd, addr, len)
        #else
        return Glibc.bind(fd, addr, len)
        #endif
    }
    static func listen(_ fd: Int32, _ backlog: Int32) -> Int32 {
        #if canImport(Darwin)
        return Darwin.listen(fd, backlog)
        #else
        return Glibc.listen(fd, backlog)
        #endif
    }
    static func accept(_ fd: Int32, _ addr: UnsafeMutablePointer<sockaddr>?, _ len: UnsafeMutablePointer<socklen_t>?) -> Int32 {
        #if canImport(Darwin)
        return Darwin.accept(fd, addr, len)
        #else
        return Glibc.accept(fd, addr, len)
        #endif
    }
}
