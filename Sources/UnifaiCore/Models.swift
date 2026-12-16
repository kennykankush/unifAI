import Foundation
import CryptoKit

public extension Decimal {
    /// Rounded half-up to cents.
    var rounded2: Decimal {
        var value = self, result = Decimal()
        NSDecimalRound(&result, &value, 2, .plain)
        return result
    }
}

public struct Money: Codable, Hashable, Identifiable {
    public var amount: Decimal
    public var currency: String
    public var id: String { currency }
    public init(_ amount: Decimal, _ currency: String) {
        self.amount = amount
        self.currency = currency.uppercased()
    }
    public var formatted: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 8
        return "\(currency) \(formatter.string(from: amount as NSDecimalNumber) ?? amount.description)"
    }
    /// Amount without the currency code, for display next to a separate code label.
    public var amountText: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        // Cents for display; more precision only for sub-cent amounts that would otherwise read as zero.
        formatter.maximumFractionDigits = amount != 0 && abs(amount) < Decimal(string: "0.01")! ? 4 : 2
        return formatter.string(from: amount as NSDecimalNumber) ?? amount.description
    }
    public var plainText: String { "\(amountText) \(currency)" }
    public static func parseAmount(_ input: String) -> Decimal? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 24, text.range(of: #"^[0-9]+(\.[0-9]{1,8})?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
              !value.isNaN else { return nil }
        return value
    }
    public static func validCurrency(_ input: String) -> Bool {
        Locale.commonISOCurrencyCodes.contains(input.uppercased())
    }
}

public enum ConnectionMode: String, Codable { case live, manual }

public struct BalanceDetail: Codable, Hashable {
    public var label: String
    public var value: Money
    public init(_ label: String, _ value: Money) { self.label = label; self.value = value }
}

/// A free rate-limit reset granted by a provider (Codex grants these occasionally).
public struct ResetCredit: Codable, Hashable {
    public var id: String?
    public var title: String
    public var grantedAt: Date?
    public var expiresAt: Date?
    public var key: String { id ?? "\(title)-\(Int(grantedAt?.timeIntervalSince1970 ?? 0))" }
    public init(id: String? = nil, title: String, grantedAt: Date?, expiresAt: Date?) {
        self.id = id; self.title = title; self.grantedAt = grantedAt; self.expiresAt = expiresAt
    }
}

/// A service whose latest daily cost jumped well above its recent normal, or started from nothing.
public struct CostAnomaly: Codable, Hashable {
    public var service: String
    /// The day of the spike, yyyy-MM-dd (UTC, as the provider reports it).
    public var day: String
    public var amount: Money
    /// The median daily cost over the week before; zero when the service is new.
    public var typical: Money
    public init(service: String, day: String, amount: Money, typical: Money) {
        self.service = service; self.day = day; self.amount = amount; self.typical = typical
    }
    public var summary: String {
        typical.amount == 0
            ? "\(service) started costing \(amount.plainText) a day on \(day)"
            : "\(service) cost \(amount.plainText) on \(day), against a usual \(typical.plainText) a day"
    }
}

/// One line of a cost breakdown: a service, or a meter within a resource.
public struct CostLine: Codable, Hashable {
    public var name: String
    public var cost: Money
    public init(name: String, cost: Money) { self.name = name; self.cost = cost }
}

/// A model deployed on a Foundry (Azure AI Services / Azure OpenAI) account.
public struct ModelDeployment: Codable, Hashable {
    public var name: String
    public var model: String
    public var version: String?
    public var sku: String?
    public var capacity: Int?
    public init(name: String, model: String, version: String?, sku: String?, capacity: Int?) {
        self.name = name; self.model = model; self.version = version; self.sku = sku; self.capacity = capacity
    }
}

/// A billed cloud resource with this month's cost, for the wallet detail view.
public struct CloudResource: Codable, Hashable, Identifiable {
    /// Azure resource ID, lowercased.
    public var id: String
    public var name: String
    /// Azure resource type, lowercased, such as microsoft.compute/virtualmachines.
    public var type: String
    public var group: String
    public var location: String?
    public var cost: Money?
    /// The meters that make up the cost, largest first.
    public var meters: [CostLine]
    /// Virtual machines: Running, Deallocated or Stopped. "Deleted" when only the bill remembers it.
    public var state: String?
    /// VM size or SKU.
    public var size: String?
    public var models: [ModelDeployment]?
    public var webURL: URL?
    public init(id: String, name: String, type: String, group: String, location: String?, cost: Money?, meters: [CostLine],
                state: String? = nil, size: String? = nil, models: [ModelDeployment]? = nil) {
        self.id = id; self.name = name; self.type = type; self.group = group; self.location = location; self.cost = cost
        self.meters = meters; self.state = state; self.size = size; self.models = models
    }

    /// Plain name for the resource type.
    public var kind: String {
        switch type {
        case "vercel/project", "supabase/project": return "Project"
        case "github/repository": return "Repository"
        case "cloudflare/zone": return "Zone usage"
        case "microsoft.compute/virtualmachines": return "Virtual machine"
        case "microsoft.compute/disks": return "Disk"
        case "microsoft.compute/snapshots": return "Disk snapshot"
        case "microsoft.network/publicipaddresses": return "Public IP"
        case "microsoft.network/networkinterfaces": return "Network interface"
        case "microsoft.network/virtualnetworks": return "Virtual network"
        case "microsoft.network/networksecuritygroups": return "Network security group"
        case "microsoft.network/bastionhosts": return "Bastion"
        case "microsoft.storage/storageaccounts": return "Storage account"
        case "microsoft.cognitiveservices/accounts": return "Foundry account"
        case "microsoft.machinelearningservices/workspaces": return "Foundry project"
        case "microsoft.search/searchservices": return "AI Search"
        case "microsoft.web/sites": return "App Service"
        case "microsoft.web/serverfarms": return "App Service plan"
        case "microsoft.containerinstance/containergroups": return "Container instance"
        case "microsoft.containerregistry/registries": return "Container registry"
        case "microsoft.app/containerapps": return "Container app"
        case "microsoft.keyvault/vaults": return "Key Vault"
        case "microsoft.documentdb/databaseaccounts": return "Cosmos DB"
        case "microsoft.sql/servers/databases": return "SQL database"
        default:
            let last = type.split(separator: "/").last.map(String.init) ?? type
            return last.prefix(1).uppercased() + last.dropFirst()
        }
    }

