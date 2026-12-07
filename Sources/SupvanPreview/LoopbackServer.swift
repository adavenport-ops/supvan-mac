// A small HTTP/1.1 listener on POSIX sockets, zero dependencies (ADR 0002 and 0007), for macOS and Linux.
//
// - PreviewService binds loopback only. The separate PhoneProjectSession has an explicitly scoped IPv4 endpoint.
// - One request per connection (`Connection: close`), so there is no keep-alive state to abuse.
// - Header, body, connection-count, per-read and whole-request limits, all from `PreviewLimits`.
// - No chunked bodies, no upgrades, no redirects.

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum LoopbackServerError: Error, CustomStringConvertible {
    case notLoopback(String), socket(String)
    public var description: String {
        switch self {
        case .notLoopback(let h): return "refusing to bind \(h): loopback only"
        case .socket(let m): return m
        }
    }
}

private final class ResponseBox: @unchecked Sendable { var value = HTTPResponse(status: 500) }

public final class LoopbackServer: @unchecked Sendable {
    private let host: String
    private let port: UInt16
    private let isPhoneSession: Bool
    private let onBound: @Sendable (UInt16) -> Void
    private let handle: @Sendable (HTTPRequest) async -> HTTPResponse
    private let limits: PreviewLimits
    private var listener: Int32 = -1
    private var stopped = false
    private let lock = NSLock()
    private var active = 0
    private var thread: Thread?

    public init(service: PreviewService) {
        host = service.config.host
        port = service.config.port
        limits = service.config.limits
        isPhoneSession = false
        onBound = { service.bound(port: $0) }
        handle = { await service.handle($0) }
    }

    init(phoneHost: String, limits: PreviewLimits, handle: @escaping @Sendable (HTTPRequest) async -> HTTPResponse) {
        host = phoneHost
        port = 0
        self.limits = limits
        isPhoneSession = true
        onBound = { _ in }
        self.handle = handle
    }

    /// Bind, start accepting and return the bound port.
    @discardableResult
    public func start() throws -> UInt16 {
        guard PreviewConfig.loopbackHosts.contains(host) || (isPhoneSession && PhoneProjectSession.isPrivateIPv4(host)) else {
            throw LoopbackServerError.notLoopback(host)
        }
        let v6 = host == "::1"
        #if canImport(Glibc)
        let fd = socket(v6 ? AF_INET6 : AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(v6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw LoopbackServerError.socket("socket() failed: errno \(errno)") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var bindResult: Int32
        if v6 {
            var a = sockaddr_in6()
            a.sin6_family = sa_family_t(AF_INET6)
            a.sin6_port = port.bigEndian
            a.sin6_addr = in6addr_loopback
            bindResult = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        } else {
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = port.bigEndian
            _ = host.withCString { inet_pton(AF_INET, $0, &a.sin_addr) }
            bindResult = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        guard bindResult == 0, listen(fd, 32) == 0 else {
            let e = errno; close(fd)
            throw LoopbackServerError.socket("could not listen on \(host):\(port): errno \(e)")
        }
        var bound = port
        if port == 0 {
            var storage = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            _ = withUnsafeMutablePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
            bound = withUnsafePointer(to: &storage) { p in
                v6 ? p.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin6_port) }
                   : p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
            }
        }
        listener = fd
        onBound(bound)
        let t = Thread { [self] in acceptLoop(fd) }
        t.name = "supvan-preview-accept"
        thread = t
        t.start()
        return bound
    }

    public func stop() {
        lock.lock(); stopped = true; lock.unlock()
        // The accept loop polls, sees the flag and closes the listener itself.
        for _ in 0..<50 where isListening { usleep(20_000) }
    }

    private var isListening: Bool { lock.lock(); defer { lock.unlock() }; return listener >= 0 }

    private func acceptLoop(_ fd: Int32) {
        defer { lock.lock(); close(fd); listener = -1; lock.unlock() }
        while true {
            lock.lock(); let done = stopped; lock.unlock()
            if done { return }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, 200) > 0 else { continue }
            let c = accept(fd, nil, nil)
            guard c >= 0 else { continue }
            lock.lock(); let full = active >= limits.maxConnections; if !full { active += 1 }; lock.unlock()
            if full {
                Self.write(c, HTTPResponse.error(503, "busy", "Too many connections."), deadline: Date().addingTimeInterval(1))
                close(c); continue
            }
            let t = Thread { [self] in
                serve(c)
                close(c)
                lock.lock(); active -= 1; lock.unlock()
            }
            t.start()
        }
    }

    // MARK: One connection

    private func serve(_ fd: Int32) {
        #if canImport(Darwin)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var tv = timeval(tv_sec: Int(limits.ioTimeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let deadline = Date().addingTimeInterval(limits.requestDeadline)
        let response: HTTPResponse
        switch readRequest(fd, deadline: deadline) {
        case .failure(let r): response = r
        case .success(let req):
            let box = ResponseBox()
            let done = DispatchSemaphore(value: 0)
            let handle = self.handle
            Task { box.value = await handle(req); done.signal() }
            done.wait()
            response = box.value
        }
        Self.write(fd, response, deadline: Date().addingTimeInterval(limits.ioTimeout))
    }

