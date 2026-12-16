import Foundation

/// Pure, testable accountability engine for subscription renewals:
/// - Detects due/overdue manual renewals (and checks if a matching payment already exists to prevent duplicates)
/// - Guards against zombie auto-records (2+ unconfirmed Auto charges in a row)
/// - Surfaces unexpected charges landing on paused/cancelled plans
/// - Enriches check-ins with local MCP usage counts and billing-rail cancellation hints
public enum RenewalCheckIn {
    public enum Kind: Equatable {
        /// Renewal date arrived or passed without auto-recording (or pre-dating schedule creation).
        /// `matchedPayment` is non-nil when a confirmed subscription payment already exists on the same wallet
        /// in the renewal window (so the user can advance the schedule in 1 click without double-counting).
        case dueManual(matchedPayment: PaymentRecord?)
        /// 2 or more consecutive unconfirmed Auto charges are piling up — ask if still paying or cancelled.
        case zombieAuto(payments: [PaymentRecord])
        /// 1 recent unconfirmed Auto charge awaiting quick confirmation or cancellation.
        case recentAuto(payment: PaymentRecord)
        /// A confirmed subscription payment arrived on a paused/cancelled wallet after it was paused.
        case unexpectedCharge(payment: PaymentRecord)
    }

    public struct Item: Identifiable, Equatable {
        public var id: String
        public var schedule: SubscriptionSchedule
        public var account: ConnectedAccount?
        public var kind: Kind
        /// Calendar days past `nextRenewal` (0 = due today, positive = overdue, negative = upcoming).
        public var daysOverdue: Int
        /// Local usage evidence (e.g. from MCPScan in the last 30 days) to help decide keep vs cancel.
        public var usageNote: String?
        public var usageIsZero: Bool
        /// Billing rail hint (e.g. "Apple App Store · kennykankush@gmail.com") so the user knows where to cancel.
        public var billingHint: String?

        public init(id: String, schedule: SubscriptionSchedule, account: ConnectedAccount?, kind: Kind,
                    daysOverdue: Int, usageNote: String?, usageIsZero: Bool, billingHint: String?) {
            self.id = id; self.schedule = schedule; self.account = account; self.kind = kind
            self.daysOverdue = daysOverdue; self.usageNote = usageNote; self.usageIsZero = usageIsZero; self.billingHint = billingHint
        }

        public var isUrgent: Bool {
            switch kind {
            case .dueManual, .zombieAuto, .unexpectedCharge: return true
            case .recentAuto: return false
            }
        }

        /// The next renewal date after advancing from the current overdue cycle while keeping the billing anchor.
        public func nextDateAfterAdvancing(now: Date = .now) -> Date {
            RenewalCheckIn.advancedNextRenewal(for: schedule, now: now)
        }
    }

    /// Maximum unconfirmed Auto charges allowed to stack on one schedule before auto-recording pauses
    /// and demands a human check-in ("Still paying, or did you cancel?").
    public static let zombieAutoThreshold = 2

