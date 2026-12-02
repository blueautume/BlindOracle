import Combine
import CryptoKit
import Foundation
import Network
import UIKit

/// An immutable version of one device's local library, in the signed-in user's private iCloud container.
@MainActor final class HistoryCloudBackup: ObservableObject {
    struct Snapshot: Identifiable, Equatable, Sendable {
        let id: String
        let date: Date
        let deviceName: String
        let conversationCount: Int
        let profileCount: Int
        let readingCount: Int
        let deviceID: String
        fileprivate let fingerprint: String

        fileprivate init?(filename: String, owner: String) {
            guard filename.hasSuffix(".bohistory") else { return nil }
            let fields = String(filename.dropLast(".bohistory".count)).components(separatedBy: "~")
            guard fields.count == 9, fields[0] == "v1", fields[1] == String(owner.prefix(20)),
                  let millis = Int64(fields[2]), millis > 0,
                  UUID(uuidString: fields[3]) != nil,
                  let chats = Int(fields[4]), chats >= 0,
                  let people = Int(fields[5]), people >= 0,
                  let readings = Int(fields[6]), readings >= 0,
                  let labelData = Data(base64Encoded: fields[7].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")),
                  let label = String(data: labelData, encoding: .utf8),
                  fields[8].count == 64, fields[8].allSatisfy({ "0123456789abcdef".contains($0) }) else { return nil }
            id = filename
            date = Date(timeIntervalSince1970: Double(millis) / 1000)
            deviceID = fields[3]
            deviceName = label + " · " + fields[3].prefix(4)
            conversationCount = chats; profileCount = people; readingCount = readings
            fingerprint = fields[8]
        }

        fileprivate static func make(_ backup: HistoryBackup, fingerprint: String, owner: String, deviceID: String, deviceName: String) throws -> Self {
            var label = ""
            for character in deviceName {
                guard label.utf8.count + String(character).utf8.count <= 36 else { break }
                label.append(character)
            }
            if label.isEmpty { label = "iOS" }
            let encodedName = Data(label.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            let filename = ["v1", String(owner.prefix(20)), String(Int64(backup.date.timeIntervalSince1970 * 1000)),
                            deviceID, String(backup.conversationCount), String(backup.profileCount), String(backup.readingCount),
                            encodedName, fingerprint].joined(separator: "~") + ".bohistory"
            guard filename.utf8.count <= 255, let version = Self(filename: filename, owner: owner) else { throw BackupFailure.invalid }
            return version
        }
    }

    struct RestorePoint: Identifiable {
        let snapshot: Snapshot
        let slots: [HistoryBackupRetention.Slot]
        var id: String { snapshot.id }
    }

    var restorePoints: [RestorePoint] {
        let now = Date()
        var points: [RestorePoint] = []
        for versions in Dictionary(grouping: snapshots, by: \.deviceID).values {
            let byDate = Self.versionsByDate(versions)
            let selected = HistoryBackupRetention.plan(Array(byDate.keys), asOf: now).datesBySlot
            for version in byDate.values {
                let slots = HistoryBackupRetention.Slot.allCases.filter { selected[$0] == version.date }
                if !slots.isEmpty { points.append(RestorePoint(snapshot: version, slots: slots)) }
            }
        }
        return points.sorted { lhs, rhs in
            if lhs.snapshot.date == rhs.snapshot.date { return lhs.id > rhs.id }
            return lhs.snapshot.date > rhs.snapshot.date
        }
    }

    private static func versionsByDate(_ versions: [Snapshot]) -> [Date: Snapshot] {
        Dictionary(versions.map { ($0.date, $0) }, uniquingKeysWith: { $0.id > $1.id ? $0 : $1 })
    }

    @Published private(set) var isEnabled = false
    @Published private(set) var isBusy = false
    @Published private(set) var isAvailable = false
    @Published private(set) var statusText = ""
    @Published private(set) var snapshots: [Snapshot] = []

    let isSupported: Bool
    private weak var store: OracleStore?
    private var ownerID: String?
    private var scope: BackupScope?
    private var generation = UUID()
    private var changeTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var discoveryTask: Task<Void, Never>?
    private var identityObserver: AnyCancellable?
    private var dirty = false
    private var retryUpload = false
    private var lastAttempt: Date?
    private let defaults: UserDefaults
    private let fixtureRoot: URL?
    private let fixtureUploadStatus: @Sendable (URL) -> Bool
    private let deviceID: String
    private let network = NWPathMonitor()
    private var consentKey: String? { scope.map { "oracle.historyBackup.consent.v1." + $0.owner } }

    convenience init(isSupported: Bool = true) {
        let args = ProcessInfo.processInfo.arguments
        #if DEBUG
        if args.contains("--ui-testing-local") && args.contains("--ui-testing-history-cloud") {
            let unique = UUID().uuidString
            let runID = ProcessInfo.processInfo.environment["ORACLE_UITEST_CLOUD_RUN_ID"].flatMap(UUID.init(uuidString:))?.uuidString ?? unique
            self.init(isSupported: isSupported, fixtureRoot: FileManager.default.temporaryDirectory.appendingPathComponent("CloudFixture-" + runID),
                      defaults: UserDefaults(suiteName: "oracle.cloud-fixture." + unique)!)
            return
        }
        #endif
        self.init(isSupported: isSupported, fixtureRoot: nil, defaults: .standard)
    }

    #if DEBUG
    convenience init(testCloudDirectory: URL, defaults: UserDefaults, isUploadConfirmed: @escaping @Sendable (URL) -> Bool = { _ in true }) {
        self.init(isSupported: true, fixtureRoot: testCloudDirectory, defaults: defaults, fixtureUploadStatus: isUploadConfirmed)
    }
    #endif

    private init(isSupported: Bool, fixtureRoot: URL?, defaults: UserDefaults, fixtureUploadStatus: @escaping @Sendable (URL) -> Bool = { _ in true }) {
        self.isSupported = isSupported
        self.fixtureRoot = fixtureRoot
        self.fixtureUploadStatus = fixtureUploadStatus
        self.defaults = defaults
        let deviceKey = "oracle.historyBackup.installID.v1"
        if let stored = defaults.string(forKey: deviceKey), UUID(uuidString: stored) != nil { deviceID = stored }
        else { deviceID = UUID().uuidString; defaults.set(deviceID, forKey: deviceKey) }
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                if let self, self.isEnabled, self.retryUpload { self.localHistoryChanged() }
            }
        }
        network.start(queue: DispatchQueue(label: "oracle.history-backup.network"))
        identityObserver = NotificationCenter.default.publisher(for: .NSUbiquityIdentityDidChange)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.fixtureRoot == nil else { return }
                    if let owner = self.defaults.string(forKey: "oracle.historyBackup.lastOwner.v1") {
                        let key = "oracle.historyBackup.consent.v1." + owner
                        if let data = self.defaults.data(forKey: key),
                           !BackupScope.matchesConsent(data, identity: FileManager.default.ubiquityIdentityToken) {
                            self.defaults.removeObject(forKey: key)
                        }
                    }
                    guard let ownerID = self.ownerID, let store = self.store,
                          self.scope?.hasCurrentIdentity != true else { return }
                    if let key = self.consentKey { self.defaults.removeObject(forKey: key) }
                    self.deactivate()
                    await self.configure(ownerID: ownerID, store: store)
                }
            }
    }

    deinit { network.cancel() }

    func configure(ownerID: String?, store: OracleStore) async {
        guard isSupported, let ownerID, !ownerID.isEmpty else { deactivate(); return }
        if self.ownerID == ownerID, self.store === store, let scope, scope.hasCurrentIdentity {
            if !isBusy { await refresh() }
            return
        }
        if self.ownerID == ownerID, scope?.hasCurrentIdentity == false, let key = consentKey { defaults.removeObject(forKey: key) }
        deactivate()
        self.ownerID = ownerID; self.store = store
        let revision = generation
        let owner = SHA256.hash(data: Data(ownerID.utf8)).map { String(format: "%02x", $0) }.joined()
        let lastOwnerKey = "oracle.historyBackup.lastOwner.v1"
        let keyPrefix = "oracle.historyBackup.consent.v1."
        if let previous = defaults.string(forKey: lastOwnerKey), previous != owner {
            // The existing local vault is shared on this device. A previously enabled account needs fresh consent
            // after anyone else signs in, even if that intervening account never enabled backup.
            defaults.removeObject(forKey: keyPrefix + previous)
            defaults.removeObject(forKey: keyPrefix + owner)
        }
        defaults.set(owner, forKey: lastOwnerKey)
        let fixture = fixtureRoot
        if fixture == nil, FileManager.default.ubiquityIdentityToken == nil { defaults.removeObject(forKey: keyPrefix + owner) }
        statusText = L10n.text("正在检查 iCloud…", "Checking iCloud…")
        isBusy = true
        let uploadStatus = fixtureUploadStatus
        let resolved = await Task.detached(priority: .utility) {
            BackupScope.resolve(owner: owner, fixture: fixture, isUploadConfirmed: uploadStatus)
        }.value
        guard generation == revision else { resolved?.invalidate(); return }
        isBusy = false
        guard let resolved, resolved.hasCurrentIdentity else {
            statusText = L10n.text("iCloud 云盘不可用。请检查系统 iCloud 设置后重试。", "iCloud Drive is unavailable. Check your iCloud settings and try again.")
            return
        }
        scope = resolved; isAvailable = true
        if let key = consentKey, let data = defaults.data(forKey: key) {
            isEnabled = resolved.matchesConsent(data)
            if !isEnabled { defaults.removeObject(forKey: key) }
        }
        await refresh()
        guard generation == revision else { return }
        if isEnabled { localHistoryChanged() }
        if snapshots.isEmpty && fixture == nil { retryDiscovery() }
    }

    private func retryDiscovery() {
        discoveryTask?.cancel()
        discoveryTask = Task { [weak self] in
            // Spotlight can finish the initial gathering before iCloud learns about older remote versions.
            for seconds in [5, 15, 45] {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard let self, self.snapshots.isEmpty else { return }
                await self.refresh()
            }
        }
    }

    func deactivate() {
        scope?.invalidate()
        discoveryTask?.cancel(); discoveryTask = nil
        generation = UUID()
        changeTask?.cancel(); changeTask = nil
        checkTask?.cancel(); checkTask = nil
        scope = nil; store = nil; ownerID = nil
        isEnabled = false; isBusy = false; isAvailable = false
        dirty = false; retryUpload = false; lastAttempt = nil; snapshots = []; statusText = ""
    }

    func localHistoryChanged() {
        guard isEnabled else { return }
        dirty = true
        // Bound work even when a long answer streams and the app checkpoints frequently.
        guard changeTask == nil else { return }
        let delay = max(8, 60 - (lastAttempt.map { Date().timeIntervalSince($0) } ?? 60))
        changeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            self.changeTask = nil
            if self.dirty && !self.isBusy { await self.backUpNow() }
        }
    }

    func refresh() async {
        guard let scope else {
            if !isBusy, let ownerID, let store { await configure(ownerID: ownerID, store: store) }
            return
        }
        let revision = generation
        await perform(in: scope) {
            _ = try await self.probe(scope)
            try self.check(scope, revision: revision)
            self.statusText = self.defaultStatus()
        }
        if isEnabled && retryUpload { localHistoryChanged() }
    }

    func enable() async {
        guard let scope, !isEnabled else { return }
        let revision = generation
        await perform(in: scope) {
            // Inspect the account's existing versions before recording consent or scheduling any writes.
            _ = try await self.probe(scope)
            try self.check(scope, revision: revision)
            try self.requireNetwork()
            let consent = try scope.serializedIdentity()
            guard let key = self.consentKey else { throw CancellationError() }
            self.defaults.set(consent, forKey: key)
            self.isEnabled = true
            self.statusText = self.defaultStatus()
            try await self.save(scope)
        }
    }

    func disable() {
        if let key = consentKey { defaults.removeObject(forKey: key) }
        scope?.cancelWrites()
        generation = UUID()
        isEnabled = false; isBusy = false; dirty = false; retryUpload = false; lastAttempt = nil
        changeTask?.cancel(); changeTask = nil
        checkTask?.cancel(); checkTask = nil
        statusText = L10n.text("已关闭自动备份，已有云端版本保留。", "Automatic backup is off. Your existing cloud backups are retained.")
    }

    func backUpNow() async {
        guard let scope, isEnabled else { return }
        await perform(in: scope) {
            #if DEBUG
            if self.fixtureRoot != nil && ProcessInfo.processInfo.arguments.contains("--ui-testing-history-cloud-layout") {
                try await Task.sleep(for: .seconds(8))
            }
            #endif
            try await self.save(scope)
        }
    }

    func restore(_ snapshot: Snapshot) async {
        guard let scope, snapshots.contains(snapshot) else { return }
        await perform(in: scope) {
            let revision = self.generation
            let backup = try await scope.read(snapshot)
            try self.check(scope, revision: revision)
            guard let store = self.store else { throw CancellationError() }
            try store.restoreHistoryBackup(backup)
            self.statusText = L10n.text("所选备份已合并到本机。", "The selected backup has been merged onto this device.")
        }
    }

    private func save(_ scope: BackupScope) async throws {
        try check(scope)
        guard isEnabled, let store else { throw CancellationError() }
        dirty = false; retryUpload = true; lastAttempt = Date()
        let revision = generation
        let files = try await probe(scope)
        try requireNetwork()
        let own = files.filter { $0.snapshot.deviceID == deviceID }
        if let newest = own.first, newest.snapshot.date > Date() { throw BackupFailure.deviceTime }
        let receiptKey = "oracle.historyBackup.awaitingRetention.v1." + scope.owner + "." + deviceID
        // Older builds could stage several files while iCloud was slow. Drain this installation's
        // queue before writing anything else. A retry captures the latest library from the store.
        let pending = own.filter { !$0.uploaded }
        if let waiting = pending.first { defaults.set(waiting.snapshot.id, forKey: receiptKey) }
        for file in pending {
            guard try await confirmUpload(file.snapshot, in: scope, revision: revision) else { return }
        }
        let backup = try store.makeHistoryBackup()
        guard !backup.isEmpty else {
            retryUpload = false
            statusText = L10n.text("本机没有可备份的记录，已有云端版本保留。", "There are no local records to back up. Existing cloud backups are retained.")
            return
        }
        // Finish the previous transfer's rotation before staging newer content. Otherwise a library
        // changing throughout slow uploads could accumulate confirmed versions without ever pruning.
        if let receipt = defaults.string(forKey: receiptKey),
           own.contains(where: { $0.snapshot.id == receipt }), let newest = own.first {
            try await prune(scope, revision: revision, preserving: newest.snapshot)
            try check(scope, revision: revision)
            defaults.removeObject(forKey: receiptKey)
        }
        let fingerprint = try await Task.detached(priority: .utility) { try backup.contentFingerprint() }.value
        try check(scope, revision: revision)
        if let version = own.first?.snapshot, version.fingerprint == fingerprint {
            retryUpload = false
            statusText = L10n.text("云端已保存本机当前记录。", "Your current local records are backed up in iCloud.")
            return
        }
        let version = try Snapshot.make(backup, fingerprint: fingerprint, owner: scope.owner, deviceID: deviceID, deviceName: UIDevice.current.name)
        let ticket = scope.writeTicket()
        try await Task.detached(priority: .utility) { try scope.write(backup.encoded(), as: version, ticket: ticket) }.value
        try check(scope, revision: revision)
        defaults.set(version.id, forKey: receiptKey)
        guard try await confirmUpload(version, in: scope, revision: revision) else { return }
        try await prune(scope, revision: revision, preserving: version)
        try check(scope, revision: revision)
        defaults.removeObject(forKey: receiptKey)
        retryUpload = false
        statusText = L10n.text("本机记录已备份到 iCloud。", "Your local records are backed up in iCloud.")
    }

    private func confirmUpload(_ version: Snapshot, in scope: BackupScope, revision: UUID) async throws -> Bool {
        let uploaded = try await scope.waitForUpload(version)
        try check(scope, revision: revision)
        if !uploaded {
            statusText = L10n.text("正在等待 iCloud 确认上传。", "Waiting for iCloud to confirm the upload.")
            scheduleUploadCheck()
            return false
        }
        // Update immediately using the confirmed resource status, even if the metadata index lags.
        var confirmed = snapshots.filter { $0.id != version.id }
        confirmed.append(version)
        snapshots = confirmed.sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
        return true
    }

    private func prune(_ scope: BackupScope, revision: UUID, preserving version: Snapshot) async throws {
        let own = snapshots.filter { $0.deviceID == deviceID }
        let now = Date()
        guard own.allSatisfy({ $0.date <= now }) else { throw BackupFailure.deviceTime }
        var byDate = Self.versionsByDate(own)
        byDate[version.date] = version
        let plan = HistoryBackupRetention.plan(Array(byDate.keys), asOf: now)
        var keep = Set(plan.retainedDates.compactMap { byDate[$0]?.id })
        keep.insert(version.id)
        let obsolete = own.filter { !keep.contains($0.id) }
        let ticket = scope.writeTicket()
        for old in obsolete {
            try check(scope, revision: revision)
            try await Task.detached(priority: .utility) { try scope.remove(old, ticket: ticket) }.value
            try check(scope, revision: revision)
            snapshots.removeAll { $0.id == old.id }
        }
    }

    private func scheduleUploadCheck() {
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            guard let self, self.isEnabled else { return }
            self.checkTask = nil
            if self.isBusy { self.localHistoryChanged() }
            else { await self.backUpNow() }
        }
    }

    private func requireNetwork() throws {
        if fixtureRoot == nil, network.currentPath.status != .satisfied { throw BackupFailure.offline }
    }

    private func check(_ expected: BackupScope, revision: UUID? = nil) throws {
        guard scope === expected, expected.hasCurrentIdentity, revision == nil || revision == generation else { throw CancellationError() }
    }

    private func probe(_ scope: BackupScope) async throws -> [BackupFile] {
        let revision = generation
        let discovered = try await scope.discover()
        try check(scope, revision: revision)
        snapshots = discovered.filter(\.uploaded).map(\.snapshot)
        return discovered
    }

    private func perform(in scope: BackupScope, _ work: () async throws -> Void) async {
        guard !isBusy else { return }
        let revision = generation
        isBusy = true
        do { try check(scope); try await work() }
        catch {
            if revision == generation {
                if !scope.hasCurrentIdentity {
                    if let key = consentKey { defaults.removeObject(forKey: key) }
                    let previousOwner = ownerID, previousStore = store
                    deactivate()
                    if let previousStore { await configure(ownerID: previousOwner, store: previousStore) }
                } else if !(error is CancellationError) {
                    statusText = BackupFailure.message(error)
                }
            }
        }
        if generation == revision {
            isBusy = false
            if dirty { localHistoryChanged() }
        }
    }

    private func defaultStatus() -> String {
        if fixtureRoot == nil, network.currentPath.status != .satisfied {
            return L10n.text("当前未联网，云端列表可能尚未更新。", "You are offline. The cloud backup list may be out of date.")
        }
        return isEnabled ? L10n.text("已开启自动备份。", "Automatic backup is on.")
            : L10n.text("自动备份已关闭。", "Automatic backup is off.")
    }
}

