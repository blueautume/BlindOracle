import Foundation
import CryptoKit

struct AccountUser: Codable, Equatable, Sendable {
    var id: String
    var displayName: String
    var email: String?
    var createdAt: String
    enum CodingKeys: String, CodingKey {
        case id, email
        case displayName = "display_name", createdAt = "created_at"
    }
}

struct AppleLoginChallenge: Decodable, Sendable {
    var challengeID: String
    var nonce: String
    var expiresIn: Int
    enum CodingKeys: String, CodingKey {
        case challengeID = "challenge_id", nonce, expiresIn = "expires_in"
    }
    var hashedNonce: String { SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined() }
}

struct AccountTokenResponse: Decodable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresIn: Int
    var user: AccountUser
    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token", refreshToken = "refresh_token", expiresIn = "expires_in", user
    }
}

struct AccountSession: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var user: AccountUser
    var appleUserID: String?
    init(response: AccountTokenResponse, appleUserID: String?, now: Date = Date()) throws {
        guard !response.accessToken.isEmpty, !response.refreshToken.isEmpty, response.expiresIn > 0,
              !response.user.id.isEmpty else { throw AccountAPIError.invalidResponse }
        accessToken = response.accessToken; refreshToken = response.refreshToken
        expiresAt = now.addingTimeInterval(TimeInterval(response.expiresIn))
        user = response.user; self.appleUserID = appleUserID
    }
}

struct AccountQuota: Decodable, Equatable, Sendable {
    var remainingPercent: Int
    var isUnlimited: Bool
    var canStart: Bool
    var refundDebt = 0
    enum CodingKeys: String, CodingKey {
        case remainingPercent = "remaining_percent", isUnlimited = "is_unlimited", canStart = "can_start", refundDebt = "refund_debt"
    }
    init(remainingPercent: Int, isUnlimited: Bool, canStart: Bool, refundDebt: Int = 0) {
        self.remainingPercent = remainingPercent; self.isUnlimited = isUnlimited; self.canStart = canStart; self.refundDebt = refundDebt
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        remainingPercent = try c.decode(Int.self, forKey: .remainingPercent)
        isUnlimited = try c.decode(Bool.self, forKey: .isUnlimited)
        canStart = try c.decode(Bool.self, forKey: .canStart)
        refundDebt = try c.decodeIfPresent(Int.self, forKey: .refundDebt) ?? 0
    }
    var displayedPercent: Int { refundDebt > 0 ? 0 : (isUnlimited && canStart ? 100 : min(100, max(0, remainingPercent))) }
}

struct AccountWallet: Decodable, Equatable, Sendable {
    var paidCredits: Int
    var bonusCredits: Int
    var reservedCredits: Int
    var availableCredits: Int
    var quota: AccountQuota?
    enum CodingKeys: String, CodingKey {
        case paidCredits = "paid_credits", bonusCredits = "bonus_credits"
        case reservedCredits = "reserved_credits", availableCredits = "available_credits"
        case quota
    }
    init(paidCredits: Int = 0, bonusCredits: Int = 0, reservedCredits: Int = 0, availableCredits: Int = 0, quota: AccountQuota? = nil) {
        self.paidCredits = paidCredits; self.bonusCredits = bonusCredits
        self.reservedCredits = reservedCredits; self.availableCredits = availableCredits; self.quota = quota
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        paidCredits = try c.decodeIfPresent(Int.self, forKey: .paidCredits) ?? 0
        bonusCredits = try c.decodeIfPresent(Int.self, forKey: .bonusCredits) ?? 0
        reservedCredits = try c.decodeIfPresent(Int.self, forKey: .reservedCredits) ?? 0
        availableCredits = try c.decodeIfPresent(Int.self, forKey: .availableCredits) ?? 0
        quota = try c.decodeIfPresent(AccountQuota.self, forKey: .quota)
    }
}

struct AccountUsageSummary: Decodable, Equatable, Sendable {
    var requestCount: Int
    var inputTokens: Int
    var outputTokens: Int
    var totalTokens: Int
    var confirmedCostCNY: Decimal
    var unknownCount: Int
    enum CodingKeys: String, CodingKey {
        case requestCount = "request_count", inputTokens = "input_tokens", outputTokens = "output_tokens"
        case totalTokens = "total_tokens", confirmedCostCNY = "confirmed_cost_cny", unknownCount = "unknown_count"
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requestCount = try c.decode(Int.self, forKey: .requestCount)
        inputTokens = try c.decode(Int.self, forKey: .inputTokens)
        outputTokens = try c.decode(Int.self, forKey: .outputTokens)
        totalTokens = try c.decode(Int.self, forKey: .totalTokens)
        unknownCount = try c.decode(Int.self, forKey: .unknownCount)
        if let text = try? c.decode(String.self, forKey: .confirmedCostCNY),
           let amount = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) {
            confirmedCostCNY = amount
        } else { confirmedCostCNY = try c.decode(Decimal.self, forKey: .confirmedCostCNY) }
    }
}

