import Foundation
import Combine
import AuthenticationServices
#if DEBUG
import notify
#endif

struct AppleSignInAttempt: Sendable {
    let challenge: AppleLoginChallenge
    let generation: UUID
    let sessionGeneration: UUID
}

enum AccountAccessState: Equatable {
    case restoring, recoveryRequired, signedOut, authenticated
}

@MainActor final class AccountStore: ObservableObject {
    @Published private(set) var accessState: AccountAccessState = .restoring
    @Published private(set) var canRetrySession = false
    @Published private(set) var deletionCleanupRequired = false
    @Published private(set) var deletionResetID: UUID?
    var canAccessMain: Bool { accessState == .authenticated && user != nil && !deletionCleanupRequired }
    @Published private(set) var user: AccountUser?
    @Published private(set) var wallet: AccountWallet?
    @Published private(set) var usage: AccountUsageSummary?
    @Published private(set) var isBusy = false
    @Published private(set) var isLoading = false
    @Published var message: String?
    private let api: AccountAPI
    private let sessions: AccountSessionManager
    private let localDataVault: LocalVault
    private let configuredLocalDataErasure: @MainActor () async throws -> Void
    private var pendingLocalDataErasure: (@MainActor () async throws -> Void)?
    private var generation = UUID()
    private var restored = false
    private var restoring = false
    #if DEBUG
    private var debugUIFixture = false
    private var fixtureInviter: String?
    private var fixtureRewardAmount: Int?
    private var fixtureReceiptAmount = 500_000
    private var fixtureReceiptFirstPageRequests = 0

