import BackgroundTasks
import SwiftUI
import UIKit
import AuthenticationServices

@main struct BlindOracleApp: App {
    @UIApplicationDelegateAdaptor(GiftPushCoordinator.self) private var giftPush
    @StateObject private var bootstrap = Self.makeLaunchCoordinator()
    @StateObject private var firstLaunchNetwork = FirstLaunchNetworkWarmup()
    @State private var pendingAppleSignIn = false

    private static func makeLaunchCoordinator() -> AppServiceLaunchCoordinator {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if AppServiceBootstrapPolicy.isProductionLaunchUIFixture {
            return AppServiceLaunchCoordinator(provider: UnavailableLaunchStoreKitFixture(),
                                               launchMode: .production(offerAccountChoice: { true }))
        }
        if arguments.contains("--ui-testing-local") && arguments.contains(where: { $0.hasPrefix("--ui-testing-service-") }) {
            return AppServiceLaunchCoordinator()
        }
        #endif
        return AppServiceLaunchCoordinator(launchMode: .production(offerAccountChoice: {
            let vault = AccountSessionVault(service: ServiceEnvironment.production.sessionKeychainService)
            // An unreadable Keychain may still contain a formal session. Let the
            // normal account recovery flow preserve it and report the error.
            do { return try !vault.hasStoredSession() } catch { return false }
        }))
    }

    init() {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-testing-local"), arguments.contains("--ui-testing-reset-language") {
            UserDefaults.standard.removeObject(forKey: AppLanguage.preferenceKey)
        }
        // A unit-test host shares the simulator's app domain with UI tests.
        // Begin it with defaults rather than a preceding UI run's choices.
        if AppServiceBootstrapPolicy.isUnitTestHost
            || (arguments.contains("--ui-testing-local") && arguments.contains("--ui-testing-reset")) {
            UserDefaults.standard.removeObject(forKey: CastingMethodPreferences.meihuaKey)
            UserDefaults.standard.removeObject(forKey: CastingMethodPreferences.liuyaoKey)
        }
        #endif
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor(InkTheme.paper)
        appearance.shadowColor = UIColor(InkTheme.line.withOpacity(0.4))
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
    }
    var body: some Scene {
        WindowGroup {
            ZStack {
                switch bootstrap.state {
                case .resolving:
                    AppServiceLaunchSurface(isRecovering: false, isWaitingForNetwork: bootstrap.isWaitingForNetwork,
                                            isWaitingForStoreKit: bootstrap.isWaitingForStoreKit) { }
                case .accountSelection:
                    AppServiceAccountSelectionView {
                        pendingAppleSignIn = true
                        bootstrap.selectProduction()
                    } chooseSandbox: { invite in
                        bootstrap.selectSandboxReview(invite: invite)
                    }
                case .recoveryRequired:
                    AppServiceLaunchSurface(isRecovering: true, failure: bootstrap.failure, diagnosticText: bootstrap.diagnosticText,
                                            isWaitingForNetwork: bootstrap.isWaitingForNetwork,
                                            isWaitingForStoreKit: bootstrap.isWaitingForStoreKit) {
                        Task { await bootstrap.retryFromUser() }
                    }
                case .ready(let context):
                    #if DEBUG
                    if AppServiceBootstrapPolicy.isUnitTestHost { AccountRestoringView() }
                    else { ResolvedBlindOracleRoot(context: context, firstLaunchNetwork: firstLaunchNetwork, giftPush: giftPush, pendingAppleSignIn: $pendingAppleSignIn) }
                    #else
                    ResolvedBlindOracleRoot(context: context, firstLaunchNetwork: firstLaunchNetwork, giftPush: giftPush, pendingAppleSignIn: $pendingAppleSignIn)
                    #endif
                }
            }
            .preferredColorScheme(.light).tint(InkTheme.cinnabar)
            .task {
                startFirstLaunchNetworkIfActive()
                await bootstrap.setApplicationActive(UIApplication.shared.applicationState == .active)
                await bootstrap.resolve()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                Task { @MainActor in
                    startFirstLaunchNetworkIfActive()
                    await bootstrap.setApplicationActive(UIApplication.shared.applicationState == .active)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                Task { @MainActor in
                    await bootstrap.setApplicationActive(UIApplication.shared.applicationState == .active)
                }
            }
        }
    }

    private func startFirstLaunchNetworkIfActive() {
        #if DEBUG
        if AppServiceBootstrapPolicy.isUnitTestHost || ProcessInfo.processInfo.arguments.contains("--ui-testing-local") { return }
        #endif
        guard UIApplication.shared.applicationState == .active else { return }
        firstLaunchNetwork.startIfNeeded()
    }
}

