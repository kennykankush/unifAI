import Foundation

public enum ConnectorError: LocalizedError, Equatable {
    case authorization, rateLimited, unavailable(Int), invalidResponse, missingCredential
    case retryAt(Date)
    public var errorDescription: String? {
        switch self {
        case .authorization: return "Access was refused. Check the key and its billing permissions. OpenRouter account credits require a management key."
        case .rateLimited: return "The service rate limit was reached. Wait before refreshing again."
        case .retryAt(let date): return "The service rate limit was reached. Try again after \(date.formatted(date: .omitted, time: .shortened))."
        case .unavailable(let status): return "The service returned HTTP \(status). The last successful reading is preserved."
        case .invalidResponse: return "The service returned an unexpected response. No balance was replaced."
        case .missingCredential: return "The account credential is missing from Keychain. Replace it to refresh this account."
        }
    }
}

public struct BalanceClient {
    private let session: URLSession
    public init(session: URLSession = BalanceClient.privateSession()) { self.session = session }
    public static func privateSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }
    public func fetch(integrationID: String, credential: String, now: Date = .now) async throws -> BalanceSnapshot {
        if integrationID == "codex" { return try await CodexClient().fetch(now: now) }
        if integrationID == "claude-subscription" { return try await ClaudeCodeClient().fetch(now: now) }
        if integrationID == "azure-subscription" { return try await AzureCostClient().fetch(now: now) }
        guard !credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ConnectorError.missingCredential }
        if integrationID == "neon" { return try await NeonCostClient(session: session).fetch(credential: credential, now: now) }
        if integrationID == "vercel" { return try await VercelClient(session: session).fetch(credential: credential, now: now) }
        if integrationID == "github-billing" || integrationID == "github-org-billing" {
            return try await GitHubBillingClient(session: session).fetch(credential: credential, organization: integrationID == "github-org-billing", now: now)
        }
        if integrationID == "cloudflare" { return try await CloudflareUsageClient(session: session).fetch(credential: credential, now: now) }
        if integrationID == "digitalocean" { return try await DigitalOceanBillingClient(session: session).fetch(credential: credential, now: now) }
        if integrationID == "supabase" { return try await SupabaseInventoryClient(session: session).fetch(credential: credential, now: now) }
        if integrationID == "xai" { return try await XAIBillingClient(session: session).fetch(credential: credential, now: now) }
        if integrationID == "fireworks" { return try await FireworksBillingClient(session: session).fetch(credential: credential, now: now) }
        if integrationID == "cursor" { return try await CursorSpendClient(session: session).fetch(credential: credential, now: now) }
        if integrationID == "together" { return try await TogetherBillingClient(session: session).fetch(credential: credential, now: now) }
        let endpoint: String
        switch integrationID {
        case "openrouter": endpoint = "https://openrouter.ai/api/v1/credits"
        case "deepseek": endpoint = "https://api.deepseek.com/user/balance"
        case "kimi": endpoint = "https://api.moonshot.ai/v1/users/me/balance"
        case "vercel-ai-gateway": endpoint = "https://ai-gateway.vercel.sh/v1/credits"
        case "elevenlabs": endpoint = "https://api.elevenlabs.io/v1/user/subscription"
        case "x-api": endpoint = "https://api.x.com/2/usage/credits"
        case "fal": endpoint = "https://api.fal.ai/v1/account/billing?expand=credits"
        case "stability": endpoint = "https://api.stability.ai/v1/user/balance"
        case "openai-api":
            // Costs for the last 30 full and partial UTC days, one bucket per day.
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
            let start = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now))!
            endpoint = "https://api.openai.com/v1/organization/costs?start_time=\(Int(start.timeIntervalSince1970))&bucket_width=1d&limit=31"
        case "claude-api":
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
            let start = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now))!
            endpoint = "https://api.anthropic.com/v1/organizations/cost_report?starting_at=\(start.ISO8601Format())&bucket_width=1d&limit=31"
        default: throw ValidationError.message("This service does not have a live balance connector yet.")
        }
        let url = URL(string: endpoint)!
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if integrationID == "elevenlabs" {
            request.setValue(credential, forHTTPHeaderField: "xi-api-key")
        } else if integrationID == "fal" {
            request.setValue("Key \(credential)", forHTTPHeaderField: "Authorization")
        } else if integrationID == "claude-api" {
            request.setValue(credential, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            request.setValue("Unifai/1 (https://github.com/kennykankush/Unifai)", forHTTPHeaderField: "User-Agent")
        } else {
            request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ConnectorError.invalidResponse }
        switch response.statusCode {
        case 200..<300: break
        case 401 where integrationID == "claude-api", 403 where integrationID == "claude-api":
            throw ValidationError.message("Anthropic refused the key. The Cost API needs an Admin key (sk-ant-admin01-...) from Console > Settings > Admin keys, which requires an organization rather than an individual account.")
        case 401 where integrationID == "openai-api", 403 where integrationID == "openai-api":
            throw ValidationError.message("OpenAI refused the key. The Costs API needs an organization Admin key (sk-admin-...) from platform.openai.com > Settings > Organization > Admin keys.")
        case 401 where integrationID == "x-api", 403 where integrationID == "x-api":
            throw ValidationError.message("X refused the bearer token. Check your App-only Bearer Token from console.x.com.")
        case 401 where integrationID == "fal", 403 where integrationID == "fal":
            throw ValidationError.message("fal refused the key. Use an API key with billing read permission (BILLING, READONLY or FULL preset).")
        case 401, 403: throw ConnectorError.authorization
        case 429: throw ConnectorError.rateLimited
        default: throw ConnectorError.unavailable(response.statusCode)
        }
        return try Self.decode(integrationID: integrationID, data: data, source: url, now: now)
    }
    public static func decode(integrationID: String, data: Data, source: URL, now: Date = .now) throws -> BalanceSnapshot {
        do {
            if integrationID == "fal" {
                struct Body: Decodable {
                    struct Credits: Decodable { let current_balance: Decimal; let currency: String }
                    let username: String?
                    let credits: Credits
                }
                let body = try JSONDecoder().decode(Body.self, from: data)
                let currency = body.credits.currency.uppercased()
                guard !body.credits.current_balance.isNaN, Money.validCurrency(currency) else { throw ConnectorError.invalidResponse }
                let net = body.credits.current_balance.rounded2
                let available = max(Decimal(0), net)
                var details: [BalanceDetail] = [BalanceDetail("Current balance", Money(net, currency))]
                if net < 0 { details.append(BalanceDetail("Overdrawn balance", Money(net, currency))) }
                var snapshot = BalanceSnapshot(balances: [Money(available, currency)], details: details, observedAt: now, source: source,
                                               coverage: "fal prepaid credit balance at retrieval. No payment history is included; record or import receipts to confirm top-ups.")
                if let username = body.username, !username.isEmpty { snapshot.providerScope = "fal:\(username.lowercased())" }
                return snapshot
            }
            if integrationID == "stability" {
                struct Body: Decodable { let credits: Decimal }
                let body = try JSONDecoder().decode(Body.self, from: data)
                guard !body.credits.isNaN, body.credits >= 0 else { throw ConnectorError.invalidResponse }
                let approxUSD = (body.credits / 100).rounded2
                return BalanceSnapshot(balances: [Money(body.credits.rounded2, "CREDITS")],
                                       details: [BalanceDetail("Approx. USD (100 credits = $1)", Money(approxUSD, "USD"))],
                                       observedAt: now, source: source,
                                       coverage: "Stability AI remaining credits at retrieval (100 credits = US$1.00 reference rate). Credits stay separate from money paid; import receipts for purchases.")
            }
            if integrationID == "x-api" {
                struct Body: Decodable {
                    struct Credits: Decodable {
                        let total_balance: Decimal
                        let prepaid_balance: Decimal
                        let free_balance: Decimal?
                    }
                    let data: Credits
                }
                let body = try JSONDecoder().decode(Body.self, from: data).data
                guard !body.total_balance.isNaN, body.total_balance >= 0,
                      !body.prepaid_balance.isNaN,
                      body.free_balance.map({ !$0.isNaN && $0 >= 0 }) ?? true else { throw ConnectorError.invalidResponse }
                var details: [BalanceDetail] = [BalanceDetail("Purchased balance", Money(body.prepaid_balance.rounded2, "USD"))]
                if let free = body.free_balance, free > 0 {
                    details.append(BalanceDetail("Promotional balance", Money(free.rounded2, "USD")))
                }
                return BalanceSnapshot(balances: [Money(body.total_balance.rounded2, "USD")], details: details, observedAt: now, source: source,
                                       coverage: "X Developer Platform pay-per-use credit balance (USD) at retrieval. Total balance is clamped at zero; purchased balance can go negative when overdrawn. No payment history is included; record or import receipts to confirm top-ups.")
            }
            if integrationID == "kimi" {
                // Kimi Open Platform (platform.kimi.ai): balances in US dollars as numbers.
                struct Body: Decodable { struct Balance: Decodable { let available_balance: Decimal; let voucher_balance: Decimal?; let cash_balance: Decimal? }; let data: Balance }
                let body = try JSONDecoder().decode(Body.self, from: data).data
                guard body.available_balance >= 0 else { throw ConnectorError.invalidResponse }
                var details: [BalanceDetail] = []
                if let cash = body.cash_balance { details.append(BalanceDetail("Cash balance", Money(cash.rounded2, "USD"))) }
                if let voucher = body.voucher_balance, voucher > 0 { details.append(BalanceDetail("Voucher balance", Money(voucher.rounded2, "USD"))) }
                return BalanceSnapshot(balances: [Money(body.available_balance.rounded2, "USD")], details: details, observedAt: now, source: source,
                                       coverage: "Kimi Open Platform balance (platform.kimi.ai keys). Available balance includes vouchers; cash balance can go negative when the account owes money. Keys from the China platform (platform.moonshot.cn) are not accepted.")
            }
            if integrationID == "vercel-ai-gateway" {
                // Team-wide AI Gateway Credits in US dollars, as decimal strings.
                struct Body: Decodable { let balance: String; let total_used: String }
                let body = try JSONDecoder().decode(Body.self, from: data)
                guard let balance = Self.balanceNumber(body.balance), let used = Self.balanceNumber(body.total_used),
                      balance >= 0, used >= 0 else { throw ConnectorError.invalidResponse }
                // Remaining plus used only rises when credits are added, which is how top-ups are detected.
                return BalanceSnapshot(balances: [Money(balance, "USD")], details: [BalanceDetail("Credits added", Money(balance + used, "USD"))],
                                       reportedConsumption: [Money(used, "USD")], observedAt: now, source: source,
                                       coverage: "AI Gateway Credits for the whole Vercel team at retrieval. Credits added includes the $5 free credit Vercel gives before the first purchase, so the first reading proposes the rest as an estimated top-up and later increases are detected as top-ups. No daily history, and BYOK requests are not included.")
            }
            if integrationID == "elevenlabs" {
                struct Body: Decodable { let tier: String?; let character_count: Int; let character_limit: Int; let next_character_count_reset_unix: Int?; let status: String? }
                let body = try JSONDecoder().decode(Body.self, from: data)
                guard body.character_limit >= 0, body.character_count >= 0 else { throw ConnectorError.invalidResponse }
                let used = body.character_limit > 0 ? min(100, Int((Double(body.character_count) / Double(body.character_limit) * 100).rounded())) : 0
                let reset = body.next_character_count_reset_unix.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                let format = IntegerFormatStyle<Int>.number
                return BalanceSnapshot(balances: [], observedAt: now, source: source,
                                       coverage: "ElevenLabs subscription usage: \(body.character_count.formatted(format)) of \(body.character_limit.formatted(format)) characters this billing period. Payments are not included; record or import invoices.",
                                       plan: body.tier.map { "ElevenLabs " + $0.replacingOccurrences(of: "_", with: " ").capitalized },
                                       allowances: [AllowanceWindow(name: "Characters", usedPercent: used, windowMinutes: nil, resetsAt: reset)],
                                       limitReached: body.character_limit > 0 && body.character_count >= body.character_limit)
            }
            if integrationID == "claude-api" {
                let body = try JSONDecoder().decode(AnthropicCostReport.self, from: data)
                var totals: [String: Decimal] = [:], latest: [String: Decimal] = [:]
                let todayStart = Calendar.current.startOfDay(for: now)
                for bucket in body.data {
                    let ending = ISO8601DateFormatter().date(from: bucket.ending_at) ?? .distantPast
                    for result in bucket.results {
                        // Amounts are decimal strings in the lowest currency unit (cents).
                        guard let cents = Decimal(string: result.amount, locale: Locale(identifier: "en_US_POSIX")), !cents.isNaN, cents >= 0 else { throw ConnectorError.invalidResponse }
                        let currency = result.currency.uppercased()
                        guard Money.validCurrency(currency) else { throw ConnectorError.invalidResponse }
                        totals[currency, default: 0] += cents / 100
                        if ending > todayStart { latest[currency, default: 0] += cents / 100 }
                    }
                }
                if totals.isEmpty { totals["USD"] = 0 }
                return BalanceSnapshot(balances: [], details: latest.keys.sorted().map { BalanceDetail("Latest day", Money(latest[$0]!, $0)) },
                                       reportedConsumption: totals.keys.sorted().map { Money(totals[$0]!, $0) }, observedAt: now,
                                       source: URL(string: "https://platform.claude.com/docs/en/manage-claude/usage-cost-api")!,
                                       coverage: "Anthropic Cost API totals for the last 30 days, by UTC day. Priority Tier costs are excluded, and Anthropic offers no remaining-credit endpoint. Claude subscriptions are separate.",
                                       consumptionPeriod: "Last 30 days")
            }
            if integrationID == "openai-api" {
                let body = try JSONDecoder().decode(OpenAICostsPage.self, from: data)
                var totals: [String: Decimal] = [:]
                var today: [String: Decimal] = [:]
                let todayStart = Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
                for bucket in body.data {
                    for result in bucket.results {
                        guard let amount = result.amount, amount.value.isFinite, amount.value >= 0 else { continue }
                        let currency = amount.currency.uppercased()
                        guard Money.validCurrency(currency) else { throw ConnectorError.invalidResponse }
                        let value = Decimal(string: String(amount.value)) ?? Decimal(amount.value)
                        totals[currency, default: 0] += value
                        if bucket.end_time > todayStart { today[currency, default: 0] += value }
                    }
                }
                if totals.isEmpty { totals["USD"] = 0 }
                let consumption = totals.keys.sorted().map { Money(totals[$0]!, $0) }
                let details = today.keys.sorted().map { BalanceDetail("Latest day", Money(today[$0]!, $0)) }
                return BalanceSnapshot(balances: [], details: details, reportedConsumption: consumption, observedAt: now,
                                       source: URL(string: "https://platform.openai.com/docs/api-reference/usage/costs")!,
                                       coverage: "OpenAI Costs API totals for the last 30 days, grouped by UTC day. Costs can be reported with a delay and exclude ChatGPT subscriptions. OpenAI offers no prepaid balance endpoint.",
                                       consumptionPeriod: "Last 30 days")
            }
            if integrationID == "openrouter" {
                let body = try JSONDecoder().decode(OpenRouterResponse.self, from: data).data
                guard !body.total_credits.isNaN, !body.total_usage.isNaN,
                      body.total_credits >= 0, body.total_usage >= 0 else { throw ConnectorError.invalidResponse }
                return BalanceSnapshot(balances: [Money(body.total_credits - body.total_usage, "USD")],
                                       details: [BalanceDetail("Reported credits purchased", Money(body.total_credits, "USD"))],
                                       reportedConsumption: [Money(body.total_usage, "USD")], observedAt: now, source: source,
                                       coverage: "Provider-reported credit totals at retrieval. The endpoint supplies no daily history or cash receipts; the consumption coverage start is unknown.")
            }
            guard integrationID == "deepseek" else { throw ConnectorError.invalidResponse }
            let body = try JSONDecoder().decode(DeepSeekResponse.self, from: data)
            guard !body.balance_infos.isEmpty else { throw ConnectorError.invalidResponse }
            var balances: [Money] = []; var details: [BalanceDetail] = []
            var currencies = Set<String>()
            for info in body.balance_infos {
                guard Money.validCurrency(info.currency), currencies.insert(info.currency.uppercased()).inserted,
                      let total = Self.balanceNumber(info.total_balance),
                      let granted = Self.balanceNumber(info.granted_balance),
                      let purchased = Self.balanceNumber(info.topped_up_balance),
                      !total.isNaN, !granted.isNaN, !purchased.isNaN else { throw ConnectorError.invalidResponse }
                balances.append(Money(total, info.currency))
                details.append(BalanceDetail("Promotional balance", Money(granted, info.currency)))
                details.append(BalanceDetail("Purchased balance", Money(purchased, info.currency)))
            }
            return BalanceSnapshot(balances: balances, details: details, observedAt: now, source: source,
                                   coverage: "Current balances only. Historical computation and cash payments are unavailable. Service availability: \(body.is_available ? "available" : "unavailable").")
        } catch let error as ConnectorError { throw error }
        catch { throw ConnectorError.invalidResponse }
    }
    private static func balanceNumber(_ string: String) -> Decimal? {
        guard string.count <= 30, string.range(of: #"^-?[0-9]+(\.[0-9]{1,12})?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: string, locale: Locale(identifier: "en_US_POSIX"))
    }
    private struct OpenRouterResponse: Decodable {
        struct Credits: Decodable { let total_credits: Decimal; let total_usage: Decimal }
        let data: Credits
    }
    private struct DeepSeekResponse: Decodable {
        struct Balance: Decodable { let currency: String; let total_balance: String; let granted_balance: String; let topped_up_balance: String }
        let is_available: Bool; let balance_infos: [Balance]
    }
}