private struct BackupFile: Sendable {
    let snapshot: HistoryCloudBackup.Snapshot
    let uploaded: Bool
}

private enum BackupFailure: Error {
    case unavailable, offline, pendingDownload, invalid, deviceTime
    static func message(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSUbiquitousFileNotUploadedDueToQuotaError {
            return L10n.text("iCloud 空间不足。请释放空间后重试。", "iCloud storage is full. Free some space and try again.")
        }
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError {
            return L10n.text("设备空间不足。请释放空间后重试。", "Your device is low on storage. Free some space and try again.")
        }
        switch error as? Self {
        case .deviceTime: return L10n.text("设备时间早于已有备份，请检查系统日期与时间后重试。", "Your device time is earlier than an existing backup. Check the system date and time, then retry.")
        case .offline: return L10n.text("当前未联网。请联网后重试备份。", "You are offline. Reconnect to try the backup again.")
        case .pendingDownload: return L10n.text("正在等待 iCloud 下载所选备份。请联网后重试。", "Waiting for iCloud to download this backup. Reconnect and try again.")
        case .invalid: return L10n.text("备份文件校验失败，无法恢复。", "This backup failed verification and could not be restored.")
        case .unavailable: return L10n.text("暂时无法获取 iCloud 备份列表，请稍后重试。", "The iCloud backup list is unavailable. Try again later.")
        case nil: return L10n.text("未能完成备份操作，请稍后重试。", "The backup operation could not be completed. Try again later.") + "\n" + ns.localizedDescription
        }
    }
}