    /// Advances `schedule.nextRenewal` by whole cadence periods until it lands strictly after `now`'s day,
    /// preserving the original billing day-of-month anchor (e.g. Nov 30 → Dec 30).
    public static func advancedNextRenewal(for schedule: SubscriptionSchedule, now: Date = .now) -> Date {
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: now)
        var next = schedule.advanced(from: schedule.nextRenewal)
        var guardCount = 0
        while cal.startOfDay(for: next) <= startOfToday && guardCount < 60 {
            next = schedule.advanced(from: next)
            guardCount += 1
        }
        return next
    }

    /// Finds a confirmed subscription payment on the same wallet that already covers an overdue/due renewal window.
    public static func matchingConfirmedPayment(for schedule: SubscriptionSchedule, in payments: [PaymentRecord], now: Date = .now) -> PaymentRecord? {
        guard let accountID = schedule.accountID else { return nil }
        let cal = Calendar.current
        let windowStart = cal.date(byAdding: .day, value: -7, to: cal.startOfDay(for: schedule.nextRenewal)) ?? schedule.nextRenewal.addingTimeInterval(-7 * 86400)
        return payments
            .filter { payment in
                !payment.isVoided
                    && !payment.autoRecorded
                    && payment.kind == .subscription
                    && payment.accountID == accountID
                    && payment.money.currency == schedule.price.currency
                    && payment.paidAt >= windowStart
                    && payment.paidAt <= now
            }
            .sorted { $0.paidAt > $1.paidAt }
            .first
    }

    /// Computes all pending renewal check-in items, ordered urgent-first then oldest-due first.
    public static func pending(in state: PersistentState, now: Date = .now) -> [Item] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        var items: [Item] = []

        for schedule in state.subscriptions {
            let account = schedule.accountID.flatMap { id in state.accounts.first { $0.id == id } }
            let usage = localUsageEvidence(for: schedule, account: account, in: state, now: now)
            let billingHint = account?.billingDisplay
            let scheduleDay = cal.startOfDay(for: schedule.nextRenewal)
            let daysOverdue = cal.dateComponents([.day], from: scheduleDay, to: today).day ?? 0

            // 1. Paused / cancelled schedule that unexpectedly received a confirmed subscription payment after pause.
            if schedule.isPaused(at: now) {
                if let accountID = schedule.accountID, let pausedAt = schedule.pausedAt {
                    let cutoff = max(pausedAt, now.addingTimeInterval(-35 * 86400))
                    if let shock = state.payments
                        .filter({ !$0.isVoided && !$0.autoRecorded && $0.kind == .subscription && $0.accountID == accountID && $0.paidAt > cutoff && $0.paidAt <= now })
                        .sorted(by: { $0.paidAt > $1.paidAt })
                        .first {
                        items.append(Item(
                            id: "unexpected-\(schedule.id.uuidString)-\(shock.id.uuidString)",
                            schedule: schedule,
                            account: account,
                            kind: .unexpectedCharge(payment: shock),
                            daysOverdue: 0,
                            usageNote: usage.note,
                            usageIsZero: usage.isZero,
                            billingHint: billingHint
                        ))
                    }
                }
                continue
            }

            // Respect active snooze window for due/auto check-ins (clears automatically once snooze date passes).
            let isSnoozed = schedule.snoozedUntil.map { now < $0 } ?? false

            // 2. Unconfirmed Auto charges belonging to this schedule.
            let unconfirmedAuto = state.payments
                .filter { !$0.isVoided && $0.scheduleID == schedule.id && $0.autoRecorded }
                .sorted { $0.paidAt > $1.paidAt }

            if unconfirmedAuto.count >= zombieAutoThreshold && !isSnoozed {
                items.append(Item(
                    id: "zombie-\(schedule.id.uuidString)",
                    schedule: schedule,
                    account: account,
                    kind: .zombieAuto(payments: unconfirmedAuto),
                    daysOverdue: max(0, daysOverdue),
                    usageNote: usage.note,
                    usageIsZero: usage.isZero,
                    billingHint: billingHint
                ))
                continue
            }

            // 3. Active schedule whose renewal date has arrived or passed (manual check-in OR pre-creation date).
            if schedule.willRenew(at: now) && scheduleDay <= today && !isSnoozed {
                let matched = matchingConfirmedPayment(for: schedule, in: state.payments, now: now)
                items.append(Item(
                    id: "due-\(schedule.id.uuidString)",
                    schedule: schedule,
                    account: account,
                    kind: .dueManual(matchedPayment: matched),
                    daysOverdue: max(0, daysOverdue),
                    usageNote: usage.note,
                    usageIsZero: usage.isZero,
                    billingHint: billingHint
                ))
                continue
            }

            // 4. Single unconfirmed Auto payment (non-urgent verification card on Subscriptions).
            if let latestAuto = unconfirmedAuto.first {
                items.append(Item(
                    id: "auto-\(schedule.id.uuidString)-\(latestAuto.id.uuidString)",
                    schedule: schedule,
                    account: account,
                    kind: .recentAuto(payment: latestAuto),
                    daysOverdue: 0,
                    usageNote: usage.note,
                    usageIsZero: usage.isZero,
                    billingHint: billingHint
                ))
            }
        }

        return items.sorted { a, b in
            if a.isUrgent != b.isUrgent { return a.isUrgent && !b.isUrgent }
            if a.daysOverdue != b.daysOverdue { return a.daysOverdue > b.daysOverdue }
            return a.schedule.nextRenewal < b.schedule.nextRenewal
        }
    }

    public static func urgent(in state: PersistentState, now: Date = .now) -> [Item] {
        pending(in: state, now: now).filter(\.isUrgent)
    }

    public static func item(for scheduleID: UUID, in state: PersistentState, now: Date = .now) -> Item? {
        pending(in: state, now: now).first { $0.schedule.id == scheduleID }
    }

    private static func localUsageEvidence(for schedule: SubscriptionSchedule, account: ConnectedAccount?, in state: PersistentState, now: Date) -> (note: String?, isZero: Bool) {
        guard let scan = state.mcpScan, let accountID = schedule.accountID else { return (nil, false) }
        guard let purchase = (state.mcpPurchases ?? []).first(where: { $0.accountID == accountID || $0.scheduleID == schedule.id }) else {
            return (nil, false)
        }
        let since = now.addingTimeInterval(-30 * 86400)
        let recentCalls = scan.calls.filter { $0.server.caseInsensitiveCompare(purchase.server) == .orderedSame && $0.date >= since }.count
        if recentCalls == 0 {
            return ("0 local MCP calls in the last 30 days", true)
        }
        return ("Used \(recentCalls) time\(recentCalls == 1 ? "" : "s") in the last 30 days", false)
    }
}
