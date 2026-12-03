import SwiftUI
import UnifaiCore

// MARK: - Renewal Check-In Queue (Overview & Subscriptions)

struct RenewalCheckInSection: View {
    @EnvironmentObject private var store: AppStore
    let items: [RenewalCheckIn.Item]
    let compact: Bool
    let onConfirmDifferent: (SubscriptionSchedule) -> Void
    let onEditPayment: (PaymentRecord) -> Void
    let onResume: (SubscriptionSchedule) -> Void
    var onSeeAll: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(
                title: items.count == 1 ? "Renewal check-in" : "Renewal check-ins",
                subtitle: "\(items.count) need\(items.count == 1 ? "s" : "") your word"
            ) {
                if let onSeeAll {
                    SeeAllButton(action: onSeeAll, title: "Subscriptions")
                }
            }
            VStack(spacing: 10) {
                ForEach(compact ? Array(items.prefix(3)) : items) { item in
                    RenewalCheckInCard(
                        item: item,
                        onConfirmDifferent: onConfirmDifferent,
                        onEditPayment: onEditPayment,
                        onResume: onResume
                    )
                }
            }
        }
    }
}

struct RenewalCheckInCard: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.colorScheme) private var colorScheme
    let item: RenewalCheckIn.Item
    let onConfirmDifferent: (SubscriptionSchedule) -> Void
    let onEditPayment: (PaymentRecord) -> Void
    let onResume: (SubscriptionSchedule) -> Void

    private func run(_ action: () throws -> Void) {
        do { try action() } catch { store.notice = error.localizedDescription }
    }

    var body: some View {
        let schedule = item.schedule
        let nextDate = item.nextDateAfterAdvancing().formatted(.dateTime.month(.abbreviated).day())

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                LogoCircle(integrationID: item.account?.integrationID, size: 38, symbol: "calendar")

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(headline)
                            .font(.system(size: 14.5, weight: .bold))
                            .lineLimit(1)
                        statusChip
                        Spacer(minLength: 8)
                        MoneyText(money: schedule.price, size: 15, weight: .heavy)
                    }
                    Text(subtitle(nextDate: nextDate))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if item.usageNote != nil || item.billingHint != nil {
                        HStack(spacing: 8) {
                            if let usage = item.usageNote {
                                HStack(spacing: 5) {
                                    Image(systemName: item.usageIsZero ? "moon.zzz.fill" : "waveform.path.ecg")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(usage)
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .padding(.horizontal, 8).frame(height: 22)
                                .foregroundStyle(item.usageIsZero ? Palette.warning : Color.secondary)
                                .background(Capsule().fill(item.usageIsZero ? Palette.warning.opacity(0.14) : Palette.raised))
                            }
                            if let rail = item.billingHint {
                                HStack(spacing: 5) {
                                    Image(systemName: "creditcard")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text("Billed via \(rail)")
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 8).frame(height: 22)
                                .foregroundStyle(.secondary)
                                .background(Capsule().fill(Palette.raised))
                            }
                        }
                        .padding(.top, 2)
                    }
                }
            }

            // Clear 1-click resolution action row
            HStack(spacing: 8) {
                actionRow(nextDate: nextDate)
                Spacer(minLength: 0)
            }
            .padding(.leading, 50)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
    }

    private var headline: String {
        switch item.kind {
        case .dueManual(let matched):
            return matched != nil ? "Already paid for \(item.schedule.name)?" : "Have you paid for \(item.schedule.name)?"
        case .zombieAuto:
            return "Still paying for \(item.schedule.name)?"
        case .recentAuto:
            return "Confirm \(item.schedule.name) renewal"
        case .unexpectedCharge:
            return "Charged while \(item.schedule.name) was paused"
        }
    }

    @ViewBuilder
    private var statusChip: some View {
        switch item.kind {
        case .dueManual(let matched):
            if matched != nil {
                Chip(text: "Payment found", tint: Palette.positive, symbol: "checkmark.circle.fill")
            } else if item.daysOverdue > 0 {
                Chip(text: "\(item.daysOverdue)d overdue", tint: Palette.warning, symbol: "clock.badge.exclamationmark")
            } else {
                Chip(text: "Due today", tint: Palette.accentInk, symbol: "calendar")
            }
        case .zombieAuto(let payments):
            Chip(text: "\(payments.count) unconfirmed", tint: Palette.warning, symbol: "exclamationmark.triangle.fill")
        case .recentAuto:
            Chip(text: "Auto", tint: Palette.accentInk, symbol: "arrow.triangle.2.circlepath")
        case .unexpectedCharge:
            Chip(text: "Unexpected charge", tint: Palette.warning, symbol: "exclamationmark.triangle.fill")
        }
    }

    private func subtitle(nextDate: String) -> String {
        let schedule = item.schedule
        let dueStr = schedule.nextRenewal.formatted(date: .abbreviated, time: .omitted)
        switch item.kind {
        case .dueManual(let matched):
            if let matched {
                return "Found \(matched.money.plainText) recorded on \(matched.paidAt.formatted(date: .abbreviated, time: .omitted)) (due \(dueStr)). Advance the schedule to \(nextDate) without logging a duplicate."
            }
            return "Expected \(schedule.price.plainText) on \(dueStr). Confirm if you paid, snooze if it's still processing, or cancel so Unifai stops counting it."
        case .zombieAuto(let payments):
            let total = Ledger.paidTotals(payments).map(\.plainText).joined(separator: " + ")
            return "\(payments.count) consecutive Auto entries (\(total)) have not been confirmed. Auto-recording is paused until you confirm or cancel."
        case .recentAuto(let payment):
            return "Auto-recorded \(payment.money.plainText) on \(payment.paidAt.formatted(date: .abbreviated, time: .omitted)). Confirm it matches your receipt, or cancel if you stopped this plan."
        case .unexpectedCharge(let payment):
            return "\(payment.money.plainText) landed on \(payment.paidAt.formatted(date: .abbreviated, time: .omitted)) after you paused this plan. Resume tracking if you are still subscribed."
        }
    }

    @ViewBuilder
    private func actionRow(nextDate: String) -> some View {
        let schedule = item.schedule
        switch item.kind {
        case .dueManual(let matched):
            if matched != nil {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        run { try store.advanceRenewalWithoutPayment(schedule.id) }
                    }
                } label: {
                    Label("Yes — Advance to \(nextDate)", systemImage: "checkmark")
                }
                .buttonStyle(PillButtonStyle(kind: colorScheme == .dark ? .lime : .primary, compact: true))

                Button("Log Another Payment") { onConfirmDifferent(schedule) }
                    .buttonStyle(PillButtonStyle(compact: true))

                Button("Cancel Plan") {
                    withAnimation(.snappy(duration: 0.2)) {
                        run { try store.cancelSubscriptionFromCheckIn(schedule.id) }
                    }
                }
                .buttonStyle(PillButtonStyle(compact: true))
            } else {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        run { try store.markRenewalPaid(schedule.id) }
                    }
                } label: {
                    Label("Yes, paid \(schedule.price.plainText)", systemImage: "checkmark")
                }
                .buttonStyle(PillButtonStyle(kind: colorScheme == .dark ? .lime : .primary, compact: true))

                Button("Different Amount / Date") { onConfirmDifferent(schedule) }
                    .buttonStyle(PillButtonStyle(compact: true))

                Button("Snooze 3d") {
                    withAnimation(.snappy(duration: 0.2)) {
                        run { try store.snoozeRenewalCheckIn(schedule.id, days: 3) }
                    }
                }
                .buttonStyle(PillButtonStyle(compact: true))
                .help("Hide this reminder for 3 days while a charge or card retry clears")

                Button("Skip Cycle") {
                    withAnimation(.snappy(duration: 0.2)) {
                        run { try store.advanceRenewalWithoutPayment(schedule.id) }
                    }
                }
                .buttonStyle(PillButtonStyle(compact: true))
                .help("Move next renewal to \(nextDate) without recording a payment")

                Button("No — Cancel Plan") {
                    withAnimation(.snappy(duration: 0.2)) {
                        run { try store.cancelSubscriptionFromCheckIn(schedule.id) }
                    }
                }
                .buttonStyle(PillButtonStyle(compact: true))
            }

        case .zombieAuto(let payments):
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    run { try store.confirmAllAutoRenewals(for: schedule.id) }
                }
            } label: {
                Label("Yes — Confirm \(payments.count) charges", systemImage: "checkmark")
            }
            .buttonStyle(PillButtonStyle(kind: colorScheme == .dark ? .lime : .primary, compact: true))

            Button("I Cancelled — Drop Unconfirmed & Pause") {
                withAnimation(.snappy(duration: 0.2)) {
                    run { try store.cancelSubscriptionFromCheckIn(schedule.id, removeUnconfirmedAuto: true) }
                }
            }
            .buttonStyle(PillButtonStyle(compact: true))

            Button("Snooze 3d") {
                withAnimation(.snappy(duration: 0.2)) {
                    run { try store.snoozeRenewalCheckIn(schedule.id, days: 3) }
                }
            }
            .buttonStyle(PillButtonStyle(compact: true))

        case .recentAuto(let payment):
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    run { try store.confirmPayment(payment.id) }
                }
            } label: {
                Label("Confirm Paid", systemImage: "checkmark")
            }
            .buttonStyle(PillButtonStyle(kind: .primary, compact: true))

            Button("Edit Amount") { onEditPayment(payment) }
                .buttonStyle(PillButtonStyle(compact: true))

            Button("I Cancelled — Undo & Pause") {
                withAnimation(.snappy(duration: 0.2)) {
                    run { try store.cancelSubscriptionFromCheckIn(schedule.id, removeUnconfirmedAuto: true) }
                }
            }
            .buttonStyle(PillButtonStyle(compact: true))

        case .unexpectedCharge:
            Button { onResume(schedule) } label: {
                Label("Resume Tracking", systemImage: "play.fill")
            }
            .buttonStyle(PillButtonStyle(kind: .primary, compact: true))

            Button("Keep Paused") {
                withAnimation(.snappy(duration: 0.2)) {
                    run { try store.snoozeRenewalCheckIn(schedule.id, days: 35) }
                }
            }
            .buttonStyle(PillButtonStyle(compact: true))
        }
    }
}

