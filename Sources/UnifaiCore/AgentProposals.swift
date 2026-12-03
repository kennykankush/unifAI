import Foundation
import CryptoKit

/// A structured, non-destructive change proposal written by a connected coding agent (Claude Code,
/// Codex, Antigravity) into `<dataDirectory>/proposals/` for 1-click human review inside Unifai.app.
///
/// Security contract:
/// - `unifai-mcp` NEVER writes `state.json`, NEVER accesses Keychain, and NEVER exposes delete tools.
/// - Every proposal carries a required `idempotencyKey` so LLM retries never double-queue or double-post.
/// - Headlines and diff chips are computed deterministically from typed fields by `AgentProposalGuardrails`,
///   not trusted from raw LLM free text.
public struct AgentProposal: Codable, Identifiable, Equatable {
    public enum Status: String, Codable, Equatable {
        case pending
        case approved
        case rejected
    }

    public struct InitialPlanPayload: Codable, Equatable {
        public var name: String
        public var price: Money
        public var cadence: BillingCadence
        public var nextRenewal: Date
        public var autoRecord: Bool
        public var paidAt: Date?
        public var reference: String
        public init(name: String, price: Money, cadence: BillingCadence = .monthly, nextRenewal: Date,
                    autoRecord: Bool = false, paidAt: Date? = nil, reference: String = "") {
            self.name = name; self.price = price; self.cadence = cadence; self.nextRenewal = nextRenewal
            self.autoRecord = autoRecord; self.paidAt = paidAt; self.reference = reference
        }
    }

    public enum RenewalDecision: String, Codable, Equatable {
        case markPaid = "mark_paid"
        case advanceAlreadyPaid = "advance_already_paid"
        case snooze = "snooze"
        case cancelOrPause = "cancel_or_pause"
    }

    public enum Action: Codable, Equatable {
        case recordPayment(accountID: UUID?, description: String, kind: PaymentKind, money: Money, paidAt: Date, reference: String)
        case upsertSubscription(scheduleID: UUID?, accountID: UUID?, name: String, price: Money, cadence: BillingCadence, nextRenewal: Date, autoRecord: Bool, paidAt: Date?, reference: String)
        case renewalAction(scheduleID: UUID, decision: RenewalDecision, amount: Money?, paidAt: Date?, reference: String, updateFuturePrice: Bool, snoozeDays: Int?, endsOn: Date?, removeUnconfirmedAuto: Bool)
        case updateAccountWiring(accountID: UUID, label: String?, loginIdentity: String?, loginMethod: String?, billingPlatform: String?, billingIdentity: String?, tags: [String]?, notes: String?)
        case createManualWallet(integrationID: String, label: String, loginIdentity: String?, loginMethod: String?, billingPlatform: String?, billingIdentity: String?, tags: [String]?, notes: String?, initialPlan: InitialPlanPayload?)
        case importReceiptBatch(csv: String)
        case requestRefresh(accountID: UUID?)
    }

    public var id: UUID
    public var idempotencyKey: String
    public var sourceAgent: String
    public var createdAt: Date
    public var reason: String?
    public var action: Action
    public var status: Status
    public var resolvedAt: Date?

    public init(id: UUID = UUID(), idempotencyKey: String, sourceAgent: String, createdAt: Date = .now,
                reason: String? = nil, action: Action, status: Status = .pending, resolvedAt: Date? = nil) {
        self.id = id
        self.idempotencyKey = idempotencyKey
        self.sourceAgent = sourceAgent
        self.createdAt = createdAt
        self.reason = reason
        self.action = action
        self.status = status
        self.resolvedAt = resolvedAt
    }

    public var displayAgentName: String {
        let lower = sourceAgent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "claude", "claude-code", "claudecode": return "Claude Code"
        case "codex", "openai-codex": return "Codex"
        case "antigravity", "agy", "gemini": return "Antigravity"
        case "": return "Agent"
        default: return sourceAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public var shortKeyTag: String {
        let digest = SHA256.hash(data: Data(idempotencyKey.lowercased().utf8))
        return "#" + digest.prefix(2).map { String(format: "%02x", $0) }.joined()
    }
}

/// Deterministic pre-flight validation, target-wallet resolution, and diff presentation.
public enum AgentProposalGuardrails {
    public struct Check: Equatable, Identifiable {
        public enum Level: String, Codable, Equatable { case ok, warning, error }
        public var id: String { "\(level.rawValue):\(message)" }
        public var level: Level
        public var message: String
        public init(_ level: Level, _ message: String) { self.level = level; self.message = message }
    }

    public struct Evaluation: Equatable {
        public var targetAccountID: UUID?
        public var integrationID: String?
        public var headline: String
        public var diffChips: [String]
        public var checks: [Check]
        public var isValid: Bool { !checks.contains { $0.level == .error } }
        public var hasWarnings: Bool { checks.contains { $0.level == .warning } }
        public init(targetAccountID: UUID?, integrationID: String?, headline: String, diffChips: [String], checks: [Check]) {
            self.targetAccountID = targetAccountID; self.integrationID = integrationID
            self.headline = headline; self.diffChips = diffChips; self.checks = checks
        }
    }

    public static func cleanIdempotencyKey(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120,
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw ValidationError.message("idempotency_key must be 1–120 single-line characters.")
        }
        return trimmed
    }

