import SwiftUI
import AppKit
import Combine
import UnifaiCore

@main
struct UnifaiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store: AppStore
    private let fixtureMode: Bool

    init() {
        let args = CommandLine.arguments
        // Build-time helper: render the app icon to a PNG for the .icns, then exit.
        if let index = args.firstIndex(of: "--export-icon"), args.indices.contains(index + 1) {
            guard let image = AppIconArtwork.render(), let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
                  (try? png.write(to: URL(fileURLWithPath: args[index + 1]))) != nil else { exit(1) }
            exit(0)
        }
        // Channels keep the local development build apart from the official release:
        // separate data folder and Keychain service, so both can be installed side by side.
        let channel = Bundle.main.object(forInfoDictionaryKey: "UnifaiChannel") as? String ?? "release"
        fixtureMode = args.contains("--fixture-mode") || Bundle.main.object(forInfoDictionaryKey: "UnifaiFixtureMode") as? Bool == true
        let directory: URL
        if let index = args.firstIndex(of: "--data-directory"), args.indices.contains(index + 1), args[index + 1].hasPrefix("/") {
            directory = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        } else if fixtureMode, let path = Bundle.main.object(forInfoDictionaryKey: "UnifaiDataDirectory") as? String {
            directory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            let folder = fixtureMode ? "Unifai Fixtures" : channel == "dev" ? "Unifai Dev" : "Unifai"
            directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(folder, isDirectory: true)
        }
        let repository = StateRepository(directory: directory)
        let model: AppStore
        if fixtureMode {
            let vault = MemoryVault()
            model = AppStore(repository: repository, vault: vault,
                             balances: FixtureWorkspace.balance, releases: FixtureWorkspace.releases, rates: FixtureWorkspace.rates,
                             status: FixtureWorkspace.status, posts: FixtureWorkspace.posts, feeds: FixtureWorkspace.feeds)
            if !args.contains("--fixture-empty"), Bundle.main.object(forInfoDictionaryKey: "UnifaiFixtureEmpty") as? Bool != true, model.loadFailure == nil {
                do { try FixtureWorkspace.prepare(model, vault: vault) }
                catch { model.notice = "Fixture setup failed: \(error.localizedDescription)" }
            }
            if Bundle.main.object(forInfoDictionaryKey: "UnifaiKeychainCheck") as? Bool == true {
                FixtureWorkspace.checkNativeKeychain(directory: directory)
            }
        } else if channel == "dev" {
            model = AppStore(repository: repository, vault: KeychainVault(service: "dev.unifai.dev.account-credentials.v1"))
        } else { model = AppStore(repository: repository) }
        AppRuntime.store = model
        AppRuntime.fixtureMode = fixtureMode
        AppRuntime.channel = fixtureMode ? "fixture" : channel
        // Demo and dev builds: open a specific screen for visual verification.
        if fixtureMode || channel == "dev", let index = args.firstIndex(of: "--destination"), args.indices.contains(index + 1) {
            AppRuntime.initialDestination = args[index + 1] == "Releases" ? .timeline : args[index + 1] == "Connectors" ? .catalogue : Destination(rawValue: args[index + 1])
        }
        // Visual checks: open the detail view of the first wallet of a service.
        if fixtureMode || channel == "dev", let index = args.firstIndex(of: "--test-wallet"), args.indices.contains(index + 1) {
            AppRuntime.initialWallet = model.state.accounts.first { $0.integrationID == args[index + 1] }?.id
        }
        // Visual checks: show a given billboard face first.
        if fixtureMode || channel == "dev", let index = args.firstIndex(of: "--test-board"), args.indices.contains(index + 1) {
            AppRuntime.initialBoard = Int(args[index + 1])
        }
        // Visual checks: open the first page scrolled to a fraction of its height.
        if fixtureMode || channel == "dev", let index = args.firstIndex(of: "--test-scroll"), args.indices.contains(index + 1), let fraction = Double(args[index + 1]) {
            AppRuntime.initialScroll = UnitPoint(x: 0, y: min(1, max(0, fraction)))
        }
        _store = StateObject(wrappedValue: model)
        // Visual checks: write a month's statement (YYYY-MM) as PDF and CSV, then exit.
        if fixtureMode || channel == "dev", let index = args.firstIndex(of: "--export-statement"), args.indices.contains(index + 2),
           let month = StatementMonth.parser.date(from: args[index + 1]) {
            let statement = MonthlyStatement(state: model.state, month: month, rates: model.rates)
            let directory = URL(fileURLWithPath: args[index + 2], isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? StatementPDF.render(statement).write(to: directory.appendingPathComponent(statement.fileName + ".pdf"))
            try? statement.csv.write(to: directory.appendingPathComponent(statement.fileName + ".csv"), atomically: true, encoding: .utf8)
            exit(0)
        }
        // Visual checks: render every widget size from this workspace's data to PNGs, then exit.
        if fixtureMode || channel == "dev", let index = args.firstIndex(of: "--export-widgets"), args.indices.contains(index + 1) {
            WidgetPreviews.export(WidgetPublisher.snapshot(model), to: URL(fileURLWithPath: args[index + 1], isDirectory: true))
            exit(0)
        }
        // Visual checks: capture the real SwiftUI Account Graph (dark & light) from an offscreen window, then exit.
        if fixtureMode || channel == "dev", let index = args.firstIndex(of: "--export-graph"), args.indices.contains(index + 1) {
            AppRuntime.exportGraphDirectory = URL(fileURLWithPath: args[index + 1], isDirectory: true)
            AppRuntime.initialDestination = .graph
        }
    }
    var body: some Scene {
        Window("Unifai", id: "main") {
            MainView(fixtureMode: fixtureMode).environmentObject(store)
                .frame(minWidth: 1180, minHeight: 640)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1400, height: 900)
        .commands { MainWindowCommands() }
    }
}

