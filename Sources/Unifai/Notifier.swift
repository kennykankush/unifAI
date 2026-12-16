import AppKit
import UserNotifications
import UnifaiCore

/// Local macOS notifications for things that need attention. Everything is computed from saved
/// state on this Mac; nothing is sent anywhere. Each alert fires once per transition.
@MainActor final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    nonisolated static let proposalCategoryID = "UNIFAI_PROPOSAL_CATEGORY"
    nonisolated static let approveProposalActionID = "APPROVE_PROPOSAL"
    nonisolated static let rejectProposalActionID = "REJECT_PROPOSAL"
    private let defaults = UserDefaults.standard
    private var knownErrors: Set<UUID>?
    private var pendingMonthReviews = Set<String>()
    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    var enabled: Bool {
        get { defaults.object(forKey: "notificationsEnabled") as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: "notificationsEnabled")
            if !newValue {
                center.removeAllPendingNotificationRequests()
                let keys = (defaults.stringArray(forKey: "monthlyReviewNotices") ?? []).filter { $0 != MonthlyReview.monthKey(.now) }
                defaults.set(keys, forKey: "monthlyReviewNotices")
            }
        }
    }

    func start() {
        guard !AppRuntime.fixtureMode else { return }
        center.delegate = self
        let approveAction = UNNotificationAction(identifier: Self.approveProposalActionID, title: "Approve", options: [])
        let rejectAction = UNNotificationAction(identifier: Self.rejectProposalActionID, title: "Reject", options: [.destructive])
        let proposalCategory = UNNotificationCategory(
            identifier: Self.proposalCategoryID,
            actions: [approveAction, rejectAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([proposalCategory])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let userInfo = response.notification.request.content.userInfo
        if let rawID = userInfo["proposalID"] as? String, let proposalID = UUID(uuidString: rawID) {
            if response.actionIdentifier == Self.approveProposalActionID {
                await MainActor.run {
                    if let store = AppRuntime.store {
                        do {
                            _ = try store.approveProposal(proposalID)
                        } catch {
                            store.notice = error.localizedDescription
                            AppRuntime.openMain?()
                            AppRuntime.openReviewDock?()
                            NSApp.activate(ignoringOtherApps: true)
                        }
                    }
                }
                return
            }
            if response.actionIdentifier == Self.rejectProposalActionID {
                await MainActor.run {
                    try? AppRuntime.store?.rejectProposal(proposalID)
                }
                return
            }
        }
        if (userInfo["openReviewDock"] as? Bool) == true {
            await MainActor.run {
                AppRuntime.openMain?()
                AppRuntime.openReviewDock?()
                NSApp.activate(ignoringOtherApps: true)
            }
            return
        }
        if (userInfo["openSubscriptions"] as? Bool) == true {
            await MainActor.run {
                AppRuntime.openMain?()
                AppRuntime.navigate?(.subscriptions)
                NSApp.activate(ignoringOtherApps: true)
            }
            return
        }
        guard let key = userInfo["reviewMonth"] as? String,
              let date = MonthlyReview.date(for: key) else { return }
        await MainActor.run {
            AppRuntime.pendingMonthlyReview = key
            AppRuntime.openMain?()
            if let open = AppRuntime.openMonthlyReview { AppRuntime.pendingMonthlyReview = nil; open(date) }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    static func defaultThreshold(for currency: String) -> Decimal { ConnectedAccount.defaultLowBalance(for: currency) }

    func evaluate(_ store: AppStore) {
        guard enabled, !AppRuntime.fixtureMode else { return }
        let state = store.state
        // Refresh failures: only for wallets that newly gain an error.
        let errors = Set(state.accounts.filter { $0.lastError != nil }.map(\.id))
        if let known = knownErrors {
            for account in state.accounts where errors.subtracting(known).contains(account.id) {
                post("error-\(account.id)", title: "\(name(account)) could not refresh", body: account.lastError ?? "Open Unifai to see the error.")
            }
        }
        knownErrors = errors

        // Low credit, once until it recovers.
        var alerted = Set(defaults.stringArray(forKey: "lowBalanceAlerted") ?? [])
        for account in state.accounts where account.mode == .live {
            guard let balance = account.snapshot?.balances.first else { continue }
            let threshold = account.lowBalanceAlert ?? Self.defaultThreshold(for: balance.currency)
            let key = account.id.uuidString
            if balance.amount < threshold {
                if !alerted.contains(key) {
                    alerted.insert(key)
                    post("low-\(key)", title: "\(name(account)) is running low", body: "\(balance.amountText) \(balance.currency) left, below your \(Money(threshold, balance.currency).amountText) alert.")
                }
            } else { alerted.remove(key) }
        }
        defaults.set(Array(alerted), forKey: "lowBalanceAlerted")

        // Budget: 80% and 100%, once per month each.
        if let budget = state.monthlyBudget, budget.amount > 0 {
            let spent = state.monthToDateSpend(in: budget.currency, rates: store.rates, includeAccruing: true).spent
            let ratio = NSDecimalNumber(decimal: spent.amount / budget.amount).doubleValue
            let month = Date.now.formatted(.iso8601.year().month())
            for (level, title) in [(1.0, "You have reached your AI budget"), (0.8, "80% of your AI budget is used")] where ratio >= level {
                let key = "budget-\(month)-\(Int(level * 100))"
                if !defaults.bool(forKey: key) {
                    defaults.set(true, forKey: key)
                    post(key, title: title, body: "\(spent.amountText) of \(budget.amountText) \(budget.currency) spent this month.")
                }
                break
            }
        }
        notifyTimeline(state)
        notifyMonthlyReview(store)
        notifyRenewalCheckIns(state)
        scheduleUpcoming(state)
    }

    /// Fires a local macOS check-in notification once per due/overdue manual renewal cycle or zombie auto alert.
    private func notifyRenewalCheckIns(_ state: PersistentState) {
        var sent = Set(defaults.stringArray(forKey: "notifiedRenewalCheckIns") ?? [])
        var changed = false
        for item in RenewalCheckIn.urgent(in: state) {
            let cycleDay = item.schedule.nextRenewal.formatted(.iso8601.year().month().day())
            let key: String
            let title: String
            let body: String
            switch item.kind {
            case .dueManual(let matched):
                key = "checkin-due-\(item.schedule.id.uuidString)-\(cycleDay)"
                if let matched {
                    title = "Advance \(item.schedule.name) renewal?"
                    body = "Found \(matched.money.plainText) already recorded. Open Subscriptions to advance to next month."
                } else {
                    title = "Have you paid for \(item.schedule.name)?"
                    body = "Expected \(item.schedule.price.plainText) on \(item.schedule.nextRenewal.formatted(date: .abbreviated, time: .omitted)). Open Unifai to confirm or cancel."
                }
            case .zombieAuto(let payments):
                key = "checkin-zombie-\(item.schedule.id.uuidString)-\(payments.count)"
                title = "Still paying for \(item.schedule.name)?"
                body = "\(payments.count) consecutive Auto charges haven't been confirmed. Open Unifai to confirm or pause."
            case .unexpectedCharge(let payment):
                key = "checkin-unexpected-\(item.schedule.id.uuidString)-\(payment.id.uuidString)"
                title = "Charged while \(item.schedule.name) was paused"
                body = "\(payment.money.plainText) was recorded on \(payment.paidAt.formatted(date: .abbreviated, time: .omitted)). Open Unifai to review."
            case .recentAuto:
                continue
            }
            guard !sent.contains(key) else { continue }
            sent.insert(key)
            changed = true
            let content = UNMutableNotificationContent()
            content.title = title; content.body = body; content.sound = .default
            content.userInfo = ["openSubscriptions": true]
            center.add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
        }
        if changed {
            defaults.set(Array(sent.sorted().suffix(250)), forKey: "notifiedRenewalCheckIns")
        }
    }

    /// Early resets, free resets, cost spikes and reset posts, once each. Events already saved when
    /// notifications first run are only marked seen.
    private func notifyTimeline(_ state: PersistentState) {
        let notable: Set<TimelineKind> = [.earlyReset, .resetCredit, .anomaly, .post, .recorded, .productUpdate, .policyChange]
        let events = (state.events ?? []).filter { $0.important && notable.contains($0.kind) }
        guard let seenList = defaults.stringArray(forKey: "notifiedEvents") else {
            defaults.set(events.map(\.id), forKey: "notifiedEvents"); return
        }
        var seen = Set(seenList)
        for event in events where !seen.contains(event.id) {
            seen.insert(event.id)
            guard event.date > Date.now.addingTimeInterval(-12 * 3600) || event.kind != .post else { continue }
            post("event-\(event.id)", title: event.title, body: event.detail)
        }
        defaults.set(Array(seen.prefix(800)), forKey: "notifiedEvents")
    }

    private func notifyMonthlyReview(_ store: AppStore) {
        center.removePendingNotificationRequests(withIdentifiers: (store.state.reviewedMonths ?? []).map { "month-review-" + $0 })
        let handled = Set(defaults.stringArray(forKey: "monthlyReviewNotices") ?? []).union(pendingMonthReviews)
        for reminder in MonthReviewReminder.pending(state: store.state, rates: store.rates, handled: handled) {
            pendingMonthReviews.insert(reminder.monthKey)
            let content = UNMutableNotificationContent()
            content.title = reminder.title; content.body = reminder.body; content.sound = .default
            content.userInfo = ["reviewMonth": reminder.monthKey]
            let trigger = reminder.fireAt.map { date in
                UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date), repeats: false)
            }
            center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger)) { error in
                Task { @MainActor in
                    self.pendingMonthReviews.remove(reminder.monthKey)
                    if error == nil && self.enabled {
                        var keys = Set(self.defaults.stringArray(forKey: "monthlyReviewNotices") ?? [])
                        keys.insert(reminder.monthKey)
                        self.defaults.set(Array(keys.sorted().suffix(120)), forKey: "monthlyReviewNotices")
                    }
                }
            }
        }
    }

    /// Renewal reminders the day before at 9:00, and limit-reset notices at the reset time.
    private func scheduleUpcoming(_ state: PersistentState) {
        let activePlans = state.subscriptions.filter { $0.willRenew() }
        let ids = activePlans.map { "renewal-\($0.id)" } + state.accounts.flatMap { account in (account.snapshot?.allowances ?? []).map { "reset-\(account.id)-\($0.name)" } }
        center.getPendingNotificationRequests { pending in
            let stale = pending.map(\.identifier).filter { ($0.hasPrefix("renewal-") || $0.hasPrefix("reset-")) && !ids.contains($0) }
            Task { @MainActor in self.center.removePendingNotificationRequests(withIdentifiers: stale) }
        }
        for plan in activePlans {
            guard let dayBefore = Calendar.current.date(byAdding: .day, value: -1, to: plan.nextRenewal),
                  let fireAt = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: dayBefore), fireAt > .now else { continue }
            schedule(id: "renewal-\(plan.id)", at: fireAt, title: "\(plan.name) renews tomorrow",
                     body: "Expected \(plan.price.amountText) \(plan.price.currency)\(plan.recordsAutomatically ? ". Unifai will record it automatically." : ".")")
        }
        for account in state.accounts {
            for window in account.snapshot?.allowances ?? [] where window.usedPercent >= 100 {
                guard let reset = window.resetsAt, reset > .now else { continue }
                schedule(id: "reset-\(account.id)-\(window.name)", at: reset, title: "\(name(account)): \(window.name.lowercased()) has reset",
                         body: "Your usage allowance is available again.")
            }
        }
    }

    func renewalsRecorded(_ payments: [PaymentRecord]) {
        guard enabled, !payments.isEmpty, !AppRuntime.fixtureMode else { return }
        let list = payments.map { "\($0.description) \($0.money.amountText) \($0.money.currency)" }.joined(separator: ", ")
        post("recorded-\(payments[0].id)", title: "Renewal recorded", body: "\(list). Marked Auto until a receipt confirms it.")
    }

    /// Fires a local macOS notification with inline Approve / Reject buttons once per newly queued agent proposal.
    func notifyNewProposals(_ store: AppStore) {
        guard enabled, !AppRuntime.fixtureMode, !store.pendingProposals.isEmpty else { return }
        var sent = Set(defaults.stringArray(forKey: "notifiedAgentProposals") ?? [])
        var changed = false
        for proposal in store.pendingProposals {
            let key = proposal.id.uuidString
            guard !sent.contains(key) else { continue }
            sent.insert(key)
            changed = true
            let eval = store.evaluateProposal(proposal)
            let content = UNMutableNotificationContent()
            content.title = "\(proposal.displayAgentName) proposed a change"
            let deltaNote: String = {
                if eval.isZeroCash { return "0 cash impact" }
                if eval.netCashDelta.isEmpty { return "" }
                return eval.netCashDelta.map { m in
                    let sign = m.amount >= 0 ? "+" : "−"
                    return "\(sign)\(Money(abs(m.amount), m.currency).plainText)"
                }.joined(separator: ", ")
            }()
            content.body = deltaNote.isEmpty ? eval.headline : "\(eval.headline) · \(deltaNote)"
            content.sound = .default
            content.categoryIdentifier = Self.proposalCategoryID
            content.userInfo = ["openReviewDock": true, "proposalID": proposal.id.uuidString]
            center.add(UNNotificationRequest(identifier: "proposal-\(key)", content: content, trigger: nil))
        }
        if changed {
            defaults.set(Array(sent.sorted().suffix(300)), forKey: "notifiedAgentProposals")
        }
    }

    /// Subtle notification after `.metadataOnly` or `.autopilot` auto-applies proposals without blocking the user.
    func notifyAutoApplied(_ proposals: [AgentProposal], store: AppStore) {
        guard enabled, !AppRuntime.fixtureMode, !proposals.isEmpty else { return }
        let titles = proposals.prefix(2).map { $0.resolvedHeadline ?? store.evaluateProposal($0).headline }.joined(separator: "; ")
        let extra = proposals.count > 2 ? " (+\(proposals.count - 2) more)" : ""
        let content = UNMutableNotificationContent()
        content.title = proposals.count == 1 ? "Auto-applied agent update" : "Auto-applied \(proposals.count) agent updates"
        content.body = titles + extra
        content.userInfo = ["openReviewDock": false]
        center.add(UNNotificationRequest(identifier: "auto-applied-\(proposals[0].id.uuidString)", content: content, trigger: nil))
    }

    private func name(_ account: ConnectedAccount) -> String {
        "\(Catalogue.integration(account.integrationID)?.name ?? account.integrationID) (\(account.label))"
    }

    private func post(_ id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.sound = .default
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    private func schedule(id: String, at date: Date, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.sound = .default
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
    }
}
