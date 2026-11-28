import SwiftUI

struct TokenReceiptsView: View {
    @EnvironmentObject private var account: AccountStore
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

    var body: some View {
        NavigationStack {
            ZStack {
                PaperBackground()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(receipts) { receipt in
                                row(receipt).id(receipt.id)
                            }
                            if let errorText {
                                VStack(spacing: 10) {
                                    Text(errorText)
                                    Button(L10n.text("重试", "Retry")) { Task { await load(restart: receipts.isEmpty) } }
                                }.padding().font(.footnote)
                            } else if let page = nextPage {
                                ProgressView().padding()
                                    .id(page)
                                    .onAppear {
                                        if !receipts.isEmpty { Task { await load(restart: false) } }
                                    }
                            } else if receipts.isEmpty {
                                Text(L10n.text("暂无 Token 增加记录。", "No token credits yet."))
                                    .font(.subheadline).foregroundStyle(InkTheme.secondary).padding()
                            }
                        }
                        .padding(.horizontal, 22).frame(maxWidth: 680).frame(maxWidth: .infinity)
                    }
                    .onChange(of: scrollTarget) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
                    .refreshable { await load(restart: true) }
                }
            }
            .navigationTitle(L10n.text("Token记录", "Token history")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(L10n.text("关闭", "Close")).accessibilityIdentifier("closeTokenReceipts")
                }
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

    private func row(_ receipt: TokenReceipt) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(receipt.title).font(.subheadline).foregroundStyle(InkTheme.ink)
                if let date = receipt.date {
                    Text(date.formatted(date: .numeric, time: .shortened))
                        .font(.caption).foregroundStyle(InkTheme.secondary)
                }
            }
            Spacer(minLength: 4)
            Text(verbatim: "+" + receipt.amount.formatted(.number.grouping(.automatic).locale(AppLanguage.current.locale)))
                .font(.system(size: 15, weight: .medium)).monospacedDigit().foregroundStyle(InkTheme.sage)
                .fixedSize()
        }
        .padding(.vertical, 10).frame(minHeight: 56)
        .padding(.horizontal, 4)
        .background(receipt.id == target ? InkTheme.sage.opacity(0.13) : .clear)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .combine)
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
