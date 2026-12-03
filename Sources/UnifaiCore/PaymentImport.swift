import Foundation

/// Imports confirmed payments from CSV, for example a receipt export or a bank statement.
///
/// Header row, case-insensitive, in any order:
///   date (YYYY-MM-DD), description, amount, currency, kind, account, account_label, reference
/// `kind`: subscription, top-up, usage or refund (or the full names shown in the app).
/// `account`: a catalogue service id or name such as "claude-api" or "Claude subscription / Code".
/// `account_label` picks a specific wallet of that service; a missing wallet is created as a manual one.
public enum PaymentImport {
    public struct Row: Equatable {
        public var line: Int
        public var paidAt: Date
        public var description: String
        public var money: Money
        public var kind: PaymentKind
        public var integrationID: String?
        public var accountLabel: String
        public var accountLabelSpecified: Bool = false
        public var reference: String
        public var billingPlatform: String? = nil
        public var billingIdentity: String? = nil
        public var tags: [String]? = nil
    }

    public struct Summary: Equatable {
        public var imported = 0
        public var duplicates = 0
        /// Automatically recorded renewals superseded by imported receipts.
        public var replaced = 0
        public var createdAccounts: [String] = []
        public init() {}
    }

    public struct PreviewItem: Identifiable, Equatable {
        public enum Action: Equatable {
            case add
            case reconcile(previousDescription: String, previousMoney: Money)
            case duplicate
        }
        public var id: Int { row.line }
        public var row: Row
        public var walletName: String
        public var createsWallet: Bool
        public var action: Action
    }

    public struct Plan: Equatable {
        public var nextState: PersistentState
        public var summary: Summary
        public var items: [PreviewItem]
    }

