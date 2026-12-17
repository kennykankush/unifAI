import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UnifaiCore

struct MonthlyReviewView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var month: Date
    @State private var editingBudget = false
    @State private var budgetAmount = ""
    @State private var budgetCurrency = "USD"
    @State private var editingPayment: PaymentRecord?
    @State private var showingImport = false
    @State private var copiedPrompt = false
    @State private var sliceMode = "account"
    @State private var error: String?
    init(month: Date) { _month = State(initialValue: Calendar.current.dateInterval(of: .month, for: month)!.start) }
    private var review: MonthlyReview { MonthlyReview(state: store.state, month: month, rates: store.rates) }
    private var unconfirmedRecords: [PaymentRecord] {
        let interval = review.month
        return store.state.activePayments
            .filter { $0.autoRecorded && $0.paidAt >= interval.start && $0.paidAt < interval.end }
            .sorted { $0.paidAt < $1.paidAt }
    }
    private var bulkConfirmableRecords: [PaymentRecord] {
        unconfirmedRecords.filter { $0.detection?.lowerBound != true }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(review.title).font(.system(size: 26, weight: .bold))
                Spacer()
                Button(action: exportStatement) { Label("Export PDF & CSV", systemImage: "doc.text") }
                    .buttonStyle(PillButtonStyle(compact: true))
                Picker("Month", selection: $month) {
                    ForEach(Array(Set(MonthlyReview.availableMonths(store.state) + [month])).sorted(by: >), id: \.self) { date in Text(date.formatted(.dateTime.month(.wide).year())).tag(date) }
                }.frame(width: 200)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("RECORDED SPENDING").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(review.totalText).font(.system(size: 34, weight: .bold)).monospacedDigit()
                        if let comparison = review.comparisonText { Text(comparison).foregroundStyle(.secondary) }
                        HStack(alignment: .top, spacing: 20) {
                            stat("Confirmed", status: .confirmed)
                            stat("Estimates", status: .estimate)
                            stat("Awaiting confirmation", status: .automatic)
                        }
                        Text("Refunds reduce the total. These are your recorded payments, not proof that every charge has been captured.")
                            .font(.caption).foregroundStyle(.secondary)
                        if !review.breakdown.complete { InlineNotice(text: "Some exchange rates are unavailable. Totals are shown by currency and the budget comparison is withheld.") }
                    }.surface(padding: 20, radius: 22)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Budget").font(.headline); Spacer()
                            Button("Set \(month.formatted(.dateTime.month(.wide))) budget") {
                                budgetAmount = review.budgetRecord?.budget?.amount.description ?? ""
                                budgetCurrency = review.budgetRecord?.budget?.currency ?? store.state.displayCurrency ?? "USD"
                                editingBudget = true
                            }.buttonStyle(PillButtonStyle(compact: true))
                        }
                        Text(review.budgetText).font(.callout)
                        if let record = review.budgetRecord { Text("Budget recorded \(record.recordedAt.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary) }
                        if review.unconfirmedCount > 0 { Text("Includes \(review.unconfirmedCount) estimated or unconfirmed record\(review.unconfirmedCount == 1 ? "" : "s"). Confirm the charges before treating this comparison as final.").font(.caption).foregroundStyle(.secondary) }
                    }.surface(padding: 20, radius: 22)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 12) {
                            SectionHeading(title: "Where your money went", subtitle: sliceSubtitle)
                            Spacer()
                            Picker("Slice", selection: $sliceMode) {
                                Text("Wallet").tag("account")
                                Text("Category").tag("tag")
                                Text("Rail").tag("rail")
                                if !review.byLogin.isEmpty {
                                    Text("Login").tag("login")
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: review.byLogin.isEmpty ? 220 : 280)
                        }
                        if review.breakdown.entries.isEmpty {
                            Text("No payments recorded for this month.").foregroundStyle(.secondary)
                        } else if sliceMode == "tag" {
                            ForEach(review.breakdown.byPrimaryTag ?? []) { row in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(row.name).font(.system(size: 13, weight: .medium)); Spacer(minLength: 18)
                                    Text(amounts(review.breakdown.entries.filter { ($0.primaryTag ?? "Unassigned") == row.id })).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                                }
                            }
                        } else if sliceMode == "rail" {
                            ForEach(review.breakdown.byBillingPlatform ?? []) { row in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(row.name).font(.system(size: 13, weight: .medium)); Spacer(minLength: 18)
                                    Text(amounts(review.breakdown.entries.filter { ($0.billingPlatform ?? "Unassigned") == row.id })).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                                }
                            }
                        } else if sliceMode == "login" && !review.byLogin.isEmpty {
                            ForEach(review.byLogin) { row in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(row.name).font(.system(size: 13, weight: .medium)); Spacer(minLength: 18)
                                    Text(review.breakdown.complete ? row.amount.plainText : "Mixed currencies").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                                }
                            }
                        } else {
                            ForEach(review.breakdown.byAccount) { row in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(row.name).font(.system(size: 13, weight: .medium)); Spacer(minLength: 18)
                                    Text(amounts(review.breakdown.entries.filter { ($0.accountID?.uuidString ?? "unassigned") == row.id })).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                                }
                            }
                        }
                    }.surface(padding: 20, radius: 22)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            SectionHeading(title: "Reconcile receipts", subtitle: unconfirmedRecords.isEmpty ? "All confirmed" : "\(unconfirmedRecords.count) needing confirmation")
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(store.state.monthReceiptRequest(for: month), forType: .string)
                                copiedPrompt = true
                                Task { try? await Task.sleep(for: .seconds(2)); copiedPrompt = false }
                            } label: { Label(copiedPrompt ? "Prompt Copied" : "Copy Receipt Request", systemImage: copiedPrompt ? "checkmark" : "doc.on.doc") }
                                .buttonStyle(PillButtonStyle(compact: true))
                            Button { showingImport = true } label: { Label("Paste / Import CSV", systemImage: "square.and.arrow.down") }
                                .buttonStyle(PillButtonStyle(kind: .primary, compact: true))
                            if bulkConfirmableRecords.count > 1 {
                                Button("Confirm All (\(bulkConfirmableRecords.count))") {
                                    do { try store.confirmPayments(Set(bulkConfirmableRecords.map(\.id))) }
                                    catch { self.error = error.localizedDescription }
                                }.buttonStyle(PillButtonStyle(compact: true))
                                    .help("Confirms non-lower-bound auto entries. Balance-detected lower-bound estimates still need a receipt or per-row confirmation.")
                            }
                        }
                        if unconfirmedRecords.isEmpty {
                            Text("Every recorded payment in \(month.formatted(.dateTime.month(.wide))) is confirmed. Copy the receipt request above to double-check for any unlogged charges.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            ForEach(unconfirmedRecords) { record in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(record.description).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                        let kindLabel = record.detection?.lowerBound == true
                                            ? "Lower-bound estimate · needs receipt"
                                            : (record.estimated == true ? "Estimate" : "Auto renewal")
                                        Text("\(record.paidAt.formatted(date: .abbreviated, time: .omitted)) · \(kindLabel)")
                                            .font(.system(size: 11)).foregroundStyle(record.detection?.lowerBound == true ? Palette.warning : .secondary)
                                    }
                                    Spacer()
                                    Text(record.money.plainText).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                                    Button {
                                        do { try store.confirmPayment(record.id) }
                                        catch { self.error = error.localizedDescription }
                                    } label: { Image(systemName: "checkmark") }
                                        .buttonStyle(IconButtonStyle()).help("Confirm payment")
                                    Button { editingPayment = record } label: { Image(systemName: "pencil") }
                                        .buttonStyle(IconButtonStyle()).help("Edit payment")
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }.surface(padding: 20, radius: 22)
                    if review.hasConversion { Text("Converted amounts use reference rates for each payment's date. Your bank's exchange rate may differ.").font(.caption).foregroundStyle(.secondary) }
                    if let error { InlineNotice(text: error) }
                }
            }
            HStack {
                Text("Your payment history remains editable; this review updates live as you confirm or import receipts.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button((store.state.reviewedMonths ?? []).contains(review.key) ? "Reviewed" : "Mark reviewed") {
                    do { try store.markMonthReviewed(month) } catch { self.error = error.localizedDescription }
                }.buttonStyle(PillButtonStyle(kind: .primary)).disabled((store.state.reviewedMonths ?? []).contains(review.key))
            }
        }.padding(24).frame(width: 860, height: 760).background(Palette.canvas)
        .sheet(item: $editingPayment) { PaymentEditor(record: $0) }
        .sheet(isPresented: $showingImport) { ReceiptImportSheet() }
        .sheet(isPresented: $editingBudget) {
            EditorFrame(title: "Budget for \(month.formatted(.dateTime.month(.wide).year()))", saveLabel: "Save Budget", error: error, save: {
                do {
                    let amount = budgetAmount.trimmingCharacters(in: .whitespaces)
                    let budget: Money?
                    if amount.isEmpty { budget = nil }
                    else { guard let value = Money.parseAmount(amount) else { throw ValidationError.message("Enter a budget amount.") }; budget = Money(value, budgetCurrency.uppercased()) }
                    try store.setBudgetForMonth(month, budget: budget); error = nil; editingBudget = false
                } catch { self.error = error.localizedDescription }
            }) {
                TextField("Budget amount", text: $budgetAmount)
                TextField("Currency", text: $budgetCurrency)
                Text("This is the budget you intended for this month. Leave the amount blank to record that no budget was set. It does not change today's budget or any payment.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var sliceSubtitle: String {
        switch sliceMode {
        case "tag": return "By primary category · sums to 100%"
        case "rail": return "By billing rail · refunds included"
        case "login": return "Grouped by wallet login"
        default: return "By wallet · refunds included"
        }
    }

    private func exportStatement() {
        let statement = MonthlyStatement(state: store.state, month: month, rates: store.rates)
        let panel = NSSavePanel()
        panel.title = "Save Statement"
        panel.message = "Saves a PDF statement for \(statement.title), with a CSV of the same rows beside it."
        panel.nameFieldStringValue = statement.fileName + ".pdf"
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try StatementPDF.render(statement).write(to: url, options: .atomic)
            let csv = url.deletingPathExtension().appendingPathExtension("csv")
            try statement.csv.write(to: csv, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { self.error = "The statement was not saved. \(error.localizedDescription)" }
    }
    private func amounts(_ entries: [SpendingBreakdown.Entry]) -> String {
        guard !entries.isEmpty else { return Money(0, review.breakdown.currency).plainText }
        if review.breakdown.complete { return Money(entries.compactMap(\.converted).reduce(0) { $0 + $1.amount }, review.breakdown.currency).plainText }
        let groups = Dictionary(grouping: entries, by: { $0.original.currency })
        return groups.keys.sorted().map { Money(groups[$0]!.reduce(0) { $0 + $1.original.amount }, $0).plainText }.joined(separator: " + ")
    }
    private func stat(_ label: String, status: SpendingBreakdown.Status) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(label).font(.caption).foregroundStyle(.secondary); Text(amounts(review.breakdown.entries.filter { $0.status == status })).font(.system(size: 15, weight: .semibold)).monospacedDigit() }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
