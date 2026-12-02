import XCTest
import Combine
@testable import BlindOracle

final class AccountServiceTests: XCTestCase {
    private func api() -> AccountAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuthURLProtocol.self]
        return AccountAPI(configuration: configuration)
    }
    override func tearDown() { AuthURLProtocol.handler = nil; super.tearDown() }
    private func assertAppVersionHeaders(_ request: URLRequest, file: StaticString = #filePath, line: UInt = #line) throws {
        let version = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, file: file, line: line)
        let build = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, file: file, line: line)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-App-Version"), version, file: file, line: line)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-App-Build"), build, file: file, line: line)
    }
    func testHomeQuestionCatalogLoadsWithoutAnAccountInEachEnvironment() async throws {
        for environment in [ServiceEnvironment.sandbox, .production] {
            AuthURLProtocol.handler = { request in
                XCTAssertEqual(request.url, environment.baseURL.appendingPathComponent("home/questions/"))
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return .init(body: #"{"questions":[{"id":"53a376b3-faaa-5108-b9c4-106b20b15c01","zh_hans":"最近的工作，该进还是该守？","en":"Is it time to make a move at work, or should I stay put?"}]}"#)
            }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [AuthURLProtocol.self]
            let context = AppServiceContext(environment: environment, appTransactionJWS: nil, source: .production)
            let rows = try await AccountAPI(configuration: configuration, context: context).homeQuestions()
            XCTAssertEqual(rows, [HomeQuestion.bundled[0]])
        }
    }
    func testGiftPushInstallationSendsExplicitNullToDisableDelivery() async throws {
        let installation = try XCTUnwrap(UUID(uuidString: "AA896DD9-E7D6-4CA5-A070-510093C28F6A"))
        AuthURLProtocol.handler = { request in
            XCTAssertTrue(request.url?.absoluteString.hasSuffix("/xiazi-api/v1/push/installation/") == true)
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-access")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: AuthURLProtocol.body(request)) as? [String: Any])
            XCTAssertEqual(body["installation_id"] as? String, installation.uuidString.lowercased())
            XCTAssertTrue(body["device_token"] is NSNull)
            XCTAssertEqual(body["apns_environment"] as? String, "production")
            XCTAssertEqual(body["language"] as? String, "en")
            return .init(status: 204, body: "")
        }
        let context = AppServiceContext(environment: .production, appTransactionJWS: nil, source: .debugFixture)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuthURLProtocol.self]
        let api = AccountAPI(configuration: configuration, context: context)
        let registration = GiftPushRegistration(installationID: installation, deviceToken: nil,
                                                 apnsEnvironment: "production", language: .english)
        try await api.syncGiftPushInstallation(registration, token: "fixture-access")
    }
    func testReferralContractsAndPositiveReceiptPage() async throws {
        let client = api()
        let receiptID = UUID()
        AuthURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-access")
            if url.path.hasSuffix("/referrals/me") || url.path.hasSuffix("/referrals/me/") {
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Referral-Reward-Version"), "1")
                return .init(body: #"{"code":"MY6R8H","inviter_hint":null,"reward_amount":450000}"#)
            }
            if url.path.contains("/referrals/redeem") {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Referral-Reward-Version"), "1")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: AuthURLProtocol.body(request)) as? [String: Any])
                XCTAssertEqual(body["code"] as? String, "RY7K2M")
                XCTAssertEqual(body["expected_reward_amount"] as? Int, 450_000)
                return .init(body: #"{"code":"MY6R8H","inviter_hint":"7K2M","reward_amount":500000,"credited_amount":450000}"#)
            }
            XCTAssertTrue(url.path.contains("/wallet/receipts"))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Referral-Reward-Version"))
            XCTAssertEqual(url.query, "page=2")
            return .init(body: #"{"count":31,"next":null,"previous":"ignored","results":[{"id":"\#(receiptID)","source":"referee","peer_hint":"7K2M","amount":450000,"created_at":"2026-11-29T12:45:55.123456+08:00"}]}"#)
        }
        let before = try await client.referral(token: "fixture-access")
        XCTAssertNil(before.inviterHint)
        XCTAssertEqual(before.rewardAmount, 450_000)
        XCTAssertNil(before.creditedAmount)
        let after = try await client.redeemReferral("RY7K2M", token: "fixture-access", expectedRewardAmount: before.rewardAmount)
        XCTAssertEqual(after, AccountReferral(code: "MY6R8H", inviterHint: "7K2M", rewardAmount: 500_000, creditedAmount: 450_000))
        let page = try await client.receipts(page: 2, token: "fixture-access")
        let row = try XCTUnwrap(page.results.first)
        XCTAssertNil(page.next)
        XCTAssertEqual(row.id, receiptID)
        XCTAssertEqual(row.amount, after.creditedAmount)
        XCTAssertNotNil(row.date)
        XCTAssertEqual(AppLanguage.$override.withValue(.simplifiedChinese) { row.title }, "接受好友 7K2M 邀请")
    }

    func testLegacyReferralResponsesLeaveBothAmountsUnknown() async throws {
        let client = api()
        AuthURLProtocol.handler = { request in
            if request.httpMethod == "POST" {
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: AuthURLProtocol.body(request)) as? [String: String])
                XCTAssertEqual(payload, ["code": "RY7K2M"])
                return .init(body: #"{"code":"MY6R8H","inviter_hint":"7K2M"}"#)
            }
            return .init(body: #"{"code":"MY6R8H","inviter_hint":null}"#)
        }
        let offer = try await client.referral(token: "fixture-access")
        XCTAssertNil(offer.rewardAmount)
        let result = try await client.redeemReferral("RY7K2M", token: "fixture-access", expectedRewardAmount: offer.rewardAmount)
        XCTAssertEqual(result.inviterHint, "7K2M")
        XCTAssertNil(result.rewardAmount)
        XCTAssertNil(result.creditedAmount)
    }

    func testChangedReferralRewardRequiresConfirmation() async throws {
        let client = api()
        AuthURLProtocol.handler = { _ in .init(status: 409, body: #"{"error":{"code":"reward_amount_changed"}}"#) }
        do {
            _ = try await client.redeemReferral("RY7K2M", token: "fixture-access", expectedRewardAmount: 450_000)
            XCTFail("A changed reward must be reviewed before claiming")
        } catch let error as AccountAPIError {
            XCTAssertEqual(error, .server(status: 409, code: "reward_amount_changed"))
            XCTAssertEqual(AppLanguage.$override.withValue(.simplifiedChinese) { error.errorDescription },
                           "赠额已调整，请确认新额度后再领取。")
        }
    }

    @MainActor func testUnsupportedReferralsLeaveExistingSessionAndWalletUsable() async throws {
        let client = api()
        var saved = try session()
        saved.appleUserID = nil
        let sessions = AccountSessionManager(api: client, vault: MemoryAccountVault(saved))
        let store = try accountStore(api: client, sessions: sessions)
        let person = String(decoding: try JSONEncoder().encode(saved.user), as: UTF8.self)
        AuthURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path.contains("/referrals/") { return .init(status: 404, body: "") }
            if path.contains("/wallet") { return .init(body: #"{"available_credits":210}"#) }
            if path.contains("/usage/summary") { return .init(body: #"{"request_count":0,"input_tokens":0,"output_tokens":0,"total_tokens":0,"unknown_count":0,"confirmed_cost_cny":"0"}"#) }
            return .init(body: person)
        }
        await store.restore()
        do {
            _ = try await store.referral(for: saved.user.id)
            XCTFail("An older deployment has no referral endpoint")
        } catch let error as AccountAPIError { XCTAssertEqual(error.status, 404) }
        await store.refreshOverview()
        XCTAssertTrue(store.canAccessMain)
        XCTAssertEqual(store.wallet?.availableCredits, 210)
        do {
            _ = try await store.redeemReferral("RY7K2M", for: "other-account")
            XCTFail("A stale sheet must not claim for a different account")
        } catch let error as AccountAPIError { XCTAssertEqual(error, .staleSession) }
    }
    @MainActor func testCreditRefreshWaitsForPreGrantOverview() async throws {
        let client = api()
        var saved = try session()
        saved.appleUserID = nil
        let sessions = AccountSessionManager(api: client, vault: MemoryAccountVault(saved))
        let store = try accountStore(api: client, sessions: sessions)
        let person = String(decoding: try JSONEncoder().encode(saved.user), as: UTF8.self)
        let firstWalletRead = expectation(description: "Pre-grant read has started")
        let lock = NSLock()
        var walletReads = 0
        AuthURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path.contains("/wallet") {
                let first = lock.withLock { walletReads += 1; return walletReads == 1 }
                if first {
                    firstWalletRead.fulfill()
                    return .init(body: #"{"available_credits":0}"#, delay: 0.25)
                }
                return .init(body: #"{"available_credits":300000}"#)
            }
            if path.contains("/usage/summary") { return .init(body: #"{"request_count":0,"input_tokens":0,"output_tokens":0,"total_tokens":0,"unknown_count":0,"confirmed_cost_cny":"0"}"#) }
            return .init(body: person)
        }
        await store.restore()
        let pending = Task { await store.refreshOverview() }
        await fulfillment(of: [firstWalletRead], timeout: 3)
        await store.refreshAfterCredit(for: saved.user.id)
        await pending.value
        XCTAssertEqual(store.wallet?.availableCredits, 300_000)
    }
    private func session(expired: Bool = false, id: String = "fixture-user") throws -> AccountSession {
        let response = AccountTokenResponse(accessToken: "fixture-access", refreshToken: "fixture-refresh", expiresIn: expired ? 1 : 3600,
            user: AccountUser(id: id, displayName: "测试账号", email: nil, createdAt: "2026-11-06T00:00:00Z"))
        return try AccountSession(response: response, appleUserID: "fixture-apple-user", now: expired ? .distantPast : Date())
    }
    private func temporaryLocalVault() throws -> LocalVault {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("account-delete-test-" + UUID().uuidString)
        let vault = LocalVault(directory: directory)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: directory.appendingPathExtension("account-deletion-pending"))
            UserDefaults.standard.removeObject(forKey: "oracle.pendingAccountDeletion." + directory.lastPathComponent)
        }
        return vault
    }
    @MainActor private func accountStore(api: AccountAPI, sessions: AccountSessionManager) throws -> AccountStore {
        AccountStore(api: api, sessions: sessions, localDataVault: try temporaryLocalVault())
    }
    private var rotatedResponse: String {
        #"{"access_token":"fixture-rotated-access","refresh_token":"fixture-rotated-refresh","expires_in":3600,"user":{"id":"fixture-user","display_name":"测试账号","email":null,"created_at":"2026-11-06T00:00:00Z"}}"#
    }
    @MainActor func testLaunchWithoutSessionNeverUnlocksTheMainInterface() async throws {
        let noNetwork = expectation(description: "No authentication request without a saved session"); noNetwork.isInverted = true
        AuthURLProtocol.handler = { _ in noNetwork.fulfill(); return .init(body: "{}") }
        let client = api(); let store = try accountStore(api: client, sessions: AccountSessionManager(api: client, vault: MemoryAccountVault(nil)))
        XCTAssertEqual(store.accessState, .restoring); XCTAssertFalse(store.canAccessMain)
        await store.restore()
        XCTAssertEqual(store.accessState, .signedOut); XCTAssertFalse(store.canAccessMain)
        await fulfillment(of: [noNetwork], timeout: 0.1)
    }
    @MainActor func testStoredUserDoesNotUnlockMainUntilServerVerificationCompletes() async throws {
        let requested = expectation(description: "Server session validation started")
        var saved = try session(); saved.appleUserID = nil
        let body = String(decoding: try JSONEncoder().encode(saved.user), as: UTF8.self)
        AuthURLProtocol.handler = { request in
            XCTAssertEqual(request.url, AccountAPI.baseURL.appendingPathComponent("me/"))
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-access")
            try self.assertAppVersionHeaders(request)
            requested.fulfill()
            return .init(body: body, delay: 0.15)
        }
        let client = api(); let store = try accountStore(api: client, sessions: AccountSessionManager(api: client, vault: MemoryAccountVault(saved)))
        var observed: [AccountAccessState] = []
        let observation = store.$accessState.sink { observed.append($0) }
        defer { observation.cancel() }
        let restore = Task { await store.restore() }
        await fulfillment(of: [requested], timeout: 2)
        XCTAssertNotNil(store.user); XCTAssertEqual(store.accessState, .restoring); XCTAssertFalse(store.canAccessMain)
        await restore.value
        XCTAssertEqual(store.accessState, .authenticated); XCTAssertTrue(store.canAccessMain)
        XCTAssertFalse(observed.contains(.signedOut), "A returning user must never mount the login screen while restoring")
    }
    @MainActor func testTemporaryRestoreFailureKeepsSessionAndOffersRetry() async throws {
        var saved = try session(); saved.appleUserID = nil
        let vault = MemoryAccountVault(saved); let client = api()
        let store = try accountStore(api: client, sessions: AccountSessionManager(api: client, vault: vault))
        var observed: [AccountAccessState] = []
        let observation = store.$accessState.sink { observed.append($0) }
        defer { observation.cancel() }
        AuthURLProtocol.handler = { _ in .init(status: 503, body: "{}") }
        await store.restore()
        XCTAssertFalse(store.canAccessMain); XCTAssertTrue(store.canRetrySession); XCTAssertNotNil(try vault.load())
        XCTAssertEqual(store.accessState, .recoveryRequired)
        let body = String(decoding: try JSONEncoder().encode(saved.user), as: UTF8.self)
        AuthURLProtocol.handler = { _ in .init(body: body) }
        await store.restore(force: true)
        XCTAssertTrue(store.canAccessMain); XCTAssertFalse(store.canRetrySession)
        XCTAssertFalse(observed.contains(.signedOut))
    }
    @MainActor func testExpiredReturningSessionRefreshesWithoutEverShowingSignIn() async throws {
        var saved = try session(expired: true); saved.appleUserID = nil
        let userBody = String(decoding: try JSONEncoder().encode(saved.user), as: UTF8.self)
        AuthURLProtocol.handler = { request in
            request.url?.absoluteString.hasSuffix("/auth/refresh/") == true ? .init(body: self.rotatedResponse, delay: 0.05) : .init(body: userBody)
        }
        let client = api(); let vault = MemoryAccountVault(saved)
        let store = try accountStore(api: client, sessions: AccountSessionManager(api: client, vault: vault))
        var observed: [AccountAccessState] = []
        let observation = store.$accessState.sink { observed.append($0) }; defer { observation.cancel() }
        await store.restore()
        XCTAssertTrue(store.canAccessMain); XCTAssertFalse(observed.contains(.signedOut))
        XCTAssertEqual(try vault.load()?.refreshToken, "fixture-rotated-refresh")
    }
    @MainActor func testOfflineRestorationPreservesCredentialsAndUsesRecoveryScreen() async throws {
        var saved = try session(); saved.appleUserID = nil
        let vault = MemoryAccountVault(saved); let client = api()
        let store = try accountStore(api: client, sessions: AccountSessionManager(api: client, vault: vault))
        AuthURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        await store.restore()
        XCTAssertEqual(store.accessState, .recoveryRequired); XCTAssertTrue(store.canRetrySession)
        XCTAssertFalse(store.canAccessMain); XCTAssertEqual(try vault.load(), saved)
    }
    @MainActor func testLockedKeychainShowsRecoveryAndRetriesReadWithoutShowingSignIn() async throws {
        var saved = try session(); saved.appleUserID = nil
        let vault = MemoryAccountVault(saved); vault.shouldFailLoad = true
        let client = api(); let manager = AccountSessionManager(api: client, vault: vault)
        let store = try accountStore(api: client, sessions: manager)
        var observed: [AccountAccessState] = []
        let observation = store.$accessState.sink { observed.append($0) }; defer { observation.cancel() }
        await store.restore()
        XCTAssertEqual(store.accessState, .recoveryRequired); XCTAssertTrue(store.canRetrySession)
        vault.shouldFailLoad = false
        let userBody = String(decoding: try JSONEncoder().encode(saved.user), as: UTF8.self)
        AuthURLProtocol.handler = { _ in .init(body: userBody) }
        await store.restore(force: true)
        XCTAssertTrue(store.canAccessMain); XCTAssertFalse(observed.contains(.signedOut))
    }
    @MainActor func testChoosingSignInExplicitlyDiscardsUnrecoverableSavedSession() async throws {
        var saved = try session(); saved.appleUserID = nil
        let client = api(); let manager = AccountSessionManager(api: client, vault: MemoryAccountVault(saved))
        let store = try accountStore(api: client, sessions: manager)
        AuthURLProtocol.handler = { _ in .init(status: 503, body: "{}") }
        await store.restore(); XCTAssertEqual(store.accessState, .recoveryRequired)
        let logout = expectation(description: "Old session revocation attempted without blocking sign-in")
        AuthURLProtocol.handler = { _ in logout.fulfill(); return .init(status: 204, body: "") }
        await store.chooseSignIn()
        XCTAssertEqual(store.accessState, .signedOut); XCTAssertFalse(store.canRetrySession)
        let snapshot = await manager.snapshot(); XCTAssertNil(snapshot)
        await fulfillment(of: [logout], timeout: 2)
    }
    @MainActor func testFinalUnauthorizedRestorationRequiresActualSignIn() async throws {
        var saved = try session(); saved.appleUserID = nil
        AuthURLProtocol.handler = { request in
            request.url?.absoluteString.hasSuffix("/auth/refresh/") == true ? .init(body: self.rotatedResponse) : .init(status: 401, body: "{}")
        }
        let client = api(); let manager = AccountSessionManager(api: client, vault: MemoryAccountVault(saved))
        let store = try accountStore(api: client, sessions: manager)
        await store.restore()
        XCTAssertEqual(store.accessState, .signedOut); XCTAssertFalse(store.canRetrySession); XCTAssertNil(store.user)
        let snapshot = await manager.snapshot(); XCTAssertNil(snapshot)
    }
    @MainActor func testWalletFailureDoesNotInvalidateVerifiedLogin() async throws {
        var saved = try session(); saved.appleUserID = nil
        let body = String(decoding: try JSONEncoder().encode(saved.user), as: UTF8.self)
        AuthURLProtocol.handler = { request in
            request.url?.absoluteString.hasSuffix("/me/") == true ? .init(body: body) : .init(status: 503, body: "{}")
        }
        let client = api(); let store = try accountStore(api: client, sessions: AccountSessionManager(api: client, vault: MemoryAccountVault(saved)))
        await store.restore(); XCTAssertTrue(store.canAccessMain)
        await store.refreshOverview()
        XCTAssertTrue(store.canAccessMain); XCTAssertNil(store.wallet); XCTAssertNotNil(store.message)
    }
    @MainActor func testRejectedRefreshLocksGateEvenIfKeychainDeletionFails() async throws {
        var saved = try session(expired: true); saved.appleUserID = nil
        let vault = MemoryAccountVault(saved); vault.shouldFailDelete = true
        AuthURLProtocol.handler = { _ in .init(status: 401, body: "{}") }
        let client = api(); let manager = AccountSessionManager(api: client, vault: vault)
        let store = try accountStore(api: client, sessions: manager)
        await store.restore()
        XCTAssertFalse(store.canAccessMain); XCTAssertEqual(store.accessState, .signedOut); XCTAssertFalse(store.canRetrySession)
        let snapshot = await manager.snapshot(); XCTAssertNil(snapshot)
    }
    @MainActor func testLogoutAndServerDeletionStayLockedWhenSecureStorageIsUnavailable() async throws {
        for deleteAccount in [false, true] {
            var saved = try session(); saved.appleUserID = nil
            let body = String(decoding: try JSONEncoder().encode(saved.user), as: UTF8.self)
            AuthURLProtocol.handler = { request in request.httpMethod == "GET" ? .init(body: body) : .init(status: 204, body: "") }
            let vault = MemoryAccountVault(saved); vault.shouldFailDelete = true
            let client = api(); let manager = AccountSessionManager(api: client, vault: vault)
            let store = try accountStore(api: client, sessions: manager)
            await store.restore(); XCTAssertTrue(store.canAccessMain)
            if deleteAccount { await store.deleteAccount() } else { await store.logout() }
            XCTAssertFalse(store.canAccessMain); XCTAssertEqual(store.accessState, .signedOut)
            let snapshot = await manager.snapshot(); XCTAssertNil(snapshot)
            await store.restore(force: true); XCTAssertFalse(store.canAccessMain)
        }
    }
    @MainActor func testAppleRevocationLocksGateEvenIfSecureStorageDeletionFails() async throws {
        var saved = try session(); saved.appleUserID = nil
        let body = String(decoding: try JSONEncoder().encode(saved.user), as: UTF8.self)
        AuthURLProtocol.handler = { _ in .init(body: body) }
        let vault = MemoryAccountVault(saved); vault.shouldFailDelete = true
        let client = api(); let manager = AccountSessionManager(api: client, vault: vault)
        let store = try accountStore(api: client, sessions: manager)
        await store.restore(); XCTAssertTrue(store.canAccessMain)
        saved.appleUserID = "fixture-apple-user"; try await manager.install(saved)
        await store.credentialRevoked()
        XCTAssertFalse(store.canAccessMain); XCTAssertEqual(store.accessState, .signedOut)
        let snapshot = await manager.snapshot(); XCTAssertNil(snapshot)
    }
    @MainActor func testFinalUnauthorizedAfterRefreshLocksBothGatewayAndDeletion() async throws {
        for gateway in [true, false] {
            var saved = try session(); saved.appleUserID = nil
            let body = String(decoding: try JSONEncoder().encode(saved.user), as: UTF8.self)
            AuthURLProtocol.handler = { request in
                if request.url?.absoluteString.hasSuffix("/auth/refresh/") == true { return .init(body: self.rotatedResponse) }
                if request.httpMethod == "DELETE" || request.url?.absoluteString.contains("/ai/chat/") == true { return .init(status: 401, body: "{}") }
                return .init(body: body)
            }
            let client = api(); let manager = AccountSessionManager(api: client, vault: MemoryAccountVault(saved))
            let store = try accountStore(api: client, sessions: manager)
            await store.restore(); XCTAssertTrue(store.canAccessMain)
            if gateway {
                let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [AuthURLProtocol.self]
                do { _ = try await DeepSeekClient(accountSessions: manager, manageQuota: false, sessionConfiguration: configuration).checkConnection(); XCTFail("Expected invalid session") }
                catch { }
                await store.sessionChanged()
            } else { await store.deleteAccount() }
            XCTAssertFalse(store.canAccessMain); XCTAssertEqual(store.accessState, .signedOut)
            let snapshot = await manager.snapshot(); XCTAssertNil(snapshot)
        }
    }
    func testChallengeUsesRawNonceOnlyForHashAndLoginUsesSnakeCaseContract() async throws {
        let login = expectation(description: "Apple credential exchange")
        AuthURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.host, "wellecho.cn")
            if request.url?.absoluteString.hasSuffix("/challenge/") == true {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(request.value(forHTTPHeaderField: "X-App-Version"))
                XCTAssertNil(request.value(forHTTPHeaderField: "X-App-Build"))
                return .init(body: #"{"challenge_id":"fixture-challenge","nonce":"abc","expires_in":300}"#)
            }
            XCTAssertEqual(request.url?.path, AccountAPI.baseURL.appendingPathComponent("auth/apple/").path)
            try self.assertAppVersionHeaders(request)
            let body = try JSONSerialization.jsonObject(with: AuthURLProtocol.body(request)) as? [String: String]
            XCTAssertEqual(body?["identity_token"], "fixture-identity")
            XCTAssertEqual(body?["authorization_code"], "fixture-code")
            XCTAssertEqual(body?["challenge_id"], "fixture-challenge")
            XCTAssertEqual(body?["full_name"], "测试账号")
            XCTAssertNil(body?["nonce"])
            login.fulfill()
            return .init(body: self.rotatedResponse)
        }
        let client = api()
        let challenge = try await client.challenge()
        XCTAssertEqual(challenge.hashedNonce, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let tokens = try await client.signIn(challengeID: challenge.challengeID, identityToken: "fixture-identity", authorizationCode: "fixture-code", fullName: "测试账号")
        XCTAssertEqual(tokens.user.id, "fixture-user")
        await fulfillment(of: [login], timeout: 2)
    }
    func testExpiredSessionRefreshIsSingleFlightAndPersistsRotatedTokens() async throws {
        let refresh = expectation(description: "Exactly one refresh")
        refresh.assertForOverFulfill = true
        AuthURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, AccountAPI.baseURL.appendingPathComponent("auth/refresh/").path)
            try self.assertAppVersionHeaders(request)
            refresh.fulfill()
            return .init(body: self.rotatedResponse, delay: 0.08)
        }
        let vault = MemoryAccountVault(try session(expired: true))
        let manager = AccountSessionManager(api: api(), vault: vault)
        let values = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<12 { group.addTask { try await manager.accessToken() } }
            var results: [String] = []
            for try await value in group { results.append(value) }
            return results
        }
        XCTAssertEqual(values.count, 12)
        XCTAssertEqual(Set(values), ["fixture-rotated-access"])
        XCTAssertEqual(try vault.load()?.refreshToken, "fixture-rotated-refresh")
        await fulfillment(of: [refresh], timeout: 2)
    }
    func testRefreshCompletingAfterLogoutCannotRestorePreviousAccount() async throws {
        let started = expectation(description: "Refresh started")
        AuthURLProtocol.handler = { _ in started.fulfill(); return .init(body: self.rotatedResponse, delay: 0.2) }
        let vault = MemoryAccountVault(try session(expired: true))
        let manager = AccountSessionManager(api: api(), vault: vault)
        let flight = Task { try await manager.accessToken() }
        await fulfillment(of: [started], timeout: 2)
        try await manager.clear()
        do { _ = try await flight.value; XCTFail("Logged-out refresh must not return a token") } catch { }
        let snapshot = await manager.snapshot()
        XCTAssertNil(snapshot); XCTAssertNil(try vault.load())
    }
    func testInvalidRefreshClearsSessionRatherThanRetryingRotatedRefreshToken() async throws {
        AuthURLProtocol.handler = { _ in .init(status: 401, body: #"{"error":{"code":"invalid_refresh","message":"private-server-detail"}}"#) }
        let vault = MemoryAccountVault(try session(expired: true))
        let manager = AccountSessionManager(api: api(), vault: vault)
        do { _ = try await manager.accessToken(); XCTFail("Expected authorization failure") }
        catch { XCTAssertEqual(error as? AccountAPIError, .unauthorized) }
        XCTAssertNil(try vault.load())
    }
    func testOldGatewayAuthorizationCannotUseANewAccountsToken() async throws {
        let manager = AccountSessionManager(api: api(), vault: MemoryAccountVault(try session()))
        let oldGeneration = await manager.sessionGeneration()
        try await manager.install(session(id: "second-user"))
        do {
            _ = try await manager.accessToken(expectedGeneration: oldGeneration)
            XCTFail("A previous operation must not acquire a new account's authorization")
        } catch { XCTAssertEqual(error as? AccountAPIError, .staleSession) }
    }
    func testLateUnauthorizedForPreviousAccessDoesNotRotateRefreshAgain() async throws {
        let refresh = expectation(description: "Only one refresh despite late rejection"); refresh.assertForOverFulfill = true
        AuthURLProtocol.handler = { _ in refresh.fulfill(); return .init(body: self.rotatedResponse) }
        let manager = AccountSessionManager(api: api(), vault: MemoryAccountVault(try session()))
        let first = try await manager.refreshAfterRejection(of: "fixture-access")
        let late = try await manager.refreshAfterRejection(of: "fixture-access")
        XCTAssertEqual(first, late)
        await fulfillment(of: [refresh], timeout: 2)
    }
    func testRotatedRefreshStorageFailureNeverReusesConsumedRefresh() async throws {
        let refresh = expectation(description: "Refresh attempted once"); refresh.assertForOverFulfill = true
        AuthURLProtocol.handler = { _ in refresh.fulfill(); return .init(body: self.rotatedResponse) }
        let vault = MemoryAccountVault(try session(expired: true)); vault.shouldFailSave = true
        let manager = AccountSessionManager(api: api(), vault: vault)
        for _ in 0..<2 {
            do { _ = try await manager.accessToken(); XCTFail("Failed persistence must require recovery") }
            catch { XCTAssertEqual(error as? AccountAPIError, .storage) }
        }
        let snapshot = await manager.snapshot()
        XCTAssertNil(snapshot); XCTAssertNil(try vault.load())
        await fulfillment(of: [refresh], timeout: 2)
    }
    @MainActor func testLogoutRefreshesExpiredAccessBeforeRevokingTheRotatedSession() async throws {
        let revoked = expectation(description: "Revoked current server refresh token")
        AuthURLProtocol.handler = { request in
            if request.url?.absoluteString.hasSuffix("/auth/refresh/") == true { return .init(body: self.rotatedResponse) }
            XCTAssertEqual(request.url, AccountAPI.baseURL.appendingPathComponent("auth/logout/"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-rotated-access")
            let body = try JSONSerialization.jsonObject(with: AuthURLProtocol.body(request)) as? [String: String]
            XCTAssertEqual(body?["refresh_token"], "fixture-rotated-refresh")
            revoked.fulfill(); return .init(status: 204, body: "")
        }
        let client = api(); let manager = AccountSessionManager(api: client, vault: MemoryAccountVault(try session(expired: true)))
        let store = try accountStore(api: client, sessions: manager)
        await store.sessionChanged(); await store.logout()
        XCTAssertNil(store.user); XCTAssertNil(store.message)
        await fulfillment(of: [revoked], timeout: 2)
    }
    @MainActor func testDeletionUnavailableDoesNotPretendAccountWasDeleted() async throws {
        AuthURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-access")
            return .init(status: 503, body: #"{"error":{"code":"apple_revocation_unavailable","message":"not configured"}}"#)
        }
        let vault = MemoryAccountVault(try session())
        let client = api(); let manager = AccountSessionManager(api: client, vault: vault)
        let store = try accountStore(api: client, sessions: manager)
        await store.sessionChanged(); await store.deleteAccount()
        XCTAssertEqual(store.user?.id, "fixture-user")
        XCTAssertNotNil(try vault.load())
        XCTAssertTrue(store.message?.contains("尚未删除") == true)
        XCTAssertFalse(store.isBusy)
    }
    @MainActor func testSuccessfulAppleExchangeInstallsSessionAndLoadsOverview() async throws {
        AuthURLProtocol.handler = { request in
            let url = request.url!.absoluteString
            if url.hasSuffix("/challenge/") { return .init(body: #"{"challenge_id":"fixture-challenge","nonce":"abc","expires_in":300}"#) }
            if url.hasSuffix("/auth/apple/") { return .init(body: self.rotatedResponse) }
            if url.hasSuffix("/wallet/") { return .init(body: #"{"paid_credits":10,"bonus_credits":2,"reserved_credits":1,"available_credits":11}"#) }
            if url.hasSuffix("/usage/summary/") { return .init(body: #"{"request_count":2,"input_tokens":4,"output_tokens":3,"total_tokens":7,"confirmed_cost_cny":"0.0001","unknown_count":0}"#) }
            return .init(body: #"{"id":"fixture-user","display_name":"测试账号","email":null,"created_at":"2026-11-06T00:00:00Z"}"#)
        }
        let vault = MemoryAccountVault(nil); let client = api()
        let manager = AccountSessionManager(api: client, vault: vault)
        let store = try accountStore(api: client, sessions: manager)
        let attempt = try await store.beginAppleSignIn()
        await store.completeAppleSignIn(attempt: attempt, identityToken: "fixture-identity", authorizationCode: "fixture-code", fullName: nil, appleUserID: "fixture-apple-user")
        XCTAssertEqual(store.user?.id, "fixture-user")
        XCTAssertEqual(store.wallet?.availableCredits, 11)
        XCTAssertEqual(store.usage?.totalTokens, 7)
        XCTAssertEqual(try vault.load()?.appleUserID, "fixture-apple-user")
        XCTAssertFalse(store.isBusy); XCTAssertNil(store.message)
    }
    @MainActor func testLateDeleteRejectionCannotDeleteAReplacementAccount() async throws {
        let started = expectation(description: "Only the original account receives a delete request"); started.assertForOverFulfill = true
        AuthURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            started.fulfill()
            return .init(status: 401, body: "{}", delay: 0.1)
        }
        let client = api(); let vault = MemoryAccountVault(try session())
        let manager = AccountSessionManager(api: client, vault: vault)
        let store = try accountStore(api: client, sessions: manager)
        await store.sessionChanged()
        let deletion = Task { await store.deleteAccount() }
        await fulfillment(of: [started], timeout: 2)
        try await manager.install(session(id: "replacement-account"))
        _ = await deletion.value; await store.sessionChanged()
        XCTAssertEqual(store.user?.id, "replacement-account")
        XCTAssertEqual(try vault.load()?.user.id, "replacement-account")
    }
    @MainActor func testOldOverviewCannotPopulateWalletAfterLogout() async throws {
        let started = expectation(description: "Overview started")
        AuthURLProtocol.handler = { request in
            if request.url?.absoluteString.hasSuffix("/auth/logout/") == true { return .init(status: 204, body: "") }
            if request.url?.absoluteString.hasSuffix("/wallet/") == true {
                return .init(body: #"{"paid_credits":10,"bonus_credits":2,"reserved_credits":1,"available_credits":11}"#, delay: 0.15)
            }
            if request.url?.absoluteString.hasSuffix("/usage/summary/") == true {
                return .init(body: #"{"request_count":2,"input_tokens":4,"output_tokens":3,"total_tokens":7,"confirmed_cost_cny":"0.0001","unknown_count":0}"#, delay: 0.15)
            }
            started.fulfill()
            return .init(body: #"{"id":"fixture-user","display_name":"测试账号","email":null,"created_at":"2026-11-06T00:00:00Z"}"#, delay: 0.15)
        }
        let client = api(); let manager = AccountSessionManager(api: client, vault: MemoryAccountVault(try session()))
        let store = try accountStore(api: client, sessions: manager)
        await store.sessionChanged()
        let flight = Task { await store.refreshOverview() }
        await fulfillment(of: [started], timeout: 2)
        await store.logout(); await flight.value
        XCTAssertNil(store.user); XCTAssertNil(store.wallet); XCTAssertNil(store.usage)
    }
    func testKeychainNamespacesAreIsolatedAndDeletingSessionDoesNotDeleteOtherNamespace() throws {
        let prefix = "BlindOracle.AccountServiceTests." + UUID().uuidString
        let first = AccountSessionVault(service: prefix + ".a")
        let second = AccountSessionVault(service: prefix + ".b")
        defer { try? first.delete(); try? second.delete() }
        try first.save(session()); try second.save(session(id: "second-user"))
        XCTAssertEqual(try first.load()?.user.id, "fixture-user")
        try first.delete()
        XCTAssertNil(try first.load())
        XCTAssertEqual(try second.load()?.user.id, "second-user")
    }
    func testGatewayUsesOwnSessionAndPurposeWithoutLoadingProviderCredential() async throws {
        let observed = expectation(description: "Gateway request")
        AuthURLProtocol.handler = { request in
            XCTAssertEqual(request.url, ServiceEnvironment.current.aiEndpoint)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-access")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
            let body = try JSONSerialization.jsonObject(with: AuthURLProtocol.body(request)) as? [String: Any]
            XCTAssertEqual(body?["purpose"] as? String, "diagnostic")
            observed.fulfill()
            return .init(body: #"{"model":"deepseek-v4-pro","choices":[{"message":{"content":"OK"},"finish_reason":"stop"}],"usage":{"prompt_tokens":4,"completion_tokens":1,"total_tokens":5}}"#)
        }
        let manager = AccountSessionManager(api: api(), vault: MemoryAccountVault(try session()))
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [AuthURLProtocol.self]
        let client = DeepSeekClient(accountSessions: manager, manageQuota: false, sessionConfiguration: configuration)
        let report = try await client.checkConnection()
        XCTAssertEqual(report.host, "wellecho.cn"); XCTAssertEqual(report.totalTokens, 5)
        await fulfillment(of: [observed], timeout: 2)
    }
    func testNoSessionNeverStartsGatewayRequest() async throws {
        let unexpected = expectation(description: "No network request"); unexpected.isInverted = true
        AuthURLProtocol.handler = { _ in unexpected.fulfill(); return .init(body: "{}") }
        let manager = AccountSessionManager(api: api(), vault: MemoryAccountVault(nil))
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [AuthURLProtocol.self]
        let client = DeepSeekClient(accountSessions: manager, manageQuota: false, sessionConfiguration: configuration)
        do { _ = try await client.checkConnection(); XCTFail("Expected login requirement") }
        catch { guard case DeepSeekError.signInRequired = error else { return XCTFail("Expected friendly login error") } }
        await fulfillment(of: [unexpected], timeout: 0.1)
    }
    func testGatewayUnauthorizedRefreshKeepsTheSameRequestIdentity() async throws {
        let refreshed = expectation(description: "One refresh after rejected access")
        let retried = expectation(description: "Gateway retries same operation")
        let lock = NSLock(); var requestID: String?
        AuthURLProtocol.handler = { request in
            if request.url?.absoluteString.hasSuffix("/auth/refresh/") == true {
                refreshed.fulfill(); return .init(body: self.rotatedResponse)
            }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-access" {
                lock.lock(); requestID = request.value(forHTTPHeaderField: "Idempotency-Key"); lock.unlock()
                return .init(status: 401, body: "{}")
            }
            lock.lock(); let expectedID = requestID; lock.unlock()
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), expectedID)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-rotated-access")
            retried.fulfill()
            return .init(body: #"{"model":"deepseek-v4-pro","choices":[{"message":{"content":"OK"},"finish_reason":"stop"}]}"#)
        }
        let manager = AccountSessionManager(api: api(), vault: MemoryAccountVault(try session()))
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [AuthURLProtocol.self]
        _ = try await DeepSeekClient(accountSessions: manager, manageQuota: false, sessionConfiguration: configuration).checkConnection()
        await fulfillment(of: [refreshed, retried], timeout: 2)
    }
    func testGatewayTransientFailureDoesNotAutomaticallyRepeatGeneration() async throws {
        let request = expectation(description: "One upstream attempt only"); request.assertForOverFulfill = true
        AuthURLProtocol.handler = { _ in
            request.fulfill()
            return .init(status: 503, body: #"{"error":{"code":"upstream_unavailable","message":"unavailable"}}"#)
        }
        let manager = AccountSessionManager(api: api(), vault: MemoryAccountVault(try session()))
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [AuthURLProtocol.self]
        let client = DeepSeekClient(accountSessions: manager, manageQuota: false, sessionConfiguration: configuration)
        do { _ = try await client.summarize(transcript: "synthetic fixture", previous: ""); XCTFail("Expected gateway failure") }
        catch { guard case DeepSeekError.http(503) = error else { return XCTFail("Expected gateway failure") } }
        await fulfillment(of: [request], timeout: 2)
    }
    func testUnavailableResponseDoesNotExposeRawServerMessage() async {
        AuthURLProtocol.handler = { _ in .init(status: 404, body: #"{"error":{"code":"not_ready","message":"private-error-marker"}}"#) }
        do { _ = try await api().challenge(); XCTFail("Expected unavailable endpoint") }
        catch { XCTAssertFalse(error.localizedDescription.contains("private-error-marker")); XCTAssertFalse(error.localizedDescription.isEmpty) }
    }

    private var loginFailureDescriptions: [(status: Int, codes: [String], chinese: String, english: String)] {
        [
            (403, ["sandbox_proof_already_bound"],
             "测试登录暂时受限。请稍后重试；若仍无法登录，请联系支持。",
             "Test sign-in is currently restricted. Try again later or contact support if the issue continues."),
            (403, ["sandbox_app_transaction_required", "sandbox_app_transaction_invalid"],
             "App Store 凭据需要重新验证。请重新打开 App 后再尝试登录；若仍失败，请联系支持。",
             "Your App Store credentials need to be verified again. Reopen the app and try signing in again, or contact support if it continues."),
            (403, ["sandbox_account_not_allowed", "sandbox_review_access_disabled"],
             "测试登录暂未开放。请稍后重试或联系支持。",
             "Test sign-in is not available yet. Try again later or contact support."),
            (403, ["account_disabled"], "此账号已停用，请联系支持。", "This account has been disabled. Please contact support."),
            (503, ["apple_unavailable", "apple_exchange_unavailable", "apple_credentials_missing", "apple_credentials_invalid",
                   "apple_encryption_unavailable", "quota_setup_unavailable", "sandbox_not_configured",
                   "sandbox_proof_not_configured", "sandbox_proof_unavailable"],
             "登录服务暂时不可用，请稍后重试。", "The sign-in service is temporarily unavailable. Please try again later.")
        ]
    }

    func testKnownLoginFailuresGiveDistinctLocalActionsInBothLanguages() {
        for language in [AppLanguage.simplifiedChinese, .english] {
            AppLanguage.$override.withValue(language) {
                for group in loginFailureDescriptions {
                    for code in group.codes {
                        let message = AccountAPIError.server(status: group.status, code: code).localizedDescription
                        XCTAssertEqual(message, language.isEnglish ? group.english : group.chinese, code)
                        XCTAssertFalse(message.contains(code), "A diagnostic code is never public copy")
                        XCTAssertFalse(message.contains("The account service is temporarily unavailable."), code)
                        XCTAssertFalse(message.contains("原账号"), "A reviewer must not be told to switch to an account they do not own")
                        XCTAssertFalse(message.lowercased().contains("original account"))
                    }
                }
            }
        }
    }

    func testKnownLoginCodesWithWrongHTTPStatusUseTheSafeFallback() {
        for language in [AppLanguage.simplifiedChinese, .english] {
            AppLanguage.$override.withValue(language) {
                for group in loginFailureDescriptions {
                    let wrongStatus = group.status == 403 ? 503 : 403
                    for code in group.codes {
                        let message = AccountAPIError.server(status: wrongStatus, code: code).localizedDescription
                        XCTAssertEqual(message, language.isEnglish
                            ? "The account service is temporarily unavailable. Try again later."
                            : "账号服务暂时不可用，请稍后重试。", "Status and code must agree: \(wrongStatus)/\(code)")
                    }
                }
            }
        }
    }

    func testUnknownMalformedAndInjectedLoginCodesNeverBecomeDisplayText() {
        let arbitrary = ["", "sandbox_proof_already_bound ", "SANDBOX_PROOF_ALREADY_BOUND", "sandbox_app_transaction_invalid.extra",
                         "private-account-detail", "https://private.invalid/?token=secret", "<script>private-error</script>",
                         String(repeating: "private-error", count: 1000)]
        for language in [AppLanguage.simplifiedChinese, .english] {
            AppLanguage.$override.withValue(language) {
                for status in [400, 403, 404, 500, 502, 503] {
                    for code in arbitrary {
                        XCTAssertEqual(AccountAPIError.server(status: status, code: code).localizedDescription, language.isEnglish
                            ? "The account service is temporarily unavailable. Try again later."
                            : "账号服务暂时不可用，请稍后重试。")
                    }
                }
                XCTAssertEqual(AccountAPIError.server(status: 429, code: "private-error").localizedDescription, language.isEnglish
                    ? "Too many attempts. Please try again shortly." : "操作较频繁，请稍后再试。")
            }
        }
    }

    func testLoginErrorTransportRetainsApprovedCodeWithoutUsingRemoteMessage() async throws {
        for group in loginFailureDescriptions {
            for code in group.codes {
                let data = try JSONSerialization.data(withJSONObject: ["error": ["code": code, "message": "private-server-message-token-jws"]])
                let body = String(decoding: data, as: UTF8.self)
                AuthURLProtocol.handler = { _ in .init(status: group.status, body: body) }
                do { _ = try await api().challenge(); XCTFail("Expected rejected request") }
                catch {
                    XCTAssertEqual(error as? AccountAPIError, .server(status: group.status, code: code))
                    AppLanguage.$override.withValue(.english) {
                        XCTAssertEqual(error.localizedDescription, group.english)
                        XCTAssertFalse(error.localizedDescription.contains("private-server-message"))
                    }
                }
            }
        }
    }

    @MainActor func testRejectedAppleExchangeStaysSignedOutWithActionableBusinessError() async throws {
        try await AppLanguage.$override.withValue(.english) {
            for (status, code) in [(403, "sandbox_proof_already_bound"), (403, "sandbox_app_transaction_required"),
                                   (403, "sandbox_app_transaction_invalid"), (503, "apple_exchange_unavailable")] {
                AuthURLProtocol.handler = { request in
                    // URL.path normalizes away a trailing slash; the actual
                    // request URL retains the API's slash-terminated route.
                    if request.url?.absoluteString.hasSuffix("/auth/apple/challenge/") == true {
                        return .init(body: #"{"challenge_id":"fixture-challenge","nonce":"abc","expires_in":300}"#)
                    }
                    XCTAssertTrue(request.url?.absoluteString.hasSuffix("/auth/apple/") == true)
                    return .init(status: status, body: "{\"error\":{\"code\":\"\(code)\",\"message\":\"private-remote-detail\"}}")
                }
                let client = api(); let manager = AccountSessionManager(api: client, vault: MemoryAccountVault(nil))
                let store = try accountStore(api: client, sessions: manager)
                let attempt = try await store.beginAppleSignIn()
                await store.completeAppleSignIn(attempt: attempt, identityToken: "synthetic-identity", authorizationCode: "synthetic-code",
                                               fullName: nil, appleUserID: "synthetic-apple-user")
                XCTAssertEqual(store.accessState, .signedOut)
                XCTAssertFalse(store.canAccessMain); XCTAssertFalse(store.isBusy); XCTAssertNil(store.user)
                let saved = await manager.snapshot(); XCTAssertNil(saved)
                XCTAssertEqual(store.message, AccountAPIError.server(status: status, code: code).localizedDescription)
                XCTAssertFalse(store.message?.contains("private-remote-detail") == true)
            }
        }
    }

    @MainActor func testTemporaryChallengeFailureStopsBeforeAppleExchangeAndKeepsItsServiceDescription() async throws {
        try await AppLanguage.$override.withValue(.english) {
            AuthURLProtocol.handler = { request in
                XCTAssertTrue(request.url?.absoluteString.hasSuffix("/auth/apple/challenge/") == true)
                return .init(status: 503, body: #"{"error":{"code":"apple_unavailable","message":"private-remote-detail"}}"#)
            }
            let client = api(); let manager = AccountSessionManager(api: client, vault: MemoryAccountVault(nil))
            let store = try accountStore(api: client, sessions: manager)
            do {
                _ = try await store.beginAppleSignIn {
                    XCTFail("A server response must not wait for connectivity or issue another challenge")
                    return true
                }
                XCTFail("A failed challenge must not start Apple sign-in")
            }
            catch { XCTAssertEqual(error as? AccountAPIError, .server(status: 503, code: "apple_unavailable")) }
            XCTAssertEqual(store.accessState, .signedOut); XCTAssertFalse(store.isBusy)
            XCTAssertEqual(store.message, "The sign-in service is temporarily unavailable. Please try again later.")
        }
    }

    @MainActor func testOneAppleSignInTapResumesChallengeAfterNetworkPermissionIsGranted() async throws {
        let firstRequest = expectation(description: "First anonymous challenge")
        firstRequest.assertForOverFulfill = true
        AuthURLProtocol.handler = { request in
            XCTAssertTrue(request.url?.absoluteString.hasSuffix("/auth/apple/challenge/") == true)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            firstRequest.fulfill()
            throw URLError(.dataNotAllowed)
        }
        let client = api()
        let store = try accountStore(api: client, sessions: AccountSessionManager(api: client, vault: MemoryAccountVault(nil)))
        let permission = AsyncStream<Bool>.makeStream()
        defer { permission.continuation.finish() }
        let waiting = expectation(description: "The tapped sign-in is waiting for permission")
        waiting.assertForOverFulfill = true
        let tapped = Task {
            try await store.beginAppleSignIn {
                waiting.fulfill()
                var iterator = permission.stream.makeAsyncIterator()
                return await iterator.next() ?? false
            }
        }
        await fulfillment(of: [firstRequest, waiting], timeout: 2)
        XCTAssertTrue(store.isBusy)
        XCTAssertNil(store.message)
        await store.restore(force: true)
        XCTAssertTrue(store.isBusy, "Returning from system authorization must preserve the pending sign-in")

        let freshChallenge = expectation(description: "One new challenge after network authorization")
        freshChallenge.assertForOverFulfill = true
        AuthURLProtocol.handler = { request in
            XCTAssertTrue(request.url?.absoluteString.hasSuffix("/auth/apple/challenge/") == true)
            freshChallenge.fulfill()
            return .init(body: #"{"challenge_id":"fresh-challenge","nonce":"abc","expires_in":300}"#)
        }
        permission.continuation.yield(true)
        let attempt = try await tapped.value
        await fulfillment(of: [freshChallenge], timeout: 2)
        XCTAssertEqual(attempt.challenge.challengeID, "fresh-challenge")
        XCTAssertTrue(store.isBusy)
        XCTAssertNil(store.message)
        store.cancelAppleSignIn(attempt: attempt)
    }

    @MainActor func testAppleSignInStopsWhenConnectivityDoesNotBecomeAvailable() async throws {
        let challenge = expectation(description: "Only the original challenge")
        challenge.assertForOverFulfill = true
        AuthURLProtocol.handler = { _ in
            challenge.fulfill()
            throw URLError(.notConnectedToInternet)
        }
        let client = api()
        let store = try accountStore(api: client, sessions: AccountSessionManager(api: client, vault: MemoryAccountVault(nil)))
        var waits = 0
        do {
            _ = try await store.beginAppleSignIn {
                waits += 1
                return false
            }
            XCTFail("Unavailable connectivity must end the attempt")
        } catch { XCTAssertEqual(error as? AccountAPIError, .unavailable) }
        await fulfillment(of: [challenge], timeout: 2)
        XCTAssertEqual(waits, 1)
        XCTAssertFalse(store.isBusy)
        XCTAssertEqual(store.message, AccountAPIError.unavailable.localizedDescription)
    }

    @MainActor func testAppleSignInRetriesChallengeAtMostOnceAfterConnectivityRecovery() async throws {
        let attempts = expectation(description: "Original challenge and one retry")
        attempts.expectedFulfillmentCount = 2
        attempts.assertForOverFulfill = true
        AuthURLProtocol.handler = { _ in
            attempts.fulfill()
            throw URLError(.notConnectedToInternet)
        }
        let client = api()
        let store = try accountStore(api: client, sessions: AccountSessionManager(api: client, vault: MemoryAccountVault(nil)))
        var waits = 0
        do {
            _ = try await store.beginAppleSignIn {
                waits += 1
                return true
            }
            XCTFail("A failed retry must end the attempt")
        } catch { XCTAssertEqual(error as? AccountAPIError, .unavailable) }
        await fulfillment(of: [attempts], timeout: 2)
        XCTAssertEqual(waits, 1)
        XCTAssertFalse(store.isBusy)
    }

    @MainActor func testSupersededAppleSignInDoesNotRetryAfterConnectivityRecovery() async throws {
        AuthURLProtocol.handler = { _ in throw URLError(.dataNotAllowed) }
        let client = api()
        let sessions = AccountSessionManager(api: client, vault: MemoryAccountVault(nil))
        let store = try accountStore(api: client, sessions: sessions)
        let replacement = try session(id: "changed-session")
        do {
            _ = try await store.beginAppleSignIn {
                do { try await sessions.install(replacement) }
                catch {
                    XCTFail("Fixture session installation failed")
                    return false
                }
                AuthURLProtocol.handler = { _ in
                    XCTFail("The superseded attempt must not retry")
                    throw URLError(.badServerResponse)
                }
                return true
            }
            XCTFail("The superseded attempt must not reach Apple authorization")
        } catch { XCTAssertEqual(error as? AccountAPIError, .staleSession) }
        XCTAssertFalse(store.isBusy)
        let current = await sessions.snapshot()
        XCTAssertEqual(current, replacement)
    }

    @MainActor func testCancelledChallengeDoesNotWaitOrDisplayNetworkFailure() async throws {
        AuthURLProtocol.handler = { _ in throw URLError(.cancelled) }
        let client = api()
        let store = try accountStore(api: client, sessions: AccountSessionManager(api: client, vault: MemoryAccountVault(nil)))
        do {
            _ = try await store.beginAppleSignIn {
                XCTFail("Cancellation must not be retried")
                return true
            }
            XCTFail("Cancelled challenge must end the attempt")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(store.isBusy)
        XCTAssertNil(store.message)
    }

    @MainActor func testAppleCodeExchangeNeverReplaysAfterConnectivityFailure() async throws {
        let challenge = expectation(description: "Initial challenge")
        let exchange = expectation(description: "One Apple authorization code exchange")
        exchange.assertForOverFulfill = true
        AuthURLProtocol.handler = { request in
            if request.url?.absoluteString.hasSuffix("/auth/apple/challenge/") == true {
                challenge.fulfill()
                return .init(body: #"{"challenge_id":"fixture-challenge","nonce":"abc","expires_in":300}"#)
            }
            XCTAssertTrue(request.url?.absoluteString.hasSuffix("/auth/apple/") == true)
            exchange.fulfill()
            throw URLError(.dataNotAllowed)
        }
        let client = api()
        let store = try accountStore(api: client, sessions: AccountSessionManager(api: client, vault: MemoryAccountVault(nil)))
        let attempt = try await store.beginAppleSignIn {
            XCTFail("A successful challenge must continue without connectivity recovery")
            return true
        }
        await store.completeAppleSignIn(attempt: attempt, identityToken: "test-token", authorizationCode: "test-code",
                                        fullName: nil, appleUserID: "test-identity")
        await fulfillment(of: [challenge, exchange], timeout: 2)
        XCTAssertEqual(store.accessState, .signedOut)
        XCTAssertEqual(store.message, AccountAPIError.unavailable.localizedDescription)
    }

    func testClientNetworkFailureRemainsDifferentFromServiceAndAdmissionFailures() async {
        AuthURLProtocol.handler = { _ in throw URLError(.cannotConnectToHost) }
        do { _ = try await api().challenge(); XCTFail("Expected client network failure") }
        catch {
            XCTAssertEqual(error as? AccountAPIError, .unavailable)
            AppLanguage.$override.withValue(.english) {
                XCTAssertEqual(error.localizedDescription, "The account service is unavailable. Check your connection and try again.")
                XCTAssertNotEqual(error.localizedDescription, AccountAPIError.server(status: 503, code: "apple_unavailable").localizedDescription)
                XCTAssertNotEqual(error.localizedDescription, AccountAPIError.server(status: 403, code: "sandbox_proof_already_bound").localizedDescription)
            }
        }
    }
    @MainActor func testConfirmedDeletionClearsProfilesReadingsDraftsRecoveryCopiesAndRestartsEmpty() async throws {
        AuthURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            return .init(status: 204, body: "")
        }
        let local = try temporaryLocalVault()
        let oracle = OracleStore(vault: local, bootstrapCredential: false)
        var person = OracleProfile(); person.alias = "合成隐私资料"
        oracle.saveProfile(person)
        oracle.messages = [ChatMessage(role: .user, content: "合成的私人问题")]
        oracle.summary = ConversationSummary(text: "合成摘要")
        let plan = OraclePlan(intent: "测试", subject: "本人", methods: [.bazi], requiredFields: [.birthDate], note: "测试", question: "合成问题")
        oracle.pendingPlan = plan
        oracle.runs = [OracleRun(input: OracleInput(question: "合成问题", profile: person), plan: plan)]
        oracle.checkpoint()
        try Data("synthetic private recovery copy".utf8).write(to: local.directory.appendingPathComponent("profiles.recovery-fixture.json"))
        let snapshot = local.directory.appendingPathComponent(ServiceEnvironment.sandbox.taskDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data("synthetic request snapshot".utf8).write(to: snapshot.appendingPathComponent("task.json"))
        let client = api(); let sessions = AccountSessionManager(api: client, vault: MemoryAccountVault(try session()))
        let account = AccountStore(api: client, sessions: sessions, localDataVault: local,
            localDataErasure: { try await oracle.eraseLocalDataAfterAccountDeletion() })
        await account.sessionChanged()
        let reset = oracle.historyResetID
        let deleted = await account.deleteAccount()
        XCTAssertTrue(deleted); XCTAssertNil(account.user); XCTAssertFalse(account.deletionCleanupRequired)
        XCTAssertEqual(account.accessState, .signedOut)
        XCTAssertTrue(oracle.profiles.isEmpty); XCTAssertNil(oracle.selfProfileID); XCTAssertTrue(oracle.runs.isEmpty)
        XCTAssertTrue(oracle.messages.isEmpty); XCTAssertTrue(oracle.conversations.isEmpty); XCTAssertEqual(oracle.summary.text, "")
        XCTAssertNil(oracle.pendingPlan); XCTAssertNil(oracle.pendingInteraction); XCTAssertNil(oracle.quotaTaskID)
        XCTAssertNotEqual(oracle.historyResetID, reset); XCTAssertEqual(oracle.phase, .idle)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: local.directory, includingPropertiesForKeys: nil).isEmpty)
        // A background checkpoint and a subsequent process launch both stay
        // empty; the former transcript cannot reappear through migration.
        oracle.checkpoint()
        let reopened = OracleStore(vault: local, bootstrapCredential: false)
        XCTAssertTrue(reopened.profiles.isEmpty); XCTAssertTrue(reopened.runs.isEmpty)
        XCTAssertTrue(reopened.messages.isEmpty); XCTAssertTrue(reopened.conversations.isEmpty)
    }
    @MainActor func testServerRejectionAndOrdinaryLogoutNeverEraseLocalRecords() async throws {
        for deleting in [false, true] {
            let local = try temporaryLocalVault()
            try local.save(["synthetic personal record"], as: "profiles")
            AuthURLProtocol.handler = { request in
                XCTAssertEqual(request.httpMethod, deleting ? "DELETE" : "POST")
                return .init(status: deleting ? 503 : 204, body: deleting ? "{}" : "")
            }
            let client = api(); let sessions = AccountSessionManager(api: client, vault: MemoryAccountVault(try session()))
            var eraseCount = 0
            let account = AccountStore(api: client, sessions: sessions, localDataVault: local,
                localDataErasure: { eraseCount += 1; try local.eraseDataForDeletedAccount() })
            await account.sessionChanged()
            if deleting { let deleted = await account.deleteAccount(); XCTAssertFalse(deleted) }
            else { await account.logout() }
            XCTAssertEqual(eraseCount, 0)
            XCTAssertEqual(local.load([String].self, from: "profiles", fallback: []), ["synthetic personal record"])
            XCTAssertFalse(local.requiresAccountDeletionCleanup)
        }
    }
    @MainActor func testCleanupFailureLocksOldDataAndRetriesWithoutDeletingTheServerAccountAgain() async throws {
        var deleteCalls = 0
        AuthURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            deleteCalls += 1
            return .init(status: 204, body: "")
        }
        let local = try temporaryLocalVault()
        try local.save(["synthetic old profile"], as: "profiles")
        let client = api(); let sessions = AccountSessionManager(api: client, vault: MemoryAccountVault(try session()))
        var cleanupAttempts = 0
        let account = AccountStore(api: client, sessions: sessions, localDataVault: local, localDataErasure: {
            cleanupAttempts += 1
            if cleanupAttempts == 1 { throw CocoaError(.fileWriteNoPermission) }
            try local.eraseDataForDeletedAccount()
        })
        await account.sessionChanged()
        let deleted = await account.deleteAccount()
        XCTAssertFalse(deleted); XCTAssertNil(account.user); XCTAssertFalse(account.canAccessMain)
        XCTAssertEqual(account.accessState, .recoveryRequired); XCTAssertTrue(account.deletionCleanupRequired)
        XCTAssertTrue(local.requiresAccountDeletionCleanup)
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.directory.appendingPathComponent("profiles.json").path))
        XCTAssertEqual(local.load([String].self, from: "profiles", fallback: []), [])
        XCTAssertThrowsError(try local.save(["stale asynchronous callback"], as: "profiles"))
        do { _ = try await account.beginAppleSignIn(); XCTFail("Cleanup must finish before a new sign-in") }
        catch { XCTAssertEqual(error as? AccountAPIError, .storage) }
        await account.chooseSignIn()
        XCTAssertEqual(account.accessState, .recoveryRequired)
        await account.retryDeletionCleanup()
        XCTAssertEqual(deleteCalls, 1); XCTAssertEqual(cleanupAttempts, 2)
        XCTAssertFalse(account.deletionCleanupRequired); XCTAssertEqual(account.accessState, .signedOut)
        XCTAssertFalse(local.requiresAccountDeletionCleanup)
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.directory.appendingPathComponent("profiles.json").path))
    }
    func testInterruptedDeletionCompletesBeforeAnyOldLocalRecordCanBeLoaded() throws {
        let local = try temporaryLocalVault()
        try local.save(["synthetic old profile"], as: "profiles")
        try Data("synthetic recovery copy".utf8).write(to: local.directory.appendingPathComponent("conversation.recovery-fixture.json"))
        try local.markAccountDeletionPending()
        let relaunched = LocalVault(directory: local.directory)
        XCTAssertFalse(relaunched.requiresAccountDeletionCleanup)
        XCTAssertEqual(relaunched.load([String].self, from: "profiles", fallback: []), [])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: relaunched.directory, includingPropertiesForKeys: nil).isEmpty)
    }
    @MainActor func testLateSuccessfulDeletionPreservesReplacementSessionButLocksLocalDataUntilCleanup() async throws {
        let started = expectation(description: "Original account deletion started")
        AuthURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE"); started.fulfill()
            return .init(status: 204, body: "", delay: 0.1)
        }
        let local = try temporaryLocalVault()
        try local.save(["synthetic shared-device record"], as: "profiles")
        let client = api(); let sessions = AccountSessionManager(api: client, vault: MemoryAccountVault(try session()))
        var cleared = false
        let account = AccountStore(api: client, sessions: sessions, localDataVault: local, localDataErasure: { cleared = true })
        await account.sessionChanged()
        let deletion = Task { await account.deleteAccount() }
        await fulfillment(of: [started], timeout: 2)
        try await sessions.install(session(id: "synthetic-replacement-account"))
        let deleted = await deletion.value
        await account.sessionChanged()
        XCTAssertFalse(deleted); XCTAssertFalse(cleared)
        XCTAssertNil(account.user); XCTAssertFalse(account.canAccessMain); XCTAssertTrue(account.deletionCleanupRequired)
        let replacement = await sessions.snapshot()
        XCTAssertEqual(replacement?.user.id, "synthetic-replacement-account")
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.directory.appendingPathComponent("profiles.json").path))
        XCTAssertEqual(local.load([String].self, from: "profiles", fallback: []), [])
    }
    @MainActor func testConfirmedDeletionStillClearsLocalRecordsWhenKeychainDeletionFails() async throws {
        AuthURLProtocol.handler = { _ in .init(status: 204, body: "") }
        let local = try temporaryLocalVault(); try local.save(["synthetic profile"], as: "profiles")
        let sessionVault = MemoryAccountVault(try session()); sessionVault.shouldFailDelete = true
        let client = api(); let sessions = AccountSessionManager(api: client, vault: sessionVault)
        let account = AccountStore(api: client, sessions: sessions, localDataVault: local)
        await account.sessionChanged()
        let deleted = await account.deleteAccount()
        XCTAssertTrue(deleted); XCTAssertEqual(account.accessState, .signedOut); XCTAssertFalse(account.canAccessMain)
        XCTAssertFalse(local.contains("profiles")); XCTAssertFalse(local.requiresAccountDeletionCleanup)
        let snapshot = await sessions.snapshot(); XCTAssertNil(snapshot)
    }
}

private final class MemoryAccountVault: AccountSessionStorage {
    private var value: AccountSession?
    var shouldFailSave = false
    var shouldFailDelete = false
    var shouldFailLoad = false
    init(_ session: AccountSession?) { value = session }
    func load() throws -> AccountSession? { if shouldFailLoad { throw AccountAPIError.storage }; return value }
    func save(_ session: AccountSession) throws { if shouldFailSave { throw AccountAPIError.storage }; value = session }
    func delete() throws { if shouldFailDelete { throw AccountAPIError.storage }; value = nil }
}

private final class AuthURLProtocol: URLProtocol {
    struct Response { var status = 200; var body: String; var delay: TimeInterval = 0 }
    static var handler: ((URLRequest) throws -> Response)?
    private var delivery: DispatchWorkItem?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            let value = try handler(request)
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let response = HTTPURLResponse(url: self.request.url!, statusCode: value.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: Data(value.body.utf8)); self.client?.urlProtocolDidFinishLoading(self)
            }
            delivery = work
            DispatchQueue.global().asyncAfter(deadline: .now() + value.delay, execute: work)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { delivery?.cancel() }
    static func body(_ request: URLRequest) -> Data {
        if let value = request.httpBody { return value }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var result = Data(); var bytes = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            if count <= 0 { break }; result.append(bytes, count: count)
        }
        return result
    }
}
