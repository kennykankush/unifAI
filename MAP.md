# Unifai — Codebase Map (Devour Atlas)

## Provenance
- **Mode:** Devour refresh (`b05e405` v0.10.0 → hardened working tree `v0.11.0` / `unifai-mcp v0.5.0`)
- **Date:** 2026-12-16
- **Base commit:** `b05e405` (`main`)
- **Delta since `b05e405`:** Full "English-to-Dashboard" agentic upgrade (`unifai-mcp` v0.5.0 consolidated to 19 crisp tools: 11 read + 8 write/queue, MCP `2025-11-25`), fail-closed `EntityResolver` (UUIDs + canonical `provider:label` handles), atomic multi-op `stage_changeset` with `dry_run` + `base_ledger_hash`, first-class `plan_change` with proration (`changeGroupID`), separate non-cash `CreditGrant` ledger with `TopUpWatch` suppression, reversible soft-voiding (`void_payment` / `restore_payment` / `supersede_payment`), append-only `withdraw_proposal` tombstones + `supersedes_proposal_id`, cross-process POSIX `flock` in `StateRepository` & `ProposalOutbox`, 3-tier Agent Autonomy Policy (`.supervised` / `.metadataOnly` / `.autopilot` with gross-cash safety cap & batch smurfing protection), inline macOS `UNNotificationCategory` Approve/Reject actions, and all 13 Bedrock/Gauntlet findings + 22 cold-eyes verifier catches closed.
- **Runtime probes run (2026-12-16, macOS arm64, Swift 6.2):**
  - `bash scripts/swift-local.sh test` → PASS (**208 executed**, 10 opt-in skipped, 0 failures, ~0.75s).
  - `python3 scripts/check-mcp.py` → PASS (19 stdio tools: 11 read + 8 write/queue; `2025-11-25`; canonical handles, Change Sets, withdrawals, idempotency conflict checks, `0600` permissions, `state.json` untouched).
  - `audit/repros/` (`F-001.py`, `F-004.py`, `F-008.py`, `bedrock_swift_repros.swift`, `F-012.swift`) → ALL PASS.
  - `audit/gauntlet/2026-12-16-agentic/run_gauntlet.swift` → 600/600 seeded trials (`seed=20261216`) + end-to-end stdio surface journey PASS.
  - `bash scripts/build-app.sh` → PASS (built & signed `.build/Unifai Dev.app`, `UnifaiWidget.appex`, `unifai-mcp`).

---

## Repo Identity
- **What it is:** Zero-dependency native macOS (SwiftUI + AppKit) personal AI & developer finance hub, menu bar companion, WidgetKit extension, and stdio MCP server (`unifai-mcp` v0.5.0). Local-only persistence (`state.json` + append-only `proposals/` outbox); credentials live strictly in macOS Keychain.
- **Vision anchor:** [`VISION.md`](VISION.md) — *"Show me my AI situation today, and what changed that deserves my attention."* Strict accounting invariants: **money paid**, **credit remaining**, **provider-reported consumption / accruing usage**, **expected future renewals**, and **promotional/non-cash credits (`CreditGrant`)** are strictly separated; currencies stay original unless explicitly converted at ECB daily rates; incomplete coverage is declared honestly.
- **Stack:** Swift 6.2 (Swift 5 language mode), macOS 14+, SwiftPM (`Package.swift`) with 5 targets:
  1. `UnifaiCore` — domain models, ledger, `EntityResolver`, reconciliation, locked persistence, Keychain vault, 22 live HTTP/CLI connectors, feeds, breakdown/review/statement/topology/check-in engines, MCP read layer (`AgentReport`, `AgentTools`), Durable Proposal Outbox & Change Set engine (`AgentProposals`, `AppStore+Proposals`).
  2. `UnifaiWidgetUI` — shared SwiftUI widget views.
  3. `Unifai` — main macOS app (`@main UnifaiApp`), menu bar companion, Account Graph canvas, Command Review Dock + Agent Autonomy picker, Renewal Check-In views, sheets, PDF exporter, interactive notifications (`Notifier`), widget publisher, fixture workspace.
  4. `UnifaiWidget` — WidgetKit extension (`Contents/PlugIns/UnifaiWidget.appex`).
  5. `UnifaiMCP` — standalone stdio JSON-RPC 2.0 MCP server (`unifai-mcp` v0.5.0). Reads `state.json` + `exchange-rates.json`, writes ONLY immutable append-only proposal & withdrawal JSON files under `proposals/`. Never opens Keychain, never modifies `state.json`, never touches the network, never mutates/deletes existing files.

