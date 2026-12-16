import Foundation

/// Imports confirmed payments from CSV, for example a receipt export or a bank statement.
///
/// Header row, case-insensitive, in any order:
///   date (YYYY-MM-DD), description, amount, currency, kind, account (or account_id), account_label, reference
/// `kind`: subscription, top-up, usage or refund (or the full names shown in the app).
/// `account` / `account_id`: an exact account UUID, canonical handle ("x-api:personal"),
///   or catalogue service id/name/alias such as "claude-api" or "Claude subscription / Code".
/// `account_label`: picks a specific wallet of that service; when `allowCreateWallet` is true,
///   a missing wallet is created as a manual one.
public enum PaymentImport {
    public struct Row: Equatable {
        public var line: Int
        public var paidAt: Date
        public var description: String
        public var money: Money
        public var kind: PaymentKind
        public var accountID: UUID? = nil
        public var rawAccount: String = ""
        public var integrationID: String?
        public var accountLabel: String
        public var accountLabelSpecified: Bool = false
        public var reference: String
        public var billingPlatform: String? = nil
        public var billingIdentity: String? = nil
        public var tags: [String]? = nil

        public init(line: Int, paidAt: Date, description: String, money: Money, kind: PaymentKind,
                    accountID: UUID? = nil, rawAccount: String = "", integrationID: String? = nil,
                    accountLabel: String = "Personal", accountLabelSpecified: Bool = false,
                    reference: String = "", billingPlatform: String? = nil,
                    billingIdentity: String? = nil, tags: [String]? = nil) {
            self.line = line; self.paidAt = paidAt; self.description = description; self.money = money; self.kind = kind
            self.accountID = accountID; self.rawAccount = rawAccount; self.integrationID = integrationID
            self.accountLabel = accountLabel; self.accountLabelSpecified = accountLabelSpecified
            self.reference = reference; self.billingPlatform = billingPlatform; self.billingIdentity = billingIdentity
            self.tags = tags
        }
    }

    public struct Summary: Equatable {
        /// Total payments written (new + replaced). Use `added` for strictly new entries.
        public var imported = 0
        public var duplicates = 0
        /// Automatically recorded renewals or detected estimates superseded 1-to-1 by imported receipts.
        public var replaced = 0
        /// Existing payments explicitly voided via `supersedePaymentIDs`.
        public var superseded = 0
        /// Existing unreferenced manual payments enriched in-place with an invoice reference from CSV.
        public var enriched = 0
        public var createdAccounts: [String] = []
        public var warnings: [String] = []
        public var overlapWarnings: [PaymentReconciliation.OverlapWarning] = []
        public var added: Int { max(0, imported - replaced) }
        public init() {}
    }

    public struct PreviewItem: Identifiable, Equatable {
        public enum Action: Equatable {
            case add
            case reconcile(previousDescription: String, previousMoney: Money)
            case enrich(reference: String)
            case duplicate
        }
        public var id: Int { row.line }
        public var row: Row
        public var walletName: String
        public var createsWallet: Bool
        public var action: Action
        public var warnings: [String] = []
    }

    public struct Plan: Equatable {
        public var nextState: PersistentState
        public var summary: Summary
        public var items: [PreviewItem]
        /// Exact IDs of payments newly added or reconciled by this batch (never includes pre-existing untouched rows).
        public var importedPaymentIDs: Set<UUID> = []
        /// Exact IDs of pre-existing payments touched by reconciliation, explicit superseding, or ref enrichment.
        public var touchedExistingPaymentIDs: Set<UUID> = []
    }

