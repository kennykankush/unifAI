import SwiftUI
import UnifaiCore

struct EditorFrame<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let saveLabel: String
    let error: String?
    let save: () -> Void
    @ViewBuilder let fields: () -> Fields
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 22, weight: .bold)).padding(.horizontal, 24).padding(.top, 24)
            Form { fields() }.formStyle(.grouped)
            if let error { InlineNotice(text: error).padding(.horizontal, 24).accessibilityElement(children: .ignore).accessibilityLabel("Validation error: \(error)") }
            HStack { Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction); Button(saveLabel, action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent) }
                .padding(.horizontal, 24).padding(.bottom, 24)
        }.frame(width: 540).frame(minHeight: 440, maxHeight: 650)
    }
}

// MARK: - Guided Sheet Primitives

private struct GuidedSheetFrame<Header: View, Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let saveLabel: String
    let error: String?
    let width: CGFloat
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let save: () -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    init(saveLabel: String, error: String?, width: CGFloat = 580, minHeight: CGFloat = 520, maxHeight: CGFloat = 760,
         save: @escaping () -> Void, @ViewBuilder header: @escaping () -> Header, @ViewBuilder content: @escaping () -> Content) {
        self.saveLabel = saveLabel; self.error = error; self.width = width
        self.minHeight = minHeight; self.maxHeight = maxHeight; self.save = save
        self.header = header; self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            header()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    content()
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
            }
            VStack(spacing: 10) {
                if let error {
                    InlineNotice(text: error)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Validation error: \(error)")
                }
                HStack(spacing: 10) {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(PillButtonStyle())
                        .keyboardShortcut(.cancelAction)
                    Button(saveLabel, action: save)
                        .buttonStyle(PillButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(Palette.surface)
            .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
        }
        .frame(width: width)
        .frame(minHeight: minHeight, maxHeight: maxHeight)
        .background(Palette.canvas)
        .background(SheetChrome())
    }
}

private struct SheetCard<Content: View>: View {
    let eyebrow: String
    var trailing: AnyView? = nil
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(eyebrow.uppercased())
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.85)
                    .foregroundStyle(.secondary)
                Spacer()
                if let trailing { trailing }
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
    }
}

private struct SheetInputField: View {
    let label: String
    @Binding var text: String
    var prompt: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !label.isEmpty {
                Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
            }
            TextField("", text: $text, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.raised))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
        }
    }
}

private struct SheetSecureField: View {
    let label: String
    @Binding var text: String
    var prompt: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !label.isEmpty {
                Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
            }
            SecureField("", text: $text, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .textContentType(.password)
                .font(.system(size: 13))
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.raised))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
        }
    }
}

// MARK: - "Did you just pay?" Guided Payment Status Selector

enum PaidStateOption: String, CaseIterable, Identifiable {
    case paidToday = "Just paid today"
    case paidEarlier = "Paid earlier"
    case upcomingOnly = "Not yet"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .paidToday: return "checkmark.circle.fill"
        case .paidEarlier: return "calendar.badge.clock"
        case .upcomingOnly: return "clock"
        }
    }

    var caption: String {
        switch self {
        case .paidToday: return "Log today + set next renewal"
        case .paidEarlier: return "Pick paid date + next renewal"
        case .upcomingOnly: return "Track upcoming renewal only"
        }
    }

    static func computedNextRenewal(from paidDate: Date, cadence: BillingCadence, now: Date = .now) -> Date {
        let cal = Calendar.current
        let component: Calendar.Component = cadence == .monthly ? .month : .year
        var next = cal.date(byAdding: component, value: 1, to: paidDate) ?? paidDate
        let startOfToday = cal.startOfDay(for: now)
        var guardCount = 0
        while next < startOfToday && guardCount < 60 {
            next = cal.date(byAdding: component, value: 1, to: next) ?? next
            guardCount += 1
        }
        return next
    }
}

private struct PaidStateSelector: View {
    @Binding var state: PaidStateOption
    @Binding var paidDate: Date
    @Binding var nextRenewal: Date
    let cadence: BillingCadence
    let amountText: String
    let currency: String
    @Binding var reference: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Did you just pay for this?")
                .font(.system(size: 12.5, weight: .bold))

            HStack(spacing: 8) {
                ForEach(PaidStateOption.allCases) { option in
                    let selected = state == option
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            state = option
                            switch option {
                            case .paidToday:
                                paidDate = .now
                                nextRenewal = PaidStateOption.computedNextRenewal(from: .now, cadence: cadence)
                            case .paidEarlier:
                                nextRenewal = PaidStateOption.computedNextRenewal(from: paidDate, cadence: cadence)
                            case .upcomingOnly:
                                break
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: option.symbol)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(selected ? (option == .upcomingOnly ? Palette.accentInk : (colorScheme == .dark ? Palette.lime : Palette.positive)) : .secondary)
                                Spacer(minLength: 0)
                                if selected {
                                    Circle()
                                        .fill(option == .upcomingOnly ? Palette.accent : (colorScheme == .dark ? Palette.lime : Palette.positive))
                                        .frame(width: 6.5, height: 6.5)
                                }
                            }
                            Text(option.rawValue)
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(selected ? Color.primary : Color.secondary)
                                .lineLimit(1)
                            Text(option.caption)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(selected ? (colorScheme == .dark ? Color.white.opacity(0.08) : Palette.raised) : Palette.raised.opacity(0.55))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selected ? Color.primary.opacity(colorScheme == .dark ? 0.42 : 0.32) : Palette.border, lineWidth: selected ? 1.3 : 1)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Contextual date pickers & live preview summary
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 14) {
                    if state == .paidEarlier {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Paid on").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            DatePicker("", selection: $paidDate, in: ...Date.now, displayedComponents: .date)
                                .labelsHidden()
                                .onChange(of: paidDate) { _, newDate in
                                    nextRenewal = PaidStateOption.computedNextRenewal(from: newDate, cadence: cadence)
                                }
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Next renewal").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        DatePicker("", selection: $nextRenewal, displayedComponents: .date)
                            .labelsHidden()
                    }
                    Spacer()
                }

                if state != .upcomingOnly {
                    SheetInputField(label: "", text: $reference, prompt: "Receipt / invoice reference (optional)")
                }

                HStack(spacing: 6) {
                    Image(systemName: state == .upcomingOnly ? "calendar" : "checkmark.seal.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(state == .upcomingOnly ? Palette.accentInk : (colorScheme == .dark ? Palette.lime : Palette.positive))
                    Text(liveSummaryText)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.raised.opacity(0.65)))
            }
        }
    }

    private var liveSummaryText: String {
        let amt = Money.parseAmount(amountText).map { Money($0, currency.uppercased()).plainText } ?? "your payment"
        let renewalStr = nextRenewal.formatted(date: .abbreviated, time: .omitted)
        switch state {
        case .paidToday:
            return "Records \(amt) paid today in Payments · next renewal \(renewalStr)."
        case .paidEarlier:
            return "Records \(amt) paid on \(paidDate.formatted(date: .abbreviated, time: .omitted)) · next renewal \(renewalStr)."
        case .upcomingOnly:
            return "No payment logged today · tracks upcoming \(amt) renewal on \(renewalStr)."
        }
    }
}