    /// Which part of the detail view the resource belongs to.
    public var family: String {
        switch type {
        case "microsoft.compute/virtualmachines", "microsoft.compute/disks", "microsoft.compute/snapshots",
             "microsoft.containerinstance/containergroups", "microsoft.app/containerapps", "microsoft.web/sites", "microsoft.web/serverfarms":
            return "Compute"
        case "microsoft.cognitiveservices/accounts", "microsoft.machinelearningservices/workspaces", "microsoft.search/searchservices":
            return "AI"
        case "microsoft.storage/storageaccounts", "microsoft.documentdb/databaseaccounts", "microsoft.sql/servers/databases", "microsoft.containerregistry/registries":
            return "Storage & data"
        default:
            return type.hasPrefix("microsoft.network/") ? "Networking" : "Other"
        }
    }

    public var portalURL: URL? {
        if !type.hasPrefix("microsoft.") { return webURL }
        return URL(string: "https://portal.azure.com/#resource\(id)")
    }
}

/// Total cost of one day, yyyy-MM-dd.
public struct DailyCost: Codable, Hashable {
    public var day: String
    public var amount: Decimal
    public init(day: String, amount: Decimal) { self.day = day; self.amount = amount }
}

/// Tokens used on one day, as reported by the provider.
public struct UsageDay: Codable, Hashable {
    public var date: String
    public var tokens: Int64
    public init(date: String, tokens: Int64) { self.date = date; self.tokens = tokens }
}

/// A usage allowance that resets on a schedule, such as Codex's 5-hour and weekly windows.
public struct AllowanceWindow: Codable, Hashable, Identifiable {
    public var name: String
    public var usedPercent: Int
    public var windowMinutes: Int?
    public var resetsAt: Date?
    public var id: String { name }
    public init(name: String, usedPercent: Int, windowMinutes: Int? = nil, resetsAt: Date? = nil) {
        self.name = name; self.usedPercent = usedPercent; self.windowMinutes = windowMinutes; self.resetsAt = resetsAt
    }
    public static func name(forMinutes minutes: Int?) -> String {
        switch minutes {
        case 300: return "5-hour window"
        case 10080: return "Weekly window"
        case let value? where value % 1440 == 0: return "\(value / 1440)-day window"
        case let value? where value % 60 == 0: return "\(value / 60)-hour window"
        case let value?: return "\(value)-minute window"
        default: return "Usage window"
        }
    }
}

public struct BalanceSnapshot: Codable, Hashable {
    public var balances: [Money]
    public var details: [BalanceDetail]
    public var reportedConsumption: [Money]
    public var observedAt: Date
    public var source: URL
    public var coverage: String
    // Optional additions keep earlier schema-1 snapshots readable.
    public var plan: String?
    public var allowances: [AllowanceWindow]?
    public var limitReached: Bool?
    public var consumptionPeriod: String?
    public var resetCredits: [ResetCredit]?
    public var usageDays: [UsageDay]?
    public var lifetimeTokens: Int64?
    /// Notable changes spotted in this reading, such as a service's daily cost jumping.
    public var anomalies: [CostAnomaly]?
    /// Cloud wallets: every service this month, every billed resource, and daily totals.
    public var services: [CostLine]?
    public var resources: [CloudResource]?
    public var dailyCosts: [DailyCost]?
    /// Provider usage before credits; excluded from cash and accruing-cost totals.
    public var vercelUsage: VercelUsage?
    public var providerUsage: ProviderUsage?
    /// Stable provider billing scope, used to avoid mistaking an account switch for a plan change.
    public var providerScope: String?
    public init(balances: [Money], details: [BalanceDetail] = [], reportedConsumption: [Money] = [], observedAt: Date = .now, source: URL, coverage: String,
                plan: String? = nil, allowances: [AllowanceWindow]? = nil, limitReached: Bool? = nil, consumptionPeriod: String? = nil,
                resetCredits: [ResetCredit]? = nil, usageDays: [UsageDay]? = nil, lifetimeTokens: Int64? = nil, anomalies: [CostAnomaly]? = nil) {
        self.balances = balances; self.details = details; self.reportedConsumption = reportedConsumption
        self.observedAt = observedAt; self.source = source; self.coverage = coverage
        self.plan = plan; self.allowances = allowances; self.limitReached = limitReached; self.consumptionPeriod = consumptionPeriod
        self.resetCredits = resetCredits; self.usageDays = usageDays; self.lifetimeTokens = lifetimeTokens; self.anomalies = anomalies
    }
    public func isStale(at date: Date = .now) -> Bool { date.timeIntervalSince(observedAt) > 3600 }
}

