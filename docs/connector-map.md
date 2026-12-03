# Live connector coverage

Updated 2026-11-01. The proposed 105 manual catalogue additions were removed. This document lists implemented API routes; it does not treat catalogue presence or fixture tests as proof that a particular account has connected.

## New live connectors

| Connector | Actual read route | What it shows | Required access and limits |
| --- | --- | --- | --- |
| Vercel | `GET /v2/teams/{team}`, `GET /v9/projects`, optional `POST /v2/billing/costs` read query | Current plan, observed changes, visible projects, deployment states, returned usage meters and gross charges | Team ID and scoped token. Billing follows the CLI implementation, not a stable public REST contract. Current UTC calendar month. No historical upgrade date inferred. |
| GitHub personal billing | `GET /users/{username}/settings/billing/usage` | Net metered usage by product, SKU and billed repository | Token with Plan user permission (read), enhanced billing eligibility. Current UTC month. |
| GitHub organization billing | `GET /organizations/{org}/settings/billing/usage` | Organization-billed metered usage by product, SKU and billed repository | Administration organization permission (read) and billing access. Separate from personal billing. |
| Cloudflare | `GET /client/v4/accounts/{account}/billable-usage` | Current billing-cycle metered quantities, charges by currency/service/zone | Account ID and Billing Read token; Pay-as-you-go accounts. Daily updates. Excludes fixed subscriptions and enterprise contracts. |
| DigitalOcean | `GET /v2/customers/my/balance` | Month-to-date usage, signed account balance and month-to-date balance | API token with billing read access. Provider generation time controls freshness. Debt is not presented as available cash. |
| Supabase | `GET /v1/projects`, `GET /v1/projects/{ref}/billing/addons` | Selected organization's visible projects, status, region and selected compute/add-ons | Organization slug and Management API token. Up to 100 projects; missing add-on permissions are reported. No billing total, CPU consumption, plan or upgrade-history claim. |
| xAI / Grok API | `GET /v1/billing/teams/{team_id}/prepaid/balance` (`management-api.x.ai`) | Live prepaid credit balance in USD, reported purchased/promotional credits and returned ledger spend; detects later top-ups | Team ID and Management API key (`console.x.ai > Settings > Management Keys`, not an inference key). Ledger cents are sign-inverted (negative = credit). Grok consumer subscriptions are separate (`grok-subscription`). |
| X Developer Console | `GET /2/usage/credits` (`api.x.com`) | Live total, purchased (`prepaid_balance`) and promotional (`free_balance`) X API credits in USD; detects later top-ups | App-only Bearer Token from `console.x.com`. `total_balance` is clamped at zero; `prepaid_balance` can go negative when overdrawn. Pay-per-use developer credits only; X Premium and Grok consumer subscriptions are separate. |
| fal | `GET /v1/account/billing?expand=credits` (`api.fal.ai`) | Live prepaid credit balance and currency; detects later top-ups | API key with billing read permission (`BILLING`, `READONLY` or `FULL` preset), sent via `Authorization: Key <key>`. No payment history included. |
| Stability AI | `GET /v1/user/balance` (`api.stability.ai`) | Live remaining `CREDITS` balance with approximate USD reference (`100 credits = $1`) | Bearer API key. Credits remain separate from cash paid. |
| Fireworks AI | `GET /v1/accounts/{account_id}/billing/summary` (`api.fireworks.ai`) | Month-to-date UTC cost, service/model breakdown and daily cost bars | Account ID and Bearer API key. Decodes `{currencyCode, units, nanos}` line items and daily usage buckets. Invoices stay separate until imported. |
| Cursor (Team Admin) | `POST /teams/spend` (`api.cursor.com`) | Current billing-cycle aggregated team on-demand spend, overall cycle spend and fast premium request count | Team/Enterprise Admin API key (HTTP Basic Auth `key:`). Member names and emails are discarded. Individual Cursor Pro plans have no billing API and use Manual Records. |
| Together AI | `GET /v1/billing/usage` (`api.together.ai`) | Month-to-date UTC cost by product, day and credit tier (`PREPAID`, `CREDIT`, `POSTPAID`) | Bearer API key (organization billing usage API beta). Cursor-paginated up to 8 pages; does not return remaining prepaid balance. |

