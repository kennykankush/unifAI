import Foundation
import CryptoKit
import Darwin

/// A structured, auditable change proposal (single action or atomic multi-op Change Set) written by
/// a connected coding agent (Claude Code, Codex, Antigravity) into append-only `<dataDirectory>/proposals/`.
///
/// Security contract:
/// - `unifai-mcp` NEVER writes `state.json`, NEVER accesses Keychain, NEVER touches the network,
///   and NEVER overwrites or deletes existing files in `proposals/`.
/// - Every write proposal carries a required `idempotencyKey`. Reusing a key with an identical action
///   deduplicates safely; reusing a key with a DIFFERENT action throws an explicit conflict error.
/// - Withdrawals and superseding actions are append-only tombstones resolved solely by `Unifai.app`.
/// - Headlines, diff chips, and net cash deltas are computed deterministically from simulated state.
public struct AgentProposal: Codable, Identifiable, Equatable {
    public enum Status: String, Codable, Equatable {
        case pending
        case approved
        case rejected
        case withdrawn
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
        case resume = "resume"
        case confirmAllAuto = "confirm_all_auto"
    }

    public struct SettingsPayload: Codable, Equatable {
        public var displayCurrency: String?
        public var clearDisplayCurrency: Bool?
        public var monthlyBudget: Money?
        public var clearMonthlyBudget: Bool?
        public var budgetMonth: String?
        public var budgetMonthAmount: Money?
        public var clearBudgetMonth: Bool?
        public var coverageStart: Date?
        public var coverageComplete: Bool?
        public var markMonthReviewed: String?
        public var autoRefresh: Bool?
        public var mcpTracking: Bool?
        public var newsFeeds: Bool?
        public var newModels: Bool?
        public var addCustomTag: String?
        public var removeCustomTag: String?
        public var addRepository: String?
        public var includePrereleases: Bool?
        public var removeRepositorySlug: String?
        public var xHandles: [String]?
        public var dismissSuggestionID: String?
        public var autoApplyMode: AgentAutoApplyMode?
        public var autoApplyCap: Money?
        public init(displayCurrency: String? = nil, clearDisplayCurrency: Bool? = nil,
                    monthlyBudget: Money? = nil, clearMonthlyBudget: Bool? = nil,
                    budgetMonth: String? = nil, budgetMonthAmount: Money? = nil, clearBudgetMonth: Bool? = nil,
                    coverageStart: Date? = nil, coverageComplete: Bool? = nil, markMonthReviewed: String? = nil,
                    autoRefresh: Bool? = nil, mcpTracking: Bool? = nil, newsFeeds: Bool? = nil, newModels: Bool? = nil,
                    addCustomTag: String? = nil, removeCustomTag: String? = nil,
                    addRepository: String? = nil, includePrereleases: Bool? = nil, removeRepositorySlug: String? = nil,
                    xHandles: [String]? = nil, dismissSuggestionID: String? = nil,
                    autoApplyMode: AgentAutoApplyMode? = nil, autoApplyCap: Money? = nil) {
            self.displayCurrency = displayCurrency; self.clearDisplayCurrency = clearDisplayCurrency
            self.monthlyBudget = monthlyBudget; self.clearMonthlyBudget = clearMonthlyBudget
            self.budgetMonth = budgetMonth; self.budgetMonthAmount = budgetMonthAmount; self.clearBudgetMonth = clearBudgetMonth
            self.coverageStart = coverageStart; self.coverageComplete = coverageComplete; self.markMonthReviewed = markMonthReviewed
            self.autoRefresh = autoRefresh; self.mcpTracking = mcpTracking; self.newsFeeds = newsFeeds; self.newModels = newModels
            self.addCustomTag = addCustomTag; self.removeCustomTag = removeCustomTag
            self.addRepository = addRepository; self.includePrereleases = includePrereleases; self.removeRepositorySlug = removeRepositorySlug
            self.xHandles = xHandles; self.dismissSuggestionID = dismissSuggestionID
            self.autoApplyMode = autoApplyMode; self.autoApplyCap = autoApplyCap
        }
    }

    public indirect enum Action: Codable, Equatable {
        case recordPayment(accountID: UUID?, description: String, kind: PaymentKind, money: Money, paidAt: Date, reference: String)
        case editPayment(paymentID: UUID, accountID: UUID?, clearAccount: Bool?, description: String?, kind: PaymentKind?, money: Money?, paidAt: Date?, reference: String?)
        case confirmPayment(paymentID: UUID, verifiedAmount: Money?)
        case supersedePayment(targetPaymentID: UUID, accountID: UUID?, description: String, kind: PaymentKind, money: Money, paidAt: Date, reference: String)
        case voidPayment(paymentID: UUID, reason: String?)
        case restorePayment(paymentID: UUID)
        case recordCreditGrant(accountID: UUID?, description: String, money: Money, grantedAt: Date, expiresAt: Date?, source: String, reference: String, notes: String?)
        case voidCreditGrant(grantID: UUID)
        case upsertSubscription(scheduleID: UUID?, accountID: UUID?, clearAccount: Bool? = nil, name: String, price: Money, cadence: BillingCadence, nextRenewal: Date, autoRecord: Bool, paidAt: Date?, reference: String, status: SubscriptionStatus? = nil, newScheduleID: UUID? = nil)
        case planChange(scheduleID: UUID, newName: String, newPrice: Money, newCadence: BillingCadence, nextRenewal: Date, autoRecord: Bool?, chargeAmount: Money?, prorationCredit: Money?, effectiveDate: Date, reference: String, notes: String?)
        case renewalAction(scheduleID: UUID, decision: RenewalDecision, amount: Money?, paidAt: Date?, reference: String, updateFuturePrice: Bool, snoozeDays: Int?, endsOn: Date?, removeUnconfirmedAuto: Bool, resumeNextRenewal: Date? = nil)
        case removeSubscription(scheduleID: UUID)
        case updateAccountWiring(accountID: UUID, label: String?, loginIdentity: String?, loginMethod: String?, billingPlatform: String?, billingIdentity: String?, tags: [String]?, notes: String?, clearFields: [String]? = nil)
        case createManualWallet(integrationID: String, label: String, loginIdentity: String?, loginMethod: String?, billingPlatform: String?, billingIdentity: String?, tags: [String]?, notes: String?, initialPlan: InitialPlanPayload?, accountID: UUID? = nil)
        case switchAccountToManual(accountID: UUID)
        case removeAccount(accountID: UUID)
        case setLowBalanceAlert(accountID: UUID, threshold: Decimal?)
        case importReceiptBatch(csv: String, allowCreateWallet: Bool? = nil, supersedePaymentIDs: [UUID]? = nil)
        case updateSettings(SettingsPayload)
        case requestRefresh(accountID: UUID?)
        case linkMCPPurchase(server: String, name: String, plan: MCPPurchase.Plan, startedAt: Date, paymentID: UUID, scheduleID: UUID?)
        case changeSet(title: String?, operations: [Action])
    }

    public var id: UUID
    public var idempotencyKey: String
    public var sourceAgent: String
    public var createdAt: Date
    public var reason: String?
    public var action: Action
    public var status: Status
    public var resolvedAt: Date?
    /// Optional optimistic ledger hash from `get_workspace.ledgerStateHash`.
    public var baseLedgerHash: String?
    /// Optional prior pending proposal ID that this proposal cleanly supersedes (withdraws).
    public var supersedesProposalID: UUID?
    /// Preserved headline & diff chips frozen at resolution time so history rows never corrupt after state changes.
    public var resolvedHeadline: String?
    public var resolvedDiffChips: [String]?

    public init(id: UUID = UUID(), idempotencyKey: String, sourceAgent: String, createdAt: Date = .now,
                reason: String? = nil, action: Action, status: Status = .pending, resolvedAt: Date? = nil,
                baseLedgerHash: String? = nil, supersedesProposalID: UUID? = nil,
                resolvedHeadline: String? = nil, resolvedDiffChips: [String]? = nil) {
        self.id = id; self.idempotencyKey = idempotencyKey; self.sourceAgent = sourceAgent
        self.createdAt = createdAt; self.reason = reason; self.action = action
        self.status = status; self.resolvedAt = resolvedAt
        self.baseLedgerHash = baseLedgerHash; self.supersedesProposalID = supersedesProposalID
        self.resolvedHeadline = resolvedHeadline; self.resolvedDiffChips = resolvedDiffChips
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

/// Immutable append-only tombstone written by `withdraw_proposal` so `unifai-mcp` never mutates or deletes pending files.
public struct ProposalWithdrawal: Codable, Identifiable, Equatable {
    public var id: UUID
    public var targetProposalID: UUID?
    public var targetIdempotencyKey: String?
    public var sourceAgent: String
    public var reason: String?
    public var createdAt: Date
    public var supersededByProposalID: UUID?

    public init(id: UUID = UUID(), targetProposalID: UUID? = nil, targetIdempotencyKey: String? = nil,
                sourceAgent: String, reason: String? = nil, createdAt: Date = .now, supersededByProposalID: UUID? = nil) {
        self.id = id; self.targetProposalID = targetProposalID; self.targetIdempotencyKey = targetIdempotencyKey
        self.sourceAgent = sourceAgent; self.reason = reason; self.createdAt = createdAt
        self.supersededByProposalID = supersededByProposalID
    }

    public func matches(_ proposal: AgentProposal) -> Bool {
        if let tid = targetProposalID, tid == proposal.id { return true }
        if let tkey = targetIdempotencyKey, !tkey.isEmpty,
           tkey.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(proposal.idempotencyKey) == .orderedSame {
            return true
        }
        return false
    }
}

/// Deterministic pre-flight validation, simulation, conflict detection, and diff presentation.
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
        public var isZeroCash: Bool
        public var netCashDelta: [Money]
        /// Gross absolute cash movement summed across every cash-affecting op (never netted to zero!).
        public var grossCashMoved: [Money]
        public var containsDestructiveCashVoid: Bool
        public var touchedAccountIDs: Set<UUID>
        public var touchedScheduleIDs: Set<UUID>
        public var touchedPaymentIDs: Set<UUID>
        /// Structural signatures for newly created ref-less payments & schedules to detect duplicate peer drafts.
        public var newEntitySignatures: Set<String>
        public var conflicts: [String]
        public var isValid: Bool { !checks.contains { $0.level == .error } }
        public var hasWarnings: Bool { checks.contains { $0.level == .warning } || !conflicts.isEmpty }
        public var hasConflicts: Bool { !conflicts.isEmpty }

        public init(targetAccountID: UUID?, integrationID: String?, headline: String, diffChips: [String], checks: [Check],
                    isZeroCash: Bool = false, netCashDelta: [Money] = [], grossCashMoved: [Money] = [],
                    containsDestructiveCashVoid: Bool = false,
                    touchedAccountIDs: Set<UUID> = [], touchedScheduleIDs: Set<UUID> = [], touchedPaymentIDs: Set<UUID> = [],
                    newEntitySignatures: Set<String> = [], conflicts: [String] = []) {
            self.targetAccountID = targetAccountID; self.integrationID = integrationID
            self.headline = headline; self.diffChips = diffChips; self.checks = checks
            self.isZeroCash = isZeroCash; self.netCashDelta = netCashDelta; self.grossCashMoved = grossCashMoved
            self.containsDestructiveCashVoid = containsDestructiveCashVoid
            self.touchedAccountIDs = touchedAccountIDs; self.touchedScheduleIDs = touchedScheduleIDs
            self.touchedPaymentIDs = touchedPaymentIDs; self.newEntitySignatures = newEntitySignatures
            self.conflicts = conflicts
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

    public static func evaluate(_ proposal: AgentProposal, against state: PersistentState,
                                pendingPeers: [AgentProposal] = [], now: Date = .now) -> Evaluation {
        var eval = evaluateAction(proposal.action, against: state, now: now)
        var conflicts: [String] = []

        if let expectedHash = proposal.baseLedgerHash, !expectedHash.isEmpty, expectedHash != state.ledgerStateHash {
            conflicts.append("Ledger changed since staging (expected \(expectedHash), now \(state.ledgerStateHash)).")
        }

        // Inter-proposal conflict detection: catch two pending drafts mutating the same schedule or payment!
        for peer in pendingPeers where peer.id != proposal.id && peer.status == .pending {
            if proposal.supersedesProposalID == peer.id || peer.supersedesProposalID == proposal.id { continue }
            let peerEval = evaluateAction(peer.action, against: state, now: now)
            let sharedSubs = eval.touchedScheduleIDs.intersection(peerEval.touchedScheduleIDs)
            if !sharedSubs.isEmpty {
                conflicts.append("Conflicts with pending \(peer.shortKeyTag) (“\(peerEval.headline)”): both modify the same subscription schedule.")
            }
            let sharedPays = eval.touchedPaymentIDs.intersection(peerEval.touchedPaymentIDs)
            if !sharedPays.isEmpty {
                conflicts.append("Conflicts with pending \(peer.shortKeyTag) (“\(peerEval.headline)”): both modify the same payment.")
            }
            let sharedNew = eval.newEntitySignatures.intersection(peerEval.newEntitySignatures)
            if !sharedNew.isEmpty {
                conflicts.append("Conflicts with pending \(peer.shortKeyTag) (“\(peerEval.headline)”): both stage the same new payment or schedule.")
            }
        }

        if !conflicts.isEmpty {
            eval.conflicts = conflicts
            for c in conflicts {
                eval.checks.append(.init(.warning, c))
            }
        }
        return eval
    }

    /// Evaluates an action against `state` and computes exact before/after cash delta.
    public static func evaluateAction(_ action: AgentProposal.Action, against state: PersistentState, now: Date = .now) -> Evaluation {
        var checks: [Check] = []
        var chips: [String] = []
        var touchedAccounts = Set<UUID>()
        var touchedSchedules = Set<UUID>()
        var touchedPayments = Set<UUID>()
        var newSigs = Set<String>()
        var isZeroCash = true
        var destructiveVoid = false

        func sumGross(_ items: [Money]) -> [Money] {
            var map: [String: Decimal] = [:]
            for m in items where abs(m.amount) > 0 {
                map[m.currency.uppercased(), default: 0] += abs(m.amount)
            }
            return map.keys.sorted().map { Money(map[$0]!.rounded2, $0) }
        }

        func validateSingleLineField(_ raw: String?, name: String, maxLength: Int = 200) {
            guard let raw else { return }
            let val = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if val.isEmpty {
                checks.append(.init(.error, "\(name) cannot be empty — use clear_fields to clear optional fields."))
            } else if val.count > maxLength || !val.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                checks.append(.init(.error, "\(name) must be single-line and \(maxLength) characters or fewer."))
            }
        }

        func validateTagsField(_ raw: [String]?, allowEmpty: Bool = false) {
            guard let raw else { return }
            if !allowEmpty && raw.isEmpty {
                checks.append(.init(.error, "tags cannot be empty — use clear_fields: [\"tags\"] to clear tags."))
                return
            }
            for item in raw {
                let t = item.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty || t.count > 40 || !t.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                    checks.append(.init(.error, "Each tag must be non-empty, single-line, and 40 characters or fewer."))
                    return
                }
            }
        }

        func paymentSignature(accountID: UUID?, paidAt: Date, kind: PaymentKind, money: Money, reference: String) -> String? {
            guard reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let day = Calendar.current.startOfDay(for: paidAt).formatted(.iso8601.year().month().day())
            return "pay:\(accountID?.uuidString ?? "none"):\(day):\(kind.rawValue):\(money.currency.uppercased()):\(money.amount)"
        }

        func accountName(_ account: ConnectedAccount?) -> String {
            guard let account else { return "Unassigned" }
            let provider = Catalogue.integration(account.integrationID)?.name ?? account.integrationID
            return "\(provider) · \(account.label)"
        }

        func computeNetDelta(before: PersistentState, after: PersistentState) -> [Money] {
            let bMap = Dictionary(uniqueKeysWithValues: Ledger.paidTotals(before.activePayments, through: now).map { ($0.currency, $0.amount) })
            let aMap = Dictionary(uniqueKeysWithValues: Ledger.paidTotals(after.activePayments, through: now).map { ($0.currency, $0.amount) })
            let currencies = Set(bMap.keys).union(aMap.keys).sorted()
            return currencies.compactMap { cur -> Money? in
                let diff = (aMap[cur] ?? 0) - (bMap[cur] ?? 0)
                return diff == 0 ? nil : Money(diff.rounded2, cur)
            }
        }

        func signedDeltaChips(_ deltas: [Money]) -> [String] {
            deltas.map { m in
                let sign = m.amount >= 0 ? "+" : "−"
                return "Net \(sign)\(Money(abs(m.amount), m.currency).plainText)"
            }
        }

        switch action {
        case .recordPayment(let accountID, let desc, let kind, let money, let paidAt, let reference):
            isZeroCash = false
            let acct = accountID.flatMap { id in state.accounts.first { $0.id == id } }
            if let accountID {
                touchedAccounts.insert(accountID)
                if acct == nil { checks.append(.init(.error, "Target account UUID \(accountID.uuidString.prefix(8)) not found.")) }
            }
            let record = PaymentRecord(accountID: accountID, description: desc, kind: kind, money: money, paidAt: paidAt, reference: reference)
            do {
                try Ledger.validate(record, existing: state.payments, now: now)
                checks.append(.init(.ok, "Valid ledger entry"))
            } catch {
                checks.append(.init(.error, error.localizedDescription))
            }
            let overlaps = PaymentReconciliation.probableOverlaps(for: record, in: state.payments)
            if !overlaps.isEmpty {
                for ov in overlaps.prefix(2) { checks.append(.init(.warning, ov.reason)) }
            } else if let match = try? PaymentReconciliation.match(record, in: state.payments) {
                checks.append(.init(.warning, "Matches existing estimate “\(match.description)” (\(match.money.plainText)) — consider supersede_payment with \(match.id.uuidString)."))
            } else {
                checks.append(.init(.ok, "No duplicate detected"))
            }
            let sign = kind == .refund ? "+" : "−"
            let signedAmt = kind == .refund ? -money.amount : money.amount
            if let sig = paymentSignature(accountID: accountID, paidAt: paidAt, kind: kind, money: money, reference: reference) {
                newSigs.insert(sig)
            }
            chips.append("\(sign)\(money.plainText) \(kind.rawValue)")
            chips.append("Wallet: \(accountName(acct))")
            chips.append("Date: \(paidAt.formatted(date: .abbreviated, time: .omitted))")
            if !reference.isEmpty { chips.append("Ref: \(reference)") }
            return Evaluation(
                targetAccountID: acct?.id, integrationID: acct?.integrationID,
                headline: "Log \(money.plainText) \(kind.rawValue.lowercased()) → \(acct.map { Catalogue.integration($0.integrationID)?.name ?? $0.label } ?? desc)",
                diffChips: chips, checks: checks, isZeroCash: false,
                netCashDelta: [Money(signedAmt, money.currency)],
                grossCashMoved: sumGross([money]),
                touchedAccountIDs: touchedAccounts, newEntitySignatures: newSigs
            )

        case .editPayment(let paymentID, let accountID, let clearAccount, let desc, let kind, let money, let paidAt, let reference):
            touchedPayments.insert(paymentID)
            guard let existing = state.payments.first(where: { $0.id == paymentID }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Edit payment",
                                  diffChips: [], checks: [.init(.error, "Payment \(paymentID.uuidString) not found.")],
                                  touchedPaymentIDs: touchedPayments)
            }
            if existing.isVoided {
                return Evaluation(targetAccountID: existing.accountID, integrationID: nil, headline: "Edit payment “\(existing.description)”",
                                  diffChips: [], checks: [.init(.error, "Voided payments cannot be edited. Restore the payment first.")],
                                  touchedPaymentIDs: touchedPayments)
            }
            let resolvedAcctID = (clearAccount == true) ? nil : (accountID ?? existing.accountID)
            if let resolvedAcctID {
                touchedAccounts.insert(resolvedAcctID)
                if !state.accounts.contains(where: { $0.id == resolvedAcctID }) {
                    checks.append(.init(.error, "Target account UUID \(resolvedAcctID.uuidString.prefix(8)) not found."))
                }
            }
            let acct = resolvedAcctID.flatMap { id in state.accounts.first { $0.id == id } }
            var edited = existing
            edited.accountID = resolvedAcctID
            if let desc { edited.description = desc }
            if let kind { edited.kind = kind }
            if let money { edited.money = money }
            if let paidAt { edited.paidAt = paidAt }
            if let reference { edited.reference = reference }
            if edited == existing {
                checks.append(.init(.error, "Provide at least one changed field to edit."))
            } else {
                do {
                    try Ledger.validate(edited, existing: state.payments, now: now)
                    checks.append(.init(.ok, "Valid payment edit"))
                } catch { checks.append(.init(.error, error.localizedDescription)) }
            }
            let cashOrAccountingChanged = edited.money != existing.money
                || edited.kind != existing.kind
                || edited.paidAt != existing.paidAt
                || edited.accountID != existing.accountID
                || (existing.autoRecorded && money != nil)
                || (existing.isUnresolvedLowerBoundDetection && money != nil)
            let isAlreadyConfirmed = !existing.autoRecorded && !existing.isUnresolvedLowerBoundDetection
            if cashOrAccountingChanged && isAlreadyConfirmed {
                destructiveVoid = true
                checks.append(.init(.warning, "Modifies accounting fields of a confirmed cash payment — requires explicit review"))
            }
            isZeroCash = !cashOrAccountingChanged
            var sim = state
            if let idx = sim.payments.firstIndex(where: { $0.id == paymentID }) { sim.payments[idx] = edited }
            let delta = computeNetDelta(before: state, after: sim)
            let isSignFlip = (existing.kind == .refund) != (edited.kind == .refund)
            let gross: [Money] = {
                guard cashOrAccountingChanged else { return [] }
                if isSignFlip || existing.money.currency.caseInsensitiveCompare(edited.money.currency) != .orderedSame {
                    return sumGross([existing.money, edited.money])
                }
                return sumGross([Money(max(abs(existing.money.amount), abs(edited.money.amount)), edited.money.currency)])
            }()
            if let money, money != existing.money { chips.append("\(existing.money.plainText) → \(money.plainText)") }
            if let kind, kind != existing.kind { chips.append("Kind: \(existing.kind.rawValue) → \(kind.rawValue)") }
            if let paidAt, paidAt != existing.paidAt { chips.append("Date: \(paidAt.formatted(date: .abbreviated, time: .omitted))") }
            if let desc, desc != existing.description { chips.append("Desc: \(desc)") }
            if resolvedAcctID != existing.accountID { chips.append("Wallet: \(accountName(acct))") }
            if let reference, reference != existing.reference { chips.append("Ref: \(reference)") }
            if chips.isEmpty { chips.append("Update payment fields") }
            return Evaluation(
                targetAccountID: acct?.id, integrationID: acct?.integrationID,
                headline: "Edit payment “\(existing.description)”",
                diffChips: chips + signedDeltaChips(delta), checks: checks,
                isZeroCash: isZeroCash, netCashDelta: delta, grossCashMoved: gross,
                containsDestructiveCashVoid: destructiveVoid,
                touchedAccountIDs: touchedAccounts, touchedPaymentIDs: touchedPayments
            )

        case .confirmPayment(let paymentID, let verifiedAmount):
            touchedPayments.insert(paymentID)
            guard let existing = state.payments.first(where: { $0.id == paymentID && !$0.isVoided }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Confirm payment",
                                  diffChips: [], checks: [.init(.error, "Active payment \(paymentID.uuidString) not found.")],
                                  touchedPaymentIDs: touchedPayments)
            }
            let acct = existing.accountID.flatMap { id in state.accounts.first { $0.id == id } }
            if let aid = existing.accountID { touchedAccounts.insert(aid) }
            let finalMoney = verifiedAmount ?? existing.money
            let isAlreadyConfirmed = !existing.autoRecorded && !existing.isUnresolvedLowerBoundDetection
            if existing.isUnresolvedLowerBoundDetection && verifiedAmount == nil {
                checks.append(.init(.warning, "Lower-bound detection (“at least \(existing.money.plainText)”): pass amount with the receipt's real total, or use supersede_payment."))
            } else if isAlreadyConfirmed {
                if finalMoney != existing.money {
                    destructiveVoid = true
                    checks.append(.init(.warning, "Modifies the amount of an already-confirmed cash payment — requires explicit review"))
                } else {
                    checks.append(.init(.warning, "Payment is already confirmed."))
                }
            }
            var candidate = existing
            candidate.money = finalMoney
            do {
                try Ledger.validate(candidate, existing: state.payments, now: now)
                checks.append(.init(.ok, "Marks payment as verified & logs Timeline event"))
            } catch { checks.append(.init(.error, error.localizedDescription)) }
            var sim = state
            if let idx = sim.payments.firstIndex(where: { $0.id == paymentID }) { sim.payments[idx].money = finalMoney }
            let delta = computeNetDelta(before: state, after: sim)
            let gross: [Money] = existing.money.currency.caseInsensitiveCompare(finalMoney.currency) == .orderedSame
                ? sumGross([Money(max(abs(existing.money.amount), abs(finalMoney.amount)), finalMoney.currency)])
                : sumGross([existing.money, finalMoney])
            chips.append("Confirm \(finalMoney.plainText)")
            if finalMoney != existing.money { chips.append("Was \(existing.money.plainText)") }
            chips.append("Wallet: \(accountName(acct))")
            return Evaluation(
                targetAccountID: acct?.id, integrationID: acct?.integrationID,
                headline: "Confirm \(existing.description) (\(finalMoney.plainText))",
                diffChips: chips, checks: checks, isZeroCash: false, netCashDelta: delta, grossCashMoved: gross,
                containsDestructiveCashVoid: destructiveVoid,
                touchedAccountIDs: touchedAccounts, touchedPaymentIDs: touchedPayments
            )

