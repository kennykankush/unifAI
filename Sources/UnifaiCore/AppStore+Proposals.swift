import Foundation

public extension AppStore {
    // MARK: - Agent Proposal Queue (Command Review Dock & Auto-Apply Engine)

    var proposalOutbox: ProposalOutbox { ProposalOutbox(dataDirectory: repository.directory) }

    /// Reconciles append-only withdrawal tombstones (single-writer archiving) and refreshes pending/history lists.
    /// Already-applied proposal IDs are never archived as `.withdrawn`.
    func reloadProposals(now: Date = .now) {
        let outbox = proposalOutbox
        outbox.reconcileWithdrawals(now: now, appliedIDs: Set(state.appliedProposalIDs ?? []), stateForHeadline: state)
        pendingProposals = outbox.loadPending()
        proposalHistory = outbox.loadHistory(limit: 40)
    }

    /// Evaluates a proposal against live `state` plus peer pending proposals to catch stale hashes & conflicts.
    func evaluateProposal(_ proposal: AgentProposal, now: Date = .now) -> AgentProposalGuardrails.Evaluation {
        AgentProposalGuardrails.evaluate(proposal, against: state, pendingPeers: pendingProposals, now: now)
    }

    /// Crash-safe, locked, single-save atomic approval of a pending proposal (single action or multi-op Change Set).
    /// - Holds the cross-process `.outbox.lock` across withdrawal check, state commit, and archive (strict lock order:
    ///   `.outbox.lock` → `.state.lock`), eliminating TOCTOU races with `withdraw_proposal`.
    /// - Checks `state.appliedProposalIDs` so a prior crash after `state.json` commit cannot double-post on retry.
    /// - Freezes pre-commit `resolvedHeadline` / `resolvedDiffChips` into history for accurate audit trails.
    @discardableResult
    func approveProposal(_ id: UUID, now: Date = .now, triggerRefresh: Bool = true, autoApplied: Bool = false) throws -> AgentProposal {
        guard loadFailure == nil else {
            throw ValidationError.message("Repair the saved data before approving proposals.")
        }
        let outbox = proposalOutbox
        outbox.reconcileWithdrawals(now: now, appliedIDs: Set(state.appliedProposalIDs ?? []), stateForHeadline: state)

        var effects = AgentProposalEngine.ApplySideEffects()
        var resolvedProposal: AgentProposal?

        try outbox.performLocked {
            // Sync in-memory state with latest on-disk state inside lock so multi-process commits are never missed.
            if FileManager.default.fileExists(atPath: repository.file.path), let fresh = try? repository.load() {
                state = fresh
            }
            let livePending = outbox.loadPending()
            guard let proposal = livePending.first(where: { $0.id == id }) else {
                throw ValidationError.message("Proposal is no longer pending (it may have been withdrawn or already resolved).")
            }
            if outbox.isWithdrawn(proposal) != nil {
                throw ValidationError.message("Proposal was withdrawn by the agent before approval.")
            }

            let eval = AgentProposalGuardrails.evaluate(proposal, against: state, pendingPeers: livePending, now: now)

            // F-009 crash-safe idempotency: if state.json already recorded this proposal ID before a crash prevented
            // archiving, archive as .approved without mutating state.json a second time!
            if (state.appliedProposalIDs ?? []).contains(proposal.id) {
                let recordedTitle = state.events?.first(where: { $0.id == "agent-proposal-\(proposal.id.uuidString)" })?.title
                let finalHeadline = proposal.resolvedHeadline ?? recordedTitle ?? eval.headline
                try outbox.archiveAssumingLocked(proposal, status: .approved, now: now,
                                                 headline: finalHeadline,
                                                 diffChips: proposal.resolvedDiffChips ?? eval.diffChips)
                var copy = proposal
                copy.status = .approved
                copy.resolvedAt = now
                copy.resolvedHeadline = finalHeadline
                copy.resolvedDiffChips = proposal.resolvedDiffChips ?? eval.diffChips
                resolvedProposal = copy
                return
            }

            guard eval.isValid else {
                let reason = eval.checks.filter { $0.level == .error }.map(\.message).joined(separator: " ")
                throw ValidationError.message(reason.isEmpty ? "Proposal failed validation." : reason)
            }

            try change { next in
                // Re-check disk appliedProposalIDs inside locked state update (closes cross-instance double-apply!)
                if (next.appliedProposalIDs ?? []).contains(proposal.id) { return }
                effects = try AgentProposalEngine.applyPure(proposal.action, to: &next, now: now)
                var applied = next.appliedProposalIDs ?? []
                applied.append(proposal.id)
                if applied.count > 500 {
                    applied = Array(applied.suffix(500))
                }
                next.appliedProposalIDs = applied

                let verb = autoApplied ? "Auto-applied from" : "Approved from"
                let detailParts = ["\(verb) \(proposal.displayAgentName)"] + (eval.diffChips.isEmpty ? [] : [eval.diffChips.joined(separator: " · ")])
                let event = TimelineEvent(
                    id: "agent-proposal-\(proposal.id.uuidString)",
                    date: now,
                    kind: .recorded,
                    title: eval.headline,
                    detail: detailParts.joined(separator: " — "),
                    sourceName: proposal.displayAgentName,
                    accountID: effects.resolvedAccountID ?? eval.targetAccountID,
                    important: false
                )
                next.record([event])
            }

            try outbox.archiveAssumingLocked(proposal, status: .approved, now: now,
                                             headline: eval.headline, diffChips: eval.diffChips)
            var copy = proposal
            copy.status = .approved
            copy.resolvedAt = now
            copy.resolvedHeadline = eval.headline
            copy.resolvedDiffChips = eval.diffChips
            resolvedProposal = copy
        }

        // Post-save side effects (Keychain cleanup, repo auto-follow, FX rates, live balance refresh)
        for acctID in effects.deleteKeychainAccountIDs {
            try? vault.delete(accountID: acctID)
        }
        if effects.followRepos {
            followWalletRepositories()
        }
        if effects.refreshRates && triggerRefresh {
            Task { @MainActor in await self.refreshRatesIfNeeded(now: .now) }
        }
        if triggerRefresh && !effects.refreshAccountIDs.isEmpty {
            let targets = effects.refreshAccountIDs
            Task { @MainActor in
                for target in targets {
                    if let target { await self.refreshAccount(target, now: .now) }
                    else { await self.refreshStaleAccounts(olderThan: 0, now: .now) }
                }
            }
        }

        reloadProposals(now: now)
        guard let resolvedProposal else {
            throw ValidationError.message("Proposal could not be finalized.")
        }
        return resolvedProposal
    }

