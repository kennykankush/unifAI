# Unifai — Codebase Map (Devour Atlas)

## Provenance
- **Mode:** Full solo devour (study)
- **Date:** 2026-12-04
- **Source revision:** `36c7d6f` (tag `v0.9.16`, `main`)
- **Dirty working tree at study time:** Uncommitted pass adding subscription pause/cancel/resume (`Models.swift`, `AppStore.swift`, `MonthlyReview.swift`, `AgentReport.swift`, `AgentTools.swift`, `MainView.swift`, `Editors.swift`, `Notifier.swift`, `WidgetPublisher.swift`), live `xai` + `x-api` prepaid connectors and `grok-subscription` + Google AI polish (`Catalogue.swift`, `Connectors.swift`, `CloudConnectors.swift`, `Timeline.swift`, `PaymentImport.swift`, `WorldFeeds.swift`, `Design.swift`, `WalletDetail.swift`, `FixtureWorkspace.swift`), wallet login identity tracking, and `Tests/UnifaiCoreTests/WalletAndLifecycleTests.swift`.
- **Studied scope:** Full repository (`Sources/UnifaiCore`, `Sources/Unifai`, `Sources/UnifaiMCP`, `Sources/UnifaiWidget*`, `Tests/`, `scripts/`, `docs/`, `VISION.md`, `README.md`, `DEVELOPMENT.md`).
- **Runtime probes run (2026-12-04, macOS arm64, Swift 6.2):** `bash scripts/swift-local.sh test` (182 tests, 0 failures, 10 opt-in skipped), `python3 scripts/check-mcp.py` (13 stdio tools PASS), `bash scripts/build-app.sh` (`.build/Unifai Dev.app` built & signed).

---

## Repo Identity
- **What it is:** Zero-dependency native macOS (SwiftUI + AppKit) personal AI & developer finance hub, menu bar companion, WidgetKit extension, and read-only stdio MCP server (`unifai-mcp`). Everything runs and persists locally on macOS; credentials live strictly in Keychain.
- **Vision anchor:** [`VISION.md`](VISION.md) — *"Show me my AI situation today, and what changed that deserves my attention."* Strict accounting invariants: **money paid**, **credit remaining**, **provider-reported consumption / accruing usage**, and **expected future renewals** are NEVER conflated; currencies stay original unless explicitly converted at ECB daily rates; incomplete coverage is declared honestly.
- **Stack:** Swift 6.2 (Swift 5 language mode), macOS 14+ deployment target, SwiftPM (`Package.swift`) with 5 targets:
  1. `UnifaiCore` — domain models, ledger, reconciliation, persistence, Keychain vault, HTTP/CLI connectors, feeds, breakdown/review/statement engines, read-only MCP query layer.
  2. `UnifaiWidgetUI` — shared SwiftUI widget views.
  3. `Unifai` — main macOS app (`@main UnifaiApp`), menu bar companion, sheets, PDF renderer, notifications, fixture workspace.
  4. `UnifaiWidget` — WidgetKit extension (`Contents/PlugIns/UnifaiWidget.appex`, reads shared App Group snapshot JSON).
  5. `UnifaiMCP` — standalone stdio JSON-RPC 2.0 MCP server (`unifai-mcp`), read-only, no Keychain/network.

---

## Terrain Map