    private func pauseForReceiptInspection(_ request: Int) async throws {
        let name = "com.lihao.BlindOracle.uitest.receipt-refresh.\(request)"
        var token: Int32 = 0
        guard notify_register_check(name + ".resume", &token) == 0 else { throw AccountAPIError.unavailable }
        defer { notify_cancel(token) }
        var released: Int32 = 0
        // The first check clears the registration's initial notification.
        notify_check(token, &released)
        notify_post(name + ".pending")
        let deadline = ContinuousClock.now + .seconds(90)
        while ContinuousClock.now < deadline {
            guard notify_check(token, &released) == 0 else { throw AccountAPIError.unavailable }
            if released != 0 { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw AccountAPIError.unavailable
    }
    #endif
    init(api: AccountAPI = AccountAPI(), sessions: AccountSessionManager = .shared,
         localDataVault: LocalVault = .shared, localDataErasure: (@MainActor () async throws -> Void)? = nil) {
        self.api = api; self.sessions = sessions
        self.localDataVault = localDataVault
        self.configuredLocalDataErasure = localDataErasure ?? { try localDataVault.eraseDataForDeletedAccount() }
        if localDataVault.requiresAccountDeletionCleanup {
            deletionCleanupRequired = true; accessState = .recoveryRequired
            message = Self.deletionCleanupNotice
        }
    }
    static func makeAppStore(localDataVault: LocalVault = .shared,
                             localDataErasure: (@MainActor () async throws -> Void)? = nil) -> AccountStore {
        let store = AccountStore(localDataVault: localDataVault, localDataErasure: localDataErasure)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-local") {
            store.debugUIFixture = true; store.restored = true
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-referral-legacy") {
                store.fixtureReceiptAmount = 300_000
            } else {
                store.fixtureRewardAmount = store.fixtureReceiptAmount
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-referral-replay") {
                    store.fixtureReceiptAmount = 450_000
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-auth-signed-out") {
                store.accessState = .signedOut
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-auth-proof-restricted") {
                    store.message = AccountAPIError.server(status: 403, code: "sandbox_proof_already_bound").localizedDescription
                } else if ProcessInfo.processInfo.arguments.contains("--ui-testing-auth-proof-invalid") {
                    store.message = AccountAPIError.server(status: 403, code: "sandbox_app_transaction_invalid").localizedDescription
                } else if ProcessInfo.processInfo.arguments.contains("--ui-testing-auth-service-unavailable") {
                    store.message = AccountAPIError.server(status: 503, code: "apple_exchange_unavailable").localizedDescription
                }
            } else {
                store.user = AccountUser(id: "ui-fixture-account", displayName: "测试账号", email: "tester@example.com", createdAt: "2026-11-06T00:00:00Z")
                store.wallet = AccountWallet(paidCredits: 1200, bonusCredits: 300, reservedCredits: 100, availableCredits: 1400, quota: AccountQuota(remainingPercent: 100, isUnlimited: false, canStart: true))
                store.usage = try? JSONDecoder().decode(AccountUsageSummary.self, from: Data(#"{"request_count":8,"input_tokens":1200,"output_tokens":400,"total_tokens":1600,"confirmed_cost_cny":"0.12","unknown_count":1}"#.utf8))
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-auth-restoring") {
                    store.accessState = .restoring
                    Task { [weak store] in
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        guard let store, store.accessState == .restoring else { return }
                        store.accessState = .authenticated
                    }
                } else if ProcessInfo.processInfo.arguments.contains("--ui-testing-auth-recovery") {
                    store.accessState = .recoveryRequired; store.canRetrySession = true
                    store.message = AccountAPIError.unavailable.localizedDescription
                } else { store.accessState = .authenticated }
            }
        }
        #endif
        return store
    }
    func restore(force: Bool = false) async {
        if deletionCleanupRequired || localDataVault.requiresAccountDeletionCleanup {
            deletionCleanupRequired = true
            await retryDeletionCleanup()
            return
        }
        #if DEBUG
        if debugUIFixture {
            if force, accessState == .recoveryRequired { accessState = .authenticated; canRetrySession = false; message = nil }
            return
        }
        #endif
        guard !restoring, !isBusy, !restored || force else { return }
        restoring = true; restored = true; accessState = .restoring; message = nil; canRetrySession = false
        defer { restoring = false }
        do { try await sessions.prepareRestoration() }
        catch {
            accessState = .recoveryRequired; canRetrySession = true; message = friendly(error)
            return
        }
        await sessionChanged()
        await verifyAppleCredentialState()
        let context = await sessions.context()
        guard let cached = context.session else { accessState = .signedOut; return }
        let expected = generation
        do {
            var token = try await sessions.accessToken(expectedGeneration: context.generation)
            let verified: AccountUser
            do { verified = try await api.user(token: token) }
            catch AccountAPIError.unauthorized {
                token = try await sessions.refreshAfterRejection(of: token, expectedGeneration: context.generation)
                verified = try await api.user(token: token)
            }
            guard generation == expected, await sessions.sessionGeneration() == context.generation else { return }
            guard verified.id == cached.user.id else { throw AccountAPIError.invalidResponse }
            user = verified; accessState = .authenticated; message = nil
        } catch {
            guard generation == expected else { return }
            message = friendly(error)
            if (error as? AccountAPIError) == .unauthorized {
                accessState = .signedOut
                try? await sessions.invalidate(expectedGeneration: context.generation)
                user = nil; wallet = nil; usage = nil
            } else {
                canRetrySession = await sessions.snapshot() != nil
                accessState = canRetrySession ? .recoveryRequired : .signedOut
            }
        }
    }
    func chooseSignIn() async {
        guard !isBusy, !deletionCleanupRequired else { return }
        #if DEBUG
        if debugUIFixture {
            generation = UUID(); user = nil; wallet = nil; usage = nil
            accessState = .signedOut; canRetrySession = false; message = nil
            return
        }
        #endif
        generation = UUID(); let expected = generation
        isBusy = true; accessState = .restoring
        let context = await sessions.context()
        do { try await sessions.invalidate(expectedGeneration: context.generation) }
        catch AccountAPIError.staleSession { isBusy = false; await sessionChanged(); return }
        catch { message = friendly(error) }
        guard generation == expected else { return }
        user = nil; wallet = nil; usage = nil; isBusy = false
        accessState = .signedOut; canRetrySession = false
        if let previous = context.session {
            let api = self.api
            Task { try? await api.logout(accessToken: previous.accessToken, refreshToken: previous.refreshToken) }
        }
    }
    func sessionChanged() async {
        if deletionCleanupRequired || localDataVault.requiresAccountDeletionCleanup {
            deletionCleanupRequired = true; user = nil; wallet = nil; usage = nil
            accessState = .recoveryRequired; canRetrySession = false
            return
        }
        #if DEBUG
        if debugUIFixture { return }
        #endif
        let snapshot = await sessions.snapshot()
        if user?.id != snapshot?.user.id {
            // Our own in-flight login installs its session before publishing UI state.
            if !(isBusy && user == nil && snapshot != nil) { generation = UUID(); isBusy = false }
            wallet = nil; usage = nil; isLoading = false
            if snapshot == nil { isBusy = false }
            if snapshot != nil { accessState = .restoring }
        }
        user = snapshot?.user
        if snapshot == nil { accessState = .signedOut; canRetrySession = false }
    }
    func beginAppleSignIn(waitForConnectivity: (@MainActor () async -> Bool)? = nil) async throws -> AppleSignInAttempt {
        guard !deletionCleanupRequired, !localDataVault.requiresAccountDeletionCleanup else { throw AccountAPIError.storage }
        guard !isBusy else { throw AccountAPIError.staleSession }
        #if DEBUG
        if debugUIFixture, ProcessInfo.processInfo.arguments.contains("--ui-testing-auth-progress") {
            // Start only on the test's tap, regardless of simulator launch time.
            // Never request an Apple challenge or open the system sign-in sheet.
            isBusy = true; message = nil
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            isBusy = false; message = "登录暂未完成。\n请检查网络后重试。"
            throw AccountAPIError.unavailable
        }
        #endif
        generation = UUID(); let expected = generation
        isBusy = true; message = nil; user = nil; wallet = nil; usage = nil; accessState = .signedOut
        do {
            try Task.checkCancellation()
            let sessionGeneration = await sessions.sessionGeneration()
            try Task.checkCancellation()
            guard generation == expected else { throw AccountAPIError.staleSession }
            let challenge: AppleLoginChallenge
            do {
                challenge = try await api.challenge(reportConnectivityFailure: waitForConnectivity != nil)
            } catch is AppleSignInChallengeConnectivityError {
                try await validatePendingSignIn(generation: expected, sessionGeneration: sessionGeneration)
                let ready = await waitForConnectivity?() ?? false
                try await validatePendingSignIn(generation: expected, sessionGeneration: sessionGeneration)
                guard ready else { throw AccountAPIError.unavailable }
                // Create a fresh challenge once. The Apple code exchange is never replayed.
                challenge = try await api.challenge()
            }
            try await validatePendingSignIn(generation: expected, sessionGeneration: sessionGeneration)
            guard !challenge.nonce.isEmpty, !challenge.challengeID.isEmpty, challenge.expiresIn > 0 else { throw AccountAPIError.invalidResponse }
            return AppleSignInAttempt(challenge: challenge, generation: expected, sessionGeneration: sessionGeneration)
        } catch {
            if generation == expected {
                isBusy = false; message = error is CancellationError ? nil : friendly(error)
            }
            throw error
        }
    }
    private func validatePendingSignIn(generation expected: UUID, sessionGeneration: UUID) async throws {
        let currentSessionGeneration = await sessions.sessionGeneration()
        try Task.checkCancellation()
        guard generation == expected, currentSessionGeneration == sessionGeneration else { throw AccountAPIError.staleSession }
    }
    func isCurrentAppleSignIn(_ attempt: AppleSignInAttempt) -> Bool {
        isBusy && generation == attempt.generation
    }
    func completeAppleSignIn(attempt: AppleSignInAttempt, identityToken: String, authorizationCode: String,
                             fullName: String?, appleUserID: String) async {
        guard generation == attempt.generation else { return }
        do {
            let response = try await api.signIn(challengeID: attempt.challenge.challengeID,
                identityToken: identityToken, authorizationCode: authorizationCode, fullName: fullName)
            guard generation == attempt.generation else { return }
            let session = try AccountSession(response: response, appleUserID: appleUserID)
            try await sessions.install(session, expectedGeneration: attempt.sessionGeneration)
            guard generation == attempt.generation else { return }
            user = session.user; isBusy = false; message = nil
            accessState = .authenticated; canRetrySession = false
            await refreshOverview()
        } catch {
            guard generation == attempt.generation else { return }
            isBusy = false; message = friendly(error)
        }
    }
    func cancelAppleSignIn(attempt: AppleSignInAttempt?, message: String? = nil) {
        guard attempt == nil || attempt?.generation == generation else { return }
        if isBusy { generation = UUID() }
        isBusy = false; self.message = message
    }
    func refreshOverview() async {
        #if DEBUG
        if debugUIFixture { return }
        #endif
        guard user != nil, !isLoading, !isBusy else { return }
        let expected = generation
        isLoading = true; message = nil
        defer { if generation == expected { isLoading = false } }
        let context = await sessions.context()
        do {
            guard context.session?.user.id == user?.id else { throw AccountAPIError.staleSession }
            var token = try await sessions.accessToken(expectedGeneration: context.generation)
            let result: (AccountUser, AccountWallet, AccountUsageSummary)
            do { result = try await overview(token: token) }
            catch AccountAPIError.unauthorized {
                token = try await sessions.refreshAfterRejection(of: token, expectedGeneration: context.generation)
                result = try await overview(token: token)
            }
            guard generation == expected, user?.id == result.0.id else { return }
            user = result.0; wallet = result.1; usage = result.2
        } catch {
            guard generation == expected else { return }
            message = friendly(error)
            if (error as? AccountAPIError) == .unauthorized {
                accessState = .signedOut; user = nil; wallet = nil; usage = nil; canRetrySession = false
                try? await sessions.invalidate(expectedGeneration: context.generation)
                await sessionChanged()
            } else if await sessions.snapshot() == nil {
                accessState = .signedOut; user = nil; wallet = nil; usage = nil; canRetrySession = false
            }
        }
    }
    private func overview(token: String) async throws -> (AccountUser, AccountWallet, AccountUsageSummary) {
        async let person = api.user(token: token)
        async let balance = api.wallet(token: token)
        async let consumption = api.usage(token: token)
        return try await (person, balance, consumption)
    }
    func syncGiftPushInstallation(_ registration: GiftPushRegistration, accountID: UUID) async throws {
        let expected = generation
        let context = await sessions.context()
        guard generation == expected, canAccessMain, let cached = context.session,
              UUID(uuidString: cached.user.id) == accountID else { throw AccountAPIError.staleSession }
        var token = try await sessions.accessToken(expectedGeneration: context.generation)
        guard generation == expected, canAccessMain else { throw AccountAPIError.staleSession }
        do { try await api.syncGiftPushInstallation(registration, token: token) }
        catch AccountAPIError.unauthorized {
            token = try await sessions.refreshAfterRejection(of: token, expectedGeneration: context.generation)
            guard generation == expected, canAccessMain else { throw AccountAPIError.staleSession }
            try await api.syncGiftPushInstallation(registration, token: token)
        }
    }
    func refreshAfterCredit(for accountID: String) async {
        // An overview that began before the grant can still return the old balance.
        if isLoading {
            for await loading in $isLoading.values where !loading { break }
        }
        guard !Task.isCancelled, user?.id == accountID else { return }
        await refreshOverview()
    }

