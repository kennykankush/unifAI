import Foundation

/// Receipt imports are one-to-one. Ambiguous matches leave the whole import unchanged.
public enum PaymentReconciliation {
    public struct OverlapWarning: Equatable, Codable {
        public var existingPaymentID: UUID
        public var existingDescription: String
        public var existingAmount: Money
        public var existingDate: Date
        public var reason: String
        public init(existingPaymentID: UUID, existingDescription: String, existingAmount: Money, existingDate: Date, reason: String) {
            self.existingPaymentID = existingPaymentID; self.existingDescription = existingDescription
            self.existingAmount = existingAmount; self.existingDate = existingDate; self.reason = reason
        }
    }

    public static func match(_ receipt: PaymentRecord, in payments: [PaymentRecord]) throws -> PaymentRecord? {
        guard receipt.accountID != nil else { return nil }
        let days: Double
        switch receipt.kind {
        case .topUp: days = 7
        case .subscription: days = 5
        case .usageCharge: days = 20
        case .refund: return nil
        }
        let cal = Calendar.current
        let candidates = payments.filter { candidate in
            guard candidate.isReconcilable,
                  candidate.kind == receipt.kind,
                  candidate.accountID == receipt.accountID,
                  candidate.money.currency == receipt.money.currency,
                  abs(candidate.paidAt.timeIntervalSince(receipt.paidAt)) <= days * 86400 else { return false }
            // Lower-bound balance jumps can only be explained by a receipt >= the observed net jump
            // and occurring within the observation window (with 1-day timezone tolerance), never 5-6 days earlier.
            if candidate.isUnresolvedLowerBoundDetection {
                if receipt.money.amount < candidate.money.amount { return false }
                if let det = candidate.detection {
                    let windowStart = cal.startOfDay(for: det.observedFrom).addingTimeInterval(-86400)
                    let windowEnd = cal.startOfDay(for: det.observedThrough).addingTimeInterval(2 * 86400)
                    if receipt.paidAt < windowStart || receipt.paidAt > windowEnd { return false }
                } else if candidate.money != receipt.money, abs(candidate.paidAt.timeIntervalSince(receipt.paidAt)) > 2 * 86400 {
                    return false
                }
            }
            return true
        }
        let sameDay = candidates.filter { Calendar.current.isDate($0.paidAt, inSameDayAs: receipt.paidAt) }
        let exactDay = sameDay.filter { $0.money == receipt.money }
        if exactDay.count == 1 { return exactDay[0] }
        if exactDay.count > 1 { throw ambiguous(receipt) }
        let exact = candidates.filter { $0.money == receipt.money }
        if exact.count == 1 { return exact[0] }
        if exact.count > 1 { throw ambiguous(receipt) }
        // A balance-derived estimate can be lower than the receipt because of intervening usage.
        // Only a single candidate on the receipt's day is safe to resolve without an exact amount.
        if sameDay.count == 1 { return sameDay[0] }
        if receipt.kind != .topUp, candidates.count == 1 { return candidates[0] }
        if candidates.count > 0 { throw ambiguous(receipt) }
        return nil
    }

    /// Surfaces probable same-day / same-account manual overlaps (for example a ref-less manual
    /// lump-sum or differently-described entry sitting on the same wallet and calendar day) so
    /// agents and reviewers can decide whether to supersede or void them instead of double-counting.
    public static func probableOverlaps(for receipt: PaymentRecord, in payments: [PaymentRecord], excludingIDs: Set<UUID> = []) -> [OverlapWarning] {
        guard let accountID = receipt.accountID else { return [] }
        let cal = Calendar.current
        let receiptDay = cal.startOfDay(for: receipt.paidAt)
        var warnings: [OverlapWarning] = []
        for existing in payments where !existing.isVoided && !existing.isReconcilable && !excludingIDs.contains(existing.id) {
            guard existing.accountID == accountID,
                  existing.kind == receipt.kind,
                  existing.money.currency == receipt.money.currency else { continue }
            let existingDay = cal.startOfDay(for: existing.paidAt)
            guard existingDay == receiptDay else { continue }
            // Skip if both carry distinct non-empty invoice references (legitimate multiple purchases same day).
            if !receipt.reference.isEmpty && !existing.reference.isEmpty
                && receipt.reference.caseInsensitiveCompare(existing.reference) != .orderedSame {
                continue
            }
            if existing.money == receipt.money {
                warnings.append(OverlapWarning(
                    existingPaymentID: existing.id,
                    existingDescription: existing.description,
                    existingAmount: existing.money,
                    existingDate: existing.paidAt,
                    reason: "Same-day same-amount payment \(existing.money.plainText) (“\(existing.description)”) already exists with no matching reference — supersede or void \(existing.id.uuidString) if this receipt replaces it."
                ))
            } else if existing.reference.isEmpty {
                warnings.append(OverlapWarning(
                    existingPaymentID: existing.id,
                    existingDescription: existing.description,
                    existingAmount: existing.money,
                    existingDate: existing.paidAt,
                    reason: "Same-day unreferenced manual payment \(existing.money.plainText) (“\(existing.description)”) sits on this wallet — check if \(existing.id.uuidString) is a manual placeholder or lump sum."
                ))
            }
        }
        return warnings
    }

    private static func ambiguous(_ receipt: PaymentRecord) -> ValidationError {
        .message("Could not uniquely match the receipt for \(receipt.description). Pass supersede_payment_ids or edit the matching estimate with the receipt's amount, date and reference, then import again. Nothing was imported.")
    }
}
