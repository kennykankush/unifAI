import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UnifaiCore

struct SpendingBreakdownView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State var monthOnly: Bool
    @State private var sliceTab = "account"
    let currency: String

    private var report: SpendingBreakdown {
        let start = monthOnly ? Calendar.current.dateInterval(of: .month, for: .now)?.start : nil
        return store.state.spendingBreakdown(in: currency, rates: store.state.displayCurrency == nil ? nil : store.rates, since: start)
    }

    var body: some View {
        let breakdown = report
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Spending breakdown").font(.system(size: 22, weight: .bold))
                    Text("The payments and usage behind your total").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(PillButtonStyle(compact: true))
            }.padding(24)
            Picker("Period", selection: $monthOnly) {
                Text("This month").tag(true)
                Text("All recorded history").tag(false)
            }.pickerStyle(.segmented).padding(.horizontal, 24).padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 12) {
                        MoneyText(money: breakdown.total, size: 34, weight: .heavy)
                        summary("Confirmed payments", breakdown.confirmedPayments)
                        if breakdown.estimatedPayments.amount != 0 { summary("Estimates awaiting confirmation", breakdown.estimatedPayments) }
                        if breakdown.automaticPayments.amount != 0 { summary("Automatic renewals awaiting confirmation", breakdown.automaticPayments) }
                        if breakdown.accruingUsage.amount != 0 { summary("Usage not yet invoiced", breakdown.accruingUsage) }
                        Text("Future renewals and credit remaining are excluded.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }.surface(padding: 20, radius: 18)
                    if !breakdown.complete {
                        InlineNotice(text: "This total is incomplete. Entries without an exchange rate are listed below but are not added.")
                    }
                    if !breakdown.entries.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Subtotals").font(.system(size: 14, weight: .semibold))
                                Spacer()
                                Picker("Group by", selection: $sliceTab) {
                                    Text("Account").tag("account")
                                    Text("Category").tag("tag")
                                    Text("Billing rail").tag("rail")
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 260)
                            }
                            let rows: [SpendingBreakdown.Subtotal] = {
                                switch sliceTab {
                                case "tag": return breakdown.byPrimaryTag ?? []
                                case "rail": return breakdown.byBillingPlatform ?? []
                                default: return breakdown.byAccount
                                }
                            }()
                            ForEach(rows) { row in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(row.name).font(.system(size: 12.5, weight: .medium))
                                    Spacer(minLength: 12)
                                    MoneyText(money: row.amount, size: 13, weight: .semibold)
                                }
                            }
                        }.surface(padding: 18, radius: 18)
                    }
                    if breakdown.entries.isEmpty {
                        Text("No payments or current usage in this period.").foregroundStyle(.secondary).padding(.vertical, 30)
                    } else {
                        Text("Included entries").font(.system(size: 14, weight: .semibold))
                        LazyVStack(spacing: 14) {
                            ForEach(breakdown.entries) { entry in entryRow(entry) }
                        }
                    }
                    ForEach(breakdown.notes, id: \.self) { note in
                        Text(note).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.horizontal, 24).padding(.bottom, 24)
            }
        }
        .frame(width: 740, height: 580)
        .background(Palette.canvas)
        .background(SheetChrome())
    }

    private func summary(_ title: String, _ value: Money) -> some View {
        HStack {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            MoneyText(money: value, size: 13, weight: .semibold)
        }
    }

    private func entryRow(_ entry: SpendingBreakdown.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 14) {
                LogoCircle(integrationID: entry.providerID, size: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.description).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Text([entry.account, entry.date.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Text(entry.status.title).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(entry.status == .confirmed ? Color.secondary : Palette.warning)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    MoneyText(money: entry.converted ?? entry.original, size: 14, weight: .semibold)
                    if entry.converted == nil { Text("Not added").font(.system(size: 10)).foregroundStyle(Palette.warning) }
                    else if entry.original.currency != currency {
                        Text(entry.original.plainText).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }.fixedSize()
            }
            if let conversion = entry.conversion {
                Text(conversion).font(.system(size: 10)).foregroundStyle(.secondary).textSelection(.enabled).padding(.leading, 44)
            }
            if entry.stale || entry.lastError != nil {
                Text("Using the last saved reading. Refresh this wallet to check current usage.")
                    .font(.system(size: 11)).foregroundStyle(Palette.warning).padding(.leading, 44)
            }
        }.padding(14).background(RoundedRectangle(cornerRadius: 14).fill(Palette.surface))
    }
}