public struct ConnectedAccount: Codable, Identifiable, Hashable {
    public var id: UUID
    public var integrationID: String
    public var label: String
    public var billingScope: String
    public var mode: ConnectionMode
    public var createdAt: Date
    public var snapshot: BalanceSnapshot?
    public var lastAttempt: Date?
    public var lastError: String?
    /// Notify when remaining credit falls below this amount, in the balance's own currency.
    public var lowBalanceAlert: Decimal?
    /// Optional sign-in email, username or handle (for local reference only; never store passwords).
    public var loginIdentity: String?
    /// Optional sign-in provider/method (e.g. Email, Google, X, GitHub, Apple, Microsoft).
    public var loginMethod: String?
    /// Optional billing intermediary or payment rail (e.g. Apple App Store, Google Play, Direct / Stripe, Prepaid Console, Employer / Org).
    public var billingPlatform: String?
    /// Optional payer email, Apple ID or billing handle when different from sign-in identity.
    public var billingIdentity: String?
    /// Optional stack tags (e.g. "AI Brain", "AI Dev Tools", "Model API", "Cloud & Infra", "MCP & Tools", or custom tags).
    public var tags: [String]?
    /// Optional local note (e.g. "Billed via Apple ID", "Promo credits expire Dec 2026").
    public var notes: String?
    public init(id: UUID = UUID(), integrationID: String, label: String, billingScope: String = "", mode: ConnectionMode,
                loginIdentity: String? = nil, loginMethod: String? = nil,
                billingPlatform: String? = nil, billingIdentity: String? = nil,
                tags: [String]? = nil, notes: String? = nil) {
        self.id = id; self.integrationID = integrationID; self.label = label
        self.billingScope = billingScope; self.mode = mode; self.createdAt = .now
        self.loginIdentity = loginIdentity; self.loginMethod = loginMethod
        self.billingPlatform = billingPlatform; self.billingIdentity = billingIdentity
        self.tags = tags; self.notes = notes
    }
    public var loginDisplay: String? {
        let identity = loginIdentity?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let method = loginMethod?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if identity.isEmpty && method.isEmpty { return nil }
        if method.isEmpty || method.caseInsensitiveCompare("Email") == .orderedSame { return identity.isEmpty ? nil : identity }
        if identity.isEmpty { return method }
        return "\(method) · \(identity)"
    }
    public var trimmedLoginIdentity: String? {
        let value = loginIdentity?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }
    public var trimmedBillingPlatform: String? {
        let value = billingPlatform?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }
    public var trimmedBillingIdentity: String? {
        let value = billingIdentity?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }
    /// True when the account explicitly tracks a separate billing owner/Apple ID from its sign-in identity.
    public var hasSplitIdentity: Bool {
        guard let login = trimmedLoginIdentity, let biller = trimmedBillingIdentity else { return false }
        return login.caseInsensitiveCompare(biller) != .orderedSame
    }
    /// Readable billing rail summary, e.g. "Apple App Store · kennykankush@gmail.com".
    public var billingDisplay: String? {
        let platform = trimmedBillingPlatform
        let biller = trimmedBillingIdentity
        switch (platform, biller) {
        case (let p?, let b?): return "\(p) · \(b)"
        case (let p?, nil): return p
        case (nil, let b?): return b
        case (nil, nil): return nil
        }
    }
    public var explicitTags: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in tags ?? [] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }
    /// Explicit tags when assigned, otherwise sensible stack defaults inferred from the service type.
    public var effectiveTags: [String] {
        let explicit = explicitTags
        return explicit.isEmpty ? AccountTag.defaultTags(for: integrationID) : explicit
    }
    public var hasExplicitTags: Bool { !explicitTags.isEmpty }
    public var resolvedBillingPlatform: String {
        if let explicit = trimmedBillingPlatform { return explicit }
        switch Catalogue.integration(integrationID)?.billing {
        case .prepaid: return BillingRail.prepaidConsole.rawValue
        case .payAsYouGo: return BillingRail.directStripe.rawValue
        case .allowance, .subscription, .none: return BillingRail.directStripe.rawValue
        }
    }
    /// Stable human-readable handle for agentic addressing, e.g. "x-api:personal" or "gemini-consumer:work".
    public var canonicalHandle: String {
        let slug = label.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return slug.isEmpty ? integrationID.lowercased() : "\(integrationID.lowercased()):\(slug)"
    }
}

public extension ConnectedAccount {
    /// Low-credit thresholds by unit, used until a wallet sets its own.
    static func defaultLowBalance(for currency: String) -> Decimal {
        switch currency {
        case "CREDITS": return 20
        case "CNY": return 35
        case "JPY": return 750
        default: return 5
        }
    }
}

public enum PaymentKind: String, Codable, CaseIterable, Identifiable {
    case subscription = "Subscription payment"
    case topUp = "Credit top-up"
    case usageCharge = "Settled usage charge"
    case refund = "Refund"
    public var id: String { rawValue }
}

public enum PaymentVerificationState: String, Codable, Hashable {
    case confirmed = "confirmed"
    case userVerifiedAmount = "user_verified_amount"
    case receiptMatched = "receipt_matched"
    case autoScheduled = "auto_scheduled"
    case estimate = "estimate"
    case lowerBoundEstimate = "lower_bound_estimate"
}

public struct PaymentRecord: Codable, Identifiable, Hashable {
    public var id: UUID
    public var accountID: UUID?
    public var description: String
    public var kind: PaymentKind
    public var money: Money
    public var paidAt: Date
    public var reference: String
    public var createdAt: Date
    /// Set when a schedule recorded this renewal automatically; cleared once confirmed by a receipt or by hand.
    public var scheduleID: UUID?
    /// Recorded by Unifai from a pay-as-you-go wallet's last usage reading or detected top-up.
    public var estimated: Bool?
    /// Kept after confirmation so the original observation remains inspectable.
    public var detection: TopUpEvidence?
    public var confirmedAt: Date?
    public var sourceReference: String?
    /// Reversible soft-void timestamp. Voided entries are excluded from all cash totals and reports.
    public var voidedAt: Date?
    public var voidReason: String?
    /// Provenance links when a real receipt supersedes an estimate or manual placeholder.
    public var supersededByPaymentID: UUID?
    public var supersedesPaymentID: UUID?
    /// Groups compound transactions (such as a mid-cycle plan upgrade charge + proration refund).
    public var changeGroupID: UUID?
    /// Explicit verification lifecycle state (optional for schema-1 backward compatibility).
    public var verificationState: PaymentVerificationState?
    /// Retained schedule link even after confirmation so agents can trace payments back to subscriptions.
    public var linkedScheduleID: UUID?

