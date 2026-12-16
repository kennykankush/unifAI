import XCTest
@testable import UnifaiCore

@MainActor
final class AgentProposalTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-12-04T10:00:00Z")!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unifai-proposal-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeStore(in dir: URL) throws -> (AppStore, ConnectedAccount, ConnectedAccount, SubscriptionSchedule) {
        let repo = StateRepository(directory: dir)
        let store = AppStore(repository: repo, vault: MemoryVault())
        let xDev = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "", mode: .manual,
                                        loginIdentity: "ioglogo", loginMethod: "X", billingPlatform: "Prepaid Console")
        let grok = try store.addAccount(integrationID: "grok-subscription", label: "Grok Bot", billingScope: "", mode: .manual,
                                        loginIdentity: "hadidotmulia@gmail.com", loginMethod: "Google")
        let dueSub = SubscriptionSchedule(accountID: grok.id, name: "SuperGrok", price: Money(42, "SGD"),
                                          cadence: .monthly, nextRenewal: now.addingTimeInterval(-2 * 86400), autoRecord: false)
        try store.saveSubscription(dueSub)
        return (store, xDev, grok, dueSub)
    }

    func testOutboxEnqueueDeduplicatesPendingAndHistoryWithStrictPermissions() throws {
        let dir = try makeTempDir()
        let outbox = ProposalOutbox(dataDirectory: dir)
        let p1 = AgentProposal(
            idempotencyKey: "xdev-topup-2026-12-04",
            sourceAgent: "antigravity",
            createdAt: now,
            action: .recordPayment(accountID: nil, description: "Grok API credits", kind: .topUp, money: Money(10, "USD"), paidAt: now, reference: "REF-1")
        )
        let first = try outbox.enqueue(p1)
        XCTAssertFalse(first.deduplicated)
        XCTAssertEqual(outbox.loadPending().count, 1)

        // Verify POSIX permissions are owner-only (0600)
        let files = try FileManager.default.contentsOfDirectory(at: outbox.directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        XCTAssertEqual(files.count, 1)
        let attrs = try FileManager.default.attributesOfItem(atPath: files[0].path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        // Retry with same key (different casing/whitespace) and identical action returns existing pending proposal without duplicating
        let p2 = AgentProposal(
            idempotencyKey: "  XDEV-TOPUP-2026-12-04 ",
            sourceAgent: "antigravity",
            createdAt: now.addingTimeInterval(30),
            action: .recordPayment(accountID: nil, description: "Grok API credits", kind: .topUp, money: Money(10, "USD"), paidAt: now, reference: "REF-1")
        )
        let second = try outbox.enqueue(p2)
        XCTAssertTrue(second.deduplicated)
        XCTAssertEqual(second.proposal.id, first.proposal.id)
        XCTAssertEqual(outbox.loadPending().count, 1)

        // F-009: Reusing the same idempotencyKey with a DIFFERENT action must raise an explicit conflict error
        let conflicting = AgentProposal(
            idempotencyKey: "xdev-topup-2026-12-04",
            sourceAgent: "antigravity",
            createdAt: now.addingTimeInterval(45),
            action: .recordPayment(accountID: nil, description: "Different payload", kind: .topUp, money: Money(25, "USD"), paidAt: now, reference: "REF-2")
        )
        XCTAssertThrowsError(try outbox.enqueue(conflicting))

        // After archiving, retrying the same idempotencyKey with identical action still deduplicates against history
        try outbox.archive(first.proposal, status: .approved, now: now.addingTimeInterval(60))
        XCTAssertEqual(outbox.loadPending().count, 0)
        XCTAssertEqual(outbox.loadHistory().count, 1)

        let third = try outbox.enqueue(p2)
        XCTAssertTrue(third.deduplicated)
        XCTAssertEqual(third.proposal.status, .approved)
        XCTAssertEqual(outbox.loadPending().count, 0)
        XCTAssertThrowsError(try outbox.enqueue(conflicting))
    }

    func testProposalToolsNeverModifyStateJsonAndRejectInvalidPayloads() throws {
        let dir = try makeTempDir()
        let (store, xDev, _, _) = try makeStore(in: dir)
        let stateFile = store.repository.file
        let beforeData = try Data(contentsOf: stateFile)

        // Valid propose_payment succeeds and writes ONLY to proposals/
        let responseData = try AgentProposalTools.call(
            "propose_payment",
            arguments: [
                "idempotency_key": "topup-xdev-10usd",
                "source_agent": "antigravity",
                "account_id": xDev.id.uuidString,
                "description": "Grok API credit top-up",
                "kind": "top_up",
                "amount": 10,
                "currency": "USD",
                "paid_at": "2026-12-04",
                "reference": "XDEV-001",
                "reason": "Top-up requested in chat"
            ],
            state: store.state,
            dataDirectory: dir,
            now: now
        )
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        XCTAssertEqual(parsed["queued"] as? Bool, true)
        XCTAssertEqual(parsed["deduplicated"] as? Bool, false)
        XCTAssertEqual(try Data(contentsOf: stateFile), beforeData)

        // Invalid target UUID is rejected before touching proposals/
        XCTAssertThrowsError(try AgentProposalTools.call(
            "propose_payment",
            arguments: [
                "idempotency_key": "bad-acct",
                "source_agent": "claude-code",
                "account_id": UUID().uuidString,
                "description": "Bad",
                "kind": "top_up",
                "amount": 10,
                "currency": "USD"
            ],
            state: store.state,
            dataDirectory: dir,
            now: now
        ))

        // Negative amount rejected
        XCTAssertThrowsError(try AgentProposalTools.call(
            "propose_payment",
            arguments: [
                "idempotency_key": "bad-amt",
                "source_agent": "codex",
                "description": "Bad",
                "kind": "top_up",
                "amount": -5,
                "currency": "USD"
            ],
            state: store.state,
            dataDirectory: dir,
            now: now
        ))

        // Empty wiring update rejected
        XCTAssertThrowsError(try AgentProposalTools.call(
            "propose_account_wiring",
            arguments: [
                "idempotency_key": "empty-wire",
                "source_agent": "claude-code",
                "account_id": xDev.id.uuidString
            ],
            state: store.state,
            dataDirectory: dir,
            now: now
        ))

        store.reloadProposals()
        XCTAssertEqual(store.pendingProposals.count, 1)
    }

    func testApproveAndRejectLifecycleAcrossAllProposalTypes() throws {
        let dir = try makeTempDir()
        let (store, xDev, grok, dueSub) = try makeStore(in: dir)

        // 1. Propose payment
        _ = try AgentProposalTools.call(
            "propose_payment",
            arguments: [
                "idempotency_key": "pay-1",
                "source_agent": "antigravity",
                "account_id": xDev.id.uuidString,
                "description": "Grok API credit top-up",
                "kind": "top_up",
                "amount": 10,
                "currency": "USD",
                "paid_at": "2026-12-04"
            ],
            state: store.state,
            dataDirectory: dir,
            now: now
        )

        // 2. Propose renewal mark_paid
        _ = try AgentProposalTools.call(
            "propose_renewal_action",
            arguments: [
                "idempotency_key": "renew-1",
                "source_agent": "claude-code",
                "schedule_id": dueSub.id.uuidString,
                "decision": "mark_paid",
                "paid_at": "2026-12-04",
                "reference": "APL-42"
            ],
            state: store.state,
            dataDirectory: dir,
            now: now
        )

        // 3. Propose wiring update (should preserve existing loginIdentity while setting billing rail & tags)
        _ = try AgentProposalTools.call(
            "propose_account_wiring",
            arguments: [
                "idempotency_key": "wire-1",
                "source_agent": "codex",
                "account_id": grok.id.uuidString,
                "billing_platform": "Direct / Stripe",
                "tags": ["AI Brain"]
            ],
            state: store.state,
            dataDirectory: dir,
            now: now
        )

        // 4. Propose creating a new manual wallet with initial plan
        _ = try AgentProposalTools.call(
            "propose_account_wiring",
            arguments: [
                "idempotency_key": "new-wallet-1",
                "source_agent": "claude-code",
                "integration_id": "mcp-service",
                "label": "Refero MCP",
                "login_identity": "hadidotmulia@gmail.com",
                "billing_platform": "Direct / Stripe",
                "tags": ["MCP & Tools"],
                "initial_plan": [
                    "name": "Refero MCP Pro",
                    "amount": 17,
                    "currency": "USD",
                    "cadence": "monthly",
                    "next_renewal": "2026-12-30",
                    "auto_record": false
                ]
            ],
            state: store.state,
            dataDirectory: dir,
            now: now
        )

        // 5. Propose a payment we will REJECT (must leave zero ledger impact)
        _ = try AgentProposalTools.call(
            "propose_payment",
            arguments: [
                "idempotency_key": "reject-me",
                "source_agent": "codex",
                "account_id": xDev.id.uuidString,
                "description": "Bogus duplicate",
                "kind": "top_up",
                "amount": 999,
                "currency": "USD",
                "paid_at": "2026-12-04"
            ],
            state: store.state,
            dataDirectory: dir,
            now: now
        )

        store.reloadProposals()
        XCTAssertEqual(store.pendingProposals.count, 5)

        let rejectTarget = try XCTUnwrap(store.pendingProposals.first { $0.idempotencyKey == "reject-me" })
        try store.rejectProposal(rejectTarget.id, now: now)
        XCTAssertEqual(store.pendingProposals.count, 4)
        XCTAssertFalse(store.state.payments.contains { $0.money.amount == 999 })

        // Approve all remaining 4 valid proposals
        let applied = try store.approveAllValidProposals(now: now, triggerRefresh: false)
        XCTAssertEqual(applied, 4)
        XCTAssertEqual(store.pendingProposals.count, 0)
        XCTAssertEqual(store.proposalHistory.count, 5)

        // Verify mutations landed accurately
        XCTAssertTrue(store.state.payments.contains { $0.accountID == xDev.id && $0.money == Money(10, "USD") && $0.kind == .topUp })
        XCTAssertTrue(store.state.payments.contains { $0.accountID == grok.id && $0.money == Money(42, "SGD") && $0.reference == "APL-42" })
        let updatedSub = try XCTUnwrap(store.state.subscriptions.first { $0.id == dueSub.id })
        XCTAssertGreaterThan(updatedSub.nextRenewal, now)
        let updatedGrok = try XCTUnwrap(store.state.accounts.first { $0.id == grok.id })
        XCTAssertEqual(updatedGrok.loginIdentity, "hadidotmulia@gmail.com") // Preserved!
        XCTAssertEqual(updatedGrok.billingPlatform, "Direct / Stripe")
        XCTAssertEqual(updatedGrok.tags, ["AI Brain"])
        XCTAssertTrue(store.state.accounts.contains { $0.integrationID == "mcp-service" && $0.label == "Refero MCP" })
        XCTAssertTrue(store.state.subscriptions.contains { $0.name == "Refero MCP Pro" && $0.price == Money(17, "USD") })

        // Verify Timeline provenance recorded for all 4 approved proposals
        let provenance = (store.state.events ?? []).filter { $0.id.hasPrefix("agent-proposal-") }
        XCTAssertEqual(provenance.count, 4)
        XCTAssertTrue(provenance.allSatisfy { !$0.important })
    }

    func testNewReadToolsRenewalCheckInsAndAccountGraph() throws {
        let dir = try makeTempDir()
        let (store, _, _, _) = try makeStore(in: dir)

        let checkInData = try AgentTools.call("get_renewal_checkins", arguments: ["urgent_only": true], state: store.state, rates: nil, now: now)
        let checkInJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: checkInData) as? [String: Any])
        XCTAssertEqual(checkInJSON["urgentCount"] as? Int, 1)
        let items = try XCTUnwrap(checkInJSON["items"] as? [[String: Any]])
        XCTAssertEqual(items.first?["name"] as? String, "SuperGrok")
        XCTAssertEqual(items.first?["kind"] as? String, "due_manual")

        let graphData = try AgentTools.call("get_account_graph", arguments: [:], state: store.state, rates: nil, now: now)
        let graphJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: graphData) as? [String: Any])
        XCTAssertEqual(graphJSON["totalAccounts"] as? Int, 2)
        // grok has no billingPlatform yet -> appears in unwiredAccounts
        XCTAssertEqual(graphJSON["unwiredCount"] as? Int, 1)
    }
}