#if DEBUG
private struct UnavailableLaunchStoreKitFixture: AppTransactionEvidenceProviding {
    func evidence(for request: AppTransactionEvidenceRequest) async throws -> AppTransactionRouteEvidence {
        try await Task.sleep(for: .seconds(60))
        throw AppServiceLaunchTimeout()
    }
}
#endif

private struct AppServiceLaunchSurface: View {
    let isRecovering: Bool
    var failure: AppServiceLaunchFailure? = nil
    var diagnosticText: String = ""
    var isWaitingForNetwork = false
    var isWaitingForStoreKit = false
    let retry: () -> Void
    @State private var diagnosticsCopied = false
    private var recoveryMessage: String {
        switch failure?.kind {
        case .network:
            return L10n.text("暂时无法连接 App Store，请检查网络后重新验证。", "Couldn’t connect to the App Store. Check your connection and try verifying again.")
        case .userCancelled:
            return L10n.text("商店账号验证已取消，你可以重新验证。", "App Store authentication was cancelled. You can verify again.")
        case .requestCancelled:
            return L10n.text("商店验证请求被中断，请重新验证。", "The App Store verification request was interrupted. Please try again.")
        case .taskCancelled:
            return L10n.text("应用准备过程已中断，请重新验证。", "App preparation was interrupted. Please verify again.")
        case .timedOut:
            return L10n.text("商店验证等待超时，请检查网络后重新验证。", "App Store verification timed out. Check your connection and try again.")
        case .unverified:
            return L10n.text("App Store 凭据暂未通过验证，请重新验证后继续。", "Your App Store credentials couldn’t be verified. Verify again to continue.")
        default:
            return L10n.text("暂时无法验证 App Store 凭据，请重新验证后继续。", "Couldn’t verify your App Store credentials. Verify again to continue.")
        }
    }
    var body: some View {
        ZStack {
            PaperBackground()
            VStack(spacing: 20) {
                OracleMark(size: 80)
                Text(L10n.text("瞎子", "BlindOracle"))
                    .font(.system(size: 28, weight: .medium, design: .serif)).foregroundStyle(InkTheme.ink)
                if isRecovering {
                    Text(recoveryMessage)
                        .font(.subheadline).foregroundStyle(InkTheme.secondary).multilineTextAlignment(.center)
                    Button(L10n.text("重新验证 App Store", "Verify with App Store"), action: retry)
                        .buttonStyle(InkPrimaryButton()).accessibilityIdentifier("retryServiceEnvironment")
                        .disabled(isWaitingForStoreKit)
                    Text(L10n.text("系统可能要求验证你的 App Store 账号。", "You may be asked to authenticate your App Store account."))
                        .font(.caption).foregroundStyle(InkTheme.secondary).multilineTextAlignment(.center)
                    if let failure {
                        Text(L10n.text("验证代码：", "Verification code: ") + failure.diagnosticCode)
                            .font(.caption2).foregroundStyle(InkTheme.secondary).textSelection(.enabled)
                            .accessibilityIdentifier("serviceEnvironmentFailureCode")
                    }
                    if !diagnosticText.isEmpty {
                        Button {
                            UIPasteboard.general.string = diagnosticText
                            diagnosticsCopied = true
                        } label: {
                            Label(L10n.text(diagnosticsCopied ? "诊断信息已复制" : "复制诊断信息", diagnosticsCopied ? "Diagnostics copied" : "Copy diagnostics"),
                                  systemImage: diagnosticsCopied ? "checkmark" : "doc.on.doc")
                                .font(.footnote)
                        }
                        .accessibilityIdentifier("copyServiceEnvironmentDiagnostics")
                        Text(L10n.text("可将诊断信息发给开发者协助排查。", "Share the diagnostics with the developer for help."))
                            .font(.caption2).foregroundStyle(InkTheme.secondary).multilineTextAlignment(.center)
                    }
                } else {
                    ProgressView().controlSize(.small).tint(InkTheme.secondary)
                        .accessibilityLabel(L10n.text("正在准备应用", "Preparing the app"))
                }
                if isWaitingForStoreKit {
                    Text(L10n.text("系统仍在结束上一次验证，请稍候。", "The system is still finishing the previous verification. Please wait."))
                        .font(.footnote).foregroundStyle(InkTheme.secondary).multilineTextAlignment(.center)
                } else if isWaitingForNetwork {
                    Text(L10n.text("正在等待网络连接，允许联网后会自动继续验证。", "Waiting for a network connection. Verification will continue automatically when connected."))
                        .font(.footnote).foregroundStyle(InkTheme.secondary).multilineTextAlignment(.center)
                        .accessibilityIdentifier("serviceEnvironmentWaitingForNetwork")
                    Button(L10n.text("前往系统设置", "Open Settings")) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .font(.footnote).accessibilityIdentifier("serviceEnvironmentSettings")
                }
            }.padding(28).frame(maxWidth: 460).padding(.bottom, 30)
        }.accessibilityIdentifier(isRecovering ? "serviceEnvironmentRecovery" : "serviceEnvironmentLaunch")
    }
}

