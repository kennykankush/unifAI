import Foundation

/// Structured stack roles for grouping and tagging AI, developer and cloud accounts.
public enum AccountTag: String, CaseIterable, Identifiable, Codable {
    case aiBrain = "AI Brain"
    case aiDevTools = "AI Dev Tools"
    case modelAPI = "Model API"
    case cloudInfra = "Cloud & Infra"
    case mcpTools = "MCP & Tools"
    case mediaGen = "Media Gen"
    case work = "Work"
    case personal = "Personal"

    public var id: String { rawValue }

    public var islandTitle: String {
        switch self {
        case .aiBrain: return "AI Subscription / Brain"
        case .aiDevTools: return "AI Developer Tools"
        case .modelAPI: return "Model Inference APIs"
        case .cloudInfra: return "Cloud & Databases"
        case .mcpTools: return "MCP & Agent Tools"
        case .mediaGen: return "Media, Voice & Video"
        case .work: return "Work & Employer"
        case .personal: return "Personal Stack"
        }
    }

    public var symbol: String {
        switch self {
        case .aiBrain: return "brain.head.profile"
        case .aiDevTools: return "chevron.left.forwardslash.chevron.right"
        case .modelAPI: return "cpu"
        case .cloudInfra: return "cloud"
        case .mcpTools: return "puzzlepiece.extension"
        case .mediaGen: return "waveform"
        case .work: return "building.2"
        case .personal: return "person"
        }
    }

    /// Sensible stack role defaults inferred when a wallet has no explicit tags yet.
    public static func defaultTags(for integrationID: String) -> [String] {
        switch integrationID {
        case "claude-subscription", "codex":
            return [aiBrain.rawValue, aiDevTools.rawValue]
        case "chatgpt", "gemini-consumer", "grok-subscription", "perplexity":
            return [aiBrain.rawValue]
        case "cursor", "copilot", "gemini-cli", "windsurf", "opencode", "cline", "roo", "continue", "zed", "kiro", "local":
            return [aiDevTools.rawValue]
        case "mcp-service":
            return [mcpTools.rawValue]
        case "fal", "stability", "elevenlabs":
            return [mediaGen.rawValue, modelAPI.rawValue]
        case "openrouter", "deepseek", "claude-api", "openai-api", "xai", "fireworks", "kimi", "vercel-ai-gateway",
             "together", "groq", "mistral", "replicate", "huggingface", "perplexity-api", "gemini-api", "dashscope", "minimax", "zai", "azure", "bedrock", "vertex":
            return [modelAPI.rawValue]
        case "x-api":
            return [aiDevTools.rawValue, modelAPI.rawValue]
        case "azure-subscription", "neon", "vercel", "cloudflare", "digitalocean", "supabase", "github-billing", "github-org-billing",
             "aws", "gcp", "hetzner", "railway", "fly", "render", "netlify", "domains", "other-cloud":
            return [cloudInfra.rawValue]
        default:
            return [aiDevTools.rawValue]
        }
    }

    /// Preset stack tags prioritized for primary island assignment.
    public static let primaryOrder: [String] = [
        aiBrain.rawValue, aiDevTools.rawValue, modelAPI.rawValue, cloudInfra.rawValue,
        mcpTools.rawValue, mediaGen.rawValue, work.rawValue, personal.rawValue
    ]

    public static func preset(named name: String) -> AccountTag? {
        allCases.first { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }
    }
}

/// Billing intermediaries and payment rails that can pay for one or more wallets.
public enum BillingRail: String, CaseIterable, Identifiable, Codable {
    case appleAppStore = "Apple App Store"
    case googlePlay = "Google Play"
    case directStripe = "Direct / Stripe"
    case prepaidConsole = "Prepaid Console"
    case paddleMoR = "Paddle / MoR"
    case cloudMarketplace = "Cloud Marketplace"
    case githubMarketplace = "GitHub Marketplace"
    case employerOrg = "Employer / Org"
    case promoGrant = "Promo / Grant"

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .appleAppStore: return "apple.logo"
        case .googlePlay: return "play.fill"
        case .directStripe: return "creditcard"
        case .prepaidConsole: return "cylinder.split.1x2"
        case .paddleMoR: return "bag"
        case .cloudMarketplace: return "cloud"
        case .githubMarketplace: return "shippingbox"
        case .employerOrg: return "building.2"
        case .promoGrant: return "gift"
        }
    }

    /// True when the rail acts as a distinct billing intermediary that frequently splits payer from login.
    public static func isIntermediary(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        return lower.contains("apple") || lower.contains("google play") || lower.contains("employer")
            || lower.contains("marketplace") || lower.contains("paddle") || lower.contains("promo")
    }

    public static func preset(named name: String) -> BillingRail? {
        allCases.first { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }
    }
}

