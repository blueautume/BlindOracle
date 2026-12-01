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
    @State private var active: ActiveLoad?
    @State private var failure: LoadFailure?
    @State private var isPullRefreshing = false
    @State private var scrollTarget: UUID?

    private enum Request: Equatable {
        case reload, page(Int)
    }

    private struct ActiveLoad {
        let request: Request
        let task: Task<Void, Never>
    }

    private struct LoadFailure {
        let request: Request
        let message: String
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
                            if let failure, failure.request == .reload {
                                retryView(failure)
                            }
                            ForEach(receipts) { receipt in
                                row(receipt).id(receipt.id)
                            }
                            if let failure {
                                if failure.request != .reload { retryView(failure) }
                            } else if let active {
                                if !isPullRefreshing && (receipts.isEmpty || active.request != .reload) {
                                    ProgressView().padding().frame(maxWidth: .infinity)
                                        .accessibilityIdentifier("tokenHistoryLoading")
                                }
                            } else if let page = nextPage, !receipts.isEmpty, !isPullRefreshing {
                                Color.clear.frame(height: 1).id(page)
                                    .onAppear { start(.page(page)) }
                                    .accessibilityHidden(true)
                            } else if nextPage == nil && receipts.isEmpty {
                                Text(L10n.text("暂无 Token 增加记录。", "No token credits yet."))
                                    .font(.subheadline).foregroundStyle(InkTheme.secondary)
                                    .frame(maxWidth: .infinity).padding(.vertical, 32)
                            }
                        }
                        .padding(.horizontal, 26)
                        .padding(.top, 12).padding(.bottom, 28)
                        .frame(maxWidth: 600).frame(maxWidth: .infinity)
                    }
                    .onChange(of: scrollTarget) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
                    .accessibilityIdentifier("tokenHistoryScroll")
                    .refreshable { await pullToRefresh() }
                }
            }
            .navigationTitle(L10n.text("Token记录", "Token history")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetCloseToolbarItem(identifier: "closeTokenReceipts") { dismiss() }
            }
        }
        .presentationDetents([.large]).presentationDragIndicator(.visible)
        .onAppear { start(.reload) }
        .onDisappear {
            active?.task.cancel()
            active = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .giftReceiptArrived)) { notice in
            guard let gift = notice.object as? GiftReceiptNotification,
                  gift.accountID == UUID(uuidString: accountID) else { return }
            start(.reload, replacing: true)
        }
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
                Text(date.formatted(dateStyle.year().month(.abbreviated).day().hour().minute()))
                    .font(.footnote).foregroundStyle(InkTheme.secondary)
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

    private func retryView(_ failure: LoadFailure) -> some View {
        VStack(spacing: 10) {
            Text(failure.message)
            Button(L10n.text("重试", "Retry")) { start(failure.request) }
                .accessibilityIdentifier("tokenHistoryRetry")
        }
        .padding().font(.footnote).frame(maxWidth: .infinity)
    }

    @MainActor private func pullToRefresh() async {
        isPullRefreshing = true
        defer { isPullRefreshing = false }
        var pending = start(.reload)
        while let task = pending {
            await task.value
            guard task.isCancelled, active?.request == .reload else { break }
            pending = active?.task
        }
    }

    @MainActor @discardableResult
    private func start(_ request: Request, replacing: Bool = false) -> Task<Void, Never>? {
        if let active {
            if active.request == request && !replacing { return active.task }
            guard request == .reload else { return nil }
            active.task.cancel()
        }
        if case .page(let page) = request, page != nextPage || isPullRefreshing { return nil }

        failure = nil
        let task = Task { await fetch(request) }
        active = ActiveLoad(request: request, task: task)
        return task
    }

    @MainActor private func fetch(_ request: Request) async {
        var rows: [TokenReceipt]
        var cursor: Int?
        switch request {
        case .reload:
            rows = []
            cursor = 1
        case .page(let page):
            rows = receipts
            cursor = page
        }
        var seen = Set(rows.map(\.id))
        let previousCount = rows.count
        let replacingVisibleRows = request == .reload && !receipts.isEmpty
        var retryRequest = request
        defer { if !Task.isCancelled { active = nil } }

        do {
            while let page = cursor {
                let result = try await account.receipts(page: page, for: accountID)
                try Task.checkCancellation()
                rows += result.results.filter { $0.amount > 0 && seen.insert($0.id).inserted }
                cursor = result.next == nil ? nil : page + 1
                if !replacingVisibleRows {
                    receipts = rows
                    nextPage = cursor
                    if let cursor { retryRequest = .page(cursor) }
                }
                if let target, !seen.contains(target) { continue }
                if rows.count > previousCount { break }
            }

            if replacingVisibleRows {
                receipts = rows
                nextPage = cursor
            }
            if scrollTarget == nil, let target, seen.contains(target) { scrollTarget = target }
        } catch {
            guard !Task.isCancelled else { return }
            if (error as? AccountAPIError)?.status == 404 && cursor == 1 { onUnavailable() }
            else { failure = LoadFailure(request: retryRequest, message: error.localizedDescription) }
        }
    }
}