/// Account, task and purchase services capture the same per-process route.
private struct ResolvedBlindOracleRoot: View {
    private struct GiftPushRefresh: Equatable {
        let accountID: String?
        let isActive: Bool
        let language: AppLanguage
    }

    let context: AppServiceContext
    private let firstLaunchNetwork: FirstLaunchNetworkWarmup
    @ObservedObject private var giftPush: GiftPushCoordinator
    @StateObject private var store: OracleStore
    @StateObject private var account: AccountStore
    @StateObject private var purchases = AccountPurchaseStore()
    @StateObject private var cloudBackup: HistoryCloudBackup
    @State private var showsCloudBackups = false
    @State private var dismissedBackupOwner: String?
    @Binding private var pendingAppleSignIn: Bool
    @State private var analysisBackgroundExecution = AnalysisBackgroundExecution()
    @State private var chatDraft = ""
    @State private var showHistory = false
    @State private var settingsPresented = false
    @State private var receiptRequest: TokenReceiptRequest?
    @State private var isRestoringChat: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AppLanguage.preferenceKey) private var preference: AppLanguagePreference = .system
    init(context: AppServiceContext, firstLaunchNetwork: FirstLaunchNetworkWarmup,
         giftPush: GiftPushCoordinator, pendingAppleSignIn: Binding<Bool>) {
        self.context = context
        self.firstLaunchNetwork = firstLaunchNetwork
        self.giftPush = giftPush
        _pendingAppleSignIn = pendingAppleSignIn
        var supportsCloudBackup = context.environment == .production
        #if DEBUG
        if context.source == .debugFixture {
            supportsCloudBackup = supportsCloudBackup && ProcessInfo.processInfo.arguments.contains("--ui-testing-history-cloud")
        }
        #endif
        _cloudBackup = StateObject(wrappedValue: HistoryCloudBackup(isSupported: supportsCloudBackup))
        let vault = LocalVault.forContext(context)
        let oracle = OracleStore(vault: vault)
        _store = StateObject(wrappedValue: oracle)
        _isRestoringChat = State(initialValue: !oracle.messages.isEmpty)
        _account = StateObject(wrappedValue: AccountStore.makeAppStore(localDataVault: vault, localDataErasure: { [weak oracle] in
            guard let oracle else { throw AccountAPIError.storage }
            try await oracle.eraseLocalDataAfterAccountDeletion()
        }))
    }
    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch account.accessState {
                case .authenticated:
                    if shouldOfferCloudRestore { cloudRestoreBanner }
                    TabView(selection: $store.selectedTab) {
                        ChatView(draft: $chatDraft, showHistory: $showHistory, isRestoringChat: $isRestoringChat)
                            .tabItem { Label(L10n.ui("tab.chat", language: preference.language), systemImage: "bubble.left.and.bubble.right") }.tag(0)
                        DataLibraryView(settingsPresented: $settingsPresented, receiptRequest: $receiptRequest)
                            .tabItem { Label(L10n.ui("tab.data", language: preference.language), systemImage: "books.vertical").accessibilityIdentifier("dataTab") }.tag(1)
                    }
                    .sheet(isPresented: $settingsPresented) { OracleSettingsView().id(preference.language) }
                    .sheet(isPresented: $showsCloudBackups) {
                        NavigationStack {
                            HistoryCloudBackupView()
                                .toolbar { SheetCloseToolbarItem(identifier: "closeHistoryCloudBackup") { showsCloudBackups = false } }
                        }
                    }
                case .restoring: AccountRestoringView()
                case .recoveryRequired: AccountRecoveryView()
                case .signedOut:
                    AccountGateView(automaticallyStartSignIn: pendingAppleSignIn,
                                    waitForConnectivity: firstLaunchNetwork.waitForSignInNetwork,
                                    automaticSignInDidStart: { pendingAppleSignIn = false })
                }
            }
        }
        .accessibilityHidden(showHistory || showsChatRestoration)
        .allowsHitTesting(!showHistory && !showsChatRestoration)
        .overlay {
            if account.canAccessMain {
                ConversationHistoryOverlay(isPresented: $showHistory)
            }
        }
        .overlay {
            ZStack {
                if showsChatRestoration {
                    AccountRestoringView(progressLabel: L10n.text("正在恢复对话", "Restoring your conversation"))
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isRestoringChat)
        }
        // Refresh values from view helpers and stores while retaining the app's store.
        .id(preference.language)
        .tint(InkTheme.cinnabar).preferredColorScheme(.light)
        .environment(\.locale, preference.language.locale)
        .environmentObject(store)
        .environmentObject(account)
        .environmentObject(purchases)
        .environmentObject(cloudBackup)
        .task(id: backupOwnerID) {
            guard let ownerID = backupOwnerID else { cloudBackup.deactivate(); return }
            await cloudBackup.configure(ownerID: ownerID, store: store)
        }
        .onReceive(NotificationCenter.default.publisher(for: .oracleHistoryDidChange)) { notification in
            if backupOwnerID != nil, notification.object as? OracleStore === store { cloudBackup.localHistoryChanged() }
        }
        .task {
            if context.source != .debugFixture { purchases.startObserving() }
            await account.restore(); store.refreshCredential()
            if account.accessState != .signedOut { pendingAppleSignIn = false }
            if account.canAccessMain { await resumeBillingAndTasks() }
        }
        .task(id: GiftPushRefresh(accountID: account.canAccessMain ? account.user?.id : nil,
                                  isActive: scenePhase == .active, language: preference.language)) {
            guard context.source != .debugFixture, scenePhase == .active else { return }
            await giftPush.refresh(account: account, language: preference.language)
        }
        .onChange(of: account.canAccessMain) { _, allowed in
            if !allowed {
                showsCloudBackups = false
                dismissedBackupOwner = nil
                cloudBackup.deactivate()
                receiptRequest = nil
                settingsPresented = false
                showHistory = false
            }
            else {
                openGiftPushIfReady()
                Task { await resumeBillingAndTasks() }
            }
        }
        .onChange(of: account.accessState) { _, state in
            if state == .signedOut, context.source != .debugFixture { giftPush.signedOut() }
        }
        .onChange(of: giftPush.openedReceipt, initial: true) { _, _ in openGiftPushIfReady() }
        .onChange(of: store.selectedTab) { _, tab in
            if tab != 0 { showHistory = false }
        }
        .onChange(of: store.historyResetID) { _, _ in
            chatDraft = ""
            settingsPresented = false
            showHistory = false
        }
        .onChange(of: account.deletionResetID) { _, _ in
            chatDraft = ""; settingsPresented = false
            if context.source != .debugFixture { giftPush.signedOut() }
            purchases.clearDeletedAccountData()
        }
        .onReceive(NotificationCenter.default.publisher(for: .accountBalanceChanged).receive(on: RunLoop.main)) { _ in
            if account.canAccessMain { Task { await account.refreshOverview() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .giftReceiptArrived)) { notification in
            guard let receipt = notification.object as? GiftReceiptNotification,
                  let userID = account.user?.id, UUID(uuidString: userID) == receipt.accountID else { return }
            Task { await account.refreshAfterCredit(for: userID) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .accountSessionChanged).receive(on: RunLoop.main)) { _ in
            store.refreshCredential()
            Task {
                await account.sessionChanged()
                if account.accessState == .restoring { await account.restore(force: true) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ASAuthorizationAppleIDProvider.credentialRevokedNotification).receive(on: RunLoop.main)) { _ in
            Task { await account.verifyAppleCredentialState() }
        }
        .onReceive(store.$phase.removeDuplicates()) { phase in
            analysisBackgroundExecution.update(phase, store: store)
        }
        .onReceive(store.$messages) { messages in
            analysisBackgroundExecution.recordOutput(in: messages)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            store.checkpoint()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .background { analysisBackgroundExecution.protectCurrentWork() }
            if phase == .active {
                if backupOwnerID != nil { Task { await cloudBackup.refresh() } }
                store.refreshCredential()
                Task {
                    if account.canAccessMain {
                        await account.verifyAppleCredentialState()
                        if account.canAccessMain {
                            startPurchaseRecovery()
                            await account.refreshOverview()
                        }
                    } else { await account.restore(force: true) }
                }
            }
        }
    }
    private var backupOwnerID: String? {
        guard account.canAccessMain, cloudBackup.isSupported else { return nil }
        return account.user?.id
    }

    private var shouldOfferCloudRestore: Bool {
        guard let owner = backupOwnerID, dismissedBackupOwner != owner, !cloudBackup.snapshots.isEmpty else { return false }
        return store.messages.isEmpty && store.conversations.allSatisfy(\.isEmpty) && store.runs.isEmpty && store.profiles.isEmpty
    }

    private var cloudRestoreBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "icloud.and.arrow.down").foregroundStyle(InkTheme.cinnabar)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text("在 iCloud 找到历史备份", "History backup found in iCloud")).font(.subheadline.weight(.medium))
                Button(L10n.text("查看备份", "View backups")) { showsCloudBackups = true }
                    .font(.subheadline)
                    .accessibilityIdentifier("openDiscoveredCloudBackups")
            }
            Spacer()
            Button { dismissedBackupOwner = backupOwnerID } label: { Image(systemName: "xmark") }
                .accessibilityLabel(L10n.text("稍后再说", "Maybe later"))
                .frame(minWidth: 44, minHeight: 44)
        }
        .padding(.horizontal).padding(.vertical, 4)
        .background(InkTheme.paper)
        .accessibilityElement(children: .contain)
    }

    private var showsChatRestoration: Bool {
        isRestoringChat && account.canAccessMain && store.selectedTab == 0
    }

    private func openGiftPushIfReady() {
        guard account.canAccessMain, let receipt = giftPush.consumeOpen(for: account.user?.id) else { return }
        settingsPresented = false
        showHistory = false
        store.selectedTab = 1
        receiptRequest = TokenReceiptRequest(entryID: receipt.entryID)
    }
    private func startPurchaseRecovery() {
        guard context.source != .debugFixture else { return }
        purchases.requestUnfinishedReconciliation()
    }
    private func resumeBillingAndTasks() async {
        guard context.source != .debugFixture else { return }
        startPurchaseRecovery()
        await store.flushQuotaEnds()
        await AIQuotaTaskService.shared.flushPendingEnds()
    }
}