struct AccountReferral: Decodable, Equatable, Sendable {
    let code: String
    let inviterHint: String?
    let rewardAmount: Int?
    let creditedAmount: Int?
    enum CodingKeys: String, CodingKey {
        case code, inviterHint = "inviter_hint", rewardAmount = "reward_amount", creditedAmount = "credited_amount"
    }
}

struct TokenReceipt: Decodable, Identifiable, Sendable {
    let id: UUID
    let source: String
    let peerHint: String?
    let amount: Int
    let createdAt: String
    enum CodingKeys: String, CodingKey { case id, source, amount, peerHint = "peer_hint", createdAt = "created_at" }

    var title: String {
        switch source {
        case "welcome": return L10n.text("新用户赠送额度", "Welcome allowance")
        case "referrer":
            if let peerHint { return L10n.text("邀请好友 · \(peerHint) 获赠", "Invited friend · \(peerHint)") }
            return L10n.text("邀请好友获赠", "Friend invitation reward")
        case "referee":
            if let peerHint { return L10n.text("接受好友 \(peerHint) 邀请", "Accepted invitation from \(peerHint)") }
            return L10n.text("接受好友邀请", "Accepted a friend’s invitation")
        case "operations": return L10n.text("运营赠送", "Promotional allowance")
        case "purchase": return L10n.text("购买补充额度", "Allowance purchase")
        default: return L10n.text("赠送额度", "Complimentary allowance")
        }
    }

    var date: Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(createdAt))
        ?? (try? Date.ISO8601FormatStyle().parse(createdAt))
    }
}

struct TokenReceiptPage: Decodable, Sendable {
    let next: String?
    let results: [TokenReceipt]
}

struct AccountProductCatalog: Decodable, Sendable {
    struct Price: Decodable, Sendable {
        var storefront: String
        var currency: String
        var priceMilliunits: Decimal
        enum CodingKeys: String, CodingKey { case storefront, currency, priceMilliunits = "price_milliunits" }
    }
    enum Pricing: Sendable {
        case configured(Price)
        case storeKit

        func accepts(price: Decimal, currency: String) -> Bool {
            guard AccountProductCatalog.isCurrency(currency), price > 0, price <= 1_000_000_000 else { return false }
            let milliunits = price * 1000
            guard AccountProductCatalog.isValidMilliunits(milliunits) else { return false }
            switch self {
            case .configured(let approved):
                return currency == approved.currency && milliunits == approved.priceMilliunits
            case .storeKit: return true
            }
        }
    }

    private static func isThreeLetterCode(_ code: String) -> Bool {
        code.utf8.count == 3 && code.utf8.allSatisfy { (65...90).contains($0) }
    }

    static func isStorefront(_ code: String) -> Bool {
        isThreeLetterCode(code) && code != "XXX" && code != "ZZZ"
    }

    private static func isCurrency(_ code: String) -> Bool {
        isThreeLetterCode(code) && code != "XXX" && code != "XTS"
    }