| Subsystem | Files | Responsibility & Boundaries |
| --- | --- | --- |
| **Domain & Ledger** | `Sources/UnifaiCore/Models.swift` | `Money`, `ConnectedAccount`, `BalanceSnapshot`, `PaymentRecord`, `SubscriptionSchedule` (+ status/endsOn/pause/resume), `RenewalDetector`, `Ledger` validation, `PersistentState` (schema v1). |
| **Store & Mutations** | `Sources/UnifaiCore/AppStore.swift`, `AppStore+Timeline.swift` | `@MainActor ObservableObject`. Save-before-publish via `change(_:)`. Coordinates Keychain writes with rollback, renewal posting, PAYG month-end closing, refresh cooldowns, timeline polling, receipt prompt generation. |
| **Persistence & Vault** | `Sources/UnifaiCore/Persistence.swift`, `Credentials.swift` | Atomic `0600` JSON (`state.json`) with pre-write validation & automatic backup retention (30 recent + 14 daily under `Backups/`). Corrupt or `schemaVersion != 1` locks saving (`loadFailure`). Keychain items keyed by account UUID per channel service. |
| **Financial Engines** | `SpendingBreakdown.swift`, `PaymentReconciliation.swift`, `PaymentImport.swift`, `MonthlyStatement.swift`, `MonthlyReview.swift`, `ExchangeRates.swift` | Single source of truth for dashboard, budget, statements, reviews, and MCP totals. One-to-one receipt reconciliation against Auto/Estimate entries. RFC 4180 CSV importer. Daily ECB FX rates (`exchange-rates.json`). |
| **Catalogue & Connectors** | `Catalogue.swift`, `Connectors.swift`, `CloudConnectors.swift`, `VercelClient.swift` | Billing model classification (`.prepaid`, `.subscription`, `.allowance`, `.payAsYouGo`). Ephemeral `URLSession` (`NoRedirects`). 21 live connectors: OpenRouter, DeepSeek, Kimi, Vercel AI Gateway, ElevenLabs, OpenAI API, Claude API, xAI (`management-api.x.ai`), X API (`api.x.com`), fal (`api.fal.ai`), Stability AI (`api.stability.ai`), Fireworks AI (`api.fireworks.ai`), Cursor Team Admin (`api.cursor.com`), Codex CLI (`app-server`), Claude Code CLI (`auth status`), Azure CLI (`az rest`), Neon, Vercel, GitHub personal/org billing, Cloudflare, DigitalOcean, Supabase. |
| **Intelligence & Timeline** | `Timeline.swift`, `WorldFeeds.swift`, `ProductUpdates.swift`, `MCPActivity.swift` | `AllowanceWatch` (resets/early resets/limits/free resets), `TopUpWatch` (balance-rise detection), `PlanWatch` (plan changes), `PlanAdvisor`, RSS status pages, AI news feeds, OpenRouter new models, OpenAI/Anthropic policy & release-note diffs, X posts, local Claude/Codex JSONL MCP metadata scanner. |
| **Agent / MCP Surface** | `AgentReport.swift`, `AgentTools.swift`, `Sources/UnifaiMCP/main.swift` | 13 read-only MCP tools (`get_overview`, `get_balances`, `get_spending`, `get_renewals`, `get_headroom`, `get_timeline`, `get_mcp_activity`, `get_spending_breakdown`, `get_payment`, `get_unconfirmed_payments`, `get_account_details`, `get_renewal_outlook`, `get_data_health`). |
| **UI & Companion** | `Sources/Unifai/UnifaiApp.swift`, `MainView.swift`, `Editors.swift`, `Design.swift`, `WalletDetail.swift`, `FinanceDetails.swift`, `MonthlyReviewView.swift`, `MCPActivityView.swift`, `TimelineViews.swift`, `ProductNoticeView.swift`, `StatementPDF.swift`, `SignIn.swift`, `Notifier.swift`, `WidgetPublisher.swift`, `FixtureWorkspace.swift` | 6-tab floating-bar window (`Overview`, `Wallets`, `Payments`, `Subscriptions`, `Timeline`, `Connectors`), menu bar popover, A4 PDF+CSV statement exporter, local macOS notifications, debounced widget snapshot publisher. |
| **Build & Release** | `scripts/assemble-app.sh`, `build-app.sh`, `build-mcp.sh`, `run-fixture.sh`, `release.sh`, `check-mcp.py` | Three isolated channels: `release` (`Unifai`), `dev` (`Unifai Dev`), `fixture` (`Unifai Fixtures`, zero network, `MemoryVault`). |