@MainActor
private final class AnalysisBackgroundExecution {
    private final class Attempt {
        weak var store: OracleStore?
        var phase: OraclePhase
        var finishing = false
        var hasOutput = false
        var assertion: UIBackgroundTaskIdentifier = .invalid
        var requestID: String?
        var continuedTask: BGTask?

        init(phase: OraclePhase, store: OracleStore) {
            self.phase = phase
            self.store = store
        }
    }

    private var current: Attempt?

    func update(_ phase: OraclePhase, store: OracleStore) {
        if phase.isBusy {
            if let current, !current.finishing {
                guard current.phase != phase else { return }
                current.phase = phase
                updateProgress(for: current)
                return
            }
            let previous = current
            let attempt = Attempt(phase: phase, store: store)
            current = attempt
            protectCurrentWork()
            if let previous { finish(previous, success: false) }
            if #available(iOS 26.0, *), store.hasCredential,
               UIApplication.shared.applicationState == .active {
                requestContinuedProcessing(for: attempt)
            }
        } else if let attempt = current, !attempt.finishing {
            attempt.finishing = true
            // Let the store save the outcome before the last assertion is released.
            Task { @MainActor [weak self, weak store] in
                guard let self, current === attempt else { return }
                let status = store?.activities.last?.status
                finish(attempt, success: status == .completed || status == .waiting)
            }
        }
    }