struct MainWindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings...") { openWindow(id: "main"); AppRuntime.openSettings?() }.keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(after: .newItem) {
            Button("MCP Activity…") { openWindow(id: "main"); AppRuntime.openMCPActivity?() }
            Button("Toggle Review Dock") { openWindow(id: "main"); AppRuntime.toggleReviewDock?() }.keyboardShortcut("j", modifiers: .command)
            Button("Show Unifai") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }.keyboardShortcut("1", modifiers: .command)
            Button("Show Companion") { AppRuntime.showCompanion?() }.keyboardShortcut("m", modifiers: [.command, .shift])
        }
    }
}

@MainActor enum AppRuntime {
    static var store: AppStore?
    static var fixtureMode = false
    static var channel = "release"
    static var initialDestination: Destination?
    static var initialScroll: UnitPoint?
    static var initialWallet: UUID?
    static var initialBoard: Int?
    static var exportGraphDirectory: URL?

    /// Development and demo builds only: `--test-click x,y` sends a click to the main window at a
    /// point measured from its top-left corner, through normal AppKit hit-testing, without moving
    /// the pointer or touching other apps. Used to verify that controls actually receive clicks.
    static func scheduleTestClick() {
        guard channel != "release", let index = CommandLine.arguments.firstIndex(of: "--test-click"),
              CommandLine.arguments.indices.contains(index + 1) else { return }
        let parts = CommandLine.arguments[index + 1].split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2 else { return }
        // Optional --test-window WxH fixes the window size first, so click coordinates are deterministic.
        if let sizeIndex = CommandLine.arguments.firstIndex(of: "--test-window"), CommandLine.arguments.indices.contains(sizeIndex + 1) {
            let size = CommandLine.arguments[sizeIndex + 1].split(separator: "x").compactMap { Double($0) }
            DispatchQueue.main.async {
                if size.count == 2, let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Unifai" }) {
                    window.setFrame(NSRect(x: 100, y: 100, width: size[0], height: size[1]), display: true)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Unifai" }) ?? NSApp.windows.first(where: \.isVisible) else { return }
            let point = NSPoint(x: parts[0], y: window.frame.height - parts[1])
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            // Queue the mouse-up first: AppKit controls track the press in a loop that reads it from the queue.
            if let up = event(.leftMouseUp) { NSApp.postEvent(up, atStart: false) }
            if let down = event(.leftMouseDown) { window.sendEvent(down) }
        }
    }
    static var showCompanion: (() -> Void)?
    static var openMain: (() -> Void)?
    static var openSettings: (() -> Void)?
    static var openMCPActivity: (() -> Void)?
    static var openMonthlyReview: ((Date) -> Void)?
    static var openReviewDock: (() -> Void)?
    static var toggleReviewDock: (() -> Void)?
    static var onNewProposals: (([AgentProposal]) -> Void)?
    static var pendingMonthlyReview: String?
    static var navigate: ((Destination) -> Void)?
}

/// Owns background refresh, renewal posting, outbox watching, auto-apply, and notifications
/// at app scope so Unifai stays fully alive as an agentic companion even when the main window is closed.
@MainActor final class AppCoordinator {
    private let store: AppStore
    private let fixtureMode: Bool
    private let proposalWatcher = ProposalWatcher()
    private var backgroundLoop: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var started = false

