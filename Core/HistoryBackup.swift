import Foundation
import CryptoKit

extension Notification.Name {
    static let oracleHistoryDidChange = Notification.Name("BlindOracle.historyDidChange")
}

enum HistoryBackupError: LocalizedError {
    case invalidArchive, unavailableHistory, busy

    var errorDescription: String? {
        switch self {
        case .invalidArchive: L10n.text("备份不完整或版本不受支持。", "The backup is incomplete or its version is unsupported.")
        case .unavailableHistory: L10n.text("部分本机记录暂时无法读取，请先检查本机存储。", "Some local records could not be read. Check the device storage first.")
        case .busy: L10n.text("请等当前解读完成后再恢复。", "Wait for the current reading to finish before restoring.")
        }
    }
}

/// The portable snapshot contains user records only. Network task files and account credentials
/// belong to their original installation and are intentionally outside this schema.
struct HistoryBackup: Codable, Sendable {
    private static let signature = Data("BlindOracle-History-1\n".utf8)
    private let schemaVersion: Int
    let date: Date
    let profiles: [OracleProfile]
    let selfProfileID: UUID?
    let readings: [OracleRun]
    let history: OracleConversationArchive

    var conversationCount: Int { history.conversations.count }
    var profileCount: Int { profiles.count }
    var readingCount: Int { readings.count }
    var isEmpty: Bool { conversationCount == 0 && profileCount == 0 && readingCount == 0 }

    init(date: Date = Date(), profiles: [OracleProfile], selfProfileID: UUID?, readings: [OracleRun],
         history: OracleConversationArchive) {
        self.schemaVersion = 1
        self.date = date
        self.profiles = profiles
        self.selfProfileID = selfProfileID.flatMap { id in profiles.contains { $0.id == id } ? id : nil }
        self.readings = readings.map { run in
            var copy = run
            copy.plan.quotaTaskID = nil
            copy.activities = Self.archivedActivities(run.activities)
            return copy
        }
        var archive = history
        archive.conversations = history.conversations.map { conversation in
            var copy = conversation
            copy.quotaTaskID = nil
            copy.analysisAttempt = nil
            copy.pendingPlan?.quotaTaskID = nil
            copy.pendingInteraction?.plan.quotaTaskID = nil
            copy.messages = conversation.messages.map { message in
                var saved = message
                saved.activities = Self.archivedActivities(message.activities)
                return saved
            }
            return copy
        }
        self.history = archive
    }

    private static func archivedActivities(_ activities: [OracleActivity]?) -> [OracleActivity]? {
        activities?.map { activity in
            var saved = activity
            if saved.status == .running { saved.status = .cancelled }
            return saved
        }
    }

    func validate() throws {
        guard schemaVersion == 1, history.schemaVersion == 1,
              Set(profiles.map(\.id)).count == profiles.count,
              Set(readings.map(\.id)).count == readings.count,
              Set(history.conversations.map(\.id)).count == history.conversations.count,
              selfProfileID.map({ id in profiles.contains { $0.id == id } }) ?? true,
              readings.allSatisfy({ $0.plan.quotaTaskID == nil }),
              history.conversations.allSatisfy({ conversation in
                  conversation.analysisAttempt == nil && conversation.quotaTaskID == nil
                      && conversation.pendingPlan?.quotaTaskID == nil && conversation.pendingInteraction?.plan.quotaTaskID == nil
                      && Set(conversation.messages.map(\.id)).count == conversation.messages.count
              }) else { throw HistoryBackupError.invalidArchive }
        // An intentionally blank current conversation has no array entry. Older transcripts
        // can also retain references to already-deleted readings or people.
    }

    /// Prefix the compact JSON with its format and digest. The digest covers the exact bytes
    /// in the file, independently of collection ordering in a later decoder.
    func encoded() throws -> Data {
        try validate()
        let payload = try jsonData()
        var file = Self.signature
        file.append(contentsOf: SHA256.hash(data: payload))
        file.append(payload)
        return file
    }

