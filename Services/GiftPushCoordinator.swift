import Security
import Combine
import UIKit
import UserNotifications

extension Notification.Name {
    static let giftReceiptArrived = Notification.Name("BlindOracle.giftReceiptArrived")
}

struct GiftPushRegistration: Encodable {
    let installationID: UUID
    let deviceToken: String?
    let apnsEnvironment: String
    let language: AppLanguage

    private enum CodingKeys: String, CodingKey {
        case installationID = "installation_id"
        case deviceToken = "device_token"
        case apnsEnvironment = "apns_environment"
        case language
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(installationID.uuidString.lowercased(), forKey: .installationID)
        try values.encode(deviceToken, forKey: .deviceToken)
        try values.encode(apnsEnvironment, forKey: .apnsEnvironment)
        try values.encode(language, forKey: .language)
    }
}

struct GiftReceiptNotification: Equatable {
    let accountID: UUID
    let entryID: UUID?

    init?(payload: [AnyHashable: Any]) {
        guard payload["kind"] as? String == "gift_arrival",
              let account = payload["account_id"] as? String, let id = UUID(uuidString: account) else { return nil }
        accountID = id
        entryID = (payload["entry_id"] as? String).flatMap(UUID.init(uuidString:))
    }
}

@MainActor
final class GiftPushCoordinator: NSObject, ObservableObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @Published private(set) var openedReceipt: GiftReceiptNotification?

    private let center = UNUserNotificationCenter.current()
    private weak var activeAccount: AccountStore?
    private var activeAccountID: UUID?
    private var language: AppLanguage = .simplifiedChinese
    private var acceptsNotifications = false
    private var lastDisabledAccountID: UUID?
    private var pendingRegistration: (value: GiftPushRegistration, accountID: UUID)?
    private var sendingRegistration = false
    private var isRequestingAuthorization = false

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        center.delegate = self
        return true
    }

    func refresh(account: AccountStore, language: AppLanguage) async {
        guard account.canAccessMain, let accountID = account.user.flatMap({ UUID(uuidString: $0.id) }) else { return }
        let settings = await center.notificationSettings()
        guard !Task.isCancelled, account.canAccessMain,
              account.user.flatMap({ UUID(uuidString: $0.id) }) == accountID else { return }

        activeAccount = account
        activeAccountID = accountID
        self.language = language

        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            acceptsNotifications = true
            lastDisabledAccountID = nil
            UIApplication.shared.registerForRemoteNotifications()
        case .notDetermined:
            acceptsNotifications = false
            if lastDisabledAccountID != accountID { setRegistration(token: nil) }
            if !isRequestingAuthorization {
                // The system prompt can make the scene inactive and cancel its refresh task.
                Task { await requestAuthorization() }
            }
        default:
            acceptsNotifications = false
            disableDeliveryOnDevice()
            if lastDisabledAccountID != accountID { setRegistration(token: nil) }
        }
    }

    private func requestAuthorization() async {
        guard !isRequestingAuthorization, activeAccount?.canAccessMain == true,
              UIApplication.shared.applicationState == .active else { return }
        isRequestingAuthorization = true
        defer { isRequestingAuthorization = false }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        if let account = activeAccount {
            await refresh(account: account, language: language)
        }
    }

    func signedOut() {
        acceptsNotifications = false
        activeAccount = nil
        activeAccountID = nil
        lastDisabledAccountID = nil
        pendingRegistration = nil
        disableDeliveryOnDevice()
    }

    private func disableDeliveryOnDevice() {
        if UIApplication.shared.isRegisteredForRemoteNotifications {
            UIApplication.shared.unregisterForRemoteNotifications()
        }
        center.removeAllDeliveredNotifications()
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        guard acceptsNotifications, !deviceToken.isEmpty else { return }
        setRegistration(token: deviceToken.map { String(format: "%02x", $0) }.joined())
    }

    private func setRegistration(token: String?) {
        guard let accountID = activeAccountID,
              let environment = Bundle.main.object(forInfoDictionaryKey: "OracleAPNsEnvironment") as? String,
              environment == "development" || environment == "production",
              let installationID = Self.installationID(createIfMissing: token != nil) else { return }
        let value = GiftPushRegistration(installationID: installationID, deviceToken: token,
                                         apnsEnvironment: environment, language: language)
        pendingRegistration = (value, accountID)
        guard !sendingRegistration else { return }
        sendingRegistration = true
        Task { await sendPendingRegistration() }
    }

    private func sendPendingRegistration() async {
        defer { sendingRegistration = false }
        while let (registration, accountID) = pendingRegistration {
            pendingRegistration = nil
            guard activeAccountID == accountID, let account = activeAccount else { continue }
            do {
                try await account.syncGiftPushInstallation(registration, accountID: accountID)
                if registration.deviceToken == nil, activeAccountID == accountID, !acceptsNotifications {
                    lastDisabledAccountID = accountID
                }
            } catch {
                // Recheck authorization and request a fresh device token on the next foreground event.
            }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        guard acceptsNotifications, let target = GiftReceiptNotification(payload: notification.request.content.userInfo),
              target.accountID == activeAccountID,
              activeAccount?.canAccessMain == true else { return [] }
        NotificationCenter.default.post(name: .giftReceiptArrived, object: target)
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        openedReceipt = GiftReceiptNotification(payload: response.notification.request.content.userInfo)
    }

    func consumeOpen(for accountID: String?) -> GiftReceiptNotification? {
        guard let target = openedReceipt, let accountID else { return nil }
        openedReceipt = nil
        return UUID(uuidString: accountID) == target.accountID ? target : nil
    }

    /// A UUID local to this device avoids sharing an installation across restored backups.
    private static func installationID(createIfMissing: Bool) -> UUID? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.lihao.BlindOracle.giftPush",
            kSecAttrAccount as String: "installation"
        ]
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, let string = String(data: data, encoding: .utf8) {
            return UUID(uuidString: string)
        }
        guard status == errSecItemNotFound, createIfMissing else { return nil }
        let id = UUID()
        var item = query
        item[kSecValueData as String] = Data(id.uuidString.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess ? id : nil
    }
}
