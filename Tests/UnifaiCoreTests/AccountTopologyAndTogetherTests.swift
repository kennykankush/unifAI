import XCTest
@testable import UnifaiCore

final class AccountTopologyAndTogetherTests: XCTestCase {
    private func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unifai-topology-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testSchema1BackwardCompatibilityForAccountWiringAndTags() throws {
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "integrationID": "claude-subscription",
          "label": "Personal",
          "billingScope": "Claude Max",
          "mode": "live",
          "createdAt": 0
        }
        """
        let decoded = try JSONDecoder().decode(ConnectedAccount.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.billingPlatform)
        XCTAssertNil(decoded.billingIdentity)
        XCTAssertNil(decoded.tags)
        XCTAssertFalse(decoded.hasExplicitTags)
        XCTAssertFalse(decoded.hasSplitIdentity)
        XCTAssertEqual(decoded.effectiveTags, ["AI Brain", "AI Dev Tools"])
    }

    func testSplitIdentityAppleBillingConstellationTopology() {
        var state = PersistentState()
        let claude = ConnectedAccount(
            integrationID: "claude-subscription", label: "Personal", billingScope: "Claude Max", mode: .live,
            loginIdentity: "hadidotmulia@gmail.com", loginMethod: "Google",
            billingPlatform: BillingRail.appleAppStore.rawValue, billingIdentity: "kennykankush@gmail.com",
            tags: [AccountTag.aiBrain.rawValue, AccountTag.aiDevTools.rawValue]
        )
        let grok = ConnectedAccount(
            integrationID: "grok-subscription", label: "Grok Bot", billingScope: "Apple IAP", mode: .manual,
            loginIdentity: "@ailumidah", loginMethod: "X",
            billingPlatform: BillingRail.appleAppStore.rawValue, billingIdentity: "kennykankush@gmail.com",
            tags: [AccountTag.aiBrain.rawValue]
        )
        let openrouter = ConnectedAccount(
            integrationID: "openrouter", label: "Personal", billingScope: "API", mode: .live,
            loginIdentity: "kennykankush@gmail.com", loginMethod: "Email",
            billingPlatform: BillingRail.prepaidConsole.rawValue,
            tags: [AccountTag.modelAPI.rawValue]
        )
        state.accounts = [claude, grok, openrouter]
        state.subscriptions = [
            SubscriptionSchedule(accountID: claude.id, name: "Claude Max", price: Money(300, "SGD"), cadence: .monthly, nextRenewal: .now.addingTimeInterval(86400 * 5)),
            SubscriptionSchedule(accountID: grok.id, name: "SuperGrok", price: Money(40, "SGD"), cadence: .monthly, nextRenewal: .now.addingTimeInterval(86400 * 10)),
        ]
        state.customTags = ["Side Projects"]

        XCTAssertTrue(claude.hasSplitIdentity)
        XCTAssertTrue(grok.hasSplitIdentity)
        XCTAssertFalse(openrouter.hasSplitIdentity)
        XCTAssertEqual(claude.billingDisplay, "Apple App Store · kennykankush@gmail.com")

        let graph = AccountGraph.build(state: state, rates: nil, lens: .byTag)
        XCTAssertEqual(graph.summary.totalAccounts, 3)
        XCTAssertEqual(graph.summary.splitCount, 2)
        XCTAssertEqual(graph.summary.explicitlyTaggedCount, 3)

        // Apple App Store intermediary rail should lead the spine with 2 billed accounts (340 SGD/mo).
        let appleAnchor = graph.spine.first {
            if case .billingRail(let platform, let owner) = $0.kind {
                return platform == "Apple App Store" && owner == "kennykankush@gmail.com"
            }
            return false
        }
        XCTAssertNotNil(appleAnchor)
        XCTAssertEqual(Set(appleAnchor?.linkedWalletIDs ?? []), Set([claude.id, grok.id]))
        XCTAssertEqual(appleAnchor?.primaryChip, "340.00 SGD/mo")

        // Claude should have BOTH a solid billing tether from Apple AND a dashed login tether from hadidotmulia@gmail.com.
        let claudeTethers = graph.tethers.filter { $0.walletID == claude.id }
        XCTAssertTrue(claudeTethers.contains { $0.kind == .billing && $0.anchorID == appleAnchor?.id })
        XCTAssertTrue(claudeTethers.contains { $0.kind == .login && $0.anchorID.contains("hadidotmulia@gmail.com") })

        // Empty custom tag island should appear for drag-and-drop tagging.
        XCTAssertTrue(graph.allIslands.contains { $0.tagKey == "Side Projects" && $0.isCustomEmpty })

        // All 3 lenses build cleanly and retain every account.
        for lens in AccountGraphLens.allCases {
            let built = AccountGraph.build(state: state, rates: nil, lens: lens)
            XCTAssertEqual(Set(built.allWallets.map(\.id)), Set([claude.id, grok.id, openrouter.id]))
        }
    }

    @MainActor
    func testAppStoreTaggingWiringAndDragMoveMutations() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())

        try store.addAccount(integrationID: "claude-subscription", label: "Personal", billingScope: "Claude Max", mode: .manual,
                             loginIdentity: "hadidotmulia@gmail.com", loginMethod: "Google",
                             billingPlatform: "Apple App Store", billingIdentity: "kennykankush@gmail.com",
                             tags: ["AI Brain", "AI Dev Tools"], notes: "Apple IAP")
        let id = try XCTUnwrap(store.state.accounts.first?.id)
        XCTAssertEqual(store.state.accounts[0].billingPlatform, "Apple App Store")
        XCTAssertEqual(store.state.accounts[0].billingIdentity, "kennykankush@gmail.com")
        XCTAssertEqual(store.state.accounts[0].explicitTags, ["AI Brain", "AI Dev Tools"])

        // Drag-and-drop to "MCP & Tools" promotes it to primary island while preserving secondary tags.
        try store.moveAccountToTag(id, targetTag: "MCP & Tools")
        XCTAssertEqual(store.state.accounts[0].explicitTags, ["MCP & Tools", "AI Dev Tools"])

        // Toggle tag removes when present and adds when absent.
        try store.toggleAccountTag(id, tag: "AI Dev Tools")
        XCTAssertEqual(store.state.accounts[0].explicitTags, ["MCP & Tools"])
        try store.toggleAccountTag(id, tag: "AI Brain")
        XCTAssertEqual(store.state.accounts[0].explicitTags, ["MCP & Tools", "AI Brain"])

        // Custom tag lifecycle.
        try store.addCustomTag("Research Lab")
        XCTAssertEqual(store.state.customTags, ["Research Lab"])
        try store.removeCustomTag("Research Lab")
        XCTAssertNil(store.state.customTags)

        // AgentReport exposes wiring and filters by tag / rail.
        let report = AgentReport.balances(store.state, provider: "Apple App Store")
        XCTAssertEqual(report.count, 1)
        XCTAssertEqual(report[0].billingPlatform, "Apple App Store")
        XCTAssertEqual(report[0].billingIdentity, "kennykankush@gmail.com")
        XCTAssertEqual(report[0].splitBilling, true)
        XCTAssertEqual(report[0].tags, ["MCP & Tools", "AI Brain"])
    }

    func testPaymentImportSupportsAppleAndMCPColumns() throws {
        let csv = """
        date,description,amount,currency,kind,account,account_label,reference,billing_platform,billing_identity,tags
        2026-11-06,Claude Max 20x,300.00,SGD,subscription,claude code,Personal,APPLE-001,Apple App Store,kennykankush@gmail.com,AI Brain;AI Dev Tools
        2026-11-10,Refero MCP Pro,17.00,USD,subscription,refero mcp,Refero,MCP-001,Direct / Stripe,kennykankush@gmail.com,MCP & Tools
        """
        let rows = try PaymentImport.parse(csv)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].integrationID, "claude-subscription")
        XCTAssertEqual(rows[0].billingPlatform, "Apple App Store")
        XCTAssertEqual(rows[0].billingIdentity, "kennykankush@gmail.com")
        XCTAssertEqual(rows[0].tags, ["AI Brain", "AI Dev Tools"])
        XCTAssertEqual(rows[1].integrationID, "mcp-service")

        let plan = try PaymentImport.plan(rows, into: PersistentState())
        XCTAssertEqual(plan.summary.imported, 2)
        XCTAssertEqual(plan.nextState.accounts.count, 2)
        let claude = try XCTUnwrap(plan.nextState.accounts.first { $0.integrationID == "claude-subscription" })
        XCTAssertEqual(claude.billingPlatform, "Apple App Store")
        XCTAssertEqual(claude.billingIdentity, "kennykankush@gmail.com")
        XCTAssertEqual(claude.explicitTags, ["AI Brain", "AI Dev Tools"])
    }

    func testTogetherBillingClientDecodesMultiPageUsage() throws {
        let page1 = Data("""
        {
          "object": "list",
          "organization_id": "org_123",
          "billing_period": "2026-12",
          "currency": "USD",
          "data": [
            {
              "date": "2026-12-01",
              "line_items": [
                {"product_name": "Llama-3.3-70B-Instruct", "cost": "4.25", "applied_credit": {"type": "PREPAID"}},
                {"product_name": "DeepSeek-R1", "cost": "1.50", "applied_credit": {"type": "CREDIT"}}
              ]
            }
          ],
          "next_cursor": "cur_2"
        }
        """.utf8)
        let page2 = Data("""
        {
          "object": "list",
          "organization_id": "org_123",
          "billing_period": "2026-12",
          "currency": "USD",
          "data": [
            {
              "date": "2026-12-02",
              "line_items": [
                {"product_name": "Llama-3.3-70B-Instruct", "cost": "2.75", "applied_credit": {"type": "PREPAID"}}
              ]
            }
          ],
          "next_cursor": null
        }
        """.utf8)
        let snapshot = try TogetherBillingClient.decode(pages: [page1, page2])
        XCTAssertEqual(snapshot.reportedConsumption, [Money(Decimal(string: "8.50")!, "USD")])
        XCTAssertEqual(snapshot.consumptionPeriod, "This month")
        XCTAssertEqual(snapshot.providerScope, "together:org_123")
        XCTAssertEqual(snapshot.dailyCosts?.count, 2)
        XCTAssertEqual(snapshot.services?.first?.name, "Llama-3.3-70B-Instruct")
        XCTAssertEqual(snapshot.services?.first?.cost, Money(Decimal(string: "7.00")!, "USD"))
        XCTAssertTrue(snapshot.details.contains { $0.label == "Covered by prepaid" && $0.value == Money(Decimal(string: "7.00")!, "USD") })
        XCTAssertTrue(snapshot.details.contains { $0.label == "Covered by promo credits" && $0.value == Money(Decimal(string: "1.50")!, "USD") })
    }

    func testTogetherBillingClientRejectsNegativeCost() {
        let bad = Data("""
        {"currency":"USD","data":[{"date":"2026-12-01","line_items":[{"product_name":"X","cost":"-1.00"}]}]}
        """.utf8)
        XCTAssertThrowsError(try TogetherBillingClient.decode(bad))
    }

    @MainActor
    func testAddAccountWithPlanAtomicCreationAndValidationRollback() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let now = Date(timeIntervalSince1970: 1_796_328_000)
        let nextMonth = Calendar.current.date(byAdding: .month, value: 1, to: now)!

        // Invalid price must NOT leave an orphaned wallet behind.
        let invalidSetup = InitialSubscriptionSetup(name: "SuperGrok", price: Money(-5, "SGD"), cadence: .monthly, nextRenewal: nextMonth, paidAt: now)
        XCTAssertThrowsError(try store.addAccountWithPlan(
            integrationID: "grok-subscription", label: "Grok Bot", billingScope: "", mode: .manual,
            loginIdentity: "@ailumidah", loginMethod: "X", tags: ["AI Brain"], initialSubscription: invalidSetup, now: now
        ))
        XCTAssertTrue(store.state.accounts.isEmpty)
        XCTAssertTrue(store.state.subscriptions.isEmpty)
        XCTAssertTrue(store.state.payments.isEmpty)

        // Valid 1-step creation links wallet + subscription + today's confirmed payment atomically.
        let validSetup = InitialSubscriptionSetup(name: "SuperGrok", price: Money(42, "SGD"), cadence: .monthly, nextRenewal: nextMonth, paidAt: now, reference: "GROK-001")
        let wallet = try store.addAccountWithPlan(
            integrationID: "grok-subscription", label: "Grok Bot", billingScope: "", mode: .manual,
            loginIdentity: "@ailumidah", loginMethod: "X", tags: ["AI Brain"], initialSubscription: validSetup, now: now
        )
        XCTAssertEqual(store.state.accounts.count, 1)
        XCTAssertEqual(store.state.subscriptions.count, 1)
        XCTAssertEqual(store.state.payments.count, 1)
        XCTAssertEqual(store.state.subscriptions[0].accountID, wallet.id)
        XCTAssertEqual(store.state.subscriptions[0].price, Money(42, "SGD"))
        XCTAssertEqual(store.state.payments[0].accountID, wallet.id)
        XCTAssertEqual(store.state.payments[0].money, Money(42, "SGD"))
        XCTAssertFalse(store.state.payments[0].autoRecorded)

        // Graph displays "42.00 SGD/mo" instead of "Manual" and activeSubscription resolves cleanly.
        XCTAssertEqual(store.state.activeSubscription(for: wallet.id, now: now)?.name, "SuperGrok")
        let graph = AccountGraph.build(state: store.state, rates: nil, lens: .byTag, now: now)
        XCTAssertEqual(graph.allWallets.first?.primaryValueText, "42.00 SGD/mo")
    }

    func testDefaultCurrencyAndSubscriptionWiringAdvisor() {
        var state = PersistentState()
        state.displayCurrency = "SGD"
        XCTAssertEqual(state.defaultCurrency(localeCurrency: "USD"), "SGD")

        let xDev = ConnectedAccount(integrationID: "x-api", label: "Personal", billingScope: "X Dev", mode: .live, loginIdentity: "ioglogo", loginMethod: "X")
        let xaiAPI = ConnectedAccount(integrationID: "xai", label: "Kankush", billingScope: "Kankush", mode: .live)
        let grokBot = ConnectedAccount(integrationID: "grok-subscription", label: "Grok", billingScope: "", mode: .manual, loginIdentity: "@ailumidah", loginMethod: "X")
        let accounts = [xDev, xaiAPI, grokBot]

        // Typing "Grok" strongly prefers Grok consumer subscription over X Developer Console & xAI API.
        let suggested = SubscriptionWiringAdvisor.suggestedAccount(forPlanName: "Grok", in: accounts)
        XCTAssertEqual(suggested?.id, grokBot.id)

        // Linking a subscription to X Developer Console triggers a mismatch guardrail pointing straight to Grok Bot.
        let warning = SubscriptionWiringAdvisor.mismatchWarning(for: xDev, in: accounts)
        XCTAssertNotNil(warning)
        XCTAssertEqual(warning?.suggestedAccount?.id, grokBot.id)
        XCTAssertNil(SubscriptionWiringAdvisor.mismatchWarning(for: grokBot, in: accounts))
    }

    @MainActor
    func testBatchUpdateAccountWiringUpdatesAllWalletsAtomically() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let a1 = try store.addAccount(integrationID: "claude-subscription", label: "Development", billingScope: "", mode: .manual)
        let a2 = try store.addAccount(integrationID: "openrouter", label: "Development", billingScope: "", mode: .manual)
        XCTAssertEqual(store.state.unwiredAccounts.count, 2)

        try store.batchUpdateAccountWiring([
            .init(id: a1.id, loginIdentity: "hadidotmulia@gmail.com", loginMethod: "Google",
                  billingPlatform: "Apple App Store", billingIdentity: "kennykankush@gmail.com", tags: ["AI Brain", "AI Dev Tools"]),
            .init(id: a2.id, loginIdentity: "kennykankush@gmail.com", loginMethod: "Email",
                  billingPlatform: "Prepaid Console", billingIdentity: nil, tags: ["Model API"])
        ])

        XCTAssertTrue(store.state.unwiredAccounts.isEmpty)
        XCTAssertTrue(store.state.accounts[0].hasSplitIdentity)
        XCTAssertEqual(store.state.accounts[0].billingDisplay, "Apple App Store · kennykankush@gmail.com")
        XCTAssertEqual(store.state.accounts[1].loginIdentity, "kennykankush@gmail.com")
    }
}
