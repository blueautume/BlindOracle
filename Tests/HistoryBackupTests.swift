import Foundation
import CryptoKit
import XCTest
@testable import BlindOracle

final class HistoryBackupTests: XCTestCase {
    private func vault() throws -> LocalVault {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("history-backup-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return LocalVault(directory: directory)
    }

    private func plan() -> OraclePlan {
        OraclePlan(intent: "工作", subject: "本人", methods: [.liuyao], requiredFields: [], note: "", question: "未来的工作如何？")
    }

    private func message(_ content: String, time: Int = 1) -> ChatMessage {
        ChatMessage(role: .user, content: content, date: Date(timeIntervalSince1970: Double(time)))
    }

    @MainActor func testRoundTripPreservesLinkedHistoryAndInteractiveDraftWithoutTaskCredentials() throws {
        let original = try vault()
        let store = OracleStore(vault: original, bootstrapCredential: false)
        var person = OracleProfile()
        person.alias = "合成样例"
        XCTAssertTrue(store.saveProfile(person, creating: true))
        XCTAssertTrue(store.setSelfProfile(id: person.id))
        let taskID = UUID()
        var draft = plan()
        draft.quotaTaskID = taskID
        draft.draftParticipants = [person]
        let input = OracleInput(question: draft.question, profile: person, participants: [person])
        let run = OracleRun(input: input, plan: draft, results: [OracleResult(method: .liuyao, headline: "测试盘面", rows: [.init("卦", "测试")])])
        let reply = ChatMessage(role: .assistant, content: "历史解读", kind: .reading, runID: run.id,
                                activities: [OracleActivity(text: "生成", status: .running)])
        let request = OracleInteractionRequest(method: .liuyao, kind: .coins)
        var interaction = OracleInteractionSession(input: input, plan: draft, requests: [request])
        interaction.draft = OracleInteractionResponse(requestID: request.id, lines: [7, 8])
        store.messages = [message("已发出的旧问题"), reply]
        store.runs = [run]
        store.pendingInteraction = interaction
        store.summary.text = "保留的摘要"
        let taskDirectory = original.directory.appendingPathComponent("ai-task-requests")
        try FileManager.default.createDirectory(at: taskDirectory, withIntermediateDirectories: true)
        try Data("PRIVATE-TICKET-SENTINEL".utf8).write(to: taskDirectory.appendingPathComponent("task.json"))
        try original.save(["PRIVATE-END-SENTINEL": "completed"], as: "pending-ai-task-ends")
        let backup = try store.makeHistoryBackup()
        let bytes = try backup.encoded()
        for marker in [taskID.uuidString, "PRIVATE-TICKET-SENTINEL", "PRIVATE-END-SENTINEL"] {
            XCTAssertNil(bytes.range(of: Data(marker.utf8)))
        }
        let decoded = try HistoryBackup.decode(bytes)
        XCTAssertEqual(decoded.readings.first?.plan.quotaTaskID, nil)
        XCTAssertEqual(decoded.history.conversations.first?.messages.last?.activities?.first?.status, .cancelled)
        XCTAssertNil(decoded.history.conversations.first?.pendingInteraction?.plan.quotaTaskID)
        let destination = try vault()
        let restored = OracleStore(vault: destination, bootstrapCredential: false)
        try restored.restoreHistoryBackup(decoded)
        let reopened = OracleStore(vault: LocalVault(directory: destination.directory), bootstrapCredential: false)
        for candidate in [restored, reopened] {
            XCTAssertEqual(candidate.selfProfileID, person.id)
            XCTAssertEqual(candidate.profiles.first?.alias, person.alias)
            XCTAssertEqual(candidate.activeConversationID, store.activeConversationID)
            XCTAssertEqual(candidate.messages.map(\.id), store.messages.map(\.id))
            XCTAssertEqual(candidate.reading(for: reply)?.id, run.id)
            XCTAssertEqual(candidate.summary.text, "保留的摘要")
            XCTAssertEqual(candidate.pendingInteraction?.draft?.lines, [7, 8])
            XCTAssertNil(candidate.quotaTaskID)
            XCTAssertFalse(candidate.canRetryAnalysis)
        }
        XCTAssertFalse(destination.contains("pending-ai-task-ends"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.directory.appendingPathComponent("ai-task-requests").path))
    }

    @MainActor func testExportAndFailedImportLeaveExistingNativeFilesByteIdentical() throws {
        let device = try vault()
        let store = OracleStore(vault: device, bootstrapCredential: false)
        var person = OracleProfile()
        person.alias = "本机人员"
        XCTAssertTrue(store.saveProfile(person, creating: true))
        store.messages = [message("本机历史")]
        store.checkpoint()
        func hashes() throws -> [String: Data] {
            let files = try FileManager.default.contentsOfDirectory(at: device.directory, includingPropertiesForKeys: nil)
            var values = [String: Data]()
            for file in files where file.pathExtension == "json" {
                values[file.lastPathComponent] = Data(SHA256.hash(data: try Data(contentsOf: file)))
            }
            return values
        }
        let baseline = try hashes()
        let backup = try HistoryBackup.decode(store.makeHistoryBackup().encoded())
        XCTAssertEqual(baseline, try hashes())

        // An incomplete preceding unpack cannot be overwritten by a new import.
        let pending = device.directory.appendingPathComponent(".history-restore-pending")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        try Data("retained".utf8).write(to: pending.appendingPathComponent("unknown"))
        XCTAssertThrowsError(try store.restoreHistoryBackup(backup))
        XCTAssertEqual(baseline, try hashes())
        XCTAssertEqual(store.messages.first?.content, "本机历史")
    }

    @MainActor func testMergeKeepsLocalEditsAndCurrentChatAndAddsOnlyMissingMessagesAcrossRestarts() throws {
        let device = try vault()
        let store = OracleStore(vault: device, bootstrapCredential: false)
        let shared = message("本机修订", time: 2)
        let localOnly = message("本机新消息", time: 4)
        store.messages = [shared, localOnly]
        let id = store.activeConversationID
        var localPerson = OracleProfile()
        localPerson.alias = "保留本机代称"
        XCTAssertTrue(store.saveProfile(localPerson, creating: true))
        XCTAssertTrue(store.setSelfProfile(id: localPerson.id))
        let first = message("此前的消息", time: 1), middle = message("云端回复", time: 3)
        var old = shared
        old.content = "备份里的旧文本"
        let remote = OracleConversation(id: id, messages: [first, old, middle])
        let second = OracleConversation(messages: [message("另一个会话")])
        var remotePerson = localPerson
        remotePerson.alias = "旧代称"
        var newPerson = OracleProfile()
        newPerson.alias = "仅备份有"
        let backup = HistoryBackup(profiles: [remotePerson, newPerson], selfProfileID: newPerson.id,
                                   readings: [], history: .init(activeConversationID: second.id, conversations: [remote, second]))
        try store.restoreHistoryBackup(backup)
        try store.restoreHistoryBackup(backup)
        let reopened = OracleStore(vault: LocalVault(directory: device.directory), bootstrapCredential: false)
        XCTAssertEqual(reopened.activeConversationID, id)
        XCTAssertEqual(reopened.conversations.count, 2)
        XCTAssertEqual(reopened.messages.map(\.content), ["此前的消息", "本机修订", "云端回复", "本机新消息"])
        XCTAssertEqual(reopened.profiles.map(\.alias), ["保留本机代称", "仅备份有"])
        XCTAssertEqual(reopened.selfProfileID, localPerson.id)
    }

    func testChecksumAndStableFingerprintWithUnorderedFields() throws {
        var person = OracleProfile()
        person.alias = "样例"
        person.unknownFields = [.gender, .birthTime]
        var first = plan()
        first.draftEditedFields = [person.id: [.birthTime, .gender], UUID(): [.alias]]
        let chat = OracleConversation(messages: [message("问题")], pendingPlan: first)
        let history = OracleConversationArchive(activeConversationID: chat.id, conversations: [chat])
        let backup = HistoryBackup(date: .distantPast, profiles: [person], selfProfileID: nil, readings: [], history: history)
        let other = HistoryBackup(date: Date(), profiles: [person], selfProfileID: nil, readings: [], history: history)
        XCTAssertEqual(try backup.contentFingerprint(), try other.contentFingerprint())
        let bytes = try other.encoded()
        XCTAssertEqual(try HistoryBackup.decode(bytes).contentFingerprint(), try other.contentFingerprint())
        var bad = bytes
        bad[bad.count - 1] ^= 1
        XCTAssertThrowsError(try HistoryBackup.decode(bad))
        XCTAssertThrowsError(try HistoryBackup.decode(Data(bytes.dropLast())))
        let duplicates = HistoryBackup(profiles: [person, person], selfProfileID: nil, readings: [], history: history)
        XCTAssertThrowsError(try duplicates.encoded())
    }

    @MainActor func testStartupFinishesPartiallyUnpackedCommitAndDiscardsUncommittedStaging() throws {
        let device = try vault()
        var person = OracleProfile()
        person.alias = "已提交的资料"
        let chat = OracleConversation(messages: [message("已提交的聊天")])
        let store = OracleStore(vault: device, bootstrapCredential: false)
        try store.restoreHistoryBackup(HistoryBackup(profiles: [person], selfProfileID: person.id, readings: [],
                                                    history: .init(activeConversationID: chat.id, conversations: [chat])))
        let fm = FileManager.default
        let pending = device.directory.appendingPathComponent(".history-restore-pending")
        let staging = device.directory.appendingPathComponent(".history-restore-preparing")
        try fm.createDirectory(at: pending, withIntermediateDirectories: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        for name in ["profiles.json", "conversation-history.json"] {
            try fm.moveItem(at: device.directory.appendingPathComponent(name), to: pending.appendingPathComponent(name))
            try Data("[]".utf8).write(to: device.directory.appendingPathComponent(name))
            try Data("uncommitted".utf8).write(to: staging.appendingPathComponent(name))
        }
        XCTAssertEqual(device.load([OracleProfile].self, from: "profiles", fallback: []).first?.id, person.id)
        let reopened = OracleStore(vault: LocalVault(directory: device.directory), bootstrapCredential: false)
        XCTAssertEqual(reopened.messages.first?.content, "已提交的聊天")
        XCTAssertEqual(reopened.profiles.first?.id, person.id)
        XCTAssertFalse(fm.fileExists(atPath: pending.path))
        XCTAssertFalse(fm.fileExists(atPath: staging.path))
    }

    @MainActor func testThousandTurnConversationRestoresEveryMessageAndSummaryAfterRelaunch() throws {
        let source = OracleStore(vault: try vault(), bootstrapCredential: false)
        var transcript = [ChatMessage]()
        for turn in 1...1000 {
            for role in [ChatRole.user, ChatRole.assistant] {
                let number = turn * 2 + (role == .assistant ? 1 : 0)
                let id = try XCTUnwrap(UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number)))
                let prefix = role == .user ? "第\(turn)轮问题" : "第\(turn)轮答复"
                transcript.append(ChatMessage(id: id, role: role, content: prefix + "，此处保存每一条消息的完整原文。",
                                              date: Date(timeIntervalSince1970: 1_700_000_000 + Double(number))))
            }
        }
        source.messages = transcript
        source.summary = ConversationSummary(text: "已归纳前九百轮，全文仍完整留存。",
                                             coveredMessageIDs: transcript.prefix(1800).map(\.id),
                                             updatedAt: transcript[1799].date, lastCompressedMessageCount: 1800)
        let decoded = try HistoryBackup.decode(source.makeHistoryBackup().encoded())
        let device = try vault()
        let target = OracleStore(vault: device, bootstrapCredential: false)
        try target.restoreHistoryBackup(decoded)
        let reopened = OracleStore(vault: LocalVault(directory: device.directory), bootstrapCredential: false)
        XCTAssertEqual(reopened.activeConversationID, source.activeConversationID)
        XCTAssertEqual(reopened.conversations.count, 1)
        XCTAssertEqual(reopened.messages.count, 2000)
        XCTAssertEqual(reopened.messages.map(\.id), transcript.map(\.id))
        XCTAssertEqual(reopened.messages.map(\.role), transcript.map(\.role))
        XCTAssertEqual(reopened.messages.map(\.content), transcript.map(\.content))
        XCTAssertEqual(reopened.summary.text, source.summary.text)
        XCTAssertEqual(reopened.summary.coveredMessageIDs, source.summary.coveredMessageIDs)
        XCTAssertEqual(reopened.summary.lastCompressedMessageCount, 1800)
    }

    func testDeletingAccountKeepsRecreatedVaultExcludedFromSystemBackup() throws {
        let device = try vault()
        try device.save("synthetic", as: "account-test-sentinel")
        try device.eraseDataForDeletedAccount()
        XCTAssertFalse(device.contains("account-test-sentinel"))
        let directory = URL(fileURLWithPath: device.directory.path, isDirectory: true)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    @MainActor func testUnavailableLocalHistoryBlocksExportAndRestoreAndPreservesOriginalBytes() throws {
        let device = try vault()
        let path = device.directory.appendingPathComponent("readings.json")
        let bytes = Data("unreadable legacy record".utf8)
        try bytes.write(to: path)
        let store = OracleStore(vault: device, bootstrapCredential: false)
        XCTAssertThrowsError(try store.makeHistoryBackup())
        let backup = HistoryBackup(profiles: [], selfProfileID: nil, readings: [],
                                   history: .init(activeConversationID: UUID(), conversations: [OracleConversation(messages: [message("cloud")])]))
        XCTAssertThrowsError(try store.restoreHistoryBackup(backup))
        XCTAssertEqual(try Data(contentsOf: path), bytes)
        XCTAssertTrue(store.conversations.isEmpty)
    }
}