    init(store: AppStore, fixtureMode: Bool) {
        self.store = store
        self.fixtureMode = fixtureMode
    }

    func start() {
        guard !started else { return }
        started = true

        // Process any proposals already sitting in outbox on launch, then watch continuously via kqueue.
        let initialAuto = store.processAutoApplicableProposals()
        if !initialAuto.isEmpty { Notifier.shared.notifyAutoApplied(initialAuto, store: store) }
        if !store.pendingProposals.isEmpty { Notifier.shared.notifyNewProposals(store) }

        proposalWatcher.start(directory: store.proposalOutbox.directory) { [weak self] in
            guard let self else { return }
            let previousIDs = Set(self.store.pendingProposals.map(\.id))
            let autoApplied = self.store.processAutoApplicableProposals()
            if !autoApplied.isEmpty {
                Notifier.shared.notifyAutoApplied(autoApplied, store: self.store)
            }
            let added = self.store.pendingProposals.filter { !previousIDs.contains($0.id) }
            if !added.isEmpty {
                AppRuntime.onNewProposals?(added)
                Notifier.shared.notifyNewProposals(self.store)
            }
        }

        store.$state
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                Notifier.shared.evaluate(self.store)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                try? self.store.captureCurrentMonthBudget()
                self.announce(self.store.recordDueRenewals())
                self.announce(self.store.closePayAsYouGoPeriods())
                let autoApplied = self.store.processAutoApplicableProposals()
                if !autoApplied.isEmpty { Notifier.shared.notifyAutoApplied(autoApplied, store: self.store) }
            }
            .store(in: &cancellables)