    /// Simulates importing rows against a state without mutating it, running the exact same
    /// wallet resolution, duplicate checks, 1-to-1 reconciliation and Ledger validation as save.
    public static func plan(_ rows: [Row], into state: PersistentState,
                            allowCreateWallet: Bool = true,
                            supersedePaymentIDs: [UUID] = [],
                            now: Date = .now) throws -> Plan {
        var next = state
        var summary = Summary()
        var items: [PreviewItem] = []
        var importedIDs = Set<UUID>()
        var touchedExistingIDs = Set<UUID>()
        var batchAddedIDs = Set<UUID>()

        // Apply any explicitly requested superseding voids first (validated against existing state).
        for targetID in supersedePaymentIDs {
            guard let idx = next.payments.firstIndex(where: { $0.id == targetID && !$0.isVoided }) else {
                throw ValidationError.message("supersede_payment_ids contains unknown or already-voided payment \(targetID.uuidString).")
            }
            next.payments[idx].voidedAt = now
            next.payments[idx].voidReason = "Superseded by imported receipt batch"
            touchedExistingIDs.insert(targetID)
            summary.superseded += 1
        }

        for row in rows {
            var accountID: UUID?
            var walletName = "Unassigned"
            var createsWallet = false

            // 1. Direct UUID or canonical handle resolution first (works cleanly with multiple wallets per provider!)
            if let explicitUUID = row.accountID {
                guard let idx = next.accounts.firstIndex(where: { $0.id == explicitUUID }) else {
                    throw ValidationError.message("Line \(row.line): account UUID \(explicitUUID.uuidString) does not exist. Pass an exact account_id from get_workspace. Nothing was imported.")
                }
                applyWiringDefaults(&next.accounts[idx], from: row)
                let existing = next.accounts[idx]
                let providerName = Catalogue.integration(existing.integrationID)?.name ?? existing.integrationID
                accountID = existing.id
                walletName = "\(providerName) · \(existing.label)"
            } else if !row.rawAccount.isEmpty && row.integrationID == nil {
                // Canonical handle like "x-api:personal" or unique label/provider string
                do {
                    let resolved = try EntityResolver.resolveAccount(row.rawAccount, in: next)
                    if let idx = next.accounts.firstIndex(where: { $0.id == resolved.id }) {
                        applyWiringDefaults(&next.accounts[idx], from: row)
                    }
                    let providerName = Catalogue.integration(resolved.integrationID)?.name ?? resolved.integrationID
                    accountID = resolved.id
                    walletName = "\(providerName) · \(resolved.label)"
                } catch {
                    throw ValidationError.message("Line \(row.line): \(error.localizedDescription) Nothing was imported.")
                }
            } else if let integration = row.integrationID {
                let sameProvider = next.accounts.filter { $0.integrationID == integration }
                if !row.accountLabelSpecified, sameProvider.count > 1 {
                    let handles = sameProvider.map { "\($0.canonicalHandle) (\($0.id.uuidString))" }.joined(separator: ", ")
                    throw ValidationError.message("Line \(row.line): more than one \(integration) wallet exists (\(handles)). Pass account_id UUID, canonical handle, or account_label. Nothing was imported.")
                }
                let providerName = Catalogue.integration(integration)?.name ?? integration
                if let existingIndex = row.accountLabelSpecified
                    ? next.accounts.firstIndex(where: { $0.integrationID == integration && $0.label.caseInsensitiveCompare(row.accountLabel) == .orderedSame })
                    : next.accounts.firstIndex(where: { $0.integrationID == integration }) {
                    applyWiringDefaults(&next.accounts[existingIndex], from: row)
                    let existing = next.accounts[existingIndex]
                    accountID = existing.id
                    walletName = "\(providerName) · \(existing.label)"
                } else {
                    guard allowCreateWallet else {
                        let existingList = sameProvider.isEmpty ? "none" : sameProvider.map(\.canonicalHandle).joined(separator: ", ")
                        throw ValidationError.message("Line \(row.line): no wallet matches \(integration) · \(row.accountLabel) (existing: \(existingList)). Pass an exact account_id/handle or set allow_create_wallet: true. Nothing was imported.")
                    }
                    guard let cat = Catalogue.integration(integration), cat.category != .discovery, cat.category != .development else {
                        throw ValidationError.message("Line \(row.line): “\(integration)” is not a financial wallet service in the catalogue. Nothing was imported.")
                    }
                    let created = ConnectedAccount(integrationID: integration, label: row.accountLabel, billingScope: "", mode: .manual,
                                                   billingPlatform: row.billingPlatform, billingIdentity: row.billingIdentity, tags: row.tags)
                    next.accounts.append(created)
                    accountID = created.id
                    walletName = "\(providerName) · \(row.accountLabel)"
                    createsWallet = true
                    summary.createdAccounts.append(walletName)
                }
            }

            let record = PaymentRecord(accountID: accountID, description: row.description, kind: row.kind, money: row.money, paidAt: row.paidAt, reference: row.reference)
            let day = Calendar.current.startOfDay(for: row.paidAt)

            // Exact duplicate check (ignores voided records, never short-circuits away same-day ref-less exact matches!)
            let activeForAccount = next.payments.filter { !$0.isVoided && $0.accountID == accountID }
            let exactRefDuplicate = !row.reference.isEmpty && activeForAccount.contains { existing in
                !existing.reference.isEmpty && existing.reference.caseInsensitiveCompare(row.reference) == .orderedSame
            }
            let exactManualDuplicate = activeForAccount.contains { existing in
                !existing.isReconcilable
                    && existing.kind == row.kind
                    && Calendar.current.startOfDay(for: existing.paidAt) == day
                    && existing.money == row.money
                    && existing.description.caseInsensitiveCompare(row.description) == .orderedSame
                    && (row.reference.isEmpty || existing.reference.isEmpty)
            }
            if exactRefDuplicate || exactManualDuplicate {
                // If an existing unreferenced manual payment matches this exact receipt (same wallet, day, amount, description),
                // attach the new receipt reference in-place rather than silently double-counting!
                var enrichedRef = false
                if !exactRefDuplicate, !row.reference.isEmpty,
                   let matchIdx = next.payments.firstIndex(where: { existing in
                       !existing.isVoided && existing.accountID == accountID && !existing.isReconcilable
                           && existing.kind == row.kind
                           && Calendar.current.startOfDay(for: existing.paidAt) == day
                           && existing.money == row.money
                           && existing.description.caseInsensitiveCompare(row.description) == .orderedSame
                           && existing.reference.isEmpty
                   }) {
                    next.payments[matchIdx].reference = row.reference
                    next.payments[matchIdx].verificationState = .receiptMatched
                    next.payments[matchIdx].confirmedAt = now
                    touchedExistingIDs.insert(next.payments[matchIdx].id)
                    summary.enriched += 1
                    enrichedRef = true
                }
                summary.duplicates += 1
                items.append(PreviewItem(row: row, walletName: walletName, createsWallet: createsWallet,
                                         action: enrichedRef ? .enrich(reference: row.reference) : .duplicate))
                continue
            }

            // Resolve at most one estimate/auto/unresolved lower-bound detection.
            // Check exact duplicates first so re-importing a receipt cannot remove a subsequently detected purchase.
            var confirmed = record
            confirmed.verificationState = .receiptMatched
            confirmed.confirmedAt = now
            var action: PreviewItem.Action = .add
            if let match = try PaymentReconciliation.match(record, in: next.payments) {
                confirmed.id = match.id
                confirmed.createdAt = match.createdAt
                confirmed.detection = match.detection
                confirmed.linkedScheduleID = match.effectiveScheduleID
                confirmed.sourceReference = match.sourceReference ?? (match.reference.isEmpty ? nil : match.reference)
                confirmed.confirmedAt = now
                confirmed.verificationState = .receiptMatched
                next.payments.removeAll { $0.id == match.id }
                touchedExistingIDs.insert(match.id)
                summary.replaced += 1
                action = .reconcile(previousDescription: match.description, previousMoney: match.money)
            }

            // Surface non-blocking overlap warnings against pre-existing unreferenced manual entries on the same day.
            let overlaps = PaymentReconciliation.probableOverlaps(for: confirmed, in: next.payments, excludingIDs: batchAddedIDs)
            var rowWarnings: [String] = []
            for ov in overlaps {
                let msg = "Line \(row.line): \(ov.reason)"
                rowWarnings.append(msg)
                summary.warnings.append(msg)
                summary.overlapWarnings.append(ov)
            }

            do { try Ledger.validate(confirmed, existing: next.payments, now: now) }
            catch { throw ValidationError.message("Line \(row.line): \(error.localizedDescription)") }
            next.payments.append(confirmed)
            importedIDs.insert(confirmed.id)
            batchAddedIDs.insert(confirmed.id)
            summary.imported += 1
            items.append(PreviewItem(row: row, walletName: walletName, createsWallet: createsWallet, action: action, warnings: rowWarnings))
        }
        return Plan(nextState: next, summary: summary, items: items, importedPaymentIDs: importedIDs, touchedExistingPaymentIDs: touchedExistingIDs)
    }

