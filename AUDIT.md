# Unifai — Foundation Audit Ledger (Bedrock + Gauntlet)

Single repo-wide audit ledger for Unifai (baseline `b05e405` `v0.10.0` → hardened working tree `v0.11.0` / `unifai-mcp v0.5.0`).
Every finding is backed by deterministic, self-contained, self-cleaning repros under [`audit/repros/`](audit/repros/) and permanent regression tests in [`Tests/UnifaiCoreTests/AgenticV05Tests.swift`](Tests/UnifaiCoreTests/AgenticV05Tests.swift) executed strictly in isolated sandboxes (zero mutations to `~/Library/Application Support/Unifai`).

---

## Health board

| Subsystem | Grade | Basis (logged attacks / survival evidence) |
| --- | --- | --- |
| **Core Arithmetic (`SpendingBreakdown`, `MonthlyReview`, `MonthlyStatement`, `AgentReport`)** | `bank-grade` | Survived 150/150 seeded multi-currency Gauntlet trials (`seed=20261216`, refunds + estimates + voided records + non-cash `CreditGrant`s + accruing + ECB FX) with 0 mismatches against independent shadow oracle; `AgentReport.spending` / `overview` / `converted` pass `through: now` (`0/20` future-spend mismatches — `F-011` closed). |
| **Persistence & Backups (`StateRepository`, `RateStore`)** | `bank-grade` | Survived corrupt-JSON write-lock, `schemaVersion: 2` preservation, byte-exact backup restore (`bedrock_swift_repros.swift`), `0600` permissions on `state.json` & `exchange-rates.json` (`F-013`), and 8-writer concurrent `StateRepository.update` under POSIX `flock` (`8/8` accounts survived — `F-012` closed). |
| **Proposal Outbox, Change Sets & Auto-Apply (`AgentProposals`, `AppStore+Proposals`, `CommandReviewDock`)** | `bank-grade` | Survived 250/250 seeded Gauntlet Station 1 ops (`0` detached wallets, `0` silent key mismatches, `0` conflict double-posts, `0` ghost schedules), 16-thread concurrent `ProposalOutbox.enqueue` race (`1/16` non-dedup, `1` UUID), crash-safe unwritable-`history/` retry (`F-009`), locked `.outbox.lock` → `.state.lock` approval/withdrawal sequencing, and two rounds of adversarial cold-eyes red-teaming (all gross-cash, `auto_record`, sign-flip, FX, batch-smurfing, `supersedes_proposal_id`, and confirmed-cash edit/confirm bypasses closed & locked in `AgenticV05Tests`). |
| **Receipt Import & Reconciliation (`PaymentImport`, `PaymentReconciliation`, `TopUpWatch`, `MonthlyReviewView`)** | `bank-grade` | Survived 200/200 seeded Gauntlet Station 2 trials (`0/40` headline double-counts, `0/40` confirmed lower-bound misses, `0/40` ref short-circuit dups, `0/40` missed overlap warnings, `0/40` cross-account advances); UUID & canonical handle resolution (`F-004`), lower-bound protection & user-verified transition (`F-005`), same-CSV enrichment (`F-006`), `CreditGrant` `TopUpWatch` suppression, and non-financial `allow_create_wallet` blocking all verified. |
| **MCP Stdio Server & Read Surface (`UnifaiMCP`, `EntityResolver`, `AgentReport`, `AgentTools`)** | `bank-grade` | Consolidated to 19 strictly validated tools (`unifai-mcp v0.5.0`: 11 read + 8 write/queue, MCP `2025-11-25`). Verified by `scripts/check-mcp.py`, `F-001.py`, `F-004.py`, `F-008.py`, and `AgenticV05Tests`: all `scheduleID`s & paused schedules exposed, fail-closed `EntityResolver` handles, strict validation on all top-level & `stage_changeset` op keys, strict decimal & date parsing, account-scoped `get_monthly_close`, and unchanged `state.json`. |
| **Renewal Check-In & Schedule Lifecycle (`RenewalCheckIn`, `Models.swift`, `AppStore`)** | `bank-grade` | Survived zombie auto-record guard, currency + 0.5x–1.5x amount guard in `reconcileDueManualSchedule` (`F-010`), `ends_on + remove_unconfirmed_auto` (`F-007`), and month-end billing anchor preservation (`Jan 31 -> Feb 28 -> Mar 31`, `F-011`). |
| **Live Connectors & Keychain Vault (`Connectors`, `CloudConnectors`, `Credentials`)** | `not reached` | Covered by 208 unit tests (`StubProtocol` + `MemoryVault`); not stress-attacked against live authenticated provider APIs or macOS Keychain prompts in this run. |
| **AppKit / SwiftUI Live GUI & WidgetKit Runtime (`Unifai`, `UnifaiWidget`)** | `not reached` | Compiles & signs cleanly via `scripts/build-app.sh` (`.build/Unifai Dev.app` + `UnifaiWidget.appex` + `unifai-mcp`); `ProposalWatcher` sticky rearm & `DockKeyBridge` text-input guard hardened by inspection, not exercised under live UI automation/VoiceOver. |