    private func readRequest(_ fd: Int32, deadline: Date) -> Result<HTTPRequest, HTTPResponse> {
        var buffer = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 8192)
        let terminator: [UInt8] = [13, 10, 13, 10]
        var headEnd: Int?
        while headEnd == nil {
            guard Date() < deadline else { return .failure(.error(408, "timeout", "Request took too long.")) }
            let n = recv(fd, &chunk, chunk.count, 0)
            guard n > 0 else { return .failure(.error(400, "bad_request", "Connection closed before a full request.")) }
            buffer += chunk[0..<n]
            if let r = Self.find(terminator, in: buffer) { headEnd = r }
            else if buffer.count > limits.maxHeaderBytes { return .failure(.error(431, "headers_too_large", "Headers are too large.")) }
        }
        guard let end = headEnd, end <= limits.maxHeaderBytes else { return .failure(.error(431, "headers_too_large", "Headers are too large.")) }
        guard let head = String(bytes: buffer[0..<end], encoding: .utf8) else { return .failure(.error(400, "bad_request", "Headers are not UTF-8.")) }
        var lines = head.components(separatedBy: "\r\n")
        let startLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard startLine.count == 3, startLine[2].hasPrefix("HTTP/1."), startLine[1].hasPrefix("/") else {
            return .failure(.error(400, "bad_request", "Malformed request line."))
        }
        var headers: [String: String] = [:]
        for l in lines where !l.isEmpty {
            guard let colon = l.firstIndex(of: ":"), colon != l.startIndex else { return .failure(.error(400, "bad_request", "Malformed header.")) }
            let name = l[..<colon].lowercased()
            guard headers[name] == nil else { return .failure(.error(400, "bad_request", "Duplicate header \(name).")) }
            headers[name] = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { return .failure(.error(501, "not_implemented", "Chunked bodies are not supported; send Content-Length.")) }
        let target = String(startLine[1])
        let pathAndQuery = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var length = 0
        if let cl = headers["content-length"] {
            guard let v = Int(cl), v >= 0 else { return .failure(.error(400, "bad_request", "Bad Content-Length.")) }
            guard v <= limits.maxBodyBytes else { return .failure(.error(413, "payload_too_large", "Body is limited to \(limits.maxBodyBytes) bytes.")) }
            length = v
        } else if startLine[0] == "POST" { return .failure(.error(411, "length_required", "Send Content-Length.")) }
        var body = Array(buffer[(end + 4)...])
        if body.count < length, headers["expect"]?.lowercased() == "100-continue" {
            Self.write(fd, raw: "HTTP/1.1 100 Continue\r\n\r\n")
        }
        while body.count < length {
            guard Date() < deadline else { return .failure(.error(408, "timeout", "Request took too long.")) }
            let n = recv(fd, &chunk, min(chunk.count, length - body.count), 0)
            guard n > 0 else { return .failure(.error(400, "bad_request", "Body ended early.")) }
            body += chunk[0..<n]
        }
        if body.count > length { body.removeLast(body.count - length) }
        return .success(HTTPRequest(method: String(startLine[0]), path: String(pathAndQuery[0]),
                                    query: pathAndQuery.count > 1 ? String(pathAndQuery[1]) : nil, headers: headers, body: Data(body)))
    }

    private static func find(_ needle: [UInt8], in hay: [UInt8]) -> Int? {
        guard hay.count >= needle.count else { return nil }
        for i in 0...(hay.count - needle.count) where hay[i] == needle[0] && Array(hay[i..<(i + needle.count)]) == needle { return i }
        return nil
    }

    private static func write(_ fd: Int32, raw: String) { _ = send(fd, Array(raw.utf8), raw.utf8.count, 0) }

    private static func write(_ fd: Int32, _ r: HTTPResponse, deadline: Date) {
        var head = "HTTP/1.1 \(r.status) \(reason(r.status))\r\nContent-Length: \(r.body.count)\r\nConnection: close\r\n"
        for (k, v) in r.headers.sorted(by: { $0.key < $1.key }) where !k.contains("\r") && !k.contains("\n") && !v.contains("\r") && !v.contains("\n") {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"
        let bytes = Array(head.utf8) + Array(r.body)
        var sent = 0
        #if canImport(Glibc)
        let flags = Int32(MSG_NOSIGNAL)
        #else
        let flags: Int32 = 0
        #endif
        while sent < bytes.count, Date() < deadline {
            let n = bytes[sent...].withUnsafeBytes { send(fd, $0.baseAddress, $0.count, flags) }
            if n <= 0 { return }
            sent += n
        }
    }

    private static func reason(_ s: Int) -> String {
        [100: "Continue", 200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
         405: "Method Not Allowed", 406: "Not Acceptable", 408: "Request Timeout", 409: "Conflict", 410: "Gone", 411: "Length Required",
         413: "Payload Too Large", 415: "Unsupported Media Type", 422: "Unprocessable Content", 429: "Too Many Requests",
         431: "Request Header Fields Too Large", 500: "Internal Server Error", 501: "Not Implemented", 503: "Service Unavailable"][s] ?? "Status"
    }
}
