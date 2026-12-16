import Foundation
import UnifaiCore

// Self-contained Bedrock Swift Attack Harness covering F-002, F-003, F-005, F-006, F-007, F-009, F-010, F-011 + Survival Checks.
// Runs strictly inside a disposable temp directory and deletes it on exit.

func makeTempDir(_ label: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unifai-bedrock-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

let now = ISO8601DateFormatter().date(from: "2026-12-16T07:00:00Z")!

@MainActor
func runAll() async throws {
    // -------------------------------------------------------------------------
    // F-002: propose_subscription without account_id detaches wallet & orphans payment;
    // unknown schedule_id silently creates new schedule; updating paused schedule leaves it paused silently.
    // -------------------------------------------------------------------------
    do {
        let dir = try makeTempDir("f002")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let acct = try store.addAccount(integrationID: "gemini-consumer", label: "Personal", billingScope: "", mode: .manual)
        let sched = SubscriptionSchedule(accountID: acct.id, name: "Google", price: Money(140, "SGD"), cadence: .monthly,
                                         nextRenewal: now.addingTimeInterval(86400 * 15), autoRecord: false)
        try store.saveSubscription(sched)

        _ = try AgentProposalTools.call("propose_subscription", arguments: [
            "idempotency_key": "f002-detach",
            "source_agent": "bedrock",
            "schedule_id": sched.id.uuidString,
            "name": "Google",
            "amount": 289, "currency": "SGD", "cadence": "monthly",
            "next_renewal": "2027-01-16", "paid_at": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now)
        store.reloadProposals()
        let prop = store.pendingProposals[0]
        let eval = store.evaluateProposal(prop, now: now)
        try store.approveProposal(prop.id, now: now, triggerRefresh: false)
        let afterSched = store.state.subscriptions.first { $0.id == sched.id }!
        let loggedPay = store.state.payments.first!

        // Unknown schedule_id must be rejected cleanly (never silently create a ghost schedule)
        let bogusID = UUID()
        var bogusRejected = false
        do {
            _ = try AgentProposalTools.call("propose_subscription", arguments: [
                "idempotency_key": "f002-bogus-id",
                "source_agent": "bedrock",
                "schedule_id": bogusID.uuidString,
                "account_id": acct.id.uuidString,
                "name": "Ghost", "amount": 10, "currency": "USD", "cadence": "monthly", "next_renewal": "2027-01-16"
            ], state: store.state, dataDirectory: dir, now: now)
        } catch {
            bogusRejected = true
        }
        let createdGhost = store.state.subscriptions.contains { $0.id == bogusID }

        // Updating a paused schedule must surface an explicit warning
        try store.pauseSubscription(sched.id, now: now)
        _ = try AgentProposalTools.call("propose_subscription", arguments: [
            "idempotency_key": "f002-paused",
            "source_agent": "bedrock",
            "schedule_id": sched.id.uuidString,
            "account_id": acct.id.uuidString,
            "name": "Google Ultra", "amount": 289, "currency": "SGD", "cadence": "monthly", "next_renewal": "2027-01-16"
        ], state: store.state, dataDirectory: dir, now: now)
        store.reloadProposals()
        let pausedEval = store.evaluateProposal(store.pendingProposals[0], now: now)
        try store.approveProposal(store.pendingProposals[0].id, now: now, triggerRefresh: false)
        let stillPaused = store.state.subscriptions.first { $0.id == sched.id }!.status == .paused

        print("F-002 RESULTS: afterSched.accountID=\(afterSched.accountID == acct.id) loggedPay.accountID=\(loggedPay.accountID == acct.id) bogusRejected=\(bogusRejected) createdGhost=\(createdGhost) pausedHasWarning=\(pausedEval.hasWarnings) stillPaused=\(stillPaused)")
        precondition(afterSched.accountID == acct.id && loggedPay.accountID == acct.id && bogusRejected && !createdGhost && pausedEval.hasWarnings, "F-002 FAILED")
    }

    // -------------------------------------------------------------------------
    // F-003: approveAllValidProposals double-charges when 2 drafts target same schedule
    // -------------------------------------------------------------------------
    do {
        let dir = try makeTempDir("f003")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let acct = try store.addAccount(integrationID: "gemini-consumer", label: "Personal", billingScope: "", mode: .manual)
        let sched = SubscriptionSchedule(accountID: acct.id, name: "Google", price: Money(140, "SGD"), cadence: .monthly,
                                         nextRenewal: now.addingTimeInterval(86400 * 15), autoRecord: false)
        try store.saveSubscription(sched)

        _ = try AgentProposalTools.call("propose_subscription", arguments: [
            "idempotency_key": "draft-1-bad", "source_agent": "claude-code",
            "schedule_id": sched.id.uuidString,
            "name": "Google", "amount": 289, "currency": "SGD", "cadence": "monthly",
            "next_renewal": "2027-01-16", "paid_at": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now)
        _ = try AgentProposalTools.call("propose_subscription", arguments: [
            "idempotency_key": "draft-2-fixed", "source_agent": "claude-code",
            "schedule_id": sched.id.uuidString, "account_id": acct.id.uuidString,
            "name": "Google", "amount": 289, "currency": "SGD", "cadence": "monthly",
            "next_renewal": "2027-01-16", "paid_at": "2026-12-16"
        ], state: store.state, dataDirectory: dir, now: now.addingTimeInterval(5))
        store.reloadProposals()
        let applied = try store.approveAllValidProposals(now: now.addingTimeInterval(10), triggerRefresh: false)
        let totalPaid = Ledger.paidTotals(store.state.payments, through: now.addingTimeInterval(10))
        print("F-003 RESULTS: applied=\(applied) paymentCount=\(store.state.payments.count) totalPaid=\(totalPaid.map(\.plainText)) pendingRemaining=\(store.pendingProposals.count)")
        precondition(applied == 0 && store.state.payments.isEmpty && store.pendingProposals.count == 2, "F-003 FAILED: approveAll must skip conflicting schedule drafts")
    }

    // -------------------------------------------------------------------------
    // F-005: Lower-bound TopUpWatch estimate confirmed -> permanently hides from reconciliation + contradicts timeline
    // -------------------------------------------------------------------------
    do {
        let dir = try makeTempDir("f005")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let dec8 = ISO8601DateFormatter().date(from: "2026-12-08T11:33:47Z")!
        let acct = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "X", mode: .manual)
        let oldSnap = BalanceSnapshot(balances: [Money(Decimal(string: "-0.15")!, "USD")],
                                      details: [.init("Purchased balance", Money(Decimal(string: "-0.15")!, "USD"))],
                                      observedAt: dec8.addingTimeInterval(-3600),
                                      source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "Test")
        let newSnap = BalanceSnapshot(balances: [Money(Decimal(string: "2.36")!, "USD")],
                                      details: [.init("Purchased balance", Money(Decimal(string: "2.36")!, "USD"))],
                                      observedAt: dec8,
                                      source: URL(string: "https://api.x.com/2/usage/credits")!, coverage: "Test")
        let detected = TopUpWatch.payments(old: oldSnap, new: newSnap, account: acct, recorded: [], now: dec8)
        let det = detected[0]
        try store.savePayment(det, now: dec8)
        // Re-set estimated=true on savePayment? WAIT: does savePayment preserve estimated on INSERT? Yes, insert appends record as-is.
        try store.recordEvents([TimelineEvent(id: "topup-\(det.id)", date: dec8, kind: .recorded,
                                              title: "X Developer Console: top-up detected",
                                              detail: "Recorded \(det.money.plainText) as an Estimate. Import the receipt to replace it, or confirm it in Payments.",
                                              sourceName: "Unifai", accountID: acct.id, important: true)])
        // User clicks Confirm / Confirm All in Monthly Review
        try store.confirmPayments([det.id], now: dec8.addingTimeInterval(86400))
        let bdBefore = store.state.spendingBreakdown(in: "USD", rates: nil, since: nil, through: now, now: now)
        let tlEvents = AgentReport.timeline(store.state, kinds: ["recorded"])
        // Now import real $5 receipt on Dec 8
        let rows = try PaymentImport.parse("date,description,amount,currency,kind,account,account_label,reference\n2026-12-08,X Dev receipt,5.00,USD,top-up,x-api,Personal,INV-DEC8\n")
        let summary = try store.importPayments(rows, now: now)
        let bdAfter = store.state.spendingBreakdown(in: "USD", rates: nil, since: nil, through: now, now: now)
        print("F-005 RESULTS: detLowerBound=\(det.detection?.lowerBound ?? false) afterConfirmStatus=\(bdBefore.entries[0].status.rawValue) estTotal=\(bdBefore.estimatedPayments.plainText) importReplaced=\(summary.replaced) importAdded=\(summary.added) finalTotal=\(bdAfter.total.plainText) finalCount=\(store.state.payments.count)")
        precondition(bdBefore.entries[0].status == .estimate && summary.replaced == 1 && bdAfter.total == Money(5, "USD") && store.state.activePayments.count == 1, "F-005 FAILED")
    }

    // -------------------------------------------------------------------------
    // F-006: Receipt duplicate detection misses same-day/same-amount when ref non-empty OR desc differs
    // -------------------------------------------------------------------------
    do {
        let dir = try makeTempDir("f006")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let dec3 = ISO8601DateFormatter().date(from: "2026-12-03T12:00:00Z")!
        let acct = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "", mode: .manual)
        try store.savePayment(PaymentRecord(accountID: acct.id, description: "X Developer Console credit top-up", kind: .topUp, money: Money(10, "USD"), paidAt: dec3, reference: ""), now: now)

        let csvWithRef = try PaymentImport.parse("date,description,amount,currency,kind,account,account_label,reference\n2026-12-03,X Developer Console credit top-up,10.00,USD,top-up,x-api,Personal,INV-999\n")
        let planWithRef = try PaymentImport.plan(csvWithRef, into: store.state, now: now)

        let csvDiffDesc = try PaymentImport.parse("date,description,amount,currency,kind,account,account_label,reference\n2026-12-03,X Developer payment (VISA 1738),10.00,USD,top-up,x-api,Personal,\n")
        let planDiffDesc = try PaymentImport.plan(csvDiffDesc, into: store.state, now: now)

        print("F-006 RESULTS: withRef.dups=\(planWithRef.summary.duplicates) withRef.replaced=\(planWithRef.summary.replaced) withRef.added=\(planWithRef.summary.added) diffDesc.overlapWarnings=\(planDiffDesc.summary.overlapWarnings.count)")
        precondition(planWithRef.summary.added == 0 && planWithRef.nextState.activePayments.count == 1 && planWithRef.nextState.activePayments[0].reference == "INV-999" && planDiffDesc.summary.overlapWarnings.count == 1, "F-006 FAILED")
    }

    // -------------------------------------------------------------------------
    // F-007: propose_renewal_action cancel_or_pause with ends_on + remove_unconfirmed_auto=true lies in chip
    // -------------------------------------------------------------------------
    do {
        let dir = try makeTempDir("f007")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let acct = try store.addAccount(integrationID: "claude-subscription", label: "Personal", billingScope: "", mode: .manual)
        let sched = SubscriptionSchedule(accountID: acct.id, name: "Claude Max", price: Money(300, "SGD"), cadence: .monthly,
                                         nextRenewal: now.addingTimeInterval(86400 * 5), autoRecord: true)
        try store.saveSubscription(sched)
        try store.savePayment(PaymentRecord(accountID: acct.id, description: "Claude Max", kind: .subscription, money: Money(300, "SGD"),
                                            paidAt: now.addingTimeInterval(-86400 * 25), reference: "auto-1", scheduleID: sched.id), now: now)
        _ = try AgentProposalTools.call("propose_renewal_action", arguments: [
            "idempotency_key": "f007-cancel", "source_agent": "bedrock",
            "schedule_id": sched.id.uuidString, "decision": "cancel_or_pause",
            "ends_on": "2026-12-25", "remove_unconfirmed_auto": true
        ], state: store.state, dataDirectory: dir, now: now)
        store.reloadProposals()
        let prop = store.pendingProposals[0]
        let eval = store.evaluateProposal(prop, now: now)
        try store.approveProposal(prop.id, now: now, triggerRefresh: false)
        let remainingAuto = store.state.payments.filter { $0.scheduleID == sched.id && $0.autoRecorded }.count
        print("F-007 RESULTS: evalChips=\(eval.diffChips) remainingUnconfirmedAuto=\(remainingAuto)")
        precondition(remainingAuto == 0, "F-007 FAILED")
    }

    // -------------------------------------------------------------------------
    // F-009: ProposalOutbox payload mismatch silently ignored + non-atomic approve/archive double-post window
    // -------------------------------------------------------------------------
    do {
        let dir = try makeTempDir("f009")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let acct = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "", mode: .manual)

        // (a) Payload mismatch on reused idempotency_key must throw explicit conflict error
        _ = try AgentProposalTools.call("propose_payment", arguments: [
            "idempotency_key": "same-key", "source_agent": "bedrock", "account_id": acct.id.uuidString,
            "description": "Small", "kind": "top_up", "amount": 5, "currency": "USD"
        ], state: store.state, dataDirectory: dir, now: now)
        var mismatchRejected = false
        do {
            _ = try AgentProposalTools.call("propose_payment", arguments: [
                "idempotency_key": "same-key", "source_agent": "bedrock", "account_id": acct.id.uuidString,
                "description": "Huge Different Charge", "kind": "top_up", "amount": 999, "currency": "USD"
            ], state: store.state, dataDirectory: dir, now: now)
        } catch {
            mismatchRejected = true
        }

        // (b) Simulate crash/IO error in archive(): make history/ read-only so approveProposal writes state.json THEN throws on archive!
        store.reloadProposals()
        let prop = store.pendingProposals[0]
        let histDir = store.proposalOutbox.historyDirectory
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: histDir.path)
        var archiveThrew = false
        do {
            try store.approveProposal(prop.id, now: now, triggerRefresh: false)
        } catch {
            archiveThrew = true
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: histDir.path)
        store.reloadProposals()
        let paymentsAfterFailedApprove = store.state.payments.count
        let pendingAfterFailedApprove = store.pendingProposals.count
        // Retrying approve MUST NOT double-post thanks to state.appliedProposalIDs!
        try store.approveProposal(prop.id, now: now, triggerRefresh: false)
        let paymentsAfterRetry = store.state.payments.count
        print("F-009 RESULTS: mismatchRejected=\(mismatchRejected) archiveThrew=\(archiveThrew) paymentsAfterFailedApprove=\(paymentsAfterFailedApprove) pendingAfterFailedApprove=\(pendingAfterFailedApprove) paymentsAfterRetry=\(paymentsAfterRetry)")
        precondition(mismatchRejected && archiveThrew && paymentsAfterFailedApprove == 1 && paymentsAfterRetry == 1, "F-009 FAILED")
    }

    // -------------------------------------------------------------------------
    // F-010: Cross-account silent schedule advance on importPayments + amount/currency-blind reconcile + wiring dup label
    // -------------------------------------------------------------------------
    do {
        let dir = try makeTempDir("f010")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppStore(repository: StateRepository(directory: dir), vault: MemoryVault())
        let acctA = try store.addAccount(integrationID: "gemini-consumer", label: "Personal", billingScope: "", mode: .manual)
        let acctB = try store.addAccount(integrationID: "x-api", label: "Personal", billingScope: "", mode: .manual)
        _ = try store.addAccount(integrationID: "x-api", label: "Work", billingScope: "", mode: .manual)

        // Schedule on A due Dec 16 (289 SGD). Existing small 1 USD subscription payment on Dec 15 (before schedule existed or added manually).
        let dueDate = ISO8601DateFormatter().date(from: "2026-12-16T00:00:00Z")!
        let schedA = SubscriptionSchedule(accountID: acctA.id, name: "Google Ultra", price: Money(289, "SGD"), cadence: .monthly,
                                          nextRenewal: dueDate, autoRecord: false)
        try store.saveSubscription(schedA)
        // Add a 1 USD subscription payment on acctA -> check if savePayment silently advances the 289 SGD schedule!
        try store.savePayment(PaymentRecord(accountID: acctA.id, description: "Tiny add-on", kind: .subscription, money: Money(1, "USD"),
                                            paidAt: ISO8601DateFormatter().date(from: "2026-12-15T10:00:00Z")!), now: now)
        let advancedByWrongCurrency = store.state.subscriptions.first { $0.id == schedA.id }!.nextRenewal > dueDate

        // Now reset schedA back to dueDate, and import a CSV ONLY for acctB (x-api) -> check if importPayments advances acctA!
        var resetSched = store.state.subscriptions.first { $0.id == schedA.id }!
        resetSched.nextRenewal = dueDate
        try store.saveSubscription(resetSched)
        let csvB = try PaymentImport.parse("date,description,amount,currency,kind,account,account_label,reference\n2026-12-15,X Dev,5.00,USD,top-up,x-api,Personal,REF-B\n")
        _ = try store.importPayments(csvB, now: now)
        let advancedByUnrelatedCSV = store.state.subscriptions.first { $0.id == schedA.id }!.nextRenewal > dueDate

        // propose_account_wiring duplicate label must fail at pre-flight staging (not slip into queue)
        var dupLabelRejectedAtStage = false
        do {
            _ = try AgentProposalTools.call("propose_account_wiring", arguments: [
                "idempotency_key": "f010-duplabel", "source_agent": "bedrock",
                "account_id": acctB.id.uuidString, "label": "Work"
            ], state: store.state, dataDirectory: dir, now: now)
        } catch {
            dupLabelRejectedAtStage = true
        }
        store.reloadProposals()
        let dupLabelQueued = store.pendingProposals.count == 1

        print("F-010 RESULTS: advancedByWrongCurrency=\(advancedByWrongCurrency) advancedByUnrelatedCSV=\(advancedByUnrelatedCSV) dupLabelRejectedAtStage=\(dupLabelRejectedAtStage) dupLabelQueued=\(dupLabelQueued)")
        precondition(!advancedByWrongCurrency && !advancedByUnrelatedCSV && dupLabelRejectedAtStage && !dupLabelQueued, "F-010 FAILED")
    }

    // -------------------------------------------------------------------------
    // F-011 + Survival Checks (Persistence safety, month-end drift, future payment list/total mismatch)
    // -------------------------------------------------------------------------
    do {
        let dir = try makeTempDir("f011")
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = StateRepository(directory: dir)

        // Month-end drift check
        let jan31 = ISO8601DateFormatter().date(from: "2026-01-31T12:00:00Z")!
        let s = SubscriptionSchedule(name: "Drift", price: Money(10, "USD"), cadence: .monthly, nextRenewal: jan31)
        let m2 = s.advanced(from: jan31)
        let m3 = s.advanced(from: m2)
        let cal = Calendar.current
        let d3 = cal.component(.day, from: m3)

        // Future-dated payment in state.json (e.g. clock skew): list vs paidTotals discrepancy
        var st = PersistentState()
        st.payments = [PaymentRecord(description: "Future", kind: .topUp, money: Money(50, "USD"), paidAt: now.addingTimeInterval(86400 * 3))]
        let spending = AgentReport.spending(st, since: nil, limit: 20, rates: nil)

        // Survival 1: Corrupt state.json blocks saving & preserves corrupt file
        let corruptBytes = Data("{corrupt json".utf8)
        try corruptBytes.write(to: repo.file)
        let corruptStore = AppStore(repository: repo, vault: MemoryVault())
        let blockedOnCorrupt = corruptStore.loadFailure != nil
        var saveBlocked = false
        do { try corruptStore.addAccount(integrationID: "x-api", label: "Test", billingScope: "", mode: .manual) }
        catch { saveBlocked = true }
        let preservedCorrupt = (try? Data(contentsOf: repo.file)) == corruptBytes

        // Survival 2: schemaVersion 2 blocks load/save & preserves file
        let v2 = Data("{\"schemaVersion\":2,\"accounts\":[],\"payments\":[],\"subscriptions\":[],\"repositories\":[]}".utf8)
        try v2.write(to: repo.file)
        let v2Store = AppStore(repository: repo, vault: MemoryVault())
        let blockedOnV2 = v2Store.loadFailure != nil
        let preservedV2 = (try? Data(contentsOf: repo.file)) == v2

        // Survival 3: Backup + restore preserves displaced file byte-for-byte
        try FileManager.default.removeItem(at: repo.file)
        var s1 = PersistentState(); s1.displayCurrency = "USD"
        try repo.save(s1, now: now)
        var s2 = s1; s2.displayCurrency = "SGD"
        try repo.save(s2, now: now.addingTimeInterval(10))
        let backups = try repo.backups()
        let restored = try repo.restore(backup: backups[0].id, now: now.addingTimeInterval(20))
        let preservedFiles = (try? FileManager.default.contentsOfDirectory(atPath: repo.backupDirectory.path))?.filter { $0.hasPrefix("preserved-") } ?? []

        print("F-011 RESULTS: jan31->m3Day=\(d3) futureInList=\(spending.payments.count) futureInTotals=\(spending.paidTotals.count)")
        print("SURVIVALS: blockedOnCorrupt=\(blockedOnCorrupt) saveBlocked=\(saveBlocked) preservedCorrupt=\(preservedCorrupt) blockedOnV2=\(blockedOnV2) preservedV2=\(preservedV2) restoredCurrency=\(restored.displayCurrency ?? "nil") preservedBackupCount=\(preservedFiles.count)")
        precondition(d3 == 31 && spending.payments.isEmpty && spending.paidTotals.isEmpty, "F-011 FAILED")
        precondition(blockedOnCorrupt && saveBlocked && preservedCorrupt && blockedOnV2 && preservedV2 && restored.displayCurrency == "USD" && preservedFiles.count == 1, "SURVIVAL FAILED")
        print("ALL SWIFT BEDROCK REPROS PASSED (FIXED)")
    }
}

try await runAll()