public enum AccountGraphLens: String, CaseIterable, Identifiable {
    case byTag = "Cluster by Tag"
    case byIdentity = "Cluster by Identity"
    case byBillingRail = "Cluster by Billing Rail"
    public var id: String { rawValue }
}

/// Pure, testable spatial topology model for the Cluster Constellations canvas graph.
public struct AccountGraph: Equatable {
    public struct WalletNode: Identifiable, Equatable {
        public var id: UUID
        public var account: ConnectedAccount
        public var providerName: String
        public var primaryValueText: String
        public var subtitle: String
        public var badgeText: String?
        public var badgeIsSplit: Bool
        public var primaryTag: String
        public var secondaryTags: [String]
        public var isAutoTagged: Bool
        public var isLive: Bool
        public var monthlySubscription: Money?
        public var remainingCredit: Money?
        public var accruingMTD: Money?
    }

    public struct Island: Identifiable, Equatable {
        public var id: String
        public var title: String
        public var tagKey: String
        public var summaryText: String
        public var wallets: [WalletNode]
        public var isCustomEmpty: Bool
    }

    public enum SpineKind: Equatable {
        case billingRail(platform: String, owner: String?)
        case identity(emailOrHandle: String, method: String?)
        case stackTag(tag: String)
    }

    public struct SpineAnchor: Identifiable, Equatable {
        public var id: String
        public var kind: SpineKind
        public var title: String
        public var subtitle: String
        public var primaryChip: String?
        public var secondaryChips: [String]
        public var linkedWalletIDs: [UUID]
        public var splitCount: Int
    }

    public enum TetherKind: Equatable {
        case billing
        case login
    }

    public struct Tether: Identifiable, Equatable {
        public var id: String { "\(anchorID)->\(walletID.uuidString):\(kind == .billing ? "b" : "l")" }
        public var anchorID: String
        public var walletID: UUID
        public var kind: TetherKind
    }

    public struct Summary: Equatable {
        public var totalAccounts: Int
        public var identityCount: Int
        public var splitCount: Int
        public var explicitlyTaggedCount: Int
        public var billingRailCount: Int
        public var unwiredCount: Int
        public init(totalAccounts: Int, identityCount: Int, splitCount: Int, explicitlyTaggedCount: Int, billingRailCount: Int, unwiredCount: Int = 0) {
            self.totalAccounts = totalAccounts; self.identityCount = identityCount; self.splitCount = splitCount
            self.explicitlyTaggedCount = explicitlyTaggedCount; self.billingRailCount = billingRailCount; self.unwiredCount = unwiredCount
        }
    }

    public var lens: AccountGraphLens
    public var leftIslands: [Island]
    public var rightIslands: [Island]
    public var spine: [SpineAnchor]
    public var tethers: [Tether]
    public var summary: Summary

    public init(lens: AccountGraphLens, leftIslands: [Island], rightIslands: [Island], spine: [SpineAnchor], tethers: [Tether], summary: Summary) {
        self.lens = lens; self.leftIslands = leftIslands; self.rightIslands = rightIslands
        self.spine = spine; self.tethers = tethers; self.summary = summary
    }

    public var allIslands: [Island] { leftIslands + rightIslands }
    public var allWallets: [WalletNode] { allIslands.flatMap(\.wallets) }