/// The token and directory travel together. Queued writes recheck both consent and identity inside file coordination.
private final class BackupScope: @unchecked Sendable {
    let owner: String
    let directory: URL
    private let fixtureUploadStatus: (@Sendable (URL) -> Bool)?
    var fixture: Bool { fixtureUploadStatus != nil }
    private let identity: NSObjectProtocol
    private let lock = NSLock()
    private var active = true
    private var ticket = UUID()

    init(owner: String, container: URL, identity: NSObjectProtocol, fixtureUploadStatus: (@Sendable (URL) -> Bool)? = nil) {
        self.owner = owner
        self.directory = container.appendingPathComponent("HistoryBackups/v1/" + owner, isDirectory: true)
        self.identity = identity
        self.fixtureUploadStatus = fixtureUploadStatus
    }

    static func resolve(owner: String, fixture: URL?, isUploadConfirmed: @escaping @Sendable (URL) -> Bool) -> BackupScope? {
        if let fixture { return BackupScope(owner: owner, container: fixture, identity: fixture.path as NSString, fixtureUploadStatus: isUploadConfirmed) }
        let manager = FileManager.default
        guard let current = manager.ubiquityIdentityToken,
              let container = manager.url(forUbiquityContainerIdentifier: "iCloud.com.lihao.BlindOracle"),
              current.isEqual(manager.ubiquityIdentityToken) else { return nil }
        return BackupScope(owner: owner, container: container, identity: current)
    }