struct BackupsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var copies: [StateRepository.Backup] = []
    @State private var selected: StateRepository.Backup?
    @State private var error: String?
    var onRestore: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Local backups").font(.system(size: 22, weight: .bold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Unifai keeps 30 recent versions and 14 daily checkpoints before saving changes. These copies stay on this Mac and contain no API keys.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { InlineNotice(text: error) }
            ScrollView {
                LazyVStack(spacing: 10) {
                    if copies.isEmpty {
                        Text("No backups yet. A backup is created when existing saved data changes.").foregroundStyle(.secondary).padding(.vertical, 32)
                    }
                    ForEach(copies) { backup in
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(backup.savedAt.formatted(date: .abbreviated, time: .standard)).font(.system(size: 13, weight: .semibold))
                                Text("\(backup.payments) payments · \(backup.accounts) wallets\(backup.daily ? " · Daily checkpoint" : "")")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore…") { selected = backup }
                                .accessibilityLabel("Restore backup from \(backup.savedAt.formatted())")
                        }.padding(14).background(RoundedRectangle(cornerRadius: 14).fill(Palette.surface))
                    }
                }
            }
            Text("Restoring replaces saved records and settings. The displaced file is preserved, and Keychain credentials stay unchanged.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Show Backup Folder") { NSWorkspace.shared.open(store.repository.backupDirectory) }.disabled(copies.isEmpty)
        }
        .padding(24).frame(width: 650, height: 540).background(Palette.canvas).background(SheetChrome())
        .onAppear(perform: reload)
        .alert("Restore this backup?", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            Button("Cancel", role: .cancel) { selected = nil }
            Button("Restore Backup", role: .destructive) {
                guard let backup = selected else { return }
                do { try store.restoreBackup(backup.id); dismiss(); onRestore?() }
                catch { self.error = error.localizedDescription }
                selected = nil
            }
        } message: {
            Text("This restores \(selected?.payments ?? 0) payments and \(selected?.accounts ?? 0) wallets. Your current data file will be preserved in the backup folder.")
        }
    }
    private func reload() {
        do { copies = try store.repository.backups() }
        catch { self.error = error.localizedDescription }
    }
}