// Never forward an entered credential to a redirect destination, even on the same host.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct GitHubFetchResult {
    public var releases: [ReleaseItem]?
    public var etag: String?
    public var retryAfter: Date
    public init(releases: [ReleaseItem]?, etag: String?, retryAfter: Date) {
        self.releases = releases; self.etag = etag; self.retryAfter = retryAfter
    }
}
public struct GitHubClient {
    private let session: URLSession
    public init(session: URLSession = BalanceClient.privateSession()) { self.session = session }
    public func fetch(_ repository: WatchedRepository, now: Date = .now) async throws -> GitHubFetchResult {
        guard let slug = WatchedRepository.parseSlug(repository.slug) else { throw ValidationError.message("Enter a public repository as owner/name.") }
        // One bounded page gives a consistent conditional cache for the latest 50 releases.
        let url = URL(string: "https://api.github.com/repos/\(slug)/releases?per_page=50&page=1")!
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Unifai-Local-Prototype", forHTTPHeaderField: "User-Agent")
        if let etag = repository.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ConnectorError.invalidResponse }
        if http.statusCode == 304 {
            guard repository.etag != nil else { throw ConnectorError.invalidResponse }
            return .init(releases: nil, etag: repository.etag, retryAfter: now.addingTimeInterval(1800))
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            let retryHeader = http.value(forHTTPHeaderField: "Retry-After") ?? ""
            let seconds = Double(retryHeader).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 0
            let retryDate = formatter.date(from: retryHeader) ?? now.addingTimeInterval(seconds)
            let resetSeconds = Double(http.value(forHTTPHeaderField: "X-RateLimit-Reset") ?? "").flatMap { $0.isFinite ? $0 : nil } ?? 0
            throw ConnectorError.retryAt(max(now.addingTimeInterval(1800), max(retryDate, Date(timeIntervalSince1970: resetSeconds))))
        }
        guard http.statusCode == 200 else { throw ConnectorError.unavailable(http.statusCode) }
        return .init(releases: try Self.decode(data), etag: http.value(forHTTPHeaderField: "ETag"), retryAfter: now.addingTimeInterval(1800))
    }
    public static func decode(_ data: Data) throws -> [ReleaseItem] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let rows = try decoder.decode([ReleaseResponse].self, from: data)
            guard rows.count <= 50, Set(rows.map(\.id)).count == rows.count else { throw ConnectorError.invalidResponse }
            return try rows.filter { !$0.draft }.map { item in
                guard item.html_url.scheme == "https", item.html_url.host == "github.com",
                      item.html_url.user == nil, item.html_url.password == nil,
                      item.html_url.port == nil || item.html_url.port == 443 else { throw ConnectorError.invalidResponse }
                return ReleaseItem(id: item.id, title: item.name?.isEmpty == false ? item.name! : item.tag_name,
                                   tag: item.tag_name, url: item.html_url, publishedAt: item.published_at, prerelease: item.prerelease,
                                   summary: ReleaseRelevance.summary(fromMarkdown: item.body))
            }
        } catch { throw ConnectorError.invalidResponse }
    }
    private struct ReleaseResponse: Decodable {
        let id: Int; let name: String?; let tag_name: String; let html_url: URL
        let published_at: Date?; let prerelease: Bool; let draft: Bool; let body: String?
    }
}