---

## Open findings

*(None — all 13 baseline findings and all 22 cold-eyes verifier catches are closed and regression-locked.)*

---

## Closed findings

```text
F-001  [closed]  [severity: degrading]
  Fix:       Exposed scheduleID, accountID, accountHandle, status, autoRecord, endsOn, and billingAnchorDay on AgentReport.Renewal; included paused schedules by default in get_renewals & get_workspace; added effectiveScheduleID on get_payment and get_spending_breakdown.
  Proven by: python3 audit/repros/F-001.py (PASS) · AgenticV05Tests.testWorkspaceAndRenewalsExposeScheduleIDsPausedPlansAndHandles

F-002  [closed]  [severity: corrupting]
  Fix:       upsertSubscription preserves existing.accountID unless account/account_id or clear_account=true is passed; rejects unknown schedule_id at staging; emits explicit warning when updating a paused schedule without reactivating.
  Proven by: audit/repros/bedrock_swift_repros.swift (F-002 PASS) · Gauntlet Station 1 (0/250 detached, 0/250 ghosts) · AgenticV05Tests.testSubscriptionUpdatePreservesAccountRejectsUnknownAndBlocksConflictingApproveAll

F-003  [closed]  [severity: corrupting]
  Fix:       Added list_proposals, append-only withdraw_proposal tombstones, atomic supersedes_proposal_id (validated inside outbox lock), inter-proposal conflict detection (shared schedules, shared payments, duplicate ref-less payment & new-schedule signatures), and live overlap/conflict skipping in approveAllValidProposals.
  Proven by: audit/repros/bedrock_swift_repros.swift (F-003 PASS) · Gauntlet Station 1 (0/250 conflict double-posts) · AgenticV05Tests (F-003 & ColdEyes Round-1/2 suites)

F-004  [closed]  [severity: silent-wrong]
  Fix:       PaymentImport supports account_id column + UUIDs & canonical handles via EntityResolver; rejects non-financial catalogue IDs on allowCreateWallet; separates summary.replaced (1-to-1 reconcile), summary.superseded (explicit void), and summary.enriched (in-place ref attach); fixes Review Dock headline & strict isLenient=false date parsing.
  Proven by: python3 audit/repros/F-004.py (PASS) · Gauntlet Station 2 (0/40 headline double-count) · AgenticV05Tests.testLowerBoundProtectionUUIDReceiptImportAndMultiPurchaseOverlapWarnings

F-005  [closed]  [severity: silent-wrong]
  Fix:       Bulk confirmPayments skips detection.lowerBound == true (includeLowerBoundEstimates defaults false); logs Timeline confirmation events; explicit single-row verification sets verificationState = .userVerifiedAmount cleanly across SpendingBreakdown, AgentTools, and PaymentReconciliation; legacy confirmed lower-bound detections remain reconcilable until receipt-matched or explicitly amount-verified.
  Proven by: audit/repros/bedrock_swift_repros.swift (F-005 PASS) · Gauntlet Station 2 (0/40 missed) · AgenticV05Tests (F-005 & ColdEyes lower-bound tests)

F-006  [closed]  [severity: silent-wrong]
  Fix:       PaymentImport.plan checks same-wallet/same-day/same-amount/same-description manual matches even when incoming row carries a reference (attaching reference in-place without double-counting, including within the same CSV), preserves legitimate same-day multi-purchase rows with distinct refs, and surfaces non-blocking OverlapWarnings with existingPaymentID for differing-description same-day manual entries.
  Proven by: audit/repros/bedrock_swift_repros.swift (F-006 PASS) · Gauntlet Station 2 (0/40 ref short-circuit dups, 0/40 missed overlap warnings) · AgenticV05Tests (Round-1 & Round-2 suites)

F-007  [closed]  [severity: silent-wrong]
  Fix:       AppStore.scheduleCancellation and AgentProposalEngine.applyPure(.renewalAction(.cancelOrPause)) honor removeUnconfirmedAuto even when endsOn is set; Review Dock diff chip accurately reports exact count dropped.
  Proven by: audit/repros/bedrock_swift_repros.swift (F-007 PASS) · AgenticV05Tests.testF007F009F011F012F013HardeningContracts

F-008  [closed]  [severity: silent-wrong]
  Fix:       Removed unvalidated inline tools from UnifaiMCP/main.swift; all 19 tools route through AgentTools / AgentProposalTools strict validation (rejecting unknown keys including inside stage_changeset ops, boolean-to-int coercion, invalid dates, non-object arguments, currency without amount, bogus catalogue categories, and comma-truncated string decimals).
  Proven by: python3 audit/repros/F-008.py (PASS) · python3 scripts/check-mcp.py (PASS) · AgenticV05Tests.testColdEyesLowerBoundVerificationOutboxAndSchemaHardening

F-009  [closed]  [severity: corrupting]
  Fix:       ProposalOutbox.enqueue compares canonical JSON-encoded actions under flock and throws an explicit conflict error on key reuse with a different payload; AppStore.approveProposal holds .outbox.lock across withdrawal check, state.appliedProposalIDs check (re-verified on disk inside change), atomic state commit, and archiveAssumingLocked so archive crashes never double-post or misarchive as withdrawn/rejected.
  Proven by: audit/repros/bedrock_swift_repros.swift (F-009 PASS) · Gauntlet Station 1 (0/250 silent mismatches) · AgentProposalTests & AgenticV05Tests

F-010  [closed]  [severity: silent-wrong]
  Fix:       AppStore.importPayments reconciles ONLY plan.importedPaymentIDs; reconcileDueManualSchedule requires matching currency and amount within 0.5x–1.5x of schedule price; updateAccountWiring validates duplicate sibling labels & single-line/tag rules pre-flight and supports clear_fields.
  Proven by: audit/repros/bedrock_swift_repros.swift (F-010 PASS) · Gauntlet Station 2 (0/40 cross-account advances) · AgenticV05Tests

F-011  [closed]  [severity: silent-wrong]
  Fix:       Added SubscriptionSchedule.billingAnchorDay (defaulting to nextRenewal day on save/resume/legacy) so Jan 31 -> Feb 28 -> Mar 31 never drifts; AgentReport.spending/overview/converted filter by paidAt <= now and !isVoided; initial_plan validates allowed keys and SubscriptionWiringAdvisor warnings.
  Proven by: audit/repros/bedrock_swift_repros.swift (F-011 PASS) · Gauntlet Station 3 (0/20 future mismatches, 0/1 drift) · AgenticV05Tests

F-012  [closed]  [severity: corrupting]
  Fix:       Added cross-process POSIX flock (.outbox.lock + writePrivateExclusive 0600 in ProposalOutbox; .state.lock + atomic StateRepository.update used by AppStore.change, with safe ID lookups inside change). Strict lock order .outbox.lock -> .state.lock verified deadlock-free.
  Proven by: audit/repros/F-012.swift (1/16 non-dedup, 1 UUID, 8/8 writers PASS) · AgenticV05Tests.testF007F009F011F012F013HardeningContracts

F-013  [closed]  [severity: degrading]
  Fix:       RateStore.save now writes atomically with 0600 POSIX permissions; ProposalWatcher persists sticky pendingRearm across debounced delete/rename events; DockKeyBridge skips single-key shortcuts when firstResponder is NSTextView or NSTextField.
  Proven by: AgenticV05Tests.testF007F009F011F012F013HardeningContracts (RateStore 0600) · Cold-Eyes Round-2 inspection (ProposalWatcher & DockKeyBridge)
```