    public static func evaluate(_ proposal: AgentProposal, against state: PersistentState, now: Date = .now) -> Evaluation {
        var checks: [Check] = []
        var chips: [String] = []

        func accountName(_ account: ConnectedAccount?) -> String {
            guard let account else { return "Unassigned" }
            let provider = Catalogue.integration(account.integrationID)?.name ?? account.integrationID
            return "\(provider) · \(account.label)"
        }

        switch proposal.action {
        case .recordPayment(let accountID, let desc, let kind, let money, let paidAt, let reference):
            let acct = accountID.flatMap { id in state.accounts.first { $0.id == id } }
            if let accountID, acct == nil {
                checks.append(.init(.error, "Target account UUID \(accountID.uuidString.prefix(8)) not found."))
            }
            let record = PaymentRecord(accountID: accountID, description: desc, kind: kind, money: money, paidAt: paidAt, reference: reference)
            do {
                try Ledger.validate(record, existing: state.payments, now: now)
                checks.append(.init(.ok, "Valid ledger entry"))
            } catch {
                checks.append(.init(.error, error.localizedDescription))
            }
            // Soft duplicate detector (same wallet + same day + same money)
            let sameDayDup = state.payments.contains { existing in
                existing.accountID == accountID && existing.money == money
                    && Calendar.current.isDate(existing.paidAt, inSameDayAs: paidAt)
            }
            if sameDayDup {
                checks.append(.init(.warning, "Similar \(money.plainText) payment already exists on that day"))
            } else {
                checks.append(.init(.ok, "No duplicate detected"))
            }
            let sign = kind == .refund ? "+" : "−"
            chips.append("\(sign)\(money.plainText) \(kind.rawValue)")
            chips.append("Wallet: \(accountName(acct))")
            chips.append("Date: \(paidAt.formatted(date: .abbreviated, time: .omitted))")
            if !reference.isEmpty { chips.append("Ref: \(reference)") }
            return Evaluation(
                targetAccountID: acct?.id,
                integrationID: acct?.integrationID,
                headline: "Log \(money.plainText) \(kind.rawValue.lowercased()) → \(acct.map { Catalogue.integration($0.integrationID)?.name ?? $0.label } ?? desc)",
                diffChips: chips,
                checks: checks
            )

        case .upsertSubscription(let scheduleID, let accountID, let name, let price, let cadence, let nextRenewal, let autoRecord, let paidAt, let reference):
            let acct = accountID.flatMap { id in state.accounts.first { $0.id == id } }
            if accountID != nil, acct == nil {
                checks.append(.init(.error, "Target account UUID not found."))
            }
            let sched = SubscriptionSchedule(id: scheduleID ?? UUID(), accountID: accountID, name: name, price: price, cadence: cadence, nextRenewal: nextRenewal, autoRecord: autoRecord)
            do {
                try Ledger.validate(sched)
                checks.append(.init(.ok, "Valid subscription schedule"))
            } catch {
                checks.append(.init(.error, error.localizedDescription))
            }
            if let paidAt {
                let pay = PaymentRecord(accountID: accountID, description: name, kind: .subscription, money: price, paidAt: paidAt, reference: reference)
                do { try Ledger.validate(pay, existing: state.payments, now: now) }
                catch { checks.append(.init(.error, error.localizedDescription)) }
            }
            if let warn = SubscriptionWiringAdvisor.mismatchWarning(for: acct, in: state.accounts) {
                checks.append(.init(.warning, warn.message))
            }
            let cadenceShort = cadence == .yearly ? "/yr" : "/mo"
            chips.append("\(price.plainText)\(cadenceShort)")
            chips.append("Wallet: \(accountName(acct))")
            chips.append("Next: \(nextRenewal.formatted(date: .abbreviated, time: .omitted))")
            chips.append(autoRecord ? "Auto-record & verify" : "Ask me first")
            if let paidAt {
                chips.append("Logs paid \(paidAt.formatted(date: .abbreviated, time: .omitted))")
            }
            let verb = scheduleID != nil && state.subscriptions.contains(where: { $0.id == scheduleID }) ? "Update" : "Track"
            return Evaluation(
                targetAccountID: acct?.id,
                integrationID: acct?.integrationID,
                headline: "\(verb) \(name) (\(price.plainText)\(cadenceShort))",
                diffChips: chips,
                checks: checks
            )

        case .renewalAction(let scheduleID, let decision, let amount, let paidAt, let reference, let updateFuturePrice, let snoozeDays, let endsOn, let removeUnconfirmedAuto):
            guard let sched = state.subscriptions.first(where: { $0.id == scheduleID }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Update subscription renewal",
                                  diffChips: ["Schedule not found"], checks: [.init(.error, "Subscription schedule no longer exists.")])
            }
            let acct = sched.accountID.flatMap { id in state.accounts.first { $0.id == id } }
            let nextDate = RenewalCheckIn.advancedNextRenewal(for: sched, now: now).formatted(date: .abbreviated, time: .omitted)
            switch decision {
            case .markPaid:
                let money = amount ?? sched.price
                let date = min(paidAt ?? now, now)
                let pay = PaymentRecord(accountID: sched.accountID, description: sched.name, kind: .subscription, money: money, paidAt: date, reference: reference)
                do {
                    try Ledger.validate(pay, existing: state.payments, now: now)
                    checks.append(.init(.ok, "Advances renewal to \(nextDate)"))
                } catch {
                    checks.append(.init(.error, error.localizedDescription))
                }
                chips.append("Paid \(money.plainText) on \(date.formatted(date: .abbreviated, time: .omitted))")
                chips.append("Next renewal → \(nextDate)")
                if updateFuturePrice { chips.append("Updates future price") }
                return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                                  headline: "Confirm \(sched.name) paid (\(money.plainText))", diffChips: chips, checks: checks)

            case .advanceAlreadyPaid:
                checks.append(.init(.ok, "Zero duplicate payment"))
                chips.append("Advance \(sched.nextRenewal.formatted(date: .abbreviated, time: .omitted)) → \(nextDate)")
                return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                                  headline: "Advance \(sched.name) to \(nextDate)", diffChips: chips, checks: checks)