    var hasCurrentIdentity: Bool {
        lock.withLock { active } && (fixture || identity.isEqual(FileManager.default.ubiquityIdentityToken))
    }
    func invalidate() { lock.withLock { active = false; ticket = UUID() } }
    func cancelWrites() { lock.withLock { ticket = UUID() } }
    func writeTicket() -> UUID { lock.withLock { ticket } }
    private func checkWrite(_ expected: UUID) throws {
        try withWriteAuthorization(expected) {}
    }

    private func withWriteAuthorization(_ expected: UUID, _ mutation: () throws -> Void) throws {
        // Invalidation and publication serialize. After disable/logout returns, a queued version
        // cannot be made visible, even if its file coordinator only just granted access.
        try lock.withLock {
            guard active, ticket == expected,
                  fixture || identity.isEqual(FileManager.default.ubiquityIdentityToken) else { throw CancellationError() }
            try mutation()
        }
    }

    func serializedIdentity() throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: identity, requiringSecureCoding: false)
    }

    func matchesConsent(_ data: Data) -> Bool { Self.matchesConsent(data, identity: identity) }

    static func matchesConsent(_ data: Data, identity: NSObjectProtocol?) -> Bool {
        guard let identity, let decoder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return false }
        // FileManager's opaque identity token promises NSCoding, not NSSecureCoding.
        decoder.requiresSecureCoding = false
        defer { decoder.finishDecoding() }
        return identity.isEqual(decoder.decodeObject(forKey: NSKeyedArchiveRootObjectKey))
    }

    @MainActor func discover() async throws -> [BackupFile] {
        guard hasCurrentIdentity else { throw CancellationError() }
        if fixture {
            return try await Task.detached { try self.localEntries() }.value
        }
        // The local directory alone can be empty after a reinstall while the metadata index already has remote items.
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDataScope]
        query.predicate = NSPredicate(format: "%K BEGINSWITH %@", NSMetadataItemFSNameKey, "v1~" + owner.prefix(20) + "~")
        var finished = false
        let observation = NotificationCenter.default.publisher(for: .NSMetadataQueryDidFinishGathering, object: query)
            .receive(on: DispatchQueue.main).sink { _ in finished = true }
        defer { query.stop(); observation.cancel() }
        guard query.start() else { throw BackupFailure.unavailable }
        for _ in 0..<100 where !finished {
            guard hasCurrentIdentity else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(200))
        }
        guard finished else { throw BackupFailure.unavailable }
        query.disableUpdates()
        var files: [String: BackupFile] = [:]
        for index in 0..<query.resultCount {
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path == directory.standardizedFileURL.resolvingSymlinksInPath().path,
                  let version = HistoryCloudBackup.Snapshot(filename: url.lastPathComponent, owner: owner) else { continue }
            let uploaded = (item.value(forAttribute: NSMetadataUbiquitousItemIsUploadedKey) as? NSNumber)?.boolValue == true
                || (item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String) == NSMetadataUbiquitousItemDownloadingStatusNotDownloaded
            files[version.id] = BackupFile(snapshot: version, uploaded: uploaded)
        }
        let local = try await Task.detached(priority: .utility) { try self.localEntries() }.value
        for file in local where file.uploaded || files[file.snapshot.id] == nil { files[file.snapshot.id] = file }
        return files.values.sorted(by: Self.newest)
    }

    private static func newest(_ lhs: BackupFile, _ rhs: BackupFile) -> Bool {
        lhs.snapshot.date == rhs.snapshot.date ? lhs.snapshot.id > rhs.snapshot.id : lhs.snapshot.date > rhs.snapshot.date
    }

    private func localEntries() throws -> [BackupFile] {
        guard hasCurrentIdentity else { throw CancellationError() }
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) { return [] }
        return files.compactMap { url in
            guard let version = HistoryCloudBackup.Snapshot(filename: url.lastPathComponent, owner: owner) else { return nil }
            return BackupFile(snapshot: version, uploaded: (try? uploadStatus(url)) == true)
        }.sorted(by: Self.newest)
    }

    private func uploadStatus(_ url: URL) throws -> Bool {
        if let fixtureUploadStatus { return fixtureUploadStatus(url) }
        let values = try freshURL(url).resourceValues(forKeys: [.ubiquitousItemUploadingErrorKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemDownloadingStatusKey])
        if let error = values.ubiquitousItemUploadingError { throw error }
        return values.ubiquitousItemIsUploaded == true || values.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    private func freshURL(_ url: URL) -> URL {
        var refreshed = url
        refreshed.removeAllCachedResourceValues()
        return refreshed
    }

    func waitForUpload(_ snapshot: HistoryCloudBackup.Snapshot) async throws -> Bool {
        let url = directory.appendingPathComponent(snapshot.id)
        if let fixtureUploadStatus { return fixtureUploadStatus(url) }
        for _ in 0..<8 {
            guard hasCurrentIdentity else { throw CancellationError() }
            if try uploadStatus(url) { return true }
            try await Task.sleep(for: .seconds(1))
        }
        return false
    }

    func write(_ data: Data, as snapshot: HistoryCloudBackup.Snapshot, ticket: UUID) throws {
        try checkWrite(ticket)
        let manager = FileManager.default
        let staged = manager.temporaryDirectory.appendingPathComponent("history-cloud-upload-" + UUID().uuidString)
        defer { try? manager.removeItem(at: staged) }
        // Serialize the payload privately. Only the publication of a finished file needs the authorization lock.
        try data.write(to: staged, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try coordinatedWrite(directory, options: .forMerging) { folder in
            try self.withWriteAuthorization(ticket) {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }
        try coordinatedWrite(directory.appendingPathComponent(snapshot.id), options: []) { url in
            try self.withWriteAuthorization(ticket) {
                guard !manager.fileExists(atPath: url.path) else { return }
                try manager.moveItem(at: staged, to: url)
            }
        }
    }

    func remove(_ snapshot: HistoryCloudBackup.Snapshot, ticket: UUID) throws {
        try checkWrite(ticket)
        try coordinatedWrite(directory.appendingPathComponent(snapshot.id), options: .forDeleting) { url in
            try self.withWriteAuthorization(ticket) { try FileManager.default.removeItem(at: url) }
        }
    }

    private func coordinatedWrite(_ url: URL, options: NSFileCoordinator.WritingOptions, body: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &coordinationError) { target in
            result = Result { try body(target) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw BackupFailure.unavailable }
        try result.get()
    }

    func read(_ snapshot: HistoryCloudBackup.Snapshot) async throws -> HistoryBackup {
        let url = directory.appendingPathComponent(snapshot.id)
        if !fixture {
            guard hasCurrentIdentity else { throw CancellationError() }
            var ready = false
            var requested = false
            for _ in 0..<20 {
                guard hasCurrentIdentity else { throw CancellationError() }
                do {
                    let state = try freshURL(url).resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey])
                    if let error = state.ubiquitousItemDownloadingError { throw error }
                    if state.ubiquitousItemDownloadingStatus == .current || state.ubiquitousItemDownloadingStatus == .downloaded { ready = true; break }
                } catch let error as NSError where error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                    // A result can be indexed before its placeholder exists on this device.
                }
                if !requested {
                    do { try FileManager.default.startDownloadingUbiquitousItem(at: url); requested = true }
                    catch let error as NSError where error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) { }
                }
                try await Task.sleep(for: .seconds(1))
            }
            guard ready else { throw BackupFailure.pendingDownload }
        }
        guard hasCurrentIdentity else { throw CancellationError() }
        var coordinationError: NSError?
        var result: Result<HistoryBackup, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
            result = Result {
                guard self.hasCurrentIdentity else { throw CancellationError() }
                let backup = try HistoryBackup.decode(Data(contentsOf: source))
                guard backup.conversationCount == snapshot.conversationCount, backup.profileCount == snapshot.profileCount,
                      backup.readingCount == snapshot.readingCount, try backup.contentFingerprint() == snapshot.fingerprint else { throw BackupFailure.invalid }
                return backup
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw BackupFailure.unavailable }
        return try result.get()
    }
}