/// Seamless accountant intake: paste an AI reply (even wrapped in Markdown fences), drop a CSV
/// file, or pick from Finder, inspect a live dry-run reconciliation preview, and commit atomically.
struct ReceiptImportSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var csvText = ""
    @State private var isDropTargeted = false
    @State private var commitError: String?

    private var evaluation: (plan: PaymentImport.Plan?, error: String?) {
        let trimmed = csvText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil) }
        do {
            let rows = try PaymentImport.parse(trimmed)
            let plan = try store.previewImport(rows)
            return (plan, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    var body: some View {
        let check = evaluation
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Import & reconcile receipts").font(.system(size: 22, weight: .bold))
                    Text("Paste CSV straight from an AI agent reply (Markdown fences stripped automatically), drop a file, or browse Finder.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(PillButtonStyle(compact: true))
            }

            HStack(spacing: 8) {
                Button {
                    if let pasted = NSPasteboard.general.string(forType: .string) {
                        csvText = pasted; commitError = nil
                    }
                } label: { Label("Paste from Clipboard", systemImage: "doc.on.clipboard") }
                    .buttonStyle(PillButtonStyle(kind: .primary, compact: true))
                Button(action: pickFile) { Label("Choose CSV File…", systemImage: "folder") }
                    .buttonStyle(PillButtonStyle(compact: true))
                if !csvText.isEmpty {
                    Button("Clear") { csvText = ""; commitError = nil }
                        .buttonStyle(PillButtonStyle(compact: true))
                }
                Spacer()
                Text("date, description, amount, currency, kind, account, account_label, reference")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1)
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $csvText)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(height: 150)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(isDropTargeted ? Palette.lime : Palette.border, lineWidth: isDropTargeted ? 2 : 1))
                if csvText.isEmpty {
                    Text("Paste receipts CSV here, or drag & drop a .csv file…\n\nExample:\ndate,description,amount,currency,kind,account,account_label,reference\n2026-12-04,Google AI Ultra,139.99,SGD,subscription,gemini-consumer,Personal,G-101")
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(.tertiary)
                        .padding(16).allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL, .commaSeparatedText, .plainText], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers)
            }

            if let err = commitError ?? check.error {
                InlineNotice(text: err)
            }

            if let plan = check.plan {
                previewSection(plan)
            } else if check.error == nil {
                Text("Preview appears automatically as soon as valid CSV rows are pasted or dropped. Nothing is saved until you click Import.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Spacer(minLength: 0)
            }

            HStack {
                if let plan = check.plan {
                    let actionable = plan.summary.imported > 0 || plan.summary.enriched > 0 || plan.summary.superseded > 0
                    Text(!actionable
                         ? "All rows are already recorded — nothing new to import."
                         : "Ready: \(plan.summary.imported) to save (\(plan.summary.replaced) reconcile Auto/Estimate, \(plan.summary.added) new)\(plan.summary.enriched > 0 ? ", \(plan.summary.enriched) ref attached" : ""), \(plan.summary.duplicates) skipped.")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Import & Reconcile") { commit() }
                    .buttonStyle(PillButtonStyle(kind: .lime))
                    .disabled(check.plan == nil || ((check.plan?.summary.imported ?? 0) == 0 && (check.plan?.summary.enriched ?? 0) == 0 && (check.plan?.summary.superseded ?? 0) == 0))
            }
        }
        .padding(24).frame(width: 780, height: 620).background(Palette.canvas).background(SheetChrome())
    }

    private func previewSection(_ plan: PaymentImport.Plan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Reconciliation preview").font(.system(size: 14, weight: .bold))
                Spacer()
                if plan.summary.replaced > 0 {
                    Chip(text: "\(plan.summary.replaced) reconcile", tint: Palette.positive, symbol: "checkmark.seal.fill")
                }
                let added = plan.summary.imported - plan.summary.replaced
                if added > 0 {
                    Chip(text: "\(added) new", tint: Palette.accentInk, symbol: "plus")
                }
                if plan.summary.duplicates > 0 {
                    Chip(text: "\(plan.summary.duplicates) duplicate", tint: .secondary, symbol: "equal")
                }
                if !plan.summary.createdAccounts.isEmpty {
                    Chip(text: "+\(plan.summary.createdAccounts.count) wallet\(plan.summary.createdAccounts.count == 1 ? "" : "s")", tint: Palette.warning, symbol: "wallet.pass")
                }
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(plan.items) { item in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(item.row.description).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                    if item.createsWallet {
                                        Chip(text: "New wallet", tint: Palette.warning)
                                    }
                                }
                                Text("\(item.row.paidAt.formatted(date: .abbreviated, time: .omitted)) · \(item.walletName) · \(item.row.kind.rawValue)\(item.row.reference.isEmpty ? "" : " · #\(item.row.reference)")")
                                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                if case .reconcile(let prevDesc, let prevMoney) = item.action {
                                    Text("Replaces Auto/Estimate: \(prevDesc) (\(prevMoney.plainText))")
                                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.positive)
                                } else if case .enrich(let ref) = item.action {
                                    Text("Attaches receipt reference #\(ref) to existing manual entry")
                                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.positive)
                                }
                            }
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 4) {
                                MoneyText(money: item.row.money, size: 13, weight: .semibold, prefix: item.row.kind == .refund ? "+" : "−")
                                switch item.action {
                                case .add: Chip(text: "New", tint: Palette.accentInk)
                                case .reconcile: Chip(text: "Reconciles", tint: Palette.positive)
                                case .enrich: Chip(text: "Ref attached", tint: Palette.positive)
                                case .duplicate: Chip(text: "Skipped", tint: .secondary)
                                }
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
                        .opacity(item.action == .duplicate ? 0.6 : 1)
                    }
                }
            }
        }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose Receipts CSV"
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { csvText = try String(contentsOf: url, encoding: .utf8); commitError = nil }
        catch { commitError = "Could not read file: \(error.localizedDescription)" }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil),
                      let text = try? String(contentsOf: url, encoding: .utf8) else { return }
                DispatchQueue.main.async { csvText = text; commitError = nil }
            }
            return true
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let text = item as? String {
                    DispatchQueue.main.async { csvText = text; commitError = nil }
                } else if let data = item as? Data, let text = String(data: data, encoding: .utf8) {
                    DispatchQueue.main.async { csvText = text; commitError = nil }
                }
            }
            return true
        }
        return false
    }

    private func commit() {
        do {
            let rows = try PaymentImport.parse(csvText)
            let summary = try store.importPayments(rows)
            var lines = ["Imported \(summary.imported) payment\(summary.imported == 1 ? "" : "s")."]
            if summary.replaced > 0 { lines.append("Reconciled \(summary.replaced) Auto/Estimate entr\(summary.replaced == 1 ? "y" : "ies").") }
            if summary.enriched > 0 { lines.append("Attached receipt reference to \(summary.enriched) payment\(summary.enriched == 1 ? "" : "s").") }
            let pureDups = max(0, summary.duplicates - summary.enriched)
            if pureDups > 0 { lines.append("Skipped \(pureDups) duplicate\(pureDups == 1 ? "" : "s").") }
            let detected = RenewalDetector.suggestions(store.state).count
            if detected > 0 { lines.append("Found \(detected) recurring subscription\(detected == 1 ? "" : "s") in Subscriptions.") }
            if !summary.createdAccounts.isEmpty { lines.append("Added wallets: \(summary.createdAccounts.joined(separator: ", ")).") }
            store.notice = lines.joined(separator: " ")
            Task { await store.refreshRatesIfNeeded() }
            dismiss()
        } catch {
            commitError = error.localizedDescription
        }
    }
}