    public static func allAvailableTags(in state: PersistentState) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for preset in AccountTag.primaryOrder {
            if seen.insert(preset.lowercased()).inserted { result.append(preset) }
        }
        for custom in state.customTags ?? [] {
            let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted { result.append(trimmed) }
        }
        for account in state.accounts {
            for tag in account.explicitTags where seen.insert(tag.lowercased()).inserted {
                result.append(tag)
            }
        }
        return result
    }

    public static func build(state: PersistentState, rates: RateTable?, lens: AccountGraphLens = .byTag, now: Date = .now) -> AccountGraph {
        let activeSubsByAccount: [UUID: [SubscriptionSchedule]] = Dictionary(grouping: state.subscriptions.filter { !$0.isPaused(at: now) && $0.accountID != nil }) { $0.accountID! }
        let accruingByAccount: [UUID: Money] = Dictionary(state.accruingThisMonth(now: now).map { ($0.account.id, $0.amount) }, uniquingKeysWith: { a, _ in a })
        let paymentsByAccount: [UUID: [PaymentRecord]] = Dictionary(grouping: state.activePayments.filter { $0.accountID != nil }) { $0.accountID! }

        let nodes: [WalletNode] = state.accounts.map { account in
            let provider = Catalogue.integration(account.integrationID)?.name ?? account.integrationID
            let tags = account.effectiveTags
            let primaryTag = tags.first ?? AccountTag.aiDevTools.rawValue
            let secondary = Array(tags.dropFirst())
            let sub = activeSubsByAccount[account.id]?.sorted(by: { $0.nextRenewal < $1.nextRenewal }).first
            let monthlySub: Money? = sub.map {
                let amt = $0.cadence == .yearly ? ($0.price.amount / 12).rounded2 : $0.price.amount
                return Money(amt, $0.price.currency)
            }
            let credit = account.snapshot?.balances.first
            let accruing = accruingByAccount[account.id]
            let paidFirst = Ledger.paidTotals(paymentsByAccount[account.id] ?? []).first
            let primaryValue: String = {
                if let sub {
                    return "\(sub.price.amountText) \(sub.price.currency)" + (sub.cadence == .yearly ? "/yr" : "/mo")
                }
                if let credit { return "\(credit.amountText) \(credit.currency)" }
                if let accruing { return "\(accruing.amountText) \(accruing.currency)" }
                if let usage = account.snapshot?.providerUsage?.costs.first { return "\(usage.amountText) \(usage.currency)" }
                if let spent = account.snapshot?.reportedConsumption.first { return "\(spent.amountText) \(spent.currency)" }
                if let plan = account.snapshot?.plan, !plan.isEmpty { return plan }
                if let paidFirst, paidFirst.amount > 0 { return "\(paidFirst.amountText) \(paidFirst.currency) paid" }
                return account.mode == .manual ? "No plan" : "Live"
            }()

            let subtitle: String = {
                let login = account.trimmedLoginIdentity
                let rail = account.trimmedBillingPlatform
                let biller = account.trimmedBillingIdentity
                let shortRail: (String) -> String = { raw in
                    let lower = raw.lowercased()
                    if lower.contains("apple") { return "Apple ID" }
                    if lower.contains("google play") { return "Google Play" }
                    if lower.contains("stripe") || lower.contains("direct") { return "Direct" }
                    if lower.contains("prepaid") { return "Prepaid" }
                    if lower.contains("employer") { return "Employer" }
                    return raw
                }
                if account.hasSplitIdentity, let login, let biller {
                    let shortLogin = login.split(separator: "@").first.map(String.init) ?? login
                    let payer = rail.map { raw -> String in
                        let lower = raw.lowercased()
                        if lower.contains("apple") { return "Apple" }
                        return shortRail(raw)
                    } ?? (biller.split(separator: "@").first.map(String.init) ?? biller)
                    return "\(shortLogin) · via \(payer)"
                }
                if let login, let rail {
                    return "\(login) · \(shortRail(rail))"
                }
                if let login { return "\(login) · \(shortRail(account.resolvedBillingPlatform))" }
                if let bill = account.billingDisplay { return bill }
                return account.label.isEmpty ? shortRail(account.resolvedBillingPlatform) : "\(account.label) · \(shortRail(account.resolvedBillingPlatform))"
            }()

            let badge: (String?, Bool) = {
                if account.hasSplitIdentity {
                    return (account.trimmedBillingPlatform ?? "Split Billing", true)
                }
                if let firstSecondary = secondary.first {
                    return ("+ \(firstSecondary)", false)
                }
                if let rail = account.trimmedBillingPlatform, BillingRail.isIntermediary(rail) {
                    return (rail, true)
                }
                if account.mode == .live && account.snapshot != nil {
                    return ("Live", false)
                }
                return (nil, false)
            }()

            return WalletNode(
                id: account.id,
                account: account,
                providerName: provider,
                primaryValueText: primaryValue,
                subtitle: subtitle,
                badgeText: badge.0,
                badgeIsSplit: badge.1,
                primaryTag: primaryTag,
                secondaryTags: secondary,
                isAutoTagged: !account.hasExplicitTags,
                isLive: account.mode == .live && account.snapshot != nil,
                monthlySubscription: monthlySub,
                remainingCredit: credit,
                accruingMTD: accruing
            )
        }

        let uniqueIdentities: Set<String> = Set(state.accounts.flatMap { [$0.trimmedLoginIdentity?.lowercased(), $0.trimmedBillingIdentity?.lowercased()].compactMap { $0 } })
        let uniqueRails: Set<String> = Set(state.accounts.map { $0.resolvedBillingPlatform.lowercased() })
        let summary = Summary(
            totalAccounts: state.accounts.count,
            identityCount: uniqueIdentities.count,
            splitCount: state.accounts.filter(\.hasSplitIdentity).count,
            explicitlyTaggedCount: state.accounts.filter(\.hasExplicitTags).count,
            billingRailCount: uniqueRails.count,
            unwiredCount: state.unwiredAccounts.count
        )

        let displayCurrency = state.displayCurrency

        switch lens {
        case .byTag:
            let islands = buildTagIslands(nodes: nodes, customTags: state.customTags ?? [], displayCurrency: displayCurrency, rates: rates, now: now)
            let (left, right) = splitBalanced(islands)
            let (spine, tethers) = buildIdentityAndRailSpine(nodes: nodes, displayCurrency: displayCurrency, rates: rates, now: now)
            return AccountGraph(lens: lens, leftIslands: left, rightIslands: right, spine: spine, tethers: tethers, summary: summary)

        case .byIdentity:
            let islands = buildIdentityIslands(nodes: nodes, displayCurrency: displayCurrency, rates: rates, now: now)
            let (left, right) = splitBalanced(islands)
            let (spine, tethers) = buildRailAndTagSpine(nodes: nodes, displayCurrency: displayCurrency, rates: rates, now: now)
            return AccountGraph(lens: lens, leftIslands: left, rightIslands: right, spine: spine, tethers: tethers, summary: summary)

        case .byBillingRail:
            let islands = buildBillingRailIslands(nodes: nodes, displayCurrency: displayCurrency, rates: rates, now: now)
            let (left, right) = splitBalanced(islands)
            let (spine, tethers) = buildIdentityOnlySpine(nodes: nodes, displayCurrency: displayCurrency, rates: rates, now: now)
            return AccountGraph(lens: lens, leftIslands: left, rightIslands: right, spine: spine, tethers: tethers, summary: summary)
        }
    }

    // MARK: - Island Builders

    private static func buildTagIslands(nodes: [WalletNode], customTags: [String], displayCurrency: String?, rates: RateTable?, now: Date) -> [Island] {
        var groups: [String: [WalletNode]] = [:]
        var canonicalName: [String: String] = [:]
        for node in nodes {
            let key = node.primaryTag.lowercased()
            canonicalName[key] = canonicalName[key] ?? node.primaryTag
            groups[key, default: []].append(node)
        }
        // Include empty user-created custom tag islands so the user can drag wallets onto them.
        for raw in customTags {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if canonicalName[key] == nil {
                canonicalName[key] = trimmed
                groups[key] = []
            }
        }

        let orderIndex: [String: Int] = Dictionary(uniqueKeysWithValues: AccountTag.primaryOrder.enumerated().map { ($0.element.lowercased(), $0.offset) })
        let sortedKeys = groups.keys.sorted { a, b in
            let ia = orderIndex[a] ?? 999
            let ib = orderIndex[b] ?? 999
            if ia != ib { return ia < ib }
            return (canonicalName[a] ?? a).localizedCaseInsensitiveCompare(canonicalName[b] ?? b) == .orderedAscending
        }

        return sortedKeys.map { key in
            let tag = canonicalName[key] ?? key
            let wallets = (groups[key] ?? []).sorted { $0.providerName.localizedCaseInsensitiveCompare($1.providerName) == .orderedAscending }
            let title = AccountTag.preset(named: tag)?.islandTitle ?? tag
            return Island(
                id: "island-tag-\(key)",
                title: title,
                tagKey: tag,
                summaryText: wallets.isEmpty ? "Drop wallet here to tag" : islandSummary(for: wallets, displayCurrency: displayCurrency, rates: rates, now: now),
                wallets: wallets,
                isCustomEmpty: wallets.isEmpty
            )
        }
    }

    private static func buildIdentityIslands(nodes: [WalletNode], displayCurrency: String?, rates: RateTable?, now: Date) -> [Island] {
        var groups: [String: [WalletNode]] = [:]
        var label: [String: String] = [:]
        for node in nodes {
            let identity = node.account.trimmedLoginIdentity ?? node.account.trimmedBillingIdentity ?? "Unassigned login"
            let key = identity.lowercased()
            label[key] = label[key] ?? identity
            groups[key, default: []].append(node)
        }
        return groups.keys.sorted { a, b in
            if a == "unassigned login" { return false }
            if b == "unassigned login" { return true }
            return (groups[a]?.count ?? 0) > (groups[b]?.count ?? 0)
        }.map { key in
            let wallets = groups[key] ?? []
            let title = label[key] ?? key
            return Island(
                id: "island-id-\(key)",
                title: title,
                tagKey: title,
                summaryText: islandSummary(for: wallets, displayCurrency: displayCurrency, rates: rates, now: now),
                wallets: wallets,
                isCustomEmpty: false
            )
        }
    }

    private static func buildBillingRailIslands(nodes: [WalletNode], displayCurrency: String?, rates: RateTable?, now: Date) -> [Island] {
        var groups: [String: [WalletNode]] = [:]
        var label: [String: String] = [:]
        for node in nodes {
            let rail = node.account.resolvedBillingPlatform
            let key = rail.lowercased()
            label[key] = label[key] ?? rail
            groups[key, default: []].append(node)
        }
        return groups.keys.sorted { a, b in
            let ia = BillingRail.isIntermediary(a) ? 0 : 1
            let ib = BillingRail.isIntermediary(b) ? 0 : 1
            if ia != ib { return ia < ib }
            return (groups[a]?.count ?? 0) > (groups[b]?.count ?? 0)
        }.map { key in
            let wallets = groups[key] ?? []
            let title = label[key] ?? key
            return Island(
                id: "island-rail-\(key)",
                title: title,
                tagKey: title,
                summaryText: islandSummary(for: wallets, displayCurrency: displayCurrency, rates: rates, now: now),
                wallets: wallets,
                isCustomEmpty: false
            )
        }
    }

    // MARK: - Spine & Tether Builders

    private static func buildIdentityAndRailSpine(nodes: [WalletNode], displayCurrency: String?, rates: RateTable?, now: Date) -> ([SpineAnchor], [Tether]) {
        var anchors: [SpineAnchor] = []
        var tethers: [Tether] = []

        // 1. Intermediary billing rail hubs (e.g. Apple App Store · kennykankush@gmail.com) lead the spine.
        struct RailGroupKey: Hashable { let platformKey: String; let ownerKey: String }
        var railGroups: [RailGroupKey: (platform: String, owner: String?, wallets: [WalletNode])] = [:]
        for node in nodes {
            let explicitPlatform = node.account.trimmedBillingPlatform
            guard let platform = explicitPlatform, BillingRail.isIntermediary(platform) || node.account.hasSplitIdentity else { continue }
            let owner = node.account.trimmedBillingIdentity ?? node.account.trimmedLoginIdentity
            let key = RailGroupKey(platformKey: platform.lowercased(), ownerKey: owner?.lowercased() ?? "")
            var entry = railGroups[key] ?? (platform: platform, owner: owner, wallets: [])
            entry.wallets.append(node)
            railGroups[key] = entry
        }

        for (key, group) in railGroups.sorted(by: { $0.value.wallets.count > $1.value.wallets.count }) {
            let anchorID = "spine-rail-\(key.platformKey)-\(key.ownerKey)"
            let summaryChip = conciseMoneyChip(for: group.wallets, displayCurrency: displayCurrency, rates: rates, now: now)
            let serviceChips = Array(group.wallets.prefix(3).map { shortServiceLabel($0) })
            let splits = group.wallets.filter(\.account.hasSplitIdentity).count
            anchors.append(SpineAnchor(
                id: anchorID,
                kind: .billingRail(platform: group.platform, owner: group.owner),
                title: "\(group.platform) Billing",
                subtitle: group.owner ?? "\(group.wallets.count) billed account\(group.wallets.count == 1 ? "" : "s")",
                primaryChip: summaryChip,
                secondaryChips: serviceChips,
                linkedWalletIDs: group.wallets.map(\.id),
                splitCount: splits
            ))
            for wallet in group.wallets {
                tethers.append(Tether(anchorID: anchorID, walletID: wallet.id, kind: .billing))
            }
        }

        // 2. Unique identities (emails / handles / SSO).
        var idGroups: [String: (display: String, method: String?, loginWallets: [WalletNode], billWallets: [WalletNode])] = [:]
        for node in nodes {
            if let login = node.account.trimmedLoginIdentity {
                let key = login.lowercased()
                var entry = idGroups[key] ?? (display: login, method: node.account.loginMethod, loginWallets: [], billWallets: [])
                if entry.method == nil { entry.method = node.account.loginMethod }
                entry.loginWallets.append(node)
                if !node.account.hasSplitIdentity && !(node.account.trimmedBillingPlatform.map(BillingRail.isIntermediary) ?? false) {
                    entry.billWallets.append(node)
                }
                idGroups[key] = entry
            }
            if let biller = node.account.trimmedBillingIdentity {
                let key = biller.lowercased()
                var entry = idGroups[key] ?? (display: biller, method: nil, loginWallets: [], billWallets: [])
                if !entry.billWallets.contains(where: { $0.id == node.id }) {
                    entry.billWallets.append(node)
                }
                idGroups[key] = entry
            }
        }

        for (key, group) in idGroups.sorted(by: { ($0.value.loginWallets.count + $0.value.billWallets.count) > ($1.value.loginWallets.count + $1.value.billWallets.count) }) {
            let anchorID = "spine-id-\(key)"
            let allLinked = uniqueWallets(group.loginWallets + group.billWallets)
            let splits = allLinked.filter(\.account.hasSplitIdentity).count
            let methodText = group.method.flatMap { $0.isEmpty ? nil : $0 } ?? (group.display.hasPrefix("@") ? "Social / OAuth" : "Email Account")
            var chips: [String] = ["\(allLinked.count) linked"]
            if splits > 0 { chips.append("\(splits) split-billed") }
            else if let rail = allLinked.first?.account.resolvedBillingPlatform { chips.append(rail) }
            anchors.append(SpineAnchor(
                id: anchorID,
                kind: .identity(emailOrHandle: group.display, method: group.method),
                title: group.display,
                subtitle: methodText,
                primaryChip: conciseMoneyChip(for: allLinked, displayCurrency: displayCurrency, rates: rates, now: now),
                secondaryChips: chips,
                linkedWalletIDs: allLinked.map(\.id),
                splitCount: splits
            ))
            for wallet in allLinked {
                let hasIntermediaryRail = wallet.account.trimmedBillingPlatform.map(BillingRail.isIntermediary) ?? false
                let isLoginMatch = wallet.account.trimmedLoginIdentity?.caseInsensitiveCompare(group.display) == .orderedSame
                let isBillerOnly = !isLoginMatch && wallet.account.trimmedBillingIdentity?.caseInsensitiveCompare(group.display) == .orderedSame
                if wallet.account.hasSplitIdentity && isLoginMatch {
                    tethers.append(Tether(anchorID: anchorID, walletID: wallet.id, kind: .login))
                } else if isBillerOnly && !hasIntermediaryRail {
                    tethers.append(Tether(anchorID: anchorID, walletID: wallet.id, kind: .billing))
                } else if isLoginMatch && hasIntermediaryRail {
                    tethers.append(Tether(anchorID: anchorID, walletID: wallet.id, kind: .login))
                } else if isLoginMatch {
                    tethers.append(Tether(anchorID: anchorID, walletID: wallet.id, kind: .billing))
                }
            }
        }

        // 3. Fallback anchor when no wallets have emails/rails configured yet so the spine stays informative.
        let untethered = nodes.filter { node in !tethers.contains(where: { $0.walletID == node.id }) }
        if !untethered.isEmpty {
            let anchorID = "spine-unassigned"
            anchors.append(SpineAnchor(
                id: anchorID,
                kind: .identity(emailOrHandle: "Unassigned identities", method: nil),
                title: "Unassigned Identities",
                subtitle: "Assign login email or Apple billing",
                primaryChip: "\(untethered.count) wallet\(untethered.count == 1 ? "" : "s")",
                secondaryChips: ["Click any card to wire"],
                linkedWalletIDs: untethered.map(\.id),
                splitCount: 0
            ))
            for wallet in untethered {
                tethers.append(Tether(anchorID: anchorID, walletID: wallet.id, kind: .login))
            }
        }

        return (anchors, tethers)
    }

    private static func buildRailAndTagSpine(nodes: [WalletNode], displayCurrency: String?, rates: RateTable?, now: Date) -> ([SpineAnchor], [Tether]) {
        var anchors: [SpineAnchor] = []
        var tethers: [Tether] = []
        let byRail = Dictionary(grouping: nodes) { $0.account.resolvedBillingPlatform }
        for (rail, wallets) in byRail.sorted(by: { $0.value.count > $1.value.count }) {
            let anchorID = "spine-rail-\(rail.lowercased())"
            let owners = Array(Set(wallets.compactMap(\.account.trimmedBillingIdentity))).sorted()
            anchors.append(SpineAnchor(
                id: anchorID,
                kind: .billingRail(platform: rail, owner: owners.first),
                title: rail,
                subtitle: owners.isEmpty ? "\(wallets.count) accounts" : owners.joined(separator: ", "),
                primaryChip: conciseMoneyChip(for: wallets, displayCurrency: displayCurrency, rates: rates, now: now),
                secondaryChips: Array(wallets.prefix(3).map { shortServiceLabel($0) }),
                linkedWalletIDs: wallets.map(\.id),
                splitCount: wallets.filter(\.account.hasSplitIdentity).count
            ))
            for w in wallets { tethers.append(Tether(anchorID: anchorID, walletID: w.id, kind: .billing)) }
        }
        return (anchors, tethers)
    }

    private static func buildIdentityOnlySpine(nodes: [WalletNode], displayCurrency: String?, rates: RateTable?, now: Date) -> ([SpineAnchor], [Tether]) {
        var anchors: [SpineAnchor] = []
        var tethers: [Tether] = []
        let byTag = Dictionary(grouping: nodes) { $0.primaryTag }
        for (tag, wallets) in byTag.sorted(by: { $0.value.count > $1.value.count }) {
            let anchorID = "spine-tag-\(tag.lowercased())"
            anchors.append(SpineAnchor(
                id: anchorID,
                kind: .stackTag(tag: tag),
                title: AccountTag.preset(named: tag)?.islandTitle ?? tag,
                subtitle: "\(wallets.count) account\(wallets.count == 1 ? "" : "s") in layer",
                primaryChip: conciseMoneyChip(for: wallets, displayCurrency: displayCurrency, rates: rates, now: now),
                secondaryChips: Array(Set(wallets.compactMap(\.account.trimmedLoginIdentity)).sorted().prefix(2)),
                linkedWalletIDs: wallets.map(\.id),
                splitCount: wallets.filter(\.account.hasSplitIdentity).count
            ))
            for w in wallets { tethers.append(Tether(anchorID: anchorID, walletID: w.id, kind: .login)) }
        }
        return (anchors, tethers)
    }

    // MARK: - Formatting & Balancing Helpers

    private static func splitBalanced(_ islands: [Island]) -> ([Island], [Island]) {
        var left: [Island] = [], right: [Island] = []
        var leftWeight = 0, rightWeight = 0
        for island in islands {
            let weight = max(2, island.wallets.count + 1)
            if leftWeight <= rightWeight {
                left.append(island); leftWeight += weight
            } else {
                right.append(island); rightWeight += weight
            }
        }
        return (left, right)
    }

    private static func uniqueWallets(_ list: [WalletNode]) -> [WalletNode] {
        var seen = Set<UUID>()
        return list.filter { seen.insert($0.id).inserted }
    }

    private static func shortServiceLabel(_ node: WalletNode) -> String {
        switch node.account.integrationID {
        case "claude-subscription": return "Claude Code"
        case "grok-subscription": return "Grok Bot"
        case "codex": return "Codex"
        case "chatgpt": return "ChatGPT"
        case "gemini-consumer": return "Google AI"
        case "openrouter": return "OpenRouter"
        case "deepseek": return "DeepSeek"
        case "xai": return "xAI API"
        case "x-api": return "X Dev"
        case "azure-subscription": return "Azure"
        case "neon": return "Neon"
        default:
            let words = node.providerName.split(separator: " ")
            return words.prefix(2).joined(separator: " ")
        }
    }

    /// Concise single-metric financial rollup per island — never adds credit + spend, never truncates.
    private static func islandSummary(for wallets: [WalletNode], displayCurrency: String?, rates: RateTable?, now: Date) -> String {
        if let subText = formattedSum(wallets.compactMap(\.monthlySubscription), suffix: "/mo", target: displayCurrency, rates: rates, now: now) {
            return subText
        }
        if let creditText = formattedSum(wallets.compactMap(\.remainingCredit), suffix: " credit", target: displayCurrency, rates: rates, now: now) {
            return creditText
        }
        if let accText = formattedSum(wallets.compactMap(\.accruingMTD), suffix: " MTD", target: displayCurrency, rates: rates, now: now) {
            return accText
        }
        return "\(wallets.count) account\(wallets.count == 1 ? "" : "s")"
    }

    private static func conciseMoneyChip(for wallets: [WalletNode], displayCurrency: String?, rates: RateTable?, now: Date) -> String? {
        if let subText = formattedSum(wallets.compactMap(\.monthlySubscription), suffix: "/mo", target: displayCurrency, rates: rates, now: now, compact: true) {
            return subText
        }
        if let creditText = formattedSum(wallets.compactMap(\.remainingCredit), suffix: " left", target: displayCurrency, rates: rates, now: now, compact: true) {
            return creditText
        }
        if let accText = formattedSum(wallets.compactMap(\.accruingMTD), suffix: " MTD", target: displayCurrency, rates: rates, now: now, compact: true) {
            return accText
        }
        return nil
    }

    private static func formattedSum(_ values: [Money], suffix: String, target: String?, rates: RateTable?, now: Date, compact: Bool = false) -> String? {
        guard !values.isEmpty else { return nil }
        if let target, let rates {
            var total: Decimal = 0
            var convertedAll = true
            for item in values {
                if item.currency == target { total += item.amount }
                else if let conv = rates.convert(item, to: target, on: now) { total += conv.amount }
                else { convertedAll = false }
            }
            if convertedAll && total > 0 {
                return "\(Money(total.rounded2, target).plainText)\(suffix)"
            }
        }
        var totalsByCurrency: [String: Decimal] = [:]
        for item in values { totalsByCurrency[item.currency, default: 0] += item.amount }
        let byCurrency: [(key: String, value: Decimal)] = totalsByCurrency
            .map { (key: $0.key, value: $0.value.rounded2) }
            .filter { $0.value > 0 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        guard !byCurrency.isEmpty else { return nil }
        if byCurrency.count == 1 {
            return "\(Money(byCurrency[0].value, byCurrency[0].key).plainText)\(suffix)"
        }
        let shown = byCurrency.prefix(2).map { item -> String in
            let money = Money(item.value, item.key)
            if item.value == Decimal(Int(truncating: item.value as NSDecimalNumber)) {
                return "\(Int(truncating: item.value as NSDecimalNumber)) \(item.key)"
            }
            return money.plainText
        }
        return shown.joined(separator: " + ") + (compact ? "" : suffix)
    }
}
