import Foundation
import Darwin

/// Separate files deliberately keep permanent profiles outside conversation compression.
final class LocalVault {
    enum Scope: String {
        case standard = "BlindOracle"
        case sandboxReview = "BlindOracle-ReviewSandbox"
    }

    static let shared = LocalVault()
    static let sandbox = LocalVault(scope: .sandboxReview)

    static func forContext(_ context: AppServiceContext) -> LocalVault {
        context.source == .sandboxReview ? sandbox : shared
    }

    static func directory(in applicationSupport: URL, scope: Scope, uiTesting: Bool) -> URL {
        applicationSupport.appendingPathComponent(scope.rawValue + (uiTesting ? "-UITest" : ""), isDirectory: true)
    }

    let directory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let deletionDefaults: UserDefaults
    private var deletionDefaultsKey: String { "oracle.pendingAccountDeletion." + directory.lastPathComponent }
    private var deletionMarker: URL { directory.appendingPathExtension("account-deletion-pending") }
    var requiresAccountDeletionCleanup: Bool {
        deletionDefaults.bool(forKey: deletionDefaultsKey) || FileManager.default.fileExists(atPath: deletionMarker.path)
    }
    private var unreadableFiles: Set<String> = []
    private var recoveryCopies: [String: URL] = [:]
    init(directory: URL? = nil, deletionDefaults: UserDefaults = .standard, scope: Scope = .standard) {
        let uiTesting: Bool
        #if DEBUG
        uiTesting = ProcessInfo.processInfo.arguments.contains("--ui-testing-local")
        #else
        uiTesting = false
        #endif
        self.directory = directory ?? Self.directory(
            in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
            scope: scope, uiTesting: uiTesting
        )
        self.deletionDefaults = deletionDefaults
        #if DEBUG
        if uiTesting, ProcessInfo.processInfo.arguments.contains("--ui-testing-reset") { try? FileManager.default.removeItem(at: self.directory) }
        #endif
        encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        // A process interruption or protected file must never make deleted
        // profiles/history visible on the next launch. Reads remain blocked
        // until the entire app-owned directory has been removed successfully.
        if requiresAccountDeletionCleanup { try? completeAccountDeletionCleanup() }
        try? prepareLocalDirectory()
        if !requiresAccountDeletionCleanup {
            try? FileManager.default.removeItem(at: restoreStaging)
            try? finishCommittedRestore()
        }
    }
    private func prepareLocalDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var directoryURL = directory
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try directoryURL.setResourceValues(resourceValues)
    }

    func load<T: Decodable>(_ type: T.Type, from name: String, fallback: T) -> T {
        guard !requiresAccountDeletionCleanup else { return fallback }
        let url = recordURL(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return fallback }
        do {
            let original = try Data(contentsOf: url)
            if let migrated = RetiredMethodArchive.migrate(original, named: name),
               let value = try? decoder.decode(type, from: migrated) {
                try? write(migrated, to: url)
                return value
            }
            return try decoder.decode(type, from: original)
        }
        catch {
            // Preserve the unreadable original for recovery rather than silently replacing it.
            preserveRecoveryCopy(name)
            return fallback
        }
    }
    func save<T: Encodable>(_ value: T, as name: String) throws {
        guard !requiresAccountDeletionCleanup else { throw AccountAPIError.storage }
        let url = recordURL(name)
        let data = try encoder.encode(value)
        // A fallback returned by load must not destroy the only copy of data
        // when the recovery copy could not be written (for example, low space).
        if unreadableFiles.contains(name), !preserveRecoveryCopy(name) {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        try write(data, to: url)
        unreadableFiles.remove(name)
    }
    private func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
    func contains(_ name: String) -> Bool {
        !requiresAccountDeletionCleanup && FileManager.default.fileExists(atPath: recordURL(name).path)
    }
    private static let restoredRecords = ["profiles", "self-profile-id", "readings", ConversationHistory.filename,
                                          "conversation", "context", "pending-intake"]
    private var restoreStaging: URL { directory.appendingPathComponent(".history-restore-preparing", isDirectory: true) }
    private var restorePending: URL { directory.appendingPathComponent(".history-restore-pending", isDirectory: true) }

    private func recordURL(_ name: String) -> URL {
        let filename = name + ".json"
        if Self.restoredRecords.contains(name) {
            let pending = restorePending.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: pending.path) { return pending }
        }
        return directory.appendingPathComponent(filename)
    }

    func checkHistoryAvailable() throws {
        guard !requiresAccountDeletionCleanup, unreadableFiles.isDisjoint(with: Self.restoredRecords) else {
            throw HistoryBackupError.unavailableHistory
        }
    }

    /// Prepare every affected file first. The directory rename publishes the entire new
    /// generation in one step. The task queue, credentials and other files never move.
    func restoreHistory(profiles: [OracleProfile], selfProfileID: UUID?, readings: [OracleRun],
                        history: OracleConversationArchive) throws {
        try checkHistoryAvailable()
        try finishCommittedRestore()
        let files = FileManager.default
        if files.fileExists(atPath: restoreStaging.path) { try files.removeItem(at: restoreStaging) }
        try files.createDirectory(at: restoreStaging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: restoreStaging) }
        func stage<T: Encodable>(_ value: T, _ name: String) throws {
            try write(encoder.encode(value), to: restoreStaging.appendingPathComponent(name + ".json"))
        }
        let current = history.conversations.first { $0.id == history.activeConversationID }
        try stage(profiles, "profiles")
        try stage(selfProfileID, "self-profile-id")
        try stage(readings, "readings")
        try stage(history, ConversationHistory.filename)
        try stage(current?.messages ?? [], "conversation")
        try stage(current?.summary ?? ConversationSummary(), "context")
        try stage(current?.pendingPlan, "pending-intake")
        try files.moveItem(at: restoreStaging, to: restorePending)
        // If unpacking is interrupted or temporarily fails, recordURL continues to resolve
        // every file in the committed generation and subsequent saves follow the same path.
        try? finishCommittedRestore()
    }

    private func finishCommittedRestore() throws {
        let files = FileManager.default
        guard files.fileExists(atPath: restorePending.path) else { return }
        for name in Self.restoredRecords {
            let source = restorePending.appendingPathComponent(name + ".json")
            guard files.fileExists(atPath: source.path) else { continue }
            let destination = directory.appendingPathComponent(name + ".json")
            guard Darwin.rename(source.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        // Never recursively delete unrecognized or temporarily inaccessible staged files.
        guard Darwin.rmdir(restorePending.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
    func markAccountDeletionPending() throws {
        // The defaults lock is also retained if writing the protected marker
        // fails. It contains no account identity or personal information.
        deletionDefaults.set(true, forKey: deletionDefaultsKey)
        deletionDefaults.synchronize()
        #if os(iOS)
        try Data().write(to: deletionMarker, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try Data().write(to: deletionMarker, options: .atomic)
        #endif
    }
    func eraseDataForDeletedAccount() throws {
        try markAccountDeletionPending()
        try completeAccountDeletionCleanup()
    }
    private func completeAccountDeletionCleanup() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        try prepareLocalDirectory()
        if FileManager.default.fileExists(atPath: deletionMarker.path) { try FileManager.default.removeItem(at: deletionMarker) }
        unreadableFiles.removeAll(); recoveryCopies.removeAll()
        deletionDefaults.removeObject(forKey: deletionDefaultsKey)
        deletionDefaults.synchronize()
    }
    @discardableResult func preserveRecoveryCopy(_ name: String) -> Bool {
        guard !requiresAccountDeletionCleanup else { return false }
        let source = recordURL(name)
        unreadableFiles.insert(name)
        if let existing = recoveryCopies[name],
           FileManager.default.contentsEqual(atPath: source.path, andPath: existing.path) {
            return true
        }
        let backup = directory.appendingPathComponent(name + ".recovery-" + UUID().uuidString + ".json")
        do {
            try FileManager.default.copyItem(at: source, to: backup)
            recoveryCopies[name] = backup
            return true
        } catch { return false }
    }
    func legacyConversationArchiveNames() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "json", name.hasPrefix("conversation-") else { return nil }
            let suffix = name.dropFirst("conversation-".count)
            guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber) else { return nil }
            return name
        }.sorted {
            let prefixCount = "conversation-".count
            let lhs = Double($0.dropFirst(prefixCount)) ?? 0
            let rhs = Double($1.dropFirst(prefixCount)) ?? 0
            return lhs > rhs
        }
    }
    func removeLegacyConversationArchives() throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let recoverable = [ConversationHistory.filename, "conversation", "context", "pending-intake"]
        let legacyNames = Set(legacyConversationArchiveNames())
        for file in files where file.pathExtension == "json" {
            let name = file.deletingPathExtension().lastPathComponent
            let legacy = legacyNames.contains(name)
                || name.range(of: #"^conversation-[0-9]+\.recovery-"#, options: .regularExpression) != nil
            let recovery = recoverable.contains { name.hasPrefix($0 + ".recovery-") }
            if legacy || recovery { try FileManager.default.removeItem(at: file) }
        }
    }
    /// Retire only the obsolete preference cache and its recovery copies.
    /// Permanent profiles, reading snapshots and conversations are unaffected.
    func removeRetiredInterpretationPreferences() throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "json" {
            let name = file.deletingPathExtension().lastPathComponent
            if name == "preferences" || name.hasPrefix("preferences.recovery-") {
                try FileManager.default.removeItem(at: file)
            }
        }
        unreadableFiles.remove("preferences")
        recoveryCopies.removeValue(forKey: "preferences")
    }
}