    // Bind both attempts and the returned data to the account that opened the sheet.
    private func requestForAccount<T: Sendable>(_ accountID: String,
            operation: (AccountAPI, String) async throws -> T) async throws -> T {
        let expected = generation
        let context = await sessions.context()
        func checkAccount() throws {
            try Task.checkCancellation()
            guard canAccessMain, generation == expected, user?.id == accountID,
                  context.session?.user.id == accountID else { throw AccountAPIError.staleSession }
        }
        try checkAccount()
        var token = try await sessions.accessToken(expectedGeneration: context.generation)
        try checkAccount()
        let result: T
        do { result = try await operation(api, token) }
        catch AccountAPIError.unauthorized {
            token = try await sessions.refreshAfterRejection(of: token, expectedGeneration: context.generation)
            try checkAccount()
            result = try await operation(api, token)
        }
        try checkAccount()
        guard await sessions.sessionGeneration() == context.generation else { throw AccountAPIError.staleSession }
        return result
    }
    func homeQuestions() async throws -> [HomeQuestion] {
        #if DEBUG
        if debugUIFixture {
            if let json = ProcessInfo.processInfo.environment["UITEST_HOME_QUESTIONS"],
               let bank = try? JSONDecoder().decode(HomeQuestionCatalog.self, from: Data(json.utf8)) { return bank.questions }
            return HomeQuestion.bundled
        }
        #endif
        return try await api.homeQuestions()
    }