struct AnthropicCostReport: Decodable {
    struct Bucket: Decodable { let starting_at: String; let ending_at: String; let results: [Result] }
    struct Result: Decodable { let amount: String; let currency: String }
    let data: [Bucket]
}

struct OpenAICostsPage: Decodable {
    struct Bucket: Decodable {
        let start_time: Int
        let end_time: Int
        let results: [Result]
    }
    struct Result: Decodable { let amount: Amount? }
    struct Amount: Decodable { let value: Double; let currency: String }
    let data: [Bucket]
}

/// Finds command-line tools in common install locations. GUI apps do not inherit the login shell's PATH.
public enum LocalTool {
    public static func locate(_ name: String, extra: [String] = []) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "\(home)/.local/bin/\(name)", "\(home)/.npm-global/bin/\(name)",
                          "\(home)/.bun/bin/\(name)", "\(home)/.volta/bin/\(name)"] + extra
        return candidates.lazy.map { URL(fileURLWithPath: $0) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    /// Runs a tool and returns its standard output, or throws with the start of standard error.
    static func run(_ tool: URL, _ arguments: [String], timeout: TimeInterval = 30) throws -> (output: Data, error: String, status: Int32) {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = tool; process.arguments = arguments
        process.environment = environment(for: tool)
        process.standardOutput = output; process.standardError = errors; process.standardInput = FileHandle.nullDevice
        try process.run()
        var collected = Data()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { Thread.sleep(forTimeInterval: 0.05) } else { collected.append(chunk) }
        }
        if process.isRunning { process.terminate(); throw ValidationError.message("\(tool.lastPathComponent) did not answer in time.") }
        collected.append(output.fileHandleForReading.readDataToEndOfFile())
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        // Keep enough to classify: the Azure CLI puts its "az login" hint after a long error line.
        return (collected, String(message.prefix(4000)), process.terminationStatus)
    }
    static func environment(for tool: URL) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = [tool.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", environment["PATH"] ?? ""].joined(separator: ":")
        return environment
    }
}

/// A short-lived `codex app-server` process speaking its JSON-RPC protocol over stdio.
final class CodexSession {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()

    init(codex: URL) throws {
        process.executableURL = codex
        process.arguments = ["app-server"]
        process.environment = LocalTool.environment(for: codex)
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        try process.run()
        _ = try request(id: 0, method: "initialize", params: ["clientInfo": ["name": "unifai", "title": "Unifai", "version": "1"]], timeout: 25)
        try send(["method": "initialized"])
    }
    deinit { if process.isRunning { process.terminate() } }

    private func send(_ object: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0A)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    /// Reads messages until one matches, discarding others.
    private func next(until deadline: Date, matching: ([String: Any]) -> Bool) throws -> [String: Any] {
        while Date() < deadline {
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], matching(object) { return object }
            }
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { if !process.isRunning { break }; Thread.sleep(forTimeInterval: 0.05) } else { buffer.append(chunk) }
        }
        throw ValidationError.message("Codex did not answer in time. Check that codex runs in Terminal, then try again.")
    }

    func request(id: Int, method: String, params: [String: Any]? = nil, timeout: TimeInterval = 25) throws -> Data {
        var message: [String: Any] = ["id": id, "method": method]
        if let params { message["params"] = params }
        try send(message)
        let reply = try next(until: Date().addingTimeInterval(timeout)) { $0["id"] as? Int == id }
        if let error = reply["error"] as? [String: Any] {
            throw ValidationError.message("Codex returned an error: \(error["message"] as? String ?? "unknown"). Sign in again, then refresh.")
        }
        return try JSONSerialization.data(withJSONObject: reply["result"] ?? [:])
    }

    func notification(_ method: String, timeout: TimeInterval) throws -> [String: Any] {
        let message = try next(until: Date().addingTimeInterval(timeout)) { $0["method"] as? String == method && $0["id"] == nil }
        return message["params"] as? [String: Any] ?? [:]
    }
}

/// Reads the ChatGPT plan and Codex usage limits through the Codex CLI's app-server protocol.
/// Codex owns the sign-in; Unifai never sees or stores an OpenAI credential.
public struct CodexClient {
    public init() {}
    public static let source = URL(string: "https://developers.openai.com/codex/app-server")!
    public static func locate() -> URL? { LocalTool.locate("codex", extra: ["/Applications/Codex.app/Contents/Resources/codex"]) }
    static let notInstalled = ValidationError.message("Codex is not installed. Install it with brew install codex, then sign in.")

    public func fetch(now: Date = .now) async throws -> BalanceSnapshot {
        guard let codex = Self.locate() else { throw Self.notInstalled }
        let (account, limits, usage) = try await Task.detached { () throws -> (Data, Data, Data?) in
            let session = try CodexSession(codex: codex)
            let account = try session.request(id: 1, method: "account/read", params: ["refreshToken": false])
            let limits = try session.request(id: 2, method: "account/rateLimits/read")
            // Older Codex versions have no usage history; the wallet works without it.
            let usage = try? session.request(id: 3, method: "account/usage/read", timeout: 15)
            return (account, limits, usage)
        }.value
        return try Self.decode(account: account, limits: limits, usage: usage, now: now)
    }

    /// Runs Codex's own ChatGPT sign-in: Codex returns a browser URL and hosts the callback,
    /// then reports completion. The resulting login is stored by Codex, not by Unifai.
    public func signIn(openURL: @escaping @Sendable (URL) -> Void, timeout: TimeInterval = 600) async throws {
        guard let codex = Self.locate() else { throw Self.notInstalled }
        try await Task.detached {
            let session = try CodexSession(codex: codex)
            let started = try JSONSerialization.jsonObject(with: session.request(id: 1, method: "account/login/start", params: ["type": "chatgpt"])) as? [String: Any]
            guard let link = started?["authUrl"] as? String, let url = URL(string: link), url.scheme == "https" else {
                throw ValidationError.message("Codex did not return a sign-in link.")
            }
            openURL(url)
            let result = try session.notification("account/login/completed", timeout: timeout)
            guard result["success"] as? Bool == true else {
                throw ValidationError.message("ChatGPT sign-in did not finish\((result["error"] as? String).map { ": \($0)" } ?? ".")")
            }
        }.value
    }

    struct AccountResult: Decodable {
        struct Account: Decodable { let type: String; let planType: String? }
        let account: Account?
    }
    struct LimitsResult: Decodable {
        struct Window: Decodable { let usedPercent: Int; let windowDurationMins: Int?; let resetsAt: Int? }
        struct Credits: Decodable { let hasCredits: Bool; let unlimited: Bool; let balance: String? }
        struct Snapshot: Decodable { let planType: String?; let primary: Window?; let secondary: Window?; let credits: Credits?; let rateLimitReachedType: String? }
        struct ResetCredits: Decodable {
            struct Credit: Decodable { let id: String?; let status: String?; let grantedAt: Int?; let expiresAt: Int?; let title: String? }
            let availableCount: Int
            let credits: [Credit]?
        }
        let rateLimits: Snapshot
        let rateLimitResetCredits: ResetCredits?
    }
    struct UsageResult: Decodable {
        struct Bucket: Decodable { let startDate: String; let tokens: Int64 }
        struct Summary: Decodable { let lifetimeTokens: Int64? }
        let dailyUsageBuckets: [Bucket]?
        let summary: Summary?
    }