    private static func applyWiringDefaults(_ account: inout ConnectedAccount, from row: Row) {
        if account.trimmedBillingPlatform == nil, let bp = row.billingPlatform { account.billingPlatform = bp }
        if account.trimmedBillingIdentity == nil, let bi = row.billingIdentity { account.billingIdentity = bi }
        if !account.hasExplicitTags, let rowTags = row.tags, !rowTags.isEmpty { account.tags = rowTags }
    }

    /// Strips optional Markdown code fences or leading prose when pasting an AI-generated CSV reply.
    static func extractCSV(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        if let regex = try? NSRegularExpression(pattern: "```(?:csv|CSV)?\\s*\\n([\\s\\S]*?)\\n```") {
            let matches = regex.matches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized))
            for match in matches {
                if let range = Range(match.range(at: 1), in: normalized) {
                    let block = String(normalized[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if looksLikeHeader(block.components(separatedBy: "\n").first ?? "") { return block }
                }
            }
        }
        let lines = normalized.components(separatedBy: "\n")
        if let first = lines.first, !looksLikeHeader(first),
           let headerIndex = lines.firstIndex(where: { looksLikeHeader($0) }) {
            let tail = lines[headerIndex...].prefix { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            return tail.joined(separator: "\n")
        }
        return normalized
    }

    private static func looksLikeHeader(_ line: String) -> Bool {
        let cols = Set(line.split(separator: ",").map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) })
        return cols.contains("date") && cols.contains("amount") && cols.contains("currency")
    }

    public static func parse(_ text: String) throws -> [Row] {
        var lines = records(extractCSV(text))
        guard !lines.isEmpty else { throw ValidationError.message("The file is empty.") }
        let header = lines.removeFirst().map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        func column(_ name: String) -> Int? { header.firstIndex(of: name) }
        guard let date = column("date"), let amount = column("amount"), let currency = column("currency") else {
            throw ValidationError.message("The header needs at least date, amount and currency columns.")
        }
        let description = column("description"), kind = column("kind")
        let account = column("account"), accountIDCol = column("account_id")
        let label = column("account_label"), reference = column("reference")
        let billingPlatformCol = column("billing_platform"), billingIdentityCol = column("billing_identity"), tagsCol = column("tags")
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX"); dayFormatter.timeZone = .current
        dayFormatter.dateFormat = "yyyy-MM-dd"; dayFormatter.isLenient = false

        var rows: [Row] = []
        for (offset, fields) in lines.enumerated() {
            let line = offset + 2
            func value(_ index: Int?) -> String {
                guard let index, fields.indices.contains(index) else { return "" }
                return fields[index].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if fields.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
            let dateRaw = value(date)
            guard let day = dayFormatter.date(from: dateRaw), dayFormatter.string(from: day) == dateRaw else {
                throw ValidationError.message("Line \(line): use a valid date like 2025-01-31.")
            }
            guard let number = Money.parseAmount(value(amount)) else { throw ValidationError.message("Line \(line): enter a positive amount like 20.00.") }
            let code = value(currency).uppercased()
            guard Money.validCurrency(code) else { throw ValidationError.message("Line \(line): \(code.isEmpty ? "currency is missing" : "\(code) is not a currency code").") }
            guard let paymentKind = Self.kind(value(kind)) else { throw ValidationError.message("Line \(line): kind must be subscription, top-up, usage or refund.") }

            var parsedAccountID: UUID?
            var integration: String?
            var rawAccount = ""

            let explicitIDText = value(accountIDCol)
            let accountText = value(account)
            if !explicitIDText.isEmpty {
                if let uuid = UUID(uuidString: explicitIDText) {
                    parsedAccountID = uuid
                } else {
                    rawAccount = explicitIDText
                }
            } else if !accountText.isEmpty {
                if let uuid = UUID(uuidString: accountText) {
                    parsedAccountID = uuid
                } else if accountText.contains(":") {
                    // Canonical handle e.g. "x-api:personal" — resolved deterministically against state in plan()
                    rawAccount = accountText
                } else if let resolved = EntityResolver.resolveIntegrationID(accountText) {
                    integration = resolved
                } else {
                    throw ValidationError.message("Line \(line): “\(accountText)” is not a valid account UUID, canonical handle (e.g. x-api:personal), or catalogue service id (call list_catalogue for valid ids).")
                }
            }

            let name = value(description)
            let bp = value(billingPlatformCol)
            let bi = value(billingIdentityCol)
            let parsedTags = value(tagsCol).split(whereSeparator: { $0 == ";" || $0 == "|" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            // Noon local time keeps the calendar day stable across time zones.
            rows.append(Row(line: line, paidAt: day.addingTimeInterval(12 * 3600), description: name.isEmpty ? "Imported payment" : name,
                            money: Money(number, code), kind: paymentKind,
                            accountID: parsedAccountID, rawAccount: rawAccount, integrationID: integration,
                            accountLabel: value(label).isEmpty ? "Personal" : value(label),
                            accountLabelSpecified: !value(label).isEmpty, reference: value(reference),
                            billingPlatform: bp.isEmpty ? nil : bp,
                            billingIdentity: bi.isEmpty ? nil : bi,
                            tags: parsedTags.isEmpty ? nil : parsedTags))
        }
        guard !rows.isEmpty else { throw ValidationError.message("The file has a header but no payments.") }
        return rows
    }

    static func kind(_ text: String) -> PaymentKind? {
        switch text.lowercased().replacingOccurrences(of: "_", with: "-") {
        case "", "subscription", "subscription payment": return .subscription
        case "top-up", "topup", "credit top-up", "credits": return .topUp
        case "usage", "usage-charge", "settled usage charge": return .usageCharge
        case "refund": return .refund
        default: return nil
        }
    }

    /// RFC 4180 records: quoted fields, escaped quotes, commas and newlines inside quotes.
    static func records(_ text: String) -> [[String]] {
        var records: [[String]] = [], field = "", record: [String] = [], quoted = false
        var iterator = text.replacingOccurrences(of: "\r\n", with: "\n").makeIterator()
        var pending: Character? = nil
        while let character = pending ?? iterator.next() {
            pending = nil
            if quoted {
                if character == "\"" {
                    if let next = iterator.next() { if next == "\"" { field.append("\"") } else { quoted = false; pending = next } } else { quoted = false }
                } else { field.append(character) }
            } else {
                switch character {
                case "\"": quoted = true
                case ",": record.append(field); field = ""
                case "\n": record.append(field); records.append(record); record = []; field = ""
                default: field.append(character)
                }
            }
        }
        if !field.isEmpty || !record.isEmpty { record.append(field); records.append(record) }
        return records
    }
}