        case .supersedePayment(let targetID, let accountID, let desc, let kind, let money, let paidAt, let reference):
            isZeroCash = false
            touchedPayments.insert(targetID)
            guard let target = state.payments.first(where: { $0.id == targetID && !$0.isVoided }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Supersede payment",
                                  diffChips: [], checks: [.init(.error, "Target payment \(targetID.uuidString) not found or already voided.")],
                                  touchedPaymentIDs: touchedPayments)
            }
            let resolvedAcctID = accountID ?? target.accountID
            let acct = resolvedAcctID.flatMap { id in state.accounts.first { $0.id == id } }
            if let resolvedAcctID {
                touchedAccounts.insert(resolvedAcctID)
                if acct == nil { checks.append(.init(.error, "Target account UUID not found.")) }
            }
            destructiveVoid = !target.autoRecorded && !target.isUnresolvedLowerBoundDetection
            let replacement = PaymentRecord(accountID: resolvedAcctID, description: desc, kind: kind, money: money, paidAt: paidAt, reference: reference)
            do {
                try Ledger.validate(replacement, existing: state.payments.filter { $0.id != targetID }, now: now)
                checks.append(.init(.ok, "Replaces \(target.money.plainText) cleanly with provenance"))
            } catch { checks.append(.init(.error, error.localizedDescription)) }
            if destructiveVoid {
                checks.append(.init(.warning, "Supersedes a confirmed cash payment — requires explicit review"))
            }
            var sim = state
            if let idx = sim.payments.firstIndex(where: { $0.id == targetID }) { sim.payments[idx].voidedAt = now }
            sim.payments.append(replacement)
            let delta = computeNetDelta(before: state, after: sim)
            let gross = sumGross([target.money, money])
            chips.append("Replaces \(target.money.plainText) → \(money.plainText)")
            chips.append("Wallet: \(accountName(acct))")
            if !reference.isEmpty { chips.append("Ref: \(reference)") }
            return Evaluation(
                targetAccountID: acct?.id, integrationID: acct?.integrationID,
                headline: "Supersede \(target.money.plainText) with \(money.plainText) (\(desc))",
                diffChips: chips + signedDeltaChips(delta), checks: checks,
                isZeroCash: false, netCashDelta: delta, grossCashMoved: gross,
                containsDestructiveCashVoid: destructiveVoid,
                touchedAccountIDs: touchedAccounts, touchedPaymentIDs: touchedPayments
            )

        case .voidPayment(let paymentID, let reason):
            isZeroCash = false
            touchedPayments.insert(paymentID)
            guard let target = state.payments.first(where: { $0.id == paymentID && !$0.isVoided }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Void payment",
                                  diffChips: [], checks: [.init(.error, "Active payment \(paymentID.uuidString) not found or already voided.")],
                                  touchedPaymentIDs: touchedPayments)
            }
            let acct = target.accountID.flatMap { id in state.accounts.first { $0.id == id } }
            if let aid = target.accountID { touchedAccounts.insert(aid) }
            destructiveVoid = !target.autoRecorded && !target.isUnresolvedLowerBoundDetection
            checks.append(.init(.ok, "Reversible soft-void (can be restored)"))
            if destructiveVoid {
                checks.append(.init(.warning, "Voids a confirmed cash payment — requires explicit review"))
            }
            var sim = state
            if let idx = sim.payments.firstIndex(where: { $0.id == paymentID }) { sim.payments[idx].voidedAt = now }
            let delta = computeNetDelta(before: state, after: sim)
            chips.append("Void \(target.money.plainText)")
            chips.append("Wallet: \(accountName(acct))")
            if let reason, !reason.isEmpty { chips.append("Reason: \(reason)") }
            return Evaluation(
                targetAccountID: acct?.id, integrationID: acct?.integrationID,
                headline: "Void \(target.money.plainText) (\(target.description))",
                diffChips: chips + signedDeltaChips(delta), checks: checks,
                isZeroCash: false, netCashDelta: delta, grossCashMoved: sumGross([target.money]),
                containsDestructiveCashVoid: destructiveVoid,
                touchedAccountIDs: touchedAccounts, touchedPaymentIDs: touchedPayments
            )

        case .restorePayment(let paymentID):
            isZeroCash = false
            touchedPayments.insert(paymentID)
            guard let target = state.payments.first(where: { $0.id == paymentID && $0.isVoided }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Restore payment",
                                  diffChips: [], checks: [.init(.error, "Voided payment \(paymentID.uuidString) not found.")],
                                  touchedPaymentIDs: touchedPayments)
            }
            let acct = target.accountID.flatMap { id in state.accounts.first { $0.id == id } }
            if let aid = target.accountID { touchedAccounts.insert(aid) }
            var candidate = target; candidate.voidedAt = nil
            do {
                try Ledger.validate(candidate, existing: state.payments.filter { $0.id != paymentID }, now: now)
                checks.append(.init(.ok, "Restores payment into active totals"))
            } catch { checks.append(.init(.error, error.localizedDescription)) }
            if let supID = target.supersededByPaymentID, state.activePayments.contains(where: { $0.id == supID }) {
                checks.append(.init(.warning, "This payment was superseded by active payment \(supID.uuidString) — restoring will double-count unless that replacement is voided."))
            }
            var sim = state
            if let idx = sim.payments.firstIndex(where: { $0.id == paymentID }) { sim.payments[idx].voidedAt = nil }
            let delta = computeNetDelta(before: state, after: sim)
            chips.append("Restore \(target.money.plainText)")
            chips.append("Wallet: \(accountName(acct))")
            return Evaluation(
                targetAccountID: acct?.id, integrationID: acct?.integrationID,
                headline: "Restore \(target.money.plainText) (\(target.description))",
                diffChips: chips + signedDeltaChips(delta), checks: checks,
                isZeroCash: false, netCashDelta: delta, grossCashMoved: sumGross([target.money]),
                touchedAccountIDs: touchedAccounts, touchedPaymentIDs: touchedPayments
            )

        case .recordCreditGrant(let accountID, let desc, let money, let grantedAt, let expiresAt, let source, let reference, _):
            isZeroCash = true
            let acct = accountID.flatMap { id in state.accounts.first { $0.id == id } }
            if let accountID {
                touchedAccounts.insert(accountID)
                if acct == nil { checks.append(.init(.error, "Target account UUID not found.")) }
            }
            let grant = CreditGrant(accountID: accountID, description: desc, money: money, grantedAt: grantedAt, expiresAt: expiresAt, source: source, reference: reference)
            do {
                try Ledger.validate(grant, existing: state.creditGrants ?? [], now: now)
                checks.append(.init(.ok, "Non-cash credit grant · 0 cash impact"))
            } catch { checks.append(.init(.error, error.localizedDescription)) }
            chips.append("+\(money.plainText) voucher/credit")
            chips.append("Wallet: \(accountName(acct))")
            chips.append("Source: \(source)")
            if let expiresAt { chips.append("Expires: \(expiresAt.formatted(date: .abbreviated, time: .omitted))") }
            return Evaluation(
                targetAccountID: acct?.id, integrationID: acct?.integrationID,
                headline: "Log \(money.plainText) non-cash credit → \(acct.map { Catalogue.integration($0.integrationID)?.name ?? $0.label } ?? desc)",
                diffChips: chips, checks: checks, isZeroCash: true, netCashDelta: [],
                touchedAccountIDs: touchedAccounts
            )

        case .voidCreditGrant(let grantID):
            isZeroCash = true
            guard let target = (state.creditGrants ?? []).first(where: { $0.id == grantID && !$0.isVoided }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Void credit grant",
                                  diffChips: [], checks: [.init(.error, "Active credit grant \(grantID.uuidString) not found.")], isZeroCash: true)
            }
            let acct = target.accountID.flatMap { id in state.accounts.first { $0.id == id } }
            checks.append(.init(.ok, "Non-cash credit void · 0 cash impact"))
            chips.append("Void \(target.money.plainText) credit grant")
            return Evaluation(
                targetAccountID: acct?.id, integrationID: acct?.integrationID,
                headline: "Void non-cash credit “\(target.description)”",
                diffChips: chips, checks: checks, isZeroCash: true, netCashDelta: []
            )

        case .upsertSubscription(let scheduleID, let accountID, let clearAccount, let name, let price, let cadence, let nextRenewal, let autoRecord, let paidAt, let reference, let status, _):
            let existing = scheduleID.flatMap { sid in state.subscriptions.first { $0.id == sid } }
            if let scheduleID {
                touchedSchedules.insert(scheduleID)
                if existing == nil {
                    checks.append(.init(.error, "Subscription schedule \(scheduleID.uuidString) not found. Omit schedule_id to create a new schedule, or read valid IDs from get_workspace / get_renewals."))
                }
            }
            // CRITICAL F-002 FIX: preserve existing.accountID on update unless explicitly changed or clearAccount == true!
            let effectiveAccountID: UUID? = (clearAccount == true) ? nil : (accountID ?? existing?.accountID)
            let acct = effectiveAccountID.flatMap { id in state.accounts.first { $0.id == id } }
            if let effectiveAccountID {
                touchedAccounts.insert(effectiveAccountID)
                if acct == nil { checks.append(.init(.error, "Target account UUID not found.")) }
            }
            if scheduleID == nil {
                newSigs.insert("sub:\(effectiveAccountID?.uuidString ?? "none"):\(name.lowercased())")
            }
            let sched = SubscriptionSchedule(id: scheduleID ?? UUID(), accountID: effectiveAccountID, name: name, price: price,
                                             cadence: cadence, nextRenewal: nextRenewal, autoRecord: autoRecord,
                                             status: status ?? existing?.status)
            do {
                try Ledger.validate(sched)
                checks.append(.init(.ok, "Valid subscription schedule"))
            } catch { checks.append(.init(.error, error.localizedDescription)) }
            if let existing, existing.isPaused(at: now), status != .active {
                checks.append(.init(.warning, "Schedule is currently paused — pass status: \"active\" or renewal_action resume to reactivate."))
            }
            var delta: [Money] = []
            var grossItems: [Money] = []
            if let paidAt {
                isZeroCash = false
                let pay = PaymentRecord(accountID: effectiveAccountID, description: name, kind: .subscription, money: price, paidAt: paidAt, reference: reference)
                do { try Ledger.validate(pay, existing: state.payments, now: now) }
                catch { checks.append(.init(.error, error.localizedDescription)) }
                delta = [price]
                grossItems.append(price)
                if let sig = paymentSignature(accountID: effectiveAccountID, paidAt: paidAt, kind: .subscription, money: price, reference: reference) {
                    newSigs.insert(sig)
                }
            } else {
                isZeroCash = !autoRecord
            }
            if autoRecord {
                isZeroCash = false
                grossItems.append(price)
                if Calendar.current.startOfDay(for: nextRenewal) <= Calendar.current.startOfDay(for: now) {
                    checks.append(.init(.warning, "Schedule is due today or earlier with auto_record enabled — approving will automatically post a payment."))
                }
            }
            if let warn = SubscriptionWiringAdvisor.mismatchWarning(for: acct, in: state.accounts) {
                checks.append(.init(.warning, warn.message))
            }
            let cadenceShort = cadence == .yearly ? "/yr" : "/mo"
            chips.append("\(price.plainText)\(cadenceShort)")
            chips.append("Wallet: \(accountName(acct))")
            chips.append("Next: \(nextRenewal.formatted(date: .abbreviated, time: .omitted))")
            chips.append(autoRecord ? "Auto-record & verify" : "Ask me first")
            if let status { chips.append("Status: \(status.rawValue)") }
            if let paidAt { chips.append("Logs paid \(paidAt.formatted(date: .abbreviated, time: .omitted))") }
            let verb = existing != nil ? "Update" : "Track"
            return Evaluation(
                targetAccountID: acct?.id, integrationID: acct?.integrationID,
                headline: "\(verb) \(name) (\(price.plainText)\(cadenceShort))",
                diffChips: chips, checks: checks, isZeroCash: isZeroCash,
                netCashDelta: delta, grossCashMoved: sumGross(grossItems),
                touchedAccountIDs: touchedAccounts, touchedScheduleIDs: touchedSchedules,
                newEntitySignatures: newSigs
            )

        case .planChange(let scheduleID, let newName, let newPrice, let newCadence, let nextRenewal, let autoRecord, let chargeAmount, let prorationCredit, let effectiveDate, let reference, _):
            touchedSchedules.insert(scheduleID)
            guard let existing = state.subscriptions.first(where: { $0.id == scheduleID }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Plan change",
                                  diffChips: ["Schedule not found"],
                                  checks: [.init(.error, "Subscription schedule \(scheduleID.uuidString) not found.")],
                                  touchedScheduleIDs: touchedSchedules)
            }
            let acct = existing.accountID.flatMap { id in state.accounts.first { $0.id == id } }
            if let aid = existing.accountID { touchedAccounts.insert(aid) }
            var updated = existing
            updated.name = newName.isEmpty ? existing.name : newName
            updated.price = newPrice
            updated.cadence = newCadence
            updated.nextRenewal = nextRenewal
            if let autoRecord { updated.autoRecord = autoRecord }
            do {
                try Ledger.validate(updated)
                checks.append(.init(.ok, "Atomic plan change + linked proration"))
            } catch { checks.append(.init(.error, error.localizedDescription)) }

            var sim = state
            var grossItems: [Money] = []
            let resolvedDate = min(effectiveDate, now)
            if let charge = chargeAmount {
                isZeroCash = false
                grossItems.append(charge)
                let rec = PaymentRecord(accountID: existing.accountID, description: "\(updated.name) (plan change)", kind: .subscription, money: charge, paidAt: resolvedDate, reference: reference)
                do { try Ledger.validate(rec, existing: sim.payments, now: now); sim.payments.append(rec) }
                catch { checks.append(.init(.error, error.localizedDescription)) }
            }
            if let credit = prorationCredit {
                isZeroCash = false
                grossItems.append(credit)
                let credRef = reference.isEmpty ? "" : "\(reference)-proration"
                let rec = PaymentRecord(accountID: existing.accountID, description: "\(existing.name) proration credit", kind: .refund, money: credit, paidAt: resolvedDate, reference: credRef)
                do { try Ledger.validate(rec, existing: sim.payments, now: now); sim.payments.append(rec) }
                catch { checks.append(.init(.error, error.localizedDescription)) }
            }
            if updated.recordsAutomatically {
                isZeroCash = false
                grossItems.append(newPrice)
                if Calendar.current.startOfDay(for: nextRenewal) <= Calendar.current.startOfDay(for: now) {
                    checks.append(.init(.warning, "Plan change schedule is due today or earlier with auto_record enabled."))
                }
            }
            let delta = computeNetDelta(before: state, after: sim)
            let cadShort = newCadence == .yearly ? "/yr" : "/mo"
            chips.append("\(existing.price.plainText) → \(newPrice.plainText)\(cadShort)")
            chips.append("Wallet: \(accountName(acct))")
            if let charge = chargeAmount { chips.append("Charge: −\(charge.plainText)") }
            if let credit = prorationCredit { chips.append("Proration: +\(credit.plainText)") }
            chips.append("Next: \(nextRenewal.formatted(date: .abbreviated, time: .omitted))")
            return Evaluation(
                targetAccountID: acct?.id, integrationID: acct?.integrationID,
                headline: "Plan change: \(updated.name) (\(newPrice.plainText)\(cadShort))",
                diffChips: chips + signedDeltaChips(delta), checks: checks,
                isZeroCash: isZeroCash, netCashDelta: delta, grossCashMoved: sumGross(grossItems),
                touchedAccountIDs: touchedAccounts, touchedScheduleIDs: touchedSchedules
            )

        case .renewalAction(let scheduleID, let decision, let amount, let paidAt, let reference, let updateFuturePrice, let snoozeDays, let endsOn, let removeUnconfirmedAuto, let resumeNextRenewal):
            touchedSchedules.insert(scheduleID)
            guard let sched = state.subscriptions.first(where: { $0.id == scheduleID }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Update subscription renewal",
                                  diffChips: ["Schedule not found"], checks: [.init(.error, "Subscription schedule no longer exists.")],
                                  touchedScheduleIDs: touchedSchedules)
            }
            let acct = sched.accountID.flatMap { id in state.accounts.first { $0.id == id } }
            if let aid = sched.accountID { touchedAccounts.insert(aid) }
            let nextDate = RenewalCheckIn.advancedNextRenewal(for: sched, now: now).formatted(date: .abbreviated, time: .omitted)
            switch decision {
            case .markPaid:
                isZeroCash = false
                let money = amount ?? sched.price
                let date = min(paidAt ?? now, now)
                let pay = PaymentRecord(accountID: sched.accountID, description: sched.name, kind: .subscription, money: money, paidAt: date, reference: reference)
                do {
                    try Ledger.validate(pay, existing: state.payments, now: now)
                    checks.append(.init(.ok, "Advances renewal to \(nextDate)"))
                } catch { checks.append(.init(.error, error.localizedDescription)) }
                if sched.isPaused(at: now) {
                    checks.append(.init(.warning, "Schedule is paused — marking paid will reactivate it."))
                }
                chips.append("Paid \(money.plainText) on \(date.formatted(date: .abbreviated, time: .omitted))")
                chips.append("Next renewal → \(nextDate)")
                if updateFuturePrice { chips.append("Updates future price") }
                return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                                  headline: "Confirm \(sched.name) paid (\(money.plainText))", diffChips: chips, checks: checks,
                                  isZeroCash: false, netCashDelta: [money], grossCashMoved: sumGross([money]),
                                  touchedAccountIDs: touchedAccounts, touchedScheduleIDs: touchedSchedules)

            case .advanceAlreadyPaid:
                checks.append(.init(.ok, "Zero duplicate payment"))
                chips.append("Advance \(sched.nextRenewal.formatted(date: .abbreviated, time: .omitted)) → \(nextDate)")
                return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                                  headline: "Advance \(sched.name) to \(nextDate)", diffChips: chips, checks: checks,
                                  isZeroCash: true, touchedAccountIDs: touchedAccounts, touchedScheduleIDs: touchedSchedules)

            case .snooze:
                let days = max(1, snoozeDays ?? 3)
                checks.append(.init(.ok, "Hides check-in for \(days)d"))
                chips.append("Snooze \(days) day\(days == 1 ? "" : "s")")
                return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                                  headline: "Snooze \(sched.name) check-in (\(days)d)", diffChips: chips, checks: checks,
                                  isZeroCash: true, touchedAccountIDs: touchedAccounts, touchedScheduleIDs: touchedSchedules)

            case .cancelOrPause:
                checks.append(.init(.ok, "Keeps all confirmed payment history"))
                if let endsOn { chips.append("Cancels on \(endsOn.formatted(date: .abbreviated, time: .omitted))") }
                else { chips.append("Pause immediately") }
                var delta: [Money] = []
                var gross: [Money] = []
                if removeUnconfirmedAuto {
                    let dropped = state.payments.filter { !$0.isVoided && $0.scheduleID == scheduleID && $0.autoRecorded }
                    if !dropped.isEmpty {
                        isZeroCash = false
                        var sim = state; sim.payments.removeAll { $0.scheduleID == scheduleID && $0.autoRecorded }
                        delta = computeNetDelta(before: state, after: sim)
                        gross = sumGross(dropped.map(\.money))
                    }
                    chips.append("Drops \(dropped.count) unconfirmed Auto entr\(dropped.count == 1 ? "y" : "ies")")
                }
                return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                                  headline: endsOn != nil ? "Cancel \(sched.name) after current period" : "Pause & cancel \(sched.name)",
                                  diffChips: chips + signedDeltaChips(delta), checks: checks,
                                  isZeroCash: isZeroCash, netCashDelta: delta, grossCashMoved: gross,
                                  touchedAccountIDs: touchedAccounts, touchedScheduleIDs: touchedSchedules)

            case .resume:
                let targetNext = resumeNextRenewal ?? RenewalCheckIn.advancedNextRenewal(for: sched, now: now)
                let resumePrice = amount ?? sched.price
                let autoCash = sched.recordsAutomatically
                if autoCash && Calendar.current.startOfDay(for: targetNext) <= Calendar.current.startOfDay(for: now) {
                    checks.append(.init(.warning, "Resumed schedule is due today or earlier with auto_record enabled."))
                }
                checks.append(.init(.ok, "Resumes without backfilling skipped months"))
                chips.append("Resume → \(targetNext.formatted(date: .abbreviated, time: .omitted))")
                if let amount { chips.append("Price: \(amount.plainText)") }
                return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                                  headline: "Resume \(sched.name)", diffChips: chips, checks: checks,
                                  isZeroCash: !autoCash, grossCashMoved: autoCash ? sumGross([resumePrice]) : [],
                                  touchedAccountIDs: touchedAccounts, touchedScheduleIDs: touchedSchedules)

            case .confirmAllAuto:
                let autos = state.payments.filter { !$0.isVoided && $0.scheduleID == scheduleID && $0.autoRecorded }
                if autos.isEmpty {
                    checks.append(.init(.warning, "No unconfirmed Auto renewals found for \(sched.name)."))
                } else {
                    checks.append(.init(.ok, "Confirms \(autos.count) Auto renewal\(autos.count == 1 ? "" : "s")"))
                }
                chips.append("Confirm \(autos.count) Auto charge\(autos.count == 1 ? "" : "s")")
                return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                                  headline: "Confirm Auto renewals for \(sched.name)", diffChips: chips, checks: checks,
                                  isZeroCash: false, grossCashMoved: sumGross(autos.map(\.money)),
                                  touchedAccountIDs: touchedAccounts, touchedScheduleIDs: touchedSchedules)
            }

        case .removeSubscription(let scheduleID):
            touchedSchedules.insert(scheduleID)
            guard let sched = state.subscriptions.first(where: { $0.id == scheduleID }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Remove subscription schedule",
                                  diffChips: [], checks: [.init(.error, "Subscription schedule not found.")],
                                  touchedScheduleIDs: touchedSchedules)
            }
            let acct = sched.accountID.flatMap { id in state.accounts.first { $0.id == id } }
            checks.append(.init(.warning, "Removes schedule entry (past payments are preserved)"))
            chips.append("Remove \(sched.name)")
            return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                              headline: "Remove schedule “\(sched.name)”", diffChips: chips, checks: checks,
                              isZeroCash: true, touchedAccountIDs: touchedAccounts, touchedScheduleIDs: touchedSchedules)

        case .updateAccountWiring(let accountID, let label, let loginIdentity, let loginMethod, let billingPlatform, let billingIdentity, let tags, let notes, let clearFields):
            touchedAccounts.insert(accountID)
            guard let acct = state.accounts.first(where: { $0.id == accountID }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Update account wiring",
                                  diffChips: [], checks: [.init(.error, "Account not found.")],
                                  touchedAccountIDs: touchedAccounts)
            }
            if let label {
                let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
                if clean.isEmpty || clean.count > 100 || !clean.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                    checks.append(.init(.error, "Account label must be single-line and 1–100 characters."))
                } else if state.accounts.contains(where: { $0.id != accountID && $0.integrationID == acct.integrationID && $0.label.caseInsensitiveCompare(clean) == .orderedSame }) {
                    checks.append(.init(.error, "Another \(Catalogue.integration(acct.integrationID)?.name ?? acct.integrationID) wallet already uses the label “\(clean)”."))
                } else {
                    chips.append("Label: \(acct.label) → \(clean)")
                }
            }
            validateSingleLineField(loginIdentity, name: "login_identity", maxLength: 200)
            validateSingleLineField(loginMethod, name: "login_method", maxLength: 60)
            validateSingleLineField(billingPlatform, name: "billing_platform", maxLength: 80)
            validateSingleLineField(billingIdentity, name: "billing_identity", maxLength: 200)
            validateSingleLineField(notes, name: "notes", maxLength: 300)
            validateTagsField(tags)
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
            if let clearFields, !clearFields.isEmpty {
                let allowed: Set<String> = ["login_identity", "login_method", "billing_platform", "billing_identity", "tags", "notes"]
                let invalid = clearFields.filter { !allowed.contains($0) }
                if !invalid.isEmpty {
                    checks.append(.init(.error, "Invalid clear_fields: \(invalid.joined(separator: ", ")). Allowed: \(allowed.sorted().joined(separator: ", "))."))
                } else {
                    chips.append("Clear: \(clearFields.joined(separator: ", "))")
                }
            }
            if chips.isEmpty && !checks.contains(where: { $0.level == .error }) {
                checks.append(.init(.error, "Provide at least one field to update (label, login, rail, tags, notes, or clear_fields)."))
            } else if !checks.contains(where: { $0.level == .error }) {
                checks.append(.init(.ok, "Metadata only · 0 cash impact"))
            }
            return Evaluation(
                targetAccountID: acct.id, integrationID: acct.integrationID,
                headline: "Wire \(Catalogue.integration(acct.integrationID)?.name ?? acct.integrationID) · \(acct.label)",
                diffChips: chips, checks: checks, isZeroCash: true, touchedAccountIDs: touchedAccounts
            )

        case .createManualWallet(let integrationID, let label, let loginIdentity, let loginMethod, let billingPlatform, let billingIdentity, let tags, let notes, let initialPlan, _):
            guard let integration = Catalogue.integration(integrationID), integration.category != .discovery, integration.category != .development else {
                return Evaluation(targetAccountID: nil, integrationID: integrationID, headline: "Create wallet",
                                  diffChips: [], checks: [.init(.error, "Unknown financial integration ID “\(integrationID)”. Call list_catalogue for valid IDs.")],
                                  isZeroCash: true)
            }
            let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanLabel.isEmpty || cleanLabel.count > 100 || !cleanLabel.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                checks.append(.init(.error, "Wallet label must be single-line and 1–100 characters."))
            } else if state.accounts.contains(where: { $0.integrationID == integrationID && $0.label.caseInsensitiveCompare(cleanLabel) == .orderedSame }) {
                checks.append(.init(.error, "\(integration.name) · \(cleanLabel) already exists."))
            } else {
                checks.append(.init(.ok, "New tracked wallet"))
            }
            validateSingleLineField(loginIdentity, name: "login_identity", maxLength: 200)
            validateSingleLineField(loginMethod, name: "login_method", maxLength: 60)
            validateSingleLineField(billingPlatform, name: "billing_platform", maxLength: 80)
            validateSingleLineField(billingIdentity, name: "billing_identity", maxLength: 200)
            validateSingleLineField(notes, name: "notes", maxLength: 300)
            validateTagsField(tags, allowEmpty: true)
            if let loginIdentity, !loginIdentity.isEmpty {
                chips.append("Login: \((loginMethod?.isEmpty == false ? "\(loginMethod!) · " : ""))\(loginIdentity)")
            }
            if let billingPlatform, !billingPlatform.isEmpty {
                chips.append("Rail: \(billingPlatform)\(billingIdentity.map { $0.isEmpty ? "" : " · \($0)" } ?? "")")
            }
            if let tags, !tags.isEmpty { chips.append("Tags: \(tags.joined(separator: ", "))") }
            var delta: [Money] = []
            var grossItems: [Money] = []
            if let plan = initialPlan {
                let candidateAccount = ConnectedAccount(integrationID: integrationID, label: cleanLabel, mode: .manual)
                if let warn = SubscriptionWiringAdvisor.mismatchWarning(for: candidateAccount, in: state.accounts) {
                    checks.append(.init(.warning, warn.message))
                }
                let candidateSchedule = SubscriptionSchedule(
                    accountID: nil,
                    name: plan.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? integration.name : plan.name,
                    price: plan.price, cadence: plan.cadence, nextRenewal: plan.nextRenewal, autoRecord: plan.autoRecord
                )
                do { try Ledger.validate(candidateSchedule) }
                catch { checks.append(.init(.error, error.localizedDescription)) }
                if let paidAt = plan.paidAt {
                    isZeroCash = false
                    delta = [plan.price]
                    grossItems.append(plan.price)
                    let candidatePay = PaymentRecord(accountID: nil, description: candidateSchedule.name, kind: .subscription,
                                                     money: plan.price, paidAt: paidAt, reference: plan.reference)
                    do { try Ledger.validate(candidatePay, existing: state.payments, now: now) }
                    catch { checks.append(.init(.error, error.localizedDescription)) }
                }
                if plan.autoRecord {
                    isZeroCash = false
                    grossItems.append(plan.price)
                    if Calendar.current.startOfDay(for: plan.nextRenewal) <= Calendar.current.startOfDay(for: now) {
                        checks.append(.init(.warning, "Initial plan is due today or earlier with auto_record enabled."))
                    }
                }
                let cadenceShort = plan.cadence == .yearly ? "/yr" : "/mo"
                chips.append("Plan: \(plan.price.plainText)\(cadenceShort)")
                if let paidAt = plan.paidAt { chips.append("Logs paid \(paidAt.formatted(date: .abbreviated, time: .omitted))") }
            }
            return Evaluation(
                targetAccountID: nil, integrationID: integrationID,
                headline: initialPlan.map { "Add \(integration.name) · \($0.price.plainText)/\($0.cadence == .yearly ? "yr" : "mo")" } ?? "Add \(integration.name) · \(cleanLabel)",
                diffChips: chips, checks: checks, isZeroCash: isZeroCash, netCashDelta: delta, grossCashMoved: sumGross(grossItems)
            )

        case .switchAccountToManual(let accountID):
            touchedAccounts.insert(accountID)
            guard let acct = state.accounts.first(where: { $0.id == accountID }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Switch wallet to manual",
                                  diffChips: [], checks: [.init(.error, "Account not found.")], isZeroCash: true, touchedAccountIDs: touchedAccounts)
            }
            if acct.mode == .manual { checks.append(.init(.warning, "Account is already manual.")) }
            else { checks.append(.init(.warning, "Clears saved live reading and Keychain key; keeps all payments & schedules.")) }
            chips.append("Live → Manual")
            return Evaluation(targetAccountID: acct.id, integrationID: acct.integrationID,
                              headline: "Switch \(accountName(acct)) to manual", diffChips: chips, checks: checks,
                              isZeroCash: true, touchedAccountIDs: touchedAccounts)

        case .removeAccount(let accountID):
            touchedAccounts.insert(accountID)
            guard let acct = state.accounts.first(where: { $0.id == accountID }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Remove wallet",
                                  diffChips: [], checks: [.init(.error, "Account not found.")], isZeroCash: true, touchedAccountIDs: touchedAccounts)
            }
            if state.activePayments.contains(where: { $0.accountID == accountID })
                || state.subscriptions.contains(where: { $0.accountID == accountID })
                || state.activeCreditGrants.contains(where: { $0.accountID == accountID }) {
                checks.append(.init(.error, "Account still has active payments, schedules, or credit grants. Void/remove or reassign them first."))
            } else {
                checks.append(.init(.warning, "Removes empty wallet from Unifai"))
            }
            chips.append("Remove \(accountName(acct))")
            return Evaluation(targetAccountID: acct.id, integrationID: acct.integrationID,
                              headline: "Remove empty wallet \(accountName(acct))", diffChips: chips, checks: checks,
                              isZeroCash: true, touchedAccountIDs: touchedAccounts)

        case .setLowBalanceAlert(let accountID, let threshold):
            touchedAccounts.insert(accountID)
            guard let acct = state.accounts.first(where: { $0.id == accountID }) else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Set low-balance alert",
                                  diffChips: [], checks: [.init(.error, "Account not found.")], isZeroCash: true, touchedAccountIDs: touchedAccounts)
            }
            if let threshold, threshold < 0 { checks.append(.init(.error, "Low-balance threshold must be 0 or greater.")) }
            else { checks.append(.init(.ok, "Alert setting · 0 cash impact")) }
            chips.append(threshold.map { "Alert below \($0)" } ?? "Reset to default threshold")
            return Evaluation(targetAccountID: acct.id, integrationID: acct.integrationID,
                              headline: "Update low-balance alert for \(accountName(acct))", diffChips: chips, checks: checks,
                              isZeroCash: true, touchedAccountIDs: touchedAccounts)

        case .importReceiptBatch(let csv, let allowCreateWallet, let supersedeIDs):
            do {
                let rows = try PaymentImport.parse(csv)
                let plan = try PaymentImport.plan(rows, into: state, allowCreateWallet: allowCreateWallet ?? false,
                                                  supersedePaymentIDs: supersedeIDs ?? [], now: now)
                let delta = computeNetDelta(before: state, after: plan.nextState)
                let importedRecords = plan.nextState.payments.filter { plan.importedPaymentIDs.contains($0.id) }
                let supersededRecords = (supersedeIDs ?? []).compactMap { sid in state.payments.first { $0.id == sid } }
                let reconciledOrSupersededBefore = state.payments.filter { plan.touchedExistingPaymentIDs.contains($0.id) }
                let gross = sumGross(importedRecords.map(\.money) + reconciledOrSupersededBefore.map(\.money))
                destructiveVoid = supersededRecords.contains { !$0.autoRecorded && !$0.isUnresolvedLowerBoundDetection }
                isZeroCash = plan.summary.imported == 0 && plan.summary.superseded == 0
                if plan.summary.added > 0 { checks.append(.init(.ok, "\(plan.summary.added) new")) }
                if plan.summary.replaced > 0 { checks.append(.init(.ok, "\(plan.summary.replaced) replaces Auto/Estimate")) }
                if plan.summary.superseded > 0 { checks.append(.init(destructiveVoid ? .warning : .ok, "\(plan.summary.superseded) supersedes existing payment\(plan.summary.superseded == 1 ? "" : "s")")) }
                if plan.summary.enriched > 0 { checks.append(.init(.ok, "\(plan.summary.enriched) reference attached")) }
                let pureDups = max(0, plan.summary.duplicates - plan.summary.enriched)
                if pureDups > 0 { checks.append(.init(.warning, "\(pureDups) duplicate skipped")) }
                if plan.summary.imported == 0 && plan.summary.superseded == 0 && plan.summary.enriched == 0 && pureDups > 0 {
                    checks.append(.init(.ok, "All rows already recorded"))
                }
                for warn in plan.summary.warnings { checks.append(.init(.warning, warn)) }
                chips.append("\(rows.count) receipt row\(rows.count == 1 ? "" : "s")")
                if !plan.summary.createdAccounts.isEmpty {
                    let count = plan.summary.createdAccounts.count
                    chips.append("+\(count) manual wallet\(count == 1 ? "" : "s")")
                }
                let writeCount = plan.summary.imported
                let headline: String = {
                    if writeCount == 0 && plan.summary.superseded > 0 {
                        return "Supersede \(plan.summary.superseded) payment\(plan.summary.superseded == 1 ? "" : "s")"
                    }
                    if writeCount == 0 && plan.summary.enriched > 0 {
                        return "Attach reference to \(plan.summary.enriched) payment\(plan.summary.enriched == 1 ? "" : "s")"
                    }
                    let base = "Import \(writeCount) receipt\(writeCount == 1 ? "" : "s")"
                    return plan.summary.superseded > 0 ? "\(base) & supersede \(plan.summary.superseded)" : base
                }()
                return Evaluation(
                    targetAccountID: nil, integrationID: nil,
                    headline: headline,
                    diffChips: chips + signedDeltaChips(delta), checks: checks,
                    isZeroCash: isZeroCash, netCashDelta: delta, grossCashMoved: gross,
                    containsDestructiveCashVoid: destructiveVoid,
                    touchedPaymentIDs: plan.touchedExistingPaymentIDs
                )
            } catch {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Import receipt batch",
                                  diffChips: [], checks: [.init(.error, error.localizedDescription)], isZeroCash: false)
            }

        case .updateSettings(let payload):
            isZeroCash = true
            var sim = state
            do {
                let summaryChips = try AgentProposalEngine.applySettings(payload, to: &sim, now: now)
                if summaryChips.isEmpty {
                    checks.append(.init(.error, "Provide at least one setting, budget, coverage, tag, or watchlist field to update."))
                } else {
                    checks.append(.init(.ok, "Settings & watchlist · 0 cash impact"))
                    chips = summaryChips
                }
            } catch {
                checks.append(.init(.error, error.localizedDescription))
            }
            return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Update Unifai settings",
                              diffChips: chips, checks: checks, isZeroCash: true)

        case .requestRefresh(let accountID):
            isZeroCash = true
            let acct = accountID.flatMap { id in state.accounts.first { $0.id == id } }
            if let accountID {
                touchedAccounts.insert(accountID)
                if acct == nil { checks.append(.init(.error, "Account not found.")) }
            }
            if !checks.contains(where: { $0.level == .error }) {
                checks.append(.init(.ok, "Uses Unifai.app Keychain only"))
            }
            chips.append(acct.map { "Refresh \(accountName($0))" } ?? "Refresh all stale live wallets")
            return Evaluation(targetAccountID: acct?.id, integrationID: acct?.integrationID,
                              headline: acct.map { "Refresh \(Catalogue.integration($0.integrationID)?.name ?? $0.label)" } ?? "Refresh live wallets",
                              diffChips: chips, checks: checks, isZeroCash: true, touchedAccountIDs: touchedAccounts)

        case .linkMCPPurchase(let server, let name, let plan, let startedAt, let paymentID, let scheduleID):
            isZeroCash = true
            touchedPayments.insert(paymentID)
            if let scheduleID { touchedSchedules.insert(scheduleID) }
            guard let cleanServer = MCPHistory.serverKey(server) else {
                checks.append(.init(.error, "Invalid MCP server key “\(server)”."))
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: "Link MCP server", diffChips: [], checks: checks, isZeroCash: true)
            }
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanName.isEmpty || cleanName.count > 100 {
                checks.append(.init(.error, "MCP display name must be 1–100 characters."))
            }
            if startedAt > now {
                checks.append(.init(.error, "started_at cannot be in the future."))
            }
            if (state.mcpPurchases ?? []).contains(where: { $0.server.caseInsensitiveCompare(cleanServer) == .orderedSame }) {
                checks.append(.init(.error, "MCP server “\(cleanServer)” already has a linked purchase."))
            }
            let payment = state.payments.first(where: { $0.id == paymentID && !$0.isVoided })
            var targetAcct: ConnectedAccount?
            if let payment {
                if payment.kind == .refund {
                    checks.append(.init(.error, "Cannot link a refund payment to an MCP purchase."))
                }
                if (state.mcpPurchases ?? []).contains(where: { $0.paymentID == paymentID }) {
                    checks.append(.init(.error, "That payment is already linked to an MCP server."))
                }
                if let ownerID = payment.accountID, let acct = state.accounts.first(where: { $0.id == ownerID }) {
                    targetAcct = acct
                    touchedAccounts.insert(acct.id)
                } else {
                    checks.append(.init(.error, "Choose a payment assigned to an existing wallet."))
                }
            } else {
                checks.append(.init(.error, "Active payment not found."))
            }
            if let scheduleID {
                if let sched = state.subscriptions.first(where: { $0.id == scheduleID }) {
                    if let ownerID = targetAcct?.id, sched.accountID != ownerID {
                        checks.append(.init(.error, "Linked schedule belongs to a different wallet than the payment."))
                    }
                } else {
                    checks.append(.init(.error, "Subscription schedule not found."))
                }
            }
            if !checks.contains(where: { $0.level == .error }) {
                checks.append(.init(.ok, "Links local MCP usage to renewal check-ins · 0 cash impact"))
            }
            chips.append("MCP: \(cleanServer)")
            chips.append("Plan: \(plan.rawValue)")
            if let targetAcct { chips.append("Wallet: \(accountName(targetAcct))") }
            return Evaluation(targetAccountID: targetAcct?.id, integrationID: targetAcct?.integrationID,
                              headline: "Link MCP “\(cleanServer)” → \(cleanName)",
                              diffChips: chips, checks: checks, isZeroCash: true,
                              touchedAccountIDs: touchedAccounts, touchedScheduleIDs: touchedSchedules,
                              touchedPaymentIDs: touchedPayments, newEntitySignatures: ["mcp:\(cleanServer)"])

        case .changeSet(let title, let operations):
            guard !operations.isEmpty, operations.count <= 25 else {
                return Evaluation(targetAccountID: nil, integrationID: nil, headline: title ?? "Change Set",
                                  diffChips: [], checks: [.init(.error, "Change Set must contain between 1 and 25 operations.")])
            }
            var sim = state
            var allZeroCash = true
            var anyDestructiveVoid = false
            var grossItems: [Money] = []
            var firstTargetAccount: UUID?
            var firstIntegration: String?
            for (index, op) in operations.enumerated() {
                if case .changeSet = op {
                    checks.append(.init(.error, "Op #\(index + 1): nested changeSet operations are not allowed."))
                    continue
                }
                let opEval = evaluateAction(op, against: sim, now: now)
                if firstTargetAccount == nil { firstTargetAccount = opEval.targetAccountID; firstIntegration = opEval.integrationID }
                if !opEval.isZeroCash { allZeroCash = false }
                if opEval.containsDestructiveCashVoid { anyDestructiveVoid = true }
                grossItems.append(contentsOf: opEval.grossCashMoved)
                touchedAccounts.formUnion(opEval.touchedAccountIDs)
                touchedSchedules.formUnion(opEval.touchedScheduleIDs)
                touchedPayments.formUnion(opEval.touchedPaymentIDs)
                newSigs.formUnion(opEval.newEntitySignatures)
                chips.append("\(index + 1). \(opEval.headline)")
                for chk in opEval.checks where chk.level != .ok {
                    checks.append(.init(chk.level, "Op #\(index + 1): \(chk.message)"))
                }
                if opEval.isValid {
                    do {
                        _ = try AgentProposalEngine.applyPure(op, to: &sim, now: now)
                    } catch {
                        checks.append(.init(.error, "Op #\(index + 1): \(error.localizedDescription)"))
                    }
                }
            }
            let delta = computeNetDelta(before: state, after: sim)
            let totalGross = sumGross(grossItems)
            if !checks.contains(where: { $0.level == .error }) {
                checks.insert(.init(.ok, "Atomic Change Set (\(operations.count) ops)"), at: 0)
            }
            let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let headline = (cleanTitle?.isEmpty == false) ? cleanTitle! : "Change Set (\(operations.count) operations)"
            return Evaluation(
                targetAccountID: firstTargetAccount, integrationID: firstIntegration,
                headline: headline, diffChips: signedDeltaChips(delta) + chips, checks: checks,
                isZeroCash: allZeroCash && delta.isEmpty && totalGross.isEmpty,
                netCashDelta: delta, grossCashMoved: totalGross,
                containsDestructiveCashVoid: anyDestructiveVoid,
                touchedAccountIDs: touchedAccounts, touchedScheduleIDs: touchedSchedules,
                touchedPaymentIDs: touchedPayments, newEntitySignatures: newSigs
            )
        }
    }
}