    public static func decode(account accountData: Data, limits limitsData: Data, usage usageData: Data? = nil, now: Date = .now) throws -> BalanceSnapshot {
        let account = try JSONDecoder().decode(AccountResult.self, from: accountData).account
        guard let account else { throw ValidationError.message("Codex is not signed in. Run codex login, then refresh.") }
        guard account.type == "chatgpt" else {
            throw ValidationError.message("Codex is signed in with an API key, which has no ChatGPT plan or Codex limits. Sign in with ChatGPT using codex login.")
        }
        let result: LimitsResult
        do { result = try JSONDecoder().decode(LimitsResult.self, from: limitsData) }
        catch { throw ConnectorError.invalidResponse }
        let limits = result.rateLimits
        let windows = [limits.primary, limits.secondary].compactMap { $0 }.map { window in
            AllowanceWindow(name: AllowanceWindow.name(forMinutes: window.windowDurationMins), usedPercent: max(0, min(100, window.usedPercent)),
                            windowMinutes: window.windowDurationMins, resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) })
        }
        var balances: [Money] = []
        var details: [BalanceDetail] = []
        if let credits = limits.credits, credits.hasCredits, !credits.unlimited, let text = credits.balance,
           let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN, value >= 0 {
            balances.append(Money(value, "CREDITS"))
        }
        if limits.credits?.unlimited == true { details.append(BalanceDetail("Codex credits", Money(0, "UNLIMITED"))) }
        let plan = (account.planType ?? limits.planType).map(Self.planName)
        var credits: [ResetCredit]?
        if let summary = result.rateLimitResetCredits {
            let date = { (seconds: Int?) in seconds.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
            var rows = (summary.credits ?? []).filter { ($0.status ?? "available") == "available" }
                .map { ResetCredit(id: $0.id, title: $0.title?.isEmpty == false ? $0.title! : "Free reset", grantedAt: date($0.grantedAt), expiresAt: date($0.expiresAt)) }
            // The list can be capped or missing; the count is authoritative.
            while rows.count < summary.availableCount { rows.append(ResetCredit(title: "Free reset", grantedAt: nil, expiresAt: nil)) }
            credits = Array(rows.prefix(max(0, summary.availableCount)))
        }
        let usage = usageData.flatMap { try? JSONDecoder().decode(UsageResult.self, from: $0) }
        let days = usage?.dailyUsageBuckets?.filter { $0.tokens >= 0 }.sorted { $0.startDate < $1.startDate }.suffix(120)
            .map { UsageDay(date: $0.startDate, tokens: $0.tokens) }
        return BalanceSnapshot(balances: balances, details: details, observedAt: now, source: source,
                               coverage: "Read through the Codex app on this Mac using its ChatGPT sign-in. Percentages, reset times, free resets and token history are reported by OpenAI. Subscription payments are not included.",
                               plan: plan, allowances: windows, limitReached: limits.rateLimitReachedType != nil,
                               resetCredits: credits, usageDays: days.map(Array.init), lifetimeTokens: usage?.summary?.lifetimeTokens)
    }

    static func planName(_ raw: String) -> String {
        switch raw {
        case "plus": return "ChatGPT Plus"
        case "pro": return "ChatGPT Pro"
        case "prolite": return "ChatGPT Pro Lite"
        case "promax": return "ChatGPT Pro Max"
        case "go": return "ChatGPT Go"
        case "free": return "ChatGPT Free"
        case "team": return "ChatGPT Team"
        case "business", "self_serve_business_prolite", "self_serve_business_usage_based": return "ChatGPT Business"
        case "edu", "edu_plus", "edu_pro": return "ChatGPT Edu"
        case "unknown": return "ChatGPT"
        default: return raw.hasPrefix("enterprise") || raw == "ent26" ? "ChatGPT Enterprise" : "ChatGPT \(raw.capitalized)"
        }
    }
}

/// Reads the Claude subscription plan from Claude Code's own status command (`claude auth status --json`).
/// Anthropic offers no public interface for subscription usage limits, so none are read; Claude Code's
/// stored token is never opened.
public struct ClaudeCodeClient {
    public init() {}
    public static let source = URL(string: "https://docs.anthropic.com/en/docs/claude-code/overview")!
    public static func locate() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return LocalTool.locate("claude", extra: ["\(home)/.claude/local/claude"])
    }

    public func fetch(now: Date = .now) async throws -> BalanceSnapshot {
        guard let claude = Self.locate() else {
            throw ValidationError.message("Claude Code is not installed. Install it from claude.com/claude-code, then sign in.")
        }
        let data = try await Task.detached { try Self.run(claude, ["auth", "status", "--json"]) }.value
        return try Self.decode(data, now: now)
    }

    static func run(_ tool: URL, _ arguments: [String], timeout: TimeInterval = 20) throws -> Data {
        let process = Process(), output = Pipe()
        process.executableURL = tool; process.arguments = arguments
        process.environment = LocalTool.environment(for: tool)
        process.standardOutput = output; process.standardError = FileHandle.nullDevice; process.standardInput = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate(); throw ValidationError.message("Claude Code did not answer in time.") }
        return output.fileHandleForReading.readDataToEndOfFile()
    }

    struct Status: Decodable { let loggedIn: Bool; let authMethod: String?; let subscriptionType: String? }

    public static func decode(_ data: Data, now: Date = .now) throws -> BalanceSnapshot {
        guard let status = try? JSONDecoder().decode(Status.self, from: data) else { throw ConnectorError.invalidResponse }
        guard status.loggedIn else { throw ValidationError.message("Claude Code is not signed in. Use Sign in with Claude, then refresh.") }
        guard status.authMethod == "claude.ai" else {
            throw ValidationError.message("Claude Code is using an API key rather than a Claude subscription. Sign in with your Claude account to read the plan.")
        }
        let plan: String
        switch status.subscriptionType?.lowercased() {
        case "max": plan = "Claude Max"
        case "pro": plan = "Claude Pro"
        case "team": plan = "Claude Team"
        case "enterprise": plan = "Claude Enterprise"
        case let other?: plan = "Claude \(other.capitalized)"
        case nil: plan = "Claude"
        }
        return BalanceSnapshot(balances: [], observedAt: now, source: source,
                               coverage: "Plan read from Claude Code on this Mac (claude auth status). Anthropic does not offer subscription usage limits to other apps; run /usage in Claude Code to see them.",
                               plan: plan)
    }
}

/// Estimates month-to-date Neon spend from the invoice-aligned consumption API (usage-based plans),
/// priced at Neon's published rates. Only GET requests are sent, and they never wake a compute.
public struct NeonCostClient {
    private let session: URLSession
    public init(session: URLSession = BalanceClient.privateSession()) { self.session = session }
    public static let source = URL(string: "https://neon.com/docs/introduction/usage-calculations")!
    static let api = "https://console.neon.tech/api/v2"
    static let metrics = ["compute_unit_seconds", "root_branch_bytes_month", "child_branch_bytes_month", "instant_restore_bytes_month",
                          "snapshot_storage_bytes_month", "public_network_transfer_bytes", "private_network_transfer_bytes", "extra_branches_month"]

    /// Published US dollar rates per plan, and the child branches each project includes.
    struct Rates { let compute: Decimal; let privateTransfer: Decimal; let includedChildBranches: Decimal }
    static func rates(_ plan: String) -> Rates? {
        switch plan.lowercased() {
        case "launch": return Rates(compute: Decimal(string: "0.106")!, privateTransfer: 0, includedChildBranches: 9)
        case "agent": return Rates(compute: Decimal(string: "0.106")!, privateTransfer: Decimal(string: "0.01")!, includedChildBranches: 24)
        case "scale", "enterprise": return Rates(compute: Decimal(string: "0.222")!, privateTransfer: Decimal(string: "0.01")!, includedChildBranches: 24)
        default: return nil
        }
    }

    struct Organizations: Decodable { struct Org: Decodable { let id: String; let name: String? }; let organizations: [Org] }
    struct Projects: Decodable { struct Project: Decodable { let org_id: String? }; let projects: [Project] }
    struct Page: Decodable {
        struct Metric: Decodable { let metric_name: String; let value: Decimal }
        struct Bucket: Decodable { let timeframe_start: String; let metrics: [Metric] }
        struct Period: Decodable { let period_plan: String; let consumption: [Bucket] }
        struct Project: Decodable { let project_id: String; let periods: [Period] }
        struct Pagination: Decodable { let cursor: String? }
        let projects: [Project]; let pagination: Pagination?
    }

    public func fetch(credential: String, now: Date = .now) async throws -> BalanceSnapshot {
        let (orgID, orgName) = try await organization(credential)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let monthStart = calendar.dateInterval(of: .month, for: now)!.start
        // Daily buckets round `to` down to midnight, so end at tomorrow to include today.
        var end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        var pages: [Page] = []
        var cursor: String?
        repeat {
            var items = [URLQueryItem(name: "org_id", value: orgID), URLQueryItem(name: "from", value: monthStart.ISO8601Format()),
                         URLQueryItem(name: "to", value: end.ISO8601Format()), URLQueryItem(name: "granularity", value: "daily"),
                         URLQueryItem(name: "metrics", value: Self.metrics.joined(separator: ",")), URLQueryItem(name: "limit", value: "100")]
            if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
            let (status, data) = try await get("/consumption_history/v2/projects", items, credential)
            if status == 406, end > now, pages.isEmpty { end = now; continue }
            switch status {
            case 200..<300: break
            case 401: throw ConnectorError.authorization
            case 403: throw ValidationError.message("Neon's usage API needs a usage-based plan (Launch or higher). The Free plan has no charges to track.")
            case 429: throw ConnectorError.rateLimited
            default: throw ConnectorError.unavailable(status)
            }
            guard let page = try? JSONDecoder().decode(Page.self, from: data) else { throw ConnectorError.invalidResponse }
            pages.append(page)
            cursor = page.projects.count == 100 ? page.pagination?.cursor : nil
        } while cursor != nil && pages.count < 10
        return try Self.price(pages, organization: orgName, now: now)
    }

    /// The organization the key belongs to: a personal key's only organization, or an organization key's own.
    func organization(_ credential: String) async throws -> (String, String?) {
        let (status, data) = try await get("/users/me/organizations", [], credential)
        if (200..<300).contains(status) {
            guard let orgs = try? JSONDecoder().decode(Organizations.self, from: data).organizations else { throw ConnectorError.invalidResponse }
            guard orgs.count == 1 else {
                throw ValidationError.message(orgs.isEmpty ? "This Neon key has no organization." :
                    "This Neon key can see \(orgs.count) organizations. Create an organization API key in the one you want to track (Organization settings > API keys).")
            }
            return (orgs[0].id, orgs[0].name)
        }
        if status == 429 { throw ConnectorError.rateLimited }
        // Organization keys are not a user; their projects name the organization.
        let (projectStatus, projectData) = try await get("/projects", [URLQueryItem(name: "limit", value: "1")], credential)
        guard (200..<300).contains(projectStatus) else { throw projectStatus == 401 || projectStatus == 403 ? ConnectorError.authorization : ConnectorError.unavailable(projectStatus) }
        guard let org = (try? JSONDecoder().decode(Projects.self, from: projectData))?.projects.first?.org_id else {
            throw ValidationError.message("No Neon projects were found for this key.")
        }
        return (org, nil)
    }

