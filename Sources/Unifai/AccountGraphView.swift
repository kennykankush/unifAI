import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UnifaiCore

// MARK: - Anchor Geometry Preference

private struct GraphNodeAnchorsKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private enum GraphSelection: Equatable {
    case spine(String)
    case wallet(UUID)
}

// MARK: - Cluster Constellations Canvas View

struct AccountGraphView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let openWallet: (UUID) -> Void
    let editAccount: (ConnectedAccount) -> Void
    let editPlan: (ConnectedAccount) -> Void
    let addAccount: () -> Void

    @State private var lens: AccountGraphLens = .byTag
    @State private var selection: GraphSelection?
    @State private var splitOnly = false
    @State private var zoom: CGFloat = 1.0
    @State private var dropTargetIsland: String?
    @State private var showingNewTag = false
    @State private var newTagName = ""
    @State private var wiringAccount: ConnectedAccount?
    @State private var showingBatchWire = false
    @State private var didInitializeSelection = false
    @Namespace private var lensNamespace

    private var graph: AccountGraph {
        let built = AccountGraph.build(state: store.state, rates: store.rates, lens: lens)
        guard splitOnly else { return built }
        let splitIDs = Set(store.state.accounts.filter(\.hasSplitIdentity).map(\.id))
        let filterIslands: ([AccountGraph.Island]) -> [AccountGraph.Island] = { islands in
            islands.compactMap { island in
                let kept = island.wallets.filter { splitIDs.contains($0.id) }
                guard !kept.isEmpty else { return nil }
                var copy = island; copy.wallets = kept
                return copy
            }
        }
        let filteredTethers = built.tethers.filter { splitIDs.contains($0.walletID) }
        let keptAnchors = Set(filteredTethers.map(\.anchorID))
        return AccountGraph(
            lens: built.lens,
            leftIslands: filterIslands(built.leftIslands),
            rightIslands: filterIslands(built.rightIslands),
            spine: built.spine.filter { keptAnchors.contains($0.id) },
            tethers: filteredTethers,
            summary: built.summary
        )
    }

    private func activeWalletIDs(in graph: AccountGraph) -> Set<UUID>? {
        switch selection {
        case .none: return nil
        case .wallet(let id): return [id]
        case .spine(let anchorID):
            return Set(graph.tethers.filter { $0.anchorID == anchorID }.map(\.walletID))
        }
    }

    private func activeAnchorIDs(in graph: AccountGraph) -> Set<String>? {
        switch selection {
        case .none: return nil
        case .spine(let anchorID): return [anchorID]
        case .wallet(let walletID):
            return Set(graph.tethers.filter { $0.walletID == walletID }.map(\.anchorID))
        }
    }

    var body: some View {
        let currentGraph = graph
        ZStack(alignment: .top) {
            // 1. Subtle even dot-grid canvas ground
            DotGridCanvas(isDark: colorScheme == .dark)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .easeOut(duration: 0.18)) {
                        selection = nil
                    }
                }

            // 2. Main spatial constellation board
            if store.state.accounts.isEmpty {
                emptyCanvasState
            } else {
                ScrollView([.horizontal, .vertical], showsIndicators: false) {
                    constellationBoard(currentGraph)
                        .scaleEffect(zoom, anchor: .top)
                        .padding(.top, FloatingBar.reserved + 66)
                        .padding(.bottom, 114)
                        .padding(.horizontal, 36)
                        .frame(minWidth: 1180, minHeight: 740, alignment: .top)
                        .frame(maxWidth: .infinity)
                }
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            zoom = min(1.25, max(0.75, value))
                        }
                )
            }

            // 3. Top floating Lens Switcher + Controls
            if !store.state.accounts.isEmpty {
                topControls(currentGraph)
                    .padding(.top, FloatingBar.reserved + 10)
                    .padding(.horizontal, 24)
            }

            // 4. Raycast-style Floating Bottom Inspector Dock
            if !store.state.accounts.isEmpty {
                VStack {
                    Spacer()
                    bottomDock(currentGraph)
                        .padding(.bottom, 18)
                        .padding(.horizontal, 24)
                }
            }
        }
        .onAppear {
            guard !didInitializeSelection else { return }
            didInitializeSelection = true
            // Highlight an Apple/intermediary rail hub first when one exists, so split-billing reads immediately.
            if let rail = currentGraph.spine.first(where: {
                if case .billingRail = $0.kind { return true }
                return false
            }) {
                selection = .spine(rail.id)
            }
        }
        .onChange(of: lens) { _, _ in
            selection = nil
        }
        .popover(item: $wiringAccount) { account in
            QuickWiringPopover(account: account) { wiringAccount = nil }
                .environmentObject(store)
        }
        .sheet(isPresented: $showingBatchWire) {
            BatchWireSheet()
                .environmentObject(store)
        }
    }

    // MARK: - Top Controls

    private func topControls(_ graph: AccountGraph) -> some View {
        ZStack {
            // Centered Lens Switcher capsule
            HStack(spacing: 4) {
                ForEach(AccountGraphLens.allCases) { option in
                    let active = lens == option
                    Button {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .snappy(duration: 0.24)) {
                            lens = option
                        }
                    } label: {
                        Text(option.rawValue)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(active ? (colorScheme == .dark ? Color.black : Color.white) : Color.secondary)
                            .padding(.horizontal, 14)
                            .frame(height: 30)
                            .background {
                                if active {
                                    Capsule()
                                        .fill(colorScheme == .dark ? Color(nsColor: Palette.rgb(0xF4F4F6)) : Color.primary)
                                        .matchedGeometryEffect(id: "graph-lens", in: lensNamespace)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(Capsule().fill(Palette.surface.opacity(0.92)))
            .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.08), radius: 16, y: 8)

            // Left & right utility capsules
            HStack(spacing: 8) {
                if graph.summary.unwiredCount > 0 {
                    Button { showingBatchWire = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.horizontal.circle.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(colorScheme == .dark ? Palette.lime : Palette.accent)
                            Text("Wire \(graph.summary.unwiredCount) account\(graph.summary.unwiredCount == 1 ? "" : "s")")
                                .font(.system(size: 11.5, weight: .semibold))
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 12).frame(height: 32)
                        .foregroundStyle(Color.primary)
                        .background(Capsule().fill(Palette.surface.opacity(0.92)))
                        .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Quickly assign sign-in identities, billing rails and tags across all accounts in one screen")
                }

                if graph.summary.splitCount > 0 {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { splitOnly.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Palette.warning).frame(width: 6, height: 6)
                            Text("Split Billing · \(graph.summary.splitCount)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 12).frame(height: 32)
                        .foregroundStyle(splitOnly ? Color.black : Color.primary)
                        .background(Capsule().fill(splitOnly ? Palette.warning : Palette.surface.opacity(0.9)))
                        .overlay(Capsule().strokeBorder(splitOnly ? Color.clear : Palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if lens == .byTag {
                    Button { showingNewTag = true } label: {
                        Label("New Tag Island", systemImage: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(Capsule().fill(Palette.surface.opacity(0.92)))
                            .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showingNewTag, arrowEdge: .bottom) {
                        newTagPopover
                    }
                }

                HStack(spacing: 2) {
                    Button { withAnimation(.easeOut(duration: 0.15)) { zoom = max(0.75, zoom - 0.1) } } label: {
                        Image(systemName: "minus").font(.system(size: 11, weight: .bold)).frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    Button { withAnimation(.easeOut(duration: 0.15)) { zoom = 1.0 } } label: {
                        Text("\(Int(round(zoom * 100)))%")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 42, height: 26)
                    }
                    .buttonStyle(.plain)
                    Button { withAnimation(.easeOut(duration: 0.15)) { zoom = min(1.25, zoom + 0.1) } } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .bold)).frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4).frame(height: 32)
                .background(Capsule().fill(Palette.surface.opacity(0.92)))
                .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
            }
        }
    }

    private var newTagPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Tag Island").font(.system(size: 14, weight: .bold))
            Text("Add a custom stack group like Research, Side Project, or Client A, then drag wallets onto it.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Tag name", text: $newTagName, prompt: Text("e.g. Side Projects"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { createCustomTag() }
            HStack {
                Spacer()
                Button("Cancel") { showingNewTag = false; newTagName = "" }
                Button("Add Island") { createCustomTag() }
                    .buttonStyle(.borderedProminent)
                    .disabled(newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 290)
    }

    private func createCustomTag() {
        do {
            try store.addCustomTag(newTagName)
            newTagName = ""
            showingNewTag = false
        } catch {
            store.notice = error.localizedDescription
        }
    }

    // MARK: - Spatial Constellation Board

    private func constellationBoard(_ graph: AccountGraph) -> some View {
        let hotWallets = activeWalletIDs(in: graph)
        let hotAnchors = activeAnchorIDs(in: graph)

        return HStack(alignment: .top, spacing: 66) {
            // Left Islands Column
            VStack(alignment: .leading, spacing: 24) {
                ForEach(graph.leftIslands) { island in
                    islandCard(island, hotWallets: hotWallets)
                }
            }
            .frame(width: 416)

            // Center Identity & Billing Spine
            VStack(spacing: 12) {
                Text(spineHeader(for: graph.lens))
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 2)

                ForEach(graph.spine) { anchor in
                    spineCard(anchor, isSelected: selection == .spine(anchor.id),
                              isHighlighted: hotAnchors?.contains(anchor.id) ?? false,
                              isDimmed: hotAnchors != nil && !(hotAnchors?.contains(anchor.id) ?? false))
                }
            }
            .frame(width: 286)

            // Right Islands Column
            VStack(alignment: .leading, spacing: 24) {
                ForEach(graph.rightIslands) { island in
                    islandCard(island, hotWallets: hotWallets)
                }
            }
            .frame(width: 416)
        }
        .backgroundPreferenceValue(GraphNodeAnchorsKey.self) { anchors in
            GeometryReader { proxy in
                Canvas { context, _ in
                    for tether in graph.tethers {
                        guard let anchorBound = anchors[tether.anchorID],
                              let walletBound = anchors["wallet-\(tether.walletID.uuidString)"] else { continue }
                        let aRect = proxy[anchorBound]
                        let wRect = proxy[walletBound]
                        let isLeftWallet = wRect.maxX < aRect.minX
                        let start = CGPoint(x: isLeftWallet ? aRect.minX : aRect.maxX, y: aRect.midY)
                        let end = CGPoint(x: isLeftWallet ? wRect.maxX : wRect.minX, y: wRect.midY)
                        let midX = (start.x + end.x) / 2

                        var path = Path()
                        path.move(to: start)
                        path.addCurve(to: end, control1: CGPoint(x: midX, y: start.y), control2: CGPoint(x: midX, y: end.y))

                        let isHot: Bool = {
                            switch selection {
                            case .none: return false
                            case .spine(let id): return tether.anchorID == id
                            case .wallet(let id): return tether.walletID == id
                            }
                        }()
                        let hasSelection = selection != nil

                        let strokeColor: Color
                        let lineWidth: CGFloat
                        if tether.kind == .login {
                            let activeColor = colorScheme == .dark ? Palette.hex(0xB2A0FF) : Palette.accentDeep
                            strokeColor = isHot ? activeColor : activeColor.opacity(hasSelection ? 0.16 : 0.30)
                            lineWidth = isHot ? 2.0 : 1.2
                            context.stroke(path, with: .color(strokeColor), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [4, 5]))
                        } else {
                            let activeColor = colorScheme == .dark ? Palette.lime : Palette.positive
                            let idleColor = colorScheme == .dark ? Color.white : Color.black
                            strokeColor = isHot ? activeColor : idleColor.opacity(hasSelection ? 0.12 : 0.22)
                            lineWidth = isHot ? 2.25 : 1.3
                            context.stroke(path, with: .color(strokeColor), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        }

                        if isHot {
                            for pt in [start, end] {
                                let dotRect = CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7)
                                context.fill(Path(ellipseIn: dotRect), with: .color(Palette.canvas))
                                context.stroke(Path(ellipseIn: dotRect), with: .color(strokeColor), lineWidth: 1.75)
                            }
                        }
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func spineHeader(for lens: AccountGraphLens) -> String {
        switch lens {
        case .byTag: return "IDENTITY & BILLING SPINE"
        case .byIdentity: return "BILLING RAILS SPINE"
        case .byBillingRail: return "STACK LAYERS SPINE"
        }
    }

    // MARK: - Tag / Identity / Rail Island

    private func islandCard(_ island: AccountGraph.Island, hotWallets: Set<UUID>?) -> some View {
        let accent = Palette.tagColor(island.tagKey)
        let isDropHover = dropTargetIsland == island.id
        let islandFill = colorScheme == .dark
            ? Color.white.opacity(isDropHover ? 0.055 : 0.024)
            : Color.black.opacity(isDropHover ? 0.045 : 0.022)
        let strokeColor = isDropHover
            ? accent.opacity(0.85)
            : (colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.12))

        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Circle().fill(accent).frame(width: 7.5, height: 7.5)
                Text(island.title.uppercased())
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.85)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(island.summaryText)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                if island.isCustomEmpty {
                    Button { try? store.removeCustomTag(island.tagKey) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Remove empty tag island")
                }
            }
            .padding(.bottom, 1)

            if island.wallets.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.to.line.compact").font(.system(size: 12, weight: .semibold))
                    Text("Drag any wallet here to assign “\(island.tagKey)”")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface.opacity(0.5)))
            } else {
                VStack(spacing: 10) {
                    ForEach(island.wallets) { node in
                        let isSelected = selection == .wallet(node.id)
                        let isLinked = hotWallets?.contains(node.id) ?? false
                        let isDimmed = hotWallets != nil && !isLinked
                        walletNodeCard(node, isSelected: isSelected, isLinked: isLinked, isDimmed: isDimmed)
                    }
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(islandFill))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(strokeColor, style: StrokeStyle(lineWidth: isDropHover ? 1.5 : 1, dash: isDropHover ? [] : [5, 4]))
        )
        .dropDestination(for: String.self) { items, _ in
            guard lens == .byTag, let raw = items.first, let uuid = UUID(uuidString: raw) else { return false }
            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .snappy(duration: 0.24)) {
                try? store.moveAccountToTag(uuid, targetTag: island.tagKey)
                selection = .wallet(uuid)
            }
            return true
        } isTargeted: { targeted in
            guard lens == .byTag else { return }
            withAnimation(.easeOut(duration: 0.12)) {
                dropTargetIsland = targeted ? island.id : (dropTargetIsland == island.id ? nil : dropTargetIsland)
            }
        }
    }

    // MARK: - Compact Brand-Badged Wallet Node

    private func walletNodeCard(_ node: AccountGraph.WalletNode, isSelected: Bool, isLinked: Bool, isDimmed: Bool) -> some View {
        let brand = Palette.brand(node.account.integrationID)
        let activeBorder = colorScheme == .dark
            ? Color.white.opacity(isSelected ? 0.50 : isLinked ? 0.34 : 0.08)
            : Color.black.opacity(isSelected ? 0.42 : isLinked ? 0.24 : 0.08)
        let cardFill = isSelected || isLinked
            ? (colorScheme == .dark ? Palette.hex(0x1B1C22) : Color.white)
            : Palette.surface

        let card = Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .easeOut(duration: 0.18)) {
                selection = selection == .wallet(node.id) ? nil : .wallet(node.id)
            }
        } label: {
            HStack(spacing: 11) {
                // Brand gradient square carrying Unifai's crisp white logo disc
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(colors: [brand[0], brand[min(2, brand.count - 1)]], startPoint: .topLeading, endPoint: .bottomTrailing))
                    LogoCircle(integrationID: node.account.integrationID, size: 22, onColor: true)
                }
                .frame(width: 34, height: 34)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(node.providerName)
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Text(node.subtitle)
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 2.5) {
                    Text(node.primaryValueText)
                        .font(.system(size: 12.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if let badge = node.badgeText {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(node.badgeIsSplit ? Palette.warning : (badge == "Live" ? Palette.positive : .secondary))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(cardFill))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(activeBorder, lineWidth: isSelected ? 1.35 : 1)
            )
            .overlay(alignment: .top) {
                if colorScheme == .dark {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(colors: [Color.white.opacity(isSelected ? 0.14 : 0.06), .clear], startPoint: .top, endPoint: .bottom))
                        .frame(height: 1)
                        .padding(.horizontal, 10)
                }
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? (isSelected ? 0.58 : 0.38) : 0.06),
                    radius: isSelected ? 14 : 8, y: isSelected ? 6 : 3)
            .opacity(isDimmed ? 0.45 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .anchorPreference(key: GraphNodeAnchorsKey.self, value: .bounds) {
            ["wallet-\(node.id.uuidString)": $0]
        }
        .contextMenu {
            Button("Edit Login, Billing Rail & Tags…") { wiringAccount = node.account }
            Button("Open Wallet Details") { openWallet(node.id) }
            Button("Edit Full Account…") { editAccount(node.account) }
            Divider()
            Menu("Move to Tag Island") {
                ForEach(AccountGraph.allAvailableTags(in: store.state), id: \.self) { tag in
                    Button(tag) { try? store.moveAccountToTag(node.id, targetTag: tag) }
                }
            }
        }

        if lens == .byTag {
            return AnyView(card.draggable(node.id.uuidString))
        } else {
            return AnyView(card)
        }
    }

    // MARK: - Center Spine Card (Billing Rails & Identities)

    private func spineCard(_ anchor: AccountGraph.SpineAnchor, isSelected: Bool, isHighlighted: Bool, isDimmed: Bool) -> some View {
        let activeBorder = colorScheme == .dark
            ? Color.white.opacity(isSelected ? 0.50 : isHighlighted ? 0.34 : 0.11)
            : Color.black.opacity(isSelected ? 0.42 : isHighlighted ? 0.24 : 0.10)
        let cardFill = colorScheme == .dark
            ? (isSelected ? Palette.hex(0x1D1E25) : Palette.hex(0x16161B))
            : Color.white

        return Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .easeOut(duration: 0.18)) {
                selection = selection == .spine(anchor.id) ? nil : .spine(anchor.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    spineBadge(anchor.kind)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(anchor.title)
                            .font(.system(size: 13, weight: .semibold))
                            .tracking(-0.2)
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                        Text(anchor.subtitle)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 6) {
                    if let primaryChip = anchor.primaryChip {
                        Text(primaryChip)
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(colorScheme == .dark ? Palette.lime : Palette.positive)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill((colorScheme == .dark ? Palette.lime : Palette.positive).opacity(0.14)))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(2)
                    }
                    let maxSecondary = (anchor.primaryChip?.contains("+") == true) ? 1 : 2
                    ForEach(anchor.secondaryChips.prefix(maxSecondary), id: \.self) { chip in
                        Text(chip)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(cardFill))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(activeBorder, lineWidth: isSelected ? 1.4 : 1))
            .shadow(color: .black.opacity(colorScheme == .dark ? (isSelected ? 0.62 : 0.44) : 0.08),
                    radius: isSelected ? 18 : 10, y: isSelected ? 8 : 4)
            .opacity(isDimmed ? 0.48 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .anchorPreference(key: GraphNodeAnchorsKey.self, value: .bounds) {
            [anchor.id: $0]
        }
    }

    @ViewBuilder
    private func spineBadge(_ kind: AccountGraph.SpineKind) -> some View {
        switch kind {
        case .billingRail(let platform, _):
            let symbol = BillingRail.preset(named: platform)?.symbol ?? "creditcard"
            let isApple = platform.lowercased().contains("apple")
            ZStack {
                Circle().fill(isApple ? Color(nsColor: Palette.rgb(0xF4F4F6)) : Palette.raised)
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(isApple ? Color(nsColor: Palette.rgb(0x09090A)) : Color.primary)
            }
            .frame(width: 32, height: 32)

        case .identity(let emailOrHandle, _):
            let initials = identityInitials(emailOrHandle)
            let colors = identityGradient(emailOrHandle)
            ZStack {
                Circle().fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(initials).font(.system(size: 11.5, weight: .bold)).foregroundStyle(.white)
            }
            .frame(width: 32, height: 32)

        case .stackTag(let tag):
            let color = Palette.tagColor(tag)
            let symbol = AccountTag.preset(named: tag)?.symbol ?? "tag.fill"
            ZStack {
                Circle().fill(color.opacity(0.18))
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
            }
            .frame(width: 32, height: 32)
        }
    }

    private func identityInitials(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@") { return "@" + String(trimmed.dropFirst().prefix(1)).lowercased() }
        let local = trimmed.split(separator: "@").first.map(String.init) ?? trimmed
        let parts = local.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if parts.count >= 2 { return (String(parts[0].prefix(1)) + String(parts[1].prefix(1))).uppercased() }
        return String(local.prefix(2)).uppercased()
    }

    private func identityGradient(_ raw: String) -> [Color] {
        let lower = raw.lowercased()
        if lower.contains("unassigned") { return [Palette.hex(0x2D2F3A), Palette.hex(0x474A5A)] }
        let sets: [[UInt32]] = [
            [0x5B3CF0, 0x9D6BFF],
            [0x0F8D68, 0x2FD9A0],
            [0x2A2B34, 0x525566],
            [0x0B4FB3, 0x3FA2F2],
            [0xA8401F, 0xEE9466]
        ]
        let hash = lower.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let pick = sets[hash % sets.count]
        return [Palette.hex(pick[0]), Palette.hex(pick[1])]
    }

    // MARK: - Raycast-Style Floating Bottom Inspector Dock

    private func bottomDock(_ graph: AccountGraph) -> some View {
        HStack(spacing: 16) {
            switch selection {
            case .wallet(let id):
                if let node = graph.allWallets.first(where: { $0.id == id }) {
                    walletDockContent(node)
                } else {
                    overviewDockContent(graph)
                }
            case .spine(let anchorID):
                if let anchor = graph.spine.first(where: { $0.id == anchorID }) {
                    spineDockContent(anchor, graph: graph)
                } else {
                    overviewDockContent(graph)
                }
            case .none:
                overviewDockContent(graph)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 1020)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Palette.surface.opacity(colorScheme == .dark ? 0.92 : 0.96))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.09), lineWidth: 1)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.62 : 0.14), radius: 24, y: 10)
    }

    private func walletDockContent(_ node: AccountGraph.WalletNode) -> some View {
        let allTags = Array(AccountGraph.allAvailableTags(in: store.state).prefix(6))
        let activeTags = Set(node.account.effectiveTags.map { $0.lowercased() })

        return HStack(spacing: 14) {
            LogoCircle(integrationID: node.account.integrationID, size: 32, onColor: true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(node.providerName).font(.system(size: 13.5, weight: .bold)).lineLimit(1)
                    if node.account.hasSplitIdentity {
                        Text("Split Billing")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Palette.warning)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Palette.warning.opacity(0.15)))
                    }
                }
                Text(node.subtitle)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 190, alignment: .leading)

            Divider().frame(height: 28)

            // Inline quick-tag toggle strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(allTags, id: \.self) { tag in
                        let isOn = activeTags.contains(tag.lowercased())
                        let color = Palette.tagColor(tag)
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) {
                                try? store.toggleAccountTag(node.id, tag: tag)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Circle().fill(isOn ? color : Color.secondary.opacity(0.4)).frame(width: 6, height: 6)
                                Text(tag).font(.system(size: 11, weight: .semibold))
                            }
                            .padding(.horizontal, 9).frame(height: 26)
                            .foregroundStyle(isOn ? Color.primary : Color.secondary)
                            .background(Capsule().fill(isOn ? color.opacity(0.18) : Palette.raised))
                            .overlay(Capsule().strokeBorder(isOn ? color.opacity(0.45) : Palette.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider().frame(height: 28)

            HStack(spacing: 8) {
                if node.account.mode == .manual || node.monthlySubscription != nil {
                    Button(node.monthlySubscription != nil ? "Edit Plan" : "Set Plan") { editPlan(node.account) }
                        .buttonStyle(PillButtonStyle(compact: true))
                }
                Button("Edit Wiring") { wiringAccount = node.account }
                    .buttonStyle(PillButtonStyle(compact: true))
                Button("Open Wallet") { openWallet(node.id) }
                    .buttonStyle(PillButtonStyle(kind: colorScheme == .dark ? .white : .primary, compact: true))
            }
            .fixedSize()
        }
    }

    private func spineDockContent(_ anchor: AccountGraph.SpineAnchor, graph: AccountGraph) -> some View {
        HStack(spacing: 14) {
            spineBadge(anchor.kind)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(anchor.title) · \(anchor.subtitle)")
                    .font(.system(size: 13.5, weight: .bold))
                    .lineLimit(1)
                let summary = [
                    "\(anchor.linkedWalletIDs.count) linked account\(anchor.linkedWalletIDs.count == 1 ? "" : "s")",
                    anchor.primaryChip,
                    anchor.splitCount > 0 ? "\(anchor.splitCount) split-billed" : nil,
                    lens == .byTag ? "Drag wallets between islands to re-tag" : nil
                ].compactMap { $0 }.joined(separator: " · ")
                Text(summary)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Divider().frame(height: 28)
            HStack(spacing: 8) {
                Button("Show All") { withAnimation(.easeOut(duration: 0.16)) { selection = nil } }
                    .buttonStyle(PillButtonStyle(compact: true))
                if let firstID = anchor.linkedWalletIDs.first,
                   let firstAccount = store.state.accounts.first(where: { $0.id == firstID }) {
                    Button("Edit Wiring") { wiringAccount = firstAccount }
                        .buttonStyle(PillButtonStyle(kind: colorScheme == .dark ? .white : .primary, compact: true))
                }
            }
            .fixedSize()
        }
    }

    private func overviewDockContent(_ graph: AccountGraph) -> some View {
        HStack(spacing: 14) {
            HStack(spacing: 14) {
                Label {
                    Text("\(graph.summary.totalAccounts) accounts · \(graph.summary.identityCount) identities · \(graph.summary.splitCount) split-billed")
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Palette.accent)
                }

                Divider().frame(height: 20)

                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Capsule().fill(colorScheme == .dark ? Palette.lime : Palette.positive).frame(width: 16, height: 2.5)
                        Text("Billed via").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 6) {
                        HStack(spacing: 2) {
                            ForEach(0..<3, id: \.self) { _ in
                                Capsule().fill(colorScheme == .dark ? Palette.hex(0xB2A0FF) : Palette.accentDeep).frame(width: 4, height: 2)
                            }
                        }
                        Text("Signed in as").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 8)
            if graph.summary.unwiredCount > 0 {
                Button("Quick Wire (\(graph.summary.unwiredCount))") {
                    showingBatchWire = true
                }
                .buttonStyle(PillButtonStyle(compact: true))
            } else if graph.summary.explicitlyTaggedCount < graph.summary.totalAccounts {
                Button("Lock Suggested Tags (\(graph.summary.totalAccounts - graph.summary.explicitlyTaggedCount))") {
                    try? store.applyDefaultTagsToUntagged()
                }
                .buttonStyle(PillButtonStyle(compact: true))
            }
            Button("Add Account") { addAccount() }
                .buttonStyle(PillButtonStyle(kind: colorScheme == .dark ? .white : .primary, compact: true))
        }
    }

    // MARK: - Empty State

    private var emptyCanvasState: some View {
        VStack(spacing: 16) {
            Spacer()
            ZStack {
                Circle().fill(Palette.raised).frame(width: 64, height: 64)
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Palette.accent)
            }
            Text("Map your AI & dev accounts").font(.system(size: 22, weight: .bold)).tracking(-0.4)
            Text("Connect your AI brains, developer tools, APIs and cloud wallets to visualize which email signs in, which Apple ID or card pays, and how every tool is tagged.")
                .font(.system(size: 13.5)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Button("Add First Wallet") { addAccount() }
                .buttonStyle(PillButtonStyle(kind: .lime))
                .padding(.top, 4)
            Spacer()
        }
        .padding(40)
    }
}