        backgroundLoop = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? self.store.captureCurrentMonthBudget()
                if !self.fixtureMode { try? await self.store.refreshMCPActivity() }
                self.announce(self.store.recordDueRenewals())
                self.announce(self.store.closePayAsYouGoPeriods())
                await self.store.refreshRatesIfNeeded()
                await self.store.refreshStaleAccounts()
                self.store.followWalletRepositories()
                await self.store.refreshDueRepositories()
                await self.store.refreshTimeline()
                Notifier.shared.evaluate(self.store)
                try? await Task.sleep(for: .seconds(1800))
            }
        }
    }

    func stop() {
        backgroundLoop?.cancel()
        backgroundLoop = nil
        proposalWatcher.stop()
        cancellables.removeAll()
        started = false
    }

    private func announce(_ recorded: [PaymentRecord]) {
        guard !recorded.isEmpty else { return }
        Notifier.shared.renewalsRecorded(recorded)
        let list = recorded.map { "\($0.description) \($0.money.plainText) on \($0.paidAt.formatted(date: .abbreviated, time: .omitted))" }
        store.notice = "Recorded \(recorded.count) automatic payment\(recorded.count == 1 ? "" : "s"): \(list.joined(separator: "; ")). They are marked Auto until a receipt or invoice confirms them."
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var companion: MenuBarController?
    private var widgets: WidgetPublisher?
    private var coordinator: AppCoordinator?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let icon = AppIconArtwork.render() { NSApp.applicationIconImage = icon }
        Notifier.shared.start()
        if let store = AppRuntime.store {
            companion = MenuBarController(store: store, fixtureMode: AppRuntime.fixtureMode)
            widgets = WidgetPublisher(store: store)
            if AppRuntime.exportGraphDirectory == nil {
                let runner = AppCoordinator(store: store, fixtureMode: AppRuntime.fixtureMode)
                runner.start()
                coordinator = runner
            }
            AppRuntime.showCompanion = { [weak self] in self?.companion?.toggle() }
            if let dir = AppRuntime.exportGraphDirectory {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                    Task { @MainActor in
                        await self.captureGraphSnapshots(store: store, to: dir)
                        NSApp.terminate(nil)
                    }
                }
            }
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.stop()
    }
    @MainActor
    private func captureGraphSnapshots(store: AppStore, to directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await store.refreshStaleAccounts()
        try? await Task.sleep(for: .milliseconds(350))
        let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        func snapshot(destination: Destination, scheme: ColorScheme, appearance: NSAppearance.Name, filename: String) async {
            AppRuntime.initialDestination = destination
            NSApp.appearance = NSAppearance(named: appearance)
            let win = NSWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.appearance = NSAppearance(named: appearance)
            let hosting = NSHostingView(rootView: MainView(fixtureMode: true).environmentObject(store).frame(width: 1440, height: 900).environment(\.colorScheme, scheme))
            hosting.frame = frame
            win.contentView = hosting
            win.makeKeyAndOrderFront(nil)
            hosting.layoutSubtreeIfNeeded()
            win.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(700))
            hosting.layoutSubtreeIfNeeded()
            win.displayIfNeeded()
            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: directory.appendingPathComponent(filename))
                }
            }
            win.orderOut(nil)
        }
        func renderView<V: View>(_ root: V, size: NSSize, scheme: ColorScheme, appearance: NSAppearance.Name, filename: String) async {
            NSApp.appearance = NSAppearance(named: appearance)
            let rect = NSRect(origin: .zero, size: size)
            let win = NSWindow(contentRect: rect, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.appearance = NSAppearance(named: appearance)
            let hosting = NSHostingView(rootView: root.frame(width: size.width, height: size.height).environment(\.colorScheme, scheme))
            hosting.frame = rect
            win.contentView = hosting
            win.makeKeyAndOrderFront(nil)
            hosting.layoutSubtreeIfNeeded()
            win.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(550))
            hosting.layoutSubtreeIfNeeded()
            win.displayIfNeeded()
            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: directory.appendingPathComponent(filename))
                }
            }
            win.orderOut(nil)
        }
        await snapshot(destination: .graph, scheme: .dark, appearance: .darkAqua, filename: "graph-dark.png")
        await snapshot(destination: .graph, scheme: .light, appearance: .aqua, filename: "graph-light.png")
        let cardAccounts = Array(store.state.accounts.filter {
            ["grok-subscription", "claude-subscription", "openrouter", "mcp-service"].contains($0.integrationID)
        }.prefix(4))
        let cardsShowcase = VStack(alignment: .leading, spacing: 16) {
            Text("Wallets · Tracked Plans & Live Balances").font(.system(size: 18, weight: .bold))
            HStack(spacing: 16) {
                ForEach(cardAccounts) { acct in
                    WalletCard(
                        account: acct,
                        paid: Ledger.paidTotals(store.state.payments.filter { $0.accountID == acct.id }),
                        subscription: store.state.activeSubscription(for: acct.id),
                        height: 190
                    )
                    .frame(width: 310)
                }
            }
        }
        .padding(28)
        .background(Palette.canvas)
        await renderView(cardsShowcase, size: NSSize(width: 1350, height: 290), scheme: .dark, appearance: .darkAqua, filename: "wallets-cards-dark.png")
        await renderView(cardsShowcase, size: NSSize(width: 1350, height: 290), scheme: .light, appearance: .aqua, filename: "wallets-cards-light.png")
        if let grokIntegration = Catalogue.integration("grok-subscription") {
            await renderView(
                AccountEditor(integration: grokIntegration, account: nil).environmentObject(store),
                size: NSSize(width: 590, height: 790), scheme: .dark, appearance: .darkAqua, filename: "add-grok-dark.png"
            )
            await renderView(
                AccountEditor(integration: grokIntegration, account: nil).environmentObject(store),
                size: NSSize(width: 590, height: 790), scheme: .light, appearance: .aqua, filename: "add-grok-light.png"
            )
        }
        let prepaidSampleID = store.state.accounts.first { Catalogue.integration($0.integrationID)?.billing == .prepaid }?.id
        await renderView(
            SubscriptionEditor(schedule: nil, resuming: false, initialAccountID: prepaidSampleID).environmentObject(store),
            size: NSSize(width: 580, height: 760), scheme: .dark, appearance: .darkAqua, filename: "sub-guardrail-dark.png"
        )
        await renderView(
            BatchWireSheet().environmentObject(store),
            size: NSSize(width: 820, height: 640), scheme: .dark, appearance: .darkAqua, filename: "batch-wire-dark.png"
        )
        // Showcase the new Renewal Check-In cards (overdue manual + matched payment + zombie Auto guard)
        let mcpAcct = store.state.accounts.first { $0.integrationID == "mcp-service" }
        let claudeAcct = store.state.accounts.first { $0.integrationID == "claude-subscription" }
        let grokAcct = store.state.accounts.first { $0.integrationID == "grok-subscription" }
        let sampleSub1 = SubscriptionSchedule(accountID: mcpAcct?.id, name: "Refero MCP", price: Money(17, "USD"), cadence: .monthly, nextRenewal: Date.now.addingTimeInterval(-4 * 86400), autoRecord: false)
        let sampleSub2 = SubscriptionSchedule(accountID: grokAcct?.id, name: "SuperGrok", price: Money(42, "SGD"), cadence: .monthly, nextRenewal: Date.now.addingTimeInterval(-2 * 86400), autoRecord: false)
        let sampleSub3 = SubscriptionSchedule(accountID: claudeAcct?.id, name: "Claude Max 20x", price: Money(300, "SGD"), cadence: .monthly, nextRenewal: Date.now.addingTimeInterval(20 * 86400), autoRecord: true)
        let sampleMatchedPay = PaymentRecord(accountID: mcpAcct?.id, description: "Refero MCP", kind: .subscription, money: Money(17, "USD"), paidAt: Date.now.addingTimeInterval(-86400))
        let zombiePay1 = PaymentRecord(accountID: claudeAcct?.id, description: "Claude Max 20x", kind: .subscription, money: Money(300, "SGD"), paidAt: Date.now.addingTimeInterval(-35 * 86400), scheduleID: sampleSub3.id)
        let zombiePay2 = PaymentRecord(accountID: claudeAcct?.id, description: "Claude Max 20x", kind: .subscription, money: Money(300, "SGD"), paidAt: Date.now.addingTimeInterval(-5 * 86400), scheduleID: sampleSub3.id)
        let checkInItems: [RenewalCheckIn.Item] = [
            .init(id: "qa-1", schedule: sampleSub1, account: mcpAcct, kind: .dueManual(matchedPayment: sampleMatchedPay), daysOverdue: 4, usageNote: "Used 14 times in the last 30 days", usageIsZero: false, billingHint: "Direct / Stripe"),
            .init(id: "qa-2", schedule: sampleSub2, account: grokAcct, kind: .dueManual(matchedPayment: nil), daysOverdue: 2, usageNote: "0 local MCP calls in the last 30 days", usageIsZero: true, billingHint: "Apple App Store · kennykankush@gmail.com"),
            .init(id: "qa-3", schedule: sampleSub3, account: claudeAcct, kind: .zombieAuto(payments: [zombiePay2, zombiePay1]), daysOverdue: 0, usageNote: nil, usageIsZero: false, billingHint: "Apple App Store · kennykankush@gmail.com")
        ]
        let checkInShowcase = RenewalCheckInSection(
            items: checkInItems, compact: false,
            onConfirmDifferent: { _ in }, onEditPayment: { _ in }, onResume: { _ in }
        )
        .environmentObject(store)
        .padding(24)
        .background(Palette.canvas)
        await renderView(checkInShowcase, size: NSSize(width: 920, height: 540), scheme: .dark, appearance: .darkAqua, filename: "checkin-dark.png")
        await renderView(checkInShowcase, size: NSSize(width: 920, height: 540), scheme: .light, appearance: .aqua, filename: "checkin-light.png")
        await renderView(RenewalConfirmSheet(schedule: sampleSub2).environmentObject(store), size: NSSize(width: 520, height: 390), scheme: .dark, appearance: .darkAqua, filename: "confirm-sheet-dark.png")

        // Showcase v0.10.0 Direction 2: Command Review Dock + Target-Wallet Spotlight + 3-Host Agent Hub
        let outbox = store.proposalOutbox
        let qaTargetAcct = store.state.accounts.first { $0.integrationID == "openrouter" } ?? store.state.accounts.first
        let qaClaudeAcct = store.state.accounts.first { $0.integrationID == "claude-subscription" }
        let qaGrokAcct = store.state.accounts.first { $0.integrationID == "grok-subscription" }
        let qaP1 = AgentProposal(
            idempotencyKey: "qa-demo-topup-1",
            sourceAgent: "antigravity",
            createdAt: Date.now.addingTimeInterval(-15),
            reason: "Logged from developer console receipt screenshot shared in chat",
            action: .recordPayment(accountID: qaTargetAcct?.id, description: "API credit top-up", kind: .topUp, money: Money(10, "USD"), paidAt: Date.now, reference: "INV-2026-1204")
        )
        let qaP2 = AgentProposal(
            idempotencyKey: "qa-demo-wire-2",
            sourceAgent: "claude-code",
            createdAt: Date.now.addingTimeInterval(-240),
            reason: "Matched Apple App Store billing rail on personal email",
            action: .updateAccountWiring(accountID: qaClaudeAcct?.id ?? qaTargetAcct?.id ?? UUID(), label: nil, loginIdentity: "hadidotmulia@gmail.com", loginMethod: "Google", billingPlatform: "Apple App Store", billingIdentity: "kennykankush@gmail.com", tags: ["AI Brain", "AI Dev Tools"], notes: nil)
        )
        let qaP3 = AgentProposal(
            idempotencyKey: "qa-demo-sub-3",
            sourceAgent: "codex",
            createdAt: Date.now.addingTimeInterval(-720),
            reason: "Monthly subscription check from terminal session",
            action: .upsertSubscription(scheduleID: nil, accountID: qaGrokAcct?.id, name: "SuperGrok", price: Money(42, "SGD"), cadence: .monthly, nextRenewal: Date.now.addingTimeInterval(30 * 86400), autoRecord: false, paidAt: Date.now, reference: "APL-90124")
        )
        _ = try? outbox.enqueue(qaP1)
        _ = try? outbox.enqueue(qaP2)
        _ = try? outbox.enqueue(qaP3)
        store.reloadProposals()

        // Composite Direction 2 QA view (non-LazyVGrid so cacheDisplay renders 100% faithfully in dark & light)
        let dockWallets = Array(store.state.accounts.prefix(3))
        let dockShowcase = ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    HStack(spacing: 10) {
                        AppMark(size: 30)
                        Text("Unifai.").font(.system(size: 19, weight: .semibold)).tracking(-0.6)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles").font(.system(size: 12, weight: .bold))
                        Text("Review Queue").font(.system(size: 13, weight: .semibold))
                        Text("\(store.pendingProposals.count)")
                            .font(.system(size: 11, weight: .bold)).monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6.5).frame(height: 19)
                            .background(Capsule().fill(Palette.accentDeep))
                    }
                    .foregroundStyle(Palette.hex(0x0B0B0C))
                    .padding(.horizontal, 14).frame(height: 36)
                    .background(Capsule().fill(Color.white))
                    .overlay(Capsule().strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
                }
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(Capsule().fill(Palette.surface))
                .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))

                HStack(spacing: 18) {
                    ForEach(dockWallets) { acct in
                        let isTarget = acct.id == qaTargetAcct?.id
                        WalletCard(account: acct, paid: Ledger.paidTotals(store.state.payments.filter { $0.accountID == acct.id }),
                                   subscription: store.state.activeSubscription(for: acct.id), height: 190, isProposalTarget: isTarget)
                            .offset(y: isTarget ? -4 : 0)
                            .opacity(isTarget ? 1 : 0.42)
                            .scaleEffect(isTarget ? 1 : 0.985)
                    }
                }
                Spacer()
            }
            .padding(28)

            CommandReviewDock(
                selectedProposalID: .constant(qaP1.id),
                keyboardActive: false,
                onOpenAgents: {},
                onMinimize: {}
            )
            .environmentObject(store)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(Palette.canvas)

        await renderView(dockShowcase, size: NSSize(width: 1180, height: 610), scheme: .dark, appearance: .darkAqua, filename: "review-dock-dark.png")
        await renderView(dockShowcase, size: NSSize(width: 1180, height: 610), scheme: .light, appearance: .aqua, filename: "review-dock-light.png")

        // Also seed 1 approved history item to showcase the 3-Host Agent Access Popover audit trail
        try? outbox.archive(qaP3, status: .approved, now: Date.now.addingTimeInterval(-120))
        store.reloadProposals()
        await renderView(
            AgentAccessPopover(onOpenDock: {}).environmentObject(store).padding(16).background(Palette.canvas),
            size: NSSize(width: 472, height: 590), scheme: .dark, appearance: .darkAqua, filename: "agent-hub-dark.png"
        )
        await renderView(
            AgentAccessPopover(onOpenDock: {}).environmentObject(store).padding(16).background(Palette.canvas),
            size: NSSize(width: 472, height: 590), scheme: .light, appearance: .aqua, filename: "agent-hub-light.png"
        )
        // Clean synthetic QA proposals from fixture outbox
        try? FileManager.default.removeItem(at: outbox.directory)
        store.reloadProposals()

        NSApp.appearance = nil
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    /// Widget taps open unifai://<page> (unifai-dev:// for the dev build).
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let host = urls.first?.host?.lowercased() else { return }
        let destination: Destination? = ["payments": .payments, "wallets": .accounts, "graph": .graph, "timeline": .timeline, "subscriptions": .subscriptions, "overview": .today][host]
        AppRuntime.openMain?()
        if let destination { AppRuntime.navigate?(destination) }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { AppRuntime.openMain?() }
        return true
    }
}