    private static func isValidMilliunits(_ value: Decimal) -> Bool {
        guard !value.isNaN, value > 0, value <= 1_000_000_000_000 else { return false }
        var amount = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &amount, 0, .plain)
        return rounded == value
    }

    static func isLegacyStorefront(_ code: String) -> Bool { code == "CHN" || code == "USA" }

    struct Item: Decodable, Sendable {
        var productID: String
        var name: String
        var currency: String
        var priceMilliunits: Decimal
        var credits: Int?
        var prices: [Price]?
        private let configuredStorefronts: Set<String>?

        enum CodingKeys: String, CodingKey {
            case productID = "product_id", name, currency, credits, prices, priceMilliunits = "price_milliunits"
            case storeKitLocalPricing = "storekit_local_pricing", configuredStorefronts = "configured_storefronts"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            productID = try values.decode(String.self, forKey: .productID)
            name = try values.decode(String.self, forKey: .name)
            currency = try values.decode(String.self, forKey: .currency)
            priceMilliunits = try values.decode(Decimal.self, forKey: .priceMilliunits)
            credits = try values.decodeIfPresent(Int.self, forKey: .credits)
            prices = values.contains(.prices) ? try values.decode([Price].self, forKey: .prices) : nil
            // Both capability fields are required. Historical managed regions stay managed
            // even when their current quote was removed and no longer appears in prices.
            if (try? values.decode(Bool.self, forKey: .storeKitLocalPricing)) == true,
               let regions = try? values.decode([String].self, forKey: .configuredStorefronts),
               regions.contains("CHN"), regions.contains("USA"), regions.allSatisfy(AccountProductCatalog.isStorefront) {
                configuredStorefronts = Set(regions)
            } else {
                configuredStorefronts = nil
            }
        }

        func pricing(for storefront: String) -> Pricing? {
            guard AccountProductCatalog.isStorefront(storefront) else { return nil }
            let legacy = AccountProductCatalog.isLegacyStorefront(storefront)
            if !legacy && (configuredStorefronts == nil || prices?.isEmpty != false || (credits ?? 0) <= 0) { return nil }
            let matches: [Price]
            if let prices {
                matches = prices.filter { $0.storefront == storefront }
            } else if storefront == "CHN" {
                matches = [Price(storefront: storefront, currency: currency, priceMilliunits: priceMilliunits)]
            } else { return nil }
            if matches.isEmpty, !legacy, configuredStorefronts?.contains(storefront) == false { return .storeKit }
            guard matches.count == 1, let price = matches.first,
                  AccountProductCatalog.isCurrency(price.currency), AccountProductCatalog.isValidMilliunits(price.priceMilliunits),
                  storefront != "CHN" || price.currency == "CNY",
                  storefront != "USA" || price.currency == "USD" else { return nil }
            return .configured(price)
        }
    }
    var products: [Item]
}

struct ApplePurchaseConfirmation: Decodable, Sendable {
    var transactionID: String
    var status: String
    var wallet: AccountWallet
    enum CodingKeys: String, CodingKey { case transactionID = "transaction_id", status, wallet }
    var isResolved: Bool { status == "credited" || status == "refunded" }
}

struct AITaskAdmission: Decodable, Sendable {
    var taskID: UUID
    var state: String
    var admissionToken: String
    enum CodingKeys: String, CodingKey { case taskID = "task_id", state, admissionToken = "admission_token" }
}

enum AccountAPIError: Error, LocalizedError, Equatable {
    case unauthorized, unavailable, invalidResponse, storage, staleSession
    case server(status: Int, code: String)
    var status: Int? {
        if case .server(let status, _) = self { return status }
        return self == .unauthorized ? 401 : nil
    }
    var errorDescription: String? {
        switch self {
        case .unauthorized: L10n.text("登录已失效，请重新使用 Apple 登录。", "Your session expired. Sign in with Apple again.")
        case .storage: L10n.text("无法安全保存或清理登录信息，请解锁设备后重试。", "Your session could not be saved or cleared securely. Unlock your device and try again.")
        case .staleSession: L10n.text("账号状态已变化，请重试。", "Your account changed. Please try again.")
        case .invalidResponse: L10n.text("账号服务返回的信息不完整，请稍后重试。", "The account service returned an incomplete response. Try again later.")
        case .unavailable: L10n.text("账号服务暂时无法连接，请检查网络后重试。", "The account service is unavailable. Check your connection and try again.")
        case .server(let status, let code):
            // Only exact local status/code pairs can choose an actionable
            // description. Never display a server message or arbitrary code.
            switch (status, code) {
            case (400, "invalid_code"):
                L10n.text("邀请码无效，请核对后再试。", "Check the invitation code and try again.")
            case (400, "self_referral"):
                L10n.text("请输入好友的邀请码。", "Enter a friend’s invitation code.")
            case (409, "already_referred"):
                L10n.text("你已接受过好友邀请。", "You’ve already accepted an invitation.")
            case (409, "reward_amount_changed"):
                L10n.text("赠额已调整，请确认新额度后再领取。", "The reward has changed. Review the new amount before claiming.")
            case (403, "sandbox_proof_already_bound"):
                L10n.text("测试登录暂时受限。请稍后重试；若仍无法登录，请联系支持。", "Test sign-in is currently restricted. Try again later or contact support if the issue continues.")
            case (403, "sandbox_app_transaction_required"), (403, "sandbox_app_transaction_invalid"):
                L10n.text("App Store 凭据需要重新验证。请重新打开 App 后再尝试登录；若仍失败，请联系支持。", "Your App Store credentials need to be verified again. Reopen the app and try signing in again, or contact support if it continues.")
            case (403, "sandbox_account_not_allowed"), (403, "sandbox_review_access_disabled"):
                L10n.text("测试登录暂未开放。请稍后重试或联系支持。", "Test sign-in is not available yet. Try again later or contact support.")
            case (403, "sandbox_review_invite_invalid"):
                L10n.text("测试访问凭据已失效。请重新打开 App 后输入有效凭据。", "This test access code is no longer valid. Reopen the app and enter a valid code.")
            case (403, "account_disabled"):
                L10n.text("此账号已停用，请联系支持。", "This account has been disabled. Please contact support.")
            case (503, "apple_unavailable"), (503, "apple_exchange_unavailable"),
                 (503, "apple_credentials_missing"), (503, "apple_credentials_invalid"),
                 (503, "apple_encryption_unavailable"), (503, "quota_setup_unavailable"),
                 (503, "sandbox_not_configured"), (503, "sandbox_proof_not_configured"),
                 (503, "sandbox_proof_unavailable"):
                L10n.text("登录服务暂时不可用，请稍后重试。", "The sign-in service is temporarily unavailable. Please try again later.")
            default:
                if status == 429 { L10n.text("操作较频繁，请稍后再试。", "Too many attempts. Please try again shortly.") }
                else { L10n.text("账号服务暂时不可用，请稍后重试。", "The account service is temporarily unavailable. Try again later.") }
            }
        }
    }
}