    private func get(_ path: String, _ items: [URLQueryItem], _ credential: String) async throws -> (Int, Data) {
        var components = URLComponents(string: Self.api + path)!
        if !items.isEmpty { components.queryItems = items }
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ConnectorError.invalidResponse }
        return (response.statusCode, data)
    }

    /// Converts raw usage to dollars the way Neon's invoice does: CU-seconds to CU-hours, byte-months to
    /// GB-months, 500 GB of public transfer per project and the included child branches per hour free.
    static func price(_ pages: [Page], organization: String?, now: Date) throws -> BalanceSnapshot {
        let gb = Decimal(1_000_000_000)
        var lines: [String: Decimal] = [:]
        var perDay: [String: Decimal] = [:]
        var plans = Set<String>()
        var projects = 0
        for project in pages.flatMap(\.projects) {
            projects += 1
            var publicBytes: Decimal = 0
            for period in project.periods {
                guard let rates = rates(period.period_plan) else { throw ValidationError.message("Neon plan \(period.period_plan) is not priced by Unifai yet.") }
                plans.insert(period.period_plan.lowercased())
                for bucket in period.consumption {
                    var value: [String: Decimal] = [:]
                    for metric in bucket.metrics {
                        guard !metric.value.isNaN, metric.value >= 0 else { throw ConnectorError.invalidResponse }
                        value[metric.metric_name, default: 0] += metric.value
                    }
                    let freeBranchHours = rates.includedChildBranches * 24
                    let costs: [(String, Decimal)] = [
                        ("Compute", (value["compute_unit_seconds"] ?? 0) / 3600 * rates.compute),
                        ("Storage", ((value["root_branch_bytes_month"] ?? 0) + (value["child_branch_bytes_month"] ?? 0)) / gb * Decimal(string: "0.35")!),
                        ("Instant restore", (value["instant_restore_bytes_month"] ?? 0) / gb * Decimal(string: "0.20")!),
                        ("Snapshots", (value["snapshot_storage_bytes_month"] ?? 0) / gb * Decimal(string: "0.09")!),
                        ("Private transfer", (value["private_network_transfer_bytes"] ?? 0) / gb * rates.privateTransfer),
                        ("Extra branches", max(0, (value["extra_branches_month"] ?? 0) - freeBranchHours) / 744 * Decimal(string: "1.50")!)
                    ]
                    let day = String(bucket.timeframe_start.prefix(10))
                    for (name, cost) in costs where cost > 0 { lines[name, default: 0] += cost; perDay[day, default: 0] += cost }
                    publicBytes += value["public_network_transfer_bytes"] ?? 0
                }
            }
            let billable = max(0, publicBytes / gb - 500) * Decimal(string: "0.10")!
            if billable > 0 { lines["Public transfer", default: 0] += billable }
        }
        let total = lines.values.reduce(0, +)
        let services = lines.sorted { $0.value > $1.value }.map { CostLine(name: $0.key, cost: Money($0.value.rounded2, "USD")) }
        let plan = plans.count == 1 ? plans.first! : nil
        let owner = organization.map { " in \($0)" } ?? ""
        var snapshot = BalanceSnapshot(balances: [], details: services.prefix(3).map { BalanceDetail($0.name, $0.cost) },
                                       reportedConsumption: [Money(total.rounded2, "USD")], observedAt: now, source: source,
                                       coverage: "Estimated month-to-date cost for \(projects) project\(projects == 1 ? "" : "s")\(owner), from Neon's usage API priced at published \(plan?.capitalized ?? "plan") rates. Usage updates about every 15 minutes. Neon bills at the end of the month; taxes and credits are not included.",
                                       plan: plan.map { "Neon \($0.capitalized)" }, consumptionPeriod: "This month")
        snapshot.services = services.isEmpty ? nil : services
        snapshot.dailyCosts = perDay.isEmpty ? nil : perDay.keys.sorted().map { DailyCost(day: $0, amount: perDay[$0]!.rounded2) }
        return snapshot
    }
}

/// Reads month-to-date Azure spend through the Azure CLI (`az rest` to the Cost Management query API).
/// The CLI owns the sign-in; Unifai never sees an Azure token. Only read-only queries are sent.
public struct AzureCostClient {
    public init() {}
    public static let source = URL(string: "https://learn.microsoft.com/en-us/rest/api/cost-management/query/usage")!
    public static func locate() -> URL? { LocalTool.locate("az") }

    struct Subscription: Decodable { let id: String; let name: String }

    /// Optional detail beyond the totals: per-resource costs, the resource list, VM power states and
    /// Foundry model deployments. Any of these can fail (permissions, throttling) without failing the wallet.
    struct Extras {
        var resourceCosts: [Data] = []
        var resources: [Data] = []
        var machines: [Data] = []
        var deployments: [String: Data] = [:]
        var resourceListRead = false
    }

    public func fetch(now: Date = .now) async throws -> BalanceSnapshot {
        guard let az = Self.locate() else { throw ValidationError.message("The Azure CLI is not installed. Install it with brew install azure-cli, run az login, then refresh.") }
        let (results, extras) = try await Task.detached { () throws -> ([(String, Data)], Extras) in
            let list = try LocalTool.run(az, ["account", "list", "--query", "[?state=='Enabled'].{id:id,name:name}", "-o", "json", "--only-show-errors"], timeout: 60)
            guard list.status == 0 else { throw Self.cliError(list.error) }
            let subscriptions = (try? JSONDecoder().decode([Subscription].self, from: list.output)) ?? []
            guard !subscriptions.isEmpty else { throw ValidationError.message("No enabled Azure subscriptions. Run az login with the account that owns them, then refresh.") }
            var extras = Extras()
            // One daily query covers both this month's total and the spike check, since Cost Management
            // allows only a few queries per minute per scope.
            let results = try subscriptions.prefix(10).flatMap { subscription -> [(String, Data)] in
                let pages = try Self.query(az, subscription: subscription.id, body: Self.dailyQuery(now: now), required: true).map { (subscription.name, $0) }
                Thread.sleep(forTimeInterval: 1.5)
                extras.resourceCosts += (try? Self.query(az, subscription: subscription.id, body: Self.resourceQuery, required: false)) ?? []
                Self.inventory(az, subscription: subscription.id, into: &extras)
                return pages
            }
            return (results, extras)
        }.value
        var snapshot = try Self.decode(results, now: now)
        snapshot.resources = Self.resources(extras, currency: snapshot.reportedConsumption.max { $0.amount < $1.amount }?.currency ?? "USD")
        if snapshot.resources?.isEmpty == true { snapshot.resources = nil }
        return snapshot
    }

    /// Runs one Cost Management query, following up to four pages, retrying once when throttled.
    static func query(_ az: URL, subscription: String, body: String, required: Bool) throws -> [Data] {
        var url: String? = "https://management.azure.com/subscriptions/\(subscription)/providers/Microsoft.CostManagement/query?api-version=2023-11-01"
        var pages: [Data] = []
        while let next = url, pages.count < 4 {
            let arguments = ["rest", "--method", "post", "--url", next, "--body", body, "--only-show-errors"]
            var result = try LocalTool.run(az, arguments, timeout: 90)
            if result.status != 0, result.error.contains("429") {
                Thread.sleep(forTimeInterval: 12)
                result = try LocalTool.run(az, arguments, timeout: 90)
            }
            guard result.status == 0 else { throw Self.cliError(result.error) }
            pages.append(result.output)
            url = (try? JSONDecoder().decode(QueryResult.self, from: result.output))?.properties.nextLink
                .flatMap { URL(string: $0)?.host == "management.azure.com" ? $0 : nil }
        }
        return pages
    }

    /// Resources, VM power states and Foundry deployments, read with ordinary ARM list calls.
    static func inventory(_ az: URL, subscription: String, into extras: inout Extras) {
        let listQuery = "[].{id:id,name:name,type:type,location:location,resourceGroup:resourceGroup,sku:sku.name}"
        guard let list = try? LocalTool.run(az, ["resource", "list", "--subscription", subscription, "--query", listQuery, "-o", "json", "--only-show-errors"], timeout: 90),
              list.status == 0 else { return }
        extras.resources.append(list.output)
        extras.resourceListRead = true
        let items = (try? JSONDecoder().decode([ListedResource].self, from: list.output)) ?? []
        if items.contains(where: { $0.type.lowercased() == "microsoft.compute/virtualmachines" }),
           let machines = try? LocalTool.run(az, ["vm", "list", "-d", "--subscription", subscription, "--query", "[].{id:id,power:powerState,size:hardwareProfile.vmSize}", "-o", "json", "--only-show-errors"], timeout: 120),
           machines.status == 0 {
            extras.machines.append(machines.output)
        }
        let deploymentQuery = "[].{name:name,model:properties.model.name,version:properties.model.version,sku:sku.name,capacity:sku.capacity}"
        for account in items.filter({ $0.type.lowercased() == "microsoft.cognitiveservices/accounts" }).prefix(10) {
            guard let group = account.resourceGroup,
                  let result = try? LocalTool.run(az, ["cognitiveservices", "account", "deployment", "list", "-g", group, "-n", account.name, "--subscription", subscription,
                                                       "--query", deploymentQuery, "-o", "json", "--only-show-errors"], timeout: 60),
                  result.status == 0 else { continue }
            extras.deployments[account.id.lowercased()] = result.output
        }
    }

    /// This month's cost per resource and meter.
    static let resourceQuery = #"{"type":"ActualCost","timeframe":"MonthToDate","dataset":{"granularity":"None","aggregation":{"totalCost":{"name":"Cost","function":"Sum"}},"grouping":[{"type":"Dimension","name":"ResourceId"},{"type":"Dimension","name":"Meter"}]}}"#

    struct ListedResource: Decodable { let id: String; let name: String; let type: String; let location: String?; let resourceGroup: String?; let sku: String? }
    struct Machine: Decodable { let id: String; let power: String?; let size: String? }
    struct Deployment: Decodable { let name: String; let model: String?; let version: String?; let sku: String?; let capacity: Int? }