---

## Runtime Routes

1. **App boot & background loop** (`UnifaiApp.init` → `MainView.task` + `didBecomeActiveNotification`):
   `StateRepository.load()` → `captureCurrentMonthBudget()` → `refreshMCPActivity()` → `recordDueRenewals()` → `closePayAsYouGoPeriods()` → `refreshRatesIfNeeded()` → `refreshStaleAccounts(olderThan: 3600)` → `followWalletRepositories()` → `refreshDueRepositories()` → `refreshTimeline()` → `Notifier.evaluate(store)` → sleeps 1800s.
2. **Wallet refresh & automatic accounting** (`MainView` / timer → `AppStore.refreshAccount`):
   Cooldown check (60s ok / 10s after error) → `closePayAsYouGoPeriods()` → read Keychain (`CredentialVault`) → `BalanceClient.fetch()` → `change { snapshot = ...; TopUpWatch.payments(); AllowanceWatch/PlanWatch/anomalyEvents() }` → `StateRepository.save()` (backs up prior `state.json`, atomic write) → `WidgetPublisher` (2s debounce) + `Notifier.evaluate()`.
3. **Receipt reconciliation & close-the-books** (`Payments` / `MonthlyReviewView` → `ReceiptImportSheet` → `PaymentImport.parse` [strips Markdown fences/prose] → `PaymentImport.plan` [dry-run preview + live commit] → `AppStore.importPayments` → `PaymentReconciliation.match`):
   Parses pasted or dropped CSV → dry-run previews every row (`add` / `reconcile` / `duplicate` / `createsWallet`) → commits atomically via the exact same `PaymentImport.plan` engine → preserves `detection` evidence + `sourceReference` → rejects entire batch on any invalid row or ambiguous match.
4. **Monthly close & statement** (`Payments → Review <Month>` → `MonthlyReviewView` → `MonthlyReview` / `MonthlyStatement` → `StatementPDF.render`):
   Interactive close-the-month cockpit: inline Confirm / Edit / Confirm All, login-aware month receipt request (`monthReceiptRequest`), embedded Paste/Import Receipts sheet, spend-by-login breakdown (`byLogin`), and direct PDF+CSV export. Both review and statement consume `PersistentState.spendingBreakdown(...)` for exact arithmetic parity.
5. **MCP query** (`unifai-mcp` stdio line → `main.swift` → `StateRepository.load()` → `AgentReport` / `AgentTools`):
   Stateless per call; re-reads `state.json` + `exchange-rates.json`; never mutates disk or opens Keychain.

---

## Temporal Map
- **On launch & foreground:** budget snapshot capture, due renewals recorded (never before `max(createdAt, resumedAt)`, stopped at `endsOn`), prior-month PAYG readings closed as Estimates.
- **Every 30 min:** full loop check (`MainView.task`), GitHub repo cooldown (30m/repo, 20 req/hr global budget), timeline/status/X poll cooldown (30m).
- **Every 1 hr:** stale wallet threshold (`BalanceSnapshot.isStale`), auto-refresh interval (`refreshStaleAccounts`), widget unchanged-write throttle.
- **Every 6 hr:** OpenRouter new models (`modelsCheckedAt`), official product-update pages (`productChecks`).
- **Every 24 hr:** ECB exchange-rate cache refresh (`exchange-rates.json`).
- **Debounced 2s:** `WidgetPublisher` writes shared App Group `widget-<channel>.json` and calls `WidgetCenter.shared.reloadAllTimelines()`.

---