    static func decode(_ data: Data) throws -> HistoryBackup {
        let payloadStart = signature.count + SHA256.Digest.byteCount
        guard data.count > payloadStart, data.starts(with: signature) else { throw HistoryBackupError.invalidArchive }
        let payload = data.dropFirst(payloadStart)
        let checksum = data.dropFirst(signature.count).prefix(SHA256.Digest.byteCount)
        guard checksum.elementsEqual(SHA256.hash(data: payload)) else { throw HistoryBackupError.invalidArchive }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(Self.self, from: payload)
        try backup.validate()
        return backup
    }

    private func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    func contentFingerprint() throws -> String {
        guard var content = try JSONSerialization.jsonObject(with: jsonData()) as? [String: Any] else {
            throw HistoryBackupError.invalidArchive
        }
        content.removeValue(forKey: "date")
        if var archive = content["history"] as? [String: Any] {
            // Opening a different historical chat alone does not warrant a new automatic backup.
            archive.removeValue(forKey: "activeConversationID")
            content["history"] = archive
        }
        let bytes = try JSONSerialization.data(withJSONObject: Self.normalized(content), options: [.sortedKeys])
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func normalized(_ value: Any, key: String = "") -> Any {
        if let fields = value as? [String: Any] {
            var result = [String: Any]()
            for (name, field) in fields { result[name] = normalized(field, key: name) }
            return result
        }
        guard let array = value as? [Any] else { return value }
        if ["unknownFields", "declaredUnknownFields", "draftNewProfileIDs", "coveredMessageIDs"].contains(key),
           let strings = array as? [String] { return strings.sorted() }
        if key == "draftEditedFields" {
            // Codable writes [UUID: Set<OracleField>] as alternating key/value pairs.
            var pairs = [String: [String]]()
            for index in stride(from: 0, to: array.count - array.count % 2, by: 2) {
                if let id = array[index] as? String, let fields = array[index + 1] as? [String] {
                    pairs[id] = fields.sorted()
                }
            }
            return pairs
        }
        return array.map { normalized($0) }
    }
}

extension OracleConversationArchive {
    /// Stable record IDs allow a backup to be imported repeatedly. Local edits, deletion
    /// markers and unfinished work win when the same record already exists on this device.
    func mergingBackup(_ backup: OracleConversationArchive) -> OracleConversationArchive {
        var merged = self
        let localIndices = Dictionary(conversations.indices.map { (conversations[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        for remote in backup.conversations {
            if let index = localIndices[remote.id] {
                merged.conversations[index].addMissingMessages(from: remote)
            } else {
                merged.conversations.append(remote)
            }
        }
        if conversations.isEmpty { merged.activeConversationID = backup.activeConversationID }
        merged.conversations = ConversationHistory.ordered(merged.conversations)
        return merged
    }
}

private extension OracleConversation {
    mutating func addMissingMessages(from remote: OracleConversation) {
        let local = Dictionary(messages.indices.map { (messages[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        var beforeIndex = messages.count
        var insertions = [Int: [ChatMessage]]()
        // Anchor imported turns to their next shared message. Their dates order divergent tails.
        // Never reorder or overwrite turns on the device, including two turns in the same second.
        for message in remote.messages.reversed() {
            if let index = local[message.id] {
                beforeIndex = min(beforeIndex, index)
            } else {
                while beforeIndex > 0 && messages[beforeIndex - 1].date > message.date { beforeIndex -= 1 }
                insertions[beforeIndex, default: []].append(message)
            }
        }
        guard !insertions.isEmpty else { return }
        var combined = [ChatMessage]()
        for index in 0...messages.count {
            if let incoming = insertions[index] { combined.append(contentsOf: incoming.reversed()) }
            if index < messages.count { combined.append(messages[index]) }
        }
        messages = combined
        updatedAt = max(updatedAt, remote.updatedAt)
    }
}