---

## Terrain Map

| Subsystem | Files | Responsibility & Boundaries |
| --- | --- | --- |
| **Domain & Ledger** | `Models.swift` | `Money`, `ConnectedAccount` (+ `canonicalHandle`), `BalanceSnapshot`, `PaymentRecord` (+ `voidedAt`/`voidReason`, `supersededByPaymentID`/`supersedesPaymentID`, `changeGroupID`, `verificationState`, `linkedScheduleID`, `isVoided`, `isUnresolvedLowerBoundDetection`, `isReconcilable`), `CreditGrant`, `AgentAutoApplyMode`, `SubscriptionSchedule` (+ `billingAnchorDay`), `Ledger`, `PersistentState` (schema v1 + `activePayments`, `activeCreditGrants`, `appliedProposalIDs`, `ledgerStateHash`). |
| **Entity Resolution** | `EntityResolver.swift` | Fail-closed resolver accepting immutable UUIDs, canonical handles (`provider:label`, e.g. `x-api:personal`), unique provider IDs/aliases, or unique names; rejects ambiguous matches with exact candidate options. |
| **Store & Proposals** | `AppStore.swift`, `AppStore+Proposals.swift`, `AppStore+Timeline.swift` | `@MainActor ObservableObject`. Locked read-modify-write via `change(_:)` → `StateRepository.update`. Locked atomic approval (`approveProposal`), conflict-safe `approveAllValidProposals`, policy-enforced `processAutoApplicableProposals` (gross-cash cap + cumulative batch limit), soft-void/restore/supersede, `applyPlanChange`, `CreditGrant` CRUD, renewal posting, PAYG month-end closing. |
| **Persistence & Vault** | `Persistence.swift`, `Credentials.swift`, `ExchangeRates.swift` | Cross-process POSIX `flock` (`.state.lock`) + atomic `0600` JSON (`state.json` and `exchange-rates.json`) with pre-write round-trip validation & automatic backup retention (30 recent + 14 daily under `Backups/`). Corrupt or `schemaVersion != 1` locks saving (`loadFailure`). |
| **Financial Engines** | `SpendingBreakdown.swift`, `PaymentReconciliation.swift`, `PaymentImport.swift`, `MonthlyStatement.swift`, `MonthlyReview.swift` | Single arithmetic engine excluding `isVoided` and isolating `CreditGrant`s. Window-aware 1-to-1 receipt reconciliation (including legacy lower-bound detections), same-CSV ref enrichment, non-blocking same-day `OverlapWarning`s, UUID/handle CSV resolution, strict non-lenient date parsing. |
| **Account Topology & Check-Ins** | `AccountTopology.swift`, `RenewalCheckIn.swift` | Spatial cluster model (`AccountGraph`), `RenewalCheckIn` (`dueManual`, `zombieAuto`, `recentAuto`, `unexpectedCharge`, currency-matched confirmed payment checks). |
| **Agent / MCP Surface** | `UnifaiMCP/main.swift`, `AgentReport.swift`, `AgentTools.swift`, `AgentProposals.swift` | 19 strictly validated stdio MCP tools (`v0.5.0`): 11 read (`get_workspace`, `get_spending_breakdown`, `get_account_details`, `get_payment`, `get_renewals`, `get_monthly_close`, `get_headroom`, `get_timeline`, `get_mcp_activity`, `list_catalogue`, `list_proposals`) + 8 write/queue (`stage_changeset`, `propose_payment`, `propose_subscription`, `propose_account`, `propose_receipt_batch`, `propose_credit_grant`, `withdraw_proposal`, `request_refresh`). Shared `AgentProposalEngine.applyPure` powers both `dry_run` simulation and atomic live commits. |
| **Catalogue & Connectors** | `Catalogue.swift`, `Connectors.swift`, `CloudConnectors.swift`, `VercelClient.swift` | 22 live connectors + manual catalogue services. Ephemeral `URLSession` (`NoRedirects`). |
| **Intelligence & Timeline** | `Timeline.swift`, `WorldFeeds.swift`, `ProductUpdates.swift`, `MCPActivity.swift` | `AllowanceWatch`, `TopUpWatch` (suppresses false cash top-ups explained by `CreditGrant`s), `PlanWatch`, `PlanAdvisor`, RSS feeds, OpenRouter new models, policy/benefit diffs, X posts, local MCP metadata scanner. |
| **UI, Dock & Notifications** | `UnifaiApp.swift`, `MainView.swift`, `CommandReviewDock.swift`, `Notifier.swift`, `MonthlyReviewView.swift`, `WalletDetail.swift`, `FinanceDetails.swift`, `AccountGraphView.swift`, `RenewalCheckInViews.swift`, `Editors.swift`, `WidgetPublisher.swift`, `Design.swift` | Floating `CommandReviewDock` with sticky-rearm `ProposalWatcher`, conflict banner, `AgentAccessPopover` (`unifai-mcp v0.5` + Agent Autonomy picker + withdrawn history pills), inline macOS Approve/Reject notification actions, voided-payment filter + Restore action, non-cash voucher display in Wallet/Payments, and lower-bound-safe Monthly Review bulk confirm. |