## Blast Radius Map ("If you touch X, inspect Y")
- **`PersistentState` / `Models.swift` Codable fields:** MUST remain `Optional` for schema-1 compatibility; corrupt/newer schema blocks all writes (`Persistence.swift:16`). Check `Persistence.swift`, `AgentReport.swift`, `AgentTools.swift`, `FixtureWorkspace.swift`, `scripts/check-mcp.py`.
- **`Catalogue.swift` integration IDs or `billing` model:** Impacts `BalanceClient.fetch` (`Connectors.swift`), `ScopedToken.integrations` (`CloudConnectors.swift`), `Editors.swift` (`scopeLabel`, `credentialHint`), `Design.swift` (`Palette.brandHex`, `Logos.name`, `Logos.fallbackSymbol`), `WidgetPublisher.shortName`, `WorldFeeds.swift` (`walletAuthors`, `keywords`), `Timeline.swift` (`TopUpWatch`), `ExchangeRates.swift` (`accruingThisMonth` checks `.payAsYouGo`), `WalletDetail.swift` hero precedence, `PaymentImport.swift` aliases, and `FixtureWorkspace.swift`.
- **`SubscriptionSchedule` lifecycle:** Impacts `AppStore.recordDueRenewals`, `MonthlyReview.SubscriptionCostSummary`, `AgentReport.renewals`, `AgentTools.outlook`, `WidgetPublisher.nextRenewal`, `Notifier.scheduleUpcoming`, `MainView` (`navSignal`, `renewalTile`, `subscriptions`), `Editors.SubscriptionEditor`, and `RenewalDetector`.
- **`SpendingBreakdown.swift` arithmetic:** Single source of truth shared by Overview, `SpendingBreakdownView`, `MonthlyReview`, `MonthlyStatement`, `StatementPDF`, `WidgetPublisher`, `Notifier` budget alerts, and MCP `get_spending_breakdown`. Any drift breaks financial parity tests (`FinanceIntegrityTests`, `SpendingBreakdownTests`, `MonthlyStatementTests`).
- **`unifai-mcp` tool list:** `scripts/check-mcp.py` asserts exact tool count (`assert len(tools) == 13`), `serverInfo.version`, and `readOnlyHint` on every tool — update the smoke test whenever adding an MCP tool.

---

## Change Playbook
- **Adding a new live API connector:**
  1. Verify official API contract (host, path, auth header, exact numeric/sign/currency semantics, rate limits).
  2. Add/upgrade entry in `Catalogue.swift` (exact `billing` model, honest `limitation`, official `source` URL).
  3. If 2-field credential (scope + token), add ID to `ScopedToken.integrations` (`CloudConnectors.swift`) + `scopeLabel` (`Editors.swift`).
  4. Implement strict read-only client in `Connectors.swift` or `CloudConnectors.swift` (validate all numbers/currencies, preserve last reading on error, never leak raw server body).
  5. Wire `TopUpWatch` (`Timeline.swift`) if prepaid purchased/added totals are exposed.
  6. Wire `Editors.swift` (`credentialHint`), `Design.swift` (brand + logo), `WidgetPublisher.swift` (`shortName`), `WorldFeeds.swift` (model/release relevance), `FixtureWorkspace.swift`, `docs/connector-map.md`, `README.md`.
  7. Add `StubProtocol` unit tests covering valid decode, overdrawn/zero/malformed input, auth error sanitization, and top-up detection.
- **Verification commands:**
  - `bash scripts/swift-local.sh test`
  - `python3 scripts/check-mcp.py`
  - `bash scripts/build-app.sh`

---

## Unknowns & Next Probes
- **Live authenticated responses for new connectors:** `xai` (`management-api.x.ai`) and `x-api` (`api.x.com/2/usage/credits`) are verified against official schemas and `StubProtocol` fixtures, not yet exercised against live keys.
- **macOS 14 runtime & VoiceOver:** Built and tested on macOS 26 (arm64); macOS 14 host behavior remains untested.
- **Antigravity (`agy`) / Google AI consumer quota:** `agy --help` has no documented non-interactive JSON quota/status subcommand yet; remains honest manual tracking until Google ships a documented CLI status route.

## Readiness
Ready for high-confidence changes across `UnifaiCore`, live connectors, accounting/reconciliation pipelines, UI flows, MCP tools, and widgets with full local test & build verification.
