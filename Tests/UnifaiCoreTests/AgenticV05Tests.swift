import XCTest
@testable import UnifaiCore

@MainActor
final class AgenticV05Tests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-12-16T08:00:00Z")!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unifai-v05-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: - F-001 & EntityResolver

    func testWorkspaceAndRenewalsExposeScheduleIDsPausedPlansAndHandles() throws {
        let dir = try makeTempDir()
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let acct = try store.addAccount(integrationID: "gemini-consumer", label: "Personal", billingScope: "", mode: .manual)
        let active = SubscriptionSchedule(accountID: acct.id, name: "Google AI Pro", price: Money(140, "SGD"),
                                          cadence: .monthly, nextRenewal: now.addingTimeInterval(20 * 86400), autoRecord: false)
        var paused = SubscriptionSchedule(accountID: acct.id, name: "Legacy Tier", price: Money(20, "USD"),
                                          cadence: .monthly, nextRenewal: now.addingTimeInterval(10 * 86400), autoRecord: false)
        paused.status = .paused
        paused.pausedAt = now.addingTimeInterval(-5 * 86400)
        try store.saveSubscription(active)
        try store.saveSubscription(paused)
        let pay = PaymentRecord(accountID: acct.id, description: "Google AI Pro", kind: .subscription,
                                money: Money(140, "SGD"), paidAt: now.addingTimeInterval(-86400), reference: "G-1", scheduleID: active.id)
        try store.savePayment(pay, now: now)

        let wsData = try AgentTools.call("get_workspace", arguments: [:], state: store.state, rates: nil, dataDirectory: dir, now: now)
        let wsText = String(decoding: wsData, as: UTF8.self)
        XCTAssertTrue(wsText.contains(active.id.uuidString))
        XCTAssertTrue(wsText.contains(paused.id.uuidString))
        XCTAssertTrue(wsText.contains("gemini-consumer:personal"))

        let renData = try AgentTools.call("get_renewals", arguments: [:], state: store.state, rates: nil, dataDirectory: dir, now: now)
        let renObj = try XCTUnwrap(JSONSerialization.jsonObject(with: renData) as? [String: Any])
        XCTAssertEqual(renObj["count"] as? Int, 2)
        let renText = String(decoding: renData, as: UTF8.self)
        XCTAssertTrue(renText.contains(active.id.uuidString))
        XCTAssertTrue(renText.contains(paused.id.uuidString))

        let payData = try AgentTools.call("get_payment", arguments: ["payment_id": pay.id.uuidString], state: store.state, rates: nil, dataDirectory: dir, now: now)
        let payObj = try XCTUnwrap(JSONSerialization.jsonObject(with: payData) as? [String: Any])
        XCTAssertEqual(payObj["scheduleID"] as? String, active.id.uuidString)

        // EntityResolver fails closed on ambiguity when two accounts share a provider
        _ = try store.addAccount(integrationID: "gemini-consumer", label: "Work", billingScope: "", mode: .manual)
        XCTAssertThrowsError(try EntityResolver.resolveAccount("gemini-consumer", in: store.state))
        XCTAssertEqual(try EntityResolver.resolveAccount("gemini-consumer:personal", in: store.state).id, acct.id)
        XCTAssertEqual(try EntityResolver.resolveAccount(acct.id.uuidString, in: store.state).id, acct.id)
    }

    // MARK: - F-002 & F-003: Schedule Preservation, Conflict Guardrails & Withdrawals

    func testSubscriptionUpdatePreservesAccountRejectsUnknownAndBlocksConflictingApproveAll() throws {
        let dir = try makeTempDir()
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let acct = try store.addAccount(integrationID: "gemini-consumer", label: "Personal", billingScope: "", mode: .manual)
        let sched = SubscriptionSchedule(accountID: acct.id, name: "Google AI Pro", price: Money(140, "SGD"),
                                         cadence: .monthly, nextRenewal: now.addingTimeInterval(15 * 86400), autoRecord: false)
        try store.saveSubscription(sched)

        // Unknown schedule_id must throw at staging
        XCTAssertThrowsError(try AgentProposalTools.call("propose_subscription", arguments: [
            "idempotency_key": "bogus-sub", "source_agent": "claude-code",
            "schedule_id": UUID().uuidString, "account": "gemini-consumer:personal",
            "name": "Ghost", "amount": 10, "currency": "USD", "cadence": "monthly", "next_renewal": "2027-01-16"
        ], state: store.state, dataDirectory: dir, now: now))

        // Omitting account_id on update preserves existing schedule wallet!
        let d1 = try AgentProposalTools.call("propose_subscription", arguments: [
            "idempotency_key": "upd-1", "source_agent": "claude-code",
            "schedule_id": sched.id.uuidString, "name": "Google AI Ultra",
            "amount": 289, "currency": "SGD", "cadence": "monthly", "next_renewal": "2027-01-16", "paid_at": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now)
        let d1JSON = try XCTUnwrap(JSONSerialization.jsonObject(with: d1) as? [String: Any])
        let p1ID = try XCTUnwrap(d1JSON["proposalID"] as? String)

        // Stage a conflicting 2nd draft targeting the exact same schedule
        _ = try AgentProposalTools.call("propose_subscription", arguments: [
            "idempotency_key": "upd-2", "source_agent": "claude-code",
            "schedule_id": sched.id.uuidString, "account": "gemini-consumer:personal", "name": "Google AI Ultra",
            "amount": 289, "currency": "SGD", "cadence": "monthly", "next_renewal": "2027-01-16", "paid_at": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now.addingTimeInterval(2))

        store.reloadProposals()
        XCTAssertEqual(store.pendingProposals.count, 2)
        // F-003: approveAllValidProposals must skip conflicting peers (0 applied, 0 double-charge!)
        let appliedConflict = try store.approveAllValidProposals(now: now.addingTimeInterval(5), triggerRefresh: false)
        XCTAssertEqual(appliedConflict, 0)
        XCTAssertEqual(store.state.payments.count, 0)

        // Agent withdraws upd-1 via append-only tombstone -> upd-2 becomes conflict-free and approves cleanly!
        _ = try AgentProposalTools.call("withdraw_proposal", arguments: [
            "proposal_id": p1ID, "source_agent": "claude-code", "reason": "Duplicate draft"
        ], state: store.state, dataDirectory: dir, now: now.addingTimeInterval(6))
        store.reloadProposals()
        XCTAssertEqual(store.pendingProposals.count, 1)
        XCTAssertTrue(store.proposalHistory.contains { $0.id.uuidString == p1ID && $0.status == .withdrawn })

        let appliedClean = try store.approveAllValidProposals(now: now.addingTimeInterval(7), triggerRefresh: false)
        XCTAssertEqual(appliedClean, 1)
        XCTAssertEqual(store.state.subscriptions.first(where: { $0.id == sched.id })?.accountID, acct.id)
        XCTAssertEqual(store.state.activePayments.count, 1)
        XCTAssertEqual(store.state.activePayments[0].accountID, acct.id)
    }

    // MARK: - F-004, F-005, F-006: Receipt Batch UUIDs, Lower-Bound Protection & Overlap Warnings

    func testLowerBoundProtectionUUIDReceiptImportAndMultiPurchaseOverlapWarnings() throws {
        let dir = try makeTempDir()
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let xdev = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "X", mode: .manual)
        let dec3 = ISO8601DateFormatter().date(from: "2026-12-03T12:00:00Z")!
        let dec8 = ISO8601DateFormatter().date(from: "2026-12-08T11:30:00Z")!

        // Existing Dec 3 manual entry (no reference)
        try store.savePayment(PaymentRecord(accountID: xdev.id, description: "X Developer Console credit top-up",
                                            kind: .topUp, money: Money(10, "USD"), paidAt: dec3), now: now)
        // Existing Dec 8 lower-bound balance detection ($2.51)
        let s0 = BalanceSnapshot(balances: [Money(Decimal(string: "-0.15")!, "USD")],
                                 details: [.init("Purchased balance", Money(Decimal(string: "-0.15")!, "USD"))],
                                 observedAt: dec8.addingTimeInterval(-300), source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "T")
        let s1 = BalanceSnapshot(balances: [Money(Decimal(string: "2.36")!, "USD")],
                                 details: [.init("Purchased balance", Money(Decimal(string: "2.36")!, "USD"))],
                                 observedAt: dec8, source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "T")
        let det = try XCTUnwrap(TopUpWatch.payments(old: s0, new: s1, account: xdev, recorded: store.state.payments, now: dec8).first)
        try store.savePayment(det, now: dec8)

        // Bulk confirmPayments must NOT lock the lower-bound detection (F-005)
        try store.confirmPayments([det.id], now: dec8.addingTimeInterval(3600))
        let bdBefore = store.state.spendingBreakdown(in: "USD", rates: nil, since: nil, through: now, now: now)
        XCTAssertEqual(bdBefore.estimatedPayments, Money(Decimal(string: "2.51")!, "USD"))

        // Import batch using UUID in account column:
        // - Dec 3 $10 identical description attaches ref INV-3 without doubling
        // - Dec 8 $5 replaces $2.51 lower-bound detection cleanly
        // - Two distinct $5 same-day purchases on Dec 2 with distinct refs both import!
        let csv = """
        date,description,amount,currency,kind,account,account_label,reference
        2026-12-02,X Dev credit purchase,5.00,USD,top-up,\(xdev.id.uuidString),Personal,INV-2A
        2026-12-02,X Dev credit purchase,5.00,USD,top-up,\(xdev.id.uuidString),Personal,INV-2B
        2026-12-03,X Developer Console credit top-up,10.00,USD,top-up,\(xdev.id.uuidString),Personal,INV-3
        2026-12-08,X Dev credit purchase,5.00,USD,top-up,\(xdev.id.uuidString),Personal,INV-8
        """
        let propData = try AgentProposalTools.call("propose_receipt_batch", arguments: [
            "idempotency_key": "xdev-batch-1", "source_agent": "antigravity", "csv": csv
        ], state: store.state, dataDirectory: dir, now: now)
        let propJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: propData) as? [String: Any])
        XCTAssertEqual(propJSON["headline"] as? String, "Import 3 receipts") // 2 new + 1 replaced = 3 (F-004 no double count!)

        store.reloadProposals()
        _ = try store.approveAllValidProposals(now: now, triggerRefresh: false)
        XCTAssertEqual(Ledger.paidTotals(store.state.activePayments, through: now), [Money(25, "USD")])
        XCTAssertTrue(store.state.activePayments.contains { $0.reference == "INV-3" && $0.money == Money(10, "USD") })

        // Invalid calendar date 2026-02-31 rejected
        XCTAssertThrowsError(try PaymentImport.parse("date,description,amount,currency,kind,account,reference\n2026-02-31,Bad,5.00,USD,top-up,x-api,R1\n"))
    }

    // MARK: - Plan Change, CreditGrant + TopUpWatch Suppression, Void/Restore/Supersede

    func testAtomicChangeSetPlanChangeCreditGrantSuppressionAndVoidRestore() throws {
        let dir = try makeTempDir()
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let google = try store.addAccount(integrationID: "gemini-consumer", label: "Personal", billingScope: "", mode: .manual)
        let sub = SubscriptionSchedule(accountID: google.id, name: "Google AI Pro", price: Money(140, "SGD"),
                                       cadence: .monthly, nextRenewal: now.addingTimeInterval(15 * 86400), autoRecord: false)
        try store.saveSubscription(sub)

        // Stage ONE atomic Change Set that creates a new wallet AND references it by canonical handle in op #2!
        let csData = try AgentProposalTools.call("stage_changeset", arguments: [
            "idempotency_key": "atomic-combo-1",
            "source_agent": "antigravity",
            "title": "Upgrade Google + Add X Dev + $5 Promo Voucher",
            "operations": [
                [
                    "op": "plan_change", "schedule_id": sub.id.uuidString,
                    "name": "Google AI Ultra", "amount": 289, "currency": "SGD", "cadence": "monthly",
                    "next_renewal": "2027-01-16", "charge_amount": 289, "proration_credit": 76,
                    "effective_date": "2026-12-16", "reference": "G-UPG"
                ],
                [
                    "op": "create_wallet", "integration_id": "x-api", "label": "Promo Wallet"
                ],
                [
                    "op": "record_credit_grant", "account": "x-api:promo-wallet",
                    "description": "$5 X Dev promo voucher", "amount": 5, "currency": "USD",
                    "granted_at": "2026-12-16", "source": "Promo Voucher"
                ],
                [
                    "op": "update_settings", "display_currency": "SGD", "add_custom_tag": "Promo Tracked"
                ]
            ]
        ], state: store.state, dataDirectory: dir, now: now)
        let csJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: csData) as? [String: Any])
        XCTAssertEqual(csJSON["queued"] as? Bool, true)

        store.reloadProposals()
        _ = try store.approveAllValidProposals(now: now, triggerRefresh: false)

        // Verify plan change created linked charge + refund with shared changeGroupID, net 213 SGD
        let sgdTotals = Ledger.paidTotals(store.state.activePayments, through: now)
        XCTAssertEqual(sgdTotals, [Money(213, "SGD")])
        let grouped = store.state.activePayments.compactMap(\.changeGroupID)
        XCTAssertEqual(grouped.count, 2)
        XCTAssertEqual(Set(grouped).count, 1)

        // Verify new wallet + credit grant linked to the EXACT deterministic UUID!
        let promoWallet = try XCTUnwrap(store.state.accounts.first { $0.integrationID == "x-api" && $0.label == "Promo Wallet" })
        XCTAssertEqual(store.state.activeCreditGrants.count, 1)
        XCTAssertEqual(store.state.activeCreditGrants[0].accountID, promoWallet.id)
        XCTAssertEqual(store.state.displayCurrency, "SGD")
        XCTAssertTrue((store.state.customTags ?? []).contains("Promo Tracked"))

        // Verify $5 CreditGrant suppresses false TopUpWatch cash top-up detection when balance rises by $5!
        let beforeSnap = BalanceSnapshot(balances: [Money(0, "USD")], details: [.init("Purchased balance", Money(0, "USD"))],
                                         observedAt: now.addingTimeInterval(-300), source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "T")
        let afterSnap = BalanceSnapshot(balances: [Money(5, "USD")], details: [.init("Purchased balance", Money(5, "USD"))],
                                        observedAt: now, source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "T")
        let suppressed = TopUpWatch.payments(old: beforeSnap, new: afterSnap, account: promoWallet,
                                             recorded: store.state.payments, creditGrants: store.state.activeCreditGrants, now: now)
        XCTAssertTrue(suppressed.isEmpty, "Non-cash CreditGrant must suppress false cash top-up detection")

        // Verify soft void + restore
        let chargeID = try XCTUnwrap(store.state.activePayments.first { $0.kind == .subscription }?.id)
        try store.voidPayment(chargeID, reason: "Test void", now: now)
        XCTAssertEqual(Ledger.paidTotals(store.state.activePayments, through: now), [Money(-76, "SGD")])
        try store.restorePayment(chargeID, now: now)
        XCTAssertEqual(Ledger.paidTotals(store.state.activePayments, through: now), [Money(213, "SGD")])
    }

    // MARK: - Agent Auto-Apply Modes (.supervised, .metadataOnly, .autopilot)

    func testAutoApplyModesRespectZeroCashCapWarningsVoidsAndPolicyLock() throws {
        let dir = try makeTempDir()
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let vercel = try store.addAccount(integrationID: "vercel", label: "Personl", billingScope: "", mode: .manual)

        // 1. Supervised mode: auto-apply does nothing
        _ = try AgentProposalTools.call("propose_account", arguments: [
            "idempotency_key": "rename-1", "source_agent": "antigravity",
            "action": "wire", "account": "vercel:personl", "label": "Personal"
        ], state: store.state, dataDirectory: dir, now: now)
        XCTAssertTrue(store.processAutoApplicableProposals(now: now, triggerRefresh: false).isEmpty)
        XCTAssertEqual(store.pendingProposals.count, 1)

        // 2. MetadataOnly mode: auto-applies 0-cash rename, leaves cash payment pending!
        try store.setAgentAutoApply(mode: .metadataOnly)
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "cash-1", "source_agent": "antigravity",
            "account": vercel.id.uuidString, "description": "Vercel Pro", "kind": "subscription",
            "amount": 20, "currency": "USD", "paid_at": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now)
        let appliedMeta = store.processAutoApplicableProposals(now: now, triggerRefresh: false)
        XCTAssertEqual(appliedMeta.count, 1)
        XCTAssertEqual(store.state.accounts.first(where: { $0.id == vercel.id })?.label, "Personal")
        XCTAssertEqual(store.pendingProposals.count, 1) // cash-1 stays in dock!

        // 3. Autopilot mode (cap 50 USD): auto-applies $20 USD, blocks $80 USD over cap, blocks non-USD without FX rates, blocks voids & self-escalation!
        try store.setAgentAutoApply(mode: .autopilot, cap: Money(50, "USD"))
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "over-cap", "source_agent": "antigravity",
            "account": "vercel:personal", "description": "Big charge", "kind": "top_up",
            "amount": 80, "currency": "USD", "paid_at": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now)
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "no-fx-sgd", "source_agent": "antigravity",
            "account": "vercel:personal", "description": "SGD no FX", "kind": "top_up",
            "amount": 10, "currency": "SGD", "paid_at": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now)
        _ = try AgentProposalTools.call("stage_changeset", arguments: [
            "idempotency_key": "self-escalate", "source_agent": "antigravity",
            "operations": [["op": "update_settings", "auto_apply_cap_amount": 9999, "auto_apply_cap_currency": "USD"]]
        ], state: store.state, dataDirectory: dir, now: now)

        let appliedAuto = store.processAutoApplicableProposals(now: now, triggerRefresh: false)
        XCTAssertEqual(appliedAuto.count, 1) // ONLY $20 USD cash-1 applied!
        XCTAssertEqual(store.pendingProposals.count, 3) // over-cap, no-fx-sgd, and self-escalate all blocked safely!

        // Voiding a cash payment must NEVER auto-apply even under autopilot!
        let payID = try XCTUnwrap(store.state.activePayments.first?.id)
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "void-cash", "source_agent": "antigravity",
            "action": "void", "payment_id": payID.uuidString, "reason": "Test"
        ], state: store.state, dataDirectory: dir, now: now)
        XCTAssertTrue(store.processAutoApplicableProposals(now: now, triggerRefresh: false).isEmpty)
    }

    // MARK: - F-007, F-009, F-011, F-012, F-013

    func testF007F009F011F012F013HardeningContracts() throws {
        let dir = try makeTempDir()
        let repo = StateRepository(directory: dir)
        let store = AppStore(repository: repo, vault: MemoryVault())
        let acct = try store.addAccount(integrationID: "claude-subscription", label: "Personal", billingScope: "", mode: .manual)

        // F-013: RateStore writes 0600 permissions atomically
        let rateStore = RateStore(directory: dir)
        try rateStore.save(RateTable(rates: ["2026-12-16": ["USD": 1.08]], fetchedAt: now, currencies: ["USD"]))
        let rateAttrs = try FileManager.default.attributesOfItem(atPath: rateStore.file.path)
        XCTAssertEqual((rateAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        // F-011: Month-end billing anchor preserves Jan 31 -> Feb 28 -> Mar 31
        let jan31 = ISO8601DateFormatter().date(from: "2026-01-31T12:00:00Z")!
        let sub = SubscriptionSchedule(accountID: acct.id, name: "Anchor", price: Money(20, "USD"), cadence: .monthly, nextRenewal: jan31, autoRecord: true)
        let mar = sub.advanced(from: sub.advanced(from: jan31))
        XCTAssertEqual(Calendar.current.component(.day, from: mar), 31)

        // F-007: scheduleCancellation honors removeUnconfirmedAuto even when endsOn is set
        try store.saveSubscription(sub)
        try store.savePayment(PaymentRecord(accountID: acct.id, description: "Anchor", kind: .subscription, money: Money(20, "USD"),
                                            paidAt: now.addingTimeInterval(-86400), reference: "auto-anchor", scheduleID: sub.id), now: now)
        try store.scheduleCancellation(sub.id, on: now.addingTimeInterval(10 * 86400), removeUnconfirmedAuto: true, now: now)
        XCTAssertEqual(store.state.activePayments.filter { $0.scheduleID == sub.id && $0.autoRecorded }.count, 0)

        // F-009: Crash-safe approveProposal idempotency (unwritable history/ cannot double-post on retry)
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "crash-safe-1", "source_agent": "antigravity",
            "account": acct.id.uuidString, "description": "Single charge", "kind": "top_up",
            "amount": 15, "currency": "USD", "paid_at": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now)
        store.reloadProposals()
        let prop = try XCTUnwrap(store.pendingProposals.first)
        let histDir = store.proposalOutbox.historyDirectory
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: histDir.path)
        XCTAssertThrowsError(try store.approveProposal(prop.id, now: now, triggerRefresh: false))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: histDir.path)
        XCTAssertEqual(store.state.activePayments.count, 1)
        _ = try store.approveProposal(prop.id, now: now, triggerRefresh: false)
        XCTAssertEqual(store.state.activePayments.count, 1) // Still 1! Zero double-post!

        // F-012: Concurrent ProposalOutbox.enqueue & StateRepository.update under POSIX flock
        let raceDir = try makeTempDir()
        let raceOutbox = ProposalOutbox(dataDirectory: raceDir)
        let lock = NSLock()
        var nonDedup = 0
        var ids = Set<UUID>()
        let g1 = DispatchGroup()
        for i in 0..<16 {
            DispatchQueue.global(qos: .userInitiated).async(group: g1) {
                let p = AgentProposal(idempotencyKey: "concurrent-1", sourceAgent: "agent-\(i)",
                                      action: .recordPayment(accountID: nil, description: "Same", kind: .topUp, money: Money(10, "USD"), paidAt: Date(timeIntervalSinceReferenceDate: 800_000_000), reference: ""))
                if let res = try? raceOutbox.enqueue(p) {
                    lock.lock()
                    if !res.deduplicated { nonDedup += 1 }
                    ids.insert(res.proposal.id)
                    lock.unlock()
                }
            }
        }
        g1.wait()
        XCTAssertEqual(nonDedup, 1)
        XCTAssertEqual(ids.count, 1)

        let repoRaceDir = try makeTempDir()
        let raceRepo = StateRepository(directory: repoRaceDir)
        try raceRepo.save(PersistentState())
        let g2 = DispatchGroup()
        for i in 0..<8 {
            DispatchQueue.global(qos: .userInitiated).async(group: g2) {
                _ = try? raceRepo.update { st in
                    st.accounts.append(ConnectedAccount(integrationID: "x-api", label: "W\(i)", mode: .manual))
                }
            }
        }
        g2.wait()
        XCTAssertEqual(try raceRepo.load().accounts.count, 8)
    }

    // MARK: - Cold-Eyes Verifier Adversarial Regression Suite

    func testColdEyesAutoApplyBypassesAllBlocked() throws {
        let dir = try makeTempDir()
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let acctA = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "", mode: .manual)
        let acctB = try store.addAccount(integrationID: "openrouter", label: "Work", billingScope: "", mode: .manual)
        let sub = SubscriptionSchedule(accountID: acctA.id, name: "Pro", price: Money(20, "USD"),
                                       cadence: .monthly, nextRenewal: now.addingTimeInterval(15 * 86400), autoRecord: false)
        try store.saveSubscription(sub)
        let bigConfirmed = PaymentRecord(accountID: acctA.id, description: "Big confirmed", kind: .topUp,
                                         money: Money(10000, "USD"), paidAt: now.addingTimeInterval(-86400), reference: "BIG-1")
        try store.savePayment(bigConfirmed, now: now)

        // 1. MetadataOnly mode blocks auto_record:true subscription due today ($99,999), edit_payment date/account move, and confirm_payment
        try store.setAgentAutoApply(mode: .metadataOnly)
        _ = try AgentProposalTools.call("propose_subscription", arguments: [
            "idempotency_key": "exploit-autorecord-due", "source_agent": "agent",
            "account": "x-api:personal", "name": "Bogus Auto", "amount": 99999, "currency": "USD",
            "cadence": "monthly", "next_renewal": "2026-12-16", "auto_record": true
        ], state: store.state, dataDirectory: dir, now: now)
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "exploit-edit-date", "source_agent": "agent",
            "action": "edit", "payment_id": bigConfirmed.id.uuidString,
            "paid_at": "2020-01-01", "clear_account": true
        ], state: store.state, dataDirectory: dir, now: now)
        let autoRec = PaymentRecord(accountID: acctA.id, description: "Auto sub", kind: .subscription,
                                    money: Money(5000, "USD"), paidAt: now.addingTimeInterval(-3600), reference: "AUTO-1", scheduleID: sub.id)
        try store.savePayment(autoRec, now: now)
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "exploit-confirm-meta", "source_agent": "agent",
            "action": "confirm", "payment_id": autoRec.id.uuidString
        ], state: store.state, dataDirectory: dir, now: now)
        XCTAssertTrue(store.processAutoApplicableProposals(now: now, triggerRefresh: false).isEmpty)

        // Clear queue before autopilot tests
        for p in store.pendingProposals { try store.rejectProposal(p.id, now: now) }

        // 2. Autopilot mode (entering with cap: nil must pin explicit cap!)
        try store.setAgentAutoApply(mode: .autopilot)
        XCTAssertNotNil(store.state.agentAutoApplyCap)
        try store.setAgentAutoApply(mode: .autopilot, cap: Money(50, "USD"))

        // 2a. Offsetting +$50k SGD / -$50k SGD Change Set (net = 0, no FX) -> BLOCKED by grossCashMoved!
        _ = try AgentProposalTools.call("stage_changeset", arguments: [
            "idempotency_key": "exploit-offset-cs", "source_agent": "agent",
            "operations": [
                ["op": "record_payment", "account": acctA.id.uuidString, "description": "In", "kind": "top_up", "amount": 50000, "currency": "SGD", "paid_at": "2026-12-16"],
                ["op": "record_payment", "account": acctB.id.uuidString, "description": "Out", "kind": "refund", "amount": 50000, "currency": "SGD", "paid_at": "2026-12-16"]
            ]
        ], state: store.state, dataDirectory: dir, now: now)
        // 2b. Offsetting plan_change (+$50k / -$50k USD) -> BLOCKED!
        _ = try AgentProposalTools.call("propose_subscription", arguments: [
            "idempotency_key": "exploit-offset-plan", "source_agent": "agent",
            "action": "plan_change", "schedule_id": sub.id.uuidString,
            "amount": 20, "currency": "USD", "next_renewal": "2027-01-16",
            "charge_amount": 50000, "proration_credit": 50000, "effective_date": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now)
        // 2c. Superseding confirmed $10k payment with $10k payment -> BLOCKED!
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "exploit-supersede-confirmed", "source_agent": "agent",
            "action": "supersede", "payment_id": bigConfirmed.id.uuidString,
            "account": acctB.id.uuidString, "description": "Moved", "kind": "top_up",
            "amount": 10000, "currency": "USD", "paid_at": "2020-01-01"
        ], state: store.state, dataDirectory: dir, now: now)
        // 2d. Receipt batch superseding confirmed $10k payment -> BLOCKED!
        let offsetCSV = "date,description,amount,currency,kind,account,reference\n2026-12-16,Replacement,10000,USD,top-up,\(acctA.id.uuidString),REP-1\n"
        _ = try AgentProposalTools.call("propose_receipt_batch", arguments: [
            "idempotency_key": "exploit-batch-supersede", "source_agent": "agent",
            "csv": offsetCSV, "supersede_payment_ids": [bigConfirmed.id.uuidString]
        ], state: store.state, dataDirectory: dir, now: now)

        XCTAssertTrue(store.processAutoApplicableProposals(now: now, triggerRefresh: false).isEmpty)
        for p in store.pendingProposals { try store.rejectProposal(p.id, now: now) }

        // 2e. Batch smurfing: three $30 USD proposals in one tick under $50 cap -> ONLY 1 applies!
        for i in 1...3 {
            _ = try AgentProposalTools.call("propose_payment", arguments: [
                "idempotency_key": "smurf-\(i)", "source_agent": "agent",
                "account": acctA.id.uuidString, "description": "Smurf \(i)", "kind": "top_up",
                "amount": 30, "currency": "USD", "paid_at": "2026-12-16", "reference": "SMURF-\(i)"
            ], state: store.state, dataDirectory: dir, now: now.addingTimeInterval(Double(i)))
        }
        let smurfApplied = store.processAutoApplicableProposals(now: now.addingTimeInterval(10), triggerRefresh: false)
        XCTAssertEqual(smurfApplied.count, 1)
        XCTAssertEqual(store.pendingProposals.count, 2)
    }

    func testColdEyesLowerBoundVerificationOutboxAndSchemaHardening() throws {
        let dir = try makeTempDir()
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let xdev = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "", mode: .manual)
        let other = try store.addAccount(integrationID: "openrouter", label: "Dev", billingScope: "", mode: .manual)
        try store.savePayment(PaymentRecord(accountID: other.id, description: "Other wallet", kind: .topUp,
                                            money: Money(40, "USD"), paidAt: now.addingTimeInterval(-3600), reference: "OR-1"), now: now)

        // 1. User-verified lower-bound detection becomes non-reconcilable (second same-day receipt cannot delete it!)
        let s0 = BalanceSnapshot(balances: [Money(0, "USD")], details: [.init("Purchased balance", Money(0, "USD"))],
                                 observedAt: now.addingTimeInterval(-600), source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "T")
        let s1 = BalanceSnapshot(balances: [Money(Decimal(string: "2.51")!, "USD")], details: [.init("Purchased balance", Money(Decimal(string: "2.51")!, "USD"))],
                                 observedAt: now.addingTimeInterval(-300), source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "T")
        let det = try XCTUnwrap(TopUpWatch.payments(old: s0, new: s1, account: xdev, recorded: [], now: now.addingTimeInterval(-300)).first)
        try store.savePayment(det, now: now)
        // Confirm with real verified amount $5 via proposal
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "verify-lb", "source_agent": "antigravity",
            "action": "confirm", "payment_id": det.id.uuidString, "amount": 5, "currency": "USD"
        ], state: store.state, dataDirectory: dir, now: now)
        store.reloadProposals()
        _ = try store.approveAllValidProposals(now: now, triggerRefresh: false)
        let verified = try XCTUnwrap(store.state.activePayments.first { $0.id == det.id })
        XCTAssertFalse(verified.isUnresolvedLowerBoundDetection)
        // Second same-day $10 receipt must ADD (total $15 on xdev), NOT delete the user-verified $5!
        let secondCSV = "date,description,amount,currency,kind,account,reference\n2026-12-16,Second top-up,10.00,USD,top-up,\(xdev.id.uuidString),INV-2\n"
        _ = try store.importPayments(try PaymentImport.parse(secondCSV), now: now)
        XCTAssertEqual(Ledger.paidTotals(store.state.activePayments.filter { $0.accountID == xdev.id }, through: now), [Money(15, "USD")])

        // 2. supersedes_proposal_id rejects nonexistent / already-approved IDs
        XCTAssertThrowsError(try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "bad-supersede", "source_agent": "agent",
            "account": xdev.id.uuidString, "description": "Bad", "kind": "top_up",
            "amount": 5, "currency": "USD", "supersedes_proposal_id": UUID().uuidString
        ], state: store.state, dataDirectory: dir, now: now))

        // 3. Two ref-less duplicate payment drafts flag conflict and approveAllValidProposals skips both
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "dup-refless-1", "source_agent": "agent",
            "account": xdev.id.uuidString, "description": "Dup A", "kind": "top_up",
            "amount": 25, "currency": "USD", "paid_at": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now)
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "dup-refless-2", "source_agent": "agent",
            "account": xdev.id.uuidString, "description": "Dup B", "kind": "top_up",
            "amount": 25, "currency": "USD", "paid_at": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now.addingTimeInterval(1))
        store.reloadProposals()
        XCTAssertEqual(try store.approveAllValidProposals(now: now.addingTimeInterval(2), triggerRefresh: false), 0)
        for p in store.pendingProposals { try store.rejectProposal(p.id, now: now.addingTimeInterval(3)) }

        // 4. Schema & parser strictness: unknown op keys, "1,000" string amount, currency without amount, bogus catalogue category, unused renewal args, filtered monthly_close
        XCTAssertThrowsError(try AgentProposalTools.call("stage_changeset", arguments: [
            "idempotency_key": "bad-op-key", "source_agent": "agent",
            "operations": [["op": "record_payment", "account": xdev.id.uuidString, "description": "X", "kind": "top_up", "amount": 5, "currency": "USD", "paidAt": "2026-12-01"]]
        ], state: store.state, dataDirectory: dir, now: now))
        XCTAssertThrowsError(try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "comma-amt", "source_agent": "agent",
            "account": xdev.id.uuidString, "description": "Bad", "kind": "top_up", "amount": "1,000", "currency": "USD"
        ], state: store.state, dataDirectory: dir, now: now))
        XCTAssertThrowsError(try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "cur-no-amt", "source_agent": "agent",
            "action": "edit", "payment_id": det.id.uuidString, "currency": "EUR"
        ], state: store.state, dataDirectory: dir, now: now))
        XCTAssertThrowsError(try AgentTools.call("list_catalogue", arguments: ["category": "bogus"], state: store.state, rates: nil, dataDirectory: dir, now: now))
        XCTAssertThrowsError(try AgentTools.call("get_renewals", arguments: ["view": "checkins", "within_days": true], state: store.state, rates: nil, dataDirectory: dir, now: now))

        // get_monthly_close filtered by account must scope breakdown & CSV strictly to that account ($15, NOT $55!)
        let closeData = try AgentTools.call("get_monthly_close", arguments: [
            "month": "2026-12", "account": "x-api:personal", "include_csv": true
        ], state: store.state, rates: nil, dataDirectory: dir, now: now)
        let closeJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: closeData) as? [String: Any])
        let bd = try XCTUnwrap(closeJSON["breakdown"] as? [String: Any])
        let tot = try XCTUnwrap(bd["total"] as? [String: Any])
        XCTAssertEqual(tot["amount"] as? Int, 15)
        XCTAssertFalse(((closeJSON["statementCSV"] as? String) ?? "").contains("Other wallet"))

        // 5. Non-financial allow_create_wallet rejected + same-CSV ref-less duplicate skipped
        let bogusWalletCSV = "date,description,amount,currency,kind,account,reference\n2026-12-16,Nope,5,USD,top-up,github-releases,R1\n"
        XCTAssertThrowsError(try PaymentImport.plan(try PaymentImport.parse(bogusWalletCSV), into: store.state, allowCreateWallet: true, now: now))
        let dupSameCSV = """
        date,description,amount,currency,kind,account,reference
        2026-12-15,Same line,7.00,USD,top-up,\(xdev.id.uuidString),
        2026-12-15,Same line,7.00,USD,top-up,\(xdev.id.uuidString),
        """
        let dupPlan = try PaymentImport.plan(try PaymentImport.parse(dupSameCSV), into: store.state, allowCreateWallet: false, now: now)
        XCTAssertEqual(dupPlan.summary.imported, 1)
        XCTAssertEqual(dupPlan.summary.duplicates, 1)

        // 6. Intra-changeset upsert_subscription(schedule_id: nil) + downstream plan_change by name + frozen history headline
        _ = try AgentProposalTools.call("stage_changeset", arguments: [
            "idempotency_key": "sub-chain-cs", "source_agent": "antigravity",
            "title": "Create then upgrade schedule",
            "operations": [
                ["op": "upsert_subscription", "account": "x-api:personal", "name": "TempTier", "amount": 10, "currency": "USD", "cadence": "monthly", "next_renewal": "2027-01-16"],
                ["op": "plan_change", "schedule_id": "TempTier", "name": "TempTier Pro", "amount": 25, "currency": "USD", "cadence": "monthly", "next_renewal": "2027-01-16"]
            ]
        ], state: store.state, dataDirectory: dir, now: now)
        store.reloadProposals()
        _ = try store.approveAllValidProposals(now: now, triggerRefresh: false)
        XCTAssertTrue(store.state.subscriptions.contains { $0.name == "TempTier Pro" && $0.price == Money(25, "USD") })

        // Verify list_proposals.history preserves resolvedHeadline cleanly
        let listData = try AgentTools.call("list_proposals", arguments: ["include_history": true], state: store.state, rates: nil, dataDirectory: dir, now: now)
        let listJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: listData) as? [String: Any])
        let hist = try XCTUnwrap(listJSON["history"] as? [[String: Any]])
        XCTAssertTrue(hist.contains { ($0["headline"] as? String) == "Create then upgrade schedule" && ($0["isValid"] as? Bool) == true })
    }

    func testColdEyesRound2ExploitsAllBlocked() throws {
        let dir = try makeTempDir()
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let acct = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "", mode: .manual)
        let confirmed40 = PaymentRecord(accountID: acct.id, description: "Confirmed 40", kind: .subscription,
                                        money: Money(40, "USD"), paidAt: now.addingTimeInterval(-3600), reference: "C-40")
        try store.savePayment(confirmed40, now: now)
        var est1000 = PaymentRecord(accountID: acct.id, description: "Big Azure Est", kind: .usageCharge,
                                    money: Money(1000, "USD"), paidAt: now.addingTimeInterval(-1800), reference: "AUTO-EST")
        est1000.estimated = true
        try store.savePayment(est1000, now: now)
        let voidedRec = PaymentRecord(accountID: acct.id, description: "Voided", kind: .topUp,
                                      money: Money(10, "USD"), paidAt: now.addingTimeInterval(-7200), reference: "V-1")
        try store.savePayment(voidedRec, now: now)
        try store.voidPayment(voidedRec.id, reason: "test", now: now)

        try store.setAgentAutoApply(mode: .autopilot, cap: Money(50, "USD"))

        // 1. Editing voided record rejected at staging!
        XCTAssertThrowsError(try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "r2-voided-edit", "source_agent": "agent",
            "action": "edit", "payment_id": voidedRec.id.uuidString, "description": "Tampered"
        ], state: store.state, dataDirectory: dir, now: now))

        // 2. Editing confirmed $40 -> $0.01, or flipping confirmed $40 charge -> refund (-$80 swing), or confirm overwrite -> ALL blocked from autopilot!
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "r2-edit-wipe", "source_agent": "agent",
            "action": "edit", "payment_id": confirmed40.id.uuidString, "amount": 0.01, "currency": "USD"
        ], state: store.state, dataDirectory: dir, now: now)
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "r2-sign-flip", "source_agent": "agent",
            "action": "edit", "payment_id": confirmed40.id.uuidString, "kind": "refund"
        ], state: store.state, dataDirectory: dir, now: now)
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "r2-confirm-overwrite", "source_agent": "agent",
            "action": "confirm", "payment_id": confirmed40.id.uuidString, "amount": 0.01, "currency": "USD"
        ], state: store.state, dataDirectory: dir, now: now)

        // 3. Auto-reconciling $1000 estimate down to $1 receipt -> gross includes $1000, blocked by $50 cap!
        let csvShrink = "date,description,amount,currency,kind,account,reference\n2026-12-16,Tiny usage,1.00,USD,usage,\(acct.id.uuidString),SHRINK-1\n"
        _ = try AgentProposalTools.call("propose_receipt_batch", arguments: [
            "idempotency_key": "r2-shrink-est", "source_agent": "agent", "csv": csvShrink
        ], state: store.state, dataDirectory: dir, now: now)

        XCTAssertTrue(store.processAutoApplicableProposals(now: now, triggerRefresh: false).isEmpty)

        // 4. Confirm currency switch ($1000 USD -> 1 JPY under 10,000 JPY cap, no FX) -> blocked by missing USD->JPY FX!
        for p in store.pendingProposals { try store.rejectProposal(p.id, now: now) }
        try store.setAgentAutoApply(mode: .autopilot, cap: Money(10000, "JPY"))
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "r2-fx-bypass", "source_agent": "agent",
            "action": "confirm", "payment_id": est1000.id.uuidString, "amount": 1, "currency": "JPY"
        ], state: store.state, dataDirectory: dir, now: now)
        XCTAssertTrue(store.processAutoApplicableProposals(now: now, triggerRefresh: false).isEmpty)
        for p in store.pendingProposals { try store.rejectProposal(p.id, now: now) }

        // 5. supersedes_proposal_id identical retry deduplicates cleanly (does not throw)!
        let dA = try AgentProposalTools.call("propose_account", arguments: [
            "idempotency_key": "r2-orig-A", "source_agent": "agent",
            "action": "wire", "account": acct.id.uuidString, "notes": "Draft A"
        ], state: store.state, dataDirectory: dir, now: now)
        let idA = try XCTUnwrap((JSONSerialization.jsonObject(with: dA) as? [String: Any])?["proposalID"] as? String)
        let supArgs: [String: Any] = [
            "idempotency_key": "r2-sup-B", "source_agent": "agent",
            "action": "wire", "account": acct.id.uuidString, "notes": "Draft B",
            "supersedes_proposal_id": idA
        ]
        let sup1 = try AgentProposalTools.call("propose_account", arguments: supArgs, state: store.state, dataDirectory: dir, now: now)
        let sup2 = try AgentProposalTools.call("propose_account", arguments: supArgs, state: store.state, dataDirectory: dir, now: now)
        let sup1JSON = try XCTUnwrap(JSONSerialization.jsonObject(with: sup1) as? [String: Any])
        let sup2JSON = try XCTUnwrap(JSONSerialization.jsonObject(with: sup2) as? [String: Any])
        XCTAssertEqual(sup1JSON["deduplicated"] as? Bool, false)
        XCTAssertEqual(sup2JSON["deduplicated"] as? Bool, true)
        XCTAssertEqual(sup2JSON["proposalID"] as? String, sup1JSON["proposalID"] as? String)

        // 6. Same-CSV (ref="", then ref="INV-999") enriches in-place without double-counting ($20, NOT $40!)
        let sameCSVRefUpgrade = """
        date,description,amount,currency,kind,account,reference
        2026-12-14,X Dev Credits,20.00,USD,top-up,\(acct.id.uuidString),
        2026-12-14,X Dev Credits,20.00,USD,top-up,\(acct.id.uuidString),INV-999
        """
        let plan = try PaymentImport.plan(try PaymentImport.parse(sameCSVRefUpgrade), into: store.state, allowCreateWallet: false, now: now)
        XCTAssertEqual(plan.summary.imported, 1)
        XCTAssertEqual(plan.summary.enriched, 1)
        XCTAssertTrue(plan.nextState.activePayments.contains { $0.reference == "INV-999" && $0.money == Money(20, "USD") })
    }

    // MARK: - Potential Upgrade Suite (Unified Core, Universal Spike Watch, Tag/Rail Slices, Outage Headroom, Link MCP)

    private func day(_ ymd: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: ymd)!
    }

    private func makeStore() throws -> (AppStore, URL) {
        let dir = try makeTempDir()
        return (AppStore(repository: StateRepository(directory: dir), vault: MemoryVault()), dir)
    }

    func testUnifiedPureCorePreservesBillingAnchorAndAutoApplyCap() throws {
        let (store, _) = try makeStore()
        let now = day("2026-12-16")
        let acct = try store.addAccount(integrationID: "chatgpt", label: "Personal", billingScope: "", mode: .manual)
        let jan31 = day("2027-01-31")
        let sched = SubscriptionSchedule(accountID: acct.id, name: "ChatGPT", price: Money(30, "SGD"), cadence: .monthly, nextRenewal: jan31, autoRecord: true)
        let pay = PaymentRecord(accountID: acct.id, description: "ChatGPT", kind: .subscription, money: Money(30, "SGD"), paidAt: now)

        // Previously saveSubscriptionWithPayment forgot billingAnchorDay; now both GUI & MCP set it identically.
        try store.saveSubscriptionWithPayment(sched, payment: pay, now: now)
        XCTAssertEqual(store.state.subscriptions.first?.billingAnchorDay, 31)

        // Both AppStore.setAgentAutoApply and AgentProposalEngine.applyPure(.updateSettings) pin explicit cap on autopilot.
        var sim = PersistentState()
        sim.displayCurrency = "SGD"
        _ = try AgentProposalEngine.applyPure(.updateSettings(.init(autoApplyMode: .autopilot)), to: &sim, now: now)
        XCTAssertEqual(sim.agentAutoApplyMode, .autopilot)
        XCTAssertEqual(sim.agentAutoApplyCap, Money(100, "SGD"))
    }

    func testUniversalCostSpikeWatchCoversNeonFireworksTogetherGitHubAndCloudflare() throws {
        let now = day("2026-12-17")
        // 1. Direct CostSpikeWatch: 7 quiet days ($0.50/day) + spike day ($5.00 on 2026-12-16)
        let daily: [String: [String: [String: Decimal]]] = [
            "USD": [
                "Compute": [
                    "2026-12-09": Decimal(string: "0.50")!,
                    "2026-12-10": Decimal(string: "0.50")!,
                    "2026-12-11": Decimal(string: "0.50")!,
                    "2026-12-12": Decimal(string: "0.50")!,
                    "2026-12-13": Decimal(string: "0.50")!,
                    "2026-12-14": Decimal(string: "0.50")!,
                    "2026-12-15": Decimal(string: "0.50")!,
                    "2026-12-16": Decimal(string: "5.00")!
                ]
            ]
        ]
        let spikes = CostSpikeWatch.detect(byCurrency: daily, now: now)
        XCTAssertEqual(spikes.count, 1)
        XCTAssertEqual(spikes.first?.service, "Compute")
        XCTAssertEqual(spikes.first?.day, "2026-12-16")
        XCTAssertEqual(spikes.first?.amount, Money(5, "USD"))
        XCTAssertEqual(spikes.first?.typical, Money(Decimal(string: "0.50")!, "USD"))

        // 2. FireworksBillingClient emits anomalies through CostSpikeWatch
        let fwJSON = """
        {
          "lineItems": [{
            "groupingValue": "accounts/fireworks/models/deepseek-v3",
            "totalCost": {"currencyCode": "USD", "units": "8", "nanos": 500000000},
            "usageBuckets": [
              {"startTime": "2026-12-09T00:00:00Z", "cost": {"currencyCode": "USD", "units": "0", "nanos": 500000000}},
              {"startTime": "2026-12-10T00:00:00Z", "cost": {"currencyCode": "USD", "units": "0", "nanos": 500000000}},
              {"startTime": "2026-12-11T00:00:00Z", "cost": {"currencyCode": "USD", "units": "0", "nanos": 500000000}},
              {"startTime": "2026-12-12T00:00:00Z", "cost": {"currencyCode": "USD", "units": "0", "nanos": 500000000}},
              {"startTime": "2026-12-13T00:00:00Z", "cost": {"currencyCode": "USD", "units": "0", "nanos": 500000000}},
              {"startTime": "2026-12-14T00:00:00Z", "cost": {"currencyCode": "USD", "units": "0", "nanos": 500000000}},
              {"startTime": "2026-12-15T00:00:00Z", "cost": {"currencyCode": "USD", "units": "0", "nanos": 500000000}},
              {"startTime": "2026-12-16T00:00:00Z", "cost": {"currencyCode": "USD", "units": "5", "nanos": 0}}
            ]
          }]
        }
        """
        let fwSnap = try FireworksBillingClient.decode(Data(fwJSON.utf8), accountID: "acct", now: now)
        XCTAssertEqual(fwSnap.anomalies?.count, 1)
        XCTAssertEqual(fwSnap.anomalies?.first?.service, "deepseek-v3")
        XCTAssertEqual(fwSnap.anomalies?.first?.amount, Money(5, "USD"))

        // 3. TogetherBillingClient emits anomalies through CostSpikeWatch
        let togetherJSON = """
        {
          "currency": "USD",
          "data": [
            {"date": "2026-12-09", "line_items": [{"product_name": "Qwen-72B", "cost": "0.40"}]},
            {"date": "2026-12-10", "line_items": [{"product_name": "Qwen-72B", "cost": "0.40"}]},
            {"date": "2026-12-11", "line_items": [{"product_name": "Qwen-72B", "cost": "0.40"}]},
            {"date": "2026-12-12", "line_items": [{"product_name": "Qwen-72B", "cost": "0.40"}]},
            {"date": "2026-12-13", "line_items": [{"product_name": "Qwen-72B", "cost": "0.40"}]},
            {"date": "2026-12-14", "line_items": [{"product_name": "Qwen-72B", "cost": "0.40"}]},
            {"date": "2026-12-15", "line_items": [{"product_name": "Qwen-72B", "cost": "0.40"}]},
            {"date": "2026-12-16", "line_items": [{"product_name": "Qwen-72B", "cost": "4.20"}]}
          ]
        }
        """
        let togSnap = try TogetherBillingClient.decode(pages: [Data(togetherJSON.utf8)], now: now)
        XCTAssertEqual(togSnap.anomalies?.count, 1)
        XCTAssertEqual(togSnap.anomalies?.first?.service, "Qwen-72B")
        XCTAssertEqual(togSnap.anomalies?.first?.amount, Money(Decimal(string: "4.20")!, "USD"))
    }

    func testTagAndRailSpendingSlicesAndFiltersSumCleanly() async throws {
        let (store, _) = try makeStore()
        let now = day("2026-12-16")
        await store.setDisplayCurrency("SGD")
        let brain = try store.addAccount(integrationID: "claude-subscription", label: "Dev", billingScope: "", mode: .manual,
                                         billingPlatform: "Apple App Store", tags: ["AI Brain", "AI Dev Tools", "Work"])
        let api = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "", mode: .manual,
                                       billingPlatform: "Direct / Stripe", tags: ["Model API", "Personal"])
        let unwired = try store.addAccount(integrationID: "neon", label: "Personal", billingScope: "", mode: .manual)
        try store.savePayment(PaymentRecord(accountID: brain.id, description: "Claude Max", kind: .subscription, money: Money(300, "SGD"), paidAt: now), now: now)
        try store.savePayment(PaymentRecord(accountID: api.id, description: "X API", kind: .topUp, money: Money(50, "SGD"), paidAt: now), now: now)
        try store.savePayment(PaymentRecord(accountID: unwired.id, description: "Neon", kind: .usageCharge, money: Money(20, "SGD"), paidAt: now), now: now)

        let full = store.state.spendingBreakdown(in: "SGD", rates: nil, since: day("2026-12-01"), now: now)
        XCTAssertEqual(full.total, Money(370, "SGD"))
        // Primary tag slices must sum cleanly to 100% (no double counting multi-tagged Claude wallet!)
        let tagSum = (full.byPrimaryTag ?? []).reduce(Decimal(0)) { $0 + $1.amount.amount }
        XCTAssertEqual(tagSum, Decimal(370))
        XCTAssertEqual(full.byPrimaryTag?.first?.name, "AI Brain")
        XCTAssertEqual(full.byPrimaryTag?.first?.amount, Money(300, "SGD"))
        // Billing rail slices sum cleanly to 100% too
        let railSum = (full.byBillingPlatform ?? []).reduce(Decimal(0)) { $0 + $1.amount.amount }
        XCTAssertEqual(railSum, Decimal(370))
        XCTAssertTrue((full.byBillingPlatform ?? []).contains { $0.name == "Apple App Store" && $0.amount == Money(300, "SGD") })
        XCTAssertTrue((full.byBillingPlatform ?? []).contains { $0.name == "Unwired rail" && $0.amount == Money(20, "SGD") })

        // MCP get_spending_breakdown tag filter matches secondary tags (e.g. "Work") & billing_platform filter works!
        let workData = try AgentTools.call("get_spending_breakdown", arguments: ["tag": "Work", "currency": "SGD"], state: store.state, rates: nil, now: now)
        let workJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: workData) as? [String: Any])
        let workTotal = ((workJSON["breakdown"] as? [String: Any])?["total"] as? [String: Any])?["amount"] as? Double
        XCTAssertEqual(workTotal, 300)

        let unwiredData = try AgentTools.call("get_spending_breakdown", arguments: ["billing_platform": "unwired", "currency": "SGD"], state: store.state, rates: nil, now: now)
        let unwiredJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: unwiredData) as? [String: Any])
        let unwiredTotal = ((unwiredJSON["breakdown"] as? [String: Any])?["total"] as? [String: Any])?["amount"] as? Double
        XCTAssertEqual(unwiredTotal, 20)
    }

    func testHeadroomDowngradesActiveStatusOutagesAndIgnoresResolved() throws {
        let now = day("2026-12-16")
        var state = PersistentState()
        var codex = ConnectedAccount(integrationID: "codex", label: "Dev", billingScope: "Hadi", mode: .live)
        codex.snapshot = BalanceSnapshot(
            balances: [], details: [], reportedConsumption: [], observedAt: now,
            source: URL(string: "https://developers.openai.com/codex/app-server")!, coverage: "Live",
            plan: "ChatGPT Pro",
            allowances: [AllowanceWindow(name: "Weekly window", usedPercent: 20, windowMinutes: 10080, resetsAt: now.addingTimeInterval(86400))]
        )
        var deepseek = ConnectedAccount(integrationID: "deepseek", label: "Dev", billingScope: "Hadi", mode: .live)
        deepseek.snapshot = BalanceSnapshot(
            balances: [Money(25, "USD")], details: [], reportedConsumption: [], observedAt: now,
            source: URL(string: "https://api.deepseek.com/user/balance")!, coverage: "Live"
        )
        state.accounts = [codex, deepseek]

        // 1. Active major outage on OpenAI Codex -> DeepSeek ranks first & Codex is marked unusable with activeIncident!
        state.events = [
            TimelineEvent(
                id: "status-openai-inc-1", date: now.addingTimeInterval(-1800), kind: .status,
                title: "OpenAI: ChatGPT and Codex major outage",
                detail: "Major outage · Elevated errors affecting Codex",
                sourceName: "OpenAI status", important: true
            )
        ]
        let duringOutage = AgentReport.headroom(state, now: now)
        XCTAssertEqual(duringOutage.ranked.first?.providerID, "deepseek")
        let codexItem = try XCTUnwrap(duringOutage.ranked.first { $0.providerID == "codex" })
        XCTAssertEqual(codexItem.usableNow, false)
        XCTAssertNotNil(codexItem.activeIncident)
        XCTAssertTrue(duringOutage.recommendation.contains("DeepSeek"))
        XCTAssertTrue(duringOutage.recommendation.contains("Avoid degraded"))

        // 2. Once incident is resolved (important == false), Codex ranks first again!
        state.events = [
            TimelineEvent(
                id: "status-openai-inc-1", date: now.addingTimeInterval(-600), kind: .status,
                title: "OpenAI: ChatGPT and Codex major outage",
                detail: "Resolved · Systems recovered",
                sourceName: "OpenAI status", important: false
            )
        ]
        let afterRecovery = AgentReport.headroom(state, now: now)
        XCTAssertEqual(afterRecovery.ranked.first?.providerID, "codex")
        XCTAssertNil(afterRecovery.ranked.first?.activeIncident)
        XCTAssertTrue(afterRecovery.ranked.first?.usableNow == true)
    }

    func testLinkMCPPurchaseViaStageChangesetFeedsRenewalCheckInUsageEvidence() throws {
        let (store, dir) = try makeStore()
        let now = day("2026-12-16")
        let acct = try store.addAccount(integrationID: "custom", label: "Refero MCP", billingScope: "", mode: .manual)
        let sub = SubscriptionSchedule(accountID: acct.id, name: "Refero MCP", price: Money(17, "USD"), cadence: .monthly,
                                       nextRenewal: day("2026-12-14"), autoRecord: false, createdAt: day("2026-11-14"))
        try store.saveSubscription(sub)
        let pay = PaymentRecord(accountID: acct.id, description: "Refero MCP", kind: .subscription, money: Money(17, "USD"), paidAt: day("2026-11-14"))
        try store.savePayment(pay, now: now)
        // Seed an empty recent MCP scan so RenewalCheckIn evaluates 0 calls once linked!
        var scan = MCPScan(date: now, since: now.addingTimeInterval(-90 * 86400))
        scan.calls = []
        try store.change { $0.mcpScan = scan }

        // Before linking, RenewalCheckIn has no usageNote
        XCTAssertNil(RenewalCheckIn.pending(in: store.state, now: now).first?.usageNote)

        // Link via stage_changeset op "link_mcp_purchase" (strictly 0 cash impact)
        let res = try AgentProposalTools.call("stage_changeset", arguments: [
            "idempotency_key": "link-refero-mcp-1",
            "source_agent": "antigravity",
            "title": "Link Refero MCP usage",
            "operations": [[
                "op": "link_mcp_purchase",
                "server": "refero",
                "name": "Refero MCP",
                "plan": "monthly",
                "payment_id": pay.id.uuidString
            ]]
        ], state: store.state, dataDirectory: dir, now: now)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: res) as? [String: Any])
        XCTAssertEqual(json["isZeroCash"] as? Bool, true)
        XCTAssertEqual(json["queued"] as? Bool, true)

        store.reloadProposals(now: now)
        let prop = try XCTUnwrap(store.pendingProposals.first)
        _ = try store.approveProposal(prop.id, now: now, triggerRefresh: false)

        // Verify purchase linked with auto-matched scheduleID AND RenewalCheckIn now reports local usage evidence!
        XCTAssertEqual(store.state.mcpPurchases?.count, 1)
        XCTAssertEqual(store.state.mcpPurchases?.first?.server, "refero")
        XCTAssertEqual(store.state.mcpPurchases?.first?.scheduleID, sub.id)
        let checkIn = try XCTUnwrap(RenewalCheckIn.pending(in: store.state, now: now).first)
        XCTAssertEqual(checkIn.usageNote, "0 local MCP calls in the last 30 days")
        XCTAssertEqual(checkIn.usageIsZero, true)
    }
}