struct MenuPanel: View {
    @EnvironmentObject private var store: AppStore
    let fixtureMode: Bool
    @State private var proposalError: String?
    var body: some View {
        let combined = store.state.displayCurrency.flatMap { target in store.rates.map { Ledger.paidTotals(store.state.payments(in: target, rates: $0).converted) } }
        let totals = combined ?? Ledger.paidTotals(store.state.activePayments)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                AppMark(size: 24)
                Text("Unifai").font(.system(size: 14, weight: .bold))
                Spacer()
                if fixtureMode { Chip(text: "Demo", tint: Palette.warning, symbol: "testtube.2") }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let error = store.loadFailure { InlineNotice(text: error) }
                    if let proposalError { InlineNotice(text: proposalError) }
                    if let first = store.pendingProposals.first {
                        let eval = store.evaluateProposal(first)
                        let pendingCount = store.pendingProposals.count
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Palette.accentDeep)
                                Text(pendingCount == 1 ? "\(first.displayAgentName) proposal" : "\(pendingCount) proposals queued")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Palette.accentDeep)
                                Spacer()
                                if eval.isZeroCash {
                                    Text("0 cash").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                                } else if let delta = eval.netCashDelta.first {
                                    let sign = delta.amount >= 0 ? "+" : "−"
                                    Text("\(sign)\(Money(abs(delta.amount), delta.currency).plainText)")
                                        .font(.system(size: 10, weight: .bold)).monospacedDigit()
                                        .foregroundStyle(delta.amount >= 0 ? Palette.warning : Palette.positive)
                                }
                            }
                            Text(eval.headline)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            if let firstChip = eval.diffChips.first {
                                Text(eval.diffChips.prefix(2).joined(separator: " · "))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                let _ = firstChip
                            }
                            if eval.hasConflicts {
                                Text("Conflicts with another queued proposal — open Review Dock.")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Palette.warning)
                            }
                            HStack(spacing: 6) {
                                if eval.isValid && !eval.hasConflicts {
                                    Button("Approve") {
                                        do {
                                            _ = try store.approveProposal(first.id)
                                            proposalError = nil
                                        } catch {
                                            proposalError = error.localizedDescription
                                        }
                                    }
                                    .buttonStyle(PillButtonStyle(kind: .primary, compact: true))
                                }
                                Button("Reject") {
                                    do {
                                        try store.rejectProposal(first.id)
                                        proposalError = nil
                                    } catch {
                                        proposalError = error.localizedDescription
                                    }
                                }
                                .buttonStyle(PillButtonStyle(compact: true))
                                Spacer()
                                Button(pendingCount > 1 ? "Dock (\(pendingCount))" : "Inspect") {
                                    AppRuntime.openMain?()
                                    AppRuntime.openReviewDock?()
                                    NSApp.activate(ignoringOtherApps: true)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Palette.accentDeep)
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.accent.opacity(0.14)))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.accentDeep.opacity(0.28), lineWidth: 1))
                    }
                    let urgentCheckIns = RenewalCheckIn.urgent(in: store.state)
                    if let first = urgentCheckIns.first {
                        Button {
                            AppRuntime.openMain?()
                            AppRuntime.navigate?(.subscriptions)
                            NSApp.activate(ignoringOtherApps: true)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock.badge.exclamationmark")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(Palette.warning)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(urgentCheckIns.count == 1 ? "Have you paid for \(first.schedule.name)?" : "\(urgentCheckIns.count) renewals need check-in")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("Tap to confirm payment or cancel")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
                            }
                            .padding(11)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.warning.opacity(0.12)))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.warning.opacity(0.28), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                    ZStack(alignment: .topLeading) {
                        MeshBackdrop(colors: Palette.hero)
                        VStack(alignment: .leading, spacing: 6) {
                            if let currency = store.state.monthlyBudget?.currency ?? store.state.displayCurrency {
                                let month = store.state.monthToDateSpend(in: currency, rates: store.rates, includeAccruing: true).spent
                                Text("This month, including usage so far").font(.system(size: 11, weight: .semibold)).opacity(0.85)
                                MoneyText(money: month, size: 22, weight: .heavy)
                                if let budget = store.state.monthlyBudget {
                                    UsageMeter(used: budget.amount > 0 ? NSDecimalNumber(decimal: month.amount / budget.amount).doubleValue : 0, tint: Palette.lime)
                                    Text("of \(budget.amountText) \(budget.currency) budget").font(.system(size: 10, weight: .medium)).opacity(0.75)
                                }
                                Divider().overlay(Color.white.opacity(0.3))
                            }
                            Text("Total paid for AI").font(.system(size: 12, weight: .semibold)).opacity(0.85)
                            if totals.isEmpty { Text("Nothing yet").font(.system(size: 24, weight: .heavy)) }
                            ForEach(totals) { MoneyText(money: $0, size: totals.count > 1 ? 22 : 28, weight: .heavy) }
                            Text(store.state.coverageDescription).font(.system(size: 10, weight: .medium)).opacity(0.75)
                        }
                        .padding(16)
                    }
                    .foregroundStyle(.white)
                    .frame(height: (totals.count > 1 ? 136 : 112) + (store.state.monthlyBudget != nil ? 90 : store.state.displayCurrency != nil ? 62 : 0))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    Text("Wallets").font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                    if store.state.accounts.isEmpty { Text("No accounts connected").font(.system(size: 12)).foregroundStyle(.secondary) }
                    ForEach(store.state.accounts) { account in
                        HStack(spacing: 10) {
                            LogoCircle(integrationID: account.integrationID, size: 32)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(Catalogue.integration(account.integrationID)?.name ?? account.integrationID).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                Text(account.label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                if let snapshot = account.snapshot {
                                    ForEach(snapshot.balances) { MoneyText(money: $0, size: 13) }
                                    if snapshot.balances.isEmpty, let spent = snapshot.reportedConsumption.first { MoneyText(money: spent, size: 13) }
                                    if snapshot.balances.isEmpty, snapshot.reportedConsumption.isEmpty, let plan = snapshot.plan { Text(plan).font(.system(size: 12, weight: .semibold)) }
                                    if let windows = snapshot.allowances, !windows.isEmpty {
                                        Text(windows.map { "\(WalletCard.shortName($0)) \($0.usedPercent)%" }.joined(separator: " · "))
                                            .font(.system(size: 10, weight: .medium)).monospacedDigit()
                                            .foregroundStyle(snapshot.limitReached == true ? Palette.negative : .secondary)
                                    }
                                    if account.lastError != nil || snapshot.isStale() { Chip(text: "Needs attention", tint: Palette.warning) }
                                } else { Text(account.mode == .manual ? "Manual" : "Not refreshed").font(.system(size: 11)).foregroundStyle(.tertiary) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Palette.border).frame(height: 1)
            HStack {
                Button("Open Unifai") { AppRuntime.openMain?() }.buttonStyle(PillButtonStyle(kind: .primary, compact: true))
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(PillButtonStyle(compact: true)).accessibilityLabel("Quit Unifai").keyboardShortcut("q")
            }.padding(12)
        }
        .frame(width: 340, height: 500)
        .background(Palette.canvas)
    }
}