/// Shared deterministic state-transition engine used by BOTH dry-run evaluation and atomic `AppStore` commits.
public enum AgentProposalEngine {
    public struct ApplySideEffects {
        public var resolvedAccountID: UUID?
        public var refreshAccountIDs: [UUID?] = []
        public var followRepos: Bool = false
        public var refreshRates: Bool = false
        public var deleteKeychainAccountIDs: [UUID] = []
        public var changeGroupID: UUID? = nil
    }

    /// Single shared reconciliation helper: if a confirmed subscription payment unambiguously settles
    /// a single active overdue/due manual schedule on the same wallet (matching currency and 0.5x–1.5x
    /// price range), advance that schedule to its next billing date atomically.
    public static func reconcileDueManual(_ payment: PaymentRecord, in state: inout PersistentState, now: Date = .now) {
        guard !payment.isVoided, !payment.autoRecorded, payment.kind == .subscription, let acctID = payment.accountID else { return }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let matches = state.subscriptions.indices.filter { idx in
            let sub = state.subscriptions[idx]
            guard sub.accountID == acctID, sub.willRenew(at: now), !sub.recordsAutomatically else { return false }
            guard payment.money.currency.caseInsensitiveCompare(sub.price.currency) == .orderedSame else { return false }
            let low = sub.price.amount * Decimal(string: "0.5")!
            let high = sub.price.amount * Decimal(string: "1.5")!
            guard payment.money.amount >= low && payment.money.amount <= high else { return false }
            let dueDay = cal.startOfDay(for: sub.nextRenewal)
            guard dueDay <= today else { return false }
            let windowStart = cal.date(byAdding: .day, value: -7, to: dueDay) ?? dueDay.addingTimeInterval(-7 * 86400)
            return payment.paidAt >= windowStart && payment.paidAt <= now
        }
        guard matches.count == 1, let idx = matches.first else { return }
        var updated = state.subscriptions[idx]
        updated.nextRenewal = RenewalCheckIn.advancedNextRenewal(for: updated, now: now)
        updated.snoozedUntil = nil
        if updated.isStoppedByEndDate(updated.nextRenewal) {
            updated.status = .paused; updated.pausedAt = updated.endsOn ?? now; updated.endsOn = nil
        }
        state.subscriptions[idx] = updated
    }