---

## Runtime Routes & Concurrency Invariants

1. **MCP read call** (`UnifaiMCP/main.swift` → `AgentTools.call`): Validates JSON-RPC object `arguments` → loads `state.json` + `exchange-rates.json` read-only → validates all parameters upfront → returns JSON object in both `content[0].text` and `structuredContent`.
2. **MCP proposal enqueue** (`UnifaiMCP/main.swift` → `AgentProposalTools.call` → `AgentProposalGuardrails.evaluate` → `ProposalOutbox.enqueue`): Resolves UUID/handles fail-closed → parses & validates all top-level and `stage_changeset` op keys → computes `netCashDelta`, `grossCashMoved`, `containsDestructiveCashVoid`, `conflicts`, and `newEntitySignatures` → under POSIX `.outbox.lock`, checks canonical-JSON idempotency (dedup on match, conflict error on payload mismatch), validates `supersedes_proposal_id` is still pending, writes `0600` file via `writePrivateExclusive`, and appends immutable `withdraw-<uuid>.json` tombstone if superseding.
3. **Live review, auto-apply & approval** (`ProposalWatcher` → `MainView` → `AppStore.processAutoApplicableProposals` / `Notifier` inline Approve/Reject / `CommandReviewDock` → `AppStore.approveProposal`):
   - **Global lock order (deadlock-free):** ALWAYS `.outbox.lock` (`ProposalOutbox.performLocked`) → `.state.lock` (`StateRepository.update`). Never inverted.
   - Syncs `state` from disk inside lock → checks withdrawal tombstones & `appliedProposalIDs` (re-checked inside `change`) → applies `AgentProposalEngine.applyPure` + appends `appliedProposalIDs` + logs `TimelineEvent` in ONE atomic save → archives to `proposals/history/` with frozen `resolvedHeadline` / `resolvedDiffChips`.
4. **Auto-apply safety contract (`AppStore+Proposals.swift`):**
   - `.supervised`: every proposal awaits user click (Review Dock or macOS notification button).
   - `.metadataOnly`: auto-applies ONLY `isValid && !hasWarnings && !hasConflicts && !containsDestructiveCashVoid && isZeroCash && grossCashMoved.isEmpty && netCashDelta.isEmpty` and never changes autonomy policy.
   - `.autopilot`: enforces `grossCashMoved` (taking `max(gross, abs(netDelta))` per currency, fail-closed on missing FX) against an explicitly pinned cap cumulatively across each batch; blocks warnings, conflicts, confirmed-cash voids/edits/supersedes, due-today `auto_record` schedules, and policy changes.

---

## Blast Radius & Change Playbook ("If you touch X, inspect Y")
- **`AgentProposals.swift` / `AppStore+Proposals.swift`:** Inspect `CommandReviewDock.swift` (`actionSymbol`, `AgentAccessPopover`), `Notifier.swift`, `UnifaiMCP/main.swift` (`instructions`), `scripts/check-mcp.py` (19 tools: 11 read + 8 write/queue, v0.5.0), `AgentProposalTests.swift`, `AgenticV05Tests.swift`.
- **`Models.swift` (`PersistentState`, `PaymentRecord`, `SubscriptionSchedule`, `CreditGrant`):** Every new persisted field MUST remain `Optional` for schema-1 backward compatibility. Any new view reading payments MUST filter `!$0.isVoided` (use `activePayments`) and keep `activeCreditGrants` separate from cash totals.
- **Verification commands:**
  - `bash scripts/swift-local.sh test` (208 unit tests)
  - `python3 scripts/check-mcp.py .build/arm64-apple-macosx/debug/unifai-mcp`
  - `bash scripts/build-app.sh`
  - Repros: `audit/repros/F-001.py`, `F-004.py`, `F-008.py`, `bedrock_swift_repros.swift`, `F-012.swift`, and `audit/gauntlet/2026-12-16-agentic/run_gauntlet.swift`.