    func referral(for accountID: String) async throws -> AccountReferral {
        #if DEBUG
        if debugUIFixture && accountID == user?.id {
            return AccountReferral(code: "MY6R8H", inviterHint: fixtureInviter, rewardAmount: fixtureRewardAmount, creditedAmount: nil)
        }
        #endif
        return try await requestForAccount(accountID) { api, token in try await api.referral(token: token) }
    }
    func redeemReferral(_ code: String, for accountID: String, expectedRewardAmount: Int? = nil) async throws -> AccountReferral {
        #if DEBUG
        if debugUIFixture && accountID == user?.id {
            guard code == "RY7K2M" else {
                throw AccountAPIError.server(status: 400, code: code == "MY6R8H" ? "self_referral" : "invalid_code")
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-referral-changed") {
                fixtureRewardAmount = 650_000
                fixtureReceiptAmount = 650_000
            }
            if fixtureInviter == nil, let expectedRewardAmount, expectedRewardAmount != fixtureRewardAmount {
                throw AccountAPIError.server(status: 409, code: "reward_amount_changed")
            }
            fixtureInviter = String(code.suffix(4))
            return AccountReferral(code: "MY6R8H", inviterHint: fixtureInviter, rewardAmount: fixtureRewardAmount,
                                   creditedAmount: fixtureRewardAmount == nil ? nil : fixtureReceiptAmount)
        }
        #endif
        return try await requestForAccount(accountID) { api, token in
            try await api.redeemReferral(code, token: token, expectedRewardAmount: expectedRewardAmount)
        }
    }
    func receipts(page: Int, for accountID: String) async throws -> TokenReceiptPage {
        #if DEBUG
        if debugUIFixture && accountID == user?.id {
            let refreshFixture = ProcessInfo.processInfo.arguments.contains("--ui-testing-token-history-refresh")
            if refreshFixture || ProcessInfo.processInfo.arguments.contains("--ui-testing-token-history-layout") {
                let samples: [(date: String, source: String, peer: String?, amount: Int)] = [
                    ("2026-12-01T13:20:00Z", "referrer", "W8MW", 1_250_000),
                    ("2026-12-01T12:05:00Z", "purchase", nil, 800_000),
                    ("2026-11-29T14:20:00Z", "operations", nil, 240_000),
                    ("2026-11-26T12:00:00Z", "referrer", "R6YK", 500_000),
                    ("2026-11-23T09:15:00Z", "purchase", nil, 1_000_000),
                    ("2026-11-20T15:32:00Z", "referee", "7K2M", 450_000),
                    ("2026-11-16T04:10:00Z", "referrer", "AL89", 500_000),
                    ("2026-11-14T07:20:00Z", "operations", nil, 150_000),
                    ("2026-11-11T14:05:00Z", "purchase", nil, 800_000),
                    ("2026-11-09T08:10:00Z", "referrer", "SR47", 500_000),
                    ("2026-11-06T11:25:00Z", "purchase", nil, 1_000_000),
                    ("2026-11-02T12:00:00Z", "welcome", nil, 300_000)
                ]
                let total = refreshFixture ? 4 : samples.count
                let pageSize = refreshFixture ? 3 : 7
                let first = (page - 1) * pageSize
                guard (0..<total).contains(first) else { return TokenReceiptPage(next: nil, results: []) }
                let last = min(first + pageSize, total)
                var entries = (first..<last).map { index in
                    let sample = samples[index]
                    let id = String(format: "00000000-0000-0000-0000-%012d", index + 101)
                    return TokenReceipt(id: UUID(uuidString: id)!, source: sample.source, peerHint: sample.peer,
                                        amount: sample.amount, createdAt: sample.date)
                }
                if refreshFixture && page == 1 {
                    fixtureReceiptFirstPageRequests += 1
                    let request = fixtureReceiptFirstPageRequests
                    if request == 2 || request == 4 { try await pauseForReceiptInspection(request) }
                    if request == 2 { throw AccountAPIError.unavailable }
                    if request >= 3 {
                        entries.insert(TokenReceipt(id: UUID(uuidString: "00000000-0000-0000-0000-000000000201")!,
                                                    source: "operations", peerHint: nil, amount: 210_000,
                                                    createdAt: "2026-12-02T12:00:00Z"), at: 0)
                    }
                    if request >= 4 {
                        entries.insert(TokenReceipt(id: UUID(uuidString: "00000000-0000-0000-0000-000000000202")!,
                                                    source: "purchase", peerHint: nil, amount: 920_000,
                                                    createdAt: "2026-12-03T12:00:00Z"), at: 0)
                    }
                }
                return TokenReceiptPage(next: last < total ? "wallet/receipts/?page=2" : nil, results: entries)
            }
            var entries = [TokenReceipt(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                                        source: "welcome", peerHint: nil, amount: 300_000, createdAt: "2026-10-18T10:21:00Z")]
            if let fixtureInviter {
                entries.insert(TokenReceipt(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                                            source: "referee", peerHint: fixtureInviter, amount: fixtureReceiptAmount,
                                            createdAt: "2026-11-29T15:20:00Z"), at: 0)
            }
            return TokenReceiptPage(next: nil, results: entries)
        }
        #endif
        return try await requestForAccount(accountID) { api, token in try await api.receipts(page: page, token: token) }
    }
    func logout() async {
        guard !deletionCleanupRequired else { return }
        #if DEBUG
        if debugUIFixture {
            generation = UUID(); user = nil; wallet = nil; usage = nil
            accessState = .signedOut; canRetrySession = false; message = nil; return
        }
        #endif
        guard !isBusy else { return }
        let started = generation
        isBusy = true; accessState = .restoring
        let context = await sessions.context()
        let initial = context.session
        var previous = initial
        var canRevoke = true
        if initial != nil {
            do { _ = try await sessions.accessToken(expectedGeneration: context.generation); previous = await sessions.snapshot() }
            catch { canRevoke = false }
        }
        guard generation == started else { return }
        var cleanupMessage: String?
        do { try await sessions.invalidate(expectedGeneration: context.generation) }
        catch AccountAPIError.staleSession { isBusy = false; await sessionChanged(); return }
        catch { cleanupMessage = friendly(error) }
        generation = UUID(); let expected = generation
        user = nil; wallet = nil; usage = nil; isBusy = false; isLoading = false; message = nil
        accessState = .signedOut; canRetrySession = false
        message = cleanupMessage
        if let previous, canRevoke {
            do { try await api.logout(accessToken: previous.accessToken, refreshToken: previous.refreshToken) }
            catch {
                if generation == expected, user == nil {
                    message = L10n.text("本机已退出；服务器会话暂未完成撤销，请联网后重新登录管理账号。", "Signed out on this device. The server session could not be revoked; reconnect and sign in to manage your account.")
                }
            }
        } else if initial != nil, !canRevoke {
            message = L10n.text("本机已退出；服务器会话暂未完成撤销，请联网后重新登录管理账号。", "Signed out on this device. The server session could not be revoked; reconnect and sign in to manage your account.")
        }
    }
    @discardableResult func deleteAccount(clearLocalData: (@MainActor () async throws -> Void)? = nil) async -> Bool {
        guard user != nil, !isBusy, !deletionCleanupRequired else { return false }
        let expected = generation
        isBusy = true; message = nil
        defer { if generation == expected { isBusy = false } }
        #if DEBUG
        if debugUIFixture {
            // Only the synthetic UI-testing account uses this path. Never send
            // a real deletion or touch the normal app's session credentials.
            generation = UUID(); user = nil; wallet = nil; usage = nil
            deletionResetID = UUID()
            deletionCleanupRequired = true; canRetrySession = false; accessState = .recoveryRequired
            pendingLocalDataErasure = clearLocalData ?? configuredLocalDataErasure
            return await completeDeletionCleanup()
        }
        #endif
        let context = await sessions.context()
        do {
            guard context.session?.user.id == user?.id else { throw AccountAPIError.staleSession }
            var token = try await sessions.accessToken(expectedGeneration: context.generation)
            do { try await api.deleteUser(token: token) }
            catch AccountAPIError.unauthorized {
                token = try await sessions.refreshAfterRejection(of: token, expectedGeneration: context.generation)
                try await api.deleteUser(token: token)
            }
            // The first synchronous work after DELETE succeeds is a durable
            // lock. A termination during Keychain/session invalidation must
            // not leave readable profiles for a later registration.
            deletionCleanupRequired = true
            pendingLocalDataErasure = clearLocalData ?? configuredLocalDataErasure
            generation = UUID(); user = nil; wallet = nil; usage = nil; isLoading = false
            deletionResetID = UUID(); accessState = .recoveryRequired; canRetrySession = false
            do { try localDataVault.markAccountDeletionPending() }
            catch { /* The defaults lock survives even when the protected marker cannot be written. */ }
            guard await sessions.sessionGeneration() == context.generation else {
                isBusy = false; message = Self.deletionCleanupNotice
                return false
            }
            var cleanupMessage: String?
            do { try await sessions.invalidate(expectedGeneration: context.generation) }
            catch AccountAPIError.staleSession {
                isBusy = false; message = Self.deletionCleanupNotice
                return false
            }
            catch { cleanupMessage = friendly(error) }
            let finished = await completeDeletionCleanup()
            if finished, let cleanupMessage { message! += "\n" + cleanupMessage }
            return finished
        } catch {
            guard generation == expected else { return false }
            if (error as? AccountAPIError) == .unauthorized {
                accessState = .signedOut; user = nil; wallet = nil; usage = nil; canRetrySession = false
                try? await sessions.invalidate(expectedGeneration: context.generation)
                await sessionChanged()
                message = AccountAPIError.unauthorized.localizedDescription
            } else if (error as? AccountAPIError)?.status == 503 {
                message = L10n.text("账号删除服务暂不可用，账号尚未删除。请稍后重试或通过隐私政策中的方式联系我们。", "Account deletion is temporarily unavailable. Your account has not been deleted. Try later or contact us using the Privacy Policy.")
            } else { message = friendly(error) }
            return false
        }
    }
    private static var deletionCleanupNotice: String {
        L10n.text("账号已永久注销，本机资料尚未完成清理。请解锁设备后重试清理，完成前无法重新登录。", "Your account was permanently deleted, but local cleanup is incomplete. Unlock your device and retry cleanup before signing in again.")
    }
    func retryDeletionCleanup() async {
        guard deletionCleanupRequired, !isBusy else { return }
        isBusy = true
        _ = await completeDeletionCleanup()
    }
    private func completeDeletionCleanup() async -> Bool {
        defer { isBusy = false }
        do {
            try localDataVault.markAccountDeletionPending()
            try await (pendingLocalDataErasure ?? configuredLocalDataErasure)()
            // The default path also performs a real erasure. A custom handler
            // cannot accidentally leave the durable lock and old files behind.
            if localDataVault.requiresAccountDeletionCleanup { try localDataVault.eraseDataForDeletedAccount() }
            pendingLocalDataErasure = nil; deletionCleanupRequired = false
            accessState = .signedOut; canRetrySession = false
            message = L10n.text("账号已永久注销，本机资料已清除。已购买的额度无法恢复。", "Your account was permanently deleted and local records were cleared. Purchased allowance cannot be restored.")
            return true
        } catch {
            deletionCleanupRequired = true; accessState = .recoveryRequired; canRetrySession = false
            message = Self.deletionCleanupNotice
            return false
        }
    }
    func credentialRevoked(expectedSessionGeneration: UUID? = nil) async {
        let context = await sessions.context()
        guard expectedSessionGeneration == nil || expectedSessionGeneration == context.generation else { return }
        guard let session = context.session, session.appleUserID != nil else { return }
        generation = UUID(); let expected = generation
        user = nil; wallet = nil; usage = nil; isBusy = false; isLoading = false
        accessState = .signedOut; canRetrySession = false
        do {
            try await sessions.invalidate(expectedGeneration: context.generation)
            guard generation == expected else { return }
            message = L10n.text("Apple 登录授权已撤销，请重新登录。", "Apple sign-in authorization was revoked. Please sign in again.")
        } catch { if generation == expected { message = friendly(error) } }
    }
    func verifyAppleCredentialState() async {
        #if DEBUG
        if debugUIFixture { return }
        #endif
        let context = await sessions.context()
        guard let current = context.session, let appleID = current.appleUserID else { return }
        let expected = generation
        let state: ASAuthorizationAppleIDProvider.CredentialState? = await withCheckedContinuation { continuation in
            ASAuthorizationAppleIDProvider().getCredentialState(forUserID: appleID) { state, error in
                continuation.resume(returning: error == nil ? state : nil)
            }
        }
        guard generation == expected else { return }
        if state == .revoked || state == .notFound { await credentialRevoked(expectedSessionGeneration: context.generation) }
    }
    private func friendly(_ error: Error) -> String {
        (error as? AccountAPIError)?.localizedDescription ?? AccountAPIError.unavailable.localizedDescription
    }
}