    /// Joins per-resource costs with the resource list, VM states and model deployments. Resources that
    /// cost money this month but no longer exist are kept and marked Deleted.
    static func resources(_ extras: Extras, currency: String) -> [CloudResource] {
        var costs: [String: (total: Decimal, meters: [String: Decimal])] = [:]
        for page in extras.resourceCosts {
            guard let query = try? JSONDecoder().decode(QueryResult.self, from: page) else { continue }
            let names = query.properties.columns.map(\.name)
            guard let cost = names.firstIndex(where: { $0 == "Cost" || $0 == "PreTaxCost" || $0 == "CostUSD" }),
                  let id = names.firstIndex(of: "ResourceId"), let code = names.firstIndex(of: "Currency") else { continue }
            let meter = names.firstIndex(of: "Meter")
            for row in query.properties.rows where row.count > max(cost, id, code, meter ?? 0) {
                guard let value = row[cost].number, value.isFinite, row[code].text.uppercased() == currency else { continue }
                let key = row[id].text.lowercased()
                guard !key.isEmpty else { continue }
                let amount = Decimal(string: String(format: "%.6f", value)) ?? Decimal(value)
                costs[key, default: (0, [:])].total += amount
                if let meter { costs[key, default: (0, [:])].meters[row[meter].text.isEmpty ? "Other" : row[meter].text, default: 0] += amount }
            }
        }
        let listed = extras.resources.flatMap { (try? JSONDecoder().decode([ListedResource].self, from: $0)) ?? [] }
        let machines = Dictionary(extras.machines.flatMap { (try? JSONDecoder().decode([Machine].self, from: $0)) ?? [] }.map { ($0.id.lowercased(), $0) },
                                  uniquingKeysWith: { first, _ in first })
        var result: [String: CloudResource] = [:]
        for item in listed {
            let key = item.id.lowercased()
            let machine = machines[key]
            let deployments = extras.deployments[key].flatMap { try? JSONDecoder().decode([Deployment].self, from: $0) }?
                .map { ModelDeployment(name: $0.name, model: $0.model ?? $0.name, version: $0.version, sku: $0.sku, capacity: $0.capacity) }
            result[key] = CloudResource(id: key, name: item.name, type: item.type.lowercased(), group: item.resourceGroup ?? Self.part(of: key, after: "resourcegroups") ?? "",
                                        location: item.location, cost: nil, meters: [], state: machine.flatMap { Self.powerState($0.power) },
                                        size: machine?.size ?? item.sku, models: deployments)
        }
        for (key, value) in costs {
            var resource = result[key] ?? CloudResource(id: key, name: key.split(separator: "/").last.map(String.init) ?? key, type: Self.type(of: key),
                                                       group: Self.part(of: key, after: "resourcegroups") ?? "", location: nil, cost: nil, meters: [],
                                                       state: extras.resourceListRead ? "Deleted" : nil)
            resource.cost = Money(value.total.rounded2, currency)
            resource.meters = value.meters.sorted { $0.value > $1.value }.prefix(6).map { CostLine(name: $0.key, cost: Money($0.value.rounded2, currency)) }
            result[key] = resource
        }
        return result.values.sorted {
            let a = $0.cost?.amount ?? -1, b = $1.cost?.amount ?? -1
            return a != b ? a > b : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }.prefix(80).map { $0 }
    }

    static func powerState(_ raw: String?) -> String? {
        guard let raw = raw?.lowercased() else { return nil }
        if raw.contains("running") { return "Running" }
        if raw.contains("deallocat") { return "Deallocated" }
        if raw.contains("stopped") { return "Stopped" }
        if raw.contains("starting") { return "Starting" }
        return raw.replacingOccurrences(of: "vm ", with: "").capitalized
    }

    static func part(of id: String, after segment: String) -> String? {
        let parts = id.split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(where: { $0.lowercased() == segment }), parts.indices.contains(index + 1) else { return nil }
        return parts[index + 1]
    }

    /// "microsoft.compute/virtualmachines" from a resource ID.
    static func type(of id: String) -> String {
        let parts = id.lowercased().split(separator: "/").map(String.init)
        guard let index = parts.lastIndex(of: "providers"), parts.indices.contains(index + 2) else { return "unknown" }
        return "\(parts[index + 1])/\(parts[index + 2])"
    }

    static func cliError(_ message: String) -> Error {
        // Entra ID asks for multi-factor or interactive sign-in (AADSTS50076, 50079, 50158 and similar).
        if message.contains("AADSTS50076") || message.contains("AADSTS50079") || message.contains("AADSTS50158")
            || message.localizedCaseInsensitiveContains("multi-factor") || message.localizedCaseInsensitiveContains("interaction_required") {
            return ValidationError.message("Azure needs you to sign in again with multi-factor authentication. Click Sign In (or run az login in Terminal), then refresh.")
        }
        if message.localizedCaseInsensitiveContains("az login") || message.localizedCaseInsensitiveContains("expired") {
            return ValidationError.message("The Azure CLI sign-in has expired. Run az login in Terminal, then refresh.")
        }
        if message.contains("429") || message.localizedCaseInsensitiveContains("throttl") { return ConnectorError.rateLimited }
        if message.localizedCaseInsensitiveContains("AuthorizationFailed") || message.contains("403") {
            return ValidationError.message("Azure refused the cost query. The signed-in account needs Cost Management Reader (or Reader) on the subscription.")
        }
        return ValidationError.message("The Azure cost query failed. Check that az works in Terminal, then refresh.")
    }

    /// Daily actual cost per service from 35 days ago through today.
    static func dailyQuery(now: Date) -> String {
        let from = Self.day.string(from: now.addingTimeInterval(-35 * 86400))
        let to = Self.day.string(from: now)
        return #"{"type":"ActualCost","timeframe":"Custom","timePeriod":{"from":"\#(from)T00:00:00Z","to":"\#(to)T23:59:59Z"},"dataset":{"granularity":"Daily","aggregation":{"totalCost":{"name":"Cost","function":"Sum"}},"grouping":[{"type":"Dimension","name":"ServiceName"}]}}"#
    }
    static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    struct QueryResult: Decodable {
        struct Properties: Decodable {
            struct Column: Decodable { let name: String }
            let columns: [Column]
            let rows: [[CostValue]]
            let nextLink: String?
        }
        let properties: Properties
    }
    enum CostValue: Decodable {
        case number(Double), text(String)
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(Double.self) { self = .number(value) } else { self = .text((try? container.decode(String.self)) ?? "") }
        }
        var number: Double? { if case .number(let value) = self { return value }; return nil }
        var text: String { switch self { case .number(let value): return String(value); case .text(let value): return value } }
    }

    /// Sums this month's cost per currency and service. Daily rows (with UsageDate) before this month
    /// only feed the spike check.
    public static func decode(_ results: [(String, Data)], now: Date = .now) throws -> BalanceSnapshot {
        var totals: [String: Decimal] = [:]
        var services: [String: [String: Decimal]] = [:]
        var daily: [String: [String: [String: Decimal]]] = [:] // currency -> service -> day -> cost
        let monthStart = String(Self.day.string(from: now).prefix(7)) + "-01"
        for (_, data) in results {
            guard let query = try? JSONDecoder().decode(QueryResult.self, from: data) else { throw ConnectorError.invalidResponse }
            let names = query.properties.columns.map(\.name)
            guard let cost = names.firstIndex(where: { $0 == "Cost" || $0 == "PreTaxCost" || $0 == "CostUSD" }),
                  let currency = names.firstIndex(of: "Currency") else { throw ConnectorError.invalidResponse }
            let service = names.firstIndex(of: "ServiceName")
            let usageDate = names.firstIndex(of: "UsageDate")
            for row in query.properties.rows where row.count > max(cost, currency, service ?? 0, usageDate ?? 0) {
                guard let value = row[cost].number, value.isFinite else { continue }
                let code = row[currency].text.uppercased()
                guard Money.validCurrency(code) else { throw ConnectorError.invalidResponse }
                let amount = Decimal(string: String(format: "%.6f", value)) ?? Decimal(value)
                let name = service.map { row[$0].text.isEmpty ? "Other" : row[$0].text } ?? "Other"
                if let usageDate {
                    guard let day = Self.usageDay(row[usageDate]) else { continue }
                    daily[code, default: [:]][name, default: [:]][day, default: 0] += amount
                    if day < monthStart { continue }
                }
                totals[code, default: 0] += amount
                if service != nil { services[code, default: [:]][name, default: 0] += amount }
            }
        }
        if totals.isEmpty { totals["USD"] = 0 }
        let primary = totals.max { $0.value < $1.value }!.key
        let top = (services[primary] ?? [:]).sorted { $0.value > $1.value }.prefix(3)
            .map { BalanceDetail($0.key.isEmpty ? "Other" : $0.key, Money($0.value, primary)) }
        let count = Set(results.map(\.0)).count
        let anomalies = daily.flatMap { code, byService in
            let earliest = byService.values.flatMap(\.keys).min()
            return byService.compactMap { name, days in spike(service: name, days: days, currency: code, now: now, earliest: earliest) }
        }.sorted { $0.amount.amount > $1.amount.amount }
        var snapshot = BalanceSnapshot(balances: [], details: Array(top), reportedConsumption: totals.keys.sorted().map { Money(totals[$0]!, $0) },
                               observedAt: now, source: source,
                               coverage: "Month-to-date actual cost from Azure Cost Management for \(count) enabled subscription\(count == 1 ? "" : "s"), read through the Azure CLI. Costs can lag by several hours and exclude credits, invoices and taxes.",
                               consumptionPeriod: "This month", anomalies: daily.isEmpty ? nil : anomalies)
        let allServices = (services[primary] ?? [:]).sorted { $0.value > $1.value }.map { CostLine(name: $0.key, cost: Money($0.value.rounded2, primary)) }
        snapshot.services = allServices.isEmpty ? nil : allServices
        var perDay: [String: Decimal] = [:]
        for days in (daily[primary] ?? [:]).values { for (day, amount) in days { perDay[day, default: 0] += amount } }
        snapshot.dailyCosts = perDay.isEmpty ? nil : perDay.keys.sorted().map { DailyCost(day: $0, amount: perDay[$0]!.rounded2) }
        return snapshot
    }

    static func usageDay(_ value: CostValue) -> String? {
        let digits = value.number.map { String(Int($0)) } ?? value.text.filter(\.isNumber)
        guard digits.count >= 8 else { return nil }
        let text = String(digits.prefix(8))
        return "\(text.prefix(4))-\(text.dropFirst(4).prefix(2))-\(text.dropFirst(6).prefix(2))"
    }

    /// The most recent complete day (before today, within the last three days) against the median of the
    /// seven days before it. A spike is at least double the usual and at least 1.00 more. A service that cost
    /// nothing that week but at least 1.00 now is new spend, flagged only when the account has older history.
    static func spike(service: String, days: [String: Decimal], currency: String, now: Date, earliest: String?) -> CostAnomaly? {
        let today = Self.day.string(from: now), recent = Self.day.string(from: now.addingTimeInterval(-3 * 86400))
        guard let latest = days.keys.filter({ $0 < today }).max(), latest >= recent, let amount = days[latest], amount >= 1,
              let latestDate = Self.day.date(from: latest) else { return nil }
        let prior = (1...7).map { Self.day.string(from: latestDate.addingTimeInterval(-Double($0) * 86400)) }
        let window = prior.map { days[$0] ?? 0 }.sorted()
        let median = window[3]
        if window.allSatisfy({ $0 == 0 }) {
            guard let earliest, earliest <= prior.last! else { return nil }
            return CostAnomaly(service: service, day: latest, amount: Money(amount.rounded2, currency), typical: Money(0, currency))
        }
        guard amount >= median * 2, amount - median >= 1 else { return nil }
        return CostAnomaly(service: service, day: latest, amount: Money(amount.rounded2, currency), typical: Money(median.rounded2, currency))
    }
}