/// Upgrades only app-owned reading archives. Historical chat text remains
/// readable, while retired chart data can no longer enter the live method enum.
private enum RetiredMethodArchive {
    private static let retired = ["chenggu", "xingming"]
    private static let methodLists = ["methods", "mandatoryMethods"]
    private static let methodRecords = ["results", "omittedMethods", "interactions", "activities", "requests"]

    static func migrate(_ data: Data, named name: String) -> Data? {
        guard ["readings", "conversation-history", "conversation", "pending-intake"].contains(name)
                || name.range(of: #"^conversation-[0-9]+$"#, options: .regularExpression) != nil,
              retired.contains(where: { data.range(of: Data("\"\($0)\"".utf8)) != nil }),
              var archive = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        var changed = false
        if name == "readings", let runs = archive as? [[String: Any]] {
            let retained = runs.filter { run in
                guard let plan = run["plan"] as? [String: Any], isRetiredPlan(plan) else { return true }
                return (run["results"] as? [[String: Any]] ?? []).contains { !isRetiredMethod($0["method"]) }
            }
            changed = retained.count != runs.count
            archive = retained
        } else if name == "pending-intake", let plan = archive as? [String: Any], isRetiredPlan(plan) {
            changed = true
            archive = NSNull()
        }
        let updated = removingMethods(from: archive, changed: &changed)
        guard changed else { return nil }
        return try? JSONSerialization.data(withJSONObject: updated, options: [.fragmentsAllowed, .prettyPrinted, .sortedKeys])
    }

    private static func isRetiredMethod(_ value: Any?) -> Bool {
        guard let method = value as? String else { return false }
        return retired.contains(method)
    }

    private static func isRetiredPlan(_ plan: [String: Any]) -> Bool {
        guard let methods = plan["methods"] as? [String], !methods.isEmpty else { return false }
        return methods.allSatisfy(retired.contains)
    }

    private static func removingMethods(from value: Any, changed: inout Bool) -> Any {
        if let values = value as? [Any] {
            return values.map { removingMethods(from: $0, changed: &changed) }
        }
        guard var record = value as? [String: Any] else { return value }
        if let plan = record["pendingPlan"] as? [String: Any], isRetiredPlan(plan) {
            record.removeValue(forKey: "pendingPlan")
            changed = true
        }
        if let interaction = record["pendingInteraction"] as? [String: Any],
           let plan = interaction["plan"] as? [String: Any], isRetiredPlan(plan) {
            record.removeValue(forKey: "pendingInteraction")
            changed = true
        }
        for key in methodLists {
            guard let methods = record[key] as? [String] else { continue }
            let retained = methods.filter { !retired.contains($0) }
            if retained.count != methods.count {
                record[key] = retained
                changed = true
            }
        }
        for key in methodRecords {
            guard let methods = record[key] as? [[String: Any]] else { continue }
            let retained = methods.filter { !isRetiredMethod($0["method"]) }
            if retained.count != methods.count {
                record[key] = retained
                changed = true
            }
        }
        return record.mapValues { removingMethods(from: $0, changed: &changed) }
    }
}

enum LocalContextPolicy {
    static let estimatedTokenThreshold = 32_000
    static let minimumNewMessages = 24
    static let retainedRecentMessages = 16
    static func estimatedTokens(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E80 ? 1 : 0) } + text.unicodeScalars.filter { $0.value <= 0x2E80 }.count / 3
    }
    static func shouldCompact(messages: [ChatMessage], summary: ConversationSummary) -> Bool {
        let new = messages.filter { !summary.coveredMessageIDs.contains($0.id) }
        return new.count >= minimumNewMessages && estimatedTokens(summary.text + new.map(\.content).joined(separator: "\n")) > estimatedTokenThreshold
    }
    static func compact(messages: [ChatMessage], previous: ConversationSummary) -> ConversationSummary {
        let uncovered = messages.filter { !previous.coveredMessageIDs.contains($0.id) }
        let older = Array(uncovered.dropLast(retainedRecentMessages))
        guard !older.isEmpty else { return previous }
        let entries = older.filter { $0.kind != .intake && $0.kind != .choice }.map { message in
            let text = message.content.replacingOccurrences(of: "\n", with: " ")
            return (message.role == .user ? L10n.text("用户：", "User: ") : L10n.text("先知：", "Oracle: ")) + String(text.prefix(message.role == .user ? 500 : 800))
        }
        // A bounded retrieval digest. Full original messages and all result records remain on disk.
        var result = previous
        result.text = String((previous.text + "\n" + entries.joined(separator: "\n")).suffix(12_000))
        result.coveredMessageIDs = Array(Set(previous.coveredMessageIDs + older.map(\.id)))
        result.updatedAt = Date(); result.lastCompressedMessageCount = messages.count
        return result
    }
}