// MARK: - Renewal Confirm Sheet (Different Amount / FX / Date + Atomic Schedule Advance)

struct RenewalConfirmSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let schedule: SubscriptionSchedule

    @State private var amount: String
    @State private var currency: String
    @State private var paidAt: Date = .now
    @State private var reference = ""
    @State private var updateFuturePrice = false
    @State private var error: String?

    init(schedule: SubscriptionSchedule) {
        self.schedule = schedule
        _amount = State(initialValue: schedule.price.amount.description)
        _currency = State(initialValue: schedule.price.currency)
    }

    private var linkedAccount: ConnectedAccount? {
        schedule.accountID.flatMap { id in store.state.accounts.first { $0.id == id } }
    }

    private var nextDateAfterSave: Date {
        RenewalCheckIn.advancedNextRenewal(for: schedule)
    }

    private var quickCurrencies: [String] {
        var list = [schedule.price.currency, store.state.defaultCurrency(), "SGD", "USD", "EUR"]
        var seen = Set<String>()
        list = list.filter { Money.validCurrency($0) && seen.insert($0.uppercased()).inserted }
        return Array(list.prefix(4))
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                MeshBackdrop(colors: Palette.brand(linkedAccount?.integrationID))
                HStack(spacing: 14) {
                    LogoCircle(integrationID: linkedAccount?.integrationID, size: 40, symbol: "calendar", onColor: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Confirm \(schedule.name) Payment")
                            .font(.system(size: 18, weight: .bold))
                            .tracking(-0.3)
                        Text("Logs confirmed payment and advances renewal to \(nextDateAfterSave.formatted(date: .abbreviated, time: .omitted))")
                            .font(.system(size: 12)).opacity(0.84)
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

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("ACTUAL CHARGE").font(.system(size: 10.5, weight: .bold)).tracking(0.85).foregroundStyle(.secondary)
                        HStack(alignment: .bottom, spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Amount Paid").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                                TextField("", text: $amount, prompt: Text("0.00"))
                                    .textFieldStyle(.plain).font(.system(size: 13))
                                    .padding(.horizontal, 11).frame(width: 130, height: 34)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.raised))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Currency").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                                TextField("", text: $currency, prompt: Text(schedule.price.currency))
                                    .textFieldStyle(.plain).font(.system(size: 13))
                                    .padding(.horizontal, 11).frame(width: 82, height: 34)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.raised))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Quick pick").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                                HStack(spacing: 5) {
                                    ForEach(quickCurrencies, id: \.self) { code in
                                        let active = currency.caseInsensitiveCompare(code) == .orderedSame
                                        Button(code) { currency = code }
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .padding(.horizontal, 8).frame(height: 26)
                                            .foregroundStyle(active ? Color.primary : Color.secondary)
                                            .background(Capsule().fill(active ? Palette.accent.opacity(0.22) : Palette.raised))
                                            .overlay(Capsule().strokeBorder(active ? Palette.accent.opacity(0.55) : Palette.border, lineWidth: 1))
                                            .buttonStyle(.plain)
                                    }
                                }
                                .frame(height: 34)
                            }
                        }

                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Paid On").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                                DatePicker("", selection: $paidAt, in: ...Date.now, displayedComponents: .date).labelsHidden()
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Receipt Reference").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                                TextField("", text: $reference, prompt: Text("Optional invoice ID"))
                                    .textFieldStyle(.plain).font(.system(size: 13))
                                    .padding(.horizontal, 11).frame(height: 34)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.raised))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
                            }
                        }

                        Toggle("Also update future renewal price to match this charge", isOn: $updateFuturePrice)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
                }
                .padding(22)
            }

            VStack(spacing: 10) {
                if let error { InlineNotice(text: error) }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.buttonStyle(PillButtonStyle()).keyboardShortcut(.cancelAction)
                    Button("Confirm & Advance Schedule") { save() }
                        .buttonStyle(PillButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
            .background(Palette.surface)
            .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
        }
        .frame(width: 520, height: 390)
        .background(Palette.canvas)
        .background(SheetChrome())
    }

    private func save() {
        do {
            guard let parsed = Money.parseAmount(amount) else {
                throw ValidationError.message("Enter a positive amount like 17.00.")
            }
            let curr = currency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? schedule.price.currency
                : currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            try store.markRenewalPaid(
                schedule.id,
                amount: Money(parsed, curr),
                paidAt: min(paidAt, Date.now),
                reference: reference,
                updateFuturePrice: updateFuturePrice
            )
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