    /// Applies any `AgentProposal.Action` purely onto `state` (in-memory atomic transition).
    /// Used for Change Set dry-run simulation, atomic proposal approvals, and direct GUI mutations.
    public static func applyPure(_ action: AgentProposal.Action, to state: inout PersistentState, now: Date = .now) throws -> ApplySideEffects {
        var effects = ApplySideEffects()

        func cleanSingleLine(_ raw: String?, maxLength: Int = 200) throws -> String? {
            guard let raw else { return nil }
            let val = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !val.isEmpty else { return nil }
            guard val.count <= maxLength, val.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                throw ValidationError.message("Enter a single-line value (\(maxLength) characters max).")
            }
            return val
        }

        func cleanTags(_ raw: [String]?) throws -> [String]? {
            guard let raw else { return nil }
            var seen = Set<String>()
            var cleaned: [String] = []
            for item in raw {
                let t = item.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { continue }
                guard t.count <= 40, t.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                    throw ValidationError.message("Tags must be single-line and 40 characters or fewer.")
                }
                if seen.insert(t.lowercased()).inserted { cleaned.append(t) }
            }
            return cleaned.isEmpty ? nil : cleaned
        }

        func reconcileDueManual(_ payment: PaymentRecord) {
            Self.reconcileDueManual(payment, in: &state, now: now)
        }

        switch action {
        case .recordPayment(let accountID, let desc, let kind, let money, let paidAt, let reference):
            if let accountID, !state.accounts.contains(where: { $0.id == accountID }) {
                throw ValidationError.message("Account not found.")
            }
            var record = PaymentRecord(accountID: accountID, description: desc, kind: kind, money: money, paidAt: paidAt, reference: reference)
            record.verificationState = .confirmed
            record.confirmedAt = now
            try Ledger.validate(record, existing: state.payments, now: now)
            state.payments.append(record)
            if let coverage = state.historyCoverage, record.paidAt < coverage.start {
                state.historyCoverage = .init(start: record.paidAt, completeForPeriod: false)
            }
            reconcileDueManual(record)
            effects.resolvedAccountID = accountID

        case .editPayment(let paymentID, let accountID, let clearAccount, let desc, let kind, let money, let paidAt, let reference):
            guard let idx = state.payments.firstIndex(where: { $0.id == paymentID }) else {
                throw ValidationError.message("Payment not found.")
            }
            guard !state.payments[idx].isVoided else {
                throw ValidationError.message("Voided payments cannot be edited. Restore the payment first.")
            }
            let prior = state.payments[idx]
            var edited = prior
            let resolvedAcct = (clearAccount == true) ? nil : (accountID ?? prior.accountID)
            if let resolvedAcct, !state.accounts.contains(where: { $0.id == resolvedAcct }) {
                throw ValidationError.message("Target account not found.")
            }
            edited.accountID = resolvedAcct
            if let desc { edited.description = desc }
            if let kind { edited.kind = kind }
            if let money { edited.money = money }
            if let paidAt { edited.paidAt = paidAt }
            if let reference { edited.reference = reference }
            if money != nil && (prior.autoRecorded || prior.isUnresolvedLowerBoundDetection) {
                edited.linkedScheduleID = prior.effectiveScheduleID
                edited.scheduleID = nil; edited.estimated = nil; edited.confirmedAt = now
                edited.verificationState = .userVerifiedAmount
            }
            try Ledger.validate(edited, existing: state.payments, now: now)
            state.payments[idx] = edited
            effects.resolvedAccountID = resolvedAcct

        case .confirmPayment(let paymentID, let verifiedAmount):
            guard let idx = state.payments.firstIndex(where: { $0.id == paymentID && !$0.isVoided }) else {
                throw ValidationError.message("Payment not found or already voided.")
            }
            var updated = state.payments[idx]
            if let verifiedAmount { updated.money = verifiedAmount }
            updated.linkedScheduleID = updated.effectiveScheduleID
            updated.scheduleID = nil
            updated.estimated = nil
            updated.verificationState = .userVerifiedAmount
            updated.confirmedAt = now
            try Ledger.validate(updated, existing: state.payments, now: now)
            state.payments[idx] = updated
            effects.resolvedAccountID = updated.accountID

        case .supersedePayment(let targetID, let accountID, let desc, let kind, let money, let paidAt, let reference):
            guard let idx = state.payments.firstIndex(where: { $0.id == targetID && !$0.isVoided }) else {
                throw ValidationError.message("Target payment not found or already voided.")
            }
            let old = state.payments[idx]
            let resolvedAcct = accountID ?? old.accountID
            if let resolvedAcct, !state.accounts.contains(where: { $0.id == resolvedAcct }) {
                throw ValidationError.message("Target account not found.")
            }
            var replacement = PaymentRecord(accountID: resolvedAcct, description: desc, kind: kind, money: money, paidAt: paidAt, reference: reference)
            replacement.supersedesPaymentID = targetID
            replacement.detection = old.detection
            replacement.linkedScheduleID = old.effectiveScheduleID
            replacement.sourceReference = old.sourceReference ?? (old.reference.isEmpty ? nil : old.reference)
            replacement.confirmedAt = now
            replacement.verificationState = .receiptMatched
            try Ledger.validate(replacement, existing: state.payments.filter { $0.id != targetID }, now: now)
            state.payments[idx].voidedAt = now
            state.payments[idx].voidReason = "Superseded by \(replacement.money.plainText) receipt"
            state.payments[idx].supersededByPaymentID = replacement.id
            state.payments.append(replacement)
            if let coverage = state.historyCoverage, replacement.paidAt < coverage.start {
                state.historyCoverage = .init(start: replacement.paidAt, completeForPeriod: false)
            }
            reconcileDueManual(replacement)
            effects.resolvedAccountID = resolvedAcct

        case .voidPayment(let paymentID, let reason):
            guard let idx = state.payments.firstIndex(where: { $0.id == paymentID && !$0.isVoided }) else {
                throw ValidationError.message("Payment not found or already voided.")
            }
            state.payments[idx].voidedAt = now
            state.payments[idx].voidReason = (reason?.isEmpty == false) ? reason : "Voided via agent proposal"
            effects.resolvedAccountID = state.payments[idx].accountID

        case .restorePayment(let paymentID):
            guard let idx = state.payments.firstIndex(where: { $0.id == paymentID && $0.isVoided }) else {
                throw ValidationError.message("Voided payment not found.")
            }
            var candidate = state.payments[idx]
            candidate.voidedAt = nil; candidate.voidReason = nil; candidate.supersededByPaymentID = nil
            try Ledger.validate(candidate, existing: state.payments.filter { $0.id != paymentID }, now: now)
            state.payments[idx] = candidate
            effects.resolvedAccountID = candidate.accountID

        case .recordCreditGrant(let accountID, let desc, let money, let grantedAt, let expiresAt, let source, let reference, let notes):
            if let accountID, !state.accounts.contains(where: { $0.id == accountID }) {
                throw ValidationError.message("Account not found.")
            }
            let grant = CreditGrant(accountID: accountID, description: desc, money: money, grantedAt: grantedAt,
                                    expiresAt: expiresAt, source: source, reference: reference, notes: notes, createdAt: now)
            try Ledger.validate(grant, existing: state.creditGrants ?? [], now: now)
            state.creditGrants = (state.creditGrants ?? []) + [grant]
            effects.resolvedAccountID = accountID

        case .voidCreditGrant(let grantID):
            guard var grants = state.creditGrants, let idx = grants.firstIndex(where: { $0.id == grantID && !$0.isVoided }) else {
                throw ValidationError.message("Active credit grant not found.")
            }
            grants[idx].voidedAt = now
            state.creditGrants = grants
            effects.resolvedAccountID = grants[idx].accountID

        case .upsertSubscription(let scheduleID, let accountID, let clearAccount, let name, let price, let cadence, let nextRenewal, let autoRecord, let paidAt, let reference, let status, let newScheduleID):
            let existingIdx = scheduleID.flatMap { sid in state.subscriptions.firstIndex { $0.id == sid } }
            if scheduleID != nil && existingIdx == nil {
                throw ValidationError.message("Subscription schedule not found.")
            }
            let existing = existingIdx.map { state.subscriptions[$0] }
            let effectiveAccountID: UUID? = (clearAccount == true) ? nil : (accountID ?? existing?.accountID)
            if let effectiveAccountID, !state.accounts.contains(where: { $0.id == effectiveAccountID }) {
                throw ValidationError.message("Target account not found.")
            }
            var schedule = existing ?? SubscriptionSchedule(
                id: newScheduleID ?? UUID(), accountID: effectiveAccountID, name: name, price: price, cadence: cadence,
                nextRenewal: nextRenewal, autoRecord: autoRecord, createdAt: now, status: status ?? .active
            )
            schedule.accountID = effectiveAccountID
            schedule.name = name
            schedule.price = price
            schedule.cadence = cadence
            schedule.nextRenewal = nextRenewal
            schedule.billingAnchorDay = Calendar.current.component(.day, from: nextRenewal)
            schedule.autoRecord = autoRecord
            if let status {
                schedule.status = status
                if status == .active { schedule.pausedAt = nil; schedule.endsOn = nil; schedule.resumedAt = now }
                else if status == .paused { schedule.endsOn = nil; schedule.pausedAt = now }
            }
            try Ledger.validate(schedule)
            if let paidAt {
                var pay = PaymentRecord(accountID: effectiveAccountID, description: name, kind: .subscription, money: price, paidAt: paidAt, reference: reference)
                pay.linkedScheduleID = schedule.id
                pay.verificationState = .confirmed
                pay.confirmedAt = now
                try Ledger.validate(pay, existing: state.payments, now: now)
                state.payments.append(pay)
                if let coverage = state.historyCoverage, pay.paidAt < coverage.start {
                    state.historyCoverage = .init(start: pay.paidAt, completeForPeriod: false)
                }
            }
            if let idx = existingIdx { state.subscriptions[idx] = schedule }
            else { state.subscriptions.append(schedule) }
            effects.resolvedAccountID = effectiveAccountID

        case .planChange(let scheduleID, let newName, let newPrice, let newCadence, let nextRenewal, let autoRecord, let chargeAmount, let prorationCredit, let effectiveDate, let reference, _):
            guard let idx = state.subscriptions.firstIndex(where: { $0.id == scheduleID }) else {
                throw ValidationError.message("Subscription schedule not found.")
            }
            let existing = state.subscriptions[idx]
            var updated = existing
            updated.name = newName.isEmpty ? existing.name : newName
            updated.price = newPrice
            updated.cadence = newCadence
            updated.nextRenewal = nextRenewal
            updated.billingAnchorDay = Calendar.current.component(.day, from: nextRenewal)
            if let autoRecord { updated.autoRecord = autoRecord }
            updated.status = .active; updated.endsOn = nil; updated.pausedAt = nil; updated.snoozedUntil = nil
            try Ledger.validate(updated)

            let groupID = UUID()
            let resolvedDate = min(effectiveDate, now)
            if let charge = chargeAmount {
                var rec = PaymentRecord(accountID: updated.accountID, description: "\(updated.name) (plan change)", kind: .subscription, money: charge, paidAt: resolvedDate, reference: reference)
                rec.linkedScheduleID = scheduleID; rec.changeGroupID = groupID; rec.verificationState = .confirmed; rec.confirmedAt = now
                try Ledger.validate(rec, existing: state.payments, now: now)
                state.payments.append(rec)
                if let coverage = state.historyCoverage, rec.paidAt < coverage.start {
                    state.historyCoverage = .init(start: rec.paidAt, completeForPeriod: false)
                }
            }
            if let credit = prorationCredit {
                let credRef = reference.isEmpty ? "" : "\(reference)-proration"
                var rec = PaymentRecord(accountID: updated.accountID, description: "\(existing.name) proration credit", kind: .refund, money: credit, paidAt: resolvedDate, reference: credRef)
                rec.linkedScheduleID = scheduleID; rec.changeGroupID = groupID; rec.verificationState = .confirmed; rec.confirmedAt = now
                try Ledger.validate(rec, existing: state.payments, now: now)
                state.payments.append(rec)
            }
            state.subscriptions[idx] = updated
            effects.resolvedAccountID = updated.accountID
            effects.changeGroupID = groupID

        case .renewalAction(let scheduleID, let decision, let amount, let paidAt, let reference, let updateFuturePrice, let snoozeDays, let endsOn, let removeUnconfirmedAuto, let resumeNextRenewal):
            guard let sIdx = state.subscriptions.firstIndex(where: { $0.id == scheduleID }) else {
                throw ValidationError.message("Subscription schedule not found.")
            }
            var updated = state.subscriptions[sIdx]
            effects.resolvedAccountID = updated.accountID
            switch decision {
            case .markPaid:
                let money = amount ?? updated.price
                let resolvedDate = min(paidAt ?? now, now)
                let cleanRef = reference.trimmingCharacters(in: .whitespacesAndNewlines)
                var candidate = PaymentRecord(accountID: updated.accountID, description: updated.name, kind: .subscription, money: money, paidAt: resolvedDate, reference: cleanRef)
                candidate.linkedScheduleID = scheduleID; candidate.verificationState = .confirmed; candidate.confirmedAt = now
                try Ledger.validate(candidate, existing: state.payments, now: now)
                if let autoIdx = state.payments.firstIndex(where: { !$0.isVoided && $0.scheduleID == scheduleID && $0.autoRecorded && abs($0.paidAt.timeIntervalSince(updated.nextRenewal)) <= 7 * 86400 }) {
                    state.payments[autoIdx].money = money
                    state.payments[autoIdx].paidAt = resolvedDate
                    if !cleanRef.isEmpty { state.payments[autoIdx].reference = cleanRef }
                    state.payments[autoIdx].linkedScheduleID = scheduleID
                    state.payments[autoIdx].scheduleID = nil; state.payments[autoIdx].estimated = nil
                    state.payments[autoIdx].verificationState = .userVerifiedAmount; state.payments[autoIdx].confirmedAt = now
                } else {
                    state.payments.append(candidate)
                }
                if let coverage = state.historyCoverage, resolvedDate < coverage.start {
                    state.historyCoverage = .init(start: resolvedDate, completeForPeriod: false)
                }
                if updateFuturePrice { updated.price = money }
                updated.nextRenewal = RenewalCheckIn.advancedNextRenewal(for: updated, now: now)
                updated.snoozedUntil = nil; updated.status = .active
                if updated.isStoppedByEndDate(updated.nextRenewal) {
                    updated.status = .paused; updated.pausedAt = updated.endsOn ?? now; updated.endsOn = nil
                }
            case .advanceAlreadyPaid:
                updated.nextRenewal = RenewalCheckIn.advancedNextRenewal(for: updated, now: now)
                updated.snoozedUntil = nil
                if updated.isStoppedByEndDate(updated.nextRenewal) {
                    updated.status = .paused; updated.pausedAt = updated.endsOn ?? now; updated.endsOn = nil
                }
            case .snooze:
                let days = max(1, snoozeDays ?? 3)
                updated.snoozedUntil = Calendar.current.date(byAdding: .day, value: days, to: now) ?? now.addingTimeInterval(Double(days) * 86400)
            case .cancelOrPause:
                if let endsOn {
                    if Calendar.current.startOfDay(for: now) >= Calendar.current.startOfDay(for: endsOn) {
                        updated.status = .paused; updated.endsOn = nil; updated.pausedAt = endsOn
                    } else {
                        updated.status = .active; updated.endsOn = endsOn; updated.pausedAt = nil
                    }
                } else {
                    updated.status = .paused; updated.endsOn = nil; updated.pausedAt = now
                }
                updated.snoozedUntil = nil
                // F-007 FIX: Always honor removeUnconfirmedAuto regardless of whether endsOn was provided!
                if removeUnconfirmedAuto {
                    state.payments.removeAll { $0.scheduleID == scheduleID && $0.autoRecorded }
                }
            case .resume:
                updated.status = .active; updated.endsOn = nil; updated.pausedAt = nil
                updated.resumedAt = now; updated.snoozedUntil = nil
                updated.nextRenewal = resumeNextRenewal ?? RenewalCheckIn.advancedNextRenewal(for: updated, now: now)
                updated.billingAnchorDay = Calendar.current.component(.day, from: updated.nextRenewal)
                if let amount { updated.price = amount }
                try Ledger.validate(updated)
            case .confirmAllAuto:
                for i in state.payments.indices where !state.payments[i].isVoided && state.payments[i].scheduleID == scheduleID && state.payments[i].autoRecorded {
                    state.payments[i].linkedScheduleID = scheduleID
                    state.payments[i].scheduleID = nil; state.payments[i].estimated = nil
                    state.payments[i].verificationState = .userVerifiedAmount; state.payments[i].confirmedAt = now
                }
                updated.snoozedUntil = nil
            }
            state.subscriptions[sIdx] = updated

        case .removeSubscription(let scheduleID):
            guard let existing = state.subscriptions.first(where: { $0.id == scheduleID }) else {
                throw ValidationError.message("Subscription schedule not found.")
            }
            effects.resolvedAccountID = existing.accountID
            state.subscriptions.removeAll { $0.id == scheduleID }

        case .updateAccountWiring(let accountID, let label, let loginIdentity, let loginMethod, let billingPlatform, let billingIdentity, let tags, let notes, let clearFields):
            guard let idx = state.accounts.firstIndex(where: { $0.id == accountID }) else {
                throw ValidationError.message("Account not found.")
            }
            let acct = state.accounts[idx]
            if let label {
                let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty,
                      !state.accounts.contains(where: { $0.id != accountID && $0.integrationID == acct.integrationID && $0.label.caseInsensitiveCompare(clean) == .orderedSame }) else {
                    throw ValidationError.message("Enter a unique account label for this service.")
                }
                state.accounts[idx].label = clean
            }
            if let loginIdentity { state.accounts[idx].loginIdentity = try cleanSingleLine(loginIdentity) }
            if let loginMethod { state.accounts[idx].loginMethod = try cleanSingleLine(loginMethod, maxLength: 60) }
            if let billingPlatform { state.accounts[idx].billingPlatform = try cleanSingleLine(billingPlatform, maxLength: 80) }
            if let billingIdentity { state.accounts[idx].billingIdentity = try cleanSingleLine(billingIdentity) }
            if let tags { state.accounts[idx].tags = try cleanTags(tags) }
            if let notes { state.accounts[idx].notes = try cleanSingleLine(notes, maxLength: 300) }
            for field in clearFields ?? [] {
                switch field {
                case "login_identity": state.accounts[idx].loginIdentity = nil
                case "login_method": state.accounts[idx].loginMethod = nil
                case "billing_platform": state.accounts[idx].billingPlatform = nil
                case "billing_identity": state.accounts[idx].billingIdentity = nil
                case "tags": state.accounts[idx].tags = nil
                case "notes": state.accounts[idx].notes = nil
                default: throw ValidationError.message("Unknown clear_fields entry: \(field)")
                }
            }
            effects.resolvedAccountID = accountID

        case .createManualWallet(let integrationID, let label, let loginIdentity, let loginMethod, let billingPlatform, let billingIdentity, let tags, let notes, let initialPlan, let fixedAccountID):
            guard let integration = Catalogue.integration(integrationID), integration.category != .discovery, integration.category != .development else {
                throw ValidationError.message("Choose a financial service from the catalogue.")
            }
            let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanLabel.isEmpty,
                  !state.accounts.contains(where: { $0.integrationID == integrationID && $0.label.caseInsensitiveCompare(cleanLabel) == .orderedSame }) else {
                throw ValidationError.message("An account with this label already exists for this service.")
            }
            let created = ConnectedAccount(
                id: fixedAccountID ?? UUID(),
                integrationID: integrationID, label: cleanLabel, billingScope: "", mode: .manual,
                loginIdentity: try cleanSingleLine(loginIdentity), loginMethod: try cleanSingleLine(loginMethod, maxLength: 60),
                billingPlatform: try cleanSingleLine(billingPlatform, maxLength: 80), billingIdentity: try cleanSingleLine(billingIdentity),
                tags: try cleanTags(tags), notes: try cleanSingleLine(notes, maxLength: 300)
            )
            var schedToAdd: SubscriptionSchedule?
            var payToAdd: PaymentRecord?
            if let plan = initialPlan {
                let pName = plan.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let sched = SubscriptionSchedule(
                    accountID: created.id, name: pName.isEmpty ? integration.name : pName,
                    price: plan.price, cadence: plan.cadence, nextRenewal: plan.nextRenewal,
                    autoRecord: plan.autoRecord, createdAt: now, status: .active
                )
                try Ledger.validate(sched)
                schedToAdd = sched
                if let paidAt = plan.paidAt {
                    var pay = PaymentRecord(accountID: created.id, description: sched.name, kind: .subscription, money: sched.price, paidAt: paidAt, reference: plan.reference)
                    pay.linkedScheduleID = sched.id; pay.verificationState = .confirmed; pay.confirmedAt = now
                    try Ledger.validate(pay, existing: state.payments, now: now)
                    payToAdd = pay
                }
            }
            state.accounts.append(created)
            if let schedToAdd { state.subscriptions.append(schedToAdd) }
            if let payToAdd {
                state.payments.append(payToAdd)
                if let coverage = state.historyCoverage, payToAdd.paidAt < coverage.start {
                    state.historyCoverage = .init(start: payToAdd.paidAt, completeForPeriod: false)
                }
            }
            effects.resolvedAccountID = created.id
            effects.followRepos = true

        case .switchAccountToManual(let accountID):
            guard let idx = state.accounts.firstIndex(where: { $0.id == accountID }) else {
                throw ValidationError.message("Account not found.")
            }
            state.accounts[idx].mode = .manual
            state.accounts[idx].snapshot = nil
            state.accounts[idx].lastError = nil
            state.accounts[idx].lastAttempt = nil
            effects.resolvedAccountID = accountID
            effects.deleteKeychainAccountIDs.append(accountID)

        case .removeAccount(let accountID):
            guard state.accounts.contains(where: { $0.id == accountID }) else {
                throw ValidationError.message("Account not found.")
            }
            guard !state.activePayments.contains(where: { $0.accountID == accountID }),
                  !state.subscriptions.contains(where: { $0.accountID == accountID }),
                  !state.activeCreditGrants.contains(where: { $0.accountID == accountID }) else {
                throw ValidationError.message("Account still has financial records. Void/remove or reassign them first.")
            }
            state.accounts.removeAll { $0.id == accountID }
            effects.deleteKeychainAccountIDs.append(accountID)

        case .setLowBalanceAlert(let accountID, let threshold):
            guard let idx = state.accounts.firstIndex(where: { $0.id == accountID }) else {
                throw ValidationError.message("Account not found.")
            }
            if let threshold, threshold < 0 { throw ValidationError.message("Low-balance alert must be 0 or greater.") }
            state.accounts[idx].lowBalanceAlert = threshold
            effects.resolvedAccountID = accountID

        case .importReceiptBatch(let csv, let allowCreateWallet, let supersedeIDs):
            let rows = try PaymentImport.parse(csv)
            let plan = try PaymentImport.plan(rows, into: state, allowCreateWallet: allowCreateWallet ?? false,
                                              supersedePaymentIDs: supersedeIDs ?? [], now: now)
            state = plan.nextState
            for payment in state.payments where plan.importedPaymentIDs.contains(payment.id) && !payment.isVoided && !payment.autoRecorded && payment.kind == .subscription {
                reconcileDueManual(payment)
            }

        case .updateSettings(let payload):
            _ = try applySettings(payload, to: &state, now: now)
            if payload.displayCurrency != nil { effects.refreshRates = true }

        case .requestRefresh(let accountID):
            effects.resolvedAccountID = accountID
            effects.refreshAccountIDs.append(accountID)

        case .linkMCPPurchase(let server, let name, let plan, let startedAt, let paymentID, let scheduleID):
            guard let cleanServer = MCPHistory.serverKey(server) else {
                throw ValidationError.message("Invalid MCP server key “\(server)”.")
            }
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty, cleanName.count <= 100, startedAt <= now else {
                throw ValidationError.message("Enter a valid MCP name (1–100 chars) and non-future start date.")
            }
            guard !(state.mcpPurchases ?? []).contains(where: { $0.server.caseInsensitiveCompare(cleanServer) == .orderedSame }) else {
                throw ValidationError.message("This MCP already has a purchase linked.")
            }
            guard let payment = state.payments.first(where: { $0.id == paymentID && !$0.isVoided }),
                  let ownerID = payment.accountID,
                  state.accounts.contains(where: { $0.id == ownerID }),
                  payment.kind != .refund else {
                throw ValidationError.message("Choose an existing non-refund payment assigned to a wallet.")
            }
            guard !(state.mcpPurchases ?? []).contains(where: { $0.paymentID == paymentID }) else {
                throw ValidationError.message("That payment is already linked to an MCP service.")
            }
            if let scheduleID {
                guard let sched = state.subscriptions.first(where: { $0.id == scheduleID }), sched.accountID == ownerID else {
                    throw ValidationError.message("Linked schedule must exist and belong to the same wallet.")
                }
            }
            let purchase = MCPPurchase(server: cleanServer, name: cleanName, plan: plan, startedAt: startedAt,
                                       paymentID: paymentID, accountID: ownerID, scheduleID: scheduleID)
            state.mcpPurchases = (state.mcpPurchases ?? []) + [purchase]
            effects.resolvedAccountID = ownerID

        case .changeSet(_, let operations):
            for op in operations {
                let sub = try applyPure(op, to: &state, now: now)
                if effects.resolvedAccountID == nil { effects.resolvedAccountID = sub.resolvedAccountID }
                effects.refreshAccountIDs.append(contentsOf: sub.refreshAccountIDs)
                effects.followRepos = effects.followRepos || sub.followRepos
                effects.refreshRates = effects.refreshRates || sub.refreshRates
                effects.deleteKeychainAccountIDs.append(contentsOf: sub.deleteKeychainAccountIDs)
            }
        }
        return effects
    }

    public static func applySettings(_ payload: AgentProposal.SettingsPayload, to state: inout PersistentState, now: Date) throws -> [String] {
        var chips: [String] = []
        if payload.clearDisplayCurrency == true {
            state.displayCurrency = nil; chips.append("Display currency: separate")
        } else if let cur = payload.displayCurrency?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            guard Money.validCurrency(cur) else { throw ValidationError.message("Invalid display_currency “\(cur)”.") }
            state.displayCurrency = cur; chips.append("Display currency: \(cur)")
        }
        if payload.clearMonthlyBudget == true {
            let key = MonthlyReview.monthKey(now)
            var hist = state.monthlyBudgetHistory ?? [:]; hist[key] = .init(budget: nil, recordedAt: now)
            state.monthlyBudgetHistory = hist; state.monthlyBudget = nil
            chips.append("Clear monthly budget")
        } else if let budget = payload.monthlyBudget {
            guard budget.amount > 0, !budget.amount.isNaN, Money.validCurrency(budget.currency) else {
                throw ValidationError.message("Monthly budget must be a positive amount with valid currency.")
            }
            let key = MonthlyReview.monthKey(now)
            var hist = state.monthlyBudgetHistory ?? [:]; hist[key] = .init(budget: budget, recordedAt: now)
            state.monthlyBudgetHistory = hist; state.monthlyBudget = budget
            chips.append("Budget: \(budget.plainText)/mo")
        }
        if let mKey = payload.budgetMonth {
            guard MonthlyReview.date(for: mKey) != nil else { throw ValidationError.message("budget_month must be YYYY-MM.") }
            if payload.clearBudgetMonth == true {
                var hist = state.monthlyBudgetHistory ?? [:]; hist[mKey] = .init(budget: nil, recordedAt: now)
                state.monthlyBudgetHistory = hist
                if mKey == MonthlyReview.monthKey(now) { state.monthlyBudget = nil }
                chips.append("Clear \(mKey) budget")
            } else if let amt = payload.budgetMonthAmount {
                guard amt.amount > 0, !amt.amount.isNaN, Money.validCurrency(amt.currency) else {
                    throw ValidationError.message("budget_month_amount must be a positive amount with valid currency.")
                }
                var hist = state.monthlyBudgetHistory ?? [:]; hist[mKey] = .init(budget: amt, recordedAt: now)
                state.monthlyBudgetHistory = hist
                if mKey == MonthlyReview.monthKey(now) { state.monthlyBudget = amt }
                chips.append("\(mKey) budget: \(amt.plainText)")
            }
        }
        if let start = payload.coverageStart {
            guard start <= now, state.activePayments.allSatisfy({ $0.paidAt >= start }) else {
                throw ValidationError.message("coverage_start must be on or before the earliest active payment and not in the future.")
            }
            let complete = payload.coverageComplete ?? state.historyCoverage?.completeForPeriod ?? false
            state.historyCoverage = .init(start: start, completeForPeriod: complete)
            chips.append("Coverage: \(complete ? "Complete" : "Partial") since \(start.formatted(date: .abbreviated, time: .omitted))")
        } else if let complete = payload.coverageComplete {
            let start = state.coverageStart ?? now
            state.historyCoverage = .init(start: start, completeForPeriod: complete)
            chips.append("Coverage: \(complete ? "Complete" : "Partial")")
        }
        if let revMonth = payload.markMonthReviewed {
            guard MonthlyReview.date(for: revMonth) != nil else { throw ValidationError.message("mark_month_reviewed must be YYYY-MM.") }
            state.reviewedMonths = Array(Set((state.reviewedMonths ?? []) + [revMonth])).sorted()
            chips.append("Reviewed: \(revMonth)")
        }
        if let v = payload.autoRefresh { state.autoRefresh = v; chips.append("Auto-refresh: \(v ? "on" : "off")") }
        if let v = payload.mcpTracking { state.mcpTrackingEnabled = v; chips.append("MCP tracking: \(v ? "on" : "off")") }
        if let v = payload.newsFeeds { state.newsFeeds = v; chips.append("News feeds: \(v ? "on" : "off")") }
        if let v = payload.newModels { state.newModels = v; chips.append("New models: \(v ? "on" : "off")") }
        if let tag = payload.addCustomTag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
            guard tag.count <= 40, tag.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                throw ValidationError.message("Custom tag must be single-line and 40 characters or fewer.")
            }
            var tags = state.customTags ?? []
            if !tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) && AccountTag.preset(named: tag) == nil {
                tags.append(tag); state.customTags = tags
            }
            chips.append("+Tag: \(tag)")
        }
        if let tag = payload.removeCustomTag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
            state.customTags?.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame }
            if state.customTags?.isEmpty == true { state.customTags = nil }
            chips.append("−Tag: \(tag)")
        }
        if let rawRepo = payload.addRepository {
            guard let slug = WatchedRepository.parseSlug(rawRepo) else {
                throw ValidationError.message("add_repository must be owner/name or https://github.com/owner/name.")
            }
            if !state.repositories.contains(where: { $0.slug.caseInsensitiveCompare(slug) == .orderedSame }) {
                guard state.repositories.count < 10 else { throw ValidationError.message("At most 10 watched repositories are supported.") }
                state.repositories.append(.init(slug: slug, includePrereleases: payload.includePrereleases ?? false))
            }
            chips.append("+Repo: \(slug)")
        }
        if let removeSlug = payload.removeRepositorySlug {
            let slug = WatchedRepository.parseSlug(removeSlug) ?? removeSlug
            state.repositories.removeAll { $0.slug.caseInsensitiveCompare(slug) == .orderedSame }
            chips.append("−Repo: \(slug)")
        }
        if let handles = payload.xHandles {
            var cleaned: [String] = []
            for raw in handles {
                guard let h = XClient.validHandle(raw) else { throw ValidationError.message("“\(raw)” is not a valid X handle.") }
                if !cleaned.contains(where: { $0.caseInsensitiveCompare(h) == .orderedSame }) { cleaned.append(h) }
            }
            guard cleaned.count <= 10 else { throw ValidationError.message("Follow at most 10 X accounts.") }
            state.xHandles = cleaned.isEmpty ? nil : cleaned
            chips.append("X handles: \(cleaned.isEmpty ? "none" : cleaned.map { "@\($0)" }.joined(separator: ", "))")
        }
        if let dismissID = payload.dismissSuggestionID?.trimmingCharacters(in: .whitespacesAndNewlines), !dismissID.isEmpty {
            state.dismissedSuggestions = Array(Set((state.dismissedSuggestions ?? []) + [dismissID])).sorted()
            chips.append("Dismiss suggestion")
        }
        if let mode = payload.autoApplyMode {
            state.agentAutoApplyMode = mode
            if mode == .autopilot, payload.autoApplyCap == nil, state.agentAutoApplyCap == nil {
                state.agentAutoApplyCap = state.effectiveAutoApplyCap
            }
            chips.append("Auto-apply: \(mode.title)")
        }
        if let cap = payload.autoApplyCap {
            guard cap.amount > 0, !cap.amount.isNaN, Money.validCurrency(cap.currency) else {
                throw ValidationError.message("auto_apply_cap must be a positive amount with valid currency.")
            }
            state.agentAutoApplyCap = cap
            chips.append("Auto-apply cap: \(cap.plainText)")
        }
        return chips
    }
}