/// Kept internal to the challenge flow so the account UI can await network access.
struct AppleSignInChallengeConnectivityError: Error { }

/// Account services and the public starter-question catalog. User conversations and profiles stay outside this API.
actor AccountAPI {
    static var baseURL: URL { ServiceEnvironment.current.baseURL }
    private static let referralHeaders = ["X-Referral-Reward-Version": "1"]
    private static let appVersionHeaders: [String: String] = {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              !version.isEmpty, !build.isEmpty else { return [:] }
        return ["X-App-Version": version, "X-App-Build": build]
    }()
    private let session: URLSession
    private let challengeSession: URLSession
    private let requestBaseURL: URL
    private let appTransactionJWS: String?
    private let sandboxReviewInvite: String?
    init(configuration: URLSessionConfiguration = .ephemeral, context: AppServiceContext? = nil) {
        let selected = context ?? AppServiceContextStore.process.requireContext()
        requestBaseURL = selected.environment.baseURL; appTransactionJWS = selected.appleLoginProof
        sandboxReviewInvite = selected.sandboxReviewInvite
        configuration.urlCache = nil; configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 45
        session = URLSession(configuration: configuration)
        // Only the initial challenge should hold a user action while the OS
        // resolves connectivity. Keep the behavior of all other requests.
        let challengeConfiguration = configuration.copy() as! URLSessionConfiguration
        challengeConfiguration.waitsForConnectivity = true
        challengeConfiguration.timeoutIntervalForResource = 30
        challengeSession = URLSession(configuration: challengeConfiguration)
    }
    func challenge(reportConnectivityFailure: Bool = false) async throws -> AppleLoginChallenge {
        try await decode("auth/apple/challenge/", method: "POST", body: [String: String](),
                         requestSession: challengeSession, reportConnectivityFailure: reportConnectivityFailure)
    }
    func signIn(challengeID: String, identityToken: String, authorizationCode: String, fullName: String?) async throws -> AccountTokenResponse {
        var body = ["challenge_id": challengeID, "identity_token": identityToken, "authorization_code": authorizationCode]
        if let fullName, !fullName.isEmpty { body["full_name"] = String(fullName.prefix(256)) }
        if let appTransactionJWS { body["app_transaction_jws"] = appTransactionJWS }
        if let sandboxReviewInvite { body["sandbox_review_invite"] = sandboxReviewInvite }
        return try await decode("auth/apple/", method: "POST", body: body, headers: Self.appVersionHeaders)
    }
    func refresh(_ token: String) async throws -> AccountTokenResponse {
        try await decode("auth/refresh/", method: "POST", body: ["refresh_token": token], headers: Self.appVersionHeaders)
    }
    func homeQuestions() async throws -> [HomeQuestion] {
        let response: HomeQuestionCatalog = try await decode("home/questions/")
        return response.questions
    }
    func user(token: String) async throws -> AccountUser {
        try await decode("me/", token: token, headers: Self.appVersionHeaders)
    }
    func wallet(token: String) async throws -> AccountWallet { try await decode("wallet/", token: token) }
    func usage(token: String) async throws -> AccountUsageSummary { try await decode("usage/summary/", token: token) }
    func referral(token: String) async throws -> AccountReferral {
        try await decode("referrals/me/", token: token, headers: Self.referralHeaders)
    }
    func redeemReferral(_ code: String, token: String, expectedRewardAmount: Int? = nil) async throws -> AccountReferral {
        struct Redemption: Encodable {
            let code: String
            let expectedRewardAmount: Int?
            enum CodingKeys: String, CodingKey { case code, expectedRewardAmount = "expected_reward_amount" }
        }
        return try await decode("referrals/redeem/", method: "POST", token: token,
                                body: Redemption(code: code, expectedRewardAmount: expectedRewardAmount), headers: Self.referralHeaders)
    }
    func receipts(page: Int, token: String) async throws -> TokenReceiptPage {
        try await decode("wallet/receipts/", token: token, queryItems: [URLQueryItem(name: "page", value: String(page))])
    }
    func products(token: String) async throws -> AccountProductCatalog { try await decode("products/", token: token) }
    func verifyApplePurchase(transactionID: String, environment: String?, token: String) async throws -> ApplePurchaseConfirmation {
        var body = ["transaction_id": transactionID]
        if let environment { body["environment"] = environment }
        return try await decode("purchases/apple/verify/", method: "POST", token: token, body: body)
    }
    func startAITask(_ id: UUID, token: String) async throws -> AITaskAdmission {
        try await decode("ai/tasks/start/", method: "POST", token: token, body: ["task_id": id.uuidString.lowercased()])
    }
    func endAITask(_ id: UUID, status: String, admissionToken: String, token: String) async throws {
        _ = try await send("ai/tasks/\(id.uuidString.lowercased())/end/", method: "POST", token: token,
            body: ["status": status], headers: ["X-Task-Token": admissionToken])
    }
    func logout(accessToken: String, refreshToken: String) async throws {
        _ = try await send("auth/logout/", method: "POST", token: accessToken, body: ["refresh_token": refreshToken])
    }
    func syncGiftPushInstallation(_ registration: GiftPushRegistration, token: String) async throws {
        _ = try await send("push/installation/", method: "PUT", token: token, body: registration)
    }
    func deleteUser(token: String) async throws { _ = try await send("me/", method: "DELETE", token: token) }
    private func decode<T: Decodable>(_ path: String, method: String = "GET", token: String? = nil,
                                     body: (any Encodable)? = nil, headers: [String: String] = [:], requestSession: URLSession? = nil,
                                     reportConnectivityFailure: Bool = false, queryItems: [URLQueryItem] = []) async throws -> T {
        let data = try await send(path, method: method, token: token, body: body, headers: headers, requestSession: requestSession,
                                  reportConnectivityFailure: reportConnectivityFailure, queryItems: queryItems)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw AccountAPIError.invalidResponse }
    }
    private func send(_ path: String, method: String, token: String? = nil, body: (any Encodable)? = nil,
                      headers: [String: String] = [:], requestSession: URLSession? = nil,
                      reportConnectivityFailure: Bool = false, queryItems: [URLQueryItem] = []) async throws -> Data {
        var url = requestBaseURL.appendingPathComponent(path)
        if !queryItems.isEmpty { url.append(queryItems: queryItems) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data; let response: URLResponse
        do { (data, response) = try await (requestSession ?? session).data(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where requestSession != nil && error.code == .cancelled { throw CancellationError() }
        catch let error as URLError where reportConnectivityFailure {
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed, .networkConnectionLost:
                throw AppleSignInChallengeConnectivityError()
            default:
                throw AccountAPIError.unavailable
            }
        }
        catch { throw AccountAPIError.unavailable }
        guard let http = response as? HTTPURLResponse, data.count <= 1_000_000 else { throw AccountAPIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw AccountAPIError.unauthorized }
            struct Failure: Decodable { struct Detail: Decodable { var code: String }; var error: Detail }
            let code = (try? JSONDecoder().decode(Failure.self, from: data))?.error.code ?? "unavailable"
            throw AccountAPIError.server(status: http.statusCode, code: code)
        }
        return data
    }
}
