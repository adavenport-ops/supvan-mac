// Authenticated loopback-only HTTP client for the local Mac bridge contract.
// Rejects non-loopback hosts, HTTP redirects and oversized responses, and keeps
// credentials out of URLs, logs and error strings.

import Foundation
#if os(Linux)
import CBridgeHTTP
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum BridgeClaimOutcome: Equatable, Sendable {
    case claimed
    case conflict
    case unavailable(statusCode: Int)
}

public enum BridgeClientError: Error, Equatable, CustomStringConvertible {
    case invalidEndpoint(BridgeEndpointError)
    case unauthorised(statusCode: Int)
    case redirectRejected(statusCode: Int)
    case responseTooLarge(limit: Int)
    case httpStatus(Int)
    case validation(BridgeValidationError)
    case transport(String)

    public var description: String {
        switch self {
        case .invalidEndpoint(let e): return e.description
        case .unauthorised(let code): return "Bridge authentication failed (HTTP \(code)). Check your scoped bridge credential."
        case .redirectRejected(let code): return "Bridge rejected HTTP redirect (\(code)). Redirects are not permitted."
        case .responseTooLarge(let limit): return "Bridge response exceeded the \(limit)-byte limit."
        case .httpStatus(let code): return "Bridge server returned HTTP \(code)."
        case .validation(let e): return e.description
        case .transport(let detail): return "Bridge request failed: \(detail)"
        }
    }
}

public protocol BridgeTransport: Sendable {
    func redeemHandoff(token: String, digest: String, now: Date) async throws -> BridgeTicket
    func fetchJobs(now: Date) async throws -> BridgePollBatch
    func claimJob(id: UUID, digest: String) async throws -> BridgeClaimOutcome
    func postReceipt(id: UUID, receipt: BridgeReceiptRequest) async throws
}

public extension BridgeTransport {
    func redeemHandoff(token: String, digest: String, now: Date) async throws -> BridgeTicket {
        throw BridgeClientError.transport("This bridge does not support proof handoffs.")
    }
}

/// Outbound authenticated HTTP client bound strictly to loopback (`127.0.0.1` or `::1`).
public final class LoopbackBridgeHTTPClient: BridgeTransport, @unchecked Sendable {
    public let endpoint: BridgeEndpoint
    private let credential: BridgeCredential
    public let maxResponseBytes: Int
    public let timeoutSeconds: TimeInterval

    public init(endpoint: BridgeEndpoint,
                credential: BridgeCredential,
                maxResponseBytes: Int = BridgeLimits.maxResponseBytes,
                timeoutSeconds: TimeInterval = 10) {
        self.endpoint = endpoint
        self.credential = credential
        self.maxResponseBytes = max(1024, maxResponseBytes)
        self.timeoutSeconds = max(1, timeoutSeconds)
    }

    public func fetchJobs(now: Date = Date()) async throws -> BridgePollBatch {
        let (status, data) = try await perform(method: "GET", url: endpoint.jobsURL, body: nil)
        switch status {
        case 200:
            do { return try BridgeTicketValidator.decodePollResponse(data, now: now) }
            catch let error as BridgeValidationError { throw BridgeClientError.validation(error) }
        case 401, 403:
            throw BridgeClientError.unauthorised(statusCode: status)
        case 300...399:
            throw BridgeClientError.redirectRejected(statusCode: status)
        default:
            throw BridgeClientError.httpStatus(status)
        }
    }

    public func redeemHandoff(token: String, digest: String, now: Date) async throws -> BridgeTicket {
        let body = try JSONEncoder().encode(["token": token, "digest": digest])
        let (status, data) = try await perform(method: "POST", url: endpoint.handoffURL, body: body)
        guard status == 200 else { throw BridgeClientError.httpStatus(status) }
        let wire = try JSONDecoder().decode(BridgeJobWire.self, from: data)
        let ticket = try BridgeTicketValidator.validate(wire, now: now)
        guard ticket.digest == digest else { throw BridgeClientError.validation(.digestMismatch) }
        return ticket
    }

    public func claimJob(id: UUID, digest: String) async throws -> BridgeClaimOutcome {
        guard BridgeDigest.isValidLowercaseSHA256(digest) else {
            throw BridgeClientError.validation(.invalidDigestFormat)
        }
        let body = try JSONEncoder().encode(BridgeClaimRequest(digest: digest))
        let (status, _) = try await perform(method: "POST", url: endpoint.claimURL(for: id), body: body)
        switch status {
        case 200: return .claimed
        case 409: return .conflict
        case 404, 410: return .unavailable(statusCode: status)
        case 401, 403: throw BridgeClientError.unauthorised(statusCode: status)
        case 300...399: throw BridgeClientError.redirectRejected(statusCode: status)
        default: throw BridgeClientError.httpStatus(status)
        }
    }

