import Foundation
import Combine

@MainActor
public final class AppStore: ObservableObject {
    public typealias BalanceLoader = (String, String, Date) async throws -> BalanceSnapshot
    public typealias ReleaseLoader = (WatchedRepository, Date) async throws -> GitHubFetchResult
    @Published public private(set) var state = PersistentState()
    @Published public private(set) var refreshingAccounts: Set<UUID> = []
    @Published public private(set) var refreshingRepositories: Set<UUID> = []
    @Published public private(set) var loadFailure: String?
    @Published public var notice: String?
    @Published public private(set) var rates: RateTable?
    @Published public private(set) var refreshingRates = false
    public typealias RateLoader = ([String], Date, Date) async throws -> RateTable
    public typealias StatusLoader = (StatusFeed) async throws -> Data
    public typealias PostLoader = (_ token: String, _ handle: String, _ userID: String?, _ sinceID: String?) async throws -> XClient.Result
    private let rateLoader: RateLoader
    public typealias FeedLoader = (URL) async throws -> Data
    let statusLoader: StatusLoader
    let postLoader: PostLoader
    let feedLoader: FeedLoader
    @Published public internal(set) var refreshingTimeline = false
    @Published public internal(set) var hasXToken = false
    @Published public internal(set) var timelineErrors: [String: String] = [:]
    @Published public private(set) var pendingProposals: [AgentProposal] = []
    @Published public private(set) var proposalHistory: [AgentProposal] = []
    public let repository: StateRepository
    let vault: CredentialVault
    private let balances: BalanceLoader
    private let releases: ReleaseLoader