    func rejectProposal(_ id: UUID, now: Date = .now) throws {
        reloadProposals(now: now)
        guard let proposal = pendingProposals.first(where: { $0.id == id }) else { return }
        let eval = evaluateProposal(proposal, now: now)
        // Crash-recovery guard: never mislabel an already-applied proposal as rejected!
        if (state.appliedProposalIDs ?? []).contains(proposal.id) {
            try proposalOutbox.archive(proposal, status: .approved, now: now,
                                       headline: proposal.resolvedHeadline ?? eval.headline,
                                       diffChips: proposal.resolvedDiffChips ?? eval.diffChips)
            reloadProposals(now: now)
            throw ValidationError.message("Proposal was already applied to saved data and has been archived as approved.")
        }
        try proposalOutbox.archive(proposal, status: .rejected, now: now,
                                   headline: eval.headline, diffChips: eval.diffChips)
        reloadProposals(now: now)
    }

    /// Approves all valid, conflict-free pending proposals oldest-first.
    /// Re-evaluates each proposal live after prior commits and skips conflicting or newly-overlapping drafts (F-003).
    @discardableResult
    func approveAllValidProposals(now: Date = .now, triggerRefresh: Bool = true) throws -> Int {
        reloadProposals(now: now)
        let snapshot = pendingProposals.reversed() // Oldest first
        var applied = 0
        for proposal in snapshot {
            let eval = evaluateProposal(proposal, now: now)
            let hasOverlapWarning = eval.checks.contains { chk in
                chk.level == .warning && (
                    chk.message.contains("already exists")
                        || chk.message.contains("Matches existing")
                        || chk.message.contains("Conflicts")
                )
            }
            guard eval.isValid && !eval.hasConflicts && !hasOverlapWarning else { continue }
            _ = try approveProposal(proposal.id, now: now, triggerRefresh: triggerRefresh)
            applied += 1
        }
        return applied
    }

