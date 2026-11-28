import SwiftUI
import UIKit

struct ReferralGiftView: View {
    @EnvironmentObject private var account: AccountStore
    @Environment(\.dismiss) private var dismiss
    let accountID: String
    let onUnavailable: () -> Void
    @State private var referral: AccountReferral?
    @State private var input = ""
    @State private var loading = false
    @State private var redeeming = false
    @State private var errorText: String?
    @State private var credited = false
    @State private var copied = false
    @FocusState private var editing: Bool

    private var code: String { input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
    var body: some View {
        NavigationStack {
            ZStack {
                PaperBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let referral {
                            if let hint = referral.inviterHint {
                                if credited {
                                    Label(L10n.text("300,000 Token 已到账。", "300,000 Tokens added."), systemImage: "checkmark.circle")
                                        .foregroundStyle(InkTheme.sage)
                                }
                                Text(L10n.text("你已经被「好友 · \(hint)」邀请，无法重复受邀。",
                                               "You have already accepted an invitation from friend · \(hint)."))
                                    .font(.subheadline)
                            } else {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(L10n.text("好友的邀请码", "Friend’s invitation code")).font(.footnote).foregroundStyle(InkTheme.secondary)
                                    HStack {
                                        TextField(L10n.text("输入 6 位邀请码", "6-character code"), text: $input)
                                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                                            .keyboardType(.asciiCapable).textFieldStyle(.roundedBorder)
                                            .focused($editing).disabled(redeeming)
                                            .accessibilityIdentifier("friendReferralCode")
                                        Button(L10n.text("确认领取", "Claim")) { Task { await claim() } }
                                            .buttonStyle(.borderedProminent).tint(InkTheme.ink)
                                            .disabled(redeeming || code.count != 6)
                                            .accessibilityIdentifier("claimReferral")
                                    }
                                }
                            }
                            if let errorText { Text(errorText).font(.footnote).foregroundStyle(InkTheme.cinnabar) }
                            Divider()
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.text("我的邀请码", "My invitation code")).font(.footnote).foregroundStyle(InkTheme.secondary)
                                HStack(spacing: 12) {
                                    Text(verbatim: referral.code).font(.system(size: 19, weight: .medium, design: .monospaced))
                                        .tracking(1).textSelection(.enabled)
                                    Button {
                                        UIPasteboard.general.string = referral.code
                                        copied = true
                                    } label: {
                                        Label(copied ? L10n.text("已复制", "Copied") : L10n.text("复制", "Copy"),
                                              systemImage: copied ? "checkmark" : "doc.on.doc")
                                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain).font(.footnote).foregroundStyle(InkTheme.secondary)
                                    .accessibilityIdentifier("copyReferralCode")
                                }
                                Text(L10n.text("尚未受邀的朋友填入你的邀请码后，你和朋友各得 300,000 Token 赠送额度。每人可受邀一次。",
                                               "When a friend who hasn’t accepted an invitation enters your code, you each receive 300,000 Tokens. Each person can accept one invitation."))
                                    .font(.footnote).foregroundStyle(InkTheme.secondary).lineSpacing(3)
                            }
                        } else if let errorText {
                            Text(errorText).font(.subheadline)
                            Button(L10n.text("重试", "Retry")) { Task { await load() } }.disabled(loading)
                        } else {
                            ProgressView().frame(maxWidth: .infinity)
                        }
                    }
                    .foregroundStyle(InkTheme.ink)
                    .padding(22).frame(maxWidth: 680).frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle(L10n.text("邀请赠额", "Invitation allowance"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(L10n.text("关闭", "Close")).accessibilityIdentifier("closeReferral")
                }
            }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .task { await load() }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            referral = try await account.referral(for: accountID)
            errorText = nil
        } catch {
            guard !Task.isCancelled else { return }
            if (error as? AccountAPIError)?.status == 404 { onUnavailable() }
            else { errorText = error.localizedDescription }
        }
    }

    private func claim() async {
        guard !redeeming, let referral, referral.inviterHint == nil else { return }
        guard code != referral.code else {
            errorText = AccountAPIError.server(status: 400, code: "self_referral").localizedDescription
            return
        }
        redeeming = true
        editing = false
        errorText = nil
        defer { redeeming = false }
        do {
            self.referral = try await account.redeemReferral(code, for: accountID)
            credited = true
            input = ""
            await account.refreshAfterCredit(for: accountID)
        } catch {
            guard !Task.isCancelled else { return }
            errorText = error.localizedDescription
            if case .server(_, "already_referred") = error as? AccountAPIError { await load() }
        }
    }
}