// MARK: - Subtle Even Dot-Grid Canvas

private struct DotGridCanvas: View {
    let isDark: Bool
    var body: some View {
        ZStack {
            Palette.canvas
            Canvas { context, size in
                let step: CGFloat = 24
                let dotColor = isDark ? Color.white.opacity(0.095) : Color.black.opacity(0.08)
                let cols = Int(size.width / step) + 1
                let rows = Int(size.height / step) + 1
                for r in 0...rows {
                    for c in 0...cols {
                        let pt = CGRect(x: CGFloat(c) * step + 11, y: CGFloat(r) * step + 11, width: 2, height: 2)
                        context.fill(Path(ellipseIn: pt), with: .color(dotColor))
                    }
                }
            }
            if isDark {
                RadialGradient(colors: [.clear, Palette.canvas.opacity(0.75)], center: .center, startRadius: 340, endRadius: 900)
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Inline Quick Wiring Popover (Login + Billing Rail + Tags without leaving Graph)

private struct QuickWiringPopover: View {
    @EnvironmentObject private var store: AppStore
    let account: ConnectedAccount
    let onClose: () -> Void

    @State private var loginMethod: String
    @State private var loginIdentity: String
    @State private var billingPlatform: String
    @State private var billingIdentity: String
    @State private var notes: String
    @State private var selectedTags: [String]
    @State private var customTagInput = ""
    @State private var error: String?

    private static let loginMethods = ["Email", "Google", "Apple", "X", "GitHub", "Microsoft"]

    init(account: ConnectedAccount, onClose: @escaping () -> Void) {
        self.account = account
        self.onClose = onClose
        _loginMethod = State(initialValue: account.loginMethod ?? "")
        _loginIdentity = State(initialValue: account.loginIdentity ?? "")
        _billingPlatform = State(initialValue: account.billingPlatform ?? "")
        _billingIdentity = State(initialValue: account.billingIdentity ?? "")
        _notes = State(initialValue: account.notes ?? "")
        _selectedTags = State(initialValue: account.hasExplicitTags ? account.explicitTags : account.effectiveTags)
    }

    private var savedEmails: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in store.state.accounts.flatMap({ [$0.loginIdentity, $0.billingIdentity] }).compactMap({ $0 }) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted { result.append(trimmed) }
        }
        return result.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                LogoCircle(integrationID: account.integrationID, size: 30, onColor: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Catalogue.integration(account.integrationID)?.name ?? account.integrationID).font(.system(size: 14, weight: .bold))
                    Text("Account Wiring & Stack Tags").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("SIGN-IN IDENTITY").font(.system(size: 10, weight: .bold)).tracking(0.8).foregroundStyle(.tertiary)
                HStack(spacing: 8) {
                    Picker("Method", selection: $loginMethod) {
                        Text("Any").tag("")
                        ForEach(Self.loginMethods, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 108)
                    TextField("you@gmail.com or @handle", text: $loginIdentity)
                        .textFieldStyle(.roundedBorder)
                }
                if !savedEmails.isEmpty {
                    quickReuseRow(emails: savedEmails) { loginIdentity = $0 }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("BILLING RAIL & PAYER (e.g. Apple ID)").font(.system(size: 10, weight: .bold)).tracking(0.8).foregroundStyle(.tertiary)
                Picker("Billing Rail", selection: $billingPlatform) {
                    Text("Default / Auto").tag("")
                    ForEach(BillingRail.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                .labelsHidden()
                TextField("Payer email / Apple ID (optional if same as login)", text: $billingIdentity)
                    .textFieldStyle(.roundedBorder)
                if !savedEmails.isEmpty {
                    quickReuseRow(emails: savedEmails) { billingIdentity = $0 }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("STACK TAGS (FIRST TAG SETS PRIMARY ISLAND)").font(.system(size: 10, weight: .bold)).tracking(0.8).foregroundStyle(.tertiary)
                let options = AccountGraph.allAvailableTags(in: store.state)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(options, id: \.self) { tag in
                        let isOn = selectedTags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
                        let color = Palette.tagColor(tag)
                        Button {
                            if let idx = selectedTags.firstIndex(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                                selectedTags.remove(at: idx)
                            } else {
                                selectedTags.append(tag)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Circle().fill(isOn ? color : Color.secondary.opacity(0.4)).frame(width: 6, height: 6)
                                Text(tag).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            }
                            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isOn ? color.opacity(0.18) : Palette.raised))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(isOn ? color.opacity(0.45) : Palette.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack(spacing: 6) {
                    TextField("Add custom tag…", text: $customTagInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { appendCustomTag() }
                    Button("Add") { appendCustomTag() }
                        .disabled(customTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            TextField("Optional note (e.g. Apple Family plan, expires Dec 2026)", text: $notes)
                .textFieldStyle(.roundedBorder)

            if let error {
                Text(error).font(.system(size: 11.5)).foregroundStyle(Palette.negative)
            }

            HStack {
                Spacer()
                Button("Cancel") { onClose() }
                Button("Save Wiring") { save() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 390)
    }

    private func quickReuseRow(emails: [String], pick: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(emails.prefix(5), id: \.self) { email in
                    Button(email) { pick(email) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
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
            try store.updateAccountWiring(account.id, loginIdentity: loginIdentity, loginMethod: loginMethod,
                                          billingPlatform: billingPlatform, billingIdentity: billingIdentity, notes: notes)
            try store.setAccountTags(account.id, tags: selectedTags)
            onClose()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Fast Batch Wiring Sheet (wire all wallets in one pass without opening 10 modals)

struct BatchWireSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private struct RowDraft: Identifiable {
        let id: UUID
        let integrationID: String
        let providerName: String
        let label: String
        var loginMethod: String
        var loginIdentity: String
        var billingPlatform: String
        var billingIdentity: String
        var primaryTag: String
        var secondaryTags: [String]
        let originallyUnwired: Bool
    }

    @State private var rows: [RowDraft] = []
    @State private var filterMode = "Unwired"
    @State private var newIdentityInput = ""
    @State private var customPaletteIdentities: [String] = []
    @State private var error: String?

    private var paletteIdentities: [String] {
        var seen = Set<String>()
        var all: [String] = []
        let sources = store.state.savedIdentities
            + rows.flatMap { [$0.loginIdentity, $0.billingIdentity] }
            + customPaletteIdentities
        for raw in sources {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted {
                all.append(trimmed)
            }
        }
        return all.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var displayedIndices: [Int] {
        rows.indices.filter { idx in
            filterMode == "All" || rows[idx].originallyUnwired
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Palette.accent.opacity(0.16)).frame(width: 40, height: 40)
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Palette.accentInk)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Quick Wire Accounts")
                        .font(.system(size: 18, weight: .bold))
                        .tracking(-0.3)
                    Text("Assign sign-in identities, billing rails and primary stack tags across your wallets in one pass.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                SegmentedPills(options: ["Unwired", "All"], selection: $filterMode) { mode in
                    mode == "Unwired" ? "Unwired (\(rows.filter(\.originallyUnwired).count))" : "All (\(rows.count))"
                }
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle())
                    .accessibilityLabel("Close")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .background(Palette.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.border).frame(height: 1) }

            // Reusable identity palette bar
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("YOUR IDENTITIES").font(.system(size: 10, weight: .bold)).tracking(0.8).foregroundStyle(.tertiary)
                    Spacer()
                    HStack(spacing: 6) {
                        TextField("Add email or @handle to quick-tap…", text: $newIdentityInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                            .padding(.horizontal, 9).frame(width: 220, height: 26)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.raised))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
                            .onSubmit { addQuickIdentity() }
                        Button("Add") { addQuickIdentity() }
                            .buttonStyle(PillButtonStyle(compact: true))
                            .disabled(newIdentityInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if !paletteIdentities.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(paletteIdentities, id: \.self) { id in
                                Text(id)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 9).frame(height: 24)
                                    .background(Capsule().fill(Palette.raised))
                                    .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 11)
            .background(Palette.surface.opacity(0.6))
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.border).frame(height: 1) }

            // Scrollable rows
            ScrollView {
                VStack(spacing: 10) {
                    if displayedIndices.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.seal.fill").font(.system(size: 24)).foregroundStyle(Palette.positive)
                            Text("All wallets are wired").font(.system(size: 15, weight: .bold))
                            Text("Switch to All above to adjust any existing identity, Apple ID or tag.")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 48)
                    } else {
                        ForEach(displayedIndices, id: \.self) { idx in
                            batchRow(index: idx)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }

            // Sticky footer
            VStack(spacing: 8) {
                if let error { InlineNotice(text: error) }
                HStack {
                    Text("\(rows.filter { !$0.loginIdentity.trimmingCharacters(in: .whitespaces).isEmpty }.count) of \(rows.count) wallets have a sign-in identity set")
                        .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("Cancel") { dismiss() }.buttonStyle(PillButtonStyle()).keyboardShortcut(.cancelAction)
                    Button("Save All Wiring") { saveAll() }.buttonStyle(PillButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(Palette.surface)
            .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
        }
        .frame(width: 820, height: 640)
        .background(Palette.canvas)
        .background(SheetChrome())
        .onAppear { loadDrafts() }
    }

    private func batchRow(index: Int) -> some View {
        let row = rows[index]
        let isSplitRail = BillingRail.isIntermediary(row.billingPlatform) || !row.billingIdentity.trimmingCharacters(in: .whitespaces).isEmpty
        let tagOptions = AccountGraph.allAvailableTags(in: store.state)
        let tagColor = Palette.tagColor(row.primaryTag)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                LogoCircle(integrationID: row.integrationID, size: 34, onColor: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.providerName).font(.system(size: 13.5, weight: .bold)).lineLimit(1)
                    Text(row.label).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(width: 175, alignment: .leading)

                // Sign-in identity input
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Sign-in email or @handle", text: $rows[index].loginIdentity)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .padding(.horizontal, 10).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.raised))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
                }
                .frame(minWidth: 210)

                // Billing rail picker
                Picker("Rail", selection: $rows[index].billingPlatform) {
                    Text("Direct / Auto").tag("")
                    ForEach(BillingRail.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                .labelsHidden()
                .frame(width: 152)

                // Primary stack tag picker
                HStack(spacing: 5) {
                    Circle().fill(tagColor).frame(width: 7, height: 7)
                    Picker("Tag", selection: $rows[index].primaryTag) {
                        ForEach(tagOptions, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 118)
                }
            }

            // Quick-tap saved identities + optional split payer field
            HStack(spacing: 8) {
                if !paletteIdentities.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            Text("Sign-in:").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                            ForEach(paletteIdentities.prefix(5), id: \.self) { identity in
                                let active = row.loginIdentity.caseInsensitiveCompare(identity) == .orderedSame
                                Button(identity) {
                                    rows[index].loginIdentity = identity
                                    if identity.hasPrefix("@") { rows[index].loginMethod = "X" }
                                    else if identity.contains("@gmail.com") && rows[index].loginMethod.isEmpty { rows[index].loginMethod = "Google" }
                                }
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 7).frame(height: 22)
                                .foregroundStyle(active ? Color.primary : Color.secondary)
                                .background(Capsule().fill(active ? Palette.accent.opacity(0.22) : Palette.raised))
                                .overlay(Capsule().strokeBorder(active ? Palette.accent.opacity(0.5) : Palette.border, lineWidth: 1))
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                if isSplitRail {
                    HStack(spacing: 6) {
                        Text("Payer:").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.warning)
                        TextField("Billing email / Apple ID", text: $rows[index].billingIdentity)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, design: .monospaced))
                            .padding(.horizontal, 8).frame(width: 190, height: 24)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.raised))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.warning.opacity(0.45), lineWidth: 1))
                    }
                }
            }
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
    }

    private func loadDrafts() {
        rows = store.state.accounts.map { account in
            let tags = account.effectiveTags
            return RowDraft(
                id: account.id,
                integrationID: account.integrationID,
                providerName: Catalogue.integration(account.integrationID)?.name ?? account.integrationID,
                label: account.label,
                loginMethod: account.loginMethod ?? "",
                loginIdentity: account.loginIdentity ?? "",
                billingPlatform: account.billingPlatform ?? "",
                billingIdentity: account.billingIdentity ?? "",
                primaryTag: tags.first ?? AccountTag.aiDevTools.rawValue,
                secondaryTags: Array(tags.dropFirst()),
                originallyUnwired: account.trimmedLoginIdentity == nil && account.trimmedBillingIdentity == nil
            )
        }
        if rows.allSatisfy({ !$0.originallyUnwired }) {
            filterMode = "All"
        }
    }

    private func addQuickIdentity() {
        let trimmed = newIdentityInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !customPaletteIdentities.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            customPaletteIdentities.append(trimmed)
        }
        newIdentityInput = ""
    }

    private func saveAll() {
        do {
            let drafts = rows.map { row -> AppStore.AccountWiringDraft in
                let tags = [row.primaryTag] + row.secondaryTags.filter { $0.caseInsensitiveCompare(row.primaryTag) != .orderedSame }
                return AppStore.AccountWiringDraft(
                    id: row.id,
                    loginIdentity: row.loginIdentity,
                    loginMethod: row.loginMethod,
                    billingPlatform: row.billingPlatform,
                    billingIdentity: row.billingIdentity,
                    tags: tags
                )
            }
            try store.batchUpdateAccountWiring(drafts)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