            case .snooze:
                let days = max(1, snoozeDays ?? 3)
                checks.append(.init(.ok, "Hides check-in for \(days)d"))
                chips.append("Snooze \(days) day\(days == 1 ? "" : "s")")
                return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                                  headline: "Snooze \(sched.name) check-in (\(days)d)", diffChips: chips, checks: checks)

            case .cancelOrPause:
                checks.append(.init(.ok, "Keeps all past payment history"))
                if let endsOn {
                    chips.append("Cancels on \(endsOn.formatted(date: .abbreviated, time: .omitted))")
                } else {
                    chips.append("Pause immediately")
                }
                if removeUnconfirmedAuto { chips.append("Drops unconfirmed Auto entries") }
                return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                                  headline: endsOn != nil ? "Cancel \(sched.name) after current period" : "Pause & cancel \(sched.name)",
                                  diffChips: chips, checks: checks)
            }

        case .updateAccountWiring(let accountID, let label, let loginIdentity, let loginMethod, let billingPlatform, let billingIdentity, let tags, let notes):
            guard let acct = state.accounts.first(where: { $0.id == accountID }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Update account wiring",
                                  diffChips: [], checks: [.init(.error, "Account not found.")])
            }
            if let label, !label.isEmpty { chips.append("Label: \(label)") }
            if let loginIdentity, !loginIdentity.isEmpty {
                let prefix = (loginMethod?.isEmpty == false) ? "\(loginMethod!) · " : ""
                chips.append("Login: \(prefix)\(loginIdentity)")
            } else if let loginMethod, !loginMethod.isEmpty {
                chips.append("Sign-in: \(loginMethod)")
            }
            if let billingPlatform, !billingPlatform.isEmpty {
                let biller = (billingIdentity?.isEmpty == false) ? " · \(billingIdentity!)" : ""
                chips.append("Rail: \(billingPlatform)\(biller)")
            } else if let billingIdentity, !billingIdentity.isEmpty {
                chips.append("Payer: \(billingIdentity)")
            }
            if let tags, !tags.isEmpty { chips.append("Tags: \(tags.joined(separator: ", "))") }
            if let notes, !notes.isEmpty { chips.append("Note: \(notes)") }
            if chips.isEmpty {
                checks.append(.init(.error, "Provide at least one field to update (label, login, rail, tags, or notes)."))
            } else {
                checks.append(.init(.ok, "Metadata only · 0 cash impact"))
            }
            return Evaluation(
                targetAccountID: acct.id,
                integrationID: acct.integrationID,
                headline: "Wire \(Catalogue.integration(acct.integrationID)?.name ?? acct.integrationID) · \(acct.label)",
                diffChips: chips,
                checks: checks
            )

        case .createManualWallet(let integrationID, let label, let loginIdentity, let loginMethod, let billingPlatform, let billingIdentity, let tags, _, let initialPlan):
            guard let integration = Catalogue.integration(integrationID), integration.category != .discovery, integration.category != .development else {
                return Evaluation(targetAccountID: nil, integrationID: integrationID, headline: "Create wallet",
                                  diffChips: [], checks: [.init(.error, "Unknown integration ID “\(integrationID)”.")])
            }
            let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanLabel.isEmpty {
                checks.append(.init(.error, "Wallet label is required."))
            } else if state.accounts.contains(where: { $0.integrationID == integrationID && $0.label.caseInsensitiveCompare(cleanLabel) == .orderedSame }) {
                checks.append(.init(.error, "\(integration.name) · \(cleanLabel) already exists."))
            } else {
                checks.append(.init(.ok, "New tracked wallet"))
            }
            if let loginIdentity, !loginIdentity.isEmpty {
                chips.append("Login: \((loginMethod?.isEmpty == false ? "\(loginMethod!) · " : ""))\(loginIdentity)")
            }
            if let billingPlatform, !billingPlatform.isEmpty {
                chips.append("Rail: \(billingPlatform)\(billingIdentity.map { $0.isEmpty ? "" : " · \($0)" } ?? "")")
            }
            if let tags, !tags.isEmpty { chips.append("Tags: \(tags.joined(separator: ", "))") }
            if let plan = initialPlan {
                let candidateSchedule = SubscriptionSchedule(
                    accountID: nil,
                    name: plan.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? integration.name : plan.name,
                    price: plan.price,
                    cadence: plan.cadence,
                    nextRenewal: plan.nextRenewal,
                    autoRecord: plan.autoRecord
                )
                do {
                    try Ledger.validate(candidateSchedule)
                } catch {
                    checks.append(.init(.error, error.localizedDescription))
                }
                if let paidAt = plan.paidAt {
                    let candidatePay = PaymentRecord(accountID: nil, description: candidateSchedule.name, kind: .subscription,
                                                     money: plan.price, paidAt: paidAt, reference: plan.reference)
                    do { try Ledger.validate(candidatePay, existing: state.payments, now: now) }
                    catch { checks.append(.init(.error, error.localizedDescription)) }
                }
                let cadenceShort = plan.cadence == .yearly ? "/yr" : "/mo"
                chips.append("Plan: \(plan.price.plainText)\(cadenceShort)")
                if let paidAt = plan.paidAt {
                    chips.append("Logs paid \(paidAt.formatted(date: .abbreviated, time: .omitted))")
                }
            }
            return Evaluation(
                targetAccountID: nil,
                integrationID: integrationID,
                headline: initialPlan.map { "Add \(integration.name) · \($0.price.plainText)/\($0.cadence == .yearly ? "yr" : "mo")" } ?? "Add \(integration.name) · \(cleanLabel)",
                diffChips: chips,
                checks: checks
            )

        case .importReceiptBatch(let csv):
            do {
                let rows = try PaymentImport.parse(csv)
                let plan = try PaymentImport.plan(rows, into: state, now: now)
                checks.append(.init(.ok, "\(plan.summary.imported) new"))
                if plan.summary.replaced > 0 { checks.append(.init(.ok, "\(plan.summary.replaced) replaces Auto")) }
                if plan.summary.duplicates > 0 { checks.append(.init(.warning, "\(plan.summary.duplicates) duplicate skipped")) }
                chips.append("\(rows.count) receipt row\(rows.count == 1 ? "" : "s")")
                if !plan.summary.createdAccounts.isEmpty {
                    let count = plan.summary.createdAccounts.count
                    chips.append("+\(count) manual wallet\(count == 1 ? "" : "s")")
                }
                return Evaluation(
                    targetAccountID: nil,
                    integrationID: nil,
                    headline: "Import \(plan.summary.imported + plan.summary.replaced) receipt\(plan.summary.imported + plan.summary.replaced == 1 ? "" : "s")",
                    diffChips: chips,
                    checks: checks
                )
            } catch {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Import receipt batch",
                                  diffChips: [], checks: [.init(.error, error.localizedDescription)])
            }

        case .requestRefresh(let accountID):
            let acct = accountID.flatMap { id in state.accounts.first { $0.id == id } }
            if accountID != nil, acct == nil {
                checks.append(.init(.error, "Account not found."))
            } else {
                checks.append(.init(.ok, "Uses Unifai.app Keychain only"))
            }
            chips.append(acct.map { "Refresh \(accountName($0))" } ?? "Refresh all stale live wallets")
            return Evaluation(
                targetAccountID: acct?.id,
                integrationID: acct?.integrationID,
                headline: acct.map { "Refresh \(Catalogue.integration($0.integrationID)?.name ?? $0.label)" } ?? "Refresh live wallets",
                diffChips: chips,
                checks: checks
            )
        }
    }
}