    public var isVoided: Bool { voidedAt != nil }
    public var autoRecorded: Bool { !isVoided && (scheduleID != nil || estimated == true) }
    /// True when this record originated from a lower-bound balance jump and has not yet been replaced by a receipt.
    public var isUnresolvedLowerBoundDetection: Bool {
        guard !isVoided else { return false }
        if verificationState == .receiptMatched || verificationState == .userVerifiedAmount { return false }
        if verificationState == .lowerBoundEstimate { return true }
        return detection?.lowerBound == true && reference.hasPrefix("DETECTED-")
    }
    /// True when a real imported receipt is eligible to replace this entry 1-to-1.
    public var isReconcilable: Bool {
        guard !isVoided else { return false }
        return autoRecorded || isUnresolvedLowerBoundDetection
    }
    public var effectiveScheduleID: UUID? { scheduleID ?? linkedScheduleID }
    public var effectiveVerificationState: PaymentVerificationState {
        if let verificationState { return verificationState }
        if estimated == true {
            return detection?.lowerBound == true ? .lowerBoundEstimate : .estimate
        }
        if scheduleID != nil { return .autoScheduled }
        if isUnresolvedLowerBoundDetection { return .lowerBoundEstimate }
        if sourceReference != nil { return .receiptMatched }
        return .confirmed
    }
    public init(id: UUID = UUID(), accountID: UUID? = nil, description: String, kind: PaymentKind, money: Money, paidAt: Date, reference: String = "", scheduleID: UUID? = nil) {
        self.id = id; self.accountID = accountID; self.description = description; self.kind = kind
        self.money = money; self.paidAt = paidAt; self.reference = reference; self.createdAt = .now; self.scheduleID = scheduleID
        self.linkedScheduleID = scheduleID
    }
}

/// Non-cash promotional credits, vouchers, or grants kept strictly separate from cash payments.
public struct CreditGrant: Codable, Identifiable, Hashable {
    public var id: UUID
    public var accountID: UUID?
    public var description: String
    public var money: Money
    public var grantedAt: Date
    public var expiresAt: Date?
    public var source: String
    public var reference: String
    public var notes: String?
    public var createdAt: Date
    public var voidedAt: Date?
    public var isVoided: Bool { voidedAt != nil }
    public init(id: UUID = UUID(), accountID: UUID? = nil, description: String, money: Money, grantedAt: Date = .now,
                expiresAt: Date? = nil, source: String = "Promo / Voucher", reference: String = "", notes: String? = nil,
                createdAt: Date = .now, voidedAt: Date? = nil) {
        self.id = id; self.accountID = accountID; self.description = description; self.money = money
        self.grantedAt = grantedAt; self.expiresAt = expiresAt; self.source = source
        self.reference = reference; self.notes = notes; self.createdAt = createdAt; self.voidedAt = voidedAt
    }
}

public enum AgentAutoApplyMode: String, Codable, CaseIterable, Identifiable {
    case supervised = "supervised"
    case metadataOnly = "metadata_only"
    case autopilot = "autopilot"
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .supervised: return "Review every change"
        case .metadataOnly: return "Auto-apply 0-cash metadata"
        case .autopilot: return "English-to-Dashboard Autopilot"
        }
    }
    public var detail: String {
        switch self {
        case .supervised: return "Every agent change waits for your click in the Review Dock or notification banner."
        case .metadataOnly: return "Zero-cash edits (renames, wiring, tags, notes, budget, watchlist) apply automatically; cash changes still ask."
        case .autopilot: return "Clean zero-warning changes within your safety cap apply automatically with a pre-commit backup snapshot; warnings, conflicts, or voids still ask."
        }
    }
}

public struct TopUpEvidence: Codable, Hashable {
    public var before: Money
    public var after: Money
    public var observedFrom: Date
    public var observedThrough: Date
    public var lowerBound: Bool
}

public enum BillingCadence: String, Codable, CaseIterable, Identifiable {
    case monthly = "Monthly", yearly = "Yearly"
    public var id: String { rawValue }
}

public enum SubscriptionStatus: String, Codable, CaseIterable, Identifiable {
    case active = "Active"
    case paused = "Paused"
    public var id: String { rawValue }
}

