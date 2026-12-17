import Foundation

/// Rich, strictly validated read-only agent queries over saved state + append-only proposal outbox.
/// Zero AppStore, zero Keychain, zero network, zero disk writes.
public enum AgentTools {
    private static let accountRefParam: [String: Any] = [
        "type": "string",
        "description": "Account UUID or canonical handle from get_workspace (e.g. \"x-api:personal\" or unique provider id \"x-api\"). Fails closed on ambiguity."
    ]
    private static let limitParam: [String: Any] = [
        "type": "integer", "minimum": 1, "maximum": 200,
        "description": "Rows to return, default 100. Totals cover all matching rows."
    ]

    /// Lean 11-tool read surface advertised by `unifai-mcp` v0.5.0.
    public static var definitions: [[String: Any]] {
        [
            definition(
                "get_workspace",
                "Workspace briefing (start here)",
                "Start here. Compact turn-1 snapshot: ledger_state_hash, auto_apply_mode, all wallets with UUID + canonical handle + live balances/plan + wiring, ALL subscription schedules (active, cancelling, and paused) WITH schedule_id, non-cash credit grants/vouchers, pending proposals with conflict flags, urgent renewal check-ins, unconfirmed counts, paid totals, budget, and data health.",
                [
                    "provider": ["type": "string", "description": "Optional filter matched against provider id/name, handle, label, login or tags."]
                ]
            ),
            definition(
                "get_spending_breakdown",
                "Explain spending & cash totals",
                "Explains dashboard cash arithmetic with original and converted amounts, exchange-rate notes, confirmed/estimated/automatic payments, accruing usage, per-account/category/billing-rail subtotals, schedule links, and separate non-cash credit grants. Defaults to this calendar month in display currency.",
                [
                    "period": ["type": "string", "enum": ["month", "all"], "default": "month"],
                    "since": ["type": "string", "description": "Inclusive YYYY-MM-DD or ISO timestamp; overrides period start."],
                    "through": ["type": "string", "description": "Inclusive date or timestamp. A date includes the whole local day."],
                    "currency": ["type": "string", "description": "ISO display currency; defaults to user preference, then USD."],
                    "account": accountRefParam,
                    "account_id": accountRefParam,
                    "tag": ["type": "string", "description": "Optional stack tag filter matched against wallet tags (e.g. \"AI Brain\", \"Model API\", \"Cloud & Infra\", \"Work\", \"Personal\")."],
                    "billing_platform": ["type": "string", "description": "Optional billing rail filter (e.g. \"Direct / Stripe\", \"Apple App Store\", \"Employer / Org\", or \"unwired\")."],
                    "include_accruing": ["type": "boolean", "default": true],
                    "include_voided": ["type": "boolean", "default": false, "description": "When true, also returns voided/superseded entries separately (never added to totals)."],
                    "limit": limitParam,
                    "offset": ["type": "integer", "minimum": 0, "maximum": 100000]
                ]
            ),
            definition(
                "get_account_details",
                "Inspect one AI or cloud wallet",
                "Returns one wallet's saved reading, coverage, freshness, payment totals, recent payments (with schedule_id and verification_state), all linked schedules (with schedule_id), non-cash credit grants, and cloud resource/meter/daily costs.",
                [
                    "account": accountRefParam,
                    "account_id": accountRefParam,
                    "limit": limitParam
                ]
            ),
            definition(
                "get_payment",
                "Inspect a payment & evidence",
                "Returns an exact payment (including voided/superseded entries), its confirmation/verification state, schedule_id, change_group_id, supersede provenance, and retained top-up detection evidence.",
                [
                    "payment_id": ["type": "string", "description": "Exact payment UUID from get_spending_breakdown, get_monthly_close, or get_account_details."]
                ],
                required: ["payment_id"]
            ),
            definition(
                "get_renewals",
                "Subscriptions, outlook & check-ins",
                "Inspect recurring subscriptions. Always returns schedule_id, account_id, account_handle, status (active/cancelling/paused), auto_record, and ends_on. Use view=\"all\" (default) for every schedule, view=\"outlook\" for projected future charges over within_days, or view=\"checkins\" for due/overdue/zombie/unexpected renewal check-ins.",
                [
                    "view": ["type": "string", "enum": ["all", "outlook", "checkins"], "default": "all"],
                    "within_days": ["type": "integer", "minimum": 0, "maximum": 366, "description": "Optional window filter (active schedules due within N days; default 30 for outlook)."],
                    "include_paused": ["type": "boolean", "default": true, "description": "For view=\"all\" without within_days, includes paused/cancelled schedules (default true)."],
                    "urgent_only": ["type": "boolean", "default": false, "description": "For view=\"checkins\", excludes single recent Auto entries."],
                    "currency": ["type": "string", "description": "ISO currency for view=\"outlook\" converted totals."],
                    "account": accountRefParam,
                    "account_id": accountRefParam
                ]
            ),
            definition(
                "get_monthly_close",
                "Monthly review, unconfirmed & statements",
                "Close-the-books cockpit: monthly breakdown, spend by login, unconfirmed/lower-bound estimates needing receipts, detected recurring plan suggestions, receipt-search prompt, and optional CSV statement export.",
                [
                    "month": ["type": "string", "description": "Calendar month YYYY-MM (defaults to current month)."],
                    "account": accountRefParam,
                    "account_id": accountRefParam,
                    "include_csv": ["type": "boolean", "default": false, "description": "When true, includes the monthly statement CSV text."],
                    "limit": limitParam,
                    "offset": ["type": "integer", "minimum": 0, "maximum": 100000]
                ]
            ),
            definition(
                "get_headroom",
                "Where there is capacity now",
                "Ranks saved wallet capacity: plan allowances, prepaid credit, then pay-as-you-go. Stale or failed readings are never treated as usable.",
                [:]
            ),
            definition(
                "get_timeline",
                "What changed recently",
                "Recent events newest first: limits reached, early/scheduled resets, free resets, cost spikes, recorded/confirmed/voided ledger provenance, provider incidents, releases, news, and X posts.",
                [
                    "kinds": ["type": "array", "items": ["type": "string", "enum": TimelineKind.allCases.map { $0.rawValue.lowercased() }]],
                    "since": ["type": "string", "description": "Optional YYYY-MM-DD or ISO timestamp."],
                    "account": accountRefParam,
                    "account_id": accountRefParam,
                    "limit": ["type": "integer", "minimum": 0, "maximum": 200, "description": "Maximum events, default 30."]
                ]
            ),
            definition(
                "get_mcp_activity",
                "Observed local MCP usage & purchases",
                "Returns saved metadata-only MCP usage summaries from local Claude Code / Codex logs and explicitly linked purchases.",
                [:]
            ),
            definition(
                "list_catalogue",
                "Supported services, aliases, rails & tags",
                "Lists every catalogue provider/service with exact integration_id, name, category, billing_model, status, aliases, billing rails, and stack tags. Call before creating a new manual wallet or importing unfamiliar services.",
                [
                    "query": ["type": "string", "description": "Optional substring filter on id, name, alias, or capabilities."],
                    "category": ["type": "string", "enum": ["providers", "subscriptions", "cloud", "development", "discovery"]]
                ]
            ),
            definition(
                "list_proposals",
                "Inspect pending & recent proposals",
                "Lists pending Change Sets/proposals in the outbox (with live validation, net cash delta, and inter-proposal conflict flags) plus recent approved/rejected/withdrawn history. Use to verify what is queued or find proposal_id to withdraw/supersede.",
                [
                    "include_history": ["type": "boolean", "default": true],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 100, "default": 20]
                ]
            )
        ]
    }

    /// Legacy read-only tool names still accepted by `AgentTools.call` for backward compatibility with internal tests.
    private static let legacyDefinitions: [[String: Any]] = [
        definition("get_overview", "AI spending overview", "Legacy overview report.", [:]),
        definition("get_balances", "Account balances", "Legacy balances report.", ["provider": ["type": "string"]]),
        definition("get_spending", "Money paid", "Legacy spending report.", [
            "since": ["type": "string"],
            "limit": ["type": "integer", "minimum": 0, "maximum": 200]
        ]),
        definition("get_unconfirmed_payments", "Payments needing confirmation", "Legacy unconfirmed list.", [
            "account": accountRefParam, "account_id": accountRefParam,
            "limit": limitParam, "offset": ["type": "integer", "minimum": 0, "maximum": 100000]
        ]),
        definition("get_renewal_outlook", "Expected upcoming charges", "Legacy outlook report.", [
            "within_days": ["type": "integer", "minimum": 1, "maximum": 366, "default": 30],
            "currency": ["type": "string"], "account": accountRefParam, "account_id": accountRefParam
        ]),
        definition("get_renewal_checkins", "Renewals waiting for human check-in", "Legacy check-in report.", [
            "urgent_only": ["type": "boolean", "default": false],
            "account": accountRefParam, "account_id": accountRefParam
        ]),
        definition("get_account_graph", "Account topology", "Legacy account graph.", [:]),
        definition("get_data_health", "Data health", "Legacy data health.", [:])
    ]

    private static func definition(_ name: String, _ title: String, _ description: String, _ properties: [String: Any],
                                   required: [String] = []) -> [String: Any] {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false],
            "annotations": ["readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false]
        ]
    }

    // MARK: - Output Models

    public struct PaymentDetail: Codable {
        public var id: UUID
        public var accountID: UUID?
        public var accountHandle: String?
        public var account: String?
        public var scheduleID: UUID?
        public var description: String
        public var kind: String
        public var money: Money
        public var signedAmount: String
        public var status: String
        public var verificationState: String
        public var needsReceiptVerification: Bool?
        public var paidAt: Date
        public var createdAt: Date
        public var confirmedAt: Date?
        public var reference: String?
        public var sourceReference: String?
        public var detection: TopUpEvidence?
        public var voidedAt: Date?
        public var voidReason: String?
        public var supersededByPaymentID: UUID?
        public var supersedesPaymentID: UUID?
        public var changeGroupID: UUID?

        public init(_ record: PaymentRecord, state: PersistentState) {
            id = record.id; accountID = record.accountID
            accountHandle = record.accountID.flatMap { aid in state.accounts.first { $0.id == aid }?.canonicalHandle }
            account = AgentReport.accountName(state, record.accountID)
            scheduleID = record.effectiveScheduleID
            description = record.description; kind = record.kind.rawValue; money = record.money
            signedAmount = "\(record.kind == .refund ? -record.money.amount : record.money.amount)"
            let unresolvedLB = record.isUnresolvedLowerBoundDetection && record.verificationState != .userVerifiedAmount
            status = record.isVoided ? "voided" : (record.estimated == true || unresolvedLB) ? "estimate" : record.scheduleID != nil ? "automatic" : "confirmed"
            verificationState = record.effectiveVerificationState.rawValue
            needsReceiptVerification = record.isUnresolvedLowerBoundDetection ? true : nil
            paidAt = record.paidAt; createdAt = record.createdAt; confirmedAt = record.confirmedAt
            reference = record.reference.isEmpty ? nil : record.reference; detection = record.detection
            sourceReference = record.sourceReference
            voidedAt = record.voidedAt; voidReason = record.voidReason
            supersededByPaymentID = record.supersededByPaymentID; supersedesPaymentID = record.supersedesPaymentID
            changeGroupID = record.changeGroupID
        }
    }

    public struct CreditGrantDetail: Codable {
        public var id: UUID
        public var accountID: UUID?
        public var accountHandle: String?
        public var account: String?
        public var description: String
        public var money: Money
        public var grantedAt: Date
        public var expiresAt: Date?
        public var source: String
        public var reference: String?
        public var notes: String?
        public var voidedAt: Date?
        public init(_ grant: CreditGrant, state: PersistentState) {
            id = grant.id; accountID = grant.accountID
            accountHandle = grant.accountID.flatMap { aid in state.accounts.first { $0.id == aid }?.canonicalHandle }
            account = AgentReport.accountName(state, grant.accountID)
            description = grant.description; money = grant.money; grantedAt = grant.grantedAt
            expiresAt = grant.expiresAt; source = grant.source
            reference = grant.reference.isEmpty ? nil : grant.reference
            notes = grant.notes; voidedAt = grant.voidedAt
        }
    }

    public struct BreakdownPage: Codable {
        public var breakdown: SpendingBreakdown
        public var totalEntries: Int
        public var offset: Int
        public var hasMore: Bool
        public var creditGrantsByCurrency: [Money]
        public var voidedPayments: [PaymentDetail]?
    }

    public struct Review: Codable {
        public var generatedAt: Date
        public var totalEntries: Int
        public var offset: Int
        public var hasMore: Bool
        public var totalsByCurrency: [Money]
        public var payments: [PaymentDetail]
        public var receiptRequest: String
    }

    public struct AccountDetail: Codable {
        public var balance: AgentReport.Balance
        public var snapshot: BalanceSnapshot?
        public var lastAttempt: Date?
        public var paymentsByCurrency: [Money]
        public var paymentCount: Int
        public var recentPayments: [PaymentDetail]
        public var renewals: [AgentReport.Renewal]
        public var creditGrants: [CreditGrantDetail]
        public var creditGrantsByCurrency: [Money]
    }

    public struct ExpectedCharge: Codable {
        public var scheduleID: UUID
        public var accountID: UUID?
        public var name: String
        public var date: Date
        public var price: Money
    }

    public struct Outlook: Codable {
        public var generatedAt: Date
        public var through: Date
        public var charges: [ExpectedCharge]
        public var overdue: [ExpectedCharge]
        public var totalsByCurrency: [Money]
        public var convertedTotal: Money
        public var conversionComplete: Bool
        public var note: String
    }

    public struct AccountHealth: Codable {
        public var accountID: UUID
        public var handle: String
        public var name: String
        public var status: String
        public var observedAt: Date?
        public var ageSeconds: Int?
        public var lastError: String?
        public var coverage: String?
    }

    public struct Health: Codable {
        public var generatedAt: Date
        public var accounts: [AccountHealth]
        public var paymentCount: Int
        public var unconfirmedCount: Int
        public var lowerBoundEstimateCount: Int
        public var voidedCount: Int
        public var creditGrantCount: Int
        public var historyConfirmedComplete: Bool
        public var historyCoverage: String
        public var exchangeRatesFetchedAt: Date?
        public var budget: AgentReport.Budget?
    }

    public struct CheckInEntry: Codable {
        public var id: String
        public var scheduleID: UUID
        public var accountID: UUID?
        public var account: String?
        public var name: String
        public var kind: String
        public var isUrgent: Bool
        public var daysOverdue: Int
        public var price: Money
        public var nextRenewal: Date
        public var nextRenewalIfAdvanced: Date
        public var matchedPaymentID: UUID?
        public var matchedPaymentAmount: Money?
        public var matchedPaymentDate: Date?
        public var unconfirmedAutoCount: Int
        public var usageNote: String?
        public var usageIsZero: Bool
        public var billingHint: String?
    }

    public struct RenewalCheckInReport: Codable {
        public var generatedAt: Date
        public var urgentCount: Int
        public var totalCount: Int
        public var items: [CheckInEntry]
        public var note: String
    }

    public struct WiredAccount: Codable {
        public var accountID: UUID
        public var handle: String
        public var integrationID: String
        public var providerName: String
        public var label: String
        public var mode: String
        public var loginIdentity: String?
        public var loginMethod: String?
        public var billingPlatform: String?
        public var billingIdentity: String?
        public var isSplitBilling: Bool
        public var tags: [String]
        public var tagsAreAuto: Bool
        public var notes: String?
        public var primaryValue: String
    }

    public struct UnwiredAccount: Codable {
        public var accountID: UUID
        public var handle: String
        public var integrationID: String
        public var providerName: String
        public var label: String
        public var missing: [String]
    }

    public struct AccountGraphReport: Codable {
        public var generatedAt: Date
        public var totalAccounts: Int
        public var identityCount: Int
        public var billingRailCount: Int
        public var splitBillingCount: Int
        public var explicitlyTaggedCount: Int
        public var unwiredCount: Int
        public var accounts: [WiredAccount]
        public var unwiredAccounts: [UnwiredAccount]
        public var availableTags: [String]
        public var availableBillingRails: [String]
    }

    public struct ProposalSummaryItem: Codable {
        public var proposalID: UUID
        public var idempotencyKey: String
        public var sourceAgent: String
        public var status: String
        public var createdAt: Date
        public var resolvedAt: Date?
        public var reason: String?
        public var headline: String
        public var isValid: Bool
        public var isZeroCash: Bool
        public var netCashDelta: [Money]
        public var diffChips: [String]
        public var checks: [AgentProposalTools.QueueResponse.CheckOutput]
        public var conflicts: [String]
        public var baseLedgerHash: String?
        public var supersedesProposalID: UUID?
    }

    public struct ProposalListReport: Codable {
        public var generatedAt: Date
        public var ledgerStateHash: String
        public var pendingCount: Int
        public var conflictingCount: Int
        public var pending: [ProposalSummaryItem]
        public var history: [ProposalSummaryItem]
    }

    public struct WorkspaceReport: Codable {
        public var generatedAt: Date
        public var ledgerStateHash: String
        public var displayCurrency: String?
        public var autoApplyMode: String
        public var autoApplyCap: Money
        public var wallets: [AgentReport.Balance]
        public var subscriptions: [AgentReport.Renewal]
        public var creditGrants: [CreditGrantDetail]
        public var creditGrantsByCurrency: [Money]
        public var paidTotals: [AgentReport.Amount]
        public var paidTotalConverted: AgentReport.Amount?
        public var accruingThisMonth: [AgentReport.Accrual]
        public var budget: AgentReport.Budget?
        public var pendingProposalCount: Int
        public var pendingProposals: [ProposalSummaryItem]
        public var urgentCheckIns: [CheckInEntry]
        public var unconfirmedPaymentCount: Int
        public var lowerBoundEstimateCount: Int
        public var unwiredAccounts: [UnwiredAccount]
        public var accountsNeedingAttention: [String]
        public var historyCoverage: String
        public var watchedRepositories: [String]
        public var xHandles: [String]
        public var note: String
    }

    public struct CatalogueItem: Codable {
        public var integrationID: String
        public var name: String
        public var category: String
        public var billingModel: String
        public var status: String
        public var aliases: [String]
        public var limitation: String
    }

    public struct CatalogueReport: Codable {
        public var total: Int
        public var items: [CatalogueItem]
        public var availableBillingRails: [String]
        public var availableTags: [String]
    }

    public struct MonthlyCloseReport: Codable {
        public var generatedAt: Date
        public var monthKey: String
        public var title: String
        public var isReviewed: Bool
        public var totalText: String
        public var budgetText: String
        public var comparisonText: String?
        public var breakdown: SpendingBreakdown
        public var byLogin: [SpendingBreakdown.Subtotal]
        public var unconfirmedTotal: Int
        public var lowerBoundEstimateCount: Int
        public var unconfirmedPayments: [PaymentDetail]
        public var renewalSuggestions: [SuggestedPlan]
        public var receiptRequest: String
        public var statementCSV: String?

        public struct SuggestedPlan: Codable {
            public var id: String
            public var accountID: UUID?
            public var name: String
            public var price: Money
            public var cadence: String
            public var nextRenewal: Date
            public var basedOn: Int
            public var estimated: Bool
        }
    }

    // MARK: - Dispatch

    public static func handles(_ name: String) -> Bool {
        definitions.contains { ($0["name"] as? String) == name }
            || legacyDefinitions.contains { ($0["name"] as? String) == name }
    }

    public static func call(_ name: String, arguments: [String: Any], state: PersistentState, rates: RateTable?,
                            dataDirectory: URL? = nil, now: Date = .now) throws -> Data {
        let allDefs = definitions + legacyDefinitions
        guard let definition = allDefs.first(where: { $0["name"] as? String == name }),
              let schema = definition["inputSchema"] as? [String: Any],
              let properties = schema["properties"] as? [String: Any] else {
            throw ValidationError.message("Unknown tool: \(name)")
        }
        let extraKeys = Set(arguments.keys).subtracting(properties.keys)
        guard extraKeys.isEmpty else {
            throw ValidationError.message("Unknown argument(s) for \(name): \(extraKeys.sorted().joined(separator: ", ")). Allowed: \(properties.keys.sorted().joined(separator: ", ")).")
        }
        for key in schema["required"] as? [String] ?? [] where arguments[key] == nil || arguments[key] is NSNull {
            throw ValidationError.message("\(key) is required.")
        }

        let encoder = AgentReport.encoder()

        func resolveOptionalAccountID() throws -> UUID? {
            if let raw = try string(arguments, "account") {
                return try EntityResolver.resolveAccount(raw, in: state).id
            }
            if let raw = try string(arguments, "account_id") {
                return try EntityResolver.resolveAccount(raw, in: state).id
            }
            return nil
        }

        let currency = try string(arguments, "currency")?.uppercased() ?? state.displayCurrency ?? "USD"
        guard Money.validCurrency(currency) else {
            throw ValidationError.message("currency must be a supported ISO currency code (e.g. USD, SGD, EUR).")
        }

        switch name {
        case "get_workspace":
            let provider = try string(arguments, "provider")
            return try encoder.encode(workspace(state, rates: rates, provider: provider, dataDirectory: dataDirectory, now: now))

        case "get_overview":
            return try encoder.encode(AgentReport.overview(state, now: now, rates: rates))

        case "get_balances":
            let provider = try string(arguments, "provider")
            return try encoder.encode(AgentReport.balances(state, provider: provider, now: now))

        case "get_spending":
            let since = try date(arguments, "since")
            let limit = try integer(arguments, "limit", default: 20, range: 0...200)
            return try encoder.encode(AgentReport.spending(state, since: since, limit: limit, rates: rates, now: now))

        case "get_headroom":
            return try encoder.encode(AgentReport.headroom(state, now: now, rates: rates))

        case "get_timeline":
            let since = try date(arguments, "since")
            let limit = try integer(arguments, "limit", default: 30, range: 0...200)
            let acctID = try resolveOptionalAccountID()
            let kinds: Set<String>?
            if let rawKinds = arguments["kinds"], !(rawKinds is NSNull) {
                guard let arr = rawKinds as? [String] else { throw ValidationError.message("kinds must be an array of strings.") }
                let valid = Set(TimelineKind.allCases.map { $0.rawValue.lowercased() })
                let lowered = arr.map { $0.lowercased() }
                let bad = lowered.filter { !valid.contains($0) }
                guard bad.isEmpty else {
                    throw ValidationError.message("Invalid timeline kind(s): \(bad.joined(separator: ", ")). Valid: \(valid.sorted().joined(separator: ", ")).")
                }
                kinds = Set(lowered)
            } else { kinds = nil }
            var scoped = state
            if let acctID {
                scoped.events = (state.events ?? []).filter { $0.accountID == acctID }
            }
            struct TimelinePage: Encodable { let count: Int; let items: [AgentReport.Event] }
            let items = AgentReport.timeline(scoped, kinds: kinds, since: since, limit: limit)
            return try encoder.encode(TimelinePage(count: items.count, items: items))

        case "get_mcp_activity":
            struct Report: Codable { let coverage: String; let scannedAt: Date?; let services: [MCPServiceSummary] }
            return try encoder.encode(Report(coverage: state.mcpScan?.coverage ?? "No local history scan recorded.", scannedAt: state.mcpScan?.date, services: state.mcpServices(now: now)))

        case "get_spending_breakdown":
            let accountID = try resolveOptionalAccountID()
            let tagFilter = try string(arguments, "tag")
            let railFilter = try string(arguments, "billing_platform")
            let limit = try integer(arguments, "limit", default: 100, range: 1...200)
            let offset = try integer(arguments, "offset", default: 0, range: 0...100000)
            let period = try string(arguments, "period") ?? "month"
            guard ["month", "all"].contains(period) else { throw ValidationError.message("period must be month or all.") }
            let since = try date(arguments, "since") ?? (period == "month" ? Calendar.current.dateInterval(of: .month, for: now)?.start : nil)
            let through = try date(arguments, "through", endOfDay: true)
            guard since == nil || since! <= min(through ?? now, now) else { throw ValidationError.message("since must not be after through or the present.") }
            var result = state.spendingBreakdown(in: currency, rates: rates, since: since, through: through,
                                                 includeAccruing: try boolean(arguments, "include_accruing", default: true),
                                                 accountID: accountID, tag: tagFilter, billingPlatform: railFilter, now: now)
            let count = result.entries.count
            result.entries = Array(result.entries.dropFirst(offset).prefix(limit))
            let end = min(through ?? now, now)
            let acctMap = Dictionary(uniqueKeysWithValues: state.accounts.map { ($0.id, $0) })
            func matchesMeta(_ aid: UUID?) -> Bool {
                if let accountID, aid != accountID { return false }
                let acct = aid.flatMap { acctMap[$0] }
                if let tf = tagFilter?.trimmingCharacters(in: .whitespacesAndNewlines), !tf.isEmpty {
                    guard let acct else { return tf.caseInsensitiveCompare("unassigned") == .orderedSame }
                    guard acct.effectiveTags.contains(where: { $0.caseInsensitiveCompare(tf) == .orderedSame }) else { return false }
                }
                if let rf = railFilter?.trimmingCharacters(in: .whitespacesAndNewlines), !rf.isEmpty {
                    let lower = rf.lowercased()
                    if lower == "unwired" || lower == "unwired rail" || lower == "none" { return acct != nil && acct?.trimmedBillingPlatform == nil }
                    if lower == "unassigned" { return acct == nil }
                    guard let rail = acct?.trimmedBillingPlatform, rail.caseInsensitiveCompare(rf) == .orderedSame else { return false }
                }
                return true
            }
            let grants = state.activeCreditGrants.filter {
                $0.grantedAt <= end && (since == nil || $0.grantedAt >= since!) && matchesMeta($0.accountID)
            }
            let includeVoided = try boolean(arguments, "include_voided", default: false)
            let voidedList: [PaymentDetail]? = includeVoided ? state.payments.filter {
                $0.isVoided && $0.paidAt <= end && (since == nil || $0.paidAt >= since!) && matchesMeta($0.accountID)
            }.sorted { $0.paidAt > $1.paidAt }.map { PaymentDetail($0, state: state) } : nil
            return try encoder.encode(BreakdownPage(
                breakdown: result, totalEntries: count, offset: offset, hasMore: offset + result.entries.count < count,
                creditGrantsByCurrency: Ledger.creditGrantTotals(grants, since: since, through: end),
                voidedPayments: voidedList
            ))

        case "get_payment":
            guard let id = try uuid(arguments, "payment_id"), let record = state.payments.first(where: { $0.id == id }) else {
                throw ValidationError.message("Payment not found. Use a payment_id from get_spending_breakdown, get_monthly_close, or get_account_details.")
            }
            return try encoder.encode(PaymentDetail(record, state: state))

        case "get_unconfirmed_payments":
            let accountID = try resolveOptionalAccountID()
            let limit = try integer(arguments, "limit", default: 100, range: 1...200)
            let offset = try integer(arguments, "offset", default: 0, range: 0...100000)
            let all = state.activePayments.filter { ($0.autoRecorded || $0.isUnresolvedLowerBoundDetection) && (accountID == nil || $0.accountID == accountID) }.sorted { $0.paidAt < $1.paidAt }
            let page = Array(all.dropFirst(offset).prefix(limit))
            return try encoder.encode(Review(generatedAt: now, totalEntries: all.count, offset: offset, hasMore: offset + page.count < all.count,
                                             totalsByCurrency: Ledger.paidTotals(all, through: now), payments: page.map { PaymentDetail($0, state: state) },
                                             receiptRequest: page.isEmpty ? "No unconfirmed payments in this page." : state.receiptRequest(for: page)))

        case "get_account_details":
            guard let accountID = try resolveOptionalAccountID(),
                  let account = state.accounts.first(where: { $0.id == accountID }) else {
                throw ValidationError.message("Provide account (UUID or canonical handle) or account_id. Available wallets: \(EntityResolver.accountListSummary(state.accounts))")
            }
            let limit = try integer(arguments, "limit", default: 100, range: 1...200)
            var scoped = state; scoped.accounts = [account]; scoped.subscriptions = state.subscriptions.filter { $0.accountID == account.id }
            let payments = state.activePayments.filter { $0.accountID == account.id }.sorted { $0.paidAt > $1.paidAt }
            let grants = state.activeCreditGrants.filter { $0.accountID == account.id }.sorted { $0.grantedAt > $1.grantedAt }
            return try encoder.encode(AccountDetail(
                balance: AgentReport.balances(scoped, now: now)[0],
                snapshot: account.snapshot,
                lastAttempt: account.lastAttempt,
                paymentsByCurrency: Ledger.paidTotals(payments, through: now),
                paymentCount: payments.count,
                recentPayments: payments.prefix(limit).map { PaymentDetail($0, state: state) },
                renewals: AgentReport.renewals(scoped, includePaused: true, now: now),
                creditGrants: grants.map { CreditGrantDetail($0, state: state) },
                creditGrantsByCurrency: Ledger.creditGrantTotals(grants, through: now)
            ))

        case "get_renewals":
            let view = try string(arguments, "view") ?? "all"
            guard ["all", "outlook", "checkins"].contains(view) else {
                throw ValidationError.message("view must be all, outlook, or checkins.")
            }
            let accountID = try resolveOptionalAccountID()
            // Validate every supplied optional parameter upfront regardless of view so bad types never slip past!
            let withinDays: Int? = arguments["within_days"] != nil && !(arguments["within_days"] is NSNull)
                ? try integer(arguments, "within_days", default: 30, range: (view == "outlook" ? 1...366 : 0...366)) : nil
            let includePaused = try boolean(arguments, "include_paused", default: true)
            let urgentOnly = try boolean(arguments, "urgent_only", default: false)
            if view == "outlook" {
                return try encoder.encode(outlook(state, rates: rates, currency: currency, days: withinDays ?? 30, accountID: accountID, now: now))
            }
            if view == "checkins" {
                return try encoder.encode(renewalCheckIns(state, accountID: accountID, urgentOnly: urgentOnly, now: now))
            }
            var scoped = state
            if let accountID { scoped.subscriptions = state.subscriptions.filter { $0.accountID == accountID } }
            struct RenewalsPage: Encodable { let view: String; let count: Int; let items: [AgentReport.Renewal] }
            let items = AgentReport.renewals(scoped, withinDays: withinDays, includePaused: includePaused, now: now)
            return try encoder.encode(RenewalsPage(view: "all", count: items.count, items: items))

        case "get_renewal_outlook":
            let accountID = try resolveOptionalAccountID()
            let days = try integer(arguments, "within_days", default: 30, range: 1...366)
            return try encoder.encode(outlook(state, rates: rates, currency: currency, days: days, accountID: accountID, now: now))

        case "get_renewal_checkins":
            let accountID = try resolveOptionalAccountID()
            let urgentOnly = try boolean(arguments, "urgent_only", default: false)
            return try encoder.encode(renewalCheckIns(state, accountID: accountID, urgentOnly: urgentOnly, now: now))

        case "get_monthly_close":
            let accountID = try resolveOptionalAccountID()
            let limit = try integer(arguments, "limit", default: 100, range: 1...200)
            let offset = try integer(arguments, "offset", default: 0, range: 0...100000)
            let includeCSV = try boolean(arguments, "include_csv", default: false)
            let monthDate: Date
            if let monthText = try string(arguments, "month") {
                guard let parsed = MonthlyReview.date(for: monthText) else {
                    throw ValidationError.message("month must be YYYY-MM, e.g. 2026-12.")
                }
                monthDate = parsed
            } else {
                monthDate = now
            }
            return try encoder.encode(monthlyClose(state, month: monthDate, rates: rates, accountID: accountID, includeCSV: includeCSV, limit: limit, offset: offset, now: now))

        case "get_account_graph":
            return try encoder.encode(accountGraph(state, rates: rates, now: now))

        case "get_data_health":
            return try encoder.encode(health(state, rates: rates, now: now))

        case "list_catalogue":
            let query = try string(arguments, "query")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let catFilter = try string(arguments, "category")?.lowercased()
            if let catFilter, !["providers", "subscriptions", "cloud", "development", "discovery"].contains(catFilter) {
                throw ValidationError.message("category must be one of: providers, subscriptions, cloud, development, discovery.")
            }
            return try encoder.encode(catalogueReport(state: state, query: query, category: catFilter))

        case "list_proposals":
            let includeHistory = try boolean(arguments, "include_history", default: true)
            let limit = try integer(arguments, "limit", default: 20, range: 1...100)
            return try encoder.encode(proposalList(state: state, dataDirectory: dataDirectory, includeHistory: includeHistory, limit: limit, now: now))

        default:
            throw ValidationError.message("Unknown tool: \(name)")
        }
    }

    // MARK: - Report Builders

    public static func workspace(_ state: PersistentState, rates: RateTable?, provider: String? = nil,
                                 dataDirectory: URL? = nil, now: Date = .now) -> WorkspaceReport {
        let overview = AgentReport.overview(state, now: now, rates: rates)
        let wallets = AgentReport.balances(state, provider: provider, now: now)
        let subs = AgentReport.renewals(state, withinDays: nil, includePaused: true, now: now)
        let grants = state.activeCreditGrants.sorted { $0.grantedAt > $1.grantedAt }
        let proposals = proposalList(state: state, dataDirectory: dataDirectory, includeHistory: false, limit: 20, now: now)
        let checkIns = renewalCheckIns(state, urgentOnly: true, now: now)
        let graph = accountGraph(state, rates: rates, now: now)
        let unconfirmed = state.activePayments.filter { $0.autoRecorded || $0.isUnresolvedLowerBoundDetection }
        let lowerBoundCount = state.activePayments.filter { $0.isUnresolvedLowerBoundDetection }.count

        return WorkspaceReport(
            generatedAt: now,
            ledgerStateHash: state.ledgerStateHash,
            displayCurrency: state.displayCurrency,
            autoApplyMode: state.effectiveAutoApplyMode.rawValue,
            autoApplyCap: state.effectiveAutoApplyCap,
            wallets: wallets,
            subscriptions: subs,
            creditGrants: grants.map { CreditGrantDetail($0, state: state) },
            creditGrantsByCurrency: Ledger.creditGrantTotals(grants, through: now),
            paidTotals: overview.paidTotals,
            paidTotalConverted: overview.paidTotalConverted,
            accruingThisMonth: overview.accruingThisMonth,
            budget: overview.budget,
            pendingProposalCount: proposals.pendingCount,
            pendingProposals: proposals.pending,
            urgentCheckIns: checkIns.items,
            unconfirmedPaymentCount: unconfirmed.count,
            lowerBoundEstimateCount: lowerBoundCount,
            unwiredAccounts: graph.unwiredAccounts,
            accountsNeedingAttention: overview.accountsNeedingAttention,
            historyCoverage: state.coverageDescription,
            watchedRepositories: state.repositories.map(\.slug),
            xHandles: state.xHandles ?? [],
            note: "Use account UUIDs or canonical handles (e.g. x-api:personal) and scheduleID from subscriptions[]. Pass ledgerStateHash as base_ledger_hash on write tools for optimistic concurrency. Non-cash creditGrants are strictly excluded from cash paidTotals."
        )
    }

    public static func catalogueReport(state: PersistentState, query: String? = nil, category: String? = nil) -> CatalogueReport {
        var aliasMap: [String: [String]] = [:]
        for (alias, id) in EntityResolver.integrationAliases {
            aliasMap[id, default: []].append(alias)
        }
        let catMap: [String: IntegrationCategory] = [
            "providers": .providers, "subscriptions": .subscriptions,
            "cloud": .cloud, "development": .development, "discovery": .discovery
        ]
        let items = Catalogue.integrations.compactMap { item -> CatalogueItem? in
            if let category, let targetCat = catMap[category], item.category != targetCat { return nil }
            let aliases = (aliasMap[item.id] ?? []).sorted()
            if let query, !query.isEmpty {
                let haystack = [item.id, item.name, item.capabilities, item.category.rawValue] + aliases
                guard haystack.contains(where: { $0.lowercased().contains(query) }) else { return nil }
            }
            return CatalogueItem(
                integrationID: item.id, name: item.name, category: item.category.rawValue,
                billingModel: item.billing.rawValue, status: item.status.rawValue,
                aliases: aliases, limitation: item.limitation
            )
        }
        return CatalogueReport(
            total: items.count,
            items: items,
            availableBillingRails: BillingRail.allCases.map(\.rawValue),
            availableTags: AccountGraph.allAvailableTags(in: state)
        )
    }

    public static func proposalList(state: PersistentState, dataDirectory: URL?, includeHistory: Bool = true,
                                    limit: Int = 20, now: Date = .now) -> ProposalListReport {
        guard let dataDirectory else {
            return ProposalListReport(generatedAt: now, ledgerStateHash: state.ledgerStateHash,
                                      pendingCount: 0, conflictingCount: 0, pending: [], history: [])
        }
        let outbox = ProposalOutbox(dataDirectory: dataDirectory)
        let pendingRaw = outbox.loadPending()
        let pendingItems = pendingRaw.map { prop -> ProposalSummaryItem in
            let eval = AgentProposalGuardrails.evaluate(prop, against: state, pendingPeers: pendingRaw, now: now)
            return ProposalSummaryItem(
                proposalID: prop.id, idempotencyKey: prop.idempotencyKey, sourceAgent: prop.sourceAgent,
                status: prop.status.rawValue, createdAt: prop.createdAt, resolvedAt: prop.resolvedAt,
                reason: prop.reason, headline: eval.headline, isValid: eval.isValid, isZeroCash: eval.isZeroCash,
                netCashDelta: eval.netCashDelta, diffChips: eval.diffChips,
                checks: eval.checks.map { .init(level: $0.level.rawValue, message: $0.message) },
                conflicts: eval.conflicts, baseLedgerHash: prop.baseLedgerHash,
                supersedesProposalID: prop.supersedesProposalID
            )
        }
        let historyItems: [ProposalSummaryItem] = includeHistory ? outbox.loadHistory(limit: limit).map { prop in
            let hasFrozen = prop.resolvedHeadline != nil
            let eval = hasFrozen ? nil : AgentProposalGuardrails.evaluate(prop, against: state, now: now)
            return ProposalSummaryItem(
                proposalID: prop.id, idempotencyKey: prop.idempotencyKey, sourceAgent: prop.sourceAgent,
                status: prop.status.rawValue, createdAt: prop.createdAt, resolvedAt: prop.resolvedAt,
                reason: prop.reason,
                headline: prop.resolvedHeadline ?? eval?.headline ?? prop.idempotencyKey,
                isValid: prop.status == .approved ? true : (eval?.isValid ?? true),
                isZeroCash: eval?.isZeroCash ?? false,
                netCashDelta: eval?.netCashDelta ?? [],
                diffChips: prop.resolvedDiffChips ?? eval?.diffChips ?? [],
                checks: hasFrozen ? [] : (eval?.checks.map { .init(level: $0.level.rawValue, message: $0.message) } ?? []),
                conflicts: [], baseLedgerHash: prop.baseLedgerHash,
                supersedesProposalID: prop.supersedesProposalID
            )
        } : []
        return ProposalListReport(
            generatedAt: now,
            ledgerStateHash: state.ledgerStateHash,
            pendingCount: pendingItems.count,
            conflictingCount: pendingItems.filter { !$0.conflicts.isEmpty }.count,
            pending: Array(pendingItems.prefix(limit)),
            history: historyItems
        )
    }

    public static func monthlyClose(_ state: PersistentState, month: Date, rates: RateTable?, accountID: UUID? = nil,
                                    includeCSV: Bool = false, limit: Int = 100, offset: Int = 0, now: Date = .now) -> MonthlyCloseReport {
        var scoped = state
        if let accountID {
            scoped.accounts = state.accounts.filter { $0.id == accountID }
            scoped.payments = state.payments.filter { $0.accountID == accountID }
            scoped.subscriptions = state.subscriptions.filter { $0.accountID == accountID }
        }
        let review = MonthlyReview(state: scoped, month: month, rates: rates, now: now)
        let interval = review.month
        let unconfirmedAll = scoped.activePayments.filter {
            ($0.autoRecorded || $0.isUnresolvedLowerBoundDetection)
                && $0.paidAt >= interval.start && $0.paidAt < interval.end
        }.sorted { $0.paidAt < $1.paidAt }
        let page = Array(unconfirmedAll.dropFirst(offset).prefix(limit))
        let suggestions = RenewalDetector.suggestions(scoped, now: now)
            .map {
                MonthlyCloseReport.SuggestedPlan(
                    id: $0.id, accountID: $0.accountID, name: $0.name, price: $0.price,
                    cadence: $0.cadence.rawValue, nextRenewal: $0.nextRenewal, basedOn: $0.basedOn, estimated: $0.estimated
                )
            }
        let csvText = includeCSV ? MonthlyStatement(state: scoped, month: month, rates: rates, now: now).csv : nil
        return MonthlyCloseReport(
            generatedAt: now,
            monthKey: review.key,
            title: review.title,
            isReviewed: (state.reviewedMonths ?? []).contains(review.key),
            totalText: review.totalText,
            budgetText: review.budgetText,
            comparisonText: review.comparisonText,
            breakdown: review.breakdown,
            byLogin: review.byLogin,
            unconfirmedTotal: unconfirmedAll.count,
            lowerBoundEstimateCount: unconfirmedAll.filter(\.isUnresolvedLowerBoundDetection).count,
            unconfirmedPayments: page.map { PaymentDetail($0, state: state) },
            renewalSuggestions: suggestions,
            receiptRequest: scoped.monthReceiptRequest(for: month),
            statementCSV: csvText
        )
    }

    public static func renewalCheckIns(_ state: PersistentState, accountID: UUID? = nil, urgentOnly: Bool = false, now: Date = .now) -> RenewalCheckInReport {
        let all = RenewalCheckIn.pending(in: state, now: now).filter { accountID == nil || $0.schedule.accountID == accountID }
        let filtered = urgentOnly ? all.filter(\.isUrgent) : all
        let entries: [CheckInEntry] = filtered.map { item in
            let kindStr: String
            var matchedPay: PaymentRecord?
            var autoCount = 0
            switch item.kind {
            case .dueManual(let matched):
                kindStr = "due_manual"; matchedPay = matched
            case .zombieAuto(let payments):
                kindStr = "zombie_auto"; autoCount = payments.count
            case .recentAuto:
                kindStr = "recent_auto"; autoCount = 1
            case .unexpectedCharge(let payment):
                kindStr = "unexpected_charge"; matchedPay = payment
            }
            return CheckInEntry(
                id: item.id,
                scheduleID: item.schedule.id,
                accountID: item.schedule.accountID,
                account: AgentReport.accountName(state, item.schedule.accountID),
                name: item.schedule.name,
                kind: kindStr,
                isUrgent: item.isUrgent,
                daysOverdue: item.daysOverdue,
                price: item.schedule.price,
                nextRenewal: item.schedule.nextRenewal,
                nextRenewalIfAdvanced: item.nextDateAfterAdvancing(now: now),
                matchedPaymentID: matchedPay?.id,
                matchedPaymentAmount: matchedPay?.money,
                matchedPaymentDate: matchedPay?.paidAt,
                unconfirmedAutoCount: autoCount,
                usageNote: item.usageNote,
                usageIsZero: item.usageIsZero,
                billingHint: item.billingHint
            )
        }
        return RenewalCheckInReport(
            generatedAt: now,
            urgentCount: all.filter(\.isUrgent).count,
            totalCount: all.count,
            items: entries,
            note: "Use propose_subscription (action=\"renewal_action\") or stage_changeset with schedule_id to resolve check-ins."
        )
    }

    public static func accountGraph(_ state: PersistentState, rates: RateTable?, now: Date = .now) -> AccountGraphReport {
        let graph = AccountGraph.build(state: state, rates: rates, lens: .byTag, now: now)
        let wired: [WiredAccount] = graph.allWallets.map { node in
            WiredAccount(
                accountID: node.id,
                handle: node.account.canonicalHandle,
                integrationID: node.account.integrationID,
                providerName: node.providerName,
                label: node.account.label,
                mode: node.isLive ? "live" : "manual",
                loginIdentity: node.account.loginIdentity,
                loginMethod: node.account.loginMethod,
                billingPlatform: node.account.billingPlatform,
                billingIdentity: node.account.billingIdentity,
                isSplitBilling: node.badgeIsSplit,
                tags: node.account.effectiveTags,
                tagsAreAuto: node.isAutoTagged,
                notes: node.account.notes,
                primaryValue: node.primaryValueText
            )
        }
        let unwired: [UnwiredAccount] = state.accounts.compactMap { acct in
            var missing: [String] = []
            if (acct.loginIdentity?.isEmpty ?? true) { missing.append("login_identity") }
            if (acct.billingPlatform?.isEmpty ?? true) { missing.append("billing_platform") }
            guard !missing.isEmpty else { return nil }
            let provider = Catalogue.integration(acct.integrationID)?.name ?? acct.integrationID
            return UnwiredAccount(accountID: acct.id, handle: acct.canonicalHandle, integrationID: acct.integrationID, providerName: provider, label: acct.label, missing: missing)
        }
        return AccountGraphReport(
            generatedAt: now,
            totalAccounts: graph.summary.totalAccounts,
            identityCount: graph.summary.identityCount,
            billingRailCount: graph.summary.billingRailCount,
            splitBillingCount: graph.summary.splitCount,
            explicitlyTaggedCount: graph.summary.explicitlyTaggedCount,
            unwiredCount: unwired.count,
            accounts: wired,
            unwiredAccounts: unwired,
            availableTags: AccountGraph.allAvailableTags(in: state),
            availableBillingRails: BillingRail.allCases.map(\.rawValue)
        )
    }

    public static func health(_ state: PersistentState, rates: RateTable?, now: Date = .now) -> Health {
        Health(generatedAt: now, accounts: state.accounts.map { account in
            let status = account.mode == .manual ? "manual" : account.lastError != nil ? "failed" : account.snapshot == nil ? "missing"
                : account.snapshot!.isStale(at: now) ? "stale" : "fresh"
            return AccountHealth(accountID: account.id, handle: account.canonicalHandle, name: AgentReport.accountName(state, account.id) ?? account.label, status: status,
                                 observedAt: account.snapshot?.observedAt, ageSeconds: account.snapshot.map { max(0, Int(now.timeIntervalSince($0.observedAt))) },
                                 lastError: account.lastError, coverage: account.snapshot?.coverage)
        }, paymentCount: state.activePayments.count,
               unconfirmedCount: state.activePayments.filter { $0.autoRecorded || $0.isUnresolvedLowerBoundDetection }.count,
               lowerBoundEstimateCount: state.activePayments.filter(\.isUnresolvedLowerBoundDetection).count,
               voidedCount: state.payments.filter(\.isVoided).count,
               creditGrantCount: state.activeCreditGrants.count,
               historyConfirmedComplete: state.historyCoverage?.completeForPeriod == true, historyCoverage: state.coverageDescription,
               exchangeRatesFetchedAt: rates?.fetchedAt, budget: AgentReport.overview(state, now: now, rates: rates).budget)
    }

    public static func outlook(_ state: PersistentState, rates: RateTable?, currency: String, days: Int, accountID: UUID? = nil, now: Date = .now) -> Outlook {
        let start = Calendar.current.startOfDay(for: now)
        let end = Calendar.current.date(byAdding: .day, value: days, to: start)!
        var charges: [ExpectedCharge] = [], overdue: [ExpectedCharge] = []
        for plan in state.subscriptions where (accountID == nil || plan.accountID == accountID) && plan.willRenew(at: now) {
            if plan.nextRenewal < start {
                overdue.append(.init(scheduleID: plan.id, accountID: plan.accountID, name: plan.name, date: plan.nextRenewal, price: plan.price))
                continue
            }
            var date = plan.nextRenewal
            for _ in 0..<13 where date < end {
                if plan.isStoppedByEndDate(date) { break }
                charges.append(.init(scheduleID: plan.id, accountID: plan.accountID, name: plan.name, date: date, price: plan.price))
                let next = plan.advanced(from: date)
                guard next > date else { break }
                date = next
            }
        }
        var totals: [String: Decimal] = [:], combined: Decimal = 0
        var complete = true
        for charge in charges {
            totals[charge.price.currency, default: 0] += charge.price.amount
            if let money = charge.price.currency == currency ? charge.price : rates?.convert(charge.price, to: currency, on: now) { combined += money.amount }
            else { complete = false }
        }
        return Outlook(generatedAt: now, through: end, charges: charges.sorted { $0.date < $1.date }, overdue: overdue.sorted { $0.date < $1.date },
                       totalsByCurrency: totals.keys.sorted().map { Money(totals[$0]!, $0) }, convertedTotal: Money(combined, currency), conversionComplete: complete,
                       note: "Expected renewals before through, based on active saved schedules. Paused, cancelled and overdue schedules are excluded from projections. Converted totals use current reference rates, not future card rates. Cloud usage, future top-ups and actual payments are excluded.")
    }

    // MARK: - Strict Input Parsing

    private static func string(_ args: [String: Any], _ key: String) throws -> String? {
        guard let value = args[key], !(value is NSNull) else { return nil }
        guard let text = value as? String else { throw ValidationError.message("\(key) must be a string.") }
        return text
    }
    private static func uuid(_ args: [String: Any], _ key: String) throws -> UUID? {
        guard let text = try string(args, key) else { return nil }
        guard let id = UUID(uuidString: text) else { throw ValidationError.message("\(key) must be a valid UUID.") }
        return id
    }
    private static func integer(_ args: [String: Any], _ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
        guard let raw = args[key], !(raw is NSNull) else { return fallback }
        guard let number = raw as? NSNumber, String(cString: number.objCType) != "c", number.doubleValue.isFinite,
              number.doubleValue.rounded() == number.doubleValue, number.doubleValue >= Double(range.lowerBound),
              number.doubleValue <= Double(range.upperBound) else {
            throw ValidationError.message("\(key) must be an integer from \(range.lowerBound) to \(range.upperBound).")
        }
        return number.intValue
    }
    private static func boolean(_ args: [String: Any], _ key: String, default fallback: Bool) throws -> Bool {
        guard let raw = args[key], !(raw is NSNull) else { return fallback }
        guard let number = raw as? NSNumber, String(cString: number.objCType) == "c" else {
            throw ValidationError.message("\(key) must be true or false.")
        }
        return number.boolValue
    }
    private static func date(_ args: [String: Any], _ key: String, endOfDay: Bool = false) throws -> Date? {
        guard let text = try string(args, key) else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = .current; format.dateFormat = "yyyy-MM-dd"; format.isLenient = false
        if let date = format.date(from: text), format.string(from: date) == text {
            return endOfDay ? Calendar.current.date(byAdding: .day, value: 1, to: date)!.addingTimeInterval(-0.001) : date
        }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: text) { return date }
        iso.formatOptions.insert(.withFractionalSeconds)
        if let date = iso.date(from: text) { return date }
        throw ValidationError.message("\(key) must be YYYY-MM-DD or an ISO 8601 timestamp.")
    }
}