/// Durable append-only file outbox at `<dataDirectory>/proposals/` with cross-process POSIX `flock`.
public struct ProposalOutbox: Sendable {
    public static let maxProposalBytes = 512 * 1024
    public let directory: URL
    public var historyDirectory: URL { directory.appendingPathComponent("history", isDirectory: true) }
    public var lockFile: URL { directory.appendingPathComponent(".outbox.lock") }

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

    private func withOutboxLock<T>(_ body: () throws -> T) throws -> T {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: historyDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(lockFile.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw ValidationError.message("Could not open proposal outbox lock.") }
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        guard flock(fd, LOCK_EX) == 0 else { throw ValidationError.message("Could not lock proposal outbox.") }
        return try body()
    }

    /// Atomically enqueues a proposal with 0600 permissions under cross-process `flock` (fixes F-009 & F-012).
    /// - Identical `idempotencyKey` + identical `action` → returns existing proposal with `deduplicated == true`.
    /// - Identical `idempotencyKey` + DIFFERENT `action` → throws explicit conflict error!
    public func enqueue(_ proposal: AgentProposal) throws -> (proposal: AgentProposal, deduplicated: Bool) {
        let key = try AgentProposalGuardrails.cleanIdempotencyKey(proposal.idempotencyKey)
        return try withOutboxLock {
            let name = fileName(forKey: key)
            let pendingURL = directory.appendingPathComponent(name)
            let historyURL = historyDirectory.appendingPathComponent(name)

            let enc = encoder()
            let incomingActionData = try enc.encode(proposal.action)

            if let existing = readFile(pendingURL) {
                let withdrawn = isWithdrawn(existing) != nil
                let existingActionData = (try? enc.encode(existing.action)) ?? Data()
                if existingActionData == incomingActionData {
                    var resolved = existing
                    if withdrawn { resolved.status = .withdrawn }
                    return (resolved, true)
                }
                let stateLabel = withdrawn ? "already withdrawn" : "already pending"
                throw ValidationError.message("Idempotency conflict: key “\(key)” is \(stateLabel) for a different action (proposal \(existing.id.uuidString)). Use a new idempotency_key, or withdraw/supersede \(existing.id.uuidString).")
            }
            if let existing = readFile(historyURL) {
                let existingActionData = (try? enc.encode(existing.action)) ?? Data()
                if existingActionData == incomingActionData { return (existing, true) }
                throw ValidationError.message("Idempotency conflict: key “\(key)” already exists in history (status: \(existing.status.rawValue), proposal \(existing.id.uuidString)) for a different action. Use a new idempotency_key.")
            }

            var clean = proposal
            clean.idempotencyKey = key
            // Validate supersedes_proposal_id atomically inside the lock AFTER deduplication checks so:
            // (1) TOCTOU against concurrent approval is impossible, and (2) identical retries deduplicate cleanly!
            if let supersededID = clean.supersedesProposalID {
                let livePending = loadPending()
                guard livePending.contains(where: { $0.id == supersededID }) else {
                    throw ValidationError.message("supersedes_proposal_id \(supersededID.uuidString) is not currently pending (it may already have been approved, rejected, or withdrawn). Call list_proposals first.")
                }
            }
            let data = try encoder().encode(clean)
            guard data.count <= Self.maxProposalBytes else {
                throw ValidationError.message("Proposal payload is too large.")
            }
            try writePrivateExclusive(data, to: pendingURL)
            // If this proposal cleanly supersedes an older pending proposal, append an immutable withdrawal tombstone.
            if let supersededID = clean.supersedesProposalID {
                let tombstone = ProposalWithdrawal(targetProposalID: supersededID, sourceAgent: clean.sourceAgent,
                                                   reason: "Superseded by \(clean.shortKeyTag)", createdAt: clean.createdAt,
                                                   supersededByProposalID: clean.id)
                let tData = try encoder().encode(tombstone)
                let tURL = directory.appendingPathComponent("withdraw-\(tombstone.id.uuidString.lowercased()).json")
                try writePrivateExclusive(tData, to: tURL)
            }
            return (clean, false)
        }
    }