public struct SubscriptionSchedule: Codable, Identifiable, Hashable {
    public var id: UUID
    public var accountID: UUID?
    public var name: String
    public var price: Money
    public var cadence: BillingCadence
    public var nextRenewal: Date
    /// Record each renewal as a payment when it falls due. Nil (older schedules) means on.
    public var autoRecord: Bool?
    /// Renewals dated before this are never recorded automatically, so no history is invented.
    public var createdAt: Date?
    /// Active or paused. Nil (older schedules) means active.
    public var status: SubscriptionStatus?
    /// Optional cancellation date: no renewal is recorded on or after this day, and the schedule
    /// transitions to paused once this day arrives.
    public var endsOn: Date?
    /// When this schedule was paused or cancelled.
    public var pausedAt: Date?
    /// When a paused schedule was last resumed; prevents auto-recording skipped periods.
    public var resumedAt: Date?
    /// Optional date until which a due/overdue check-in prompt is snoozed (grace period / card retry).
    public var snoozedUntil: Date?
    /// Preserves the original day-of-month anchor (1–31) so Jan 31 -> Feb 28 -> Mar 31 never drifts permanently.
    public var billingAnchorDay: Int?
    public var recordsAutomatically: Bool { autoRecord != false }
    public init(id: UUID = UUID(), accountID: UUID? = nil, name: String, price: Money, cadence: BillingCadence, nextRenewal: Date,
                autoRecord: Bool = true, createdAt: Date = .now, status: SubscriptionStatus? = nil, endsOn: Date? = nil,
                pausedAt: Date? = nil, resumedAt: Date? = nil, snoozedUntil: Date? = nil, billingAnchorDay: Int? = nil) {
        self.id = id; self.accountID = accountID; self.name = name; self.price = price
        self.cadence = cadence; self.nextRenewal = nextRenewal; self.autoRecord = autoRecord; self.createdAt = createdAt
        self.status = status; self.endsOn = endsOn; self.pausedAt = pausedAt; self.resumedAt = resumedAt; self.snoozedUntil = snoozedUntil
        self.billingAnchorDay = billingAnchorDay ?? Calendar.current.component(.day, from: nextRenewal)
    }
    public func effectiveStatus(at now: Date = .now) -> SubscriptionStatus {
        if status == .paused { return .paused }
        if let endsOn, Calendar.current.startOfDay(for: now) >= Calendar.current.startOfDay(for: endsOn) { return .paused }
        return .active
    }
    public func isPaused(at now: Date = .now) -> Bool { effectiveStatus(at: now) == .paused }
    public func isCancelling(at now: Date = .now) -> Bool {
        status != .paused && endsOn != nil && Calendar.current.startOfDay(for: now) < Calendar.current.startOfDay(for: endsOn!)
    }
    public func isStoppedByEndDate(_ date: Date) -> Bool {
        guard let endsOn else { return false }
        return Calendar.current.startOfDay(for: date) >= Calendar.current.startOfDay(for: endsOn)
    }
    /// True when this schedule still has an upcoming charge before any cancellation date.
    public func willRenew(at now: Date = .now) -> Bool {
        !isPaused(at: now) && !isStoppedByEndDate(nextRenewal)
    }
    public func advanced(from date: Date) -> Date {
        let cal = Calendar.current
        guard let stepped = cal.date(byAdding: cadence == .monthly ? .month : .year, value: 1, to: date) else {
            return date.addingTimeInterval(cadence == .monthly ? 30 * 86400 : 365 * 86400)
        }
        let anchor = billingAnchorDay ?? cal.component(.day, from: nextRenewal)
        guard (1...31).contains(anchor),
              let monthRange = cal.range(of: .day, in: .month, for: stepped) else {
            return stepped
        }
        var comps = cal.dateComponents([.year, .month, .hour, .minute, .second], from: stepped)
        comps.day = min(anchor, monthRange.count)
        return cal.date(from: comps) ?? stepped
    }
}

/// A recurring charge spotted in recorded payments, offered for confirmation before it becomes a schedule.
public struct RenewalSuggestion: Identifiable, Equatable {
    public var id: String
    public var accountID: UUID?
    public var name: String
    public var price: Money
    public var cadence: BillingCadence
    public var nextRenewal: Date
    public var lastPaid: Date
    public var basedOn: Int
    /// The price comes from a prorated or changing charge, so it needs checking.
    public var estimated: Bool
}

public enum RenewalDetector {
    public static func suggestions(_ state: PersistentState, now: Date = .now) -> [RenewalSuggestion] {
        let dismissed = Set(state.dismissedSuggestions ?? [])
        let scheduled = Set(state.subscriptions.compactMap(\.accountID))
        let confirmed = state.payments.filter { !$0.isVoided && $0.kind == .subscription && !$0.autoRecorded }
        let groups = Dictionary(grouping: confirmed) { "\($0.accountID?.uuidString ?? "none")|\($0.money.currency)" }
        var results: [RenewalSuggestion] = []
        for (key, group) in groups {
            guard let accountID = group.first?.accountID, !scheduled.contains(accountID), !dismissed.contains(key), group.count >= 2 else { continue }
            let sorted = group.sorted { $0.paidAt < $1.paidAt }
            // Ignore same-period charges such as an upgrade and a renewal on the same day.
            var gaps: [Double] = []
            for (previous, next) in zip(sorted, sorted.dropFirst()) {
                let days = next.paidAt.timeIntervalSince(previous.paidAt) / 86400
                if days >= 20 { gaps.append(days) }
            }
            let recent = Array(gaps.suffix(4)).sorted()
            guard !recent.isEmpty else { continue }
            let median = recent[recent.count / 2]
            let cadence: BillingCadence
            if (25...45).contains(median) { cadence = .monthly } else if (340...390).contains(median) { cadence = .yearly } else { continue }
            let last = sorted.last!
            let period: Double = cadence == .monthly ? 31 : 366
            // A plan with no charge for more than one and a half periods has probably lapsed.
            guard now.timeIntervalSince(last.paidAt) / 86400 <= period * 1.5 else { continue }
            let template = SubscriptionSchedule(accountID: accountID, name: "", price: last.money, cadence: cadence, nextRenewal: last.paidAt)
            var next = template.advanced(from: last.paidAt)
            while next < Calendar.current.startOfDay(for: now) { next = template.advanced(from: next) }
            let lastThree = sorted.suffix(3).map(\.money.amount)
            let upgrade = last.description.range(of: "upgrade", options: .caseInsensitive) != nil
            let name = last.description.replacingOccurrences(of: " (upgrade)", with: "", options: .caseInsensitive)
            results.append(RenewalSuggestion(id: key, accountID: accountID, name: name, price: last.money, cadence: cadence, nextRenewal: next,
                                             lastPaid: last.paidAt, basedOn: sorted.count, estimated: upgrade || Set(lastThree).count > 1))
        }
        return results.sorted { $0.nextRenewal < $1.nextRenewal }
    }
}