    /// Computes total gross cash moved expressed in `cap.currency`; returns `nil` (fail closed) if FX is unavailable.
    /// Defensively takes `max(gross, abs(netCashDelta))` per currency so net swings can NEVER exceed gross.
    private func grossCashInCapCurrency(for eval: AgentProposalGuardrails.Evaluation, cap: Money, now: Date) -> Decimal? {
        var perCurrency: [String: Decimal] = [:]
        for item in eval.grossCashMoved where abs(item.amount) > 0 {
            let key = item.currency.uppercased()
            perCurrency[key] = max(perCurrency[key] ?? 0, abs(item.amount))
        }
        for item in eval.netCashDelta where abs(item.amount) > 0 {
            let key = item.currency.uppercased()
            perCurrency[key] = max(perCurrency[key] ?? 0, abs(item.amount))
        }
        var total: Decimal = 0
        for (currency, magnitude) in perCurrency {
            if currency.caseInsensitiveCompare(cap.currency) == .orderedSame {
                total += magnitude
            } else if let converted = rates?.convert(Money(magnitude, currency), to: cap.currency, on: now)?.amount {
                total += converted
            } else {
                return nil // Fail closed if FX conversion to cap currency is unavailable!
            }
        }
        return total
    }

    /// Evaluates whether a single proposal qualifies for automatic approval under the user's configured policy.
    func isAutoApplicable(_ proposal: AgentProposal, evaluation: AgentProposalGuardrails.Evaluation? = nil, now: Date = .now) -> Bool {
        let mode = state.effectiveAutoApplyMode
        guard mode != .supervised else { return false }
        let eval = evaluation ?? evaluateProposal(proposal, now: now)
        guard eval.isValid, !eval.hasWarnings, !eval.hasConflicts, !eval.containsDestructiveCashVoid else {
            return false
        }
        // Never silently change the user's own auto-apply policy or unpinned cap currency from an agent proposal!
        if containsAutoApplyPolicyChange(proposal.action) { return false }

        switch mode {
        case .supervised:
            return false
        case .metadataOnly:
            return eval.isZeroCash && eval.grossCashMoved.isEmpty && eval.netCashDelta.isEmpty
        case .autopilot:
            if eval.isZeroCash && eval.grossCashMoved.isEmpty && eval.netCashDelta.isEmpty { return true }
            let cap = state.effectiveAutoApplyCap
            guard let gross = grossCashInCapCurrency(for: eval, cap: cap, now: now) else { return false }
            return gross <= cap.amount
        }
    }

    /// Automatically applies eligible pending proposals under `.metadataOnly` or `.autopilot` modes.
    /// Enforces a cumulative gross safety cap across the entire batch to prevent batch smurfing.
    @discardableResult
    func processAutoApplicableProposals(now: Date = .now, triggerRefresh: Bool = true) -> [AgentProposal] {
        guard loadFailure == nil else { return [] }
        reloadProposals(now: now)
        guard state.effectiveAutoApplyMode != .supervised else { return [] }
        let cap = state.effectiveAutoApplyCap
        var cumulativeGross: Decimal = 0
        let snapshot = pendingProposals.reversed()
        var applied: [AgentProposal] = []
        for proposal in snapshot {
            let eval = evaluateProposal(proposal, now: now)
            guard isAutoApplicable(proposal, evaluation: eval, now: now) else { continue }
            if state.effectiveAutoApplyMode == .autopilot, !(eval.isZeroCash && eval.grossCashMoved.isEmpty && eval.netCashDelta.isEmpty) {
                guard let gross = grossCashInCapCurrency(for: eval, cap: cap, now: now),
                      cumulativeGross + gross <= cap.amount else { continue }
                if let done = try? approveProposal(proposal.id, now: now, triggerRefresh: triggerRefresh, autoApplied: true) {
                    cumulativeGross += gross
                    applied.append(done)
                }
            } else {
                if let done = try? approveProposal(proposal.id, now: now, triggerRefresh: triggerRefresh, autoApplied: true) {
                    applied.append(done)
                }
            }
        }
        return applied
    }

    private func containsAutoApplyPolicyChange(_ action: AgentProposal.Action) -> Bool {
        switch action {
        case .updateSettings(let payload):
            if payload.autoApplyMode != nil || payload.autoApplyCap != nil { return true }
            // When cap is not explicitly pinned yet, changing displayCurrency would dynamically alter effectiveAutoApplyCap!
            if state.agentAutoApplyCap == nil && (payload.displayCurrency != nil || payload.clearDisplayCurrency == true) {
                return true
            }
            return false
        case .changeSet(_, let ops):
            return ops.contains(where: containsAutoApplyPolicyChange)
        default:
            return false
        }
    }
}
