import Foundation
import UnifaiCore

// Unifai MCP server (v0.5.0): newline-delimited JSON-RPC 2.0 over stdio.
// Single-writer safety: reads state.json and writes ONLY immutable append-only proposal & withdrawal
// files into proposals/ for approval (or user-configured auto-apply) inside Unifai.app.
// Never modifies state.json, never opens Keychain, never touches the network, and never mutates/deletes existing files.

let serverVersion = "0.5.0"
let supportedProtocols = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

func dataDirectory() -> URL {
    let args = CommandLine.arguments
    if let index = args.firstIndex(of: "--data-directory"), args.indices.contains(index + 1) {
        return URL(fileURLWithPath: (args[index + 1] as NSString).expandingTildeInPath, isDirectory: true)
    }
    if let path = ProcessInfo.processInfo.environment["UNIFAI_DATA_DIR"], !path.isEmpty {
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Unifai", isDirectory: true)
}

let repository = StateRepository(directory: dataDirectory())

struct ToolError: Error { let message: String }

/// 19 focused tools: 11 strictly validated read tools + 8 strictly validated write/queue tools.
let tools: [[String: Any]] = AgentTools.definitions + AgentProposalTools.definitions

func callTool(_ name: String, _ arguments: [String: Any]) throws -> Data {
    let state: PersistentState
    do { state = try repository.load() }
    catch { throw ToolError(message: "Could not read Unifai data at \(repository.file.path): \(error.localizedDescription)") }
    if AgentProposalTools.handles(name) {
        return try AgentProposalTools.call(name, arguments: arguments, state: state, dataDirectory: repository.directory)
    }
    let rates = RateStore(directory: repository.directory).load()
    return try AgentTools.call(name, arguments: arguments, state: state, rates: rates, dataDirectory: repository.directory)
}

func send(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([0x0A]))
}

func reply(_ id: Any, result: [String: Any]) { send(["jsonrpc": "2.0", "id": id, "result": result]) }
func fail(_ id: Any, code: Int, message: String) { send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]) }

func handle(_ message: [String: Any]) {
    let method = message["method"] as? String
    guard let id = message["id"], !(id is NSNull) else { return } // Notifications need no reply.
    let params = message["params"] as? [String: Any] ?? [:]
    switch method {
    case "initialize":
        let requested = params["protocolVersion"] as? String ?? supportedProtocols[0]
        reply(id, result: [
            "protocolVersion": supportedProtocols.contains(requested) ? requested : supportedProtocols[0],
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "unifai", "title": "Unifai", "version": serverVersion],
            "instructions": "Unifai agentic finance MCP server (v0.5.0). Start EVERY conversation with get_workspace to get ledger_state_hash, all wallets (with UUID + canonical handle like x-api:personal), all subscription schedules WITH schedule_id (active, cancelling, and paused), non-cash credit grants/vouchers, pending proposals, urgent check-ins, and data health. Use list_catalogue before creating a wallet for an unknown provider. Use get_spending_breakdown, get_account_details, get_payment, get_renewals (view=all|outlook|checkins), get_monthly_close, get_headroom, get_timeline, get_mcp_activity, and list_proposals for deep inspection. For multi-step edits (e.g. plan upgrade with proration, receipt import + superseding old estimates + promo vouchers + wallet label fix), bundle everything into ONE atomic stage_changeset call; preview first with dry_run: true and pass base_ledger_hash from get_workspace. Use withdraw_proposal (or supersedes_proposal_id) to cleanly retract mistaken pending drafts. All account parameters accept UUIDs or canonical handles (fail-closed on ambiguity). state.json is never modified directly by MCP; all changes flow through append-only proposals/ into Unifai.app. Always keep cash paid, estimates/lower-bound detections, accruing usage, expected renewals, remaining credit, and non-cash vouchers separate."
        ])
    case "ping":
        reply(id, result: [:])
    case "tools/list":
        reply(id, result: ["tools": tools])
    case "tools/call":
        guard let name = params["name"] as? String else { return fail(id, code: -32602, message: "Missing tool name.") }
        guard tools.contains(where: { $0["name"] as? String == name }) else { return fail(id, code: -32602, message: "Unknown tool: \(name)") }
        let rawArgs = params["arguments"]
        let toolArgs: [String: Any]
        if rawArgs == nil || rawArgs is NSNull {
            toolArgs = [:]
        } else if let dict = rawArgs as? [String: Any] {
            toolArgs = dict
        } else {
            return fail(id, code: -32602, message: "arguments must be a JSON object.")
        }
        do {
            let data = try callTool(name, toolArgs)
            var result: [String: Any] = ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]], "isError": false]
            if let structured = try? JSONSerialization.jsonObject(with: data) {
                result["structuredContent"] = structured is [Any] ? ["items": structured] : structured
            }
            reply(id, result: result)
        } catch let error as ToolError {
            reply(id, result: ["content": [["type": "text", "text": error.message]], "isError": true])
        } catch {
            reply(id, result: ["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
        }
    default:
        fail(id, code: -32601, message: "Method not found: \(method ?? "")")
    }
}

while let line = readLine(strippingNewline: true) {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
    guard let data = line.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) else {
        send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]]); continue
    }
    if let batch = json as? [[String: Any]] { batch.forEach(handle) }
    else if let message = json as? [String: Any] { handle(message) }
}
