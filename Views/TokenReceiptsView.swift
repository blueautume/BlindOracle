import SwiftUI

struct TokenReceiptsView: View {
    @EnvironmentObject private var account: AccountStore
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    let accountID: String
    let target: UUID?
    let onUnavailable: () -> Void
    @State private var receipts: [TokenReceipt] = []
    @State private var nextPage: Int? = 1
    @State private var loading = true
    @State private var errorText: String?
    @State private var generation = UUID()
    @State private var scrollTarget: UUID?
    @State private var refreshID = UUID()

    private struct ReceiptMonth: Identifiable {
        let start: Date?
        let receipts: [TokenReceipt]
        var id: Date? { start }
    }

    private var months: [ReceiptMonth] {
        let groups = Dictionary(grouping: receipts) { receipt in
            receipt.date.flatMap { calendar.dateInterval(of: .month, for: $0)?.start }
        }
        return groups.map { ReceiptMonth(start: $0.key, receipts: $0.value) }
            .sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }
    }

    private var dateStyle: Date.FormatStyle {
        Date.FormatStyle(locale: AppLanguage.current.locale, calendar: calendar, timeZone: calendar.timeZone)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PaperBackground()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(months) { month in
                                Section {
                                    ForEach(month.receipts) { receipt in
                                        row(receipt).id(receipt.id)
                                    }
                                } header: {
                                    monthHeading(month.start)
                                }
                            }
                            if let errorText {
                                VStack(spacing: 10) {
                                    Text(errorText)
                                    Button(L10n.text("重试", "Retry")) { Task { await load(restart: receipts.isEmpty) } }
                                }.padding().font(.footnote).frame(maxWidth: .infinity)
                            } else if let page = nextPage {
                                ProgressView().padding().frame(maxWidth: .infinity)
                                    .id(page)
                                    .onAppear {
                                        if !receipts.isEmpty { Task { await load(restart: false) } }
                                    }
                            } else if receipts.isEmpty {
                                Text(L10n.text("暂无 Token 增加记录。", "No token credits yet."))
                                    .font(.subheadline).foregroundStyle(InkTheme.secondary)
                                    .frame(maxWidth: .infinity).padding(.vertical, 32)
                            }
                        }
                        .padding(.horizontal, 26)
                        .padding(.top, 4).padding(.bottom, 28)
                        .frame(maxWidth: 600).frame(maxWidth: .infinity)
                    }
                    .onChange(of: scrollTarget) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
                    .refreshable { await load(restart: true) }
                }
            }
            .navigationTitle(L10n.text("Token记录", "Token history")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetCloseToolbarItem(identifier: "closeTokenReceipts") { dismiss() }
            }
        }
        .presentationDetents([.large]).presentationDragIndicator(.visible)
        .task(id: refreshID) { await load(restart: true) }
        .onReceive(NotificationCenter.default.publisher(for: .giftReceiptArrived)) { notice in
            guard let gift = notice.object as? GiftReceiptNotification,
                  gift.accountID == UUID(uuidString: accountID) else { return }
            refreshID = UUID()
        }
    }

    private func monthHeading(_ start: Date?) -> some View {
        HStack(spacing: 14) {
            Text(start?.formatted(dateStyle.year().month(.wide)) ?? L10n.text("日期未知", "Unknown date"))
                .font(.system(.title3, design: .serif, weight: .medium))
                .foregroundStyle(InkTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("receiptMonthHeading")
            Rectangle().fill(InkTheme.line.opacity(0.65))
                .frame(height: 0.5).accessibilityHidden(true)
        }
        .padding(.top, 22).padding(.bottom, 6)
    }

    private func row(_ receipt: TokenReceipt) -> some View {
        let source = Text(receipt.title).font(.body).foregroundStyle(InkTheme.ink)
        let amount = Text(verbatim: "+" + receipt.amount.formatted(.number.grouping(.automatic).locale(AppLanguage.current.locale)))
            .font(.body.weight(.medium)).monospacedDigit().foregroundStyle(InkTheme.sage)

        let stacked = VStack(alignment: .leading, spacing: 5) {
            source
            amount
        }
        return VStack(alignment: .leading, spacing: 7) {
            if typeSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        source
                        Spacer(minLength: 16)
                        amount
                    }
                    stacked
                }
            }
            if let date = receipt.date {
                Text(date.formatted(dateStyle.month(.abbreviated).day().hour().minute()))
                    .font(.footnote).foregroundStyle(InkTheme.secondary)
                    .accessibilityLabel(date.formatted(dateStyle.year().month().day().hour().minute()))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 15)
        .background {
            if receipt.id == target {
                RoundedRectangle(cornerRadius: 10)
                    .fill(InkTheme.sage.opacity(0.13)).padding(.horizontal, -8)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tokenReceipt-\(receipt.id.uuidString)")
    }

    private func load(restart: Bool) async {
        if restart {
            generation = UUID()
            receipts = []
            nextPage = 1
            scrollTarget = nil
        } else if loading { return }
        let expected = generation
        loading = true
        errorText = nil
        defer { if generation == expected { loading = false } }
        do {
            while let page = nextPage {
                let result = try await account.receipts(page: page, for: accountID)
                guard generation == expected, !Task.isCancelled else { return }
                var seen = Set(receipts.map(\.id))
                receipts += result.results.filter { $0.amount > 0 && seen.insert($0.id).inserted }
                nextPage = result.next == nil ? nil : page + 1
                if let target, scrollTarget == nil {
                    if receipts.contains(where: { $0.id == target }) {
                        scrollTarget = target
                    } else { continue }
                }
                if !receipts.isEmpty { break }
            }
        } catch {
            guard generation == expected, !Task.isCancelled else { return }
            if (error as? AccountAPIError)?.status == 404 && nextPage == 1 { onUnavailable() }
            else { errorText = error.localizedDescription }
        }
    }
}
