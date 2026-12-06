// Minimal Model Context Protocol server: JSON-RPC 2.0 over newline-delimited
// stdio, tools only. Implements initialize, notifications/initialized, ping,
// tools/list and tools/call. See docs/adr/0002-mcp-server.md.

import Foundation

public struct ToolResult: Sendable {
    public enum Content: Sendable {
        case text(String)
        case image(data: Data, mimeType: String)
    }
    public var content: [Content]
    public var isError: Bool

    public init(_ content: [Content], isError: Bool = false) { self.content = content; self.isError = isError }
    public static func text(_ s: String) -> ToolResult { ToolResult([.text(s)]) }
    public static func error(_ s: String) -> ToolResult { ToolResult([.text(s)], isError: true) }

    var json: JSON {
        .object([
            "content": .array(content.map {
                switch $0 {
                case .text(let s): return ["type": "text", "text": .string(s)]
                case .image(let d, let m): return ["type": "image", "data": .string(d.base64EncodedString()), "mimeType": .string(m)]
                }
            }),
            "isError": .bool(isError),
        ])
    }
}

public struct Tool: Sendable {
    public let name: String
    public let description: String
    public let inputSchema: JSON
    public let call: @Sendable (JSON) async throws -> ToolResult

    public init(name: String, description: String, inputSchema: JSON, call: @escaping @Sendable (JSON) async throws -> ToolResult) {
        self.name = name; self.description = description; self.inputSchema = inputSchema; self.call = call
    }
}

public final class MCPServer: @unchecked Sendable {
    public static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public let name: String
    public let version: String
    public let instructions: String?
    private var tools: [String: Tool] = [:]
    private var order: [String] = []

    public init(name: String, version: String, instructions: String? = nil, tools: [Tool]) {
        self.name = name; self.version = version; self.instructions = instructions
        for t in tools { self.tools[t.name] = t; order.append(t.name) }
    }

    /// Handle one incoming line; returns the line to write back, or nil for notifications.
    public func handle(line: Data) async -> Data? {
        let msg: JSON
        do { msg = try JSON.parse(line) } catch { return Self.error(id: .null, code: -32700, "Parse error").serialized() }
        guard case .object = msg, let method = msg["method"]?.string else {
            return Self.error(id: msg["id"] ?? .null, code: -32600, "Invalid request").serialized()
        }
        guard let id = msg["id"] else { return nil } // notification
        let params = msg["params"] ?? .object([:])
        let result: JSON
        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.string ?? ""
            var r: [String: JSON] = [
                "protocolVersion": .string(Self.supportedVersions.contains(asked) ? asked : Self.supportedVersions[0]),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": .string(name), "version": .string(version)],
            ]
            if let instructions { r["instructions"] = .string(instructions) }
            result = .object(r)
        case "ping":
            result = .object([:])
        case "tools/list":
            result = ["tools": .array(order.compactMap { tools[$0] }.map {
                ["name": .string($0.name), "description": .string($0.description), "inputSchema": $0.inputSchema]
            })]
        case "tools/call":
            guard let n = params["name"]?.string, let tool = tools[n] else {
                return Self.error(id: id, code: -32602, "Unknown tool: \(params["name"]?.string ?? "?")").serialized()
            }
            do { result = try await tool.call(params["arguments"] ?? .object([:])).json }
            catch { result = ToolResult.error("\(error)").json }
        default:
            return Self.error(id: id, code: -32601, "Method not found: \(method)").serialized()
        }
        return JSON.object(["jsonrpc": "2.0", "id": id, "result": result]).serialized()
    }

    static func error(id: JSON, code: Int, _ message: String) -> JSON {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }

    /// Serve newline-delimited JSON-RPC on stdin/stdout until EOF. Logs go to stderr only.
    public func runStdio() async {
        while let line = readLine(strippingNewline: true) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if let out = await handle(line: Data(line.utf8)) {
                FileHandle.standardOutput.write(out + Data("\n".utf8))
            }
        }
    }
}