    public init(repository: StateRepository, vault: CredentialVault = KeychainVault(),
                balances: @escaping BalanceLoader = { try await BalanceClient().fetch(integrationID: $0, credential: $1, now: $2) },
                releases: @escaping ReleaseLoader = { try await GitHubClient().fetch($0, now: $1) },
                rates rateLoader: @escaping RateLoader = { try await ExchangeRates.fetch(currencies: $0, since: $1, now: $2) },
                status: @escaping StatusLoader = { try await StatusFeedClient().fetch($0) },
                posts: @escaping PostLoader = { try await XClient().fetch(token: $0, handle: $1, userID: $2, sinceID: $3) },
                feeds: @escaping FeedLoader = { try await FeedClient().fetch($0) }) {
        self.repository = repository; self.vault = vault; self.balances = balances; self.releases = releases; self.rateLoader = rateLoader
        self.statusLoader = status; self.postLoader = posts; self.feedLoader = feeds
        self.hasXToken = ((try? vault.read(accountID: Self.xTokenID)) ?? nil) != nil
        self.rates = RateStore(directory: repository.directory).load()
        do { state = try repository.load() }
        catch { loadFailure = "Could not load saved data: \(error.localizedDescription) Review Local Backups to recover a saved copy. The original file has been preserved; saving is disabled." }
        reloadProposals()
    }
    func change(_ update: (inout PersistentState) throws -> Void) throws {
        guard loadFailure == nil else { throw ValidationError.message("Saving is disabled because the saved data could not be loaded.") }
        var next = state
        try update(&next)
        guard next != state else { return }
        try repository.save(next)
        state = next
    }
    private func validateCredential(_ credential: String) throws -> String {
        let value = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 4096, value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw ValidationError.message("Enter a credential without line breaks.")
        }
        return value
    }
    private func cleanLoginField(_ raw: String?, maxLength: Int = 200) throws -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        guard value.count <= maxLength, value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw ValidationError.message("Enter a single-line email, handle, rail or tag.")
        }
        return value
    }
    private func cleanTags(_ raw: [String]?) throws -> [String]? {
        guard let raw else { return nil }
        var seen = Set<String>()
        var cleaned: [String] = []
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard trimmed.count <= 40, trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                throw ValidationError.message("Tags must be single-line and 40 characters or fewer.")
            }
            if seen.insert(trimmed.lowercased()).inserted { cleaned.append(trimmed) }
        }
        return cleaned.isEmpty ? nil : cleaned
    }
    @discardableResult
    public func addAccount(integrationID: String, label: String, billingScope: String, mode: ConnectionMode, credential: String = "",
                           loginIdentity: String? = nil, loginMethod: String? = nil,
                           billingPlatform: String? = nil, billingIdentity: String? = nil,
                           tags: [String]? = nil, notes: String? = nil) throws -> ConnectedAccount {
        try addAccountWithPlan(integrationID: integrationID, label: label, billingScope: billingScope, mode: mode,
                               credential: credential, loginIdentity: loginIdentity, loginMethod: loginMethod,
                               billingPlatform: billingPlatform, billingIdentity: billingIdentity,
                               tags: tags, notes: notes, initialSubscription: nil)
    }

    /// Creates a wallet, and optionally its initial recurring subscription schedule and confirmed first
    /// payment, in a single atomic transaction so manual subscriptions are always linked to the exact wallet.
    @discardableResult
    public func addAccountWithPlan(integrationID: String, label: String, billingScope: String, mode: ConnectionMode, credential: String = "",
                                   loginIdentity: String? = nil, loginMethod: String? = nil,
                                   billingPlatform: String? = nil, billingIdentity: String? = nil,
                                   tags: [String]? = nil, notes: String? = nil,
                                   initialSubscription: InitialSubscriptionSetup? = nil,
                                   now: Date = .now) throws -> ConnectedAccount {
        guard loadFailure == nil else { throw ValidationError.message("Repair the saved data before adding an account.") }
        guard let integration = Catalogue.integration(integrationID), integration.category != .discovery, integration.category != .development else {
            throw ValidationError.message("Choose a financial service from the catalogue.")
        }
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let owner = billingScope.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = try cleanLoginField(loginIdentity)
        let method = try cleanLoginField(loginMethod, maxLength: 60)
        let platform = try cleanLoginField(billingPlatform, maxLength: 80)
        let biller = try cleanLoginField(billingIdentity)
        let cleanedTags = try cleanTags(tags)
        let cleanedNotes = try cleanLoginField(notes, maxLength: 300)
        guard !name.isEmpty else { throw ValidationError.message("Give this account a label.") }
        guard !state.accounts.contains(where: { $0.integrationID == integrationID && $0.label.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw ValidationError.message("An account with this label already exists for this service.")
        }
        if mode == .live {
            guard integration.status == .ready else { throw ValidationError.message("This connector is planned. Use manual records instead.") }
            guard !owner.isEmpty else { throw ValidationError.message("Name the billing owner so keys for the same account are not counted twice.") }
            guard !state.accounts.contains(where: { $0.mode == .live && $0.integrationID == integrationID && $0.billingScope.caseInsensitiveCompare(owner) == .orderedSame }) else {
                throw ValidationError.message("That billing owner is already connected. Replace its key instead of adding the balance again.")
            }
        }
        if mode == .live && !integration.needsCredential && state.accounts.contains(where: { $0.mode == .live && $0.integrationID == integrationID }) {
            throw ValidationError.message("This connection reads the single account signed in on this Mac, and it is already connected.")
        }
        let storesCredential = mode == .live && integration.needsCredential
        let validatedCredential = storesCredential ? try validateCredential(credential) : ""
        let account = ConnectedAccount(integrationID: integrationID, label: name, billingScope: owner, mode: mode,
                                       loginIdentity: identity, loginMethod: method,
                                       billingPlatform: platform, billingIdentity: biller,
                                       tags: cleanedTags, notes: cleanedNotes)

        var scheduleToSave: SubscriptionSchedule?
        var paymentToSave: PaymentRecord?
        if let setup = initialSubscription {
            let cleanPlanName = setup.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let schedule = SubscriptionSchedule(
                accountID: account.id,
                name: cleanPlanName.isEmpty ? integration.name : cleanPlanName,
                price: Money(setup.price.amount, setup.price.currency.trimmingCharacters(in: .whitespacesAndNewlines)),
                cadence: setup.cadence,
                nextRenewal: setup.nextRenewal,
                autoRecord: setup.autoRecord,
                createdAt: now,
                status: .active
            )
            try Ledger.validate(schedule)
            scheduleToSave = schedule
            if let paidAt = setup.paidAt {
                let payment = PaymentRecord(
                    accountID: account.id,
                    description: schedule.name,
                    kind: .subscription,
                    money: schedule.price,
                    paidAt: paidAt,
                    reference: setup.reference.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                try Ledger.validate(payment, existing: state.payments, now: now)
                paymentToSave = payment
            }
        }

        if storesCredential { try vault.write(validatedCredential, accountID: account.id) }
        do {
            try change { next in
                next.accounts.append(account)
                if let scheduleToSave { next.subscriptions.append(scheduleToSave) }
                if let paymentToSave {
                    next.payments.append(paymentToSave)
                    if let coverage = next.historyCoverage, paymentToSave.paidAt < coverage.start {
                        next.historyCoverage = .init(start: paymentToSave.paidAt, completeForPeriod: false)
                    }
                }
            }
        } catch {
            if storesCredential { try? vault.delete(accountID: account.id) }
            throw error
        }
        followWalletRepositories()
        return account
    }
    public func updateAccount(_ id: UUID, label: String, credential: String,
                              loginIdentity: String?? = nil, loginMethod: String?? = nil,
                              billingPlatform: String?? = nil, billingIdentity: String?? = nil,
                              tags: [String]?? = nil, notes: String?? = nil) throws {
        guard let account = state.accounts.first(where: { $0.id == id }), !refreshingAccounts.contains(id), loadFailure == nil else {
            throw ValidationError.message("Wait for the account refresh to finish, then try again.")
        }
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !state.accounts.contains(where: { $0.id != id && $0.integrationID == account.integrationID && $0.label.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw ValidationError.message("Enter a unique account label for this service.")
        }
        let parsedIdentity: String?? = try loginIdentity.map { try cleanLoginField($0) }
        let parsedMethod: String?? = try loginMethod.map { try cleanLoginField($0, maxLength: 60) }
        let parsedPlatform: String?? = try billingPlatform.map { try cleanLoginField($0, maxLength: 80) }
        let parsedBiller: String?? = try billingIdentity.map { try cleanLoginField($0) }
        let parsedTags: [String]?? = try tags.map { try cleanTags($0) }
        let parsedNotes: String?? = try notes.map { try cleanLoginField($0, maxLength: 300) }
        let replacing = account.mode == .live && !credential.isEmpty && Catalogue.integration(account.integrationID)?.needsCredential != false
        let previous = replacing ? try vault.read(accountID: id) : nil
        if replacing { try vault.write(try validateCredential(credential), accountID: id) }
        do {
            try change { next in
                let index = next.accounts.firstIndex { $0.id == id }!
                next.accounts[index].label = name
                if let parsedIdentity { next.accounts[index].loginIdentity = parsedIdentity }
                if let parsedMethod { next.accounts[index].loginMethod = parsedMethod }
                if let parsedPlatform { next.accounts[index].billingPlatform = parsedPlatform }
                if let parsedBiller { next.accounts[index].billingIdentity = parsedBiller }
                if let parsedTags { next.accounts[index].tags = parsedTags }
                if let parsedNotes { next.accounts[index].notes = parsedNotes }
                if replacing { next.accounts[index].lastError = nil; next.accounts[index].lastAttempt = nil }
            }
        } catch {
            if replacing {
                if let previous { try? vault.write(previous, accountID: id) }
                else { try? vault.delete(accountID: id) }
            }
            throw error
        }
    }

    public func setAccountTags(_ id: UUID, tags: [String]) throws {
        let cleaned = try cleanTags(tags)
        try change { next in
            guard let index = next.accounts.firstIndex(where: { $0.id == id }) else { return }
            next.accounts[index].tags = cleaned
        }
    }

    public func toggleAccountTag(_ id: UUID, tag: String) throws {
        guard let account = state.accounts.first(where: { $0.id == id }) else { return }
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var current = account.hasExplicitTags ? account.explicitTags : account.effectiveTags
        if let idx = current.firstIndex(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            current.remove(at: idx)
        } else {
            current.append(trimmed)
        }
        try setAccountTags(id, tags: current)
    }

    /// Moves a wallet's primary Tag Island assignment (used by drag-and-drop in the Account Graph).
    public func moveAccountToTag(_ id: UUID, targetTag: String) throws {
        guard let account = state.accounts.first(where: { $0.id == id }) else { return }
        let trimmed = targetTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let existing = account.hasExplicitTags ? account.explicitTags : account.effectiveTags
        let secondary = existing.dropFirst().filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        try setAccountTags(id, tags: [trimmed] + secondary)
    }

    public struct AccountWiringDraft: Equatable {
        public var id: UUID
        public var loginIdentity: String?
        public var loginMethod: String?
        public var billingPlatform: String?
        public var billingIdentity: String?
        public var tags: [String]?
        public init(id: UUID, loginIdentity: String? = nil, loginMethod: String? = nil,
                    billingPlatform: String? = nil, billingIdentity: String? = nil, tags: [String]? = nil) {
            self.id = id; self.loginIdentity = loginIdentity; self.loginMethod = loginMethod
            self.billingPlatform = billingPlatform; self.billingIdentity = billingIdentity; self.tags = tags
        }
    }

    /// Updates wiring (sign-in identity, billing rail, payer, tags) for many accounts in one atomic save.
    public func batchUpdateAccountWiring(_ drafts: [AccountWiringDraft]) throws {
        var cleaned: [(UUID, String?, String?, String?, String?, [String]?)] = []
        for draft in drafts {
            let identity = try cleanLoginField(draft.loginIdentity)
            let method = try cleanLoginField(draft.loginMethod, maxLength: 60)
            let platform = try cleanLoginField(draft.billingPlatform, maxLength: 80)
            let biller = try cleanLoginField(draft.billingIdentity)
            let tags = try cleanTags(draft.tags)
            cleaned.append((draft.id, identity, method, platform, biller, tags))
        }
        try change { next in
            for (id, identity, method, platform, biller, tags) in cleaned {
                guard let index = next.accounts.firstIndex(where: { $0.id == id }) else { continue }
                next.accounts[index].loginIdentity = identity
                next.accounts[index].loginMethod = method
                next.accounts[index].billingPlatform = platform
                next.accounts[index].billingIdentity = biller
                if let tags { next.accounts[index].tags = tags }
            }
        }
    }

    public func updateAccountWiring(_ id: UUID, loginIdentity: String?, loginMethod: String?,
                                    billingPlatform: String?, billingIdentity: String?, notes: String? = nil) throws {
        let identity = try cleanLoginField(loginIdentity)
        let method = try cleanLoginField(loginMethod, maxLength: 60)
        let platform = try cleanLoginField(billingPlatform, maxLength: 80)
        let biller = try cleanLoginField(billingIdentity)
        let cleanedNotes = try cleanLoginField(notes, maxLength: 300)
        try change { next in
            guard let index = next.accounts.firstIndex(where: { $0.id == id }) else { return }
            next.accounts[index].loginIdentity = identity
            next.accounts[index].loginMethod = method
            next.accounts[index].billingPlatform = platform
            next.accounts[index].billingIdentity = biller
            next.accounts[index].notes = cleanedNotes
        }
    }

    public func applyDefaultTagsToUntagged() throws {
        try change { next in
            for i in next.accounts.indices where !next.accounts[i].hasExplicitTags {
                next.accounts[i].tags = AccountTag.defaultTags(for: next.accounts[i].integrationID)
            }
        }
    }

    public func addCustomTag(_ raw: String) throws {
        guard let trimmed = try cleanLoginField(raw, maxLength: 40) else {
            throw ValidationError.message("Enter a tag name.")
        }
        try change { next in
            var tags = next.customTags ?? []
            if !tags.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) &&
               AccountTag.preset(named: trimmed) == nil {
                tags.append(trimmed)
                next.customTags = tags
            }
        }
    }

    public func removeCustomTag(_ tag: String) throws {
        try change { next in
            next.customTags?.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame }
            if next.customTags?.isEmpty == true { next.customTags = nil }
        }
    }
    /// Turns a live wallet into manual records, keeping its payments and schedules. For providers whose
    /// connector cannot work for this account, such as Anthropic's Cost API on an individual account.
    public func switchToManual(_ id: UUID) throws {
        guard !refreshingAccounts.contains(id), loadFailure == nil else { throw ValidationError.message("Wait for the refresh to finish.") }
        guard state.accounts.contains(where: { $0.id == id && $0.mode == .live }) else { return }
        try change { next in
            guard let index = next.accounts.firstIndex(where: { $0.id == id }) else { return }
            next.accounts[index].mode = .manual
            next.accounts[index].snapshot = nil
            next.accounts[index].lastError = nil
            next.accounts[index].lastAttempt = nil
        }
        try? vault.delete(accountID: id)
    }

    public func removeAccount(_ id: UUID) throws {
        guard !refreshingAccounts.contains(id), loadFailure == nil else { throw ValidationError.message("Wait for the refresh to finish.") }
        guard !state.payments.contains(where: { $0.accountID == id }), !state.subscriptions.contains(where: { $0.accountID == id }) else {
            throw ValidationError.message("This account has financial records. Remove or reassign those records first.")
        }
        let previous = try vault.read(accountID: id)
        try vault.delete(accountID: id)
        do { try change { $0.accounts.removeAll { $0.id == id } } }
        catch { if let previous { try? vault.write(previous, accountID: id) }; throw error }
    }
    /// Previews importing rows without modifying state, returning the exact reconciliation plan.
    public func previewImport(_ rows: [PaymentImport.Row], now: Date = .now) throws -> PaymentImport.Plan {
        guard loadFailure == nil else { throw ValidationError.message("Repair the saved data before importing.") }
        return try PaymentImport.plan(rows, into: state, now: now)
    }
    /// Adds imported payments in one save. Rows already recorded (same wallet and receipt
    /// reference, or same wallet, day, amount and description) are skipped. Missing wallets for
    /// a named service are created as manual accounts. Any invalid row rejects the whole file.
    @discardableResult
    public func importPayments(_ rows: [PaymentImport.Row], now: Date = .now) throws -> PaymentImport.Summary {
        guard loadFailure == nil else { throw ValidationError.message("Repair the saved data before importing.") }
        var summary = PaymentImport.Summary()
        try change { next in
            let plan = try PaymentImport.plan(rows, into: next, now: now)
            next = plan.nextState
            for payment in next.payments where !payment.autoRecorded && payment.kind == .subscription {
                Self.reconcileDueManualSchedule(for: payment, in: &next, now: now)
            }
            summary = plan.summary
        }
        return summary
    }
    /// If a confirmed subscription payment unambiguously settles a single active overdue/due manual
    /// schedule on the same wallet, advance that schedule to its next billing date atomically.
    private static func reconcileDueManualSchedule(for payment: PaymentRecord, in state: inout PersistentState, now: Date) {
        guard !payment.autoRecorded, payment.kind == .subscription, let accountID = payment.accountID else { return }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let matchingIndices = state.subscriptions.indices.filter { idx in
            let sub = state.subscriptions[idx]
            guard sub.accountID == accountID, sub.willRenew(at: now), !sub.recordsAutomatically else { return false }
            let dueDay = cal.startOfDay(for: sub.nextRenewal)
            guard dueDay <= today else { return false }
            let windowStart = cal.date(byAdding: .day, value: -7, to: dueDay) ?? dueDay.addingTimeInterval(-7 * 86400)
            return payment.paidAt >= windowStart && payment.paidAt <= now
        }
        guard matchingIndices.count == 1, let idx = matchingIndices.first else { return }
        var updated = state.subscriptions[idx]
        updated.nextRenewal = RenewalCheckIn.advancedNextRenewal(for: updated, now: now)
        updated.snoozedUntil = nil
        if updated.isStoppedByEndDate(updated.nextRenewal) {
            updated.status = .paused
            updated.pausedAt = updated.endsOn ?? now
            updated.endsOn = nil
        }
        state.subscriptions[idx] = updated
    }
    public func savePayment(_ record: PaymentRecord, now: Date = .now) throws {
        try Ledger.validate(record, existing: state.payments, now: now)
        try validateAccount(record.accountID)
        try change { next in
            if let index = next.payments.firstIndex(where: { $0.id == record.id }) {
                var edited = record
                edited.createdAt = next.payments[index].createdAt
                edited.detection = next.payments[index].detection
                edited.sourceReference = next.payments[index].sourceReference
                edited.confirmedAt = now
                next.payments[index] = edited
            }
            else { next.payments.append(record) }
            if let coverage = next.historyCoverage, record.paidAt < coverage.start {
                next.historyCoverage = .init(start: record.paidAt, completeForPeriod: false)
            }
            Self.reconcileDueManualSchedule(for: record, in: &next, now: now)
        }
    }
    public func removePayment(_ id: UUID) throws {
        try change { next in
            next.payments.removeAll { $0.id == id }
            next.mcpPurchases?.removeAll { $0.paymentID == id }
            if next.historyCoverage != nil { next.historyCoverage?.completeForPeriod = false }
        }
    }
    public func saveSubscription(_ schedule: SubscriptionSchedule) throws {
        try Ledger.validate(schedule); try validateAccount(schedule.accountID)
        var cleaned = schedule
        if cleaned.status == .paused { cleaned.endsOn = nil }
        try change { next in
            if let index = next.subscriptions.firstIndex(where: { $0.id == cleaned.id }) { next.subscriptions[index] = cleaned }
            else { next.subscriptions.append(cleaned) }
        }
    }
    public func removeSubscription(_ id: UUID) throws { try change { $0.subscriptions.removeAll { $0.id == id } } }

    /// Immediately pauses/cancels a subscription schedule while keeping its configuration and past payments.
    public func pauseSubscription(_ id: UUID, now: Date = .now) throws {
        try change { next in
            guard let index = next.subscriptions.firstIndex(where: { $0.id == id }) else { return }
            next.subscriptions[index].status = .paused
            next.subscriptions[index].endsOn = nil
            next.subscriptions[index].pausedAt = now
            next.subscriptions[index].snoozedUntil = nil
        }
    }

    /// Sets or clears an end/cancellation date. If the end date is today or earlier, pauses immediately.
    public func scheduleCancellation(_ id: UUID, on endDate: Date?, now: Date = .now) throws {
        try change { next in
            guard let index = next.subscriptions.firstIndex(where: { $0.id == id }) else { return }
            guard let endDate else {
                next.subscriptions[index].endsOn = nil
                return
            }
            if Calendar.current.startOfDay(for: now) >= Calendar.current.startOfDay(for: endDate) {
                next.subscriptions[index].status = .paused
                next.subscriptions[index].endsOn = nil
                next.subscriptions[index].pausedAt = endDate
            } else {
                next.subscriptions[index].status = .active
                next.subscriptions[index].endsOn = endDate
                next.subscriptions[index].pausedAt = nil
            }
        }
    }

    /// Resumes a paused or cancelling schedule with a new renewal date, without back-filling missed months.
    public func resumeSubscription(_ id: UUID, nextRenewal: Date, price: Money? = nil, autoRecord: Bool? = nil, now: Date = .now) throws {
        guard let current = state.subscriptions.first(where: { $0.id == id }) else { return }
        var updated = current
        updated.status = .active
        updated.endsOn = nil
        updated.pausedAt = nil
        updated.resumedAt = now
        updated.nextRenewal = nextRenewal
        updated.snoozedUntil = nil
        if let price { updated.price = price }
        if let autoRecord { updated.autoRecord = autoRecord }
        try Ledger.validate(updated)
        try change { next in
            guard let index = next.subscriptions.firstIndex(where: { $0.id == id }) else { return }
            next.subscriptions[index] = updated
        }
    }

    /// Records every renewal that has fallen due for active schedules set to record automatically, then
    /// moves each schedule to its next date. Renewals dated before the schedule existed (or before it was
    /// resumed) are never back-filled, and schedules whose cancellation date has arrived pause automatically
    /// without recording a charge on or after that date. Safe to call repeatedly.
    @discardableResult
    public func recordDueRenewals(now: Date = .now) -> [PaymentRecord] {
        guard loadFailure == nil else { return [] }
        var recorded: [PaymentRecord] = []
        let today = Calendar.current.startOfDay(for: now)
        do {
            try change { next in
                for index in next.subscriptions.indices {
                    var schedule = next.subscriptions[index]
                    if schedule.status == .paused { continue }
                    if schedule.createdAt == nil { schedule.createdAt = now }
                    let anchor = max(schedule.createdAt!, schedule.resumedAt ?? .distantPast)
                    let earliest = Calendar.current.startOfDay(for: anchor)
                    if schedule.recordsAutomatically {
                        var guardCount = 0
                        while schedule.nextRenewal <= now, schedule.nextRenewal >= earliest, guardCount < 60 {
                            if schedule.isStoppedByEndDate(schedule.nextRenewal) { break }
                            let unconfirmedCount = next.payments.filter { $0.scheduleID == schedule.id && $0.autoRecorded }.count
                            if unconfirmedCount >= RenewalCheckIn.zombieAutoThreshold { break }
                            guardCount += 1
                            // If a confirmed subscription payment already landed on this wallet within ±5 days
                            // of the renewal date, advance the schedule without double-recording an Auto entry.
                            let alreadySettled = schedule.accountID != nil && next.payments.contains { payment in
                                !payment.autoRecorded
                                    && payment.kind == .subscription
                                    && payment.accountID == schedule.accountID
                                    && abs(payment.paidAt.timeIntervalSince(schedule.nextRenewal)) <= 5 * 86400
                            }
                            if !alreadySettled {
                                let day = schedule.nextRenewal.formatted(.iso8601.year().month().day())
                                let payment = PaymentRecord(accountID: schedule.accountID, description: schedule.name, kind: .subscription, money: schedule.price,
                                                            paidAt: schedule.nextRenewal, reference: "auto-\(schedule.id.uuidString.prefix(8))-\(day)", scheduleID: schedule.id)
                                if !next.payments.contains(where: { $0.reference == payment.reference && $0.accountID == payment.accountID }) {
                                    next.payments.append(payment); recorded.append(payment)
                                }
                            }
                            schedule.nextRenewal = schedule.advanced(from: schedule.nextRenewal)
                            schedule.snoozedUntil = nil
                        }
                    }
                    if let endsOn = schedule.endsOn, today >= Calendar.current.startOfDay(for: endsOn) {
                        schedule.status = .paused
                        schedule.pausedAt = endsOn
                        schedule.endsOn = nil
                    }
                    next.subscriptions[index] = schedule
                }
            }
        } catch { notice = "Could not record due renewals: \(error.localizedDescription)"; return [] }
        return recorded
    }

    /// Saves a subscription schedule and an initial settled payment atomically in one transaction.
    public func saveSubscriptionWithPayment(_ schedule: SubscriptionSchedule, payment: PaymentRecord, now: Date = .now) throws {
        try Ledger.validate(schedule); try validateAccount(schedule.accountID)
        try Ledger.validate(payment, existing: state.payments, now: now); try validateAccount(payment.accountID)
        var cleaned = schedule
        if cleaned.status == .paused { cleaned.endsOn = nil }
        try change { next in
            if let index = next.subscriptions.firstIndex(where: { $0.id == cleaned.id }) { next.subscriptions[index] = cleaned }
            else { next.subscriptions.append(cleaned) }
            next.payments.append(payment)
            if let coverage = next.historyCoverage, payment.paidAt < coverage.start {
                next.historyCoverage = .init(start: payment.paidAt, completeForPeriod: false)
            }
        }
    }

    /// Marks an automatically recorded payment as confirmed by the user.
    /// Records (or confirms) a subscription renewal payment and advances the schedule to its next billing date atomically.
    public func markRenewalPaid(_ scheduleID: UUID, amount: Money? = nil, paidAt: Date = .now, reference: String = "",
                                updateFuturePrice: Bool = false, now: Date = .now) throws {
        guard let schedule = state.subscriptions.first(where: { $0.id == scheduleID }) else { return }
        let money = amount ?? schedule.price
        let cleanRef = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPaidAt = min(paidAt, now)
        let candidatePayment = PaymentRecord(
            accountID: schedule.accountID,
            description: schedule.name,
            kind: .subscription,
            money: money,
            paidAt: resolvedPaidAt,
            reference: cleanRef
        )
        try Ledger.validate(candidatePayment, existing: state.payments, now: now)
        try validateAccount(schedule.accountID)

        try change { next in
            guard let sIdx = next.subscriptions.firstIndex(where: { $0.id == scheduleID }) else { return }
            var updated = next.subscriptions[sIdx]
            // If an unconfirmed Auto entry already exists for this schedule within ±7 days, confirm & update it instead of duplicating.
            if let autoIdx = next.payments.firstIndex(where: {
                $0.scheduleID == scheduleID && $0.autoRecorded
                    && abs($0.paidAt.timeIntervalSince(updated.nextRenewal)) <= 7 * 86400
            }) {
                var confirmed = next.payments[autoIdx]
                confirmed.money = money
                confirmed.paidAt = resolvedPaidAt
                if !cleanRef.isEmpty { confirmed.reference = cleanRef }
                confirmed.scheduleID = nil
                confirmed.estimated = nil
                confirmed.confirmedAt = now
                next.payments[autoIdx] = confirmed
            } else {
                next.payments.append(candidatePayment)
            }
            if let coverage = next.historyCoverage, resolvedPaidAt < coverage.start {
                next.historyCoverage = .init(start: resolvedPaidAt, completeForPeriod: false)
            }
            if updateFuturePrice { updated.price = money }
            updated.nextRenewal = RenewalCheckIn.advancedNextRenewal(for: updated, now: now)
            updated.snoozedUntil = nil
            updated.status = .active
            if updated.isStoppedByEndDate(updated.nextRenewal) {
                updated.status = .paused
                updated.pausedAt = updated.endsOn ?? now
                updated.endsOn = nil
            }
            next.subscriptions[sIdx] = updated
        }
    }

    /// Advances a due/overdue renewal to the next billing date without logging another payment
    /// (used when a payment is already recorded, or when skipping a single billing cycle).
    public func advanceRenewalWithoutPayment(_ scheduleID: UUID, now: Date = .now) throws {
        try change { next in
            guard let idx = next.subscriptions.firstIndex(where: { $0.id == scheduleID }) else { return }
            var updated = next.subscriptions[idx]
            updated.nextRenewal = RenewalCheckIn.advancedNextRenewal(for: updated, now: now)
            updated.snoozedUntil = nil
            if updated.isStoppedByEndDate(updated.nextRenewal) {
                updated.status = .paused
                updated.pausedAt = updated.endsOn ?? now
                updated.endsOn = nil
            }
            next.subscriptions[idx] = updated
        }
    }

    /// Snoozes a due/overdue check-in prompt for a few days (e.g., card retry or billing grace period).
    public func snoozeRenewalCheckIn(_ scheduleID: UUID, days: Int = 3, now: Date = .now) throws {
        let until = Calendar.current.date(byAdding: .day, value: max(1, days), to: now) ?? now.addingTimeInterval(Double(max(1, days)) * 86400)
        try change { next in
            guard let idx = next.subscriptions.firstIndex(where: { $0.id == scheduleID }) else { return }
            next.subscriptions[idx].snoozedUntil = until
        }
    }

    /// Cancels/pauses a subscription from a Renewal Check-In prompt. Keeps all confirmed history;
    /// optionally drops unconfirmed Auto charges when the user confirms they had already cancelled.
    public func cancelSubscriptionFromCheckIn(_ scheduleID: UUID, removeUnconfirmedAuto: Bool = false, now: Date = .now) throws {
        try change { next in
            guard let idx = next.subscriptions.firstIndex(where: { $0.id == scheduleID }) else { return }
            next.subscriptions[idx].status = .paused
            next.subscriptions[idx].endsOn = nil
            next.subscriptions[idx].pausedAt = now
            next.subscriptions[idx].snoozedUntil = nil
            if removeUnconfirmedAuto {
                next.payments.removeAll { $0.scheduleID == scheduleID && $0.autoRecorded }
            }
        }
    }

    /// Confirms all unconfirmed Auto payments belonging to a subscription schedule in one click.
    public func confirmAllAutoRenewals(for scheduleID: UUID, now: Date = .now) throws {
        try change { next in
            for idx in next.payments.indices where next.payments[idx].scheduleID == scheduleID && next.payments[idx].autoRecorded {
                next.payments[idx].scheduleID = nil
                next.payments[idx].estimated = nil
                next.payments[idx].confirmedAt = now
            }
            if let sIdx = next.subscriptions.firstIndex(where: { $0.id == scheduleID }) {
                next.subscriptions[sIdx].snoozedUntil = nil
            }
        }
    }
    public func confirmPayment(_ id: UUID) throws {
        try confirmPayments([id])
    }

    /// Marks multiple automatically recorded payments as confirmed in one save.
    public func confirmPayments(_ ids: Set<UUID>, now: Date = .now) throws {
        guard !ids.isEmpty else { return }
        try change { next in
            for index in next.payments.indices where ids.contains(next.payments[index].id) && next.payments[index].autoRecorded {
                next.payments[index].scheduleID = nil; next.payments[index].estimated = nil
                next.payments[index].confirmedAt = now
            }
        }
    }

    public func restoreBackup(_ name: String) throws {
        guard refreshingAccounts.isEmpty, refreshingRepositories.isEmpty, !refreshingTimeline, !refreshingRates else {
            throw ValidationError.message("Wait for the current refresh to finish before restoring.")
        }
        let restored = try repository.restore(backup: name)
        state = restored
        loadFailure = nil
        timelineErrors = [:]
        notice = "Backup restored. The previous data file was preserved in Backups. Credentials stay in Keychain; reconnect any accounts that need a key."
    }

    /// For pay-as-you-go wallets whose last month-to-date reading belongs to an earlier month,
    /// records that reading as the period's usage charge, marked Auto as an estimate. An
    /// imported invoice replaces it. Each wallet and month is recorded once.
    @discardableResult
    public func closePayAsYouGoPeriods(now: Date = .now) -> [PaymentRecord] {
        guard loadFailure == nil else { return [] }
        let calendar = Calendar.current
        guard let thisMonth = calendar.dateInterval(of: .month, for: now)?.start else { return [] }
        var recorded: [PaymentRecord] = []
        do {
            try change { next in
                for account in next.accounts where account.mode == .live && Catalogue.integration(account.integrationID)?.billing == .payAsYouGo {
                    guard let snapshot = account.snapshot, snapshot.consumptionPeriod == "This month", snapshot.observedAt < thisMonth,
                          let period = calendar.dateInterval(of: .month, for: snapshot.observedAt) else { continue }
                    let monthName = period.start.formatted(.dateTime.month(.wide).year())
                    for spent in snapshot.reportedConsumption where spent.amount > 0 {
                        let reference = "auto-usage-\(account.id.uuidString.prefix(8))-\(period.start.formatted(.iso8601.year().month()))-\(spent.currency)"
                        guard !next.payments.contains(where: { $0.reference == reference || $0.sourceReference == reference }) else { continue }
                        let name = Catalogue.integration(account.integrationID)?.name ?? account.integrationID
                        var payment = PaymentRecord(accountID: account.id, description: "\(name) usage, \(monthName)", kind: .usageCharge, money: spent,
                                                    paidAt: min(period.end.addingTimeInterval(-60), now), reference: reference)
                        payment.estimated = true
                        next.payments.append(payment); recorded.append(payment)
                    }
                }
            }
        } catch { notice = "Could not record last month's usage: \(error.localizedDescription)"; return [] }
        return recorded
    }

    /// Chooses the currency for combined spending views, or nil for separate currencies.
    public func setDisplayCurrency(_ currency: String?) async {
        do { try change { $0.displayCurrency = currency } } catch { notice = error.localizedDescription; return }
        await refreshRatesIfNeeded()
    }

    /// Downloads ECB reference rates when combining currencies and the cached table is missing
    /// a currency, does not reach back to the oldest payment, or is more than a day old.
    public func refreshRatesIfNeeded(now: Date = .now) async {
        guard let target = state.displayCurrency, !refreshingRates else { return }
        let needed = Set(state.payments.map(\.money.currency) + [target]).filter { $0 != "EUR" && Money.validCurrency($0) }
        guard !needed.isEmpty, let oldest = state.payments.map(\.paidAt).min() else { return }
        if let table = rates, needed.isSubset(of: Set(table.currencies)), now.timeIntervalSince(table.fetchedAt) < 86400,
           let first = table.rates.keys.min(), first <= RateTable.dayFormatter.string(from: oldest.addingTimeInterval(-7 * 86400)) { return }
        refreshingRates = true
        defer { refreshingRates = false }
        do {
            let table = try await rateLoader(needed.sorted(), oldest, now)
            try? RateStore(directory: repository.directory).save(table)
            rates = table
        } catch {
            if rates == nil { notice = "Could not download exchange rates, so currencies stay separate for now. \(Self.safeError(error))" }
        }
    }

    /// Refreshes live wallets whose last attempt is older than `interval`, one at a time.
    /// Used by the background timer; manual Refresh keeps its one-minute cooldown.
    public func refreshStaleAccounts(olderThan interval: TimeInterval = 3600, now: Date = .now) async {
        guard state.autoRefresh != false, loadFailure == nil else { return }
        let due = state.accounts.filter { $0.mode == .live && ($0.lastAttempt.map { now.timeIntervalSince($0) >= interval } ?? true) }.map(\.id)
        for id in due where !refreshingAccounts.contains(id) { await refreshAccount(id, now: .now) }
    }

    public func setAutoRefresh(_ enabled: Bool) throws { try change { $0.autoRefresh = enabled } }

    public func setMonthlyBudget(_ budget: Money?) throws {
        if let budget { guard budget.amount > 0, Money.validCurrency(budget.currency) else { throw ValidationError.message("Enter a positive budget and a currency code.") } }
        try setBudgetForMonth(.now, budget: budget)
    }

    public func setLowBalanceAlert(_ id: UUID, below amount: Decimal?) throws {
        if let amount { guard amount >= 0 else { throw ValidationError.message("Enter zero or more.") } }
        try change { next in if let index = next.accounts.firstIndex(where: { $0.id == id }) { next.accounts[index].lowBalanceAlert = amount } }
    }

    public func dismissSuggestion(_ id: String) throws {
        try change { next in next.dismissedSuggestions = Array(Set((next.dismissedSuggestions ?? []) + [id])).sorted() }
    }
    private func validateAccount(_ id: UUID?) throws {
        if let id, !state.accounts.contains(where: { $0.id == id }) { throw ValidationError.message("Choose an existing account.") }
    }
    public func setCoverage(start: Date, complete: Bool, now: Date = .now) throws {
        guard start <= now, state.payments.allSatisfy({ $0.paidAt >= start }) else {
            throw ValidationError.message("Coverage must start on or before the earliest payment, and cannot start in the future.")
        }
        try change { $0.historyCoverage = .init(start: start, completeForPeriod: complete) }
    }
    public func refreshAccount(_ id: UUID, now: Date = .now) async {
        guard let index = state.accounts.firstIndex(where: { $0.id == id }), state.accounts[index].mode == .live,
              !refreshingAccounts.contains(id), loadFailure == nil else { return }
        // A reading from the last minute is already current: skip quietly rather than interrupt.
        // After a failure, allow a retry after ten seconds.
        if let attempt = state.accounts[index].lastAttempt,
           now.timeIntervalSince(attempt) < (state.accounts[index].lastError == nil ? 60 : 10) { return }
        closePayAsYouGoPeriods(now: now)
        refreshingAccounts.insert(id)
        defer { refreshingAccounts.remove(id) }
        do {
            try change { $0.accounts[index].lastAttempt = now }
            let account = state.accounts[index]
            let credential: String
            if Catalogue.integration(account.integrationID)?.needsCredential == false { credential = "" }
            else {
                guard let saved = try vault.read(accountID: id) else { throw ConnectorError.missingCredential }
                credential = saved
            }
            let snapshot = try await balances(account.integrationID, credential, now)
            try change { next in
                guard let current = next.accounts.firstIndex(where: { $0.id == id }) else { return }
                let previous = next.accounts[current].snapshot
                next.accounts[current].snapshot = snapshot; next.accounts[current].lastError = nil
                let topUps = TopUpWatch.payments(old: previous, new: snapshot, account: next.accounts[current], recorded: next.payments, now: now)
                next.payments += topUps
                next.record(AllowanceWatch.events(old: previous, new: snapshot, account: next.accounts[current], now: now)
                    + PlanWatch.events(old: previous, new: snapshot, account: next.accounts[current], now: now)
                    + Self.anomalyEvents(snapshot, account: next.accounts[current], now: now)
                    + topUps.map { payment in
                        TimelineEvent(id: "topup-\(payment.id)", date: now, kind: .recorded, title: "\(Catalogue.integration(next.accounts[current].integrationID)?.name ?? "Wallet"): top-up detected",
                                      detail: "Recorded \(payment.money.plainText) as an Estimate. Import the receipt to replace it, or confirm it in Payments.",
                                      sourceName: "Unifai", accountID: payment.accountID, important: true)
                    })
            }
        } catch {
            // Never persist a response body, request headers or credential in errors.
            let message = Self.safeError(error)
            do { try change { next in if let current = next.accounts.firstIndex(where: { $0.id == id }) { next.accounts[current].lastError = message } } }
            catch { notice = "Could not save refresh status: \(error.localizedDescription)" }
        }
    }
    public func addRepository(_ input: String, includePrereleases: Bool) throws {
        guard let slug = WatchedRepository.parseSlug(input) else { throw ValidationError.message("Enter a public GitHub repository as owner/name or its HTTPS URL.") }
        guard state.repositories.count < 10 else { throw ValidationError.message("This build supports at most 10 watched repositories.") }
        guard !state.repositories.contains(where: { $0.slug.caseInsensitiveCompare(slug) == .orderedSame }) else { throw ValidationError.message("You already follow this repository.") }
        try change { $0.repositories.append(.init(slug: slug, includePrereleases: includePrereleases)) }
    }
    public func setPrereleases(_ id: UUID, include: Bool) throws {
        try change { next in if let index = next.repositories.firstIndex(where: { $0.id == id }) { next.repositories[index].includePrereleases = include } }
    }
    public func removeRepository(_ id: UUID) throws {
        guard !refreshingRepositories.contains(id) else { throw ValidationError.message("Wait for the repository refresh to finish.") }
        try change { $0.repositories.removeAll { $0.id == id } }
    }
    public func refreshRepository(_ id: UUID, now: Date = .now) async {
        guard let index = state.repositories.firstIndex(where: { $0.id == id }), !refreshingRepositories.contains(id), loadFailure == nil else { return }
        let until = max(state.repositories[index].nextAllowedRefresh ?? .distantPast, state.githubBackoffUntil ?? .distantPast)
        if until > now {
            notice = "GitHub refresh available after \(until.formatted(date: .omitted, time: .shortened))."; return
        }
        let recent = (state.githubRequests ?? []).filter { now.timeIntervalSince($0) < 3600 }
        guard recent.count < 20 else { notice = "The local budget of 20 GitHub requests per hour is used. Try again later."; return }
        refreshingRepositories.insert(id)
        defer { refreshingRepositories.remove(id) }
        do {
            try change { next in
                next.githubRequests = recent + [now]
                next.repositories[index].lastAttempt = now
                next.repositories[index].nextAllowedRefresh = now.addingTimeInterval(1800)
            }
            let result = try await releases(state.repositories[index], now)
            try change { next in
                guard let current = next.repositories.firstIndex(where: { $0.id == id }) else { return }
                if let items = result.releases {
                    next.repositories[current].releases = items
                    next.record(Self.releaseEvents(items, repository: next.repositories[current], accounts: next.accounts, now: now))
                }
                next.repositories[current].etag = result.etag
                next.repositories[current].lastSuccess = now
                next.repositories[current].lastError = nil
                next.repositories[current].nextAllowedRefresh = max(result.retryAfter, now.addingTimeInterval(1800))
            }
        } catch {
            let message = Self.safeError(error)
            do {
                try change { next in
                    if case ConnectorError.retryAt(let date) = error { next.githubBackoffUntil = max(date, next.githubBackoffUntil ?? .distantPast) }
                    if let current = next.repositories.firstIndex(where: { $0.id == id }) { next.repositories[current].lastError = message }
                }
            } catch { notice = "Could not save release status: \(error.localizedDescription)" }
        }
    }
    static func anomalyEvents(_ snapshot: BalanceSnapshot, account: ConnectedAccount, now: Date) -> [TimelineEvent] {
        let name = Catalogue.integration(account.integrationID)?.name ?? account.label
        return (snapshot.anomalies ?? []).map { spike in
            TimelineEvent(id: "anomaly-\(account.id)-\(spike.service)-\(spike.day)", date: now, kind: .anomaly,
                          title: spike.typical.amount == 0 ? "\(name): new spend on \(spike.service)" : "\(name): \(spike.service) cost jumped",
                          detail: spike.summary + ". Check for a resource left running.", source: snapshot.source,
                          sourceName: name, accountID: account.id, important: true)
        }
    }

    private static func safeError(_ error: Error) -> String {
        if let known = error as? ConnectorError { return known.localizedDescription }
        if error is URLError { return "The network request failed. Check your connection and try again. The last successful reading is preserved." }
        if error is ValidationError { return error.localizedDescription }
        return "Refresh failed. The last successful reading is preserved. Check your connection and saved data."
    }

    // MARK: - Agent Proposal Queue (Command Review Dock)

    public var proposalOutbox: ProposalOutbox { ProposalOutbox(dataDirectory: repository.directory) }

    public func reloadProposals() {
        let outbox = proposalOutbox
        pendingProposals = outbox.loadPending()
        proposalHistory = outbox.loadHistory(limit: 30)
    }

    public func evaluateProposal(_ proposal: AgentProposal, now: Date = .now) -> AgentProposalGuardrails.Evaluation {
        AgentProposalGuardrails.evaluate(proposal, against: state, now: now)
    }

    /// Validates, applies, logs Timeline provenance, and archives a pending agent proposal.
    @discardableResult
    public func approveProposal(_ id: UUID, now: Date = .now, triggerRefresh: Bool = true) throws -> AgentProposal {
        guard loadFailure == nil else { throw ValidationError.message("Repair the saved data before approving proposals.") }
        guard let proposal = pendingProposals.first(where: { $0.id == id }) else {
            throw ValidationError.message("Proposal is no longer pending.")
        }
        let eval = AgentProposalGuardrails.evaluate(proposal, against: state, now: now)
        guard eval.isValid else {
            let reason = eval.checks.filter { $0.level == .error }.map(\.message).joined(separator: " ")
            throw ValidationError.message(reason.isEmpty ? "Proposal failed validation." : reason)
        }

        var resolvedAccountID = eval.targetAccountID
        switch proposal.action {
        case .recordPayment(let accountID, let description, let kind, let money, let paidAt, let reference):
            let record = PaymentRecord(accountID: accountID, description: description, kind: kind, money: money, paidAt: paidAt, reference: reference)
            try savePayment(record, now: now)

        case .upsertSubscription(let scheduleID, let accountID, let name, let price, let cadence, let nextRenewal, let autoRecord, let paidAt, let reference):
            let existing = scheduleID.flatMap { sid in state.subscriptions.first { $0.id == sid } }
            var schedule = existing ?? SubscriptionSchedule(
                id: scheduleID ?? UUID(),
                accountID: accountID,
                name: name,
                price: price,
                cadence: cadence,
                nextRenewal: nextRenewal,
                autoRecord: autoRecord,
                createdAt: now,
                status: .active
            )
            schedule.accountID = accountID
            schedule.name = name
            schedule.price = price
            schedule.cadence = cadence
            schedule.nextRenewal = nextRenewal
            schedule.autoRecord = autoRecord
            if let paidAt {
                let payment = PaymentRecord(accountID: accountID, description: name, kind: .subscription, money: price, paidAt: paidAt, reference: reference)
                try saveSubscriptionWithPayment(schedule, payment: payment, now: now)
            } else {
                try saveSubscription(schedule)
            }

        case .renewalAction(let scheduleID, let decision, let amount, let paidAt, let reference, let updateFuturePrice, let snoozeDays, let endsOn, let removeUnconfirmedAuto):
            switch decision {
            case .markPaid:
                try markRenewalPaid(scheduleID, amount: amount, paidAt: paidAt ?? now, reference: reference, updateFuturePrice: updateFuturePrice, now: now)
            case .advanceAlreadyPaid:
                try advanceRenewalWithoutPayment(scheduleID, now: now)
            case .snooze:
                try snoozeRenewalCheckIn(scheduleID, days: snoozeDays ?? 3, now: now)
            case .cancelOrPause:
                if let endsOn {
                    try scheduleCancellation(scheduleID, on: endsOn, now: now)
                } else {
                    try cancelSubscriptionFromCheckIn(scheduleID, removeUnconfirmedAuto: removeUnconfirmedAuto, now: now)
                }
            }

        case .updateAccountWiring(let accountID, let label, let loginIdentity, let loginMethod, let billingPlatform, let billingIdentity, let tags, let notes):
            guard let existing = state.accounts.first(where: { $0.id == accountID }) else {
                throw ValidationError.message("Account not found.")
            }
            let effectiveLabel = (label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? label! : existing.label
            try updateAccount(
                accountID,
                label: effectiveLabel,
                credential: "",
                loginIdentity: loginIdentity.map { Optional($0) },
                loginMethod: loginMethod.map { Optional($0) },
                billingPlatform: billingPlatform.map { Optional($0) },
                billingIdentity: billingIdentity.map { Optional($0) },
                tags: tags.map { Optional($0) },
                notes: notes.map { Optional($0) }
            )

        case .createManualWallet(let integrationID, let label, let loginIdentity, let loginMethod, let billingPlatform, let billingIdentity, let tags, let notes, let initialPlan):
            let setup = initialPlan.map {
                InitialSubscriptionSetup(name: $0.name, price: $0.price, cadence: $0.cadence, nextRenewal: $0.nextRenewal,
                                         autoRecord: $0.autoRecord, paidAt: $0.paidAt, reference: $0.reference)
            }
            let created = try addAccountWithPlan(
                integrationID: integrationID,
                label: label,
                billingScope: "",
                mode: .manual,
                credential: "",
                loginIdentity: loginIdentity,
                loginMethod: loginMethod,
                billingPlatform: billingPlatform,
                billingIdentity: billingIdentity,
                tags: tags,
                notes: notes,
                initialSubscription: setup,
                now: now
            )
            resolvedAccountID = created.id

        case .importReceiptBatch(let csv):
            let rows = try PaymentImport.parse(csv)
            try importPayments(rows, now: now)

        case .requestRefresh(let accountID):
            if triggerRefresh {
                Task { @MainActor in
                    if let accountID { await self.refreshAccount(accountID, now: .now) }
                    else { await self.refreshStaleAccounts(olderThan: 0, now: .now) }
                }
            }
        }

        // Record immutable provenance into Timeline (important: false so user isn't self-notified after clicking Approve).
        let detailParts = ["Approved from \(proposal.displayAgentName)"] + (eval.diffChips.isEmpty ? [] : [eval.diffChips.joined(separator: " · ")])
        let event = TimelineEvent(
            id: "agent-proposal-\(proposal.id.uuidString)",
            date: now,
            kind: .recorded,
            title: eval.headline,
            detail: detailParts.joined(separator: " — "),
            sourceName: proposal.displayAgentName,
            accountID: resolvedAccountID,
            important: false
        )
        try? change { next in next.record([event]) }

        try proposalOutbox.archive(proposal, status: .approved, now: now)
        reloadProposals()
        return proposal
    }

    public func rejectProposal(_ id: UUID, now: Date = .now) throws {
        guard let proposal = pendingProposals.first(where: { $0.id == id }) else { return }
        try proposalOutbox.archive(proposal, status: .rejected, now: now)
        reloadProposals()
    }

    @discardableResult
    public func approveAllValidProposals(now: Date = .now, triggerRefresh: Bool = true) throws -> Int {
        let snapshot = pendingProposals.reversed() // Oldest first for deterministic application
        var applied = 0
        for proposal in snapshot {
            let eval = evaluateProposal(proposal, now: now)
            guard eval.isValid else { continue }
            _ = try approveProposal(proposal.id, now: now, triggerRefresh: triggerRefresh)
            applied += 1
        }
        return applied
    }
}
