import Foundation
import XCTest
@testable import SupvanPreview
@testable import SupvanMCP
@testable import SupvanCore
@testable import SupvanLabels
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t = t.addingTimeInterval(s); lock.unlock() }
}

final class LogSink: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}

/// Two tenants, each with a preview (assistant) and a bridge (Mac) credential, on a controllable clock.
struct Env {
    static let homePreview = "home-preview-token", homeBridge = "home-bridge-token"
    static let partnerPreview = "partner-preview-token", partnerBridge = "partner-bridge-token"
    let clock = Clock()
    let log = LogSink()
    let service: PreviewService

    init(limits: PreviewLimits = PreviewLimits(), resource: String? = nil, verifier: TokenVerifier? = nil) throws {
        func rec(_ id: String, _ tenant: String, _ token: String, _ scope: PreviewScope) -> CredentialRecord {
            CredentialRecord(id: id, tenant: tenant, sha256: PreviewCrypto.sha256Hex(Data(token.utf8)), scopes: [scope])
        }
        let clock = self.clock, log = self.log
        let config = PreviewConfig(
            port: 8787, verifier: verifier ?? StaticTokenVerifier(credentials: [
                rec("home-preview", "home", Self.homePreview, .preview), rec("home-bridge", "home", Self.homeBridge, .bridge),
                rec("partner-preview", "partner", Self.partnerPreview, .preview), rec("partner-bridge", "partner", Self.partnerBridge, .bridge),
            ]),
            resource: resource, authorizationServers: resource == nil ? [] : ["https://auth.example.test"],
            limits: limits, log: { log.add($0) }, now: { clock.now })
        service = try PreviewService(config: config)
    }

    func request(_ method: String, _ path: String, token: String? = nil, json: JSON? = nil, headers: [String: String] = [:]) async -> (status: Int, body: JSON?, headers: [String: String], raw: Data) {
        var h = ["Host": "127.0.0.1:8787"].merging(headers) { _, new in new }
        if let token { h["Authorization"] = "Bearer \(token)" }
        if json != nil { h["Content-Type"] = "application/json" }
        let res = await service.handle(HTTPRequest(method: method, path: path, headers: h, body: json?.serialized() ?? Data()))
        return (res.status, try? JSON.parse(res.body), res.headers, res.body)
    }

    /// One MCP tools/call; returns the decoded first text block and the raw result.
    func tool(_ name: String, _ args: JSON = [:], token: String = Env.homePreview) async -> (isError: Bool, text: String, images: [Data]) {
        let res = await request("POST", "/mcp", token: token, json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(name), "arguments": args]],
                                headers: ["Accept": "application/json, text/event-stream"])
        guard res.status == 200, let r = res.body?["result"] else { return (true, "HTTP \(res.status): \(String(decoding: res.raw, as: UTF8.self))", []) }
        let content = r["content"]?.array ?? []
        let text = content.compactMap { $0["text"]?.string }.joined(separator: "\n")
        let images = content.compactMap { $0["data"]?.string.flatMap { Data(base64Encoded: $0) } }
        return (r["isError"]?.bool == true, text, images)
    }

    func stage(_ args: JSON, token: String = Env.homePreview) async throws -> [JSON] {
        let r = await tool("stage_remote_job", args, token: token)
        XCTAssertFalse(r.isError, r.text)
        return try XCTUnwrap(JSON.parse(Data(r.text.utf8))["jobs"]?.array)
    }
}

extension JSON {
    var uuidString: String { self["id"]?.string ?? "" }
}

let pantry: JSON = ["template_id": "asset-tag-qr", "fields": ["name": "Red lentils", "asset": "A-1", "owner": "Pantry"]]

func bitmap(of dots: JSON?) throws -> Bitmap {
    let d = try XCTUnwrap(dots)
    let packed = PackedBitmap(width: try XCTUnwrap(d["width"]?.int), height: try XCTUnwrap(d["height"]?.int), bits: try XCTUnwrap(d["bits"]?.string))
    return try XCTUnwrap(packed.bitmap)
}

/// A bare POSIX client, so the socket tests exercise the real listener and nothing else.
enum RawHTTP {
    struct Response { var status: Int; var headers: [String: String]; var body: Data }

    static func send(_ request: Data, port: UInt16, host: String = "127.0.0.1", halfClose: Bool = false) -> Response? {
        let v6 = host == "::1"
        #if canImport(Glibc)
        let fd = socket(v6 ? AF_INET6 : AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(v6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let rc: Int32
        if v6 {
            var a = sockaddr_in6(); a.sin6_family = sa_family_t(AF_INET6); a.sin6_port = port.bigEndian; a.sin6_addr = in6addr_loopback
            rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        } else {
            var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
            rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        guard rc == 0 else { return nil }
        var sent = 0
        let bytes = [UInt8](request)
        while sent < bytes.count {
            #if canImport(Glibc)
            let n = Glibc.send(fd, Array(bytes[sent...]), bytes.count - sent, Int32(MSG_NOSIGNAL))
            #else
            let n = Darwin.send(fd, Array(bytes[sent...]), bytes.count - sent, 0)
            #endif
            if n <= 0 { break }   // the server may answer and close early, e.g. 413
            sent += n
        }
        var data = [UInt8](), chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            data += chunk[0..<n]
        }
        guard let sep = data.firstRange(of: [13, 10, 13, 10]) else { return nil }
        let head = String(decoding: data[0..<sep.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        guard let status = head.first?.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else { return nil }
        var headers: [String: String] = [:]
        for l in head.dropFirst() { if let c = l.firstIndex(of: ":") { headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces) } }
        return Response(status: status, headers: headers, body: Data(data[sep.upperBound...]))
    }

    static func request(_ method: String, _ path: String, port: UInt16, host: String = "127.0.0.1", token: String? = nil, json: JSON? = nil,
                        extra: [String: String] = [:], hostHeader: String? = nil) -> Response? {
        let body = json?.serialized() ?? Data()
        let hostValue = hostHeader ?? (host == "::1" ? "[::1]:\(port)" : "127.0.0.1:\(port)")
        var head = "\(method) \(path) HTTP/1.1\r\nHost: \(hostValue)\r\n"
        if let token { head += "Authorization: Bearer \(token)\r\n" }
        if json != nil { head += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n" }
        else if method == "POST" { head += "Content-Length: 0\r\n" }
        for (k, v) in extra { head += "\(k): \(v)\r\n" }
        return send(Data((head + "\r\n").utf8) + body, port: port, host: host)
    }
}