public enum Ledger {
    public static func paidTotals(_ records: [PaymentRecord], since start: Date? = nil, through end: Date = .now) -> [Money] {
        var amounts: [String: Decimal] = [:]
        for record in records where !record.isVoided && record.paidAt <= end && (start == nil || record.paidAt >= start!) {
            amounts[record.money.currency, default: 0] += record.kind == .refund ? -record.money.amount : record.money.amount
        }
        return amounts.keys.sorted().map { Money(amounts[$0]!, $0) }
    }
    public static func creditGrantTotals(_ grants: [CreditGrant], since start: Date? = nil, through end: Date = .now) -> [Money] {
        var amounts: [String: Decimal] = [:]
        for grant in grants where !grant.isVoided && grant.grantedAt <= end && (start == nil || grant.grantedAt >= start!) {
            amounts[grant.money.currency, default: 0] += grant.money.amount
        }
        return amounts.keys.sorted().map { Money(amounts[$0]!, $0) }
    }
    public static func validate(_ record: PaymentRecord, existing: [PaymentRecord], now: Date = .now) throws {
        guard record.money.amount > 0, !record.money.amount.isNaN, Money.validCurrency(record.money.currency) else {
            throw ValidationError.message("Enter a positive amount and a supported currency code.")
        }
        guard record.paidAt <= now else { throw ValidationError.message("A completed payment cannot have a future date. Add a renewal schedule instead.") }
        guard !record.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ValidationError.message("Give this payment a name.") }
        let reference = record.reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reference.isEmpty && existing.contains(where: {
            !$0.isVoided && $0.id != record.id && $0.accountID == record.accountID && $0.reference.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(reference) == .orderedSame
        }) { throw ValidationError.message("This payment reference already exists for that account.") }
    }
    public static func validate(_ grant: CreditGrant, existing: [CreditGrant], now: Date = .now) throws {
        guard grant.money.amount > 0, !grant.money.amount.isNaN, Money.validCurrency(grant.money.currency) else {
            throw ValidationError.message("Enter a positive voucher/credit amount and a supported currency code.")
        }
        guard grant.grantedAt <= now else { throw ValidationError.message("A credit grant cannot have a future grant date.") }
        if let exp = grant.expiresAt, exp < grant.grantedAt {
            throw ValidationError.message("Expiry date must be on or after the grant date.")
        }
        guard !grant.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.message("Give this credit grant a description.")
        }
        let reference = grant.reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reference.isEmpty && existing.contains(where: {
            !$0.isVoided && $0.id != grant.id && $0.accountID == grant.accountID && $0.reference.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(reference) == .orderedSame
        }) { throw ValidationError.message("This credit grant reference already exists for that account.") }
    }
    public static func validate(_ schedule: SubscriptionSchedule) throws {
        guard schedule.price.amount > 0, !schedule.price.amount.isNaN, Money.validCurrency(schedule.price.currency),
              !schedule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.message("Enter a subscription name, positive amount and supported currency.")
        }
    }
}