These are network-enabled connectors in the development build. Enter credentials through Add Account, then Refresh. Tokens stay in per-account Keychain entries. Testing used synthetic responses; no personal/work provider credentials were read or used during development.

## Accounting and scope

Provider reports appear on the wallet card and detail screen, and in the MCP account-detail snapshot. Their periods and meanings differ: GitHub returns net metered amounts, Vercel returns gross charges, Cloudflare reports a provider billing cycle, and DigitalOcean returns signed balances. These reports stay separate from payments and calendar-month accrual to avoid treating debt, credits or usage as cash paid. Existing invoice imports and payment records remain available.

Personal and organization GitHub billing use separate connectors. Cloudflare and Supabase require explicit scopes. Supabase inventory is filtered before requesting add-ons. No database query, deployment, plan change, resource start or other provider mutation occurs.

A failed mandatory read preserves the prior snapshot. Supabase add-ons and Vercel usage are optional detail reads: a failure retains current inventory with an explicit coverage limitation. Empty usage responses have no monetary total instead of an invented zero. Unknown currencies and malformed numeric data fail validation.

Only providers that actually return a plan participate in plan-change observations. A first observation is not a historical upgrade date. GitHub billing, Cloudflare usage, DigitalOcean balances and Supabase inventory do not provide plan-change history through the routes used here.

## Existing live coverage retained

- OpenRouter, DeepSeek and Kimi balances
- Vercel AI Gateway credits
- ElevenLabs character allowance
- OpenAI and Anthropic API cost reports
- Codex plan, allowances and credits; Claude Code plan/sign-in status
- Azure cost/resource inventory and Neon usage-priced estimates
- Existing public release, status and configured discovery feeds

No new manual entries were added in this correction. Pre-existing manual service IDs remain so saved wallets and invoices retain their provider associations.

## Source contracts

- [Vercel team API](https://vercel.com/docs/rest-api/teams/get-a-team), [projects API](https://vercel.com/docs/rest-api/projects/retrieve-a-list-of-projects), and [usage CLI implementation](https://github.com/vercel/vercel/blob/main/packages/cli/src/commands/usage/index.ts)
- [GitHub billing usage API](https://docs.github.com/en/rest/billing/usage)
- [Cloudflare billable usage API announcement](https://blog.cloudflare.com/billable-usage-api), [billing-cycle semantics](https://developers.cloudflare.com/billing/manage/billable-usage/), and [official TypeScript API types](https://github.com/cloudflare/cloudflare-typescript/blob/main/src/resources/billing/usage.ts)
- [DigitalOcean balance API](https://docs.digitalocean.com/reference/pydo/reference/balance/get/) and [official balance schema](https://github.com/digitalocean/openapi/blob/main/specification/resources/billing/models/balance.yml)
- [Supabase public OpenAPI document](https://api.supabase.com/api/v1-json) and [Management API documentation](https://supabase.com/docs/reference/api/introduction)
- [xAI Management API documentation](https://docs.x.ai/docs/management-api) (`GET /v1/billing/teams/{team_id}/prepaid/balance`)
- [X API v2 Usage Credits documentation](https://docs.x.com/x-api/usage/credits) (`GET /2/usage/credits`)
- [fal Platform Account Billing API](https://docs.fal.ai/platform-apis/v1/account/billing) (`GET /v1/account/billing?expand=credits`)
- [Stability AI User Balance API](https://platform.stability.ai/docs/api-reference#tag/User/paths/~1v1~1user~1balance/get) (`GET /v1/user/balance`)
- [Fireworks AI Billing Summary API](https://docs.fireworks.ai/api-reference/get-billing-summary) (`GET /v1/accounts/{account_id}/billing/summary`)
- [Cursor Team Admin API](https://cursor.com/docs/account/teams/admin-api) (`POST /teams/spend`)
- [Together AI Billing Usage API](https://docs.together.ai/reference/billing-usage) (`GET /v1/billing/usage`)

## Remaining gaps

This is an implemented set, not every vendor. AWS/GCP billing, additional model-provider balances and other services need their own supported credentials, data contracts and validation. Supabase's public schema was checked for usage/billing/subscription routes; it exposes project-level add-on selections, but no complete organization monetary report was established. Those capabilities were not fabricated or represented as new manual placeholders.
