import SwiftUI
import AppKit
import UnifaiCore

// MARK: - Live Outbox Directory Watcher

/// Watches `<dataDirectory>/proposals/` via kqueue (`DispatchSourceFileSystemObject`) so any
/// proposal dropped by Claude Code, Codex, or Antigravity appears in the Command Review Dock live.
@MainActor
final class ProposalWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var fileDescriptor: CInt = -1
    private var debounceTask: Task<Void, Never>?
    private var watchingPath: String?
    private var pendingRearm = false

    func start(directory: URL, onChange: @escaping @MainActor () -> Void) {
        if watchingPath == directory.path, source != nil { return }
        stop()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        fileDescriptor = fd
        watchingPath = directory.path
        let dirURL = directory
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete, .attrib],
            queue: DispatchQueue.global(qos: .utility)
        )
        src.setEventHandler { [weak self, weak src] in
            let flags = src?.data ?? []
            let sawStructuralChange = flags.contains(.delete) || flags.contains(.rename)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if sawStructuralChange { self.pendingRearm = true }
                self.debounceTask?.cancel()
                self.debounceTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(160))
                    guard !Task.isCancelled else { return }
                    if self.pendingRearm {
                        self.pendingRearm = false
                        self.stop()
                        self.start(directory: dirURL, onChange: onChange)
                    }
                    onChange()
                }
            }
        }
        src.setCancelHandler { [fd] in
            close(fd)
        }
        source = src
        src.resume()
    }

    func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        if let src = source {
            src.cancel()
            source = nil
            fileDescriptor = -1
        } else if fileDescriptor >= 0 {
            close(fileDescriptor)
            fileDescriptor = -1
        }
        watchingPath = nil
    }

    deinit {
        if let src = source {
            src.cancel()
        } else if fileDescriptor >= 0 {
            close(fileDescriptor)
        }
    }
}

// MARK: - 3-Host Local Agent Connection Detection

struct AgentHostStatus: Identifiable, Equatable {
    let id: String
    let name: String
    let monogram: String
    let configDisplayPath: String
    let connected: Bool
    let setupCommand: String
    let setupLabel: String
}

enum AgentHostDetector {
    static func mcpBinaryPath() -> String? {
        let bundled = Bundle.main.url(forAuxiliaryExecutable: "unifai-mcp")
        let local = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("release/unifai-mcp")
        let installed = URL(fileURLWithPath: "/Applications/Unifai.app/Contents/MacOS/unifai-mcp")
        return [bundled, local, installed]
            .compactMap { $0 }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }?.path
    }

    static func detect(dataDirectory: URL, channel: String) -> [AgentHostStatus] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let defaultDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Unifai", isDirectory: true)
        let customDir = dataDirectory.standardizedFileURL != defaultDir.standardizedFileURL
        let serverName = channel == "release" ? "unifai" : "unifai-\(channel)"
        let binary = mcpBinaryPath() ?? "/Applications/Unifai.app/Contents/MacOS/unifai-mcp"
        let extraFlag = customDir ? " --data-directory \"\(dataDirectory.standardizedFileURL.path)\"" : ""

        // 1. Claude Code (~/.claude.json)
        let claudeURL = home.appendingPathComponent(".claude.json")
        let claudeConnected = jsonHasMCPServer(at: claudeURL, matching: serverName)
        let claudeCmd = "claude mcp add --scope user \(serverName) -- \"\(binary)\"\(extraFlag)"

        // 2. OpenAI Codex CLI (~/.codex/config.toml)
        let codexURL = home.appendingPathComponent(".codex/config.toml")
        let codexConnected = tomlHasMCPServer(at: codexURL, matching: serverName)
        let codexCmd = "codex mcp add \(serverName) -- \"\(binary)\"\(extraFlag)"

        // 3. Google Antigravity (~/.gemini/config/mcp_config.json or ~/.gemini/antigravity-cli/mcp_config.json)
        let agyConfig1 = home.appendingPathComponent(".gemini/config/mcp_config.json")
        let agyConfig2 = home.appendingPathComponent(".gemini/antigravity-cli/mcp_config.json")
        let agyConnected = jsonHasMCPServer(at: agyConfig1, matching: serverName) || jsonHasMCPServer(at: agyConfig2, matching: serverName)
        let agyArgs = customDir ? "[\"--data-directory\", \"\(dataDirectory.standardizedFileURL.path)\"]" : "[]"
        let agySnippet = """
        {
          "mcpServers": {
            "\(serverName)": {
              "command": "\(binary)",
              "args": \(agyArgs)
            }
          }
        }
        """

        return [
            AgentHostStatus(id: "claude", name: "Claude Code", monogram: "C", configDisplayPath: "~/.claude.json",
                            connected: claudeConnected, setupCommand: claudeCmd, setupLabel: "Copy CLI command"),
            AgentHostStatus(id: "codex", name: "OpenAI Codex CLI", monogram: "X", configDisplayPath: "~/.codex/config.toml",
                            connected: codexConnected, setupCommand: codexCmd, setupLabel: "Copy CLI command"),
            AgentHostStatus(id: "antigravity", name: "Google Antigravity", monogram: "A", configDisplayPath: "~/.gemini/config/mcp_config.json",
                            connected: agyConnected, setupCommand: agySnippet, setupLabel: "Copy JSON config")
        ]
    }

    private static func jsonHasMCPServer(at url: URL, matching serverName: String) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any] else { return false }
        return servers[serverName] != nil || servers["unifai"] != nil
    }

    private static func tomlHasMCPServer(at url: URL, matching serverName: String) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return text.contains("[mcp_servers.\(serverName)]")
            || text.contains("[mcp_servers.\"\(serverName)\"]")
            || text.contains("[mcp_servers.unifai]")
    }
}