    func recordOutput(in messages: [ChatMessage]) {
        guard let attempt = current, !attempt.finishing, attempt.phase == .synthesizing, !attempt.hasOutput,
              let message = messages.last, message.id == attempt.store?.activityMessageID,
              message.role == .assistant, !message.content.isEmpty else { return }
        attempt.hasOutput = true
        updateProgress(for: attempt)
    }

    func protectCurrentWork() {
        guard let attempt = current, !attempt.finishing,
              attempt.assertion == .invalid, attempt.continuedTask == nil else { return }
        attempt.assertion = UIApplication.shared.beginBackgroundTask(withName: "Finish analysis") { [weak self, weak attempt] in
            guard let self, let attempt else { return }
            if current === attempt, !attempt.finishing, attempt.continuedTask == nil,
               UIApplication.shared.applicationState == .background {
                attempt.store?.suspendAnalysisForBackgroundExpiration()
            }
            endAssertion(for: attempt)
        }
    }

    @available(iOS 26.0, *)
    private func requestContinuedProcessing(for attempt: Attempt) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let id = bundleID + ".analysis." + UUID().uuidString
        let scheduler = BGTaskScheduler.shared
        let registered = scheduler.register(forTaskWithIdentifier: id, using: .main) { [weak self, weak attempt] task in
            MainActor.assumeIsolated {
                guard let self, let attempt, self.current === attempt, !attempt.finishing,
                      let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                attempt.continuedTask = task
                task.expirationHandler = { [weak self, weak attempt] in
                    Task { @MainActor in
                        guard let self, let attempt, self.current === attempt else { return }
                        if !attempt.finishing { attempt.store?.suspendAnalysisForBackgroundExpiration() }
                        self.finish(attempt, success: false)
                    }
                }
                task.progress.totalUnitCount = 4
                self.updateProgress(for: attempt)
                self.endAssertion(for: attempt)
            }
        }
        guard registered else { return }
        attempt.requestID = id
        let request = BGContinuedProcessingTaskRequest(identifier: id,
            title: L10n.text("正在解读", "Preparing your reading"), subtitle: presentation(for: attempt.phase).subtitle)
        // The analysis is already running. Keep the short assertion if iOS declines the longer task.
        request.strategy = .fail
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            Task.detached { try? await scheduler.submitTaskRequest(request) }
            return
        }
        #endif
        try? scheduler.submit(request)
    }

    private func updateProgress(for attempt: Attempt) {
        guard #available(iOS 26.0, *), let task = attempt.continuedTask as? BGContinuedProcessingTask else { return }
        let presentation = presentation(for: attempt.phase)
        let completedUnits = attempt.hasOutput ? 3 : presentation.completedUnits
        task.progress.completedUnitCount = max(task.progress.completedUnitCount, completedUnits)
        let subtitle = attempt.hasOutput ? L10n.text("正在输出回答", "Writing the answer") : presentation.subtitle
        task.updateTitle(task.title, subtitle: subtitle)
    }

    private func presentation(for phase: OraclePhase) -> (completedUnits: Int64, subtitle: String) {
        switch phase {
        case .planning: (0, L10n.text("正在理解问题", "Understanding the question"))
        case .calculating: (1, L10n.text("正在推演", "Calculating the reading"))
        default: (2, L10n.text("正在整理回答", "Preparing the answer"))
        }
    }

    private func finish(_ attempt: Attempt, success: Bool) {
        if current === attempt { current = nil }
        if let task = attempt.continuedTask {
            attempt.continuedTask = nil
            if success, #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
                task.progress.completedUnitCount = task.progress.totalUnitCount
            }
            task.setTaskCompleted(success: success)
        } else if let id = attempt.requestID {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
        }
        endAssertion(for: attempt)
    }

    private func endAssertion(for attempt: Attempt) {
        let assertion = attempt.assertion
        guard assertion != .invalid else { return }
        attempt.assertion = .invalid
        UIApplication.shared.endBackgroundTask(assertion)
    }
}

struct AppLanguageSettingsRow: View {
    @AppStorage(AppLanguage.preferenceKey) private var preference: AppLanguagePreference = .system

    var body: some View {
        let label = L10n.ui("settings.language")
        HStack {
            Text(label).font(.system(size: 15, design: .serif))
            Spacer()
            Picker(label, selection: $preference) {
                Text(L10n.ui("settings.language.system")).tag(AppLanguagePreference.system)
                Text(verbatim: "简体中文").tag(AppLanguagePreference.simplifiedChinese)
                Text(verbatim: "English").tag(AppLanguagePreference.english)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .accessibilityLabel(label)
            .accessibilityIdentifier("appLanguagePicker")
        }
    }
}

private extension Color {
    func withOpacity(_ opacity: Double) -> Color { self.opacity(opacity) }
}