/// Reads an xAI Developer Console team's prepaid credit balance and returned ledger changes through
/// the xAI Management API (`GET /v1/billing/teams/{team_id}/prepaid/balance`).
/// Values are in USD cents with ledger sign: negative values represent available credit / top-ups,
/// and positive values represent usage deductions or overdrawn amounts.
public struct XAIBillingClient {
    private let session: URLSession
    public init(session: URLSession = BalanceClient.privateSession()) { self.session = session }
    public static let source = URL(string: "https://console.x.ai")!

    struct CentsValue: Decodable {
        let cents: Decimal
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.count <= 30,
                      trimmed.range(of: #"^-?[0-9]+(\.[0-9]{1,6})?$"#, options: .regularExpression) != nil,
                      let parsed = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")),
                      !parsed.isNaN else { throw ConnectorError.invalidResponse }
                cents = parsed
            } else if let number = try? container.decode(Decimal.self), !number.isNaN {
                cents = number
            } else {
                throw ConnectorError.invalidResponse
            }
        }
    }

    struct BalanceResponse: Decodable {
        struct Amount: Decodable { let val: CentsValue }
        struct Change: Decodable {
            let changeOrigin: String?
            let topupStatus: String?
            let amount: Amount?
        }
        let total: Amount
        let changes: [Change]?
    }

    public func fetch(credential: String, now: Date = .now) async throws -> BalanceSnapshot {
        let key = try ScopedToken.decode(credential, integration: "xai")
        var components = URLComponents()
        components.scheme = "https"; components.host = "management-api.x.ai"
        components.path = "/v1/billing/teams/\(key.scope)/prepaid/balance"
        guard let url = components.url else { throw ConnectorError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ConnectorError.invalidResponse }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403:
            throw ValidationError.message("xAI refused access. Check the Team ID and make sure you entered a Management API key (console.x.ai > Settings > Management Keys), not a standard inference API key.")
        case 404:
            throw ValidationError.message("xAI did not find that team's prepaid balance. Check the Team ID in console.x.ai.")
        case 429: throw ConnectorError.rateLimited
        default: throw ConnectorError.unavailable(http.statusCode)
        }
        return try Self.decode(data, teamID: key.scope, now: now)
    }

    public static func decode(_ data: Data, teamID: String, now: Date = .now) throws -> BalanceSnapshot {
        let body: BalanceResponse
        do { body = try JSONDecoder().decode(BalanceResponse.self, from: data) }
        catch { throw ConnectorError.invalidResponse }
        let netDollars = (-body.total.val.cents / 100).rounded2
        let available = max(Decimal(0), netDollars)
        var details: [BalanceDetail] = []
        if netDollars < 0 {
            details.append(BalanceDetail("Overdrawn balance", Money(netDollars, "USD")))
        }
        var purchased: Decimal = 0
        var granted: Decimal = 0
        var spent: Decimal = 0
        for change in body.changes ?? [] {
            guard let cents = change.amount?.val.cents else { continue }
            if let status = change.topupStatus?.uppercased(), !["SUCCEEDED", "COMPLETED"].contains(status) { continue }
            switch change.changeOrigin?.uppercased() ?? "" {
            case "PURCHASE", "AUTO_PURCHASE":
                if cents < 0 { purchased += -cents / 100 }
            case "FREE", "PROMO", "PROMOTIONAL", "GRANT", "MANUAL":
                if cents < 0 { granted += -cents / 100 }
            case "SPEND", "USAGE":
                if cents > 0 { spent += cents / 100 }
            default: break
            }
        }
        if purchased > 0 { details.append(BalanceDetail("Reported credits purchased", Money(purchased.rounded2, "USD"))) }
        if granted > 0 { details.append(BalanceDetail("Promotional balance", Money(granted.rounded2, "USD"))) }
        var snapshot = BalanceSnapshot(
            balances: [Money(available, "USD")],
            details: details,
            reportedConsumption: spent > 0 ? [Money(spent.rounded2, "USD")] : [],
            observedAt: now,
            source: source,
            coverage: "xAI Developer Console prepaid credit balance (USD) via the Management API. Ledger cents are converted to dollars; reported purchases and spend reflect entries returned in the balance ledger. Grok consumer subscriptions are billed separately.",
            consumptionPeriod: spent > 0 ? "Returned ledger" : nil
        )
        snapshot.providerScope = "xai:\(teamID.lowercased())"
        return snapshot
    }
}

/// Reads Fireworks AI month-to-date billing summary (`GET /v1/accounts/{account_id}/billing/summary`),
/// decoding Google-style `{currencyCode, units, nanos}` money objects into accruing spend, service breakdown and daily costs.
public struct FireworksBillingClient {
    private let session: URLSession
    public init(session: URLSession = BalanceClient.privateSession()) { self.session = session }
    public static let source = URL(string: "https://fireworks.ai/account/billing")!

    struct ProtoMoney: Decodable {
        let currencyCode: String?
        let units: Decimal
        let nanos: Decimal
        enum CodingKeys: String, CodingKey { case currencyCode, units, nanos }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            currencyCode = try c.decodeIfPresent(String.self, forKey: .currencyCode)
            func decodeNumber(_ key: CodingKeys) throws -> Decimal {
                if !c.contains(key) || (try? c.decodeNil(forKey: key)) == true { return 0 }
                if let num = try? c.decode(Decimal.self, forKey: key), !num.isNaN { return num }
                if let str = try? c.decode(String.self, forKey: key),
                   str.range(of: #"^-?[0-9]+$"#, options: .regularExpression) != nil,
                   let parsed = Decimal(string: str, locale: Locale(identifier: "en_US_POSIX")), !parsed.isNaN { return parsed }
                throw ConnectorError.invalidResponse
            }
            units = try decodeNumber(.units)
            nanos = try decodeNumber(.nanos)
        }
        var decimalAmount: Decimal { units + nanos / Decimal(1_000_000_000) }
    }

    struct SummaryResponse: Decodable {
        struct Bucket: Decodable { let startTime: String; let cost: ProtoMoney? }
        struct LineItem: Decodable {
            let category: String?
            let billingCategory: String?
            let groupingValue: String?
            let description: String?
            let totalCost: ProtoMoney?
            let usageBuckets: [Bucket]?
        }
        let lineItems: [LineItem]?
    }

    public func fetch(credential: String, now: Date = .now) async throws -> BalanceSnapshot {
        let key = try ScopedToken.decode(credential, integration: "fireworks")
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let monthStart = calendar.dateInterval(of: .month, for: now)!.start
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        var components = URLComponents()
        components.scheme = "https"; components.host = "api.fireworks.ai"
        components.path = "/v1/accounts/\(key.scope)/billing/summary"
        components.queryItems = [
            URLQueryItem(name: "startTime", value: monthStart.ISO8601Format()),
            URLQueryItem(name: "endTime", value: tomorrow.ISO8601Format()),
            URLQueryItem(name: "granularity", value: "DAILY")
        ]
        guard let url = components.url else { throw ConnectorError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ConnectorError.invalidResponse }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403:
            throw ValidationError.message("Fireworks refused access. Check your Account ID and API key.")
        case 404:
            throw ValidationError.message("Fireworks did not find that Account ID. Check the Account ID in your Fireworks console.")
        case 429: throw ConnectorError.rateLimited
        default: throw ConnectorError.unavailable(http.statusCode)
        }
        return try Self.decode(data, accountID: key.scope, now: now)
    }

    public static func decode(_ data: Data, accountID: String, now: Date = .now) throws -> BalanceSnapshot {
        let body: SummaryResponse
        do { body = try JSONDecoder().decode(SummaryResponse.self, from: data) }
        catch { throw ConnectorError.invalidResponse }
        var totals: [String: Decimal] = [:]
        var services: [String: [String: Decimal]] = [:]
        var daily: [String: [String: Decimal]] = [:]
        for item in body.lineItems ?? [] {
            guard let cost = item.totalCost else { continue }
            let currency = (cost.currencyCode ?? "USD").uppercased()
            guard Money.validCurrency(currency) else { throw ConnectorError.invalidResponse }
            let amount = cost.decimalAmount
            guard !amount.isNaN, amount >= 0 else { throw ConnectorError.invalidResponse }
            totals[currency, default: 0] += amount
            let rawName = item.groupingValue ?? item.category ?? item.description ?? item.billingCategory ?? "Usage"
            let label = rawName.components(separatedBy: "/models/").last ?? rawName
            services[currency, default: [:]][label, default: 0] += amount
            for bucket in item.usageBuckets ?? [] {
                guard let bucketCost = bucket.cost else { continue }
                let dayKey = String(bucket.startTime.prefix(10))
                guard dayKey.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { continue }
                let dayAmount = bucketCost.decimalAmount
                guard !dayAmount.isNaN, dayAmount >= 0 else { throw ConnectorError.invalidResponse }
                daily[currency, default: [:]][dayKey, default: 0] += dayAmount
            }
        }
        if totals.isEmpty { totals["USD"] = 0 }
        let primary = totals.max { $0.value < $1.value }!.key
        let allServices = (services[primary] ?? [:]).filter { $0.value > 0 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { CostLine(name: $0.key, cost: Money($0.value.rounded2, primary)) }
        let top = allServices.prefix(3).map { BalanceDetail($0.name, $0.cost) }
        var snapshot = BalanceSnapshot(
            balances: [],
            details: Array(top),
            reportedConsumption: totals.keys.sorted().map { Money(totals[$0]!.rounded2, $0) },
            observedAt: now,
            source: source,
            coverage: "Month-to-date billed summary from Fireworks AI (UTC). Invoices and settled payments remain separate until imported.",
            consumptionPeriod: "This month"
        )
        snapshot.services = allServices.isEmpty ? nil : allServices
        let dayMap = daily[primary] ?? [:]
        snapshot.dailyCosts = dayMap.isEmpty ? nil : dayMap.keys.sorted().map { DailyCost(day: $0, amount: dayMap[$0]!.rounded2) }
        snapshot.providerScope = "fireworks:\(accountID.lowercased())"
        return snapshot
    }
}