// MARK: - Wrapping Chip Layout

private struct ProposalFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxWidth, widest), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Direction 2: Floating Command Review Dock

@MainActor
private final class DockKeyBridge: ObservableObject {
    private var monitor: Any?
    var handler: ((NSEvent) -> NSEvent?)?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handler?(event) ?? event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

struct CommandReviewDock: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selectedProposalID: UUID?
    let keyboardActive: Bool
    let onOpenAgents: () -> Void
    let onMinimize: () -> Void

    @State private var actionError: String?
    @StateObject private var keyBridge = DockKeyBridge()

    private var proposals: [AgentProposal] { store.pendingProposals }

    private var currentIndex: Int {
        guard !proposals.isEmpty else { return 0 }
        if let id = selectedProposalID, let idx = proposals.firstIndex(where: { $0.id == id }) {
            return idx
        }
        return 0
    }

    private var currentProposal: AgentProposal? {
        guard proposals.indices.contains(currentIndex) else { return nil }
        return proposals[currentIndex]
    }

    var body: some View {
        if let proposal = currentProposal {
            let eval = store.evaluateProposal(proposal)
            let validCount = proposals.filter {
                let e = store.evaluateProposal($0)
                return e.isValid && !e.hasConflicts
            }.count
            VStack(alignment: .leading, spacing: 14) {
                headerRow(proposal: proposal)
                bodyRow(proposal: proposal, eval: eval)
                if !eval.conflicts.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).padding(.top, 1)
                        Text(eval.conflicts.joined(separator: " "))
                            .font(.system(size: 11.5, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(Palette.warning)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.warning.opacity(0.14)))
                }
                if let actionError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                        Text(actionError).font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Palette.negative)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.negative.opacity(0.12)))
                }
                footerRow(proposal: proposal, eval: eval, validCount: validCount)
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            .frame(maxWidth: 780)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Palette.surface.opacity(colorScheme == .dark ? 0.84 : 0.92)))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.62 : 0.16), radius: 34, y: 16)
            .onAppear {
                updateKeyHandler()
                keyBridge.start()
            }
            .onDisappear { keyBridge.stop() }
            .onChange(of: keyboardActive) { _, _ in updateKeyHandler() }
            .onChange(of: store.pendingProposals) { _, _ in updateKeyHandler() }
            .onChange(of: selectedProposalID) { _, _ in updateKeyHandler() }
            .onChange(of: proposal.id) { _, _ in actionError = nil; updateKeyHandler() }
        }
    }

    private func headerRow(proposal: AgentProposal) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 10.5, weight: .bold))
                Text("\(proposal.displayAgentName) · \(relativeTime(proposal.createdAt))")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(Palette.accentInk)
            .padding(.horizontal, 10).frame(height: 24)
            .background(Capsule().fill(Palette.accent.opacity(colorScheme == .dark ? 0.18 : 0.11)))

            Text(proposal.shortKeyTag)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            if proposals.count > 1 {
                HStack(spacing: 6) {
                    dockIconButton(symbol: "chevron.left", label: "Previous proposal") { step(-1) }
                    Text("\(currentIndex + 1) of \(proposals.count)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 38)
                    dockIconButton(symbol: "chevron.right", label: "Next proposal") { step(1) }
                }
            } else {
                Text("1 of 1")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }

            Button(action: onOpenAgents) {
                HStack(spacing: 4) {
                    Circle().fill(Palette.positive).frame(width: 6, height: 6)
                    Text("Agents").font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9).frame(height: 26)
                .background(Capsule().fill(Palette.raised))
                .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Connected coding agents & proposal history")

            dockIconButton(symbol: "chevron.down", label: "Minimize review dock", action: onMinimize)
                .help("Minimize to top bar (⌘J)")
        }
    }

    private func bodyRow(proposal: AgentProposal, eval: AgentProposalGuardrails.Evaluation) -> some View {
        HStack(alignment: .top, spacing: 14) {
            LogoCircle(integrationID: eval.integrationID, size: 40, symbol: actionSymbol(proposal.action))
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 8) {
                Text(eval.headline)
                    .font(.system(size: 16.5, weight: .bold))
                    .tracking(-0.25)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if let reason = proposal.reason, !reason.isEmpty {
                    Text("“\(reason)”")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ProposalFlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(eval.diffChips, id: \.self) { chip in
                        Text(chip)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.86) : Color.primary.opacity(0.85))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.raised))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
                    }
                    ForEach(eval.checks) { check in
                        checkChip(check)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func checkChip(_ check: AgentProposalGuardrails.Check) -> some View {
        let tint: Color
        let symbol: String
        switch check.level {
        case .ok: tint = Palette.positive; symbol = "checkmark"
        case .warning: tint = Palette.warning; symbol = "exclamationmark.triangle.fill"
        case .error: tint = Palette.negative; symbol = "xmark.octagon.fill"
        }
        return HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
            Text(check.message).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.12)))
    }

    private func footerRow(proposal: AgentProposal, eval: AgentProposalGuardrails.Evaluation, validCount: Int) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                keyHint("Y", "Approve")
                keyHint("N", "Reject")
                if proposals.count > 1 { keyHint("←/→", "Next") }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button("Reject") { reject(proposal) }
                    .buttonStyle(PillButtonStyle(kind: .secondary, compact: true))

                if validCount > 1 {
                    Button("Approve All (\(validCount))") { approveAll() }
                        .buttonStyle(PillButtonStyle(kind: .secondary, compact: true))
                }

                Button { approve(proposal) } label: {
                    Label("Approve & Apply", systemImage: "checkmark")
                }
                .buttonStyle(PillButtonStyle(kind: .lime, compact: true))
                .disabled(!eval.isValid)
            }
        }
        .padding(.top, 12)
        .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
    }

    private func keyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.85))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.raised))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.14), lineWidth: 1))
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private func dockIconButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Palette.raised))
                .overlay(Circle().strokeBorder(Palette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func step(_ delta: Int) {
        guard !proposals.isEmpty else { return }
        let next = (currentIndex + delta + proposals.count) % proposals.count
        withAnimation(.snappy(duration: 0.22)) {
            selectedProposalID = proposals[next].id
        }
    }

    private func approve(_ proposal: AgentProposal) {
        let nextID = nextIDAfterRemoving(proposal.id)
        do {
            try store.approveProposal(proposal.id)
            actionError = nil
            withAnimation(.snappy(duration: 0.22)) { selectedProposalID = nextID }
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func reject(_ proposal: AgentProposal) {
        let nextID = nextIDAfterRemoving(proposal.id)
        do {
            try store.rejectProposal(proposal.id)
            actionError = nil
            withAnimation(.snappy(duration: 0.22)) { selectedProposalID = nextID }
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func approveAll() {
        do {
            _ = try store.approveAllValidProposals()
            actionError = nil
            selectedProposalID = store.pendingProposals.first?.id
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func nextIDAfterRemoving(_ id: UUID) -> UUID? {
        let remaining = proposals.filter { $0.id != id }
        guard !remaining.isEmpty else { return nil }
        let idx = min(currentIndex, remaining.count - 1)
        return remaining[idx].id
    }

    private func updateKeyHandler() {
        let active = keyboardActive
        let current = currentProposal
        let count = proposals.count
        keyBridge.handler = { event in
            guard active else { return event }
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            guard mods.isEmpty else { return event }
            if NSApp.keyWindow?.attachedSheet != nil { return event }
            let responder = NSApp.keyWindow?.firstResponder
            if responder is NSTextView || responder is NSTextField { return event }
            guard let proposal = current else { return event }
            switch event.keyCode {
            case 123: // Left arrow
                if count > 1 { step(-1); return nil }
            case 124: // Right arrow
                if count > 1 { step(1); return nil }
            case 53: // Escape minimizes dock
                onMinimize(); return nil
            default:
                let chars = event.charactersIgnoringModifiers?.lowercased()
                if chars == "y" {
                    if store.evaluateProposal(proposal).isValid { approve(proposal) }
                    return nil
                } else if chars == "n" {
                    reject(proposal)
                    return nil
                }
            }
            return event
        }
    }

    private func actionSymbol(_ action: AgentProposal.Action) -> String {
        switch action {
        case .recordPayment: return "arrow.up.right.circle.fill"
        case .editPayment: return "pencil.circle.fill"
        case .confirmPayment: return "checkmark.seal.fill"
        case .supersedePayment: return "arrow.triangle.2.circlepath.circle.fill"
        case .voidPayment: return "minus.circle.fill"
        case .restorePayment: return "arrow.uturn.backward.circle.fill"
        case .recordCreditGrant: return "gift.fill"
        case .voidCreditGrant: return "gift"
        case .upsertSubscription: return "repeat.circle.fill"
        case .planChange: return "arrow.up.arrow.down.circle.fill"
        case .renewalAction: return "calendar.badge.checkmark"
        case .removeSubscription: return "trash.circle"
        case .updateAccountWiring: return "point.3.connected.trianglepath.dotted"
        case .createManualWallet: return "wallet.pass.fill"
        case .switchAccountToManual: return "hand.raised.circle.fill"
        case .removeAccount: return "wallet.pass"
        case .setLowBalanceAlert: return "bell.badge.fill"
        case .importReceiptBatch: return "doc.text.fill"
        case .updateSettings: return "slider.horizontal.3"
        case .requestRefresh: return "arrow.clockwise"
        case .linkMCPPurchase: return "puzzlepiece.extension.fill"
        case .changeSet: return "square.stack.3d.up.fill"
        }
    }

    private func relativeTime(_ date: Date) -> String {
        let seconds = Int(Date.now.timeIntervalSince(date))
        if seconds < 45 { return "just now" }
        return date.formatted(.relative(presentation: .named))
    }
}

// MARK: - 3-Host Agent Access Hub Popover

struct AgentAccessPopover: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    var onOpenDock: (() -> Void)? = nil

    @State private var hosts: [AgentHostStatus] = []
    @State private var copiedHostID: String?
    @State private var capInput: String = ""
    @State private var policyError: String?

    private var connectedCount: Int { hosts.filter(\.connected).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Agent Access")
                            .font(.system(size: 16, weight: .bold))
                            .tracking(-0.3)
                        Text("unifai-mcp v0.5")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Palette.accentInk)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Palette.accent.opacity(0.16)))
                    }
                    Text("\(connectedCount) of \(hosts.count) local coding agents wired")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !store.pendingProposals.isEmpty, let onOpenDock {
                    Button { onOpenDock() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles").font(.system(size: 10, weight: .bold))
                            Text("Review (\(store.pendingProposals.count))")
                        }
                    }
                    .buttonStyle(PillButtonStyle(kind: .lime, compact: true))
                }
            }

            // 3 Connected Hosts
            VStack(spacing: 8) {
                ForEach(hosts) { host in
                    hostRow(host)
                }
            }

            // Agent Autonomy Policy
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.accentInk)
                    Text("Agent Autonomy Mode")
                        .font(.system(size: 12, weight: .bold))
                    Spacer()
                    Text(store.state.effectiveAutoApplyMode.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Picker("Autonomy", selection: Binding(
                    get: { store.state.effectiveAutoApplyMode },
                    set: { mode in
                        do {
                            try store.setAgentAutoApply(mode: mode)
                            policyError = nil
                        } catch { policyError = error.localizedDescription }
                    }
                )) {
                    Text("Supervised").tag(AgentAutoApplyMode.supervised)
                    Text("0-Cash Auto").tag(AgentAutoApplyMode.metadataOnly)
                    Text("Autopilot").tag(AgentAutoApplyMode.autopilot)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(store.state.effectiveAutoApplyMode.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if store.state.effectiveAutoApplyMode == .autopilot {
                    HStack(spacing: 8) {
                        Text("Max auto-apply net delta:")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("50", text: $capInput)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 68)
                            .font(.system(size: 11.5, design: .monospaced))
                        Text(store.state.effectiveAutoApplyCap.currency)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Button("Save") {
                            if let amt = Money.parseAmount(capInput), amt > 0 {
                                do {
                                    try store.setAgentAutoApply(mode: .autopilot, cap: Money(amt, store.state.effectiveAutoApplyCap.currency))
                                    policyError = nil
                                } catch { policyError = error.localizedDescription }
                            } else {
                                policyError = "Enter a positive cap amount."
                            }
                        }
                        .buttonStyle(PillButtonStyle(compact: true))
                    }
                }
                if let policyError {
                    Text(policyError).font(.system(size: 11)).foregroundStyle(Palette.negative)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.raised))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))

            // Security Contract
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.positive)
                    Text("Agent-Proof Security Contract")
                        .font(.system(size: 12, weight: .bold))
                }
                VStack(alignment: .leading, spacing: 5) {
                    contractLine("Single-writer safety", "Agents write only append-only proposals/, never state.json.")
                    contractLine("Zero secrets & offline", "unifai-mcp never opens Keychain or touches the network.")
                    contractLine("Reversible & auditable", "Soft-void ledger + atomic Change Sets + conflict guardrails.")
                }
                HStack(spacing: 6) {
                    capabilityPill("11 read tools")
                    capabilityPill("8 write/queue tools")
                    capabilityPill("Atomic Change Sets")
                }
                .padding(.top, 2)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.raised))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))

            // Recent Audit Trail
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Recent Proposal Activity")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !store.proposalHistory.isEmpty {
                        Text("\(store.proposalHistory.count) logged")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                }
                if store.proposalHistory.isEmpty {
                    Text("Approved and rejected agent proposals will appear here with full provenance.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 6) {
                        ForEach(store.proposalHistory.prefix(4)) { item in
                            historyRow(item)
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 440)
        .background(Palette.surface)
        .onAppear {
            refreshHosts()
            capInput = store.state.effectiveAutoApplyCap.amount.description
        }
    }

    private func hostRow(_ host: AgentHostStatus) -> some View {
        let isCopied = copiedHostID == host.id
        return HStack(spacing: 11) {
            ZStack {
                Circle().fill(host.connected ? Palette.accent.opacity(0.16) : Palette.raised)
                Text(host.monogram)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(host.connected ? Palette.accentInk : .secondary)
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(host.name)
                        .font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 4) {
                        Circle()
                            .fill(host.connected ? Palette.positive : Color.secondary.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text(host.connected ? "Connected" : "Not wired")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(host.connected ? Palette.positive : .secondary)
                    }
                }
                Text(host.configDisplayPath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(host.setupCommand, forType: .string)
                withAnimation(.easeOut(duration: 0.15)) { copiedHostID = host.id }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    if copiedHostID == host.id { withAnimation { copiedHostID = nil } }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .semibold))
                    Text(isCopied ? "Copied" : (host.connected ? "Copy" : "Setup"))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(isCopied ? Palette.positive : .primary)
                .padding(.horizontal, 10).frame(height: 26)
                .background(Capsule().fill(Palette.raised))
                .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help(host.setupLabel)
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(colorScheme == .dark ? Color.white.opacity(0.03) : Color.black.opacity(0.025)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
    }

    private func contractLine(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•").foregroundStyle(.tertiary)
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary)
                + Text(" — \(detail)").font(.system(size: 11.5)).foregroundStyle(.secondary)
        }
    }

    private func capabilityPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
    }

    private func historyRow(_ proposal: AgentProposal) -> some View {
        let headline = proposal.resolvedHeadline ?? store.evaluateProposal(proposal).headline
        let (symbol, tint, statusLabel): (String, Color, String) = {
            switch proposal.status {
            case .approved: return ("checkmark.circle.fill", Palette.positive, "Approved")
            case .rejected: return ("xmark.circle.fill", .secondary, "Rejected")
            case .withdrawn: return ("arrow.uturn.backward.circle.fill", Palette.warning, "Withdrawn")
            case .pending: return ("clock.fill", Palette.accentInk, "Pending")
            }
        }()
        return HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(headline)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text("\(proposal.displayAgentName) · \((proposal.resolvedAt ?? proposal.createdAt).formatted(.relative(presentation: .named)))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            Text(statusLabel)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(tint.opacity(0.14)))
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.raised.opacity(0.65)))
    }

    private func refreshHosts() {
        hosts = AgentHostDetector.detect(dataDirectory: store.repository.directory, channel: AppRuntime.channel)
    }
}
