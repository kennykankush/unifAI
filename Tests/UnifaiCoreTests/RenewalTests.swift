import XCTest
@testable import UnifaiCore

@MainActor
final class RenewalTests: XCTestCase {
    private func store() -> AppStore {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return AppStore(repository: StateRepository(directory: root.appendingPathComponent(".build/test-data/\(UUID().uuidString)")), vault: MemoryVault())
    }
    private func day(_ text: String) -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.date(from: text)!.addingTimeInterval(12 * 3600)
    }

    func testDetectsMonthlyPlanFromMessyHistoryAndFlagsUpgradePrice() throws {
        let store = store()
        try store.addAccount(integrationID: "claude-subscription", label: "Personal", billingScope: "", mode: .manual)
        let id = store.state.accounts[0].id
        let history: [(String, Decimal, String)] = [("2026-04-18", 149.99, "Claude Max 5x"), ("2026-06-11", 149.99, "Claude Max 5x"), ("2026-07-11", 149.99, "Claude Max 5x"),
                                                    ("2026-08-11", 120.16, "Claude Max 5x (upgrade)"), ("2026-08-11", 30, "Claude Pro"), ("2026-09-20", 149.99, "Claude Max 5x"),
                                                    ("2026-10-06", 230.09, "Claude Max 20x (upgrade)")]
        for (index, entry) in history.enumerated() {
            try store.savePayment(.init(accountID: id, description: entry.2, kind: .subscription, money: Money(entry.1, "SGD"), paidAt: day(entry.0), reference: "R\(index)"), now: day("2026-10-19"))
        }
        let suggestions = RenewalDetector.suggestions(store.state, now: day("2026-10-19"))
        XCTAssertEqual(suggestions.count, 1)
        XCTAssertEqual(suggestions[0].name, "Claude Max 20x")
        XCTAssertEqual(suggestions[0].cadence, .monthly)
        XCTAssertEqual(Calendar.current.component(.day, from: suggestions[0].nextRenewal), 6)
        XCTAssertEqual(Calendar.current.component(.month, from: suggestions[0].nextRenewal), 11)
        XCTAssertTrue(suggestions[0].estimated)

        try store.dismissSuggestion(suggestions[0].id)
        XCTAssertTrue(RenewalDetector.suggestions(store.state, now: day("2026-10-19")).isEmpty)
    }

    func testNoSuggestionForLapsedPlansOrWalletsWithSchedules() throws {
        let store = store()
        try store.addAccount(integrationID: "chatgpt", label: "Personal", billingScope: "", mode: .manual)
        let id = store.state.accounts[0].id
        for (index, date) in ["2025-01-05", "2025-02-05", "2025-03-05"].enumerated() {
            try store.savePayment(.init(accountID: id, description: "ChatGPT Plus", kind: .subscription, money: Money(20, "USD"), paidAt: day(date), reference: "C\(index)"))
        }
        XCTAssertTrue(RenewalDetector.suggestions(store.state, now: day("2026-10-19")).isEmpty, "Lapsed for over a year")
        XCTAssertEqual(RenewalDetector.suggestions(store.state, now: day("2025-03-20")).count, 1)
        try store.saveSubscription(.init(accountID: id, name: "ChatGPT Plus", price: Money(20, "USD"), cadence: .monthly, nextRenewal: day("2025-04-05")))
        XCTAssertTrue(RenewalDetector.suggestions(store.state, now: day("2025-03-20")).isEmpty)
    }

    func testRecordsDueRenewalsOnceAndAdvancesWithoutInventingHistory() throws {
        let store = store()
        let created = day("2026-09-01")
        try store.saveSubscription(.init(name: "Claude Max 20x", price: Money(299.98, "SGD"), cadence: .monthly, nextRenewal: day("2026-09-06"), createdAt: created))
        try store.saveSubscription(.init(name: "Old plan", price: Money(10, "USD"), cadence: .monthly, nextRenewal: day("2026-08-01"), createdAt: created))
        try store.saveSubscription(.init(name: "Manual plan", price: Money(5, "USD"), cadence: .monthly, nextRenewal: day("2026-09-10"), autoRecord: false, createdAt: created))

        let posted = store.recordDueRenewals(now: day("2026-10-19"))
        XCTAssertEqual(posted.map(\.paidAt), [day("2026-09-06"), day("2026-10-06")])
        XCTAssertTrue(posted.allSatisfy(\.autoRecorded))
        XCTAssertEqual(Ledger.paidTotals(store.state.payments), [Money(599.96, "SGD")])
        XCTAssertEqual(store.state.subscriptions[0].nextRenewal, day("2026-11-06"))
        XCTAssertEqual(store.state.subscriptions[1].nextRenewal, day("2026-08-01"), "Dates before the schedule existed are left for the user")
        XCTAssertEqual(store.state.subscriptions[2].nextRenewal, day("2026-09-10"), "Auto-record off")
        XCTAssertTrue(store.recordDueRenewals(now: day("2026-10-19")).isEmpty, "Idempotent")

        try store.confirmPayment(posted[0].id)
        XCTAssertFalse(store.state.payments.first { $0.id == posted[0].id }!.autoRecorded)
    }

    func testImportedReceiptReplacesTheAutomaticEntry() throws {
        let store = store()
        try store.addAccount(integrationID: "claude-subscription", label: "Personal", billingScope: "", mode: .manual)
        let id = store.state.accounts[0].id
        try store.saveSubscription(.init(accountID: id, name: "Claude Max 20x", price: Money(299.98, "SGD"), cadence: .monthly, nextRenewal: day("2026-10-06"), createdAt: day("2026-10-01")))
        _ = store.recordDueRenewals(now: day("2026-10-19"))
        XCTAssertEqual(store.state.payments.count, 1)
        let summary = try store.importPayments(try PaymentImport.parse("date,description,amount,currency,kind,account,reference\n2026-10-07,Claude Max 20x,327.00,SGD,subscription,claude-subscription,REAL-1"), now: day("2026-10-19"))
        XCTAssertEqual(summary.replaced, 1)
        XCTAssertEqual(store.state.payments.count, 1)
        XCTAssertEqual(store.state.payments[0].reference, "REAL-1")
        XCTAssertFalse(store.state.payments[0].autoRecorded)
    }

    func testOverdueManualRenewalMatchesExistingPaymentAndAdvancesWithoutDuplicate() throws {
        let store = store()
        let refero = try store.addAccount(integrationID: "mcp-service", label: "Refero MCP", billingScope: "", mode: .manual)
        let sched = SubscriptionSchedule(accountID: refero.id, name: "Refero MCP", price: Money(17, "USD"),
                                         cadence: .monthly, nextRenewal: day("2026-11-30"), autoRecord: false, createdAt: day("2026-11-02"))
        try store.saveSubscription(sched)
        // Simulate a legacy state where the Dec 3 payment already exists while schedule stayed stuck on Nov 30.
        try store.savePayment(.init(accountID: refero.id, description: "Refero MCP", kind: .subscription, money: Money(17, "USD"), paidAt: day("2026-12-03")), now: day("2026-12-04"))
        // Saving a confirmed payment on an overdue manual schedule now auto-advances nextRenewal immediately!
        XCTAssertEqual(Calendar.current.component(.month, from: store.state.subscriptions[0].nextRenewal), 12)
        XCTAssertEqual(Calendar.current.component(.day, from: store.state.subscriptions[0].nextRenewal), 30)

        // If a schedule is manually set back to Nov 30 while the Dec 3 payment already exists, Check-In detects the match.
        var stuck = store.state.subscriptions[0]
        stuck.nextRenewal = day("2026-11-30")
        try store.saveSubscription(stuck)
        let pending = RenewalCheckIn.urgent(in: store.state, now: day("2026-12-04"))
        XCTAssertEqual(pending.count, 1)
        if case .dueManual(let matched) = pending[0].kind {
            XCTAssertNotNil(matched)
            XCTAssertEqual(matched?.money, Money(17, "USD"))
        } else {
            XCTFail("Expected .dueManual with matchedPayment")
        }

        // 1-click advance moves schedule to Dec 30 with ZERO duplicate payment.
        try store.advanceRenewalWithoutPayment(sched.id, now: day("2026-12-04"))
        XCTAssertEqual(store.state.payments.count, 1)
        XCTAssertEqual(Calendar.current.component(.month, from: store.state.subscriptions[0].nextRenewal), 12)
        XCTAssertEqual(Calendar.current.component(.day, from: store.state.subscriptions[0].nextRenewal), 30)
        XCTAssertTrue(RenewalCheckIn.urgent(in: store.state, now: day("2026-12-04")).isEmpty)
    }

    func testMarkRenewalPaidLogsConfirmedPaymentAdvancesDateAndUpdatesPrice() throws {
        let store = store()
        let grok = try store.addAccount(integrationID: "grok-subscription", label: "Grok Bot", billingScope: "", mode: .manual)
        let sched = SubscriptionSchedule(accountID: grok.id, name: "SuperGrok", price: Money(40, "SGD"),
                                         cadence: .monthly, nextRenewal: day("2026-12-01"), autoRecord: false, createdAt: day("2026-11-01"))
        try store.saveSubscription(sched)

        try store.markRenewalPaid(sched.id, amount: Money(42, "SGD"), paidAt: day("2026-12-03"), reference: "GROK-DEC",
                                  updateFuturePrice: true, now: day("2026-12-04"))
        XCTAssertEqual(store.state.payments.count, 1)
        XCTAssertEqual(store.state.payments[0].money, Money(42, "SGD"))
        XCTAssertFalse(store.state.payments[0].autoRecorded)
        XCTAssertEqual(store.state.subscriptions[0].price, Money(42, "SGD"))
        XCTAssertEqual(Calendar.current.component(.month, from: store.state.subscriptions[0].nextRenewal), 1)
        XCTAssertEqual(Calendar.current.component(.day, from: store.state.subscriptions[0].nextRenewal), 1)
    }

    func testZombieAutoRecordGuardStopsAfterTwoUnconfirmedAndDropsOnCancel() throws {
        let store = store()
        let sub = SubscriptionSchedule(name: "Forgotten Tool", price: Money(20, "USD"),
                                       cadence: .monthly, nextRenewal: day("2026-09-05"), autoRecord: true, createdAt: day("2026-09-01"))
        try store.saveSubscription(sub)
        // Add an earlier confirmed payment that must NEVER be deleted when cancelling.
        try store.savePayment(.init(description: "Forgotten Tool", kind: .subscription, money: Money(20, "USD"), paidAt: day("2026-08-05")), now: day("2026-12-10"))

        // 4 months pass without user confirming any Auto charges -> cap at 2 unconfirmed Auto entries!
        let posted = store.recordDueRenewals(now: day("2026-12-10"))
        XCTAssertEqual(posted.count, 2)
        let urgent = RenewalCheckIn.urgent(in: store.state, now: day("2026-12-10"))
        XCTAssertEqual(urgent.count, 1)
        if case .zombieAuto(let autoList) = urgent[0].kind {
            XCTAssertEqual(autoList.count, 2)
        } else {
            XCTFail("Expected .zombieAuto alert")
        }

        // User says "I cancelled — drop unconfirmed & pause": removes ONLY the 2 ghost Auto charges, preserves Aug confirmed payment!
        try store.cancelSubscriptionFromCheckIn(sub.id, removeUnconfirmedAuto: true, now: day("2026-12-10"))
        XCTAssertTrue(store.state.subscriptions[0].isPaused(at: day("2026-12-10")))
        XCTAssertEqual(store.state.payments.count, 1)
        XCTAssertEqual(store.state.payments[0].paidAt, day("2026-08-05"))
    }

    func testSnoozeAndUnexpectedChargeOnPausedPlan() throws {
        let store = store()
        let acct = try store.addAccount(integrationID: "chatgpt", label: "Personal", billingScope: "", mode: .manual)
        let sub = SubscriptionSchedule(accountID: acct.id, name: "ChatGPT Plus", price: Money(30, "SGD"),
                                       cadence: .monthly, nextRenewal: day("2026-12-01"), autoRecord: false, createdAt: day("2026-11-01"))
        try store.saveSubscription(sub)

        // Snooze 3 days hides check-in on Dec 4, resurfaces on Dec 8.
        try store.snoozeRenewalCheckIn(sub.id, days: 3, now: day("2026-12-04"))
        XCTAssertTrue(RenewalCheckIn.urgent(in: store.state, now: day("2026-12-05")).isEmpty)
        XCTAssertEqual(RenewalCheckIn.urgent(in: store.state, now: day("2026-12-08")).count, 1)

        // Cancel plan, then an unexpected confirmed charge arrives later -> flags .unexpectedCharge!
        try store.cancelSubscriptionFromCheckIn(sub.id, now: day("2026-12-08"))
        try store.savePayment(.init(accountID: acct.id, description: "ChatGPT Plus", kind: .subscription, money: Money(30, "SGD"), paidAt: day("2026-12-15")), now: day("2026-12-16"))
        let shock = RenewalCheckIn.urgent(in: store.state, now: day("2026-12-16"))
        XCTAssertEqual(shock.count, 1)
        if case .unexpectedCharge(let payment) = shock[0].kind {
            XCTAssertEqual(payment.money, Money(30, "SGD"))
        } else {
            XCTFail("Expected .unexpectedCharge alert")
        }
    }
}
