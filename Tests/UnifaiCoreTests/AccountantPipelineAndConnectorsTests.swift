import XCTest
@testable import UnifaiCore

@MainActor
final class AccountantPipelineAndConnectorsTests: XCTestCase {
    override func tearDown() { StubProtocol.handler = nil; super.tearDown() }

    private func store() -> AppStore {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return AppStore(repository: StateRepository(directory: root.appendingPathComponent(".build/test-data/\(UUID().uuidString)")), vault: MemoryVault())
    }

    private func day(_ text: String) -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: text)!.addingTimeInterval(12 * 3600)
    }

    // MARK: - Accountant pipeline

    func testPasteMarkdownFencedCSVAndDryRunPreviewMatchesActualImport() throws {
        let store = store()
        try store.addAccount(integrationID: "openrouter", label: "Personal", billingScope: "Personal", mode: .manual,
                             loginIdentity: "kennykankush@gmail.com", loginMethod: "Email")
        let orID = store.state.accounts[0].id
        var detected = PaymentRecord(accountID: orID, description: "OpenRouter credits 10.00 + fee (detected)", kind: .topUp,
                                     money: Money(Decimal(string: "10.80")!, "USD"), paidAt: day("2026-12-02"), reference: "DETECTED-OR-1")
        detected.estimated = true
        try store.savePayment(detected, now: day("2026-12-04"))
        try store.savePayment(.init(accountID: orID, description: "Already logged", kind: .topUp,
                                    money: Money(5, "USD"), paidAt: day("2026-12-01"), reference: "INV-DUP"), now: day("2026-12-04"))

        // Simulated AI agent chat reply with prose + fenced ```csv block.
        let reply = """
        Here are the receipts I found in your inbox:

        ```csv
        date,description,amount,currency,kind,account,account_label,reference
        2026-12-02,OpenRouter credits,10.80,USD,top-up,openrouter,Personal,OR-REAL-1
        2026-12-01,Already logged,5.00,USD,top-up,openrouter,Personal,INV-DUP
        2026-12-03,Grok Premium,30.00,USD,subscription,Grok Bot,Personal,GRK-1
        ```

        Let me know if you want me to check November too!
        """
        let rows = try PaymentImport.parse(reply)
        XCTAssertEqual(rows.count, 3)

        let plan = try store.previewImport(rows, now: day("2026-12-04"))
        // Preview must not mutate live store state.
        XCTAssertEqual(store.state.payments.count, 2)
        XCTAssertEqual(store.state.accounts.count, 1)

        XCTAssertEqual(plan.summary.imported, 2)
        XCTAssertEqual(plan.summary.replaced, 1)
        XCTAssertEqual(plan.summary.duplicates, 1)
        XCTAssertEqual(plan.summary.createdAccounts, ["Grok / SuperGrok & Grok Bot · Personal"])
        XCTAssertEqual(plan.items.count, 3)
        if case .reconcile(_, let prevMoney) = plan.items[0].action {
            XCTAssertEqual(prevMoney, Money(Decimal(string: "10.80")!, "USD"))
        } else { XCTFail("Expected row 0 to reconcile the detected estimate") }
        XCTAssertEqual(plan.items[1].action, .duplicate)
        XCTAssertEqual(plan.items[2].action, .add)
        XCTAssertTrue(plan.items[2].createsWallet)

        // Actual commit matches preview summary identically.
        let committed = try store.importPayments(rows, now: day("2026-12-04"))
        XCTAssertEqual(committed, plan.summary)
        XCTAssertEqual(store.state.payments.count, 3)
        XCTAssertEqual(store.state.payments.filter(\.autoRecorded).count, 0)
    }

    func testBatchConfirmPaymentsReceiptPromptLoginHintsAndMonthlyReviewByLogin() throws {
        let store = store()
        try store.addAccount(integrationID: "claude-subscription", label: "Personal", billingScope: "", mode: .manual,
                             loginIdentity: "hadidotmulia@gmail.com", loginMethod: "Email")
        try store.addAccount(integrationID: "xai", label: "Dev", billingScope: "", mode: .manual,
                             loginIdentity: "kennykankush", loginMethod: "GitHub")
        let claudeID = store.state.accounts[0].id
        let xaiID = store.state.accounts[1].id

        let p1 = PaymentRecord(accountID: claudeID, description: "Claude Max", kind: .subscription, money: Money(300, "USD"), paidAt: day("2026-11-06"), reference: "auto-1", scheduleID: UUID())
        var p2 = PaymentRecord(accountID: xaiID, description: "xAI credits", kind: .topUp, money: Money(10, "USD"), paidAt: day("2026-11-12"), reference: "DETECTED-1")
        p2.estimated = true
        try store.savePayment(p1, now: day("2026-12-04"))
        try store.savePayment(p2, now: day("2026-12-04"))

        // Receipt request includes login identity so mail agents search the right inbox.
        let prompt = store.state.receiptRequest(for: [p1, p2])
        XCTAssertTrue(prompt.contains("login=hadidotmulia@gmail.com"))
        XCTAssertTrue(prompt.contains("login=GitHub · kennykankush"))

        let monthPrompt = store.state.monthReceiptRequest(for: day("2026-11-15"))
        XCTAssertTrue(monthPrompt.contains("November 2026"))
        XCTAssertTrue(monthPrompt.contains("login=hadidotmulia@gmail.com"))

        // Monthly review groups spend by login identity.
        let review = MonthlyReview(state: store.state, month: day("2026-11-15"), rates: nil, now: day("2026-12-04"))
        XCTAssertEqual(review.byLogin.map(\.name), ["hadidotmulia@gmail.com", "GitHub · kennykankush"])
        XCTAssertEqual(review.byLogin.map(\.amount), [Money(300, "USD"), Money(10, "USD")])

        // Batch confirm clears all unconfirmed records in one save.
        try store.confirmPayments([p1.id, p2.id], now: day("2026-12-04"))
        XCTAssertTrue(store.unconfirmedPayments.isEmpty)
    }

    func testSaveSubscriptionWithInitialPaymentIsAtomic() throws {
        let store = store()
        try store.addAccount(integrationID: "gemini-consumer", label: "Personal", billingScope: "", mode: .manual)
        let id = store.state.accounts[0].id
        let schedule = SubscriptionSchedule(accountID: id, name: "Google AI Ultra", price: Money(Decimal(string: "139.99")!, "SGD"),
                                            cadence: .monthly, nextRenewal: day("2027-01-04"), createdAt: day("2026-12-04"))
        let payment = PaymentRecord(accountID: id, description: "Google AI Ultra", kind: .subscription,
                                    money: Money(Decimal(string: "139.99")!, "SGD"), paidAt: day("2026-12-04"), reference: "G-INV-1")
        try store.saveSubscriptionWithPayment(schedule, payment: payment, now: day("2026-12-04"))
        XCTAssertEqual(store.state.subscriptions.count, 1)
        XCTAssertEqual(store.state.payments.count, 1)
        XCTAssertEqual(store.state.payments[0].reference, "G-INV-1")

        // Duplicate reference on a new payment rolls back atomically — neither schedule nor payment added.
        let schedule2 = SubscriptionSchedule(accountID: id, name: "Dup", price: Money(30, "USD"), cadence: .monthly, nextRenewal: day("2027-01-04"), createdAt: day("2026-12-04"))
        let dupPayment = PaymentRecord(accountID: id, description: "Google AI Ultra", kind: .subscription,
                                       money: Money(Decimal(string: "139.99")!, "SGD"), paidAt: day("2026-12-04"), reference: "G-INV-1")
        XCTAssertThrowsError(try store.saveSubscriptionWithPayment(schedule2, payment: dupPayment, now: day("2026-12-04")))
        XCTAssertEqual(store.state.subscriptions.count, 1)
        XCTAssertEqual(store.state.payments.count, 1)
    }

    // MARK: - fal, Stability AI, Fireworks AI, Cursor Team Admin & Kimi top-up detection

    func testFalPrepaidBalanceAndTopUpDetection() async throws {
        let session = StubProtocol.session(); defer { session.invalidateAndCancel() }
        StubProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString, "https://api.fal.ai/v1/account/billing?expand=credits")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Key fal-secret")
            return (200, [:], Data(#"{"username":"my-team","credits":{"current_balance":24.5,"currency":"USD"}}"#.utf8))
        }
        let t1 = day("2026-12-01"), t2 = day("2026-12-04")
        let first = try await BalanceClient(session: session).fetch(integrationID: "fal", credential: "fal-secret", now: t1)
        XCTAssertEqual(first.balances, [Money(Decimal(string: "24.50")!, "USD")])
        XCTAssertEqual(first.providerScope, "fal:my-team")
        XCTAssertEqual(Catalogue.integration("fal")?.status, .ready)
        XCTAssertEqual(Catalogue.integration("fal")?.billing, .prepaid)

        let second = try BalanceClient.decode(integrationID: "fal", data: Data(#"{"username":"my-team","credits":{"current_balance":44.5,"currency":"USD"}}"#.utf8),
                                              source: URL(string: "https://api.fal.ai/v1/account/billing?expand=credits")!, now: t2)
        let acct = ConnectedAccount(integrationID: "fal", label: "Personal", billingScope: "Personal", mode: .live)
        let detected = TopUpWatch.payments(old: first, new: second, account: acct, recorded: [], now: t2)
        XCTAssertEqual(detected.count, 1)
        XCTAssertEqual(detected[0].money, Money(20, "USD"))
        XCTAssertEqual(detected[0].detection?.lowerBound, true)
    }

    func testStabilityCreditsAndReferenceUSD() async throws {
        let session = StubProtocol.session(); defer { session.invalidateAndCancel() }
        StubProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString, "https://api.stability.ai/v1/user/balance")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer stab-key")
            return (200, [:], Data(#"{"credits":250.5}"#.utf8))
        }
        let snapshot = try await BalanceClient(session: session).fetch(integrationID: "stability", credential: "stab-key", now: day("2026-12-04"))
        XCTAssertEqual(snapshot.balances, [Money(Decimal(string: "250.50")!, "CREDITS")])
        XCTAssertEqual(snapshot.details.first?.value, Money(Decimal(string: "2.51")!, "USD"))
        XCTAssertEqual(Catalogue.integration("stability")?.status, .ready)
        XCTAssertEqual(Catalogue.integration("stability")?.billing, .prepaid)
    }

    func testFireworksBillingSummaryDecodesProtoMoneyServicesAndDailyCosts() async throws {
        let session = StubProtocol.session(); defer { session.invalidateAndCancel() }
        let cred = try ScopedToken.encode(scope: "acct-demo", token: "fw-key", integration: "fireworks")
        StubProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.host, "api.fireworks.ai")
            XCTAssertEqual(request.url?.path, "/v1/accounts/acct-demo/billing/summary")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fw-key")
            let body = """
            {
              "lineItems": [
                {
                  "category": "Text Completion",
                  "groupingValue": "accounts/fireworks/models/deepseek-v3",
                  "totalCost": { "currencyCode": "USD", "units": 3, "nanos": 500000000 },
                  "usageBuckets": [
                    { "startTime": "2026-12-01T00:00:00Z", "cost": { "currencyCode": "USD", "units": 1, "nanos": 250000000 } },
                    { "startTime": "2026-12-02T00:00:00Z", "cost": { "currencyCode": "USD", "units": 2, "nanos": 250000000 } }
                  ]
                },
                {
                  "billingCategory": "DEDICATED",
                  "description": "Dedicated GPU",
                  "totalCost": { "units": "10", "nanos": 0 }
                }
              ]
            }
            """
            return (200, [:], Data(body.utf8))
        }
        let snapshot = try await BalanceClient(session: session).fetch(integrationID: "fireworks", credential: cred, now: day("2026-12-04"))
        XCTAssertEqual(snapshot.reportedConsumption, [Money(Decimal(string: "13.50")!, "USD")])
        XCTAssertEqual(snapshot.consumptionPeriod, "This month")
        XCTAssertEqual(snapshot.services?.map(\.name), ["Dedicated GPU", "deepseek-v3"])
        XCTAssertEqual(snapshot.dailyCosts, [DailyCost(day: "2026-12-01", amount: Decimal(string: "1.25")!), DailyCost(day: "2026-12-02", amount: Decimal(string: "2.25")!)])
        XCTAssertEqual(Catalogue.integration("fireworks")?.status, .ready)
        XCTAssertEqual(Catalogue.integration("fireworks")?.billing, .payAsYouGo)
    }

    func testCursorTeamAdminSpendAggregatesWithoutStoringPII() async throws {
        let session = StubProtocol.session(); defer { session.invalidateAndCancel() }
        StubProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, "https://api.cursor.com/teams/spend")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic " + Data("key_team_123:".utf8).base64EncodedString())
            let body = """
            {
              "teamMemberSpend": [
                { "userId": "u1", "name": "Alice", "email": "alice@secret.test", "spendCents": 1250, "overallSpendCents": 3250, "fastPremiumRequests": 120 },
                { "userId": "u2", "name": "Bob", "email": "bob@secret.test", "spendCents": 500, "overallSpendCents": 2500, "fastPremiumRequests": 80 }
              ],
              "subscriptionCycleStart": 1793491200000
            }
            """
            return (200, [:], Data(body.utf8))
        }
        let snapshot = try await BalanceClient(session: session).fetch(integrationID: "cursor", credential: "key_team_123", now: day("2026-12-04"))
        XCTAssertEqual(snapshot.providerUsage?.costs, [Money(Decimal(string: "17.50")!, "USD")])
        XCTAssertEqual(snapshot.providerUsage?.details.first { $0.label == "Overall cycle spend" }?.value, Money(Decimal(string: "57.50")!, "USD"))
        let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(encoded.contains("alice@secret.test"))
        XCTAssertFalse(encoded.contains("Bob"))
        XCTAssertEqual(Catalogue.integration("cursor")?.status, .ready)
    }

    func testKimiCashBalanceTopUpDetection() throws {
        let acct = ConnectedAccount(integrationID: "kimi", label: "API", billingScope: "Personal", mode: .live)
        let t1 = day("2026-12-01"), t2 = day("2026-12-04")
        let old = try BalanceClient.decode(integrationID: "kimi", data: Data(#"{"data":{"available_balance":5.0,"cash_balance":5.0,"voucher_balance":0}}"#.utf8),
                                           source: URL(string: "https://api.moonshot.ai/v1/users/me/balance")!, now: t1)
        let new = try BalanceClient.decode(integrationID: "kimi", data: Data(#"{"data":{"available_balance":15.0,"cash_balance":15.0,"voucher_balance":0}}"#.utf8),
                                           source: URL(string: "https://api.moonshot.ai/v1/users/me/balance")!, now: t2)
        let detected = TopUpWatch.payments(old: old, new: new, account: acct, recorded: [], now: t2)
        XCTAssertEqual(detected.count, 1)
        XCTAssertEqual(detected[0].money, Money(10, "USD"))
        XCTAssertEqual(detected[0].detection?.lowerBound, true)
    }
}
