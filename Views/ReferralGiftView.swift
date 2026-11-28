import SwiftUI
import UIKit

struct ReferralGiftView: View {
    @EnvironmentObject private var account: AccountStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let accountID: String
    let onUnavailable: () -> Void

    @State private var referral: AccountReferral?
    @State private var input = ""
    @State private var loading = false
    @State private var redeeming = false
    @State private var errorText: String?
    @State private var creditMessage: String?
    @State private var copied = false
    @FocusState private var editing: Bool

    private var code: String { input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
    private var canClaim: Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (65...90).contains($0) || (48...57).contains($0) } && !redeeming
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PaperBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let referral {
                            if let hint = referral.inviterHint {
                                acceptedInvitation(from: hint)
                            } else {
                                claimForm
                            }
                            ownInvitation(referral)
                        } else if let errorText {
                            Text(errorText).font(.subheadline).foregroundStyle(InkTheme.ink)
                            Button(L10n.text("重试", "Retry")) { Task { await load() } }
                                .buttonStyle(InkPrimaryButton()).disabled(loading)
                        } else {
                            ProgressView().tint(InkTheme.sage).frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 22).padding(.vertical, 14)
                    .frame(maxWidth: 560).frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.basedOnSize)
            }
            .navigationTitle(L10n.text("邀请赠额", "Invitation allowance"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .medium))
                            .foregroundStyle(InkTheme.ink).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("关闭", "Close")).accessibilityIdentifier("closeReferral")
                }
            }
        }
        .tint(InkTheme.cinnabar)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await load() }
    }

    private var claimForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            let fieldLabel = L10n.text("好友的邀请码", "Friend’s invitation code")
            Text(fieldLabel).font(.headline).foregroundStyle(InkTheme.ink)
                .accessibilityAddTraits(.isHeader)
            let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                let prompt = L10n.text("输入 6 位邀请码", "6-character code")
                TextField(fieldLabel, text: $input, prompt: Text(prompt).foregroundStyle(InkTheme.secondary))
                    .font(.body).foregroundStyle(InkTheme.ink)
                    .textFieldStyle(.plain).textInputAutocapitalization(.characters)
                    .autocorrectionDisabled().keyboardType(.asciiCapable).submitLabel(.done)
                    .padding(.horizontal, 14).frame(minHeight: 48)
                    .background(.white.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(editing ? InkTheme.cinnabar : InkTheme.line, lineWidth: 1))
                    .focused($editing).disabled(redeeming)
                    .accessibilityLabel(fieldLabel).accessibilityHint(prompt)
                    .accessibilityIdentifier("friendReferralCode")
                    .onChange(of: input) { _, _ in errorText = nil }
                    .onSubmit { if canClaim { Task { await claim() } } }

                Button { Task { await claim() } } label: {
                    Text(redeeming ? L10n.text("领取中…", "Claiming…") : L10n.text("确认领取", "Claim"))
                        .font(.body.weight(.medium)).padding(.horizontal, 16)
                }
                .buttonStyle(InkPrimaryButton())
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
                .disabled(!canClaim).opacity(canClaim ? 1 : 0.60)
                .accessibilityIdentifier("claimReferral")
            }
            if let errorText {
                Text(errorText).font(.footnote).foregroundStyle(InkTheme.cinnabar)
                    .accessibilityIdentifier("referralClaimError")
            }
        }
    }

    private func acceptedInvitation(from hint: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(L10n.text("你已经接受「好友 · \(hint)」的邀请。", "You’ve accepted the invitation from friend · \(hint)."))
                    .foregroundStyle(InkTheme.ink)
            } icon: {
                Image(systemName: "checkmark.circle").foregroundStyle(InkTheme.sage)
            }
            .font(.subheadline.weight(.medium)).accessibilityIdentifier("acceptedInvitation")
            if let creditMessage {
                Text(creditMessage).font(.subheadline).foregroundStyle(InkTheme.ink)
                    .accessibilityIdentifier("referralCreditMessage")
            }
        }
        .padding(.vertical, 4)
    }

    private func ownInvitation(_ referral: AccountReferral) -> some View {
        PaperCard(topPadding: 14, bottomPadding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("我的邀请码", "My invitation code"))
                    .font(.subheadline.weight(.medium)).foregroundStyle(InkTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 14))
                layout {
                    Text(verbatim: referral.code).font(.title2.monospaced().weight(.medium))
                        .tracking(1.5).foregroundStyle(InkTheme.ink).textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = referral.code
                        copied = true
                        UIAccessibility.post(notification: .announcement, argument: L10n.text("邀请码已复制", "Invitation code copied"))
                    } label: {
                        Label(copied ? L10n.text("已复制", "Copied") : L10n.text("复制", "Copy"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.footnote.weight(.medium)).foregroundStyle(InkTheme.ink)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(InkTheme.wash, in: Capsule())
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(copied ? L10n.text("邀请码已复制", "Invitation code copied") : L10n.text("复制我的邀请码", "Copy my invitation code"))
                    .accessibilityIdentifier("copyReferralCode")
                }
                Text(rewardTerms(referral.rewardAmount))
                    .font(.footnote).foregroundStyle(InkTheme.ink).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("referralRewardTerms")
            }
        }
    }

    private func rewardTerms(_ amount: Int?) -> String {
        if let amount {
            let value = amount.formatted(.number.locale(AppLanguage.current.locale))
            return L10n.text("尚未受邀的朋友填入你的邀请码后，你和朋友各得 \(value) Token 赠送额度。",
                             "When a friend accepts your invitation, you each receive \(value) Tokens.")
        }
        return L10n.text("尚未受邀的朋友填入你的邀请码后，你和朋友都可获得赠送额度。",
                         "When a friend accepts your invitation, you both receive a token allowance.")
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
        guard canClaim, let referral, referral.inviterHint == nil else { return }
        guard code != referral.code else {
            showClaimError(AccountAPIError.server(status: 400, code: "self_referral").localizedDescription)
            return
        }
        redeeming = true
        editing = false
        errorText = nil
        defer { redeeming = false }
        do {
            let result = try await account.redeemReferral(code, for: accountID, expectedRewardAmount: referral.rewardAmount)
            self.referral = result
            if let amount = result.creditedAmount {
                let value = amount.formatted(.number.locale(AppLanguage.current.locale))
                creditMessage = L10n.text("\(value) Token 已到账。", "\(value) Tokens added.")
            } else {
                creditMessage = L10n.text("可在 Token记录查看赠额。", "See your gift in Token history.")
            }
            UIAccessibility.post(notification: .announcement, argument: creditMessage)
            input = ""
            await account.refreshAfterCredit(for: accountID)
        } catch {
            guard !Task.isCancelled else { return }
            switch error as? AccountAPIError {
            case .server(_, "already_referred"):
                await load()
            case .server(409, "reward_amount_changed"):
                self.referral = nil
                await load()
                if let updated = self.referral {
                    if let amount = updated.rewardAmount {
                        let value = amount.formatted(.number.locale(AppLanguage.current.locale))
                        showClaimError(L10n.text("赠额已调整为每人 \(value) Token，请确认后再领取。",
                                                 "The reward is now \(value) Tokens each. Confirm again to claim it."))
                    } else {
                        showClaimError(error.localizedDescription)
                    }
                }
            case .server(404, _):
                onUnavailable()
            default:
                showClaimError(error.localizedDescription)
            }
        }
    }

    private func showClaimError(_ message: String) {
        errorText = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}
