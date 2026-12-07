// supvan-preview: the local, preview-only label service (docs/PREVIEW-SERVICE.md, ADR 0007).
//
//   supvan-preview serve --config <file> [--port N]          run with hashed credentials from a config file
//   supvan-preview serve --ephemeral --credentials-out <f>   throwaway tenant for smoke tests; tokens go to <f> (0600), never to the terminal
//   supvan-preview hash-token                                 read a token on stdin, print its SHA-256 for the config file
//
// Binds 127.0.0.1 or ::1 only. It cannot print and has no Bluetooth code.

import Foundation
import SupvanPreview
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

func writeNewCredentials(_ data: Data, to path: String) throws {
    let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    do {
        try handle.write(contentsOf: data)
        try handle.close()
    } catch {
        unlink(path)
        throw error
    }
}

func log(_ s: String) { FileHandle.standardError.write(Data("supvan-preview: \(s)\n".utf8)) }
func die(_ s: String) -> Never { log(s); exit(2) }

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { die("usage: supvan-preview serve|hash-token (see docs/PREVIEW-SERVICE.md)") }
args.removeFirst()

switch command {
case "hash-token":
    guard let line = readLine(strippingNewline: true), !line.isEmpty else { die("send the token on stdin") }
    print(PreviewCrypto.sha256Hex(Data(line.utf8)))

case "serve":
    var configPath: String?, credentialsOut: String?, ephemeral = false
    var port: UInt16?, host: String?
    while !args.isEmpty {
        let a = args.removeFirst()
        switch a {
        case "--config": configPath = args.isEmpty ? nil : args.removeFirst()
        case "--ephemeral": ephemeral = true
        case "--credentials-out": credentialsOut = args.isEmpty ? nil : args.removeFirst()
        case "--port": port = args.isEmpty ? nil : UInt16(args.removeFirst())
        case "--host": host = args.isEmpty ? nil : args.removeFirst()
        default: die("unknown option \(a)")
        }
    }
    let logger: @Sendable (String) -> Void = { log($0) }
    var config: PreviewConfig
    var generated: (preview: String, bridge: String)?
    do {
        if ephemeral {
            guard configPath == nil, let out = credentialsOut else { die("--ephemeral takes --credentials-out <file> and no --config") }
            let p = PreviewCrypto.randomToken(), b = PreviewCrypto.randomToken()
            generated = (p, b)
            let file = PreviewConfigFile(host: host, port: port, credentials: [
                CredentialRecord(id: "smoke-preview", tenant: "smoke", sha256: PreviewCrypto.sha256Hex(Data(p.utf8)), scopes: [.preview]),
                CredentialRecord(id: "smoke-bridge", tenant: "smoke", sha256: PreviewCrypto.sha256Hex(Data(b.utf8)), scopes: [.bridge]),
            ])
            config = try file.config(log: logger)
            // The URL is only known after binding; write the credentials file once the port is bound.
            _ = out
        } else {
            guard let path = configPath else { die("--config <file> is required (or --ephemeral)") }
            var file = try PreviewConfigFile.load(try Data(contentsOf: URL(fileURLWithPath: path)))
            if let port { file.port = port }
            if let host { file.host = host }
            config = try file.config(log: logger)
        }
    } catch { die("\(error)") }

    let service = try PreviewService(config: config)
    let server = LoopbackServer(service: service)
    let bound: UInt16
    do { bound = try server.start() } catch { die("\(error)") }
    if let (p, b) = generated, let out = credentialsOut {
        let json = ["url": service.baseURL, "preview_token": p, "bridge_token": b]
        let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        do { try writeNewCredentials(data, to: out) }
        catch { die("Could not create a new private credentials file. Choose an unused path.") }
    }
    log("listening on \(service.baseURL) (loopback only, preview only, port \(bound))")
    signal(SIGINT) { _ in exit(0) }
    signal(SIGTERM) { _ in exit(0) }
    while true { sleep(3600) }

default:
    die("unknown command \(command)")
}