/// Durable append-only file outbox at `<dataDirectory>/proposals/` separating MCP agent intent from `state.json`.
public struct ProposalOutbox {
    public static let maxProposalBytes = 512 * 1024
    public let directory: URL
    public var historyDirectory: URL { directory.appendingPathComponent("history", isDirectory: true) }

    public init(dataDirectory: URL) {
        self.directory = dataDirectory.appendingPathComponent("proposals", isDirectory: true)
    }

    private func fileName(forKey key: String) -> String {
        let hash = SHA256.hash(data: Data(key.lowercased().utf8))
        return hash.prefix(12).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Writes a proposal atomically with 0600 permissions. If an identical `idempotencyKey` already exists
    /// in pending or history, returns that existing proposal with `deduplicated == true`.
    public func enqueue(_ proposal: AgentProposal) throws -> (proposal: AgentProposal, deduplicated: Bool) {
        let key = try AgentProposalGuardrails.cleanIdempotencyKey(proposal.idempotencyKey)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: historyDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let name = fileName(forKey: key)
        let pendingURL = directory.appendingPathComponent(name)
        let historyURL = historyDirectory.appendingPathComponent(name)

        if let existing = readFile(pendingURL) { return (existing, true) }
        if let existing = readFile(historyURL) { return (existing, true) }

        var clean = proposal
        clean.idempotencyKey = key
        let data = try encoder().encode(clean)
        guard data.count <= Self.maxProposalBytes else {
            throw ValidationError.message("Proposal payload is too large.")
        }
        let tmp = directory.appendingPathComponent(".\(name).tmp-\(UUID().uuidString)")
        try data.write(to: tmp, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        _ = try fm.replaceItemAt(pendingURL, withItemAt: tmp)
        return (clean, false)
    }

    public func loadPending() -> [AgentProposal] {
        loadDirectory(directory)
            .filter { $0.status == .pending }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func loadHistory(limit: Int = 30) -> [AgentProposal] {
        Array(
            loadDirectory(historyDirectory)
                .sorted { ($0.resolvedAt ?? $0.createdAt) > ($1.resolvedAt ?? $1.createdAt) }
                .prefix(limit)
        )
    }

    /// Moves a resolved proposal from `proposals/` to `proposals/history/` atomically.
    public func archive(_ proposal: AgentProposal, status: AgentProposal.Status, now: Date = .now) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: historyDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var resolved = proposal
        resolved.status = status
        resolved.resolvedAt = now
        let name = fileName(forKey: proposal.idempotencyKey)
        let pendingURL = directory.appendingPathComponent(name)
        let historyURL = historyDirectory.appendingPathComponent(name)
        let data = try encoder().encode(resolved)
        let tmp = historyDirectory.appendingPathComponent(".\(name).tmp-\(UUID().uuidString)")
        try data.write(to: tmp, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        _ = try fm.replaceItemAt(historyURL, withItemAt: tmp)
        try? fm.removeItem(at: pendingURL)
    }

    private func loadDirectory(_ dir: URL) -> [AgentProposal] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return urls.compactMap { url -> AgentProposal? in
            guard url.pathExtension == "json" else { return nil }
            return readFile(url)
        }
    }

    private func readFile(_ url: URL) -> AgentProposal? {
        guard let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              attrs.isRegularFile == true,
              (attrs.fileSize ?? 0) <= Self.maxProposalBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder().decode(AgentProposal.self, from: data)
    }
}

/// Additive MCP proposal tools backed by `ProposalOutbox`.
/// Validates every proposal against live `state.json` before writing an atomic file to `proposals/`.
/// Never touches `state.json`, never touches Keychain, never performs network I/O, and never deletes records.
public enum AgentProposalTools {
    public struct QueueResponse: Codable, Equatable {
        public var queued: Bool
        public var deduplicated: Bool
        public var proposalID: UUID
        public var idempotencyKey: String
        public var status: String
        public var headline: String
        public var targetAccountID: UUID?
        public var diffChips: [String]
        public var checks: [CheckOutput]
        public var note: String

        public struct CheckOutput: Codable, Equatable {
            public var level: String
            public var message: String
            public init(level: String, message: String) { self.level = level; self.message = message }
        }
    }

    private static let keyProp: [String: Any] = [
        "type": "string",
        "description": "Stable unique key for this action (1–120 chars, e.g. \"xdev-topup-2026-12-04-10usd\"). Retrying with the same key deduplicates instead of creating a duplicate proposal."
    ]
    private static let agentProp: [String: Any] = [
        "type": "string",
        "description": "Calling agent identity, e.g. \"claude-code\", \"codex\", or \"antigravity\"."
    ]
    private static let reasonProp: [String: Any] = [
        "type": "string",
        "description": "Optional short context shown to the user in the review dock (max 240 chars)."
    ]
    private static let accountIDProp: [String: Any] = [
        "type": "string",
        "description": "Exact account UUID from get_balances."
    ]

    public static var definitions: [[String: Any]] {
        [
            definition(
                "propose_payment",
                "Propose logging a payment or top-up",
                "Queues a payment, credit top-up, usage charge or refund in Unifai's Command Review Dock for 1-click user approval. Does NOT modify state.json directly. Always check get_balances first to get the exact account_id.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "account_id": accountIDProp,
                    "description": ["type": "string", "description": "Short label for the charge, e.g. \"Grok API credits\" or \"SuperGrok monthly\"."],
                    "kind": ["type": "string", "enum": ["subscription", "top_up", "usage_charge", "refund"], "description": "Ledger payment category."],
                    "amount": ["type": "number", "description": "Positive monetary amount, e.g. 10 or 42.00."],
                    "currency": ["type": "string", "description": "3-letter ISO currency code, e.g. USD, SGD, EUR."],
                    "paid_at": ["type": "string", "description": "Optional YYYY-MM-DD or ISO 8601 timestamp (cannot be in the future). Defaults to today."],
                    "reference": ["type": "string", "description": "Optional receipt or invoice reference."],
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent", "description", "kind", "amount", "currency"]
            ),
            definition(
                "propose_subscription",
                "Propose tracking or updating a subscription",
                "Queues creating or updating a recurring subscription schedule (and optionally logging an already-paid initial charge) in Unifai's Command Review Dock. Defaults auto_record to false (Ask me first) so renewals wait for explicit user confirmation.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "schedule_id": ["type": "string", "description": "Optional existing subscription UUID to update. Omit to create a new schedule."],
                    "account_id": accountIDProp,
                    "name": ["type": "string", "description": "Plan name, e.g. \"SuperGrok\" or \"Claude Max\"."],
                    "amount": ["type": "number", "description": "Positive recurring price."],
                    "currency": ["type": "string", "description": "3-letter ISO currency code."],
                    "cadence": ["type": "string", "enum": ["monthly", "yearly"]],
                    "next_renewal": ["type": "string", "description": "Next renewal date (YYYY-MM-DD or ISO 8601)."],
                    "auto_record": ["type": "boolean", "default": false, "description": "false = Ask me first (recommended); true = Auto-record & verify."],
                    "paid_at": ["type": "string", "description": "Optional YYYY-MM-DD or ISO date if the user already paid for the current cycle."],
                    "reference": ["type": "string", "description": "Optional receipt reference when paid_at is set."],
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent", "name", "amount", "currency", "cadence", "next_renewal"]
            ),
            definition(
                "propose_renewal_action",
                "Propose resolving a due renewal check-in",
                "Queues a renewal check-in decision (mark_paid, advance_already_paid, snooze, or cancel_or_pause) for an existing schedule from get_renewal_checkins or get_renewals.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "schedule_id": ["type": "string", "description": "Exact subscription schedule UUID from get_renewal_checkins or get_renewals."],
                    "decision": ["type": "string", "enum": ["mark_paid", "advance_already_paid", "snooze", "cancel_or_pause"]],
                    "amount": ["type": "number", "description": "Optional actual paid amount when decision is mark_paid (defaults to schedule price)."],
                    "currency": ["type": "string", "description": "Optional currency when amount is set (defaults to schedule currency)."],
                    "paid_at": ["type": "string", "description": "Optional payment date (YYYY-MM-DD or ISO) when decision is mark_paid."],
                    "reference": ["type": "string", "description": "Optional receipt reference when decision is mark_paid."],
                    "update_future_price": ["type": "boolean", "default": false, "description": "When true with mark_paid, updates future scheduled price to amount."],
                    "snooze_days": ["type": "integer", "minimum": 1, "maximum": 90, "default": 3, "description": "Days to snooze when decision is snooze."],
                    "ends_on": ["type": "string", "description": "Optional cancellation date (YYYY-MM-DD) for cancel_or_pause; omit to pause immediately."],
                    "remove_unconfirmed_auto": ["type": "boolean", "default": false, "description": "When true with cancel_or_pause, removes unconfirmed Auto entries for this schedule."],
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent", "schedule_id", "decision"]
            ),
            definition(
                "propose_account_wiring",
                "Propose wiring an account or adding a manual wallet",
                "Queues updating an existing wallet's sign-in identity, billing rail, payer, tags or notes (when account_id is provided), OR creating a new manual tracked wallet with an optional initial subscription (when account_id is omitted and integration_id + label are provided). Never touches credentials.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "account_id": accountIDProp,
                    "integration_id": ["type": "string", "description": "Catalogue integration ID when creating a new manual wallet (e.g. \"grok-subscription\", \"claude-subscription\", \"mcp-service\", \"cursor\")."],
                    "label": ["type": "string", "description": "Account label (required when creating a new wallet; optional rename when account_id is set)."],
                    "login_identity": ["type": "string", "description": "Email or handle used to sign in."],
                    "login_method": ["type": "string", "description": "Sign-in method, e.g. \"Google\", \"Apple\", \"GitHub\", \"X\", \"Email\"."],
                    "billing_platform": ["type": "string", "description": "Billing rail, e.g. \"Direct / Stripe\", \"Apple App Store\", \"Prepaid Console\", \"Employer / Org\"."],
                    "billing_identity": ["type": "string", "description": "Payer email/Apple ID when billed via an intermediary or separate payer."],
                    "tags": ["type": "array", "items": ["type": "string"], "description": "Stack tags, e.g. [\"AI Brain\"], [\"AI Dev Tools\"], [\"MCP & Tools\"]."],
                    "notes": ["type": "string", "description": "Short single-line note (max 300 chars)."],
                    "initial_plan": [
                        "type": "object",
                        "description": "Optional initial subscription when creating a new manual wallet.",
                        "properties": [
                            "name": ["type": "string"],
                            "amount": ["type": "number"],
                            "currency": ["type": "string"],
                            "cadence": ["type": "string", "enum": ["monthly", "yearly"]],
                            "next_renewal": ["type": "string"],
                            "auto_record": ["type": "boolean", "default": false],
                            "paid_at": ["type": "string"],
                            "reference": ["type": "string"]
                        ],
                        "required": ["name", "amount", "currency", "cadence", "next_renewal"],
                        "additionalProperties": false
                    ],
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent"]
            ),
            definition(
                "propose_receipt_batch",
                "Propose importing a CSV batch of receipts",
                "Dry-runs a CSV receipt batch against Unifai's deduplication & Auto-replacement engine and queues it for 1-click user approval. Columns: date (YYYY-MM-DD), description, amount, currency, kind, account, account_label, reference.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "csv": ["type": "string", "description": "UTF-8 CSV text with header row."],
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent", "csv"]
            ),
            definition(
                "request_refresh",
                "Request a live wallet balance refresh",
                "Queues a request for Unifai.app to refresh one live wallet (or all stale live wallets if account_id is omitted) using Keychain credentials inside the app. unifai-mcp itself never reads Keychain or touches the network.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "account_id": accountIDProp,
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent"]
            )
        ]
    }

    public static func handles(_ name: String) -> Bool {
        definitions.contains { ($0["name"] as? String) == name }
    }

    private static func definition(_ name: String, _ title: String, _ description: String, _ properties: [String: Any],
                                   required: [String] = []) -> [String: Any] {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false]
        ]
    }