    public func postReceipt(id: UUID, receipt: BridgeReceiptRequest) async throws {
        let body = try JSONEncoder().encode(receipt)
        let (status, _) = try await perform(method: "POST", url: endpoint.receiptURL(for: id), body: body)
        switch status {
        case 200, 204: return
        case 401, 403: throw BridgeClientError.unauthorised(statusCode: status)
        case 300...399: throw BridgeClientError.redirectRejected(statusCode: status)
        default: throw BridgeClientError.httpStatus(status)
        }
    }

    private func perform(method: String, url: URL, body: Data?) async throws -> (Int, Data) {
        // Re-validate loopback host on every outbound request.
        guard let host = url.host,
              BridgeEndpoint.normalizeHost(host) == "127.0.0.1" || BridgeEndpoint.normalizeHost(host) == "::1" else {
            throw BridgeClientError.invalidEndpoint(.nonLoopbackHost(url.host ?? ""))
        }

        #if os(Linux)
        // FoundationNetworking on Swift 6.2 rejects bracketed IPv6 loopback URLs.
        // Use the same bounded, proxy-free transport for both Linux address families.
        let token = credential.rawValue
        let limit = maxResponseBytes
        let milliseconds = Int(min(timeoutSeconds, 3600) * 1000)
        return try await Task.detached {
            var response = [UInt8](repeating: 0, count: limit), length = 0, status = 0
            let code = (body ?? Data()).withUnsafeBytes { bytes in
                supvan_bridge_request(url.absoluteString, method, "Authorization: Bearer " + token,
                                      bytes.baseAddress, bytes.count, &response, limit, milliseconds, &length, &status)
            }
            if code == 1 { throw BridgeClientError.responseTooLarge(limit: limit) }
            guard code == 0 else { throw BridgeClientError.transport("The local service did not respond.") }
            return (status, Data(response.prefix(length)))
        }.value
        #else
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeoutSeconds)
        request.httpMethod = method
        request.setValue("Bearer \(credential.rawValue)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        #if os(macOS) || os(iOS) || os(tvOS) || os(watchOS)
        config.connectionProxyDictionary = [:]
        #endif

        let secret = credential.rawValue
        let limit = maxResponseBytes
        return try await withCheckedThrowingContinuation { continuation in
            let delegate = BoundedNoRedirectDelegate(maxBytes: limit, secretToScrub: secret, continuation: continuation)
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            delegate.session = session
            let task = session.dataTask(with: request)
            task.resume()
        }
        #endif
    }
}

/// Streams a single response with hard byte cap and zero redirects.
private final class BoundedNoRedirectDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBytes: Int
    private let secretToScrub: String
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(Int, Data), Error>?
    private var statusCode: Int?
    private var buffer = Data()
    private var forcedError: BridgeClientError?
    var session: URLSession?

    init(maxBytes: Int, secretToScrub: String, continuation: CheckedContinuation<(Int, Data), Error>) {
        self.maxBytes = maxBytes
        self.secretToScrub = secretToScrub
        self.continuation = continuation
    }

    private func finish(_ result: Result<(Int, Data), Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        lock.unlock()
        activeSession?.finishTasksAndInvalidate()
        guard let cont else { return }
        switch result {
        case .success(let value): cont.resume(returning: value)
        case .failure(let error): cont.resume(throwing: error)
        }
    }

    private func scrub(_ text: String) -> String {
        guard !secretToScrub.isEmpty else { return text }
        return text.replacingOccurrences(of: secretToScrub, with: "<redacted>")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        lock.lock()
        forcedError = .redirectRejected(statusCode: response.statusCode)
        lock.unlock()
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            lock.lock()
            forcedError = .transport("Non-HTTP response from bridge endpoint.")
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        if let host = http.url?.host {
            let normalized = BridgeEndpoint.normalizeHost(host)
            if normalized != "127.0.0.1" && normalized != "::1" {
                lock.lock()
                forcedError = .invalidEndpoint(.nonLoopbackHost(host))
                lock.unlock()
                completionHandler(.cancel)
                return
            }
        }
        if (300...399).contains(http.statusCode) {
            lock.lock()
            forcedError = .redirectRejected(statusCode: http.statusCode)
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(maxBytes) {
            lock.lock()
            forcedError = .responseTooLarge(limit: maxBytes)
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        lock.lock()
        statusCode = http.statusCode
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if forcedError != nil {
            lock.unlock()
            return
        }
        if buffer.count + data.count > maxBytes {
            forcedError = .responseTooLarge(limit: maxBytes)
            lock.unlock()
            dataTask.cancel()
            return
        }
        buffer.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let forced = forcedError
        let code = statusCode
        let data = buffer
        lock.unlock()

        if let forced {
            finish(.failure(forced))
            return
        }
        if let error {
            finish(.failure(BridgeClientError.transport(scrub(error.localizedDescription))))
            return
        }
        guard let code else {
            finish(.failure(BridgeClientError.transport("No HTTP response received.")))
            return
        }
        finish(.success((code, data)))
    }
}
