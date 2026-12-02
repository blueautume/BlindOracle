import SwiftUI

struct HistoryCloudBackupView: View {
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var backup: HistoryCloudBackup
    @ScaledMetric(relativeTo: .footnote) private var statusIndicatorWidth: CGFloat = 18
    @State private var confirmEnable = false
    @State private var restoreCandidate: HistoryCloudBackup.Snapshot?

    var body: some View {
        ZStack {
            PaperBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let user = account.user, account.canAccessMain, backup.isSupported {
                        controls(for: user)
                        backups
                        Text(L10n.text("关闭自动备份或注销应用账号后，已有备份仍留在 iCloud。如需删除，可前往系统设置管理 iCloud 储存空间。", "Existing backups stay in iCloud after you turn off backup or delete your app account. To remove them, manage iCloud storage in system Settings."))
                            .font(.footnote).foregroundStyle(InkTheme.secondary)
                    }
                }
                .padding(22)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("historyBackupScroll")
            .refreshable { await backup.refresh() }
        }
        .navigationTitle(L10n.text("iCloud 历史备份", "iCloud history backup"))
        .navigationBarTitleDisplayMode(.inline)
        .tint(InkTheme.cinnabar)
        .task(id: account.user?.id) {
            confirmEnable = false
            restoreCandidate = nil
            if account.canAccessMain, backup.isSupported { await backup.refresh() }
        }
    }

    private func controls(for user: AccountUser) -> some View {
        PaperCard {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(L10n.text("自动备份", "Automatic backup"), isOn: Binding(
                    get: { backup.isEnabled },
                    set: { enabled in
                        if enabled { confirmEnable = true }
                        else { backup.disable() }
                    }
                ))
                .font(.system(.headline, design: .serif))
                .tint(InkTheme.sage)
                .disabled(backup.isBusy || (!backup.isEnabled && !backup.isAvailable))
                .accessibilityIdentifier("historyBackupToggle")
                Text(L10n.text("将本机的聊天、人员档案和推演备份到你的 iCloud，在重装或换机后可选取备份恢复。", "Back up this device’s chats, profiles, and readings to your iCloud. You can choose a backup to restore after reinstalling or switching devices."))
                    .font(.subheadline).foregroundStyle(InkTheme.secondary)
                if let latest = backup.snapshots.first {
                    Text(L10n.text("最近云端备份 · \(dateLabel(latest.date))", "Latest iCloud backup · \(dateLabel(latest.date))"))
                        .font(.footnote)
                        .accessibilityIdentifier("historyBackupLatest")
                } else {
                    Text(L10n.text("最近云端备份 · —", "Latest iCloud backup · —"))
                        .font(.footnote).foregroundStyle(InkTheme.secondary)
                        .accessibilityLabel(L10n.text("暂无可显示的云端备份日期", "No cloud backup date is available"))
                }
                backupStatus
                if backup.isEnabled {
                    Button(L10n.text("立即备份", "Back up now")) { Task { await backup.backUpNow() } }
                        .buttonStyle(InkPrimaryButton())
                        .disabled(backup.isBusy || !backup.isAvailable)
                        .accessibilityIdentifier("historyBackupNow")
                }
                if !backup.isAvailable {
                    Button(L10n.text("重新检查 iCloud", "Check iCloud again")) { Task { await backup.refresh() } }
                        .disabled(backup.isBusy)
                        .accessibilityIdentifier("historyBackupRetry")
                }
            }
            .foregroundStyle(InkTheme.ink)
            .alert(L10n.text("将本机历史备份到 iCloud？", "Back up this device’s history to iCloud?"), isPresented: $confirmEnable) {
                Button(L10n.text("取消", "Cancel"), role: .cancel) {}
                Button(L10n.text("确认并开启", "Confirm and enable")) {
                    guard account.canAccessMain, account.user?.id == user.id else { return }
                    Task { await backup.enable() }
                }
            } message: {
                Text(L10n.text(
                    "当前应用账号为\(user.labelWithShortID)。本机历史可能包含其他账号曾留下的聊天、人员档案和推演。请确认这些记录都可以备份到当前设备的 iCloud，并允许此应用账号恢复。",
                    "You’re signed in as \(user.labelWithShortID). This device may contain chats, profiles, and readings left by another account. Confirm that all these records can be backed up to the device’s current iCloud and restored with this app account."
                ))
            }
        }
    }

    private var backupStatus: some View {
        HStack(alignment: .top, spacing: 8) {
            ZStack(alignment: .topLeading) {
                // Keep short status changes in the same two-line slot. Errors can use as many lines as needed.
                Text(verbatim: "Ag\nAg").hidden().accessibilityHidden(true)
                Text(backup.statusText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("historyBackupStatus")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // A text line supplies the real Dynamic Type line height and centers the spinner on the first line.
            Text(verbatim: "Ag")
                .fixedSize()
                .hidden()
                .frame(width: statusIndicatorWidth)
                .overlay {
                    if backup.isBusy {
                        ProgressView().controlSize(.small).tint(InkTheme.sage)
                            .accessibilityLabel(L10n.text("正在处理 iCloud 备份", "Working with iCloud backups"))
                            .accessibilityIdentifier("historyBackupSpinner")
                    }
                }
        }
        .font(.footnote)
        .foregroundStyle(InkTheme.secondary)
    }

    @ViewBuilder private var backups: some View {
        if !backup.snapshots.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionEyebrow(text: L10n.text("从备份恢复", "Restore from a backup"))
                    .accessibilityIdentifier("historyBackupRestoreHeading")
                PaperCard {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(backup.snapshots) { snapshot in
                            if snapshot.id != backup.snapshots.first?.id { Divider().overlay(InkTheme.line) }
                            Button { restoreCandidate = snapshot } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(dateLabel(snapshot.date)).font(.headline)
                                        Text(snapshot.deviceName).font(.subheadline)
                                        Text(counts(snapshot)).font(.footnote).foregroundStyle(InkTheme.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.down.circle").accessibilityHidden(true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 10).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).foregroundStyle(InkTheme.ink)
                            .disabled(backup.isBusy || !backup.isAvailable)
                            .accessibilityIdentifier("historyBackupSnapshot-\(snapshot.id)")
                        }
                    }
                }
            }
            .alert(item: $restoreCandidate) { snapshot in
                let detail = L10n.text(
                    "\(snapshot.deviceName) · \(dateLabel(snapshot.date))\n\(counts(snapshot))\n\n补入本机缺少的记录和聊天消息。已有记录发生冲突时保留本机内容。",
                    "\(snapshot.deviceName) · \(dateLabel(snapshot.date))\n\(counts(snapshot))\n\nMissing records and chat messages will be added. Existing local records take precedence in a conflict."
                )
                return Alert(title: Text(L10n.text("恢复这份备份？", "Restore this backup?")),
                             message: Text(detail),
                             primaryButton: .default(Text(L10n.text("合并恢复", "Merge and restore"))) {
                                 Task { await backup.restore(snapshot) }
                             },
                             secondaryButton: .cancel(Text(L10n.text("取消", "Cancel"))))
            }
        }
    }

    private func dateLabel(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(AppLanguage.current.locale))
    }

    private func counts(_ snapshot: HistoryCloudBackup.Snapshot) -> String {
        L10n.text("\(snapshot.conversationCount) 个对话 · \(snapshot.profileCount) 份档案 · \(snapshot.readingCount) 条推演",
                  "Chats: \(snapshot.conversationCount) · Profiles: \(snapshot.profileCount) · Readings: \(snapshot.readingCount)")
    }
}