public enum ValidationError: LocalizedError, Equatable {
    case message(String)
    public var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

public struct ReleaseItem: Codable, Identifiable, Hashable {
    public var id: Int
    public var title: String
    public var tag: String
    public var url: URL
    public var publishedAt: Date?
    public var prerelease: Bool
    /// The start of the release notes, as plain text.
    public var summary: String?
    public init(id: Int, title: String, tag: String, url: URL, publishedAt: Date?, prerelease: Bool, summary: String? = nil) {
        self.id = id; self.title = title; self.tag = tag; self.url = url; self.publishedAt = publishedAt; self.prerelease = prerelease
        self.summary = summary
    }
}

public struct WatchedRepository: Codable, Identifiable, Hashable {
    public var id: UUID
    public var slug: String
    public var releases: [ReleaseItem]
    public var includePrereleases: Bool
    public var lastAttempt: Date?
    public var lastSuccess: Date?
    public var lastError: String?
    public var etag: String?
    public var nextAllowedRefresh: Date?
    public init(id: UUID = UUID(), slug: String, includePrereleases: Bool = false) {
        self.id = id; self.slug = slug; self.releases = []; self.includePrereleases = includePrereleases
    }
    public static func parseSlug(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("https://github.com/") { text.removeFirst("https://github.com/".count) }
        if text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix(".git") { text.removeLast(4) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts[0].range(of: #"^[A-Za-z0-9][A-Za-z0-9-]{0,38}$"#, options: .regularExpression) != nil,
              parts[1].range(of: #"^[A-Za-z0-9_.-]{1,100}$"#, options: .regularExpression) != nil,
              parts[1] != ".", parts[1] != ".." else { return nil }
        return text
    }
}

public struct PersistentState: Codable, Equatable {
    public var schemaVersion: Int = 1
    public var mcpTrackingEnabled: Bool?
    public var mcpScan: MCPScan?
    public var mcpPurchases: [MCPPurchase]?
    public var accounts: [ConnectedAccount] = []
    public var payments: [PaymentRecord] = []
    public var subscriptions: [SubscriptionSchedule] = []
    public var repositories: [WatchedRepository] = []
    // Optional additions preserve the original schema-1 scaffold files.
    public var historyCoverage: HistoryCoverage?
    public var githubRequests: [Date]?
    public var githubBackoffUntil: Date?
    public var dismissedSuggestions: [String]?
    /// Currency used to combine spending views. Nil shows each currency separately.
    public var displayCurrency: String?
    /// Monthly spending budget, compared against this month's payments in its currency.
    public var monthlyBudget: Money?
    public var monthlyBudgetHistory: [String: MonthlyBudgetRecord]?
    public var reviewedMonths: [String]?
    /// Refresh live wallets in the background while the app runs. Nil means on.
    public var autoRefresh: Bool?
    public var events: [TimelineEvent]?
    public var productUpdatesEnabled: Bool?
    public var productSnapshots: [String: ProductSnapshot]?
    public var productChecks: [String: Date]?
    public var productErrors: [String: String]?
    public var timelineReadAt: Date?
    public var timelineCheckedAt: Date?
    /// X accounts to follow in the timeline, without the @.
    public var xHandles: [String]?
    public var xUserIDs: [String: String]?
    public var xSinceIDs: [String: String]?
    /// X API reads per month ("yyyy-MM"), for the cost estimate.
    public var xPostReads: [String: Int]?
    public var xUserLookups: [String: Int]?
    /// Repositories already followed once for a wallet, so removing one sticks.
    public var autoFollowed: [String]?
    /// AI news feeds and new-model listings in the Timeline. Nil means on.
    public var newsFeeds: Bool?
    public var newModels: Bool?
    public var modelsCheckedAt: Date?
    /// User-created custom stack tags shown as Tag Islands in the Account Graph.
    public var customTags: [String]?
    /// Non-cash promotional credits and vouchers (strictly separate from cash payments).
    public var creditGrants: [CreditGrant]?
    /// Crash-safe ring buffer of proposal IDs already applied to state.json so archive failures can never double-post.
    public var appliedProposalIDs: [UUID]?
    /// User-controlled agentic trust tier (defaults to .supervised).
    public var agentAutoApplyMode: AgentAutoApplyMode?
    /// Per-changeset safety ceiling when agentAutoApplyMode == .autopilot (defaults to 100 USD).
    public var agentAutoApplyCap: Money?
    public init() {}
}

public struct HistoryCoverage: Codable, Equatable {
    public var start: Date
    public var completeForPeriod: Bool
    public init(start: Date, completeForPeriod: Bool) { self.start = start; self.completeForPeriod = completeForPeriod }
}

public struct InitialSubscriptionSetup: Equatable {
    public var name: String
    public var price: Money
    public var cadence: BillingCadence
    public var nextRenewal: Date
    public var autoRecord: Bool
    /// When set, records a confirmed subscription payment on this date atomically with the schedule.
    public var paidAt: Date?
    public var reference: String
    public init(name: String, price: Money, cadence: BillingCadence = .monthly, nextRenewal: Date,
                autoRecord: Bool = true, paidAt: Date? = nil, reference: String = "") {
        self.name = name; self.price = price; self.cadence = cadence; self.nextRenewal = nextRenewal
        self.autoRecord = autoRecord; self.paidAt = paidAt; self.reference = reference
    }
}

/// Advises on linking subscriptions to the right wallet and catches common prepaid-vs-subscription mistakes.
public enum SubscriptionWiringAdvisor {
    public struct MismatchWarning: Equatable {
        public var message: String
        public var suggestedAccount: ConnectedAccount?
        public init(message: String, suggestedAccount: ConnectedAccount?) {
            self.message = message; self.suggestedAccount = suggestedAccount
        }
    }

    private static let siblingSubscriptions: [String: [String]] = [
        "x-api": ["grok-subscription"],
        "xai": ["grok-subscription"],
        "claude-api": ["claude-subscription"],
        "openai-api": ["codex", "chatgpt"],
        "gemini-api": ["gemini-consumer"],
        "perplexity-api": ["perplexity"]
    ]

    /// Suggests the best-matching account for a typed subscription plan name, strongly preferring
    /// consumer subscription / allowance wallets over prepaid API consoles.
    public static func suggestedAccount(forPlanName rawName: String, in accounts: [ConnectedAccount]) -> ConnectedAccount? {
        let query = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard query.count >= 2, !accounts.isEmpty else { return nil }
        let tokens = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 2 }

        var best: (account: ConnectedAccount, score: Int)?
        for account in accounts {
            let integration = Catalogue.integration(account.integrationID)
            let providerName = (integration?.name ?? account.integrationID).lowercased()
            let label = account.label.lowercased()
            let id = account.integrationID.lowercased()
            let billing = integration?.billing

            var score = 0
            // Explicit consumer keyword matches
            if (query.contains("grok") || query.contains("supergrok")) && id == "grok-subscription" { score += 120 }
            if (query.contains("claude") || query.contains("max") || query.contains("pro")) && query.contains("claude") && id == "claude-subscription" { score += 120 }
            if (query.contains("chatgpt") || query.contains("codex")) && (id == "codex" || id == "chatgpt") { score += 120 }
            if (query.contains("google") || query.contains("gemini")) && id == "gemini-consumer" { score += 120 }
            if query.contains("perplexity") && id == "perplexity" { score += 120 }
            if query.contains("cursor") && id == "cursor" { score += 110 }
            if query.contains("copilot") && id == "copilot" { score += 110 }
            if query.contains("windsurf") && id == "windsurf" { score += 110 }
            if query.contains("mcp") && (id == "mcp-service" || label.contains("mcp")) { score += 100 }

            if !label.isEmpty && (query.contains(label) || label.contains(query)) { score += 70 }
            if providerName.contains(query) { score += 60 }
            for token in tokens {
                if label.contains(token) { score += 35 }
                if providerName.contains(token) { score += 25 }
                if id.contains(token) { score += 20 }
            }
            guard score > 0 else { continue }

            // Bias strongly toward subscription / allowance accounts and away from prepaid API consoles.
            switch billing {
            case .subscription: score += 30
            case .allowance: score += 24
            case .prepaid: score -= 25
            case .payAsYouGo: score -= 10
            case .none: break
            }
            if score > 0 && (best == nil || score > best!.score) {
                best = (account, score)
            }
        }
        return best?.account
    }

    /// Flags when a recurring subscription is pointed at a prepaid API credit wallet (such as X Developer Console or xAI API).
    public static func mismatchWarning(for account: ConnectedAccount?, in accounts: [ConnectedAccount]) -> MismatchWarning? {
        guard let account, let integration = Catalogue.integration(account.integrationID), integration.billing == .prepaid else {
            return nil
        }
        if let siblingIDs = siblingSubscriptions[account.integrationID],
           let sibling = accounts.first(where: { siblingIDs.contains($0.integrationID) }) {
            let siblingName = Catalogue.integration(sibling.integrationID)?.name ?? sibling.integrationID
            return MismatchWarning(
                message: "\(integration.name) is a prepaid API balance — did you mean \(siblingName) · \(sibling.label)?",
                suggestedAccount: sibling
            )
        }
        return MismatchWarning(
            message: "\(integration.name) tracks prepaid API credits (top-ups belong in Payments). Only link a subscription here if it renews on a fixed schedule.",
            suggestedAccount: nil
        )
    }
}

public extension PersistentState {
    var activePayments: [PaymentRecord] { payments.filter { !$0.isVoided } }
    var activeCreditGrants: [CreditGrant] { (creditGrants ?? []).filter { !$0.isVoided } }
    var effectiveAutoApplyMode: AgentAutoApplyMode { agentAutoApplyMode ?? .supervised }
    var effectiveAutoApplyCap: Money { agentAutoApplyCap ?? Money(100, displayCurrency ?? "USD") }

    /// Deterministic SHA-256 hash scoped strictly to financial ledger fields (accounts identity/metadata,
    /// payments, subscriptions, creditGrants). Completely immune to volatile background polling fields
    /// (lastAttempt, snapshot, events, githubRequests, mcpScan).
    var ledgerStateHash: String {
        struct AccountDigest: Encodable {
            let id: UUID; let integrationID: String; let label: String; let mode: ConnectionMode
            let loginIdentity: String?; let billingPlatform: String?; let billingIdentity: String?; let tags: [String]?
        }
        struct DigestPayload: Encodable {
            let accounts: [AccountDigest]
            let payments: [PaymentRecord]
            let subscriptions: [SubscriptionSchedule]
            let creditGrants: [CreditGrant]
        }
        let payload = DigestPayload(
            accounts: accounts.sorted { $0.id.uuidString < $1.id.uuidString }.map {
                AccountDigest(id: $0.id, integrationID: $0.integrationID, label: $0.label, mode: $0.mode,
                              loginIdentity: $0.loginIdentity, billingPlatform: $0.billingPlatform,
                              billingIdentity: $0.billingIdentity, tags: $0.tags)
            },
            payments: payments.sorted { $0.id.uuidString < $1.id.uuidString },
            subscriptions: subscriptions.sorted { $0.id.uuidString < $1.id.uuidString },
            creditGrants: (creditGrants ?? []).sorted { $0.id.uuidString < $1.id.uuidString }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = (try? encoder.encode(payload)) ?? Data()
        return SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    var coverageStart: Date? { historyCoverage?.start ?? activePayments.map(\.paidAt).min() }
    var coverageDescription: String {
        guard let start = coverageStart else { return "No payment history recorded" }
        let status = historyCoverage?.completeForPeriod == true ? "Confirmed complete for this period" : "Partial history"
        return "Recorded since \(start.formatted(date: .abbreviated, time: .omitted)) · \(status)"
    }
    func visibleReleases(for repository: WatchedRepository) -> [ReleaseItem] {
        repository.releases.filter { repository.includePrereleases || !$0.prerelease }
    }
    /// Preferred default currency for new payments and subscriptions: respects Display Currency first.
    func defaultCurrency(localeCurrency: String? = Locale.current.currency?.identifier) -> String {
        if let display = displayCurrency?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           Money.validCurrency(display) {
            return display
        }
        var counts: [String: Int] = [:]
        for sub in subscriptions where Money.validCurrency(sub.price.currency) {
            counts[sub.price.currency.uppercased(), default: 0] += 2
        }
        for pay in activePayments where Money.validCurrency(pay.money.currency) {
            counts[pay.money.currency.uppercased(), default: 0] += 1
        }
        if let top = counts.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value })?.key {
            return top
        }
        if let local = localeCurrency?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           Money.validCurrency(local) {
            return local
        }
        return "USD"
    }
    /// Active (non-paused) subscription schedule linked to a wallet, preferring the next upcoming renewal.
    func activeSubscription(for accountID: UUID, now: Date = .now) -> SubscriptionSchedule? {
        subscriptions
            .filter { $0.accountID == accountID && !$0.isPaused(at: now) }
            .sorted { $0.nextRenewal < $1.nextRenewal }
            .first
    }
    /// All subscription schedules (active and paused) linked to a wallet.
    func subscriptions(for accountID: UUID) -> [SubscriptionSchedule] {
        subscriptions
            .filter { $0.accountID == accountID }
            .sorted { $0.nextRenewal < $1.nextRenewal }
    }
    /// Deduplicated, sorted list of all login and billing identities already saved on this Mac.
    var savedIdentities: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in accounts.flatMap({ [$0.trimmedLoginIdentity, $0.trimmedBillingIdentity] }).compactMap({ $0 }) {
            if seen.insert(raw.lowercased()).inserted { result.append(raw) }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
    /// Accounts that still lack a sign-in identity (useful for quick batch wiring in the Account Graph).
    var unwiredAccounts: [ConnectedAccount] {
        accounts.filter { $0.trimmedLoginIdentity == nil && $0.trimmedBillingIdentity == nil }
    }
}