/// Reads Cursor Team/Enterprise billing-cycle spend (`POST https://api.cursor.com/teams/spend`)
/// using HTTP Basic Auth (`AdminKey:`). Member emails and names are discarded for privacy.
public struct CursorSpendClient {
    private let session: URLSession
    public init(session: URLSession = BalanceClient.privateSession()) { self.session = session }
    public static let source = URL(string: "https://cursor.com/dashboard?tab=billing")!

    struct Response: Decodable {
        struct Member: Decodable {
            let spendCents: Decimal?
            let overallSpendCents: Decimal?
            let fastPremiumRequests: Int?
        }
        let teamMemberSpend: [Member]
        let subscriptionCycleStart: Int64?
    }

    public func fetch(credential: String, now: Date = .now) async throws -> BalanceSnapshot {
        let url = URL(string: "https://api.cursor.com/teams/spend")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let basic = Data("\(credential):".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data("{}".utf8)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ConnectorError.invalidResponse }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403:
            throw ValidationError.message("Cursor refused the Admin API key. Live connection requires a Cursor Team or Enterprise Admin API key; for personal Pro plans, switch this wallet to Manual Records.")
        case 429: throw ConnectorError.rateLimited
        default: throw ConnectorError.unavailable(http.statusCode)
        }
        return try Self.decode(data, now: now)
    }

    public static func decode(_ data: Data, now: Date = .now) throws -> BalanceSnapshot {
        let body: Response
        do { body = try JSONDecoder().decode(Response.self, from: data) }
        catch { throw ConnectorError.invalidResponse }
        var onDemandCents: Decimal = 0
        var overallCents: Decimal = 0
        var fastRequests = 0
        for member in body.teamMemberSpend {
            if let s = member.spendCents {
                guard !s.isNaN, s >= 0 else { throw ConnectorError.invalidResponse }
                onDemandCents += s
            }
            if let o = member.overallSpendCents {
                guard !o.isNaN, o >= 0 else { throw ConnectorError.invalidResponse }
                overallCents += o
            }
            if let r = member.fastPremiumRequests, r > 0 { fastRequests += r }
        }
        let onDemand = Money((onDemandCents / 100).rounded2, "USD")
        let overall = Money((overallCents / 100).rounded2, "USD")
        let period: String
        if let startMs = body.subscriptionCycleStart {
            let start = Date(timeIntervalSince1970: TimeInterval(startMs) / 1000)
            period = "Cycle since \(start.formatted(date: .abbreviated, time: .omitted))"
        } else {
            period = "Current billing cycle"
        }
        var meters: [ProviderUsage.Meter] = [
            .init(name: "Active team members", quantity: Decimal(body.teamMemberSpend.count), unit: "members")
        ]
        if fastRequests > 0 {
            meters.append(.init(name: "Fast premium requests", quantity: Decimal(fastRequests), unit: "requests"))
        }
        var details: [BalanceDetail] = []
        if overall.amount > 0 { details.append(BalanceDetail("Overall cycle spend", overall)) }
        let note = "Aggregated Cursor Team spend from the Admin API. Member identities are not stored. Kept separate from settled payment totals; import invoices or record renewals for cash paid."
        var snapshot = BalanceSnapshot(balances: [], observedAt: now, source: source, coverage: note)
        snapshot.providerUsage = ProviderUsage(period: period, costLabel: "On-demand spend", costs: [onDemand],
                                               meters: meters, details: details, note: note)
        return snapshot
    }
}

/// Reads Together AI month-to-date billing usage (`GET https://api.together.ai/v1/billing/usage`).
public struct TogetherBillingClient {
    private let session: URLSession
    public init(session: URLSession = BalanceClient.privateSession()) { self.session = session }
    public static let source = URL(string: "https://api.together.ai/settings/billing")!

    struct Page: Decodable {
        struct Window: Decodable {
            struct LineItem: Decodable {
                struct AppliedCredit: Decodable { let type: String? }
                let product_name: String?
                let cost: String?
                let applied_credit: AppliedCredit?
            }
            let date: String?
            let start_time: String?
            let line_items: [LineItem]?
        }
        let organization_id: String?
        let billing_period: String?
        let currency: String?
        let data: [Window]?
        let next_cursor: String?
    }

    public func fetch(credential: String, now: Date = .now) async throws -> BalanceSnapshot {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let comps = utc.dateComponents([.year, .month], from: now)
        let month = String(format: "%04d-%02d", comps.year ?? 2026, comps.month ?? 1)
        var pages: [Data] = []
        var cursor: String?
        for _ in 0..<8 {
            var components = URLComponents(string: "https://api.together.ai/v1/billing/usage")!
            var items = [URLQueryItem(name: "month", value: month), URLQueryItem(name: "granularity", value: "day"), URLQueryItem(name: "limit", value: "100")]
            if let cursor { items.append(URLQueryItem(name: "after", value: cursor)) }
            components.queryItems = items
            var request = URLRequest(url: components.url!)
            request.httpMethod = "GET"
            request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ConnectorError.invalidResponse }
            switch http.statusCode {
            case 200..<300: break
            case 401, 403:
                throw ValidationError.message("Together AI refused the API key. Check that your organization has the billing usage API enabled.")
            case 429: throw ConnectorError.rateLimited
            default: throw ConnectorError.unavailable(http.statusCode)
            }
            pages.append(data)
            let decoded: Page
            do { decoded = try JSONDecoder().decode(Page.self, from: data) }
            catch { throw ConnectorError.invalidResponse }
            if let next = decoded.next_cursor, !next.isEmpty { cursor = next } else { break }
        }
        return try Self.decode(pages: pages, now: now)
    }

    public static func decode(_ data: Data, now: Date = .now) throws -> BalanceSnapshot {
        try decode(pages: [data], now: now)
    }

    public static func decode(pages: [Data], now: Date = .now) throws -> BalanceSnapshot {
        guard !pages.isEmpty else { throw ConnectorError.invalidResponse }
        var currency = "USD"
        var orgID: String?
        var totalCost: Decimal = 0
        var prepaidCovered: Decimal = 0
        var promoCovered: Decimal = 0
        var byProduct: [String: Decimal] = [:]
        var byDay: [String: Decimal] = [:]

        for data in pages {
            let page: Page
            do { page = try JSONDecoder().decode(Page.self, from: data) }
            catch { throw ConnectorError.invalidResponse }
            if let c = page.currency?.uppercased(), !c.isEmpty {
                guard Money.validCurrency(c) else { throw ConnectorError.invalidResponse }
                currency = c
            }
            if let org = page.organization_id, !org.isEmpty { orgID = org }
            for window in page.data ?? [] {
                let rawDay = window.date ?? window.start_time.map { String($0.prefix(10)) } ?? ""
                let dayKey = String(rawDay.prefix(10))
                let validDay = dayKey.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil
                for item in window.line_items ?? [] {
                    guard let rawCost = item.cost else { continue }
                    let cleaned = rawCost.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard cleaned.range(of: #"^-?[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
                          let amount = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")),
                          !amount.isNaN, amount >= 0 else { throw ConnectorError.invalidResponse }
                    totalCost += amount
                    let name = item.product_name?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let product = (name?.isEmpty == false) ? name! : "Inference"
                    byProduct[product, default: 0] += amount
                    if validDay { byDay[dayKey, default: 0] += amount }
                    switch item.applied_credit?.type?.uppercased() {
                    case "PREPAID": prepaidCovered += amount
                    case "CREDIT": promoCovered += amount
                    default: break
                    }
                }
            }
        }

        let services = byProduct.filter { $0.value > 0 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { CostLine(name: $0.key, cost: Money($0.value.rounded2, currency)) }
        var details: [BalanceDetail] = []
        if prepaidCovered > 0 { details.append(BalanceDetail("Covered by prepaid", Money(prepaidCovered.rounded2, currency))) }
        if promoCovered > 0 { details.append(BalanceDetail("Covered by promo credits", Money(promoCovered.rounded2, currency))) }
        if details.isEmpty { details = Array(services.prefix(3).map { BalanceDetail($0.name, $0.cost) }) }

        var snapshot = BalanceSnapshot(
            balances: [],
            details: details,
            reportedConsumption: [Money(totalCost.rounded2, currency)],
            observedAt: now,
            source: source,
            coverage: "Month-to-date usage from Together AI billing API (UTC). Settled invoices and credit top-ups remain separate until imported.",
            consumptionPeriod: "This month"
        )
        snapshot.services = services.isEmpty ? nil : services
        snapshot.dailyCosts = byDay.isEmpty ? nil : byDay.keys.sorted().map { DailyCost(day: $0, amount: byDay[$0]!.rounded2) }
        if let orgID { snapshot.providerScope = "together:\(orgID.lowercased())" }
        return snapshot
    }
}
