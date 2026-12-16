import Foundation

/// Deterministic, fail-closed entity resolver for agentic MCP inputs.
/// Accepts immutable UUIDs OR canonical handles (`provider:label`, unique `provider_id`, unique name/alias).
/// Always resolves to an immutable UUID at call time and fails closed with exact candidate options on ambiguity.
public enum EntityResolver {
    public static let integrationAliases: [String: String] = [
        "gemini subscription": "gemini-consumer",
        "google ai": "gemini-consumer",
        "google one": "gemini-consumer",
        "google": "gemini-consumer",
        "gemini": "gemini-consumer",
        "grok": "grok-subscription",
        "supergrok": "grok-subscription",
        "grok premium": "grok-subscription",
        "grok bot": "grok-subscription",
        "claude code": "claude-subscription",
        "claude max": "claude-subscription",
        "claude pro": "claude-subscription",
        "claude": "claude-subscription",
        "chatgpt": "chatgpt",
        "x dev": "x-api",
        "x developer": "x-api",
        "x developer console": "x-api",
        "x developer api": "x-api",
        "twitter api": "x-api",
        "xai api": "xai",
        "grok api": "xai",
        "refero mcp": "mcp-service",
        "mcp": "mcp-service",
        "together ai": "together",
        "neon": "neon",
        "neon postgres": "neon",
        "azure": "azure-subscription",
        "vercel ai": "vercel-ai-gateway"
    ]

    public static func resolveIntegrationID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let aliased = integrationAliases[lower] ?? trimmed
        if let exact = Catalogue.integrations.first(where: {
            $0.id.caseInsensitiveCompare(aliased) == .orderedSame
                || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return exact.id
        }
        return nil
    }

    public static func resolveAccount(_ raw: String, in state: PersistentState) throws -> ConnectedAccount {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            throw ValidationError.message("Account identifier is empty. Pass an account_id UUID or canonical handle from get_workspace.")
        }
        // 1. Exact UUID
        if let uuid = UUID(uuidString: query) {
            if let match = state.accounts.first(where: { $0.id == uuid }) { return match }
            throw ValidationError.message("Account UUID \(uuid.uuidString) not found. Available wallets: \(accountListSummary(state.accounts))")
        }
        let lower = query.lowercased()
        // 2. Exact canonicalHandle (e.g. "x-api:personal")
        let handleMatches = state.accounts.filter { $0.canonicalHandle.caseInsensitiveCompare(query) == .orderedSame }
        if handleMatches.count == 1 { return handleMatches[0] }
        if handleMatches.count > 1 { throw ambiguousAccount(query, matches: handleMatches) }

        // 3. Colon-delimited "provider:label" with alias resolution
        if let colon = query.firstIndex(of: ":") {
            let left = String(query[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(query[query.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedProvider = resolveIntegrationID(left) ?? left.lowercased()
            let pairMatches = state.accounts.filter { acct in
                acct.integrationID.caseInsensitiveCompare(resolvedProvider) == .orderedSame &&
                (acct.label.caseInsensitiveCompare(right) == .orderedSame
                 || acct.canonicalHandle.hasSuffix(":\(right.lowercased())"))
            }
            if pairMatches.count == 1 { return pairMatches[0] }
            if pairMatches.count > 1 { throw ambiguousAccount(query, matches: pairMatches) }
        }

        // 4. Unique provider ID / provider name / alias
        if let integrationID = resolveIntegrationID(query) {
            let providerMatches = state.accounts.filter { $0.integrationID == integrationID }
            if providerMatches.count == 1 { return providerMatches[0] }
            if providerMatches.count > 1 { throw ambiguousAccount(query, matches: providerMatches) }
        }

        // 5. Unique exact label or "Provider · Label"
        let displayMatches = state.accounts.filter { acct in
            let provider = Catalogue.integration(acct.integrationID)?.name ?? acct.integrationID
            return acct.label.caseInsensitiveCompare(query) == .orderedSame
                || "\(provider) · \(acct.label)".caseInsensitiveCompare(query) == .orderedSame
                || acct.integrationID.lowercased() == lower
        }
        if displayMatches.count == 1 { return displayMatches[0] }
        if displayMatches.count > 1 { throw ambiguousAccount(query, matches: displayMatches) }

        throw ValidationError.message("Unknown account “\(query)”. Pass an exact account_id UUID or canonical handle from get_workspace. Available wallets: \(accountListSummary(state.accounts))")
    }

    public static func resolveSchedule(_ raw: String, in state: PersistentState) throws -> SubscriptionSchedule {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            throw ValidationError.message("schedule_id is empty. Use a scheduleID from get_workspace or get_renewals.")
        }
        if let uuid = UUID(uuidString: query) {
            if let match = state.subscriptions.first(where: { $0.id == uuid }) { return match }
            throw ValidationError.message("Subscription schedule \(uuid.uuidString) not found. Available schedules: \(scheduleListSummary(state))")
        }
        // Unique exact name match
        let nameMatches = state.subscriptions.filter { $0.name.caseInsensitiveCompare(query) == .orderedSame }
        if nameMatches.count == 1 { return nameMatches[0] }
        if nameMatches.count > 1 { throw ambiguousSchedule(query, matches: nameMatches, state: state) }

        // Unique schedule belonging to a uniquely resolved account
        if let acct = try? resolveAccount(query, in: state) {
            let acctSubs = state.subscriptions.filter { $0.accountID == acct.id }
            if acctSubs.count == 1 { return acctSubs[0] }
            if acctSubs.count > 1 { throw ambiguousSchedule(query, matches: acctSubs, state: state) }
        }
        throw ValidationError.message("Subscription schedule “\(query)” not found. Pass an exact scheduleID UUID from get_workspace or get_renewals. Available schedules: \(scheduleListSummary(state))")
    }

    private static func ambiguousAccount(_ query: String, matches: [ConnectedAccount]) -> ValidationError {
        let options = matches.map { "\($0.canonicalHandle) (\($0.id.uuidString))" }.joined(separator: ", ")
        return .message("Account “\(query)” is ambiguous (\(matches.count) matches). Specify one exact account_id or handle: \(options)")
    }

    private static func ambiguousSchedule(_ query: String, matches: [SubscriptionSchedule], state: PersistentState) -> ValidationError {
        let options = matches.map { sub in
            let acct = sub.accountID.flatMap { id in state.accounts.first { $0.id == id }?.canonicalHandle } ?? "unassigned"
            return "\(sub.name) [\(acct)] (\(sub.id.uuidString))"
        }.joined(separator: ", ")
        return .message("Schedule “\(query)” is ambiguous (\(matches.count) matches). Specify one exact schedule_id: \(options)")
    }

    public static func accountListSummary(_ accounts: [ConnectedAccount]) -> String {
        if accounts.isEmpty { return "none yet" }
        return accounts.prefix(12).map { "\($0.canonicalHandle) (\($0.id.uuidString))" }.joined(separator: ", ")
            + (accounts.count > 12 ? " (+\(accounts.count - 12) more)" : "")
    }

    public static func scheduleListSummary(_ state: PersistentState) -> String {
        if state.subscriptions.isEmpty { return "none yet" }
        return state.subscriptions.prefix(10).map { "\($0.name) (\($0.id.uuidString))" }.joined(separator: ", ")
            + (state.subscriptions.count > 10 ? " (+\(state.subscriptions.count - 10) more)" : "")
    }
}