@MainActor final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private var observation: AnyCancellable?
    private weak var store: AppStore?
    init(store: AppStore, fixtureMode: Bool) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.store = store
        super.init()
        observation = store.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.updateTitle() } }
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 340, height: 500)
        popover.contentViewController = NSHostingController(rootView: MenuPanel(fixtureMode: fixtureMode).environmentObject(store))
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Unifai")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Unifai"
            button.setAccessibilityLabel("Unifai")
            button.target = self; button.action = #selector(toggle)
            button.imagePosition = .imageLeading
        }
        updateTitle()
    }

    /// Menu bar text: this month's spend (with pay-as-you-go usage) and Codex's weekly usage when connected.
    private func updateTitle() {
        guard let store, let button = statusItem.button else { return }
        let currency = store.state.monthlyBudget?.currency ?? store.state.displayCurrency ?? SpendSeries.currencies(store.state.activePayments).first
        var parts: [String] = []
        if let currency {
            let spent = store.state.monthToDateSpend(in: currency, rates: store.rates, includeAccruing: true).spent
            parts.append("\(currency) \(Int(NSDecimalNumber(decimal: spent.amount).doubleValue.rounded()))")
        }
        if let weekly = store.state.accounts.first(where: { $0.integrationID == "codex" })?.snapshot?.allowances?.first(where: { $0.windowMinutes == 10080 }) {
            parts.append("Codex \(weekly.usedPercent)%")
        }
        let queued = store.pendingProposals.count
        if queued > 0 {
            parts.append("Review \(queued)")
        }
        button.attributedTitle = NSAttributedString(string: parts.isEmpty ? "" : " " + parts.joined(separator: " · "),
                                                    attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)])
    }
    @objc func toggle() {
        if popover.isShown { popover.performClose(nil) }
        else if let button = statusItem.button {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

private enum StatementMonth {
    /// Parses YYYY-MM in local time.
    static let parser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM"
        return formatter
    }()
}