    public static func call(_ name: String, arguments: [String: Any], state: PersistentState, dataDirectory: URL, now: Date = .now) throws -> Data {
        guard let def = definitions.first(where: { $0["name"] as? String == name }),
              let schema = def["inputSchema"] as? [String: Any],
              let properties = schema["properties"] as? [String: Any] else {
            throw ValidationError.message("Unknown proposal tool: \(name)")
        }
        guard Set(arguments.keys).isSubset(of: Set(properties.keys)) else {
            let extra = Set(arguments.keys).subtracting(properties.keys).sorted().joined(separator: ", ")
            throw ValidationError.message("Unknown argument(s) for \(name): \(extra).")
        }
        for req in schema["required"] as? [String] ?? [] where arguments[req] == nil {
            throw ValidationError.message("\(req) is required.")
        }

        let idempotencyKey = try AgentProposalGuardrails.cleanIdempotencyKey(try reqString(arguments, "idempotency_key"))
        let sourceAgent = try reqString(arguments, "source_agent").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceAgent.isEmpty, sourceAgent.count <= 60 else {
            throw ValidationError.message("source_agent must be 1–60 characters.")
        }
        let reason = try optString(arguments, "reason").map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240)) }
        let cleanReason = reason?.isEmpty == true ? nil : reason

        let action: AgentProposal.Action
        switch name {
        case "propose_payment":
            let accountID = try optUUID(arguments, "account_id")
            let description = try reqString(arguments, "description").trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = try parseKind(try reqString(arguments, "kind"))
            let amount = try reqDecimal(arguments, "amount")
            let currency = try reqString(arguments, "currency").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let paidAt = try optDate(arguments, "paid_at") ?? now
            let reference = try optString(arguments, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            action = .recordPayment(accountID: accountID, description: description, kind: kind, money: Money(amount, currency), paidAt: paidAt, reference: reference)

        case "propose_subscription":
            let scheduleID = try optUUID(arguments, "schedule_id")
            let accountID = try optUUID(arguments, "account_id")
            let subName = try reqString(arguments, "name").trimmingCharacters(in: .whitespacesAndNewlines)
            let amount = try reqDecimal(arguments, "amount")
            let currency = try reqString(arguments, "currency").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let cadence = try parseCadence(try reqString(arguments, "cadence"))
            let nextRenewal = try reqDate(arguments, "next_renewal")
            let autoRecord = try optBool(arguments, "auto_record") ?? false
            let paidAt = try optDate(arguments, "paid_at")
            let reference = try optString(arguments, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            action = .upsertSubscription(scheduleID: scheduleID, accountID: accountID, name: subName, price: Money(amount, currency),
                                         cadence: cadence, nextRenewal: nextRenewal, autoRecord: autoRecord, paidAt: paidAt, reference: reference)

        case "propose_renewal_action":
            let scheduleID = try reqUUID(arguments, "schedule_id")
            let decisionRaw = try reqString(arguments, "decision")
            guard let decision = AgentProposal.RenewalDecision(rawValue: decisionRaw) else {
                throw ValidationError.message("decision must be mark_paid, advance_already_paid, snooze, or cancel_or_pause.")
            }
            var money: Money?
            if arguments["amount"] != nil {
                let amount = try reqDecimal(arguments, "amount")
                let schedCurrency = state.subscriptions.first(where: { $0.id == scheduleID })?.price.currency
                let currency = (try optString(arguments, "currency")?.uppercased()) ?? schedCurrency ?? ""
                guard Money.validCurrency(currency) else { throw ValidationError.message("Provide a valid ISO currency code.") }
                money = Money(amount, currency)
            }
            let paidAt = try optDate(arguments, "paid_at")
            let reference = try optString(arguments, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let updateFuture = try optBool(arguments, "update_future_price") ?? false
            let snoozeDays = try optInt(arguments, "snooze_days", range: 1...90)
            let endsOn = try optDate(arguments, "ends_on")
            let removeAuto = try optBool(arguments, "remove_unconfirmed_auto") ?? false
            action = .renewalAction(scheduleID: scheduleID, decision: decision, amount: money, paidAt: paidAt, reference: reference,
                                    updateFuturePrice: updateFuture, snoozeDays: snoozeDays, endsOn: endsOn, removeUnconfirmedAuto: removeAuto)

        case "propose_account_wiring":
            let accountID = try optUUID(arguments, "account_id")
            let label = try optString(arguments, "label")
            let loginIdentity = try optString(arguments, "login_identity")
            let loginMethod = try optString(arguments, "login_method")
            let billingPlatform = try optString(arguments, "billing_platform")
            let billingIdentity = try optString(arguments, "billing_identity")
            let tags = try optStringArray(arguments, "tags")
            let notes = try optString(arguments, "notes")
            if let accountID {
                action = .updateAccountWiring(accountID: accountID, label: label, loginIdentity: loginIdentity, loginMethod: loginMethod,
                                              billingPlatform: billingPlatform, billingIdentity: billingIdentity, tags: tags, notes: notes)
            } else {
                let integrationID = try reqString(arguments, "integration_id").trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanLabel = try reqString(arguments, "label").trimmingCharacters(in: .whitespacesAndNewlines)
                var planPayload: AgentProposal.InitialPlanPayload?
                if let planObj = arguments["initial_plan"] as? [String: Any] {
                    let pName = try reqString(planObj, "name").trimmingCharacters(in: .whitespacesAndNewlines)
                    let pAmt = try reqDecimal(planObj, "amount")
                    let pCur = try reqString(planObj, "currency").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    let pCad = try parseCadence(try reqString(planObj, "cadence"))
                    let pNext = try reqDate(planObj, "next_renewal")
                    let pAuto = try optBool(planObj, "auto_record") ?? false
                    let pPaid = try optDate(planObj, "paid_at")
                    let pRef = try optString(planObj, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    planPayload = .init(name: pName, price: Money(pAmt, pCur), cadence: pCad, nextRenewal: pNext, autoRecord: pAuto, paidAt: pPaid, reference: pRef)
                } else if arguments["initial_plan"] != nil {
                    throw ValidationError.message("initial_plan must be an object.")
                }
                action = .createManualWallet(integrationID: integrationID, label: cleanLabel, loginIdentity: loginIdentity, loginMethod: loginMethod,
                                             billingPlatform: billingPlatform, billingIdentity: billingIdentity, tags: tags, notes: notes, initialPlan: planPayload)
            }

        case "propose_receipt_batch":
            let csv = try reqString(arguments, "csv")
            guard csv.utf8.count <= ProposalOutbox.maxProposalBytes - 4096 else {
                throw ValidationError.message("CSV batch is too large for a single proposal.")
            }
            action = .importReceiptBatch(csv: csv)

        case "request_refresh":
            let accountID = try optUUID(arguments, "account_id")
            action = .requestRefresh(accountID: accountID)

        default:
            throw ValidationError.message("Unknown proposal tool: \(name)")
        }

        let proposal = AgentProposal(idempotencyKey: idempotencyKey, sourceAgent: sourceAgent, createdAt: now, reason: cleanReason, action: action)
        let eval = AgentProposalGuardrails.evaluate(proposal, against: state, now: now)
        guard eval.isValid else {
            let errors = eval.checks.filter { $0.level == .error }.map(\.message).joined(separator: " ")
            throw ValidationError.message("Proposal failed validation: \(errors)")
        }

        let outbox = ProposalOutbox(dataDirectory: dataDirectory)
        let (stored, deduplicated) = try outbox.enqueue(proposal)
        let storedEval = deduplicated ? AgentProposalGuardrails.evaluate(stored, against: state, now: now) : eval
        let response = QueueResponse(
            queued: stored.status == .pending,
            deduplicated: deduplicated,
            proposalID: stored.id,
            idempotencyKey: stored.idempotencyKey,
            status: stored.status.rawValue,
            headline: storedEval.headline,
            targetAccountID: storedEval.targetAccountID,
            diffChips: storedEval.diffChips,
            checks: storedEval.checks.map { .init(level: $0.level.rawValue, message: $0.message) },
            note: deduplicated
                ? "An identical idempotency_key already exists (status: \(stored.status.rawValue)). state.json was not modified."
                : "Queued in Unifai's Command Review Dock for 1-click user approval. state.json was not modified."
        )
        return try AgentReport.encoder().encode(response)
    }

    private static func reqString(_ args: [String: Any], _ key: String) throws -> String {
        guard let value = args[key] as? String else { throw ValidationError.message("\(key) must be a string.") }
        return value
    }
    private static func optString(_ args: [String: Any], _ key: String) throws -> String? {
        guard let value = args[key], !(value is NSNull) else { return nil }
        guard let text = value as? String else { throw ValidationError.message("\(key) must be a string.") }
        return text
    }
    private static func optStringArray(_ args: [String: Any], _ key: String) throws -> [String]? {
        guard let value = args[key], !(value is NSNull) else { return nil }
        guard let arr = value as? [String] else { throw ValidationError.message("\(key) must be an array of strings.") }
        return arr
    }
    private static func optUUID(_ args: [String: Any], _ key: String) throws -> UUID? {
        guard let text = try optString(args, key) else { return nil }
        guard let id = UUID(uuidString: text) else { throw ValidationError.message("\(key) must be a valid UUID.") }
        return id
    }
    private static func reqUUID(_ args: [String: Any], _ key: String) throws -> UUID {
        guard let id = try optUUID(args, key) else { throw ValidationError.message("\(key) is required.") }
        return id
    }
    private static func optBool(_ args: [String: Any], _ key: String) throws -> Bool? {
        guard let raw = args[key], !(raw is NSNull) else { return nil }
        guard let number = raw as? NSNumber, String(cString: number.objCType) == "c" else {
            throw ValidationError.message("\(key) must be true or false.")
        }
        return number.boolValue
    }
    private static func optInt(_ args: [String: Any], _ key: String, range: ClosedRange<Int>) throws -> Int? {
        guard let raw = args[key], !(raw is NSNull) else { return nil }
        guard let number = raw as? NSNumber, String(cString: number.objCType) != "c",
              number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue,
              number.doubleValue >= Double(range.lowerBound), number.doubleValue <= Double(range.upperBound) else {
            throw ValidationError.message("\(key) must be an integer from \(range.lowerBound) to \(range.upperBound).")
        }
        return number.intValue
    }
    private static func reqDecimal(_ args: [String: Any], _ key: String) throws -> Decimal {
        guard let raw = args[key] else { throw ValidationError.message("\(key) is required.") }
        let dec: Decimal?
        if let number = raw as? NSNumber, String(cString: number.objCType) != "c", number.doubleValue.isFinite {
            dec = Decimal(string: number.stringValue)
        } else if let text = raw as? String {
            dec = Decimal(string: text.trimmingCharacters(in: .whitespaces))
        } else {
            dec = nil
        }
        guard let value = dec, value > 0 else {
            throw ValidationError.message("\(key) must be a positive number.")
        }
        return value
    }
    private static func optDate(_ args: [String: Any], _ key: String) throws -> Date? {
        guard let text = try optString(args, key) else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = .current; format.dateFormat = "yyyy-MM-dd"; format.isLenient = false
        if let date = format.date(from: text), format.string(from: date) == text { return date }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: text) { return date }
        iso.formatOptions.insert(.withFractionalSeconds)
        if let date = iso.date(from: text) { return date }
        throw ValidationError.message("\(key) must be YYYY-MM-DD or an ISO 8601 timestamp.")
    }
    private static func reqDate(_ args: [String: Any], _ key: String) throws -> Date {
        guard let date = try optDate(args, key) else { throw ValidationError.message("\(key) is required.") }
        return date
    }
    private static func parseKind(_ raw: String) throws -> PaymentKind {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "subscription": return .subscription
        case "top_up", "topup", "credit top-up", "credit_top_up": return .topUp
        case "usage_charge", "usage", "usage charge": return .usageCharge
        case "refund": return .refund
        default: throw ValidationError.message("kind must be subscription, top_up, usage_charge, or refund.")
        }
    }
    private static func parseCadence(_ raw: String) throws -> BillingCadence {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "monthly": return .monthly
        case "yearly", "annual": return .yearly
        default: throw ValidationError.message("cadence must be monthly or yearly.")
        }
    }
}