---

## Load-bearing map

- **Financial state & ledger:** `Models.swift` (+ `CreditGrant`, `AgentAutoApplyMode`, `PaymentVerificationState`, soft-voids, `ledgerStateHash`), `Persistence.swift` (`flock` + `update`), `AppStore.swift`, `SpendingBreakdown.swift`, `ExchangeRates.swift`, `MonthlyReview.swift`, `MonthlyStatement.swift`.
- **Agent write, auto-apply & review boundary:** `UnifaiMCP/main.swift` (v0.5.0), `EntityResolver.swift`, `AgentTools.swift` (11 read tools), `AgentProposals.swift` (`AgentProposalTools` 8 write tools, `AgentProposalEngine.applyPure`, `AgentProposalGuardrails` with `grossCashMoved` + peer conflicts, `ProposalOutbox` with `flock` + append-only tombstones), `AppStore+Proposals.swift`, `CommandReviewDock.swift`, `Notifier.swift`.
- **Reconciliation & ingestion:** `PaymentImport.swift`, `PaymentReconciliation.swift`, `Timeline.swift` (`TopUpWatch` with `creditGrants` suppression), `RenewalCheckIn.swift`, `MonthlyReviewView.swift`, `FinanceDetails.swift`, `MainView.swift`, `WalletDetail.swift`.

---

## Run log

- `2026-12-16` · full bootstrap Bedrock + Gauntlet (`b05e405`, v0.10.0) · baseline suite `199 passed / 10 skipped / 0 failed` + `check-mcp.py` PASS · re-checked `0` · new `13` (`12 confirmed` + `1 suspected`) · regressed `0` · Gauntlet: 600 seeded trials (`seed=20261216`) + end-to-end stdio journey (`audit/gauntlet/2026-12-16-agentic/user.md`).
- `2026-12-16` · Fix Mode + Cold-Eyes Adversarial Verification (Rounds 1 & 2) (`v0.11.0` / `unifai-mcp v0.5.0`) · closed `13/13` findings (`F-001`..`F-013`) + `22` cold-eyes verifier catches (17 Round-1 + 5 Round-2) · final suite `208 passed / 10 skipped / 0 failed` (0.75s) + `check-mcp.py` (19 tools) PASS + all 5 repro harnesses PASS + Gauntlet 600/600 seeded trials + surface journey PASS + `scripts/build-app.sh` signed `.build/Unifai Dev.app` PASS · not reached: live authenticated provider APIs, Keychain prompts, live AppKit GUI automation/VoiceOver, WidgetKit extension runtime.