    /// Simulates importing rows against a state without mutating it, running the exact same
    /// wallet resolution, duplicate checks, 1-to-1 reconciliation and Ledger validation as save.
    public static func plan(_ rows: [Row], into state: PersistentState, now: Date = .now) throws -> Plan {
        var next = state
        var summary = Summary()
        var items: [PreviewItem] = []
        for row in rows {
            var accountID: UUID?
            var walletName = "Unassigned"
            var createsWallet = false
            if let integration = row.integrationID {
                let sameProvider = next.accounts.filter { $0.integrationID == integration }
                if !row.accountLabelSpecified, sameProvider.count > 1 {
                    throw ValidationError.message("Line \(row.line): more than one \(integration) wallet exists. Add account_label to choose the billing account. Nothing was imported.")
                }
                let providerName = Catalogue.integration(integration)?.name ?? integration
                if let existingIndex = row.accountLabelSpecified
                    ? next.accounts.firstIndex(where: { $0.integrationID == integration && $0.label.caseInsensitiveCompare(row.accountLabel) == .orderedSame })
                    : next.accounts.firstIndex(where: { $0.integrationID == integration }) {
                    if next.accounts[existingIndex].trimmedBillingPlatform == nil, let bp = row.billingPlatform {
                        next.accounts[existingIndex].billingPlatform = bp
                    }
                    if next.accounts[existingIndex].trimmedBillingIdentity == nil, let bi = row.billingIdentity {
                        next.accounts[existingIndex].billingIdentity = bi
                    }
                    if !next.accounts[existingIndex].hasExplicitTags, let rowTags = row.tags, !rowTags.isEmpty {
                        next.accounts[existingIndex].tags = rowTags
                    }
                    let existing = next.accounts[existingIndex]
                    accountID = existing.id
                    walletName = "\(providerName) · \(existing.label)"
                } else {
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
            let duplicate = next.payments.contains { existing in
                guard existing.accountID == accountID else { return false }
                if !row.reference.isEmpty { return existing.reference.caseInsensitiveCompare(row.reference) == .orderedSame }
                return !existing.autoRecorded && Calendar.current.startOfDay(for: existing.paidAt) == day
                    && existing.money == row.money && existing.description == row.description
            }
            if duplicate {
                summary.duplicates += 1
                items.append(PreviewItem(row: row, walletName: walletName, createsWallet: createsWallet, action: .duplicate))
                continue
            }
            // Resolve at most one estimate. Check duplicates first so importing a receipt
            // again cannot remove a subsequently detected purchase.
            var confirmed = record
            var action: PreviewItem.Action = .add
            if let match = try PaymentReconciliation.match(record, in: next.payments) {
                confirmed.id = match.id
                confirmed.createdAt = match.createdAt
                confirmed.detection = match.detection
                confirmed.sourceReference = match.sourceReference ?? match.reference
                confirmed.confirmedAt = now
                next.payments.removeAll { $0.id == match.id }
                summary.replaced += 1
                action = .reconcile(previousDescription: match.description, previousMoney: match.money)
            }
            do { try Ledger.validate(record, existing: next.payments, now: now) }
            catch { throw ValidationError.message("Line \(row.line): \(error.localizedDescription)") }
            next.payments.append(confirmed)
            summary.imported += 1
            items.append(PreviewItem(row: row, walletName: walletName, createsWallet: createsWallet, action: action))
        }
        return Plan(nextState: next, summary: summary, items: items)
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
        let description = column("description"), kind = column("kind"), account = column("account")
        let label = column("account_label"), reference = column("reference")
        let billingPlatformCol = column("billing_platform"), billingIdentityCol = column("billing_identity"), tagsCol = column("tags")
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX"); dayFormatter.timeZone = .current; dayFormatter.dateFormat = "yyyy-MM-dd"

        var rows: [Row] = []
        for (offset, fields) in lines.enumerated() {
            let line = offset + 2
            func value(_ index: Int?) -> String {
                guard let index, fields.indices.contains(index) else { return "" }
                return fields[index].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if fields.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
            guard let day = dayFormatter.date(from: value(date)) else { throw ValidationError.message("Line \(line): use a date like 2025-01-31.") }
            guard let number = Money.parseAmount(value(amount)) else { throw ValidationError.message("Line \(line): enter a positive amount like 20.00.") }
            let code = value(currency).uppercased()
            guard Money.validCurrency(code) else { throw ValidationError.message("Line \(line): \(code.isEmpty ? "currency is missing" : "\(code) is not a currency code").") }
            guard let paymentKind = Self.kind(value(kind)) else { throw ValidationError.message("Line \(line): kind must be subscription, top-up, usage or refund.") }
            var integration: String?
            let accountText = value(account)
            if !accountText.isEmpty {
                let aliases = [
                    "gemini subscription": "gemini-consumer", "google ai": "gemini-consumer", "google one": "gemini-consumer",
                    "grok": "grok-subscription", "supergrok": "grok-subscription", "grok premium": "grok-subscription", "grok bot": "grok-subscription",
                    "claude code": "claude-subscription", "claude max": "claude-subscription", "claude pro": "claude-subscription",
                    "refero mcp": "mcp-service", "mcp": "mcp-service", "together ai": "together"
                ]
                let aliasID = aliases[accountText.lowercased()]
                guard let match = Catalogue.integrations.first(where: { $0.id.caseInsensitiveCompare(aliasID ?? accountText) == .orderedSame || $0.name.caseInsensitiveCompare(accountText) == .orderedSame }) else {
                    throw ValidationError.message("Line \(line): \(accountText) is not a service in the catalogue.")
                }
                integration = match.id
            }
            let name = value(description)
            let bp = value(billingPlatformCol)
            let bi = value(billingIdentityCol)
            let parsedTags = value(tagsCol).split(whereSeparator: { $0 == ";" || $0 == "|" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            // Noon local time keeps the calendar day stable across time zones.
            rows.append(Row(line: line, paidAt: day.addingTimeInterval(12 * 3600), description: name.isEmpty ? "Imported payment" : name,
                            money: Money(number, code), kind: paymentKind, integrationID: integration,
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
        case "usage", "settled usage charge": return .usageCharge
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
