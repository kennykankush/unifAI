import Foundation
import UnifaiCore

// Gauntlet Seeded Stateful Fuzzer + Independent Shadow Oracle for Unifai v0.10.0
// Strictly isolated in a disposable temp directory; verifies cleanup on exit.

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
    mutating func int(_ upper: Int) -> Int { Int(next() % UInt64(max(1, upper))) }
    mutating func bool(_ pct: Int = 50) -> Bool { int(100) < pct }
}

func makeTempDir(_ label: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unifai-gauntlet-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func runMCP(_ binary: URL, dataDir: URL, requests: [[String: Any]]) throws -> [[String: Any]] {
    let proc = Process()
    proc.executableURL = binary
    proc.arguments = ["--data-directory", dataDir.path]
    let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
    proc.standardInput = inPipe
    proc.standardOutput = outPipe
    proc.standardError = errPipe
    try proc.run()
    let lines = try requests.map { obj -> String in
        let d = try JSONSerialization.data(withJSONObject: obj)
        return String(decoding: d, as: UTF8.self) + "\n"
    }.joined()
    inPipe.fileHandleForWriting.write(Data(lines.utf8))
    inPipe.fileHandleForWriting.closeFile()
    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    if !errData.isEmpty {
        throw ValidationError.message("MCP stderr: \(String(decoding: errData, as: UTF8.self))")
    }
    return String(decoding: outData, as: UTF8.self)
        .split(separator: "\n")
        .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
}

@MainActor
func main() async throws {
    let seed: UInt64 = 20261216
    var rng = SplitMix64(seed: seed)
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let mcpBin = root.appendingPathComponent(".build/debug/unifai-mcp")
    let baseNow = ISO8601DateFormatter().date(from: "2026-12-16T08:00:00Z")!

    print("=== PHASE 2: SURFACE RUN (REAL unifai-mcp + AppStore JOURNEY) ===")
    var surfaceTempPath = ""
    do {
        let dir = try makeTempDir("surface")
        surfaceTempPath = dir.path
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let rates = RateTable(rates: [
            "2026-12-01": ["USD": 1.08, "SGD": 1.40],
            "2026-12-08": ["USD": 1.08, "SGD": 1.40],
            "2026-12-15": ["USD": 1.08, "SGD": 1.40],
            "2026-12-16": ["USD": 1.08, "SGD": 1.40]
        ], fetchedAt: baseNow, currencies: ["USD", "SGD"])
        try RateStore(directory: dir).save(rates)
        await store.setDisplayCurrency("SGD")

        // Seed realistic starting wallets
        let google = try store.addAccount(integrationID: "gemini-consumer", label: "Personal", billingScope: "", mode: .manual, loginIdentity: "user@example.invalid", loginMethod: "Google")
        let xdev = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "X", mode: .manual, loginIdentity: "@dev", loginMethod: "X")
        let vercel = try store.addAccount(integrationID: "vercel", label: "Personl", billingScope: "", mode: .manual)
        let googleSub = SubscriptionSchedule(accountID: google.id, name: "Google AI Pro", price: Money(140, "SGD"), cadence: .monthly,
                                             nextRenewal: ISO8601DateFormatter().date(from: "2027-01-03T12:00:00Z")!, autoRecord: false)
        try store.saveSubscription(googleSub)
        let dec3 = ISO8601DateFormatter().date(from: "2026-12-03T12:00:00Z")!
        let dec8 = ISO8601DateFormatter().date(from: "2026-12-08T11:30:00Z")!
        try store.savePayment(PaymentRecord(accountID: xdev.id, description: "X Developer Console credit top-up", kind: .topUp, money: Money(10, "USD"), paidAt: dec3), now: baseNow)
        let oldSnap = BalanceSnapshot(balances: [Money(Decimal(string: "-0.15")!, "USD")],
                                      details: [.init("Purchased balance", Money(Decimal(string: "-0.15")!, "USD"))],
                                      observedAt: dec8.addingTimeInterval(-3600),
                                      source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "Gauntlet")
        let newSnap = BalanceSnapshot(balances: [Money(Decimal(string: "2.36")!, "USD")],
                                      details: [.init("Purchased balance", Money(Decimal(string: "2.36")!, "USD"))],
                                      observedAt: dec8,
                                      source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "Gauntlet")
        let est = TopUpWatch.payments(old: oldSnap, new: newSnap, account: xdev, recorded: store.state.payments, now: dec8)[0]
        try store.savePayment(est, now: dec8)
        try store.recordEvents([TimelineEvent(id: "topup-\(est.id)", date: dec8, kind: .recorded, title: "X Developer Console: top-up detected", detail: "Recorded 2.51 USD as an Estimate.", sourceName: "Unifai", accountID: xdev.id, important: true)])

        // Step 1: Agent calls real unifai-mcp v0.5.0 to orient in 1 turn
        let s1 = try runMCP(mcpBin, dataDir: dir, requests: [
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "get_workspace", "arguments": [:]]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "get_renewals", "arguments": [:]]]
        ])
        let wsJSON = (s1[0]["result"] as! [String: Any])["structuredContent"] as! [String: Any]
        let renewalsJSON = (s1[1]["result"] as! [String: Any])["structuredContent"] as! [String: Any]
        let hasScheduleIDInWorkspace = String(describing: wsJSON["subscriptions"] ?? "").contains(googleSub.id.uuidString)
        let hasScheduleIDInRenewals = String(describing: renewalsJSON).contains(googleSub.id.uuidString)
        let ledgerHash = (wsJSON["ledgerStateHash"] as? String) ?? ""
        print("Step 1 Orient via real unifai-mcp v0.5.0: hash=\(ledgerHash), scheduleID_workspace=\(hasScheduleIDInWorkspace), scheduleID_renewals=\(hasScheduleIDInRenewals)")
        precondition(hasScheduleIDInWorkspace && hasScheduleIDInRenewals && !ledgerHash.isEmpty, "Step 1 failed")

        // Step 2: Agent fixes typo "Personl" -> "Personal" via canonical handle (0 UI clicks)
        let s2 = try runMCP(mcpBin, dataDir: dir, requests: [
            ["jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": ["name": "propose_account", "arguments": [
                "idempotency_key": "fix-vercel-typo", "source_agent": "antigravity",
                "action": "wire", "account": "vercel:personl", "label": "Personal",
                "base_ledger_hash": ledgerHash
            ]]]
        ])
        let s2Res = s2[0]["result"] as! [String: Any]
        store.reloadProposals()
        _ = try store.approveAllValidProposals(now: baseNow, triggerRefresh: false)
        let renamedOK = store.state.accounts.first { $0.id == vercel.id }?.label == "Personal"
        print("Step 2 Rename typo via canonical handle + Approve: isError=\(s2Res["isError"] ?? "nil"), renamedOK=\(renamedOK)")
        precondition((s2Res["isError"] as? Bool) == false && renamedOK, "Step 2 failed")

        // Step 3: User runs Monthly Review Confirm All (must NOT lock lower-bound $2.51 detection!)
        try store.confirmPayments([est.id], now: dec8.addingTimeInterval(3600))

        // Step 4: Agent imports receipts using UUID in account column — replaces $2.51 AND dedups/attaches ref to Dec 3 $10!
        let csvUUID = """
        date,description,amount,currency,kind,account,account_label,reference
        2026-12-03,X Developer Console credit top-up,10.00,USD,top-up,\(xdev.id.uuidString),Personal,INV-3
        2026-12-08,X Dev receipt,5.00,USD,top-up,\(xdev.id.uuidString),Personal,INV-8
        """
        let s4 = try runMCP(mcpBin, dataDir: dir, requests: [
            ["jsonrpc": "2.0", "id": 20, "method": "tools/call", "params": ["name": "propose_receipt_batch", "arguments": [
                "idempotency_key": "batch-uuid-all", "source_agent": "antigravity", "csv": csvUUID
            ]]]
        ])
        let s4Res = s4[0]["result"] as! [String: Any]
        let uuidErr = s4Res["isError"] as! Bool
        let slugSC = s4Res["structuredContent"] as! [String: Any]
        store.reloadProposals()
        _ = try store.approveAllValidProposals(now: baseNow, triggerRefresh: false)
        let xdevPaid = Ledger.paidTotals(store.state.activePayments.filter { $0.accountID == xdev.id }, through: baseNow)
        print("Step 4 Receipt batch via UUID: uuidRejected=\(uuidErr), headline=\(slugSC["headline"] ?? ""), xdevPaidAfter=\(xdevPaid.map(\.plainText)) (oracle expected 15.00 USD)")
        precondition(!uuidErr && xdevPaid == [Money(15, "USD")], "Step 4 failed: got \(xdevPaid)")

        // Step 5: Agent queues bad draft, withdraws it cleanly, then stages ONE atomic Change Set (plan_change + $5 non-cash voucher)!
        let s5a = try runMCP(mcpBin, dataDir: dir, requests: [
            ["jsonrpc": "2.0", "id": 30, "method": "tools/call", "params": ["name": "propose_subscription", "arguments": [
                "idempotency_key": "upg-draft-bad", "source_agent": "antigravity",
                "schedule_id": googleSub.id.uuidString,
                "name": "Google AI Ultra", "amount": 289, "currency": "SGD", "cadence": "monthly",
                "next_renewal": "2027-01-16", "paid_at": "2026-12-16"
            ]]]
        ])
        let badID = ((s5a[0]["result"] as! [String: Any])["structuredContent"] as! [String: Any])["proposalID"] as! String
        let s5b = try runMCP(mcpBin, dataDir: dir, requests: [
            ["jsonrpc": "2.0", "id": 31, "method": "tools/call", "params": ["name": "withdraw_proposal", "arguments": [
                "proposal_id": badID, "source_agent": "antigravity", "reason": "Replacing with atomic plan_change Change Set"
            ]]],
            ["jsonrpc": "2.0", "id": 32, "method": "tools/call", "params": ["name": "stage_changeset", "arguments": [
                "idempotency_key": "upg-changeset-atomic", "source_agent": "antigravity",
                "title": "Upgrade Google AI Ultra + $5 X Dev voucher",
                "operations": [
                    [
                        "op": "plan_change", "schedule_id": googleSub.id.uuidString,
                        "name": "Google AI Ultra", "amount": 289, "currency": "SGD", "cadence": "monthly",
                        "next_renewal": "2027-01-16", "charge_amount": 289, "proration_credit": 76,
                        "effective_date": "2026-12-16", "reference": "GOOGLE-UPG-1"
                    ],
                    [
                        "op": "record_credit_grant", "account": "x-api:personal",
                        "description": "$5 X Dev promo voucher", "amount": 5, "currency": "USD",
                        "granted_at": "2026-12-08", "source": "Promo Voucher"
                    ]
                ]
            ]]]
        ])
        _ = s5b
        store.reloadProposals()
        let applied5 = try store.approveAllValidProposals(now: baseNow, triggerRefresh: false)
        let sgdTotals = Ledger.paidTotals(store.state.activePayments, through: baseNow).first { $0.currency == "SGD" }?.amount ?? 0
        let usdTotals = Ledger.paidTotals(store.state.activePayments, through: baseNow).first { $0.currency == "USD" }?.amount ?? 0
        let grantTotals = Ledger.creditGrantTotals(store.state.activeCreditGrants, through: baseNow)
        let unassignedCount = store.state.activePayments.filter { $0.accountID == nil }.count
        print("Step 5 Withdraw + Atomic ChangeSet: applied=\(applied5), netSGD=\(sgdTotals) (expected 213), netUSD=\(usdTotals) (expected 15), grants=\(grantTotals.map(\.plainText)) (expected [5.00 USD]), unassigned=\(unassignedCount)")
        precondition(applied5 == 1 && sgdTotals == 213 && usdTotals == 15 && grantTotals == [Money(5, "USD")] && unassignedCount == 0, "Step 5 failed")
    }
    print("Surface temp cleaned: \(!FileManager.default.fileExists(atPath: surfaceTempPath))")

    // =========================================================================
    // PHASE 3 — DEEP SWEEP STATION 1: Proposal Outbox & Approval State Machine
    // 250 seeded operations verified against an independent shadow oracle
    // =========================================================================
    print("\n=== DEEP SWEEP 1: PROPOSAL OUTBOX & APPROVAL (250 seeded ops, seed=\(seed)) ===")
    var s1DetachedWallets = 0
    var s1SilentKeyPayloadMismatch = 0
    var s1ConflictDoublePost = 0
    var s1GhostScheduleCreated = 0
    var s1ValidOpsReconciled = 0
    var s1TotalOps = 0
    var s1FirstDetachTrace = ""
    var s1FirstMismatchTrace = ""

    do {
        let dir = try makeTempDir("deep1")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        var acctIDs: [UUID] = []
        let providers = ["x-api", "openrouter", "deepseek", "gemini-consumer", "grok-subscription", "claude-subscription"]
        for (idx, pid) in providers.enumerated() {
            let a = try store.addAccount(integrationID: pid, label: "Acct\(idx)", billingScope: "", mode: .manual)
            acctIDs.append(a.id)
        }
        var schedOwner: [UUID: UUID] = [:]
        var schedIDs: [UUID] = []
        for i in 0..<4 {
            let owner = acctIDs[i]
            let s = SubscriptionSchedule(accountID: owner, name: "Plan\(i)", price: Money(Decimal(20 + i * 10), "USD"),
                                         cadence: .monthly, nextRenewal: baseNow.addingTimeInterval(Double(10 + i * 5) * 86400), autoRecord: false)
            try store.saveSubscription(s)
            schedOwner[s.id] = owner
            schedIDs.append(s.id)
        }

        // Shadow oracle tracks: expected payload per idempotency_key, expected payments count
        var keyToAmount: [String: Decimal] = [:]
        var shadowPayCount = 0

        for step in 0..<250 {
            s1TotalOps += 1
            let opType = rng.int(5)
            let t = baseNow.addingTimeInterval(Double(step))
            switch opType {
            case 0: // propose_payment (sometimes reusing an existing key with DIFFERENT amount!)
                let reuseKey = !keyToAmount.isEmpty && rng.bool(25)
                let key = reuseKey ? Array(keyToAmount.keys)[rng.int(keyToAmount.count)] : "pay-\(step)"
                let amt = Decimal(rng.int(100) + 1)
                let acct = acctIDs[rng.int(acctIDs.count)]
                do {
                    let data = try AgentProposalTools.call("propose_payment", arguments: [
                        "idempotency_key": key, "source_agent": ["claude-code", "codex", "antigravity"][rng.int(3)],
                        "account_id": acct.uuidString, "description": "Charge \(step)", "kind": "top_up",
                        "amount": NSDecimalNumber(decimal: amt).intValue, "currency": "USD", "paid_at": "2026-12-15"
                    ], state: store.state, dataDirectory: dir, now: t)
                    let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                    let dedup = (obj["deduplicated"] as? Bool) ?? false
                    if let prevAmt = keyToAmount[key], prevAmt != amt, dedup {
                        s1SilentKeyPayloadMismatch += 1
                        if s1FirstMismatchTrace.isEmpty { s1FirstMismatchTrace = "step=\(step) key=\(key) orig=\(prevAmt) new=\(amt) returned deduplicated=true" }
                    } else if !dedup {
                        keyToAmount[key] = amt
                        store.reloadProposals()
                        if let p = store.pendingProposals.first(where: { $0.idempotencyKey == key }) {
                            try store.approveProposal(p.id, now: t, triggerRefresh: false)
                            shadowPayCount += 1
                            if store.state.payments.count == shadowPayCount { s1ValidOpsReconciled += 1 }
                        }
                    } else {
                        s1ValidOpsReconciled += 1
                    }
                } catch {
                    // Conflict rejection on reused idempotency_key with different payload is REQUIRED (F-009)!
                    if keyToAmount[key] != nil { s1ValidOpsReconciled += 1 }
                    else { throw error }
                }

            case 1: // propose_subscription update omitting account_id 50% of time
                let sid = schedIDs[rng.int(schedIDs.count)]
                let omitAcct = rng.bool(50)
                var args: [String: Any] = [
                    "idempotency_key": "sub-\(step)", "source_agent": "claude-code",
                    "schedule_id": sid.uuidString, "name": "PlanUpd \(step)",
                    "amount": rng.int(100) + 10, "currency": "USD", "cadence": "monthly", "next_renewal": "2027-01-20"
                ]
                if !omitAcct { args["account_id"] = schedOwner[sid]!.uuidString }
                _ = try AgentProposalTools.call("propose_subscription", arguments: args, state: store.state, dataDirectory: dir, now: t)
                store.reloadProposals()
                if let p = store.pendingProposals.first(where: { $0.idempotencyKey == "sub-\(step)" }) {
                    try store.approveProposal(p.id, now: t, triggerRefresh: false)
                    let actualOwner = store.state.subscriptions.first { $0.id == sid }?.accountID
                    if actualOwner != schedOwner[sid] {
                        s1DetachedWallets += 1
                        if s1FirstDetachTrace.isEmpty { s1FirstDetachTrace = "step=\(step) sid=\(sid.uuidString.prefix(8)) omitAcct=\(omitAcct) owner became nil" }
                        // Re-attach for continued fuzzing
                        var fix = store.state.subscriptions.first { $0.id == sid }!
                        fix.accountID = schedOwner[sid]
                        try store.saveSubscription(fix)
                    } else {
                        s1ValidOpsReconciled += 1
                    }
                }

            case 2: // Queue 2 conflicting drafts for same schedule with paid_at, then approveAllValidProposals
                let sid = schedIDs[rng.int(schedIDs.count)]
                let beforeCount = store.state.payments.count
                for d in 0..<2 {
                    _ = try AgentProposalTools.call("propose_subscription", arguments: [
                        "idempotency_key": "conflict-\(step)-\(d)", "source_agent": "codex",
                        "schedule_id": sid.uuidString, "account_id": schedOwner[sid]!.uuidString,
                        "name": "PlanC \(step)", "amount": 50, "currency": "USD", "cadence": "monthly",
                        "next_renewal": "2027-01-20", "paid_at": "2026-12-15"
                    ], state: store.state, dataDirectory: dir, now: t.addingTimeInterval(Double(d)))
                }
                store.reloadProposals()
                _ = try store.approveAllValidProposals(now: t.addingTimeInterval(2), triggerRefresh: false)
                let delta = store.state.payments.count - beforeCount
                shadowPayCount += delta
                if delta > 1 { s1ConflictDoublePost += 1 }
                else { s1ValidOpsReconciled += 1 }
                // Clean up skipped conflicting drafts so subsequent ops don't inherit old pending conflicts
                for leftover in store.pendingProposals where leftover.idempotencyKey.hasPrefix("conflict-\(step)-") {
                    try store.rejectProposal(leftover.id, now: t.addingTimeInterval(3))
                }

            case 3: // Unknown schedule_id passed to propose_subscription
                let bogus = UUID()
                let beforeSubs = store.state.subscriptions.count
                _ = try? AgentProposalTools.call("propose_subscription", arguments: [
                    "idempotency_key": "ghost-\(step)", "source_agent": "antigravity",
                    "schedule_id": bogus.uuidString, "account_id": acctIDs[0].uuidString,
                    "name": "Ghost \(step)", "amount": 15, "currency": "USD", "cadence": "monthly", "next_renewal": "2027-01-20"
                ], state: store.state, dataDirectory: dir, now: t)
                store.reloadProposals()
                if let p = store.pendingProposals.first(where: { $0.idempotencyKey == "ghost-\(step)" }) {
                    try store.approveProposal(p.id, now: t, triggerRefresh: false)
                    if store.state.subscriptions.count > beforeSubs {
                        s1GhostScheduleCreated += 1
                        try store.removeSubscription(bogus)
                    }
                } else {
                    s1ValidOpsReconciled += 1
                }

            default: // Reject proposal must have zero state impact
                let beforeState = store.state
                _ = try AgentProposalTools.call("propose_payment", arguments: [
                    "idempotency_key": "rej-\(step)", "source_agent": "claude-code",
                    "account_id": acctIDs[0].uuidString, "description": "Reject \(step)", "kind": "top_up",
                    "amount": 77, "currency": "USD", "paid_at": "2026-12-15"
                ], state: store.state, dataDirectory: dir, now: t)
                store.reloadProposals()
                if let p = store.pendingProposals.first(where: { $0.idempotencyKey == "rej-\(step)" }) {
                    try store.rejectProposal(p.id, now: t)
                }
                if store.state == beforeState { s1ValidOpsReconciled += 1 }
            }
        }
        print("Station 1 Summary: totalOps=\(s1TotalOps) cleanReconciled=\(s1ValidOpsReconciled) detachedWallets=\(s1DetachedWallets) silentKeyMismatch=\(s1SilentKeyPayloadMismatch) conflictDoublePost=\(s1ConflictDoublePost) ghostSchedules=\(s1GhostScheduleCreated)")
        precondition(s1DetachedWallets == 0 && s1SilentKeyPayloadMismatch == 0 && s1ConflictDoublePost == 0 && s1GhostScheduleCreated == 0 && s1ValidOpsReconciled == s1TotalOps, "Station 1 FAILED")
    }

    // =========================================================================
    // PHASE 3 — DEEP SWEEP STATION 2: Receipt Import & Reconciliation Engine
    // 200 seeded scenarios verified against conservation oracle
    // =========================================================================
    print("\n=== DEEP SWEEP 2: RECEIPT IMPORT & RECONCILIATION (200 seeded runs, seed=\(seed)) ===")
    var s2HeadlineDoubleCount = 0
    var s2ConfirmedLowerBoundMissed = 0
    var s2RefShortCircuitDup = 0
    var s2DescMismatchDup = 0
    var s2CrossAccountAdvance = 0
    var s2CleanMatches = 0

    for trial in 0..<200 {
        let dir = try makeTempDir("deep2-\(trial)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let acctA = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "", mode: .manual)
        let acctB = try store.addAccount(integrationID: "openrouter", label: "Dev", billingScope: "", mode: .manual)
        let dayOffset = rng.int(10) + 1
        let payDate = ISO8601DateFormatter().date(from: String(format: "2026-12-%02dT12:00:00Z", dayOffset))!
        let dayStr = String(format: "2026-12-%02d", dayOffset)
        let realAmt = Decimal(rng.int(40) + 5)

        let mode = trial % 5
        switch mode {
        case 0: // Unconfirmed lower-bound estimate replaced by real receipt -> check headline count!
            let s0 = BalanceSnapshot(balances: [Money(0, "USD")], details: [.init("Purchased balance", Money(0, "USD"))], observedAt: payDate.addingTimeInterval(-300), source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "G")
            let s1 = BalanceSnapshot(balances: [Money(Decimal(string: "2.50")!, "USD")], details: [.init("Purchased balance", Money(Decimal(string: "2.50")!, "USD"))], observedAt: payDate, source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "G")
            let est = TopUpWatch.payments(old: s0, new: s1, account: acctA, recorded: [], now: payDate)[0]
            try store.savePayment(est, now: baseNow)
            let csv = "date,description,amount,currency,kind,account,account_label,reference\n\(dayStr),X Dev receipt,\(realAmt),USD,top-up,x-api,Personal,INV-\(trial)\n"
            let eval = AgentProposalGuardrails.evaluate(AgentProposal(idempotencyKey: "r-\(trial)", sourceAgent: "g", action: .importReceiptBatch(csv: csv)), against: store.state, now: baseNow)
            if eval.headline != "Import 1 receipt" { s2HeadlineDoubleCount += 1 }
            let rows = try PaymentImport.parse(csv)
            _ = try store.importPayments(rows, now: baseNow)
            let tot = Ledger.paidTotals(store.state.payments, through: baseNow).first?.amount ?? 0
            if tot == realAmt { s2CleanMatches += 1 }

        case 1: // Confirmed lower-bound estimate + real same-day receipt -> conservation oracle expects realAmt, NOT realAmt + est!
            let s0 = BalanceSnapshot(balances: [Money(0, "USD")], details: [.init("Purchased balance", Money(0, "USD"))], observedAt: payDate.addingTimeInterval(-300), source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "G")
            let s1 = BalanceSnapshot(balances: [Money(Decimal(string: "2.51")!, "USD")], details: [.init("Purchased balance", Money(Decimal(string: "2.51")!, "USD"))], observedAt: payDate, source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "G")
            let est = TopUpWatch.payments(old: s0, new: s1, account: acctA, recorded: [], now: payDate)[0]
            try store.savePayment(est, now: baseNow)
            try store.confirmPayments([est.id], now: baseNow)
            let csv = "date,description,amount,currency,kind,account,account_label,reference\n\(dayStr),X Dev receipt,\(realAmt),USD,top-up,x-api,Personal,INV-\(trial)\n"
            let rows = try PaymentImport.parse(csv)
            _ = try store.importPayments(rows, now: baseNow)
            let tot = Ledger.paidTotals(store.state.payments, through: baseNow).first?.amount ?? 0
            if tot != realAmt { s2ConfirmedLowerBoundMissed += 1 } else { s2CleanMatches += 1 }

        case 2: // Existing manual confirmed payment (no ref) + CSV same day/amount WITH ref
            try store.savePayment(PaymentRecord(accountID: acctA.id, description: "X Dev top-up", kind: .topUp, money: Money(realAmt, "USD"), paidAt: payDate, reference: ""), now: baseNow)
            let csv = "date,description,amount,currency,kind,account,account_label,reference\n\(dayStr),X Dev top-up,\(realAmt),USD,top-up,x-api,Personal,INV-NEW-\(trial)\n"
            let rows = try PaymentImport.parse(csv)
            _ = try store.importPayments(rows, now: baseNow)
            let tot = Ledger.paidTotals(store.state.payments, through: baseNow).first?.amount ?? 0
            if tot != realAmt { s2RefShortCircuitDup += 1 } else { s2CleanMatches += 1 }

        case 3: // Existing manual confirmed payment (no ref) + CSV same day/amount/no ref DIFFERENT description -> MUST emit overlapWarning (preserving multi-purchase same-day reality while surfacing exact existingPaymentID!)
            try store.savePayment(PaymentRecord(accountID: acctA.id, description: "X Dev manual top-up", kind: .topUp, money: Money(realAmt, "USD"), paidAt: payDate, reference: ""), now: baseNow)
            let csv = "date,description,amount,currency,kind,account,account_label,reference\n\(dayStr),X Developer payment (VISA),\(realAmt),USD,top-up,x-api,Personal,\n"
            let rows = try PaymentImport.parse(csv)
            let plan = try PaymentImport.plan(rows, into: store.state, now: baseNow)
            if plan.summary.overlapWarnings.count != 1 { s2DescMismatchDup += 1 } else { s2CleanMatches += 1 }

        default: // Cross-account schedule advancement during unrelated CSV import
            let dueDate = ISO8601DateFormatter().date(from: "2026-12-15T00:00:00Z")!
            let schedA = SubscriptionSchedule(accountID: acctA.id, name: "PlanA", price: Money(100, "SGD"), cadence: .monthly, nextRenewal: dueDate, autoRecord: false)
            try store.saveSubscription(schedA)
            try store.savePayment(PaymentRecord(accountID: acctA.id, description: "Unrelated sub", kind: .subscription, money: Money(5, "USD"), paidAt: ISO8601DateFormatter().date(from: "2026-12-14T12:00:00Z")!), now: baseNow)
            // Reset schedA back to dueDate to isolate importPayments effect
            var resetS = store.state.subscriptions.first { $0.id == schedA.id }!
            resetS.nextRenewal = dueDate
            try store.saveSubscription(resetS)
            // Import CSV strictly for acctB
            let csv = "date,description,amount,currency,kind,account,account_label,reference\n2026-12-14,OpenRouter top-up,\(realAmt),USD,top-up,openrouter,Dev,OR-\(trial)\n"
            let rows = try PaymentImport.parse(csv)
            _ = try store.importPayments(rows, now: baseNow)
            if store.state.subscriptions.first(where: { $0.id == schedA.id })!.nextRenewal > dueDate {
                s2CrossAccountAdvance += 1
            } else {
                s2CleanMatches += 1
            }
        }
    }
    print("Station 2 Summary (200 trials): cleanMatches=\(s2CleanMatches)/200 headlineDoubleCount=\(s2HeadlineDoubleCount)/40 confirmedLowerBoundMissed=\(s2ConfirmedLowerBoundMissed)/40 refShortCircuitDup=\(s2RefShortCircuitDup)/40 overlapWarningMissed=\(s2DescMismatchDup)/40 crossAccountAdvance=\(s2CrossAccountAdvance)/40")
    precondition(s2CleanMatches == 200 && s2HeadlineDoubleCount == 0 && s2ConfirmedLowerBoundMissed == 0 && s2RefShortCircuitDup == 0 && s2DescMismatchDup == 0 && s2CrossAccountAdvance == 0, "Station 2 FAILED")

    // =========================================================================
    // PHASE 3 — DEEP SWEEP STATION 3: Financial Arithmetic Parity (150 seeded ledgers)
    // Independent Oracle: Re-derive from raw payments + ECB rates
    // =========================================================================
    print("\n=== DEEP SWEEP 3: ARITHMETIC PARITY (150 seeded multi-currency ledgers, seed=\(seed)) ===")
    let rateTable = RateTable(rates: [
        "2026-11-01": ["USD": 1.09, "SGD": 1.42, "JPY": 165.0],
        "2026-12-01": ["USD": 1.08, "SGD": 1.40, "JPY": 162.0],
        "2026-12-15": ["USD": 1.07, "SGD": 1.39, "JPY": 160.0],
    ], fetchedAt: baseNow, currencies: ["USD", "SGD", "JPY"])

    var s3Reconciled = 0
    var s3BreakdownMismatch = 0
    var s3ReviewStatementMismatch = 0
    var s3FutureSpendMismatch = 0
    var s3MonthEndDrift = 0

    for trial in 0..<150 {
        var state = PersistentState()
        let display = ["USD", "SGD", "EUR"][rng.int(3)]
        state.displayCurrency = display
        let a1 = ConnectedAccount(integrationID: "x-api", label: "A1", mode: .manual)
        var a2 = ConnectedAccount(integrationID: "neon", label: "A2", mode: .live)
        if rng.bool(50) {
            a2.snapshot = BalanceSnapshot(balances: [], reportedConsumption: [Money(Decimal(rng.int(50) + 1), "USD")],
                                          observedAt: baseNow.addingTimeInterval(-600),
                                          source: URL(string: "https://neon.tech")!, coverage: "MTD", consumptionPeriod: "This month")
        }
        state.accounts = [a1, a2]

        let currencies = ["USD", "SGD", "EUR", "JPY"]
        let count = rng.int(12) + 1
        for i in 0..<count {
            let cur = currencies[rng.int(currencies.count)]
            let amt = Decimal(rng.int(20000) + 100) / 100
            let kind: PaymentKind = [.subscription, .topUp, .usageCharge, .refund][rng.int(4)]
            let day = rng.int(15) + 1
            let month = rng.bool(70) ? 12 : 11
            let d = ISO8601DateFormatter().date(from: String(format: "2026-%02d-%02dT10:00:00Z", month, day))!
            var p = PaymentRecord(accountID: rng.bool(80) ? a1.id : nil, description: "P\(i)", kind: kind, money: Money(amt, cur), paidAt: d)
            if rng.bool(20) { p.estimated = true }
            if rng.bool(15) { p.voidedAt = baseNow; p.voidReason = "Seeded void" }
            state.payments.append(p)
        }
        // Also seed non-cash promo credit grants (MUST never distort cash totals!)
        if rng.bool(50) {
            state.creditGrants = [CreditGrant(accountID: a1.id, description: "Seeded Voucher", money: Money(5, "USD"), grantedAt: baseNow.addingTimeInterval(-86400), source: "Promo")]
        }

        // Independent shadow re-derivation for SpendingBreakdown (all time, includeAccruing: true)
        let bd = state.spendingBreakdown(in: display, rates: rateTable, since: nil, through: baseNow, includeAccruing: true, now: baseNow)
        var shadowConfirmed: Decimal = 0
        var shadowEstimated: Decimal = 0
        var shadowAuto: Decimal = 0
        var shadowAccruing: Decimal = 0
        for p in state.payments where !p.isVoided && p.paidAt <= baseNow {
            let signed = Money(p.kind == .refund ? -p.money.amount : p.money.amount, p.money.currency)
            let conv = (signed.currency == display ? signed : rateTable.convert(signed, to: display, on: p.paidAt))!
            if p.estimated == true { shadowEstimated += conv.amount }
            else if p.scheduleID != nil { shadowAuto += conv.amount }
            else { shadowConfirmed += conv.amount }
        }
        if let snap = a2.snapshot {
            for c in snap.reportedConsumption where c.amount > 0 {
                let conv = (c.currency == display ? c : rateTable.convert(c, to: display, on: baseNow))!
                shadowAccruing += conv.amount
            }
        }
        let shadowTotal = shadowConfirmed + shadowEstimated + shadowAuto + shadowAccruing
        let byAcctSum = bd.byAccount.reduce(Decimal(0)) { $0 + $1.amount.amount }
        if bd.total.amount == shadowTotal && bd.confirmedPayments.amount == shadowConfirmed
            && bd.estimatedPayments.amount == shadowEstimated && bd.automaticPayments.amount == shadowAuto
            && bd.accruingUsage.amount == shadowAccruing && byAcctSum == shadowTotal {
            s3Reconciled += 1
        } else {
            s3BreakdownMismatch += 1
        }

        // Cross-check MonthlyReview vs MonthlyStatement for November 2026 (closed month)
        let nov = ISO8601DateFormatter().date(from: "2026-11-15T12:00:00Z")!
        let rev = MonthlyReview(state: state, month: nov, rates: rateTable, now: baseNow)
        let stmt = MonthlyStatement(state: state, month: nov, rates: rateTable, now: baseNow)
        if rev.breakdown.total != stmt.breakdown.total || rev.originalTotals != stmt.originalTotals {
            s3ReviewStatementMismatch += 1
        }

        // Check clock-skew future payment consistency in AgentReport.spending
        if trial < 20 {
            var skewed = state
            skewed.payments.append(PaymentRecord(accountID: a1.id, description: "ClockSkew", kind: .topUp, money: Money(99, "USD"), paidAt: baseNow.addingTimeInterval(86400 * 2)))
            let sp = AgentReport.spending(skewed, since: nil, limit: 200, rates: rateTable)
            let listHasFuture = sp.payments.contains { $0.description == "ClockSkew" }
            let rawSumUSD = skewed.payments.filter { $0.paidAt <= Date.now && $0.money.currency == "USD" }.reduce(Decimal(0)) { $0 + ($1.kind == .refund ? -$1.money.amount : $1.money.amount) }
            let repUSD = sp.paidTotals.first { $0.currency == "USD" }.flatMap { Decimal(string: $0.amount) } ?? 0
            if listHasFuture && repUSD == rawSumUSD { s3FutureSpendMismatch += 1 }
        }

        // Check month-end drift for Jan 31 -> Feb -> Mar
        if trial == 0 {
            let jan31 = ISO8601DateFormatter().date(from: "2026-01-31T12:00:00Z")!
            let sub = SubscriptionSchedule(name: "EndOfMonth", price: Money(20, "USD"), cadence: .monthly, nextRenewal: jan31)
            let mar = sub.advanced(from: sub.advanced(from: jan31))
            if Calendar.current.component(.day, from: mar) != 31 { s3MonthEndDrift += 1 }
        }
    }
    print("Station 3 Summary (150 ledgers): arithmeticReconciled=\(s3Reconciled)/150 breakdownMismatch=\(s3BreakdownMismatch) reviewVsStatementMismatch=\(s3ReviewStatementMismatch) futureSpendListVsTotalMismatch=\(s3FutureSpendMismatch)/20 monthEndAnchorDrift=\(s3MonthEndDrift)/1")
    precondition(s3Reconciled == 150 && s3BreakdownMismatch == 0 && s3ReviewStatementMismatch == 0 && s3FutureSpendMismatch == 0 && s3MonthEndDrift == 0, "Station 3 FAILED")
    print("\n=== GAUNTLET 600-TRIAL SEEDED SWEEP + SURFACE JOURNEY: 100% PASS ===")
}

try await main()