    /// Writes an immutable append-only withdrawal tombstone into `proposals/` (never deletes/mutates pending files from MCP).
    @discardableResult
    public func enqueueWithdrawal(_ withdrawal: ProposalWithdrawal) throws -> ProposalWithdrawal {
        try withOutboxLock {
            let data = try encoder().encode(withdrawal)
            let url = directory.appendingPathComponent("withdraw-\(withdrawal.id.uuidString.lowercased()).json")
            try writePrivateExclusive(data, to: url)
            return withdrawal
        }
    }

    public func loadWithdrawals() -> [(url: URL, withdrawal: ProposalWithdrawal)] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return urls.compactMap { url in
            guard url.pathExtension == "json", url.lastPathComponent.hasPrefix("withdraw-") else { return nil }
            guard let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  attrs.isRegularFile == true, (attrs.fileSize ?? 0) <= Self.maxProposalBytes,
                  let data = try? Data(contentsOf: url),
                  let w = try? decoder().decode(ProposalWithdrawal.self, from: data) else { return nil }
            return (url, w)
        }
    }

    public func isWithdrawn(_ proposal: AgentProposal) -> ProposalWithdrawal? {
        loadWithdrawals().first { $0.withdrawal.matches(proposal) }?.withdrawal
    }

    /// Returns all active pending proposals, excluding any targeted by append-only withdrawal tombstones.
    public func loadPending() -> [AgentProposal] {
        let withdrawals = loadWithdrawals().map(\.withdrawal)
        return loadDirectory(directory)
            .filter { prop in prop.status == .pending && !withdrawals.contains(where: { $0.matches(prop) }) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func loadHistory(limit: Int = 30) -> [AgentProposal] {
        Array(
            loadDirectory(historyDirectory)
                .sorted { ($0.resolvedAt ?? $0.createdAt) > ($1.resolvedAt ?? $1.createdAt) }
                .prefix(limit)
        )
    }

    /// Executes a critical section while holding the exclusive cross-process outbox lock.
    /// Lock ordering contract: ALWAYS acquire outbox lock BEFORE state lock (`StateRepository.update`) to prevent deadlock.
    public func performLocked<T>(_ body: () throws -> T) throws -> T {
        try withOutboxLock(body)
    }

    /// Called exclusively by `Unifai.app` (single writer) to archive withdrawn pending proposals and retire consumed tombstones.
    /// Proposals already present in `appliedIDs` (e.g. crash before archive) are archived as `.approved`, never `.withdrawn`.
    public func reconcileWithdrawals(now: Date = .now, appliedIDs: Set<UUID> = [], stateForHeadline: PersistentState? = nil) {
        _ = try? withOutboxLock {
            let fm = FileManager.default
            let allProposals = loadDirectory(directory)
            let tombstones = loadWithdrawals()
            guard !tombstones.isEmpty else { return }
            for (url, tombstone) in tombstones {
                let matching = allProposals.filter { tombstone.matches($0) }
                for prop in matching {
                    let alreadyApplied = appliedIDs.contains(prop.id)
                    let finalStatus: AgentProposal.Status = alreadyApplied ? .approved : .withdrawn
                    let recordedTitle = alreadyApplied
                        ? stateForHeadline?.events?.first(where: { $0.id == "agent-proposal-\(prop.id.uuidString)" })?.title
                        : nil
                    let eval = (recordedTitle == nil && prop.resolvedHeadline == nil)
                        ? stateForHeadline.map { AgentProposalGuardrails.evaluate(prop, against: $0, now: now) }
                        : nil
                    try archiveUnlocked(prop, status: finalStatus, now: tombstone.createdAt,
                                        headline: prop.resolvedHeadline ?? recordedTitle ?? eval?.headline,
                                        diffChips: prop.resolvedDiffChips ?? eval?.diffChips)
                }
                // Retire tombstone once applied, already archived, or orphaned for >5 minutes (300s).
                let alreadyInHistory = loadDirectory(historyDirectory).contains { tombstone.matches($0) }
                if !matching.isEmpty || alreadyInHistory || now.timeIntervalSince(tombstone.createdAt) > 300 {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    /// Moves a resolved proposal from `proposals/` to `proposals/history/` atomically.
    public func archive(_ proposal: AgentProposal, status: AgentProposal.Status, now: Date = .now,
                        headline: String? = nil, diffChips: [String]? = nil) throws {
        try withOutboxLock {
            try archiveUnlocked(proposal, status: status, now: now, headline: headline, diffChips: diffChips)
        }
    }

    /// Moves a resolved proposal when caller already holds `performLocked`.
    public func archiveAssumingLocked(_ proposal: AgentProposal, status: AgentProposal.Status, now: Date = .now,
                                      headline: String? = nil, diffChips: [String]? = nil) throws {
        try archiveUnlocked(proposal, status: status, now: now, headline: headline, diffChips: diffChips)
    }

    private func archiveUnlocked(_ proposal: AgentProposal, status: AgentProposal.Status, now: Date,
                                 headline: String? = nil, diffChips: [String]? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: historyDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var resolved = proposal
        resolved.status = status
        resolved.resolvedAt = now
        if let headline { resolved.resolvedHeadline = headline }
        if let diffChips { resolved.resolvedDiffChips = diffChips }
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

    private func writePrivateExclusive(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        guard fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw ValidationError.message("Could not create private proposal file.")
        }
        try data.write(to: tmp)
        if fm.fileExists(atPath: url.path) {
            throw ValidationError.message("Proposal file already exists at \(url.lastPathComponent).")
        }
        try fm.moveItem(at: tmp, to: url)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func loadDirectory(_ dir: URL) -> [AgentProposal] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return urls.compactMap { url -> AgentProposal? in
            guard url.pathExtension == "json", !url.lastPathComponent.hasPrefix("withdraw-") else { return nil }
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

/// Focused 8-tool MCP proposal surface (`unifai-mcp` v0.5.0) backed by append-only `ProposalOutbox`.
/// Every write tool supports `dry_run: true`, `base_ledger_hash`, `supersedes_proposal_id`, and
/// fail-closed UUID or canonical handle resolution via `EntityResolver`.
public enum AgentProposalTools {
    public struct QueueResponse: Codable, Equatable {
        public var queued: Bool
        public var dryRun: Bool
        public var deduplicated: Bool
        public var proposalID: UUID
        public var idempotencyKey: String
        public var status: String
        public var headline: String
        public var targetAccountID: UUID?
        public var isZeroCash: Bool
        public var netCashDelta: [Money]
        public var diffChips: [String]
        public var checks: [CheckOutput]
        public var conflicts: [String]
        public var ledgerStateHash: String
        public var note: String

        public struct CheckOutput: Codable, Equatable {
            public var level: String
            public var message: String
            public init(level: String, message: String) { self.level = level; self.message = message }
        }
    }

    public struct WithdrawResponse: Codable, Equatable {
        public var withdrawn: Bool
        public var withdrawalID: UUID
        public var targetProposalID: UUID
        public var targetIdempotencyKey: String
        public var headline: String
        public var note: String
    }

    private static let keyProp: [String: Any] = [
        "type": "string",
        "description": "Stable unique key for this proposal (1–120 single-line chars). Reusing with the exact same action deduplicates; reusing with a different action raises a conflict error."
    ]
    private static let agentProp: [String: Any] = [
        "type": "string",
        "description": "Calling agent identity, e.g. \"claude-code\", \"codex\", or \"antigravity\"."
    ]
    private static let reasonProp: [String: Any] = [
        "type": "string",
        "description": "Optional short context shown in the Review Dock / Timeline (max 240 chars)."
    ]
    private static let accountRefProp: [String: Any] = [
        "type": "string",
        "description": "Account UUID or canonical handle from get_workspace (e.g. \"x-api:personal\" or unique provider id \"x-api\"). Fails closed on ambiguity."
    ]
    private static let dryRunProp: [String: Any] = [
        "type": "boolean", "default": false,
        "description": "When true, simulates and returns exact checks, overlap warnings, conflicts, and net cash delta without queuing anything."
    ]
    private static let baseHashProp: [String: Any] = [
        "type": "string",
        "description": "Optional ledgerStateHash from get_workspace for optimistic concurrency checking."
    ]
    private static let supersedesProp: [String: Any] = [
        "type": "string",
        "description": "Optional pending proposal UUID to atomically supersede (withdraw) when this proposal is queued."
    ]

    /// 8 focused write/queue tools advertised by `unifai-mcp` v0.5.0.
    public static var definitions: [[String: Any]] {
        [
            definition(
                "stage_changeset",
                "Stage an atomic multi-op Change Set",
                "Bundles 1–25 ledger/account/settings operations into ONE atomic review card (e.g. plan upgrade + proration refund + void old estimate + promo voucher + label fix). Supports dry_run=true to preview exact net cash delta and conflicts before queuing. Each item in operations needs an \"op\" field and is strictly key-validated: record_payment, edit_payment, confirm_payment, supersede_payment, void_payment, restore_payment, record_credit_grant, void_credit_grant, upsert_subscription, plan_change, renewal_action, remove_subscription, wire_account, create_wallet, switch_to_manual, remove_account, set_low_balance_alert, import_receipts, update_settings (keys: display_currency, clear_display_currency, monthly_budget_amount, monthly_budget_currency, clear_monthly_budget, budget_month, budget_month_amount, budget_month_currency, clear_budget_month, coverage_start, coverage_complete, mark_month_reviewed, auto_refresh, mcp_tracking, news_feeds, new_models, add_custom_tag, remove_custom_tag, add_repository, include_prereleases, remove_repository, x_handles, dismiss_suggestion_id, auto_apply_mode, auto_apply_cap_amount, auto_apply_cap_currency), link_mcp_purchase (keys: server, name, plan, payment_id, schedule_id, started_at), request_refresh.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "title": ["type": "string", "description": "Optional human headline for this Change Set (max 120 chars)."],
                    "operations": ["type": "array", "minItems": 1, "maxItems": 25, "items": ["type": "object"], "description": "Ordered array of operation objects, each with an \"op\" discriminator."],
                    "dry_run": dryRunProp,
                    "base_ledger_hash": baseHashProp,
                    "supersedes_proposal_id": supersedesProp,
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent", "operations"]
            ),
            definition(
                "propose_payment",
                "Propose recording, editing, confirming, superseding or voiding a payment",
                "Manages cash payments/top-ups/usage/refunds (for non-cash vouchers/promo credits use propose_credit_grant). action defaults to \"record\". Supports action: record, edit, confirm, supersede, void (reversible soft-void), restore. Accepts account UUID or canonical handle.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "action": ["type": "string", "enum": ["record", "edit", "confirm", "supersede", "void", "restore"], "default": "record"],
                    "payment_id": ["type": "string", "description": "Required for edit, confirm, supersede (target to replace), void, and restore."],
                    "account": accountRefProp,
                    "account_id": accountRefProp,
                    "clear_account": ["type": "boolean", "description": "For edit: explicitly detach wallet."],
                    "description": ["type": "string"],
                    "kind": ["type": "string", "enum": ["subscription", "top_up", "usage_charge", "refund"]],
                    "amount": ["type": "number"],
                    "currency": ["type": "string"],
                    "paid_at": ["type": "string", "description": "YYYY-MM-DD or ISO 8601 timestamp (not in future)."],
                    "reference": ["type": "string"],
                    "dry_run": dryRunProp,
                    "base_ledger_hash": baseHashProp,
                    "supersedes_proposal_id": supersedesProp,
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent"]
            ),
            definition(
                "propose_subscription",
                "Propose subscription setup, update, plan change with proration, or renewal action",
                "Complete subscription lifecycle tool. action defaults to \"upsert\". Updating with schedule_id preserves the existing wallet unless account/account_id or clear_account=true is passed. Use action=\"plan_change\" for atomic mid-cycle upgrades/downgrades with proration_credit + charge_amount in one transaction. Use action=\"renewal_action\" for mark_paid, advance_already_paid, snooze, cancel_or_pause, resume, or confirm_all_auto. Use action=\"remove\" to remove a schedule.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "action": ["type": "string", "enum": ["upsert", "plan_change", "renewal_action", "remove"], "default": "upsert"],
                    "schedule_id": ["type": "string", "description": "Existing schedule UUID or unique schedule name from get_workspace / get_renewals."],
                    "account": accountRefProp,
                    "account_id": accountRefProp,
                    "clear_account": ["type": "boolean", "description": "Explicitly unassign wallet on upsert."],
                    "name": ["type": "string"],
                    "amount": ["type": "number"],
                    "currency": ["type": "string"],
                    "cadence": ["type": "string", "enum": ["monthly", "yearly"]],
                    "next_renewal": ["type": "string", "description": "YYYY-MM-DD or ISO 8601."],
                    "auto_record": ["type": "boolean"],
                    "status": ["type": "string", "enum": ["active", "paused"]],
                    "paid_at": ["type": "string"],
                    "reference": ["type": "string"],
                    "charge_amount": ["type": "number", "description": "For plan_change: amount charged today for the new plan."],
                    "charge_currency": ["type": "string", "description": "Optional currency for charge_amount (defaults to currency)."],
                    "proration_credit": ["type": "number", "description": "For plan_change: positive refund/proration credit amount returned for unused time."],
                    "proration_currency": ["type": "string", "description": "Optional currency for proration_credit (defaults to currency)."],
                    "effective_date": ["type": "string", "description": "For plan_change: date of upgrade/downgrade (defaults to today)."],
                    "decision": ["type": "string", "enum": ["mark_paid", "advance_already_paid", "snooze", "cancel_or_pause", "resume", "confirm_all_auto"]],
                    "update_future_price": ["type": "boolean", "default": false],
                    "snooze_days": ["type": "integer", "minimum": 1, "maximum": 90, "default": 3],
                    "ends_on": ["type": "string"],
                    "remove_unconfirmed_auto": ["type": "boolean", "default": false],
                    "notes": ["type": "string"],
                    "dry_run": dryRunProp,
                    "base_ledger_hash": baseHashProp,
                    "supersedes_proposal_id": supersedesProp,
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent"]
            ),
            definition(
                "propose_account",
                "Propose creating, wiring, renaming, alerting, switching or removing a wallet",
                "Manages wallets without ever touching Keychain credentials. action defaults to \"wire\" when account/account_id is set, or \"create\" when integration_id is set. Supports action: wire (rename, login, rail, payer, tags, notes, clear_fields), create (manual wallet + optional initial_plan), switch_to_manual, remove (empty wallet only), set_low_balance_alert.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "action": ["type": "string", "enum": ["wire", "create", "switch_to_manual", "remove", "set_low_balance_alert"]],
                    "account": accountRefProp,
                    "account_id": accountRefProp,
                    "integration_id": ["type": "string", "description": "Catalogue integration_id from list_catalogue when creating a manual wallet."],
                    "label": ["type": "string"],
                    "login_identity": ["type": "string"],
                    "login_method": ["type": "string"],
                    "billing_platform": ["type": "string"],
                    "billing_identity": ["type": "string"],
                    "tags": ["type": "array", "items": ["type": "string"]],
                    "notes": ["type": "string"],
                    "clear_fields": ["type": "array", "items": ["type": "string", "enum": ["login_identity", "login_method", "billing_platform", "billing_identity", "tags", "notes"]]],
                    "low_balance_alert": ["type": "number", "minimum": 0, "description": "Threshold for set_low_balance_alert; omit or null to reset to default."],
                    "initial_plan": [
                        "type": "object",
                        "properties": [
                            "name": ["type": "string"], "amount": ["type": "number"], "currency": ["type": "string"],
                            "cadence": ["type": "string", "enum": ["monthly", "yearly"]], "next_renewal": ["type": "string"],
                            "auto_record": ["type": "boolean", "default": false], "paid_at": ["type": "string"], "reference": ["type": "string"]
                        ],
                        "required": ["name", "amount", "currency", "cadence", "next_renewal"],
                        "additionalProperties": false
                    ],
                    "dry_run": dryRunProp,
                    "base_ledger_hash": baseHashProp,
                    "supersedes_proposal_id": supersedesProp,
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent"]
            ),
            definition(
                "propose_receipt_batch",
                "Propose importing & reconciling a CSV batch of receipts",
                "Dry-runs or queues a UTF-8 CSV receipt batch against Unifai's deduplication, lower-bound estimate replacement, and same-day overlap detector. Columns: date (YYYY-MM-DD), description, amount, currency, kind, account (UUID, canonical handle like x-api:personal, or catalogue id), account_id, account_label, reference. Defaults allow_create_wallet=false so typos never mint orphan wallets.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "csv": ["type": "string", "description": "UTF-8 CSV text with header row."],
                    "allow_create_wallet": ["type": "boolean", "default": false],
                    "supersede_payment_ids": ["type": "array", "items": ["type": "string"], "description": "Optional existing payment UUIDs to atomically void/supersede as part of this import (e.g. a manual placeholder)."],
                    "dry_run": dryRunProp,
                    "base_ledger_hash": baseHashProp,
                    "supersedes_proposal_id": supersedesProp,
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent", "csv"]
            ),
            definition(
                "propose_credit_grant",
                "Propose logging or voiding a non-cash voucher / promo credit",
                "Records promotional credits, vouchers, or grants strictly outside cash spending totals (state.creditGrants). Also suppresses false TopUpWatch cash detections when redeemed. action defaults to \"record\".",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "action": ["type": "string", "enum": ["record", "void"], "default": "record"],
                    "grant_id": ["type": "string", "description": "Required when action=\"void\"."],
                    "account": accountRefProp,
                    "account_id": accountRefProp,
                    "description": ["type": "string"],
                    "amount": ["type": "number"],
                    "currency": ["type": "string"],
                    "granted_at": ["type": "string", "description": "YYYY-MM-DD or ISO 8601 (defaults to today)."],
                    "expires_at": ["type": "string", "description": "Optional YYYY-MM-DD or ISO 8601 expiry date."],
                    "source": ["type": "string", "description": "e.g. \"Promo voucher\", \"Referral\", \"Hackathon grant\"."],
                    "reference": ["type": "string"],
                    "notes": ["type": "string"],
                    "dry_run": dryRunProp,
                    "base_ledger_hash": baseHashProp,
                    "supersedes_proposal_id": supersedesProp,
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent"]
            ),
            definition(
                "withdraw_proposal",
                "Withdraw a pending proposal cleanly",
                "Appends an immutable withdrawal tombstone into proposals/ so a mistaken pending proposal is cancelled before user approval. Check list_proposals for proposal_id or idempotency_key.",
                [
                    "source_agent": agentProp,
                    "proposal_id": ["type": "string", "description": "Pending proposal UUID from list_proposals."],
                    "target_idempotency_key": ["type": "string", "description": "Alternative to proposal_id: the pending proposal's idempotency_key."],
                    "reason": reasonProp
                ],
                required: ["source_agent"]
            ),
            definition(
                "request_refresh",
                "Request a live wallet balance refresh",
                "Queues a request for Unifai.app to refresh one live wallet (by UUID or canonical handle) or all stale live wallets using Keychain inside the app. unifai-mcp never touches Keychain or the network.",
                [
                    "idempotency_key": keyProp,
                    "source_agent": agentProp,
                    "account": accountRefProp,
                    "account_id": accountRefProp,
                    "dry_run": dryRunProp,
                    "reason": reasonProp
                ],
                required: ["idempotency_key", "source_agent"]
            )
        ]
    }

    /// Legacy write aliases accepted by `AgentProposalTools.call` for internal backward compatibility with v0.4.0 tests.
    private static let legacyAliases: Set<String> = ["propose_account_wiring", "propose_renewal_action"]

    public static func handles(_ name: String) -> Bool {
        definitions.contains { ($0["name"] as? String) == name } || legacyAliases.contains(name)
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
        // Normalize legacy aliases into v0.5.0 equivalents cleanly
        if name == "propose_account_wiring" {
            return try call("propose_account", arguments: arguments, state: state, dataDirectory: dataDirectory, now: now)
        }
        if name == "propose_renewal_action" {
            var mapped = arguments
            mapped["action"] = "renewal_action"
            return try call("propose_subscription", arguments: mapped, state: state, dataDirectory: dataDirectory, now: now)
        }

        guard let def = definitions.first(where: { $0["name"] as? String == name }),
              let schema = def["inputSchema"] as? [String: Any],
              let properties = schema["properties"] as? [String: Any] else {
            throw ValidationError.message("Unknown proposal tool: \(name)")
        }
        let extra = Set(arguments.keys).subtracting(properties.keys)
        guard extra.isEmpty else {
            throw ValidationError.message("Unknown argument(s) for \(name): \(extra.sorted().joined(separator: ", ")). Allowed: \(properties.keys.sorted().joined(separator: ", ")).")
        }
        for req in schema["required"] as? [String] ?? [] where arguments[req] == nil || arguments[req] is NSNull {
            throw ValidationError.message("\(req) is required.")
        }

        let sourceAgent = try reqString(arguments, "source_agent").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceAgent.isEmpty, sourceAgent.count <= 60 else {
            throw ValidationError.message("source_agent must be 1–60 characters.")
        }
        let reason = try optString(arguments, "reason").map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240)) }
        let cleanReason = reason?.isEmpty == true ? nil : reason

        // Special handling: withdraw_proposal writes an immutable tombstone rather than a proposal
        if name == "withdraw_proposal" {
            let targetID = try optUUID(arguments, "proposal_id")
            let targetKey = try optString(arguments, "target_idempotency_key")?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard targetID != nil || (targetKey?.isEmpty == false) else {
                throw ValidationError.message("Provide proposal_id or target_idempotency_key from list_proposals.")
            }
            let outbox = ProposalOutbox(dataDirectory: dataDirectory)
            let pending = outbox.loadPending()
            guard let target = pending.first(where: { prop in
                (targetID != nil && prop.id == targetID)
                    || (targetKey != nil && prop.idempotencyKey.caseInsensitiveCompare(targetKey!) == .orderedSame)
            }) else {
                throw ValidationError.message("No matching pending proposal found to withdraw. Call list_proposals to inspect active pending items.")
            }
            let eval = AgentProposalGuardrails.evaluate(target, against: state, now: now)
            let tombstone = ProposalWithdrawal(targetProposalID: target.id, targetIdempotencyKey: target.idempotencyKey,
                                               sourceAgent: sourceAgent, reason: cleanReason, createdAt: now)
            try outbox.enqueueWithdrawal(tombstone)
            let resp = WithdrawResponse(
                withdrawn: true, withdrawalID: tombstone.id, targetProposalID: target.id,
                targetIdempotencyKey: target.idempotencyKey, headline: eval.headline,
                note: "Appended immutable withdrawal tombstone to proposals/. Unifai.app will archive this proposal as withdrawn and prevent approval."
            )
            return try AgentReport.encoder().encode(resp)
        }

        let idempotencyKey = try AgentProposalGuardrails.cleanIdempotencyKey(try reqString(arguments, "idempotency_key"))
        let dryRun = try optBool(arguments, "dry_run") ?? false
        let baseHash = try optString(arguments, "base_ledger_hash")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let supersedesID = try optUUID(arguments, "supersedes_proposal_id")

        let action = try parseAction(toolName: name, args: arguments, idempotencyKey: idempotencyKey, state: state, now: now)
        let proposal = AgentProposal(
            idempotencyKey: idempotencyKey, sourceAgent: sourceAgent, createdAt: now,
            reason: cleanReason, action: action,
            baseLedgerHash: (baseHash?.isEmpty == false) ? baseHash : nil,
            supersedesProposalID: supersedesID
        )

        let outbox = ProposalOutbox(dataDirectory: dataDirectory)
        let pendingPeers = outbox.loadPending()
        if dryRun, let supersedesID {
            let isRetrySameKey = pendingPeers.contains { $0.idempotencyKey.caseInsensitiveCompare(idempotencyKey) == .orderedSame }
                || outbox.loadHistory(limit: 200).contains { $0.idempotencyKey.caseInsensitiveCompare(idempotencyKey) == .orderedSame }
            if !isRetrySameKey && !pendingPeers.contains(where: { $0.id == supersedesID }) {
                throw ValidationError.message("supersedes_proposal_id \(supersedesID.uuidString) is not currently pending (it may already have been approved, rejected, or withdrawn). Call list_proposals first.")
            }
        }
        let eval = AgentProposalGuardrails.evaluate(proposal, against: state, pendingPeers: pendingPeers, now: now)

        if dryRun {
            let response = QueueResponse(
                queued: false, dryRun: true, deduplicated: false,
                proposalID: proposal.id, idempotencyKey: proposal.idempotencyKey,
                status: eval.isValid ? "dry_run_valid" : "dry_run_invalid",
                headline: eval.headline, targetAccountID: eval.targetAccountID,
                isZeroCash: eval.isZeroCash, netCashDelta: eval.netCashDelta,
                diffChips: eval.diffChips,
                checks: eval.checks.map { .init(level: $0.level.rawValue, message: $0.message) },
                conflicts: eval.conflicts, ledgerStateHash: state.ledgerStateHash,
                note: eval.isValid
                    ? "Dry run passed. Re-call with dry_run: false to stage this proposal."
                    : "Dry run failed validation — inspect checks[] and correct inputs before staging."
            )
            return try AgentReport.encoder().encode(response)
        }

        guard eval.isValid else {
            let errors = eval.checks.filter { $0.level == .error }.map(\.message).joined(separator: " ")
            throw ValidationError.message("Proposal failed validation: \(errors)")
        }

        let (stored, deduplicated) = try outbox.enqueue(proposal)
        let updatedPeers = outbox.loadPending()
        let storedEval = deduplicated
            ? AgentProposalGuardrails.evaluate(stored, against: state, pendingPeers: updatedPeers, now: now)
            : eval
        let response = QueueResponse(
            queued: stored.status == .pending, dryRun: false, deduplicated: deduplicated,
            proposalID: stored.id, idempotencyKey: stored.idempotencyKey,
            status: stored.status.rawValue, headline: storedEval.headline,
            targetAccountID: storedEval.targetAccountID, isZeroCash: storedEval.isZeroCash,
            netCashDelta: storedEval.netCashDelta, diffChips: storedEval.diffChips,
            checks: storedEval.checks.map { .init(level: $0.level.rawValue, message: $0.message) },
            conflicts: storedEval.conflicts, ledgerStateHash: state.ledgerStateHash,
            note: deduplicated
                ? "Identical idempotency_key already exists (status: \(stored.status.rawValue)). state.json was not modified."
                : "Staged in Unifai's outbox for approval (mode: \(state.effectiveAutoApplyMode.rawValue)). state.json was not modified by MCP."
        )
        return try AgentReport.encoder().encode(response)
    }

    // MARK: - Action Parsers (Shared by Focused Tools & `stage_changeset`)

    private static func resolveOptAccountID(_ args: [String: Any], state: PersistentState) throws -> UUID? {
        if let raw = try optString(args, "account"), !raw.isEmpty {
            return try EntityResolver.resolveAccount(raw, in: state).id
        }
        if let raw = try optString(args, "account_id"), !raw.isEmpty {
            return try EntityResolver.resolveAccount(raw, in: state).id
        }
        return nil
    }

    private static func resolveOptScheduleID(_ args: [String: Any], state: PersistentState) throws -> UUID? {
        guard let raw = try optString(args, "schedule_id"), !raw.isEmpty else { return nil }
        return try EntityResolver.resolveSchedule(raw, in: state).id
    }

    private static func deterministicUUID(seed: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(seed.utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5 style
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func parseAction(toolName: String, args: [String: Any], idempotencyKey: String, state: PersistentState, now: Date) throws -> AgentProposal.Action {
        switch toolName {
        case "stage_changeset":
            let title = try optString(args, "title").map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
            guard let rawOps = args["operations"] as? [[String: Any]], !rawOps.isEmpty, rawOps.count <= 25 else {
                throw ValidationError.message("operations must be a non-empty array of 1–25 operation objects.")
            }
            var parsed: [AgentProposal.Action] = []
            var sim = state
            for (i, opObj) in rawOps.enumerated() {
                guard let opName = opObj["op"] as? String else {
                    throw ValidationError.message("operations[\(i)] requires an \"op\" string.")
                }
                do {
                    let act = try parseChangesetOp(opName: opName, args: opObj, idempotencyKey: idempotencyKey, opIndex: i, state: sim, now: now)
                    parsed.append(act)
                    _ = try? AgentProposalEngine.applyPure(act, to: &sim, now: now)
                } catch {
                    throw ValidationError.message("operations[\(i)] (\(opName)): \(error.localizedDescription)")
                }
            }
            return .changeSet(title: title, operations: parsed)

        case "propose_payment":
            let act = (try optString(args, "action") ?? "record").lowercased()
            return try parsePaymentAction(act: act, args: args, state: state, now: now)

        case "propose_subscription":
            let act = (try optString(args, "action") ?? "upsert").lowercased()
            return try parseSubscriptionAction(act: act, args: args, idempotencyKey: idempotencyKey, opIndex: 0, state: state, now: now)

        case "propose_account":
            let explicitAct = try optString(args, "action")?.lowercased()
            let hasAcct = try (optString(args, "account") != nil) || (optString(args, "account_id") != nil)
            let act = explicitAct ?? (hasAcct ? "wire" : "create")
            return try parseAccountAction(act: act, args: args, idempotencyKey: idempotencyKey, opIndex: 0, state: state, now: now)

        case "propose_receipt_batch":
            return try parseReceiptBatchAction(args: args)

        case "propose_credit_grant":
            let act = (try optString(args, "action") ?? "record").lowercased()
            return try parseCreditGrantAction(act: act, args: args, state: state, now: now)

        case "request_refresh":
            return .requestRefresh(accountID: try resolveOptAccountID(args, state: state))

        default:
            throw ValidationError.message("Unknown proposal tool: \(toolName)")
        }
    }

    private static let allowedChangesetOpKeys: [String: Set<String>] = [
        "record_payment": ["op", "account", "account_id", "description", "kind", "amount", "currency", "paid_at", "reference"],
        "edit_payment": ["op", "payment_id", "account", "account_id", "clear_account", "description", "kind", "amount", "currency", "paid_at", "reference"],
        "confirm_payment": ["op", "payment_id", "amount", "currency"],
        "supersede_payment": ["op", "payment_id", "account", "account_id", "description", "kind", "amount", "currency", "paid_at", "reference"],
        "void_payment": ["op", "payment_id", "reason"],
        "restore_payment": ["op", "payment_id"],
        "record_credit_grant": ["op", "account", "account_id", "description", "amount", "currency", "granted_at", "expires_at", "source", "reference", "notes"],
        "void_credit_grant": ["op", "grant_id"],
        "upsert_subscription": ["op", "schedule_id", "account", "account_id", "clear_account", "name", "amount", "currency", "cadence", "next_renewal", "auto_record", "paid_at", "reference", "status"],
        "plan_change": ["op", "schedule_id", "name", "amount", "currency", "cadence", "next_renewal", "auto_record", "charge_amount", "charge_currency", "proration_credit", "proration_currency", "effective_date", "paid_at", "reference", "notes"],
        "renewal_action": ["op", "schedule_id", "decision", "amount", "currency", "paid_at", "reference", "update_future_price", "snooze_days", "ends_on", "remove_unconfirmed_auto", "next_renewal"],
        "remove_subscription": ["op", "schedule_id"],
        "wire_account": ["op", "account", "account_id", "label", "login_identity", "login_method", "billing_platform", "billing_identity", "tags", "notes", "clear_fields"],
        "create_wallet": ["op", "integration_id", "label", "login_identity", "login_method", "billing_platform", "billing_identity", "tags", "notes", "initial_plan"],
        "switch_to_manual": ["op", "account", "account_id"],
        "remove_account": ["op", "account", "account_id"],
        "set_low_balance_alert": ["op", "account", "account_id", "low_balance_alert"],
        "import_receipts": ["op", "csv", "allow_create_wallet", "supersede_payment_ids"],
        "update_settings": [
            "op", "display_currency", "clear_display_currency", "monthly_budget_amount", "monthly_budget_currency",
            "clear_monthly_budget", "budget_month", "budget_month_amount", "budget_month_currency", "clear_budget_month",
            "coverage_start", "coverage_complete", "mark_month_reviewed", "auto_refresh", "mcp_tracking",
            "news_feeds", "new_models", "add_custom_tag", "remove_custom_tag", "add_repository", "include_prereleases",
            "remove_repository", "x_handles", "dismiss_suggestion_id", "auto_apply_mode", "auto_apply_cap_amount", "auto_apply_cap_currency"
        ],
        "link_mcp_purchase": ["op", "server", "name", "plan", "payment_id", "schedule_id", "started_at"],
        "request_refresh": ["op", "account", "account_id"]
    ]

    private static func parseChangesetOp(opName: String, args: [String: Any], idempotencyKey: String, opIndex: Int, state: PersistentState, now: Date) throws -> AgentProposal.Action {
        let lowerOp = opName.lowercased()
        guard let allowed = allowedChangesetOpKeys[lowerOp] else {
            throw ValidationError.message("Unknown op “\(opName)”. Valid ops: \(allowedChangesetOpKeys.keys.sorted().joined(separator: ", ")).")
        }
        let extra = Set(args.keys).subtracting(allowed)
        guard extra.isEmpty else {
            throw ValidationError.message("Unknown key(s) for op “\(lowerOp)”: \(extra.sorted().joined(separator: ", ")). Allowed: \(allowed.sorted().joined(separator: ", ")).")
        }
        switch lowerOp {
        case "record_payment": return try parsePaymentAction(act: "record", args: args, state: state, now: now)
        case "edit_payment": return try parsePaymentAction(act: "edit", args: args, state: state, now: now)
        case "confirm_payment": return try parsePaymentAction(act: "confirm", args: args, state: state, now: now)
        case "supersede_payment": return try parsePaymentAction(act: "supersede", args: args, state: state, now: now)
        case "void_payment": return try parsePaymentAction(act: "void", args: args, state: state, now: now)
        case "restore_payment": return try parsePaymentAction(act: "restore", args: args, state: state, now: now)
        case "record_credit_grant": return try parseCreditGrantAction(act: "record", args: args, state: state, now: now)
        case "void_credit_grant": return try parseCreditGrantAction(act: "void", args: args, state: state, now: now)
        case "upsert_subscription": return try parseSubscriptionAction(act: "upsert", args: args, idempotencyKey: idempotencyKey, opIndex: opIndex, state: state, now: now)
        case "plan_change": return try parseSubscriptionAction(act: "plan_change", args: args, idempotencyKey: idempotencyKey, opIndex: opIndex, state: state, now: now)
        case "renewal_action": return try parseSubscriptionAction(act: "renewal_action", args: args, idempotencyKey: idempotencyKey, opIndex: opIndex, state: state, now: now)
        case "remove_subscription": return try parseSubscriptionAction(act: "remove", args: args, idempotencyKey: idempotencyKey, opIndex: opIndex, state: state, now: now)
        case "wire_account": return try parseAccountAction(act: "wire", args: args, idempotencyKey: idempotencyKey, opIndex: opIndex, state: state, now: now)
        case "create_wallet": return try parseAccountAction(act: "create", args: args, idempotencyKey: idempotencyKey, opIndex: opIndex, state: state, now: now)
        case "switch_to_manual": return try parseAccountAction(act: "switch_to_manual", args: args, idempotencyKey: idempotencyKey, opIndex: opIndex, state: state, now: now)
        case "remove_account": return try parseAccountAction(act: "remove", args: args, idempotencyKey: idempotencyKey, opIndex: opIndex, state: state, now: now)
        case "set_low_balance_alert": return try parseAccountAction(act: "set_low_balance_alert", args: args, idempotencyKey: idempotencyKey, opIndex: opIndex, state: state, now: now)
        case "import_receipts": return try parseReceiptBatchAction(args: args)
        case "update_settings": return try parseSettingsAction(args: args)
        case "link_mcp_purchase": return try parseLinkMCPPurchaseAction(args: args, state: state, now: now)
        case "request_refresh": return .requestRefresh(accountID: try resolveOptAccountID(args, state: state))
        default:
            throw ValidationError.message("Unknown op “\(opName)”.")
        }
    }

    private static func parseLinkMCPPurchaseAction(args: [String: Any], state: PersistentState, now: Date) throws -> AgentProposal.Action {
        let rawServer = try reqString(args, "server")
        guard let server = MCPHistory.serverKey(rawServer) else {
            throw ValidationError.message("server must be a valid MCP server identifier (lowercase letters, digits, ., _, -).")
        }
        let paymentID = try reqUUID(args, "payment_id")
        guard let payment = state.payments.first(where: { $0.id == paymentID && !$0.isVoided }) else {
            throw ValidationError.message("Active payment_id \(paymentID.uuidString) not found.")
        }
        let name = (try optString(args, "name")?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? server
        let planRaw = (try optString(args, "plan") ?? "monthly").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let plan: MCPPurchase.Plan
        switch planRaw {
        case "monthly": plan = .monthly
        case "annual", "yearly": plan = .annual
        case "lifetime": plan = .lifetime
        case "one_time", "one-time", "onetime": plan = .oneTime
        default: throw ValidationError.message("plan must be monthly, annual, lifetime, or one_time.")
        }
        let scheduleID: UUID?
        if let rawSched = try optString(args, "schedule_id") {
            scheduleID = try EntityResolver.resolveSchedule(rawSched, in: state).id
        } else if let ownerID = payment.accountID {
            let matchingSubs = state.subscriptions.filter { $0.accountID == ownerID && !$0.isPaused(at: now) }
            scheduleID = matchingSubs.count == 1 ? matchingSubs[0].id : nil
        } else {
            scheduleID = nil
        }
        let startedAt = try optDate(args, "started_at") ?? payment.paidAt
        return .linkMCPPurchase(server: server, name: name, plan: plan, startedAt: startedAt, paymentID: paymentID, scheduleID: scheduleID)
    }

    private static func parsePaymentAction(act: String, args: [String: Any], state: PersistentState, now: Date) throws -> AgentProposal.Action {
        switch act {
        case "record":
            let accountID = try resolveOptAccountID(args, state: state)
            let desc = try reqString(args, "description").trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = try parseKind(try reqString(args, "kind"))
            let amount = try reqDecimal(args, "amount")
            let currency = try reqString(args, "currency").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let paidAt = try optDate(args, "paid_at") ?? Calendar.current.startOfDay(for: now)
            let ref = try optString(args, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .recordPayment(accountID: accountID, description: desc, kind: kind, money: Money(amount, currency), paidAt: paidAt, reference: ref)

        case "edit":
            let payID = try reqUUID(args, "payment_id")
            let accountID = try resolveOptAccountID(args, state: state)
            let clearAcct = try optBool(args, "clear_account")
            let desc = try optString(args, "description")?.trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = try optString(args, "kind").map(parseKind)
            var money: Money?
            if args["amount"] != nil && !(args["amount"] is NSNull) {
                let amt = try reqDecimal(args, "amount")
                let fallbackCur = state.payments.first(where: { $0.id == payID })?.money.currency ?? ""
                let cur = (try optString(args, "currency")?.uppercased()) ?? fallbackCur
                guard Money.validCurrency(cur) else { throw ValidationError.message("Provide a valid ISO currency code.") }
                money = Money(amt, cur)
            } else if try optString(args, "currency") != nil {
                throw ValidationError.message("Provide amount alongside currency when editing payment money.")
            }
            let paidAt = try optDate(args, "paid_at")
            let ref = try optString(args, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .editPayment(paymentID: payID, accountID: accountID, clearAccount: clearAcct, description: desc, kind: kind, money: money, paidAt: paidAt, reference: ref)

        case "confirm":
            let payID = try reqUUID(args, "payment_id")
            var verified: Money?
            if args["amount"] != nil && !(args["amount"] is NSNull) {
                let amt = try reqDecimal(args, "amount")
                let fallbackCur = state.payments.first(where: { $0.id == payID })?.money.currency ?? ""
                let cur = (try optString(args, "currency")?.uppercased()) ?? fallbackCur
                guard Money.validCurrency(cur) else { throw ValidationError.message("Provide a valid ISO currency code.") }
                verified = Money(amt, cur)
            } else if try optString(args, "currency") != nil {
                throw ValidationError.message("Provide amount alongside currency when confirming a payment.")
            }
            return .confirmPayment(paymentID: payID, verifiedAmount: verified)

        case "supersede":
            let targetID = try reqUUID(args, "payment_id")
            let accountID = try resolveOptAccountID(args, state: state)
            let desc = try reqString(args, "description").trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = try parseKind(try reqString(args, "kind"))
            let amount = try reqDecimal(args, "amount")
            let currency = try reqString(args, "currency").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let paidAt = try optDate(args, "paid_at") ?? Calendar.current.startOfDay(for: now)
            let ref = try optString(args, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .supersedePayment(targetPaymentID: targetID, accountID: accountID, description: desc, kind: kind, money: Money(amount, currency), paidAt: paidAt, reference: ref)

        case "void":
            let payID = try reqUUID(args, "payment_id")
            let reason = try optString(args, "reason")?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .voidPayment(paymentID: payID, reason: reason)

        case "restore":
            let payID = try reqUUID(args, "payment_id")
            return .restorePayment(paymentID: payID)

        default:
            throw ValidationError.message("action must be record, edit, confirm, supersede, void, or restore.")
        }
    }

    private static func parseSubscriptionAction(act: String, args: [String: Any], idempotencyKey: String, opIndex: Int, state: PersistentState, now: Date) throws -> AgentProposal.Action {
        switch act {
        case "upsert":
            let scheduleID = try resolveOptScheduleID(args, state: state)
            let accountID = try resolveOptAccountID(args, state: state)
            let clearAcct = try optBool(args, "clear_account")
            let subName = try reqString(args, "name").trimmingCharacters(in: .whitespacesAndNewlines)
            let amount = try reqDecimal(args, "amount")
            let currency = try reqString(args, "currency").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let cadence = try parseCadence(try reqString(args, "cadence"))
            let nextRenewal = try reqDate(args, "next_renewal")
            let existingAuto = scheduleID.flatMap { sid in state.subscriptions.first { $0.id == sid }?.recordsAutomatically }
            let autoRecord = try optBool(args, "auto_record") ?? existingAuto ?? false
            let paidAt = try optDate(args, "paid_at")
            let ref = try optString(args, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let status: SubscriptionStatus? = try optString(args, "status").map { raw in
                switch raw.lowercased() {
                case "active": return .active
                case "paused": return .paused
                default: throw ValidationError.message("status must be active or paused.")
                }
            }
            let fixedNewID: UUID? = scheduleID == nil
                ? deterministicUUID(seed: "unifai:create_sub:\(idempotencyKey.lowercased()):\(opIndex):\(subName.lowercased())")
                : nil
            return .upsertSubscription(scheduleID: scheduleID, accountID: accountID, clearAccount: clearAcct, name: subName,
                                       price: Money(amount, currency), cadence: cadence, nextRenewal: nextRenewal,
                                       autoRecord: autoRecord, paidAt: paidAt, reference: ref, status: status, newScheduleID: fixedNewID)

        case "plan_change":
            guard let scheduleID = try resolveOptScheduleID(args, state: state) else {
                throw ValidationError.message("schedule_id is required for plan_change. Read scheduleID from get_workspace or get_renewals.")
            }
            let existing = state.subscriptions.first { $0.id == scheduleID }
            let newName = (try optString(args, "name")?.trimmingCharacters(in: .whitespacesAndNewlines)) ?? existing?.name ?? ""
            let amount = try reqDecimal(args, "amount")
            let currency = (try optString(args, "currency")?.uppercased()) ?? existing?.price.currency ?? ""
            guard Money.validCurrency(currency) else { throw ValidationError.message("currency must be a valid ISO code.") }
            let cadence = try optString(args, "cadence").map(parseCadence) ?? existing?.cadence ?? .monthly
            let nextRenewal = try reqDate(args, "next_renewal")
            let autoRecord = try optBool(args, "auto_record")
            var charge: Money?
            if args["charge_amount"] != nil && !(args["charge_amount"] is NSNull) {
                let cAmt = try reqDecimal(args, "charge_amount")
                let cCur = (try optString(args, "charge_currency")?.uppercased()) ?? currency
                guard Money.validCurrency(cCur) else { throw ValidationError.message("charge_currency must be a valid ISO code.") }
                charge = Money(cAmt, cCur)
            } else if try optString(args, "charge_currency") != nil {
                throw ValidationError.message("Provide charge_amount alongside charge_currency.")
            }
            var proration: Money?
            if args["proration_credit"] != nil && !(args["proration_credit"] is NSNull) {
                let pAmt = try reqDecimal(args, "proration_credit")
                let pCur = (try optString(args, "proration_currency")?.uppercased()) ?? currency
                guard Money.validCurrency(pCur) else { throw ValidationError.message("proration_currency must be a valid ISO code.") }
                proration = Money(pAmt, pCur)
            } else if try optString(args, "proration_currency") != nil {
                throw ValidationError.message("Provide proration_credit alongside proration_currency.")
            }
            let effectiveDate = try (optDate(args, "effective_date") ?? optDate(args, "paid_at")) ?? Calendar.current.startOfDay(for: now)
            let ref = try optString(args, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let notes = try optString(args, "notes")?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .planChange(scheduleID: scheduleID, newName: newName, newPrice: Money(amount, currency), newCadence: cadence,
                               nextRenewal: nextRenewal, autoRecord: autoRecord, chargeAmount: charge, prorationCredit: proration,
                               effectiveDate: effectiveDate, reference: ref, notes: notes)

        case "renewal_action":
            guard let scheduleID = try resolveOptScheduleID(args, state: state) else {
                throw ValidationError.message("schedule_id is required for renewal_action.")
            }
            let decisionRaw = try reqString(args, "decision")
            guard let decision = AgentProposal.RenewalDecision(rawValue: decisionRaw) else {
                throw ValidationError.message("decision must be mark_paid, advance_already_paid, snooze, cancel_or_pause, resume, or confirm_all_auto.")
            }
            var money: Money?
            if args["amount"] != nil && !(args["amount"] is NSNull) {
                let amt = try reqDecimal(args, "amount")
                let schedCur = state.subscriptions.first(where: { $0.id == scheduleID })?.price.currency
                let cur = (try optString(args, "currency")?.uppercased()) ?? schedCur ?? ""
                guard Money.validCurrency(cur) else { throw ValidationError.message("Provide a valid ISO currency code.") }
                money = Money(amt, cur)
            } else if try optString(args, "currency") != nil {
                throw ValidationError.message("Provide amount alongside currency.")
            }
            let paidAt = try optDate(args, "paid_at")
            let ref = try optString(args, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let updateFuture = try optBool(args, "update_future_price") ?? false
            let snoozeDays = try optInt(args, "snooze_days", range: 1...90)
            let endsOn = try optDate(args, "ends_on")
            let removeAuto = try optBool(args, "remove_unconfirmed_auto") ?? false
            let resumeNext = try optDate(args, "next_renewal")
            return .renewalAction(scheduleID: scheduleID, decision: decision, amount: money, paidAt: paidAt, reference: ref,
                                  updateFuturePrice: updateFuture, snoozeDays: snoozeDays, endsOn: endsOn,
                                  removeUnconfirmedAuto: removeAuto, resumeNextRenewal: resumeNext)

        case "remove":
            guard let scheduleID = try resolveOptScheduleID(args, state: state) else {
                throw ValidationError.message("schedule_id is required for remove.")
            }
            return .removeSubscription(scheduleID: scheduleID)

        default:
            throw ValidationError.message("action must be upsert, plan_change, renewal_action, or remove.")
        }
    }

    private static func parseAccountAction(act: String, args: [String: Any], idempotencyKey: String, opIndex: Int, state: PersistentState, now: Date) throws -> AgentProposal.Action {
        switch act {
        case "wire":
            guard let accountID = try resolveOptAccountID(args, state: state) else {
                throw ValidationError.message("account or account_id is required for wire.")
            }
            return .updateAccountWiring(
                accountID: accountID,
                label: try optString(args, "label"),
                loginIdentity: try optString(args, "login_identity"),
                loginMethod: try optString(args, "login_method"),
                billingPlatform: try optString(args, "billing_platform"),
                billingIdentity: try optString(args, "billing_identity"),
                tags: try optStringArray(args, "tags"),
                notes: try optString(args, "notes"),
                clearFields: try optStringArray(args, "clear_fields")
            )

        case "create":
            let rawIntID = try reqString(args, "integration_id").trimmingCharacters(in: .whitespacesAndNewlines)
            let integrationID = EntityResolver.resolveIntegrationID(rawIntID) ?? rawIntID
            let cleanLabel = try reqString(args, "label").trimmingCharacters(in: .whitespacesAndNewlines)
            var planPayload: AgentProposal.InitialPlanPayload?
            if let planObj = args["initial_plan"] as? [String: Any] {
                let allowedPlanKeys: Set<String> = ["name", "amount", "currency", "cadence", "next_renewal", "auto_record", "paid_at", "reference"]
                let extraPlan = Set(planObj.keys).subtracting(allowedPlanKeys)
                guard extraPlan.isEmpty else {
                    throw ValidationError.message("Unknown key(s) in initial_plan: \(extraPlan.sorted().joined(separator: ", ")).")
                }
                let pName = try reqString(planObj, "name").trimmingCharacters(in: .whitespacesAndNewlines)
                let pAmt = try reqDecimal(planObj, "amount")
                let pCur = try reqString(planObj, "currency").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let pCad = try parseCadence(try reqString(planObj, "cadence"))
                let pNext = try reqDate(planObj, "next_renewal")
                let pAuto = try optBool(planObj, "auto_record") ?? false
                let pPaid = try optDate(planObj, "paid_at")
                let pRef = try optString(planObj, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                planPayload = .init(name: pName, price: Money(pAmt, pCur), cadence: pCad, nextRenewal: pNext, autoRecord: pAuto, paidAt: pPaid, reference: pRef)
            } else if args["initial_plan"] != nil && !(args["initial_plan"] is NSNull) {
                throw ValidationError.message("initial_plan must be an object.")
            }
            let fixedID = deterministicUUID(seed: "unifai:create_wallet:\(idempotencyKey.lowercased()):\(opIndex):\(integrationID.lowercased()):\(cleanLabel.lowercased())")
            return .createManualWallet(
                integrationID: integrationID, label: cleanLabel,
                loginIdentity: try optString(args, "login_identity"),
                loginMethod: try optString(args, "login_method"),
                billingPlatform: try optString(args, "billing_platform"),
                billingIdentity: try optString(args, "billing_identity"),
                tags: try optStringArray(args, "tags"),
                notes: try optString(args, "notes"),
                initialPlan: planPayload,
                accountID: fixedID
            )

        case "switch_to_manual":
            guard let accountID = try resolveOptAccountID(args, state: state) else {
                throw ValidationError.message("account or account_id is required for switch_to_manual.")
            }
            return .switchAccountToManual(accountID: accountID)

        case "remove":
            guard let accountID = try resolveOptAccountID(args, state: state) else {
                throw ValidationError.message("account or account_id is required for remove.")
            }
            return .removeAccount(accountID: accountID)

        case "set_low_balance_alert":
            guard let accountID = try resolveOptAccountID(args, state: state) else {
                throw ValidationError.message("account or account_id is required for set_low_balance_alert.")
            }
            let threshold = try optNonNegativeDecimal(args, "low_balance_alert")
            return .setLowBalanceAlert(accountID: accountID, threshold: threshold)

        default:
            throw ValidationError.message("action must be wire, create, switch_to_manual, remove, or set_low_balance_alert.")
        }
    }

    private static func parseReceiptBatchAction(args: [String: Any]) throws -> AgentProposal.Action {
        let csv = try reqString(args, "csv")
        guard csv.utf8.count <= ProposalOutbox.maxProposalBytes - 4096 else {
            throw ValidationError.message("CSV batch is too large for a single proposal.")
        }
        let allowCreate = try optBool(args, "allow_create_wallet") ?? false
        let supersedeRaw = try optStringArray(args, "supersede_payment_ids")
        let supersedeIDs: [UUID]? = try supersedeRaw?.map { raw in
            guard let id = UUID(uuidString: raw) else {
                throw ValidationError.message("supersede_payment_ids entry “\(raw)” is not a valid UUID.")
            }
            return id
        }
        return .importReceiptBatch(csv: csv, allowCreateWallet: allowCreate, supersedePaymentIDs: supersedeIDs)
    }

    private static func parseCreditGrantAction(act: String, args: [String: Any], state: PersistentState, now: Date) throws -> AgentProposal.Action {
        switch act {
        case "record":
            let accountID = try resolveOptAccountID(args, state: state)
            let desc = try reqString(args, "description").trimmingCharacters(in: .whitespacesAndNewlines)
            let amount = try reqDecimal(args, "amount")
            let currency = try reqString(args, "currency").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let grantedAt = try optDate(args, "granted_at") ?? Calendar.current.startOfDay(for: now)
            let expiresAt = try optDate(args, "expires_at")
            let source = try optString(args, "source")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Promo / Voucher"
            let ref = try optString(args, "reference")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let notes = try optString(args, "notes")?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .recordCreditGrant(accountID: accountID, description: desc, money: Money(amount, currency),
                                      grantedAt: grantedAt, expiresAt: expiresAt, source: source.isEmpty ? "Promo / Voucher" : source,
                                      reference: ref, notes: notes)
        case "void":
            let grantID = try reqUUID(args, "grant_id")
            return .voidCreditGrant(grantID: grantID)
        default:
            throw ValidationError.message("action must be record or void.")
        }
    }

    private static func parseSettingsAction(args: [String: Any]) throws -> AgentProposal.Action {
        var payload = AgentProposal.SettingsPayload()
        payload.displayCurrency = try optString(args, "display_currency")
        payload.clearDisplayCurrency = try optBool(args, "clear_display_currency")
        if args["monthly_budget_amount"] != nil && !(args["monthly_budget_amount"] is NSNull) {
            let amt = try reqDecimal(args, "monthly_budget_amount")
            let cur = try reqString(args, "monthly_budget_currency").uppercased()
            payload.monthlyBudget = Money(amt, cur)
        } else if try optString(args, "monthly_budget_currency") != nil {
            throw ValidationError.message("Provide monthly_budget_amount alongside monthly_budget_currency.")
        }
        payload.clearMonthlyBudget = try optBool(args, "clear_monthly_budget")
        payload.budgetMonth = try optString(args, "budget_month")
        if args["budget_month_amount"] != nil && !(args["budget_month_amount"] is NSNull) {
            let amt = try reqDecimal(args, "budget_month_amount")
            let cur = try reqString(args, "budget_month_currency").uppercased()
            payload.budgetMonthAmount = Money(amt, cur)
        } else if try optString(args, "budget_month_currency") != nil {
            throw ValidationError.message("Provide budget_month_amount alongside budget_month_currency.")
        }
        payload.clearBudgetMonth = try optBool(args, "clear_budget_month")
        payload.coverageStart = try optDate(args, "coverage_start")
        payload.coverageComplete = try optBool(args, "coverage_complete")
        payload.markMonthReviewed = try optString(args, "mark_month_reviewed")
        payload.autoRefresh = try optBool(args, "auto_refresh")
        payload.mcpTracking = try optBool(args, "mcp_tracking")
        payload.newsFeeds = try optBool(args, "news_feeds")
        payload.newModels = try optBool(args, "new_models")
        payload.addCustomTag = try optString(args, "add_custom_tag")
        payload.removeCustomTag = try optString(args, "remove_custom_tag")
        payload.addRepository = try optString(args, "add_repository")
        payload.includePrereleases = try optBool(args, "include_prereleases")
        payload.removeRepositorySlug = try optString(args, "remove_repository")
        payload.xHandles = try optStringArray(args, "x_handles")
        payload.dismissSuggestionID = try optString(args, "dismiss_suggestion_id")
        if let modeRaw = try optString(args, "auto_apply_mode") {
            guard let mode = AgentAutoApplyMode(rawValue: modeRaw) else {
                throw ValidationError.message("auto_apply_mode must be supervised, metadata_only, or autopilot.")
            }
            payload.autoApplyMode = mode
        }
        if args["auto_apply_cap_amount"] != nil && !(args["auto_apply_cap_amount"] is NSNull) {
            let amt = try reqDecimal(args, "auto_apply_cap_amount")
            let cur = try reqString(args, "auto_apply_cap_currency").uppercased()
            payload.autoApplyCap = Money(amt, cur)
        } else if try optString(args, "auto_apply_cap_currency") != nil {
            throw ValidationError.message("Provide auto_apply_cap_amount alongside auto_apply_cap_currency.")
        }
        return .updateSettings(payload)
    }

    // MARK: - Strict Primitives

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
        let dec = parseDecimalRaw(raw)
        guard let value = dec, value > 0 else {
            throw ValidationError.message("\(key) must be a positive number.")
        }
        return value
    }
    private static func optNonNegativeDecimal(_ args: [String: Any], _ key: String) throws -> Decimal? {
        guard let raw = args[key], !(raw is NSNull) else { return nil }
        guard let value = parseDecimalRaw(raw), value >= 0 else {
            throw ValidationError.message("\(key) must be a number >= 0.")
        }
        return value
    }
    private static func parseDecimalRaw(_ raw: Any) -> Decimal? {
        if let number = raw as? NSNumber, String(cString: number.objCType) != "c", number.doubleValue.isFinite {
            return Decimal(string: number.stringValue)
        } else if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.range(of: #"^\d+(?:\.\d+)?$"#, options: .regularExpression) != nil else {
                return nil
            }
            return Decimal(string: trimmed)
        }
        return nil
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
        case "top_up", "topup", "top-up", "credit top-up", "credit_top_up": return .topUp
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
