import XCTest
@testable import UnifaiCore

@MainActor
final class WalletAndLifecycleTests: XCTestCase {
    override func tearDown() { StubProtocol.handler = nil; super.tearDown() }

    private func store() -> AppStore {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return AppStore(repository: StateRepository(directory: root.appendingPathComponent(".build/test-data/\(UUID().uuidString)")), vault: MemoryVault())
    }

    private func day(_ text: String) -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: text)!.addingTimeInterval(12 * 3600)
    }

    // MARK: - xAI & X Developer Console live prepaid wallets

    func testXAIBalanceDecodesLedgerSignCentsAndPurchases() async throws {
        let session = StubProtocol.session(); defer { session.invalidateAndCancel() }
        let teamID = "65c1e471-205f-4566-9c5a-07198bcdf4ce"
        let credential = try ScopedToken.encode(scope: teamID, token: "xai-mgmt-token", integration: "xai")
        StubProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString, "https://management-api.x.ai/v1/billing/teams/\(teamID)/prepaid/balance")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer xai-mgmt-token")
            let body = """
            {
              "total": { "val": "-1000" },
              "changes": [
                { "changeOrigin": "PURCHASE", "topupStatus": "SUCCEEDED", "amount": { "val": "-1000" } },
                { "changeOrigin": "AUTO_PURCHASE", "topupStatus": "FAILED", "amount": { "val": "-2500" } },
                { "changeOrigin": "FREE", "topupStatus": "SUCCEEDED", "amount": { "val": "-250" } },
                { "changeOrigin": "SPEND", "amount": { "val": "250" } }
              ]
            }
            """
            return (200, [:], Data(body.utf8))
        }
        let snapshot = try await BalanceClient(session: session).fetch(integrationID: "xai", credential: credential, now: day("2026-12-04"))
        XCTAssertEqual(snapshot.balances, [Money(10, "USD")])
        XCTAssertEqual(snapshot.details.first { $0.label == "Reported credits purchased" }?.value, Money(10, "USD"))
        XCTAssertEqual(snapshot.details.first { $0.label == "Promotional balance" }?.value, Money(Decimal(string: "2.50")!, "USD"))
        XCTAssertEqual(snapshot.reportedConsumption, [Money(Decimal(string: "2.50")!, "USD")])
        XCTAssertEqual(snapshot.consumptionPeriod, "Returned ledger")
        XCTAssertEqual(snapshot.providerScope, "xai:\(teamID)")
        XCTAssertEqual(Catalogue.integration("xai")?.status, .ready)
        XCTAssertEqual(Catalogue.integration("xai")?.billing, .prepaid)
    }

    func testXAIOverdrawnMalformedAndAuthErrors() async throws {
        let overdrawn = try XAIBillingClient.decode(Data(#"{"total":{"val":"250"},"changes":[]}"#.utf8), teamID: "team_1", now: day("2026-12-04"))
        XCTAssertEqual(overdrawn.balances, [Money(0, "USD")])
        XCTAssertEqual(overdrawn.details.first { $0.label == "Overdrawn balance" }?.value, Money(Decimal(string: "-2.50")!, "USD"))

        let numericVal = try XAIBillingClient.decode(Data(#"{"total":{"val":-1550}}"#.utf8), teamID: "team_1", now: day("2026-12-04"))
        XCTAssertEqual(numericVal.balances, [Money(Decimal(string: "15.50")!, "USD")])

        for bad in ["{}", #"{"total":{"val":"oops"}}"#, #"{"total":{"val":"1e5"}}"#] {
            XCTAssertThrowsError(try XAIBillingClient.decode(Data(bad.utf8), teamID: "team_1"))
        }

        let session = StubProtocol.session(); defer { session.invalidateAndCancel() }
        StubProtocol.handler = { _ in (403, [:], Data("internal secret detail".utf8)) }
        let credential = try ScopedToken.encode(scope: "team_1", token: "bad-key", integration: "xai")
        do {
            _ = try await BalanceClient(session: session).fetch(integrationID: "xai", credential: credential)
            XCTFail("Expected authorization error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Management API key"))
            XCTAssertFalse(error.localizedDescription.contains("internal secret detail"))
        }
    }

    func testXAITopUpDetectionAndManualSuppression() throws {
        let account = ConnectedAccount(integrationID: "xai", label: "Console", billingScope: "Personal", mode: .live)
        let t1 = day("2026-12-01"), t2 = day("2026-12-04")
        let old = try XAIBillingClient.decode(Data(#"{"total":{"val":"-1000"},"changes":[{"changeOrigin":"PURCHASE","topupStatus":"SUCCEEDED","amount":{"val":"-1000"}}]}"#.utf8), teamID: "t", now: t1)
        let new = try XAIBillingClient.decode(Data(#"{"total":{"val":"-2500"},"changes":[{"changeOrigin":"PURCHASE","topupStatus":"SUCCEEDED","amount":{"val":"-1000"}},{"changeOrigin":"PURCHASE","topupStatus":"SUCCEEDED","amount":{"val":"-1500"}}]}"#.utf8), teamID: "t", now: t2)

        let detected = TopUpWatch.payments(old: old, new: new, account: account, recorded: [], now: t2)
        XCTAssertEqual(detected.count, 1)
        XCTAssertEqual(detected[0].money, Money(15, "USD"))
        XCTAssertEqual(detected[0].estimated, true)
        XCTAssertEqual(detected[0].detection?.lowerBound, false)

        let manual = PaymentRecord(accountID: account.id, description: "xAI top-up", kind: .topUp, money: Money(15, "USD"), paidAt: day("2026-12-03"), reference: "INV-1")
        XCTAssertTrue(TopUpWatch.payments(old: old, new: new, account: account, recorded: [manual], now: t2).isEmpty)
    }

    func testXAPICreditsReadsBalanceAndDetectsTopUp() async throws {
        let session = StubProtocol.session(); defer { session.invalidateAndCancel() }
        StubProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString, "https://api.x.com/2/usage/credits")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer x-bearer")
            return (200, [:], Data(#"{"data":{"total_balance":12.50,"prepaid_balance":10.00,"free_balance":2.50}}"#.utf8))
        }
        let t1 = day("2026-12-01"), t2 = day("2026-12-04")
        let first = try await BalanceClient(session: session).fetch(integrationID: "x-api", credential: "x-bearer", now: t1)
        XCTAssertEqual(first.balances, [Money(Decimal(string: "12.50")!, "USD")])
        XCTAssertEqual(first.details.first { $0.label == "Purchased balance" }?.value, Money(10, "USD"))
        XCTAssertEqual(first.details.first { $0.label == "Promotional balance" }?.value, Money(Decimal(string: "2.50")!, "USD"))
        XCTAssertEqual(Catalogue.integration("x-api")?.status, .ready)
        XCTAssertEqual(Catalogue.integration("x-api")?.billing, .prepaid)

        let second = try BalanceClient.decode(integrationID: "x-api", data: Data(#"{"data":{"total_balance":22.50,"prepaid_balance":20.00,"free_balance":2.50}}"#.utf8),
                                              source: URL(string: "https://api.x.com/2/usage/credits")!, now: t2)
        let account = ConnectedAccount(integrationID: "x-api", label: "Dev Console", billingScope: "Personal", mode: .live)
        let detected = TopUpWatch.payments(old: first, new: second, account: account, recorded: [], now: t2)
        XCTAssertEqual(detected.count, 1)
        XCTAssertEqual(detected[0].money, Money(10, "USD"))
        XCTAssertEqual(detected[0].detection?.lowerBound, true)

        XCTAssertThrowsError(try BalanceClient.decode(integrationID: "x-api", data: Data(#"{"data":{"total_balance":-1,"prepaid_balance":0}}"#.utf8),
                                                      source: URL(string: "https://api.x.com/2/usage/credits")!, now: t2))
    }

    func testGrokSubscriptionGoogleAICatalogueImportAliasesAndModelRelevance() throws {
        XCTAssertEqual(Catalogue.integration("grok-subscription")?.status, .manual)
        XCTAssertEqual(Catalogue.integration("grok-subscription")?.billing, .subscription)
        XCTAssertEqual(Catalogue.integration("gemini-consumer")?.name, "Google AI (Gemini Pro / Ultra)")
        XCTAssertEqual(Catalogue.integration("gemini-consumer")?.billing, .subscription)

        let csv = """
        date,description,amount,currency,kind,account,reference
        2026-12-01,Google AI Ultra,139.99,SGD,subscription,Gemini subscription,G-1
        2026-12-02,Grok Premium,30.00,USD,subscription,Grok Bot,GRK-1
        2026-12-03,xAI top-up,10.00,USD,top-up,xai,XAI-1
        2026-12-04,X API credits,10.00,USD,top-up,x-api,XAPI-1
        """
        let rows = try PaymentImport.parse(csv)
        XCTAssertEqual(rows.map(\.integrationID), ["gemini-consumer", "grok-subscription", "xai", "x-api"])

        let now = day("2026-12-04")
        let created = Int(now.addingTimeInterval(-3600).timeIntervalSince1970)
        let models = Data("""
        {"data":[{"id":"x-ai/grok-4.7","name":"xAI: Grok 4.7","created":\(created)},{"id":"google/gemini-4-neon","name":"Google: Gemini 4 Neon","created":\(created)}]}
        """.utf8)
        let accounts = [
            ConnectedAccount(integrationID: "grok-subscription", label: "Personal", mode: .manual),
            ConnectedAccount(integrationID: "gemini-consumer", label: "Personal", mode: .manual)
        ]
        let events = NewModels.events(models, accounts: accounts, now: now)
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.allSatisfy(\.important))
    }

    // MARK: - Subscription Pause, Cancel-on-date, Resume

    func testPauseStopsAutoRenewalsCostSummaryOutlookAndReDetectionWhileKeepingPayments() throws {
        let store = store()
        try store.addAccount(integrationID: "claude-subscription", label: "Development", billingScope: "", mode: .manual)
        let claudeID = store.state.accounts[0].id
        for (idx, date) in ["2026-09-06", "2026-10-06", "2026-11-06"].enumerated() {
            try store.savePayment(.init(accountID: claudeID, description: "Claude Max 20x", kind: .subscription, money: Money(300, "SGD"), paidAt: day(date), reference: "CL-\(idx)"), now: day("2026-12-04"))
        }
        try store.saveSubscription(.init(accountID: claudeID, name: "Claude Max 20x", price: Money(300, "SGD"), cadence: .monthly, nextRenewal: day("2026-12-06"), createdAt: day("2026-10-01")))
        let scheduleID = store.state.subscriptions[0].id

        try store.pauseSubscription(scheduleID, now: day("2026-12-04"))
        XCTAssertTrue(store.state.subscriptions[0].isPaused(at: day("2026-12-04")))
        XCTAssertFalse(store.state.subscriptions[0].willRenew(at: day("2026-12-04")))

        // Passing Dec 6 must NOT auto-record a charge; past payments stay intact.
        XCTAssertTrue(store.recordDueRenewals(now: day("2026-12-10")).isEmpty)
        XCTAssertEqual(store.state.payments.count, 3)

        // Expected monthly cost, renewals report and MCP outlook exclude paused schedules.
        XCTAssertTrue(SubscriptionCostSummary(schedules: store.state.subscriptions, currency: "SGD", rates: nil, now: day("2026-12-04")).original.isEmpty)
        XCTAssertTrue(AgentReport.renewals(store.state, withinDays: 30, now: day("2026-12-04")).isEmpty)
        XCTAssertTrue(AgentTools.outlook(store.state, rates: nil, currency: "SGD", days: 60, now: day("2026-12-04")).charges.isEmpty)

        // RenewalDetector must NOT re-suggest Claude because a paused schedule already exists for this wallet.
        XCTAssertTrue(RenewalDetector.suggestions(store.state, now: day("2026-12-04")).isEmpty)
    }

    func testCancelAfterCurrentPeriodSkipsEndDateAndAutoPauses() throws {
        let store = store()
        try store.saveSubscription(.init(name: "Claude Max 20x", price: Money(300, "SGD"), cadence: .monthly, nextRenewal: day("2026-12-06"), createdAt: day("2026-10-01")))
        let id = store.state.subscriptions[0].id

        try store.scheduleCancellation(id, on: day("2026-12-06"), now: day("2026-12-04"))
        let before = store.state.subscriptions[0]
        XCTAssertTrue(before.isCancelling(at: day("2026-12-04")))
        XCTAssertFalse(before.isPaused(at: day("2026-12-04")))
        XCTAssertFalse(before.willRenew(at: day("2026-12-04")))
        XCTAssertTrue(SubscriptionCostSummary(schedules: store.state.subscriptions, currency: "SGD", rates: nil, now: day("2026-12-04")).original.isEmpty)
        XCTAssertTrue(AgentTools.outlook(store.state, rates: nil, currency: "SGD", days: 30, now: day("2026-12-04")).charges.isEmpty)

        // On Dec 6: zero payment recorded, schedule automatically flips to paused.
        XCTAssertTrue(store.recordDueRenewals(now: day("2026-12-06")).isEmpty)
        XCTAssertTrue(store.state.payments.isEmpty)
        XCTAssertEqual(store.state.subscriptions[0].status, .paused)
        XCTAssertNil(store.state.subscriptions[0].endsOn)
    }

    func testCancelAfterFutureRenewalChargesOnceThenStopsAndAutoPauses() throws {
        let store = store()
        try store.saveSubscription(.init(name: "Grok Premium", price: Money(30, "USD"), cadence: .monthly, nextRenewal: day("2026-12-06"), createdAt: day("2026-11-01")))
        let id = store.state.subscriptions[0].id

        try store.scheduleCancellation(id, on: day("2027-01-06"), now: day("2026-11-20"))
        XCTAssertTrue(store.state.subscriptions[0].willRenew(at: day("2026-11-20")))
        // 90-day outlook must only include Dec 6, NOT Jan 6 or Feb 6.
        let outlook = AgentTools.outlook(store.state, rates: nil, currency: "USD", days: 90, now: day("2026-11-20"))
        XCTAssertEqual(outlook.charges.map(\.date), [day("2026-12-06")])

        // On Dec 6: records Dec 6 once and advances nextRenewal to Jan 6.
        let recorded = store.recordDueRenewals(now: day("2026-12-06"))
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(store.state.subscriptions[0].nextRenewal, day("2027-01-06"))
        XCTAssertFalse(store.state.subscriptions[0].willRenew(at: day("2026-12-07")))
        XCTAssertEqual(store.state.subscriptions[0].status, .active)

        // On Jan 6: no second charge, automatically pauses.
        XCTAssertTrue(store.recordDueRenewals(now: day("2027-01-06")).isEmpty)
        XCTAssertEqual(store.state.payments.count, 1)
        XCTAssertEqual(store.state.subscriptions[0].status, .paused)
    }

    func testResumePausedSubscriptionDoesNotBackfillSkippedMonths() throws {
        let store = store()
        try store.saveSubscription(.init(name: "Claude Max 20x", price: Money(300, "SGD"), cadence: .monthly, nextRenewal: day("2026-12-06"), createdAt: day("2026-10-01")))
        let id = store.state.subscriptions[0].id
        try store.pauseSubscription(id, now: day("2026-12-04"))

        // Even if resumed with a stale past date, resumedAt prevents back-filling Dec/Jan/Feb.
        try store.resumeSubscription(id, nextRenewal: day("2026-12-06"), now: day("2027-02-10"))
        XCTAssertTrue(store.recordDueRenewals(now: day("2027-02-10")).isEmpty)

        // Resuming with next cycle records cleanly when due.
        try store.resumeSubscription(id, nextRenewal: day("2027-03-10"), now: day("2027-02-10"))
        XCTAssertTrue(store.recordDueRenewals(now: day("2027-03-09")).isEmpty)
        let march = store.recordDueRenewals(now: day("2027-03-10"))
        XCTAssertEqual(march.count, 1)
        XCTAssertEqual(march[0].paidAt, day("2027-03-10"))
    }

    func testLegacyScheduleJSONDecodesAsActive() throws {
        let json = """
        {"id":"11111111-1111-1111-1111-111111111111","name":"Legacy Plan","price":{"amount":20,"currency":"USD"},"cadence":"Monthly","nextRenewal":800000000}
        """
        let decoded = try JSONDecoder().decode(SubscriptionSchedule.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.effectiveStatus(), .active)
        XCTAssertTrue(decoded.willRenew())
        XCTAssertFalse(decoded.isPaused())
        XCTAssertFalse(decoded.isCancelling())
    }

    // MARK: - Account login email / handle tracking

    func testWalletLoginIdentityPersistenceFilteringAndAgentReport() throws {
        let store = store()
        try store.addAccount(integrationID: "claude-subscription", label: "Personal", billingScope: "", mode: .manual,
                             loginIdentity: "hadidotmulia@gmail.com", loginMethod: "Email")
        try store.addAccount(integrationID: "grok-subscription", label: "Grok Bot", billingScope: "", mode: .manual,
                             loginIdentity: "@ailumidah", loginMethod: "X")
        try store.addAccount(integrationID: "deepseek", label: "API", billingScope: "", mode: .manual,
                             loginIdentity: "kennykankush", loginMethod: "GitHub")

        XCTAssertEqual(store.state.accounts[0].loginDisplay, "hadidotmulia@gmail.com")
        XCTAssertEqual(store.state.accounts[1].loginDisplay, "X · @ailumidah")
        XCTAssertEqual(store.state.accounts[2].loginDisplay, "GitHub · kennykankush")

        // Update login identity and reject control characters.
        let deepseekID = store.state.accounts[2].id
        XCTAssertThrowsError(try store.updateAccount(deepseekID, label: "API", credential: "", loginIdentity: .some("bad\nemail")))
        try store.updateAccount(deepseekID, label: "API", credential: "", loginIdentity: .some("kennykankush@gmail.com"), loginMethod: .some("Email"))
        XCTAssertEqual(store.state.accounts[2].loginDisplay, "kennykankush@gmail.com")

        // Reload from disk and verify round-trip persistence.
        let reloaded = try store.repository.load()
        XCTAssertEqual(reloaded.accounts.map(\.loginDisplay), ["hadidotmulia@gmail.com", "X · @ailumidah", "kennykankush@gmail.com"])

        // AgentReport exposes loginAccount and supports filtering by login identity.
        let personalAI = AgentReport.balances(reloaded, provider: "hadidotmulia")
        XCTAssertEqual(personalAI.count, 1)
        XCTAssertEqual(personalAI[0].loginAccount, "hadidotmulia@gmail.com")
        XCTAssertEqual(AgentReport.balances(reloaded, provider: "ailumidah").first?.loginAccount, "X · @ailumidah")
        XCTAssertEqual(AgentReport.balances(reloaded, provider: "kennykankush").count, 1)
    }
}