private struct CurrencyQuickPills: View {
    @Binding var currency: String
    let preferred: String
    private var options: [String] {
        var list = [preferred, "SGD", "USD", "EUR", "GBP"]
        var seen = Set<String>()
        list = list.filter { Money.validCurrency($0) && seen.insert($0.uppercased()).inserted }
        return Array(list.prefix(4))
    }
    var body: some View {
        HStack(spacing: 5) {
            ForEach(options, id: \.self) { code in
                let active = currency.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(code) == .orderedSame
                Button(code) { currency = code }
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                    .background(Capsule().fill(active ? Palette.accent.opacity(0.22) : Palette.raised))
                    .overlay(Capsule().strokeBorder(active ? Palette.accent.opacity(0.55) : Palette.border, lineWidth: 1))
                    .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Account Editor (Unified 1-Step Manual & Live Account Flow)

struct AccountEditor: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let integration: Integration
    let account: ConnectedAccount?

    @State private var label: String
    @State private var owner: String
    @State private var mode: ConnectionMode
    @State private var loginIdentity: String
    @State private var loginMethod: String
    @State private var billingPlatform: String
    @State private var billingIdentity: String
    @State private var showBillingRail: Bool
    @State private var selectedTags: [String]
    @State private var customTagInput = ""
    @State private var notes: String
    @State private var credential = ""
    @State private var vercelTeamID = ""
    @State private var error: String?
    @State private var signingIn = false
    @State private var signInStatus: String?
    @State private var alertBelow = ""

    // Unified 1-step manual subscription setup (for new accounts)
    @State private var trackPlan: Bool
    @State private var planName: String
    @State private var planAmount = ""
    @State private var planCurrency = ""
    @State private var planCadence: BillingCadence = .monthly
    @State private var paidState: PaidStateOption = .paidToday
    @State private var paidDate: Date = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
    @State private var nextRenewal: Date = PaidStateOption.computedNextRenewal(from: .now, cadence: .monthly)
    @State private var autoRecord = true
    @State private var initialReference = ""

    // Quick subscription editing when modifying an existing account
    @State private var editingSubscription: SubscriptionSchedule?
    @State private var addingSubscription = false

    private static let loginMethods = ["Email", "Google", "X", "GitHub", "Apple", "Microsoft"]

    init(integration: Integration, account: ConnectedAccount?) {
        self.integration = integration; self.account = account
        let initialMode: ConnectionMode = account?.mode ?? (integration.status == .ready ? .live : .manual)
        _label = State(initialValue: account?.label ?? "")
        _owner = State(initialValue: account?.billingScope ?? "")
        _mode = State(initialValue: initialMode)
        _loginIdentity = State(initialValue: account?.loginIdentity ?? "")
        _loginMethod = State(initialValue: account?.loginMethod ?? Self.defaultLoginMethod(for: integration.id))
        _billingPlatform = State(initialValue: account?.billingPlatform ?? "")
        _billingIdentity = State(initialValue: account?.billingIdentity ?? "")
        _showBillingRail = State(initialValue: !(account?.billingPlatform ?? "").isEmpty || !(account?.billingIdentity ?? "").isEmpty || !(account?.notes ?? "").isEmpty)
        _selectedTags = State(initialValue: account.map { $0.hasExplicitTags ? $0.explicitTags : $0.effectiveTags } ?? AccountTag.defaultTags(for: integration.id))
        _notes = State(initialValue: account?.notes ?? "")
        _alertBelow = State(initialValue: account?.lowBalanceAlert.map { "\($0)" } ?? "")

        let isNewSubscriptionService = account == nil && initialMode == .manual && (integration.billing == .subscription || integration.category == .subscriptions)
        _trackPlan = State(initialValue: isNewSubscriptionService)
        _planName = State(initialValue: Self.defaultPlanName(for: integration))
    }

    private static func defaultLoginMethod(for integrationID: String) -> String {
        switch integrationID {
        case "grok-subscription", "x-api", "xai": return "X"
        case "gemini-consumer", "gemini-api", "gcp", "vertex": return "Google"
        case "github-billing", "github-org-billing", "copilot": return "GitHub"
        case "azure-subscription", "azure": return "Microsoft"
        default: return ""
        }
    }

    private static func defaultPlanName(for integration: Integration) -> String {
        switch integration.id {
        case "grok-subscription": return "SuperGrok"
        case "gemini-consumer": return "Google AI"
        case "chatgpt": return "ChatGPT Plus"
        case "claude-subscription": return "Claude Pro"
        case "codex": return "ChatGPT Plus"
        case "perplexity": return "Perplexity Pro"
        case "cursor": return "Cursor Pro"
        case "copilot": return "GitHub Copilot"
        default: return integration.name
        }
    }

    private var supportsInlinePlan: Bool {
        account == nil && (mode == .manual || integration.billing == .subscription || integration.billing == .allowance)
    }

    private var saveButtonLabel: String {
        if account != nil { return "Save Changes" }
        if supportsInlinePlan && trackPlan {
            return paidState == .upcomingOnly ? "Add Wallet & Plan" : "Add Wallet & Record Payment"
        }
        return "Add Wallet"
    }

    private var existingLinkedSubscriptions: [SubscriptionSchedule] {
        guard let account else { return [] }
        return store.state.subscriptions(for: account.id)
    }

    var body: some View {
        GuidedSheetFrame(saveLabel: saveButtonLabel, error: error, width: 590, minHeight: 540, maxHeight: 790, save: save) {
            brandHeader
        } content: {
            accountAndSignInCard
            if supportsInlinePlan {
                inlinePlanCard
            } else if let account {
                existingPlanCard(account)
            }
            if mode == .live {
                connectionCard
            }
            billingRailCard
            tagsCard
            if let account, account.mode == .live, let balance = account.snapshot?.balances.first {
                SheetCard(eyebrow: "Low-Credit Alert") {
                    SheetInputField(label: "Alert when credit falls below (\(balance.currency))", text: $alertBelow, prompt: Notifier.defaultThreshold(for: balance.currency).description)
                    Text("Leave blank for the default of \(Notifier.defaultThreshold(for: balance.currency).description) \(balance.currency).")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            Text(integration.limitation)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
        .onAppear {
            if planCurrency.isEmpty {
                planCurrency = store.state.defaultCurrency()
            }
            if account == nil && label.isEmpty {
                let existingPersonal = store.state.accounts.contains {
                    $0.integrationID == integration.id && $0.label.caseInsensitiveCompare("Personal") == .orderedSame
                }
                if !existingPersonal { label = "Personal" }
            }
        }
        .onChange(of: mode) { _, newMode in
            if account == nil && newMode == .manual && (integration.billing == .subscription || integration.category == .subscriptions) {
                trackPlan = true
            }
        }
        .onChange(of: planCadence) { _, newCadence in
            let anchor = paidState == .paidEarlier ? paidDate : Date.now
            if paidState != .upcomingOnly {
                nextRenewal = PaidStateOption.computedNextRenewal(from: anchor, cadence: newCadence)
            }
        }
        .sheet(item: $editingSubscription) { sub in
            SubscriptionEditor(schedule: sub, resuming: false, initialAccountID: account?.id)
        }
        .sheet(isPresented: $addingSubscription) {
            SubscriptionEditor(schedule: nil, resuming: false, initialAccountID: account?.id)
        }
    }

    private var brandHeader: some View {
        ZStack(alignment: .topLeading) {
            MeshBackdrop(colors: Palette.brand(integration.id))
            ProviderLogo(integrationID: integration.id, size: 120, ink: .white)
                .opacity(0.11)
                .rotationEffect(.degrees(-14))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .offset(x: 20, y: 12)
                .allowsHitTesting(false)
            HStack(spacing: 14) {
                LogoCircle(integrationID: integration.id, size: 42, onColor: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(account == nil ? "Add \(integration.name)" : "Edit \(integration.name)")
                        .font(.system(size: 18, weight: .bold))
                        .tracking(-0.3)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        GlassChip(text: integration.billing.rawValue)
                        GlassChip(text: mode == .live ? "Live sync" : "Tracked plan & receipts")
                    }
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle(onColor: true))
                    .accessibilityLabel("Close")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
        }
        .foregroundStyle(.white)
        .frame(height: 86)
        .clipped()
    }

    private var accountAndSignInCard: some View {
        let saved = store.state.savedIdentities
        return SheetCard(eyebrow: "Wallet & Sign-in") {
            HStack(spacing: 12) {
                SheetInputField(label: "Account Label", text: $label, prompt: "Personal, Grok Bot, or Work")
                    .frame(width: 195)
                SheetInputField(label: "Sign-in Email or Handle", text: $loginIdentity, prompt: "you@gmail.com or @handle")
            }
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach([""] + Self.loginMethods, id: \.self) { method in
                            let selected = loginMethod == method
                            Button(method.isEmpty ? "Any" : method) { loginMethod = method }
                                .font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 9).frame(height: 24)
                                .foregroundStyle(selected ? Color.primary : Color.secondary)
                                .background(Capsule().fill(selected ? Palette.accent.opacity(0.22) : Palette.raised))
                                .overlay(Capsule().strokeBorder(selected ? Palette.accent.opacity(0.55) : Palette.border, lineWidth: 1))
                                .buttonStyle(.plain)
                        }
                        if !saved.isEmpty {
                            Divider().frame(height: 16).padding(.horizontal, 2)
                            ForEach(saved.prefix(4), id: \.self) { item in
                                Button(item) { loginIdentity = item }
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .padding(.horizontal, 8).frame(height: 24)
                                    .foregroundStyle(.secondary)
                                    .background(Capsule().fill(Palette.raised))
                                    .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            if account == nil && mode == .live {
                SheetInputField(label: "Billing Owner", text: $owner, prompt: integration.id == "codex" ? "ChatGPT Plus, personal" : "Org or billing account")
            } else if account != nil && !owner.isEmpty {
                HStack {
                    Text("Billing Owner").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Text(owner).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            if account == nil && integration.status == .ready {
                HStack(spacing: 10) {
                    Text("Connection").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    SegmentedPills(options: [ConnectionMode.live, ConnectionMode.manual], selection: $mode) {
                        $0 == .live ? "Live API / App" : "Manual & Plan"
                    }
                }
            }
        }
    }

    private var inlinePlanCard: some View {
        SheetCard(
            eyebrow: "Plan & Payment",
            trailing: AnyView(
                Toggle("Track recurring subscription", isOn: $trackPlan.animation(.snappy(duration: 0.2)))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12, weight: .semibold))
            )
        ) {
            if trackPlan {
                HStack(spacing: 12) {
                    SheetInputField(label: "Plan Name", text: $planName, prompt: "e.g. SuperGrok, Pro, Max 20x")
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Cadence").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                        SegmentedPills(options: BillingCadence.allCases, selection: $planCadence) { $0.rawValue }
                    }
                }

                HStack(alignment: .bottom, spacing: 10) {
                    SheetInputField(label: "Price", text: $planAmount, prompt: "0.00")
                        .frame(width: 140)
                    SheetInputField(label: "Currency", text: $planCurrency, prompt: store.state.defaultCurrency())
                        .frame(width: 84)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Quick pick").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                        CurrencyQuickPills(currency: $planCurrency, preferred: store.state.defaultCurrency())
                            .frame(height: 34)
                    }
                    Spacer(minLength: 0)
                }

                Divider().opacity(0.6)

                PaidStateSelector(
                    state: $paidState,
                    paidDate: $paidDate,
                    nextRenewal: $nextRenewal,
                    cadence: planCadence,
                    amountText: planAmount,
                    currency: planCurrency.isEmpty ? store.state.defaultCurrency() : planCurrency,
                    reference: $initialReference
                )

                HStack(spacing: 10) {
                    Text("On renewal day").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    SegmentedPills(options: [true, false], selection: $autoRecord) {
                        $0 ? "Auto-record & verify" : "Ask me first"
                    }
                }
                Text(autoRecord
                     ? "Logs as Auto when due and asks you to confirm (pauses after 2 unconfirmed cycles to stop ghost charges)."
                     : "Never fakes a charge — prompts you on renewal day to confirm payment or cancel.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Text("Turn this on if you pay a recurring monthly or yearly price for this service. Leave off for one-off top-ups or free accounts.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func existingPlanCard(_ account: ConnectedAccount) -> some View {
        let linked = existingLinkedSubscriptions
        if !linked.isEmpty || account.mode == .manual || integration.billing == .subscription || integration.billing == .allowance {
            SheetCard(
                eyebrow: "Linked Subscription",
                trailing: AnyView(
                    Button { addingSubscription = true } label: { Label("Add Plan", systemImage: "plus") }
                        .buttonStyle(PillButtonStyle(compact: true))
                )
            ) {
                if linked.isEmpty {
                    Text("No recurring plan linked to this wallet yet. Add one so Wallets and Graph show its price and next renewal instead of “No plan”.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    ForEach(linked) { sub in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sub.name).font(.system(size: 13, weight: .bold))
                                Text(sub.isPaused() ? "Paused" : "Next renewal \(sub.nextRenewal.formatted(date: .abbreviated, time: .omitted)) · \(sub.cadence.rawValue)")
                                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            MoneyText(money: sub.price, size: 14, weight: .bold)
                            Button("Edit") { editingSubscription = sub }
                                .buttonStyle(PillButtonStyle(compact: true))
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.raised))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var connectionCard: some View {
        if !integration.needsCredential {
            SheetCard(eyebrow: "Local Connection") {
                Label(localToolTitle, systemImage: "terminal").font(.system(size: 13, weight: .semibold))
                Text(localToolText).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(SignIn.title(integration.id)) { startSignIn() }
                        .buttonStyle(PillButtonStyle(compact: true))
                        .disabled(signingIn)
                    if signingIn { Spinner(size: .small) }
                    if let signInStatus { Text(signInStatus).font(.system(size: 12)).foregroundStyle(.secondary) }
                }
            }
        } else {
            SheetCard(eyebrow: "API Credential (Keychain)") {
                if integration.id == "vercel" {
                    SheetInputField(label: "Vercel Team ID", text: $vercelTeamID, prompt: "team_…")
                } else if ScopedToken.integrations.contains(integration.id) {
                    SheetInputField(label: scopeLabel, text: $vercelTeamID, prompt: scopeLabel)
                }
                SheetSecureField(
                    label: account == nil ? "Credential" : "Replace Credential",
                    text: $credential,
                    prompt: account == nil ? (integration.id == "openai-api" ? "sk-admin-..." : integration.id == "claude-api" ? "sk-ant-admin01-..." : "Paste API key") : "Leave blank to keep saved key"
                )
                Text(credentialHint)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var billingRailCard: some View {
        let saved = store.state.savedIdentities
        return SheetCard(eyebrow: "Billing Rail & Split Payer") {
            Button {
                withAnimation(.snappy(duration: 0.2)) { showBillingRail.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "creditcard.and.123").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Paid via another store or account?").font(.system(size: 12.5, weight: .semibold))
                        Text(billingSummaryLine).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: showBillingRail ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showBillingRail {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 122), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(BillingRail.allCases) { rail in
                            let selected = billingPlatform.caseInsensitiveCompare(rail.rawValue) == .orderedSame
                            Button {
                                billingPlatform = selected ? "" : rail.rawValue
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: rail.symbol).font(.system(size: 10.5, weight: .semibold))
                                    Text(rail.rawValue).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                                }
                                .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                .foregroundStyle(selected ? Color.primary : Color.secondary)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Palette.accent.opacity(0.2) : Palette.raised))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(selected ? Palette.accent.opacity(0.55) : Palette.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    SheetInputField(label: "Billing Email or Apple ID", text: $billingIdentity, prompt: "Leave blank if same as sign-in")
                    if !saved.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                Text("Reuse:").font(.system(size: 11)).foregroundStyle(.tertiary)
                                ForEach(saved.prefix(6), id: \.self) { item in
                                    Button(item) { billingIdentity = item }
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .padding(.horizontal, 8).frame(height: 24)
                                        .background(Capsule().fill(Palette.raised))
                                        .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    SheetInputField(label: "Local Note", text: $notes, prompt: "Optional (e.g. Apple Family plan, promo credits)")
                }
                .padding(.top, 2)
            }
        }
    }

    private var billingSummaryLine: String {
        let parts = [billingPlatform, billingIdentity].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? "Direct / same as sign-in (optional — use for Apple App Store or split payer)" : parts.joined(separator: " · ")
    }

    private var tagsCard: some View {
        let tagOptions = AccountGraph.allAvailableTags(in: store.state)
        return SheetCard(eyebrow: "Stack Tags") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 114), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(tagOptions, id: \.self) { tag in
                    let isOn = selectedTags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
                    let tint = Palette.tagColor(tag)
                    Button {
                        if let idx = selectedTags.firstIndex(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                            selectedTags.remove(at: idx)
                        } else {
                            selectedTags.append(tag)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle().fill(isOn ? tint : Color.secondary.opacity(0.4)).frame(width: 6, height: 6)
                            Text(tag).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                        }
                        .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isOn ? tint.opacity(0.18) : Palette.raised))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(isOn ? tint.opacity(0.45) : Palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 8) {
                SheetInputField(label: "", text: $customTagInput, prompt: "Add custom tag (e.g. Research, Client A)")
                    .onSubmit { appendCustomTag() }
                Button("Add") { appendCustomTag() }
                    .buttonStyle(PillButtonStyle(compact: true))
                    .disabled(customTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var localToolTitle: String {
        switch integration.id {
        case "codex": return "Uses the Codex app on this Mac"
        case "azure-subscription": return "Uses the Azure CLI on this Mac"
        default: return "Uses Claude Code on this Mac"
        }
    }
    private var localToolText: String {
        switch integration.id {
        case "codex": return "Unifai asks Codex for your ChatGPT plan, Codex usage windows and credits. Codex keeps the sign-in; Unifai stores no OpenAI password or token."
        case "azure-subscription": return "Unifai runs read-only cost queries with az for every enabled subscription. The Azure CLI keeps the sign-in; Unifai stores no Azure credential. The signed-in account needs Cost Management Reader or Reader."
        default: return "Unifai asks Claude Code which plan you are signed in to. Claude Code keeps the sign-in; Unifai never reads its token. Anthropic does not share subscription usage limits with other apps."
        }
    }
    private func startSignIn() {
        signingIn = true; signInStatus = integration.id == "codex" ? "Finish in your browser" : nil; error = nil
        Task {
            do {
                try await SignIn.start(integration.id)
                signInStatus = integration.id == "codex" ? "Signed in" : "Finish in Terminal, then add the account"
            } catch { self.error = error.localizedDescription; signInStatus = nil }
            signingIn = false
        }
    }
    private var credentialHint: String {
        switch integration.id {
        case "github-billing": return "Enter your GitHub username and a token with Plan user permission (read). Your account must have enhanced billing access. To replace a token, enter both fields; leave both blank to keep it."
        case "github-org-billing": return "Enter the organization login and a token with Administration organization permission (read). You need organization billing access. To replace a token, enter both fields; leave both blank to keep it."
        case "cloudflare": return "Enter the Account ID from your Cloudflare dashboard and an API token with Account Billing Read access. Pay-as-you-go accounts only. To replace a token, enter both fields; leave both blank to keep it."
        case "digitalocean": return "Create a DigitalOcean API token with billing read access. Unifai only reads /v2/customers/my/balance; no resource is started or changed."
        case "supabase": return "Enter the organization slug from your dashboard URL and a personal Management API access token. Unifai reads projects and selected add-ons; it never queries your database. To replace a token, enter both fields; leave both blank to keep it."
        case "openrouter": return "OpenRouter requires a management key. It has broad account authority; Unifai only sends GET /api/v1/credits."
        case "openai-api": return "Create an organization Admin key at platform.openai.com > Settings > Organization > Admin keys. It has broad access; Unifai only sends GET /v1/organization/costs."
        case "claude-api": return "Create an Admin key in Claude Console > Settings > Admin keys (organizations only). It has broad access; Unifai only sends GET /v1/organizations/cost_report. Import top-ups from receipts on the Payments page."
        case "kimi": return "Create an API key at platform.kimi.ai > API Keys. Unifai only sends GET /v1/users/me/balance."
        case "neon": return "Create an API key in the Neon Console > Account settings > API keys (or Organization settings > API keys). Unifai only sends GET requests for your organization and its usage, and never wakes a compute."
        case "vercel": return "Find Team ID under Vercel team Settings > General. Create an access token at vercel.com/account/tokens scoped to that team. Unifai reads its plan and projects and sends a read-only billing query. To replace a token, enter both fields; leave both blank to keep it."
        case "vercel-ai-gateway": return "Create an API key in the Vercel dashboard > AI Gateway > API Keys. Unifai only sends GET /v1/credits."
        case "elevenlabs": return "Create an API key at elevenlabs.io > Developers > API Keys; it needs User read access. Unifai only sends GET /v1/user/subscription."
        case "xai": return "Find your Team ID in console.x.ai > Settings (or the console URL) and create a Management API key under Settings > Management Keys with billing read access. Unifai only sends GET /v1/billing/teams/{team_id}/prepaid/balance. To replace a key, enter both fields; leave both blank to keep it."
        case "x-api": return "Create an App-only Bearer Token in console.x.com. Unifai only sends GET /2/usage/credits to read your developer credit balance."
        case "fal": return "Create an API key at fal.ai/dashboard/keys with BILLING, READONLY or FULL permissions. Unifai only sends GET /v1/account/billing?expand=credits."
        case "fireworks": return "Enter your Fireworks Account ID and API key from fireworks.ai. Unifai only sends GET /v1/accounts/{account_id}/billing/summary. To replace a key, enter both fields; leave both blank to keep it."
        case "stability": return "Create an API key at platform.stability.ai. Unifai only sends GET /v1/user/balance."
        case "cursor": return "Enter a Cursor Team/Enterprise Admin API key from Cursor Dashboard > Settings > Admin API. Unifai only sends POST /teams/spend and discards member identities. For personal Cursor Pro plans, switch Connection to Manual & Plan."
        case "together": return "Create a Together AI API key at api.together.ai > Settings > API Keys. Unifai only sends GET /v1/billing/usage for the current UTC month."
        default: return "Unifai only sends GET /user/balance with the key you enter."
        }
    }
    private var scopeLabel: String {
        switch integration.id {
        case "cloudflare": return "Cloudflare Account ID"
        case "supabase": return "Supabase organization slug"
        case "github-org-billing": return "GitHub organization"
        case "xai": return "xAI Team ID"
        case "fireworks": return "Fireworks Account ID"
        default: return "GitHub username"
        }
    }
    private func appendCustomTag() {
        let trimmed = customTagInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !selectedTags.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            selectedTags.append(trimmed)
        }
        try? store.addCustomTag(trimmed)
        customTagInput = ""
    }
    private func save() {
        do {
            let savedCredential: String
            if integration.id == "vercel", mode == .live, !credential.isEmpty || !vercelTeamID.isEmpty {
                savedCredential = try VercelClient.Credential.encode(teamID: vercelTeamID, token: credential)
            } else if ScopedToken.integrations.contains(integration.id), mode == .live, !credential.isEmpty || !vercelTeamID.isEmpty {
                savedCredential = try ScopedToken.encode(scope: vercelTeamID, token: credential, integration: integration.id)
            } else { savedCredential = credential }
            if let account {
                try store.updateAccount(account.id, label: label, credential: savedCredential,
                                        loginIdentity: .some(loginIdentity), loginMethod: .some(loginMethod),
                                        billingPlatform: .some(billingPlatform), billingIdentity: .some(billingIdentity),
                                        tags: .some(selectedTags), notes: .some(notes))
                let threshold = alertBelow.trimmingCharacters(in: .whitespaces)
                if threshold.isEmpty { try store.setLowBalanceAlert(account.id, below: nil) }
                else {
                    guard let value = Money.parseAmount(threshold) else { throw ValidationError.message("Enter an alert amount like 5.00, or leave it blank.") }
                    try store.setLowBalanceAlert(account.id, below: value)
                }
            } else {
                var initialSetup: InitialSubscriptionSetup?
                if supportsInlinePlan && trackPlan {
                    let trimmedAmt = planAmount.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let parsedAmount = Money.parseAmount(trimmedAmt) else {
                        throw ValidationError.message("Enter a subscription price like 42.00, or turn off 'Track recurring subscription' to save just the wallet.")
                    }
                    let curr = planCurrency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? store.state.defaultCurrency()
                        : planCurrency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    let now = Date.now
                    let resolvedPaidAt: Date? = {
                        switch paidState {
                        case .paidToday: return now
                        case .paidEarlier: return min(paidDate, now)
                        case .upcomingOnly: return nil
                        }
                    }()
                    initialSetup = InitialSubscriptionSetup(
                        name: planName.trimmingCharacters(in: .whitespacesAndNewlines),
                        price: Money(parsedAmount, curr),
                        cadence: planCadence,
                        nextRenewal: nextRenewal,
                        autoRecord: autoRecord,
                        paidAt: resolvedPaidAt,
                        reference: initialReference.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                }
                try store.addAccountWithPlan(
                    integrationID: integration.id,
                    label: label,
                    billingScope: owner,
                    mode: mode,
                    credential: savedCredential,
                    loginIdentity: loginIdentity,
                    loginMethod: loginMethod,
                    billingPlatform: billingPlatform,
                    billingIdentity: billingIdentity,
                    tags: selectedTags,
                    notes: notes,
                    initialSubscription: initialSetup
                )
            }
            credential = ""; dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Rich Account Picker (shows handle & billing kind to prevent mislinking)

struct AccountPicker: View {
    @EnvironmentObject private var store: AppStore
    @Binding var selection: UUID?
    var preferSubscriptionsFirst: Bool = false

    private var sortedAccounts: [ConnectedAccount] {
        guard preferSubscriptionsFirst else { return store.state.accounts }
        return store.state.accounts.sorted { a, b in
            let rank: (ConnectedAccount) -> Int = { acct in
                switch Catalogue.integration(acct.integrationID)?.billing {
                case .subscription: return 0
                case .allowance: return 1
                case .payAsYouGo: return 2
                case .prepaid: return 3
                case .none: return 4
                }
            }
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            return a.label.localizedCaseInsensitiveCompare(b.label) == .orderedAscending
        }
    }

    private func optionTitle(for account: ConnectedAccount) -> String {
        let integration = Catalogue.integration(account.integrationID)
        let provider = integration?.name ?? account.integrationID
        let handle = account.trimmedLoginIdentity.map { " (\($0))" } ?? ""
        let kindTag: String = {
            switch integration?.billing {
            case .prepaid: return " · Prepaid API"
            case .subscription: return " · Plan"
            case .allowance: return " · Plan"
            case .payAsYouGo: return " · Usage"
            case .none: return ""
            }
        }()
        return "\(provider) · \(account.label)\(handle)\(kindTag)"
    }

    var body: some View {
        Picker("Wallet", selection: $selection) {
            Text("Unassigned").tag(nil as UUID?)
            ForEach(sortedAccounts) { account in
                Text(optionTitle(for: account)).tag(Optional(account.id))
            }
        }
        .labelsHidden()
    }
}

// MARK: - Payment Editor

struct PaymentEditor: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let record: PaymentRecord?
    let initialAccountID: UUID?
    @State private var account: UUID?
    @State private var name: String
    @State private var kind: PaymentKind
    @State private var amount: String
    @State private var currency: String
    @State private var paidAt: Date
    @State private var reference: String
    @State private var error: String?

    init(record: PaymentRecord?, initialAccountID: UUID? = nil) {
        self.record = record
        self.initialAccountID = initialAccountID
        _account = State(initialValue: record?.accountID ?? initialAccountID)
        _name = State(initialValue: record?.description ?? "")
        _kind = State(initialValue: record?.kind ?? .topUp)
        _amount = State(initialValue: record.map { $0.money.amount > 0 ? $0.money.amount.description : "" } ?? "")
        _currency = State(initialValue: record?.money.currency ?? "")
        _paidAt = State(initialValue: record?.paidAt ?? .now)
        _reference = State(initialValue: record?.reference ?? "")
    }

    private var selectedAccount: ConnectedAccount? {
        account.flatMap { id in store.state.accounts.first { $0.id == id } }
    }

    var body: some View {
        GuidedSheetFrame(saveLabel: "Save Payment", error: error, width: 540, minHeight: 470, maxHeight: 680, save: save) {
            HStack(spacing: 12) {
                LogoCircle(integrationID: selectedAccount?.integrationID, size: 38, symbol: kind == .refund ? "arrow.uturn.backward" : "creditcard")
                VStack(alignment: .leading, spacing: 2) {
                    Text(record == nil ? "Record Confirmed Payment" : "Edit Payment")
                        .font(.system(size: 18, weight: .bold))
                        .tracking(-0.3)
                    Text("Settled charges and top-ups stay separate from expected renewals.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle())
                    .accessibilityLabel("Close")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .background(Palette.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.border).frame(height: 1) }
        } content: {
            SheetCard(eyebrow: "Payment Details") {
                SheetInputField(label: "Description", text: $name, prompt: "Credit top-up or subscription receipt")
                VStack(alignment: .leading, spacing: 5) {
                    Text("Wallet").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                    AccountPicker(selection: $account)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Payment Type").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                    Picker("Payment Type", selection: $kind) { ForEach(PaymentKind.allCases) { Text($0.rawValue).tag($0) } }
                        .labelsHidden()
                }
                HStack(alignment: .bottom, spacing: 10) {
                    SheetInputField(label: "Amount", text: $amount, prompt: "0.00").frame(width: 140)
                    SheetInputField(label: "Currency", text: $currency, prompt: store.state.defaultCurrency()).frame(width: 84)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Quick pick").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                        CurrencyQuickPills(currency: $currency, preferred: store.state.defaultCurrency()).frame(height: 34)
                    }
                }
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Paid On").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                        DatePicker("", selection: $paidAt, in: ...Date.now, displayedComponents: .date).labelsHidden()
                    }
                    SheetInputField(label: "Receipt Reference", text: $reference, prompt: "Optional, detects duplicates")
                }
                Text("Use a positive amount, including for refunds (refunds reduce money paid). Scheduled renewals belong in Subscriptions.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .onAppear {
            if currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                currency = store.state.defaultCurrency()
            }
        }
    }

    private func save() {
        do {
            guard let value = Money.parseAmount(amount) else { throw ValidationError.message("Enter an amount such as 42.00, using a decimal point.") }
            let curr = currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? store.state.defaultCurrency()
                : currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let item = PaymentRecord(id: record?.id ?? UUID(), accountID: account, description: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind,
                                     money: Money(value, curr), paidAt: min(paidAt, Date.now), reference: reference.trimmingCharacters(in: .whitespacesAndNewlines))
            try store.savePayment(item); dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Subscription Editor (Guardrailed Wiring + "Did you just pay?" + Display Currency Default)

struct SubscriptionEditor: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let schedule: SubscriptionSchedule?
    let resuming: Bool
    let initialAccountID: UUID?

    @State private var account: UUID?
    @State private var userPickedAccount = false
    @State private var name: String
    @State private var amount: String
    @State private var currency: String
    @State private var cadence: BillingCadence
    @State private var renewal: Date
    @State private var autoRecord: Bool
    @State private var status: SubscriptionStatus
    @State private var hasEndDate: Bool
    @State private var endsOn: Date
    @State private var paidState: PaidStateOption
    @State private var paidDate: Date = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
    @State private var initialReference = ""
    @State private var error: String?

    init(schedule: SubscriptionSchedule?, resuming: Bool = false, initialAccountID: UUID? = nil) {
        self.schedule = schedule
        self.resuming = resuming
        self.initialAccountID = initialAccountID
        let startStatus: SubscriptionStatus = resuming ? .active : (schedule?.effectiveStatus() ?? .active)
        let isNewOrResume = schedule == nil || resuming
        let defaultRenewal: Date = {
            guard let schedule else {
                return PaidStateOption.computedNextRenewal(from: .now, cadence: .monthly)
            }
            if resuming && schedule.nextRenewal < Calendar.current.startOfDay(for: .now) {
                return schedule.advanced(from: .now)
            }
            return schedule.nextRenewal
        }()
        _account = State(initialValue: schedule?.accountID ?? initialAccountID)
        _userPickedAccount = State(initialValue: schedule?.accountID != nil || initialAccountID != nil)
        _name = State(initialValue: schedule?.name ?? "")
        _amount = State(initialValue: schedule?.price.amount.description ?? "")
        _currency = State(initialValue: schedule?.price.currency ?? "")
        _cadence = State(initialValue: schedule?.cadence ?? .monthly)
        _renewal = State(initialValue: defaultRenewal)
        _autoRecord = State(initialValue: schedule?.recordsAutomatically ?? true)
        _status = State(initialValue: startStatus)
        _hasEndDate = State(initialValue: resuming ? false : (startStatus == .active && schedule?.endsOn != nil))
        _endsOn = State(initialValue: schedule?.endsOn ?? defaultRenewal)
        _paidState = State(initialValue: isNewOrResume ? .paidToday : .upcomingOnly)
    }

    private var selectedAccount: ConnectedAccount? {
        account.flatMap { id in store.state.accounts.first { $0.id == id } }
    }

    private var suggestedAccount: ConnectedAccount? {
        guard schedule == nil, !userPickedAccount else { return nil }
        return SubscriptionWiringAdvisor.suggestedAccount(forPlanName: name, in: store.state.accounts)
    }

    private var mismatchWarning: SubscriptionWiringAdvisor.MismatchWarning? {
        SubscriptionWiringAdvisor.mismatchWarning(for: selectedAccount, in: store.state.accounts)
    }

    private var saveButtonLabel: String {
        if resuming { return paidState == .upcomingOnly ? "Resume Schedule" : "Resume & Record Payment" }
        if schedule == nil {
            return paidState == .upcomingOnly ? "Save Subscription" : "Save & Record Payment"
        }
        return "Save Schedule"
    }

    var body: some View {
        GuidedSheetFrame(saveLabel: saveButtonLabel, error: error, width: 580, minHeight: 520, maxHeight: 760, save: save) {
            ZStack(alignment: .topLeading) {
                MeshBackdrop(colors: Palette.brand(selectedAccount?.integrationID))
                if let id = selectedAccount?.integrationID {
                    ProviderLogo(integrationID: id, size: 110, ink: .white)
                        .opacity(0.11).rotationEffect(.degrees(-14))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .offset(x: 18, y: 12).allowsHitTesting(false)
                }
                HStack(spacing: 14) {
                    LogoCircle(integrationID: selectedAccount?.integrationID, size: 40, symbol: "calendar", onColor: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(resuming ? "Resume Subscription" : schedule == nil ? "Add Subscription" : "Edit Subscription")
                            .font(.system(size: 18, weight: .bold)).tracking(-0.3)
                        Text(selectedAccount.map { "\(Catalogue.integration($0.integrationID)?.name ?? $0.integrationID) · \($0.label)" } ?? "Link to a wallet to keep spend and graph in sync")
                            .font(.system(size: 12, weight: .medium)).opacity(0.82).lineLimit(1)
                    }
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(IconButtonStyle(onColor: true))
                        .accessibilityLabel("Close")
                }
                .padding(.horizontal, 22).padding(.vertical, 18)
            }
            .foregroundStyle(.white)
            .frame(height: 82)
            .clipped()
        } content: {
            SheetCard(eyebrow: "Plan & Wallet") {
                SheetInputField(label: "Subscription Name", text: $name, prompt: "e.g. SuperGrok, Google AI, Claude Max 20x")
                    .onChange(of: name) { _, newValue in
                        if schedule == nil && !userPickedAccount {
                            if let match = SubscriptionWiringAdvisor.suggestedAccount(forPlanName: newValue, in: store.state.accounts) {
                                account = match.id
                            }
                        }
                    }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Linked Wallet").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                    AccountPicker(selection: Binding(
                        get: { account },
                        set: { newValue in account = newValue; userPickedAccount = true }
                    ), preferSubscriptionsFirst: true)

                    if let warning = mismatchWarning {
                        HStack(alignment: .center, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Palette.warning)
                            Text(warning.message)
                                .font(.system(size: 11.5, weight: .medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            if let better = warning.suggestedAccount {
                                Button("Switch") {
                                    account = better.id
                                    userPickedAccount = true
                                }
                                .buttonStyle(PillButtonStyle(kind: .primary, compact: true))
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Palette.warning.opacity(0.14)))
                    } else if let suggested = suggestedAccount, account != suggested.id {
                        let sName = Catalogue.integration(suggested.integrationID)?.name ?? suggested.integrationID
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.accentInk)
                            Text("Match found: \(sName) · \(suggested.label)").font(.system(size: 11.5))
                            Spacer()
                            Button("Use Wallet") { account = suggested.id; userPickedAccount = true }
                                .buttonStyle(PillButtonStyle(compact: true))
                        }
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.accent.opacity(0.12)))
                    }
                }

                HStack(alignment: .bottom, spacing: 10) {
                    SheetInputField(label: "Price", text: $amount, prompt: "0.00").frame(width: 130)
                    SheetInputField(label: "Currency", text: $currency, prompt: store.state.defaultCurrency()).frame(width: 82)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Quick pick").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                        CurrencyQuickPills(currency: $currency, preferred: store.state.defaultCurrency()).frame(height: 34)
                    }
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Cadence").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                        SegmentedPills(options: BillingCadence.allCases, selection: $cadence) { $0.rawValue }
                    }
                    Spacer()
                    if schedule != nil && !resuming {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Status").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                            SegmentedPills(options: SubscriptionStatus.allCases, selection: $status) { $0.rawValue }
                        }
                    }
                }
            }

            if status == .active {
                if schedule == nil || resuming {
                    SheetCard(eyebrow: "Payment & Renewal") {
                        PaidStateSelector(
                            state: $paidState,
                            paidDate: $paidDate,
                            nextRenewal: $renewal,
                            cadence: cadence,
                            amountText: amount,
                            currency: currency.isEmpty ? store.state.defaultCurrency() : currency,
                            reference: $initialReference
                        )
                    }
                } else {
                    SheetCard(eyebrow: "Renewal Schedule") {
                        HStack {
                            Text("Next Expected Renewal").font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            DatePicker("", selection: $renewal, displayedComponents: .date).labelsHidden()
                        }
                    }
                }

                SheetCard(eyebrow: "Renewal Check-In & End Date") {
                    HStack(spacing: 10) {
                        Text("On renewal day").font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        SegmentedPills(options: [true, false], selection: $autoRecord) {
                            $0 ? "Auto-record & verify" : "Ask me first"
                        }
                    }
                    Toggle("Cancel on a specific date", isOn: $hasEndDate)
                        .font(.system(size: 12.5, weight: .medium))
                        .onChange(of: hasEndDate) { _, on in if on && schedule?.endsOn == nil { endsOn = renewal } }
                    if hasEndDate {
                        HStack {
                            Text("Cancels On").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.secondary)
                            Spacer()
                            DatePicker("", selection: $endsOn, displayedComponents: .date).labelsHidden()
                        }
                    }
                    Text(hasEndDate
                         ? "No renewal is recorded on or after the cancellation date; past payment history is always kept."
                         : autoRecord
                         ? "On renewal day Unifai logs the charge as Auto, advances the schedule, and caps unconfirmed Auto streaks at 2 cycles so cancelled plans never silently pile up."
                         : "On renewal day Unifai asks “Have you paid?” — confirm in 1 click to log & advance, snooze, or cancel.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            } else {
                SheetCard(eyebrow: "Paused") {
                    Text("Paused schedules stop auto-recording, renewal reminders and expected monthly totals. Past payment history stays intact and you can resume in one click.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            if currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                currency = store.state.defaultCurrency()
            }
            if schedule == nil && name.isEmpty, let initial = selectedAccount {
                name = Catalogue.integration(initial.integrationID)?.name ?? initial.label
            }
        }
        .onChange(of: cadence) { _, newCadence in
            if (schedule == nil || resuming) && paidState != .upcomingOnly {
                let anchor = paidState == .paidEarlier ? paidDate : Date.now
                renewal = PaidStateOption.computedNextRenewal(from: anchor, cadence: newCadence)
            }
        }
    }

    private func save() {
        do {
            guard let value = Money.parseAmount(amount) else { throw ValidationError.message("Enter an expected amount such as 42.00.") }
            let existing = schedule.flatMap { schedule in store.state.subscriptions.first { $0.id == schedule.id } }
            let wasPaused = existing?.isPaused() == true
            let finalEnd: Date? = status == .active && hasEndDate ? endsOn : nil
            let finalPausedAt: Date? = status == .paused ? (existing?.pausedAt ?? .now) : nil
            let finalResumedAt: Date? = (status == .active && (resuming || wasPaused)) ? .now : existing?.resumedAt
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let curr = currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? store.state.defaultCurrency()
                : currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let money = Money(value, curr)
            let updated = SubscriptionSchedule(id: schedule?.id ?? UUID(), accountID: account, name: cleanName,
                                               price: money, cadence: cadence, nextRenewal: renewal,
                                               autoRecord: autoRecord, createdAt: existing?.createdAt ?? .now,
                                               status: status, endsOn: finalEnd, pausedAt: finalPausedAt, resumedAt: finalResumedAt)
            if (schedule == nil || resuming) && status == .active && paidState != .upcomingOnly {
                let now = Date.now
                let resolvedPaidAt = paidState == .paidToday ? now : min(paidDate, now)
                let payment = PaymentRecord(accountID: account, description: cleanName, kind: .subscription, money: money,
                                            paidAt: resolvedPaidAt, reference: initialReference.trimmingCharacters(in: .whitespacesAndNewlines))
                try store.saveSubscriptionWithPayment(updated, payment: payment, now: now)
            } else {
                try store.saveSubscription(updated)
            }
            _ = store.recordDueRenewals()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct RepositoryEditor: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var slug = ""
    @State private var prereleases = false
    @State private var error: String?
    var body: some View {
        EditorFrame(title: "Follow Public Repository", saveLabel: "Follow Repository", error: error, save: save) {
            Section {
                TextField("Repository", text: $slug, prompt: Text("owner/repository"))
                Toggle("Include Prereleases", isOn: $prereleases)
            } footer: { Text("A local follow in Unifai. Your GitHub stars and watches are unchanged. Refresh after adding to retrieve the latest 50 releases. Private repositories and GitHub credentials are not supported.") }
        }
    }
    private func save() {
        do { try store.addRepository(slug, includePrereleases: prereleases); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

struct CoverageEditor: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date = .now
    @State private var complete = false
    @State private var error: String?
    var body: some View {
        EditorFrame(title: "Payment History Coverage", saveLabel: "Save Coverage", error: error, save: save) {
            Section {
                DatePicker("Recorded Since", selection: $start, in: ...Date.now, displayedComponents: .date)
                Toggle("All Payments Since This Date Are Recorded", isOn: $complete)
            } footer: { Text("Only confirm completeness after checking your receipts for every account. The total covers this period. A current balance cannot establish lifetime spending.") }
        }.onAppear { start = store.state.coverageStart ?? .now; complete = store.state.historyCoverage?.completeForPeriod ?? false }
    }
    private func save() {
        do { try store.setCoverage(start: Calendar.current.startOfDay(for: start), complete: complete); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

/// App settings: display currency, monthly budget, background refresh and notifications.
struct SettingsEditor: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var displayCurrency = ""
    @State private var budgetAmount = ""
    @State private var budgetCurrency = ""
    @State private var autoRefresh = true
    @State private var notifications = true
    @State private var xToken = ""
    @State private var removeXToken = false
    @State private var xHandles = ""
    @State private var newsFeeds = true
    @State private var newModels = true
    @State private var productUpdates = true
    @State private var showBackups = false
    @State private var error: String?
    private var currencies: [String] {
        let recorded = Set(store.state.payments.map(\.money.currency))
        return Array(recorded.union(["SGD", "USD", "EUR", "GBP", "CNY", "JPY"]).union([Locale.current.currency?.identifier ?? "USD"])).filter { Money.validCurrency($0) }.sorted()
    }
    var body: some View {
        EditorFrame(title: "Settings", saveLabel: "Save Settings", error: error, save: save) {
            Section {
                Button("MCP activity and subscriptions…") { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { AppRuntime.openMCPActivity?() } }
            }
            Section {
                Picker("Show spending in", selection: $displayCurrency) {
                    Text("Each currency separately").tag("")
                    ForEach(currencies, id: \.self) { Text("All in \($0)").tag($0) }
                }
            } header: { Text("Currency") } footer: { Text("Combined figures convert each payment at the European Central Bank rate for its date. Recorded amounts never change.") }
            Section {
                TextField("Monthly AI and cloud budget", text: $budgetAmount, prompt: Text("Leave blank for no budget"))
                Picker("Budget currency", selection: $budgetCurrency) { ForEach(currencies, id: \.self) { Text($0).tag($0) } }
            } header: { Text("Budget") } footer: { Text("Your budget includes this month's recorded payments and accruing cloud usage. Notifications use the same total at 80% and 100%.") }
            Section {
                Button("Review Local Backups") { showBackups = true }
            } header: { Text("Saved data") } footer: {
                Text("Automatic copies keep recent records recoverable on this Mac. API keys stay in Keychain.")
            }
            Section {
                Toggle("Refresh wallets in the background every hour", isOn: $autoRefresh)
                Toggle("Notifications", isOn: $notifications)
            } header: { Text("Automation") } footer: { Text("Notifications cover low credit, failed refreshes, renewals due tomorrow, recorded renewals, usage limits resetting, early resets, free resets, cost spikes and your budget. Everything is computed on this Mac.") }
            Section {
                Toggle("AI news feeds", isOn: $newsFeeds)
                Toggle("New models from OpenRouter", isOn: $newModels)
                Toggle("Product updates and plan-benefit changes", isOn: $productUpdates)
            } header: { Text("Timeline") } footer: { Text("News from OpenAI, Google DeepMind, Google AI, Hugging Face and Simon Willison's weblog, and models added to OpenRouter in the last two weeks. Public feeds, read without an account.") }
            Section {
                TextField("Accounts to follow", text: $xHandles, prompt: Text("thsottiaux, OpenAIDevs"))
                if store.hasXToken && !removeXToken {
                    HStack {
                        Text("Bearer token saved in Keychain").foregroundStyle(.secondary)
                        Spacer()
                        Button("Remove") { removeXToken = true }
                    }
                } else {
                    SecureField("Bearer token", text: $xToken, prompt: Text("From your X developer app"))
                }
                LabeledContent("Estimated X API cost this month", value: store.xCost().plainText)
            } header: { Text("Posts on X") } footer: {
                Text("Optional. Shows posts from these accounts in the Timeline, such as announcements of limit resets, checked every 30 minutes. X bills your developer account about US$0.005 per post read and US$0.01 per account lookup; Unifai only asks for posts newer than the last one it saw. [Get a token](https://console.x.com)")
            }
        }
        .sheet(isPresented: $showBackups) { BackupsView(onRestore: { dismiss() }) }
        .onAppear {
            displayCurrency = store.state.displayCurrency ?? ""
            budgetAmount = store.state.monthlyBudget.map { "\($0.amount)" } ?? ""
            budgetCurrency = store.state.monthlyBudget?.currency ?? store.state.displayCurrency ?? Locale.current.currency?.identifier ?? "USD"
            autoRefresh = store.state.autoRefresh != false
            notifications = Notifier.shared.enabled
            xHandles = (store.state.xHandles ?? []).joined(separator: ", ")
            newsFeeds = store.state.newsFeeds != false
            newModels = store.state.newModels != false
            productUpdates = store.state.productUpdatesEnabled != false
        }
    }
    private func save() {
        do {
            let trimmed = budgetAmount.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { try store.setMonthlyBudget(nil) }
            else {
                guard let amount = Money.parseAmount(trimmed) else { throw ValidationError.message("Enter a budget like 400.00, or leave it blank.") }
                try store.setMonthlyBudget(Money(amount, budgetCurrency))
            }
            try store.setAutoRefresh(autoRefresh)
            try store.setXHandles(xHandles)
            if newsFeeds != (store.state.newsFeeds != false) { try store.setNewsFeeds(newsFeeds) }
            if newModels != (store.state.newModels != false) { try store.setNewModels(newModels) }
            if productUpdates != (store.state.productUpdatesEnabled != false) { try store.setProductUpdates(productUpdates) }
            if removeXToken { try store.setXToken(nil) }
            else if !xToken.trimmingCharacters(in: .whitespaces).isEmpty { try store.setXToken(xToken) }
            Notifier.shared.enabled = notifications
            let target = displayCurrency.isEmpty ? nil : displayCurrency
            if target != store.state.displayCurrency { Task { await store.setDisplayCurrency(target) } }
            Notifier.shared.evaluate(store)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
