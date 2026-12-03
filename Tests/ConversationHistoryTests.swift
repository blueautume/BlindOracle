import XCTest
@testable import BlindOracle

final class ConversationHistoryTests: XCTestCase {
    func testExplicitQuoteFindsAnOldExchangeAndKeepsDistinctRecentConditions() throws {
        let question = message("When can I meet the client?")
        let run = OracleRun(input: OracleInput(question: question.content, profile: OracleProfile()), plan: plan(question.content))
        let answer = ChatMessage(role: .assistant, content: "Try the afternoon.", kind: .reading, runID: run.id)
        let later = (0..<40).map { message("Later question \($0)") }
        let current = message("They can only meet in the morning.")
        let local = ChatMessage(role: .user, content: "private profile correction", localProfileCorrection: true)
        let transcript = [question, answer] + later + [current, local]
        let quote = ChatMessageQuote(sourceMessageID: answer.id, role: answer.role, text: answer.content)
        let resolved = try XCTUnwrap(ResolvedMessageQuote.resolve(quote, in: transcript, runs: [run]))
        XCTAssertEqual(resolved.reference.run?.id, run.id)
        XCTAssertEqual(resolved.evidence.selected.text, answer.content)
        XCTAssertEqual(resolved.evidence.sameTurn?.messageID, question.id)
        XCTAssertEqual(resolved.evidence.recent.last?.messageID, current.id)
        XCTAssertEqual(resolved.evidenceMessageIDs.count, 6)
        XCTAssertFalse(resolved.evidenceMessageIDs.contains(local.id))
        XCTAssertNil(ResolvedMessageQuote.resolve(quote, in: [current], runs: [run]))
        XCTAssertNil(ResolvedMessageQuote.resolve(ChatMessageQuote(sourceMessageID: local.id, role: local.role, text: local.content),
                                                 in: transcript, runs: []))

        var sent = message("How should I ask?")
        sent.userQuote = quote
        let restored = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(sent))
        XCTAssertEqual(restored.userQuote, quote)
        XCTAssertEqual(restored.content, sent.content)
        XCTAssertNil(try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(question)).userQuote)
    }

    func testQuoteOfOwnQuestionKeepsOnlyItsReplyAndDeletedOrStatusSourcesAreTextOnly() throws {
        let original = message("What should I check?")
        let run = OracleRun(input: OracleInput(question: original.content, profile: OracleProfile()), plan: plan(original.content))
        var answer = ChatMessage(role: .assistant, content: "Check the time.", kind: .reading, runID: run.id)
        let status = ChatMessage(role: .assistant, content: "Details confirmed", kind: .intake, runID: run.id)
        let other = message("Another topic")
        let request = ChatMessageQuote(sourceMessageID: original.id, role: .user, text: original.content)
        let prefix = [original, answer, status, other]
        let context = try XCTUnwrap(ResolvedMessageQuote.resolve(request, in: prefix, runs: [run]))
        XCTAssertEqual(context.evidence.sameTurn?.messageID, answer.id)
        XCTAssertEqual(context.reference.run?.id, run.id)
        let marker = ChatMessageQuote(sourceMessageID: status.id, role: status.role, text: status.content)
        let plain = try XCTUnwrap(ResolvedMessageQuote.resolve(marker, in: prefix, runs: [run]))
        XCTAssertNil(plain.reference.run)
        XCTAssertNil(plain.evidence.sameTurn)
        answer.deletedRunID = run.id
        XCTAssertNil(ResolvedMessageQuote.resolve(request, in: [original, answer], runs: [run])?.reference.run)
        XCTAssertNil(ResolvedMessageQuote.resolve(request, in: [original, other, answer], runs: [run])?.reference.run)
    }

    private func temporaryVault() throws -> LocalVault {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("history-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return LocalVault(directory: directory)
    }
    private func message(_ text: String, seconds: TimeInterval = 1) -> ChatMessage {
        ChatMessage(role: .user, content: text, date: Date(timeIntervalSince1970: seconds))
    }
    private func plan(_ question: String) -> OraclePlan {
        OraclePlan(intent: "待填写", subject: "本人", methods: [.bazi], requiredFields: [.birthDate], note: "请确认资料", question: question,
                   createdAt: Date(timeIntervalSince1970: 10))
    }

    func testClarifyingAnUnlistedTopicRetainsTheOriginalTimeQuestion() {
        let pending = ConversationTopicClarification(originMessageID: UUID(), kind: .identifyTopic,
                                                    originalQuestion: "那下周呢？")
        guard case let .continueTopic(topic) = pending.resolve("接着问创业项目", language: .simplifiedChinese) else {
            return XCTFail("Expected the user's named topic")
        }
        XCTAssertEqual(topic, "创业项目")
        let question = pending.continuedQuestion(for: topic, language: .simplifiedChinese)
        XCTAssertTrue(question.contains(topic))
        XCTAssertTrue(question.contains("下周"))
        XCTAssertEqual(pending.resolve("新问题，明天的面试还要去吗？", language: .simplifiedChinese),
                       .newQuestion("明天的面试还要去吗？"))
        XCTAssertEqual(pending.resolve("新问题？？", language: .simplifiedChinese), .askForNewQuestion)
        let awaiting = ConversationTopicClarification(originMessageID: pending.originMessageID, kind: .awaitingNewQuestion,
                                                      originalQuestion: pending.originalQuestion)
        XCTAssertEqual(awaiting.resolve("工作", language: .simplifiedChinese), .newQuestion("工作"))
        XCTAssertEqual(awaiting.resolve("接着问工作", language: .simplifiedChinese), .continueTopic("工作"))
        let confirmed = ConversationTopicClarification(originMessageID: UUID(), kind: .confirmNewTopic("工作"))
        XCTAssertEqual(confirmed.resolve("接着问工作", language: .simplifiedChinese), .newQuestion("工作"))
        guard case .showChoices = confirmed.resolve("只用上次的盘看工作", language: .simplifiedChinese) else {
            return XCTFail("An explicit request to use only the old chart must not start another reading")
        }
    }

    func testParticipantChoiceNeedsOneIdentifiablePersonAndAllowsUnrelatedQuestions() {
        let people = [OracleProfile(alias: "甲"), OracleProfile(alias: "乙")].map(ConversationTopicClarification.Person.init)
        let pending = ConversationTopicClarification(originMessageID: UUID(), kind: .selectPerson(topic: "工作", people: people))
        XCTAssertEqual(pending.resolve("对方的", language: .simplifiedChinese, selfProfileID: people[1].id), .person(people[0], topic: "工作"))
        XCTAssertEqual(pending.resolve("第二个", language: .simplifiedChinese), .person(people[1], topic: "工作"))
        XCTAssertEqual(pending.resolve("甲明天要去面试吗？", language: .simplifiedChinese), .ordinaryMessage)
        guard case .showChoices = pending.resolve("对方的", language: .simplifiedChinese) else {
            return XCTFail("Without a confirmed self, either person could be the other")
        }
        var alreadyListed = pending
        alreadyListed.didShowChoices = true
        guard case .finish = alreadyListed.resolve("嗯", language: .simplifiedChinese) else {
            return XCTFail("A second unclear answer must not repeat the choices")
        }
    }

    func testTargetedClarificationCarriesUserDetailsWithoutAddingAssistantWording() {
        var pending = ConversationTopicClarification(originMessageID: UUID(), kind: .identifyTopic,
                                                     originalQuestion: "我该接这个 offer 吗？")
        pending.displayedPrompt = "你更关心薪资还是通勤？"
        for input in ["想看薪资", "陈平", "第二个"] {
            guard case let .supplement(request) = pending.resolve(input, language: .simplifiedChinese) else {
                return XCTFail("Expected a clarification for \(input)")
            }
            XCTAssertTrue(request.contains(pending.originalQuestion))
            XCTAssertTrue(request.contains(input))
            XCTAssertFalse(request.contains("通勤"))
        }
        XCTAssertEqual(pending.resolve("明天的面试能通过吗？", language: .simplifiedChinese), .ordinaryMessage)
        XCTAssertEqual(pending.resolve("你怎么那么笨？", language: .simplifiedChinese), .ordinaryMessage)
        pending.displayedPrompt = "具体是指谁？"
        guard case .finish = pending.resolve("第二个", language: .simplifiedChinese) else {
            return XCTFail("The prompt offered no numbered alternatives")
        }
    }

    func testExplicitPersonRedirectsBeforeAcceptingAnIndependentTopic() {
        let people = [OracleProfile(alias: "陈平"), OracleProfile(alias: "李岚")]
        for kind in [ConversationTopicClarification.Kind.identifyTopic, .confirmNewTopic("工作")] {
            let pending = ConversationTopicClarification(originMessageID: UUID(), kind: kind, personID: people[0].id)
            for input in ["她的工作呢", "对方的财运呢", "李岚的工作呢", "What about her career?"] {
                XCTAssertEqual(pending.resolve(input, language: .simplifiedChinese, selfProfileID: people[0].id, people: people),
                               .redirectTopic(input))
            }
        }
        let pending = ConversationTopicClarification(originMessageID: UUID(), kind: .confirmNewTopic("工作"))
        for input in ["继续原来的", "只用旧盘"] {
            guard case .showChoices = pending.resolve(input, language: .simplifiedChinese) else {
                return XCTFail("An explicit choice of the old reading must not authorize a new one")
            }
        }
    }

    @MainActor func testNewChatRestoresPreviousTranscriptAndSurvivesRestart() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        let firstID = store.activeConversationID
        let first = message("第一卷：这份工作怎样安排？")
        store.messages = [first]
        store.newConversation()
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertNotEqual(store.activeConversationID, firstID)
        XCTAssertEqual(store.conversations.count, 1)
        XCTAssertEqual(store.conversations.first?.title, first.content)

        store.messages = [message("第二卷：周末是否出行？", seconds: 20)]
        store.newConversation()
        XCTAssertEqual(store.conversations.count, 2)
        store.openConversation(firstID)
        XCTAssertEqual(store.messages.map(\.id), [first.id])

        let restarted = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertEqual(restarted.activeConversationID, firstID)
        XCTAssertEqual(restarted.messages.map(\.id), [first.id])
        XCTAssertEqual(restarted.conversations.count, 2)
    }

    @MainActor func testEachChatRestoresItsOwnSummaryAndPendingIntake() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        let firstID = store.activeConversationID
        let first = message("第一份问题")
        store.messages = [first]
        store.summary = ConversationSummary(text: "第一卷的摘要", coveredMessageIDs: [first.id], updatedAt: Date(timeIntervalSince1970: 5))
        store.pendingPlan = plan(first.content)
        store.newConversation()

        let secondID = store.activeConversationID
        store.messages = [message("第二份问题", seconds: 30)]
        store.summary = ConversationSummary(text: "第二卷的摘要")
        store.pendingPlan = nil
        store.openConversation(firstID)
        XCTAssertEqual(store.summary.text, "第一卷的摘要")
        XCTAssertEqual(store.summary.coveredMessageIDs, [first.id])
        XCTAssertEqual(store.pendingPlan?.question, first.content)
        XCTAssertEqual(store.phase, .awaitingIntake)
        XCTAssertTrue(store.showIntake)
        XCTAssertFalse(store.status.isEmpty)
        XCTAssertEqual(store.activities.last?.status, .waiting)
        XCTAssertEqual(store.pendingPlan?.preparationStage, .collecting)
        XCTAssertEqual(store.messages.prefix(1).map(\.id), [first.id])
        XCTAssertGreaterThan(store.messages.count, 1)
        XCTAssertEqual(store.messages.last?.role, .assistant)
        XCTAssertEqual(store.messages.last?.kind, .intake)
        XCTAssertFalse(store.messages.last?.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        store.openConversation(secondID)
        XCTAssertEqual(store.summary.text, "第二卷的摘要")
        XCTAssertNil(store.pendingPlan)
        XCTAssertEqual(store.phase, .idle)
    }

    @MainActor func testLegacyArchivesMigrateOnceDeduplicatingByMessageIDs() async throws {
        let vault = try temporaryVault()
        let shared = [message("相同问题，但有独立身份")]
        let independent = [message("相同问题，但有独立身份", seconds: 20)]
        try vault.save(shared, as: "conversation-100")
        try vault.save(shared, as: "conversation-101")
        try vault.save(independent, as: "conversation-200")
        try vault.save(shared, as: "conversation")
        try vault.save(ConversationSummary(text: "当前卷摘要"), as: "context")
        try vault.save(Optional(plan("尚未填完")), as: "pending-intake")
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertEqual(store.conversations.count, 2)
        XCTAssertEqual(store.summary.text, "当前卷摘要")
        XCTAssertEqual(store.pendingPlan?.question, "尚未填完")
        XCTAssertEqual(store.messages.prefix(shared.count).map(\.id), shared.map(\.id))
        XCTAssertGreaterThan(store.messages.count, shared.count)
        XCTAssertEqual(store.pendingPlan?.preparationStage, .collecting)
        XCTAssertEqual(store.messages.last?.role, .assistant)
        XCTAssertEqual(store.messages.last?.kind, .intake)
        XCTAssertFalse(store.messages.last?.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        // Even with the old archive files still present, deleting everything is
        // authoritative. Neither a restart nor a stale legacy current file revives it.
        for id in store.conversations.map(\.id) { store.deleteConversation(id) }
        try vault.save(shared, as: "conversation")
        let restarted = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertTrue(restarted.conversations.isEmpty)
        XCTAssertTrue(restarted.messages.isEmpty)
    }

    func testRetiredMethodArchivesKeepSupportedResultsAndChat() throws {
        let vault = try temporaryVault()
        let question = "这次的工作安排"
        var mixed = OracleRun(input: OracleInput(question: question, profile: OracleProfile()), plan: plan(question))
        mixed.results = [OracleResult(method: .bazi, headline: "保留的盘面", rows: [])]
        var obsolete = mixed
        obsolete.id = UUID()
        try vault.save([mixed, obsolete], as: "readings")

        let readings = vault.directory.appendingPathComponent("readings.json")
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: readings)) as? [[String: Any]])
        for index in legacy.indices {
            var oldPlan = try XCTUnwrap(legacy[index]["plan"] as? [String: Any])
            oldPlan["methods"] = index == 0 ? ["bazi", "chenggu"] : ["xingming"]
            oldPlan["mandatoryMethods"] = oldPlan["methods"]
            legacy[index]["plan"] = oldPlan
            let originalResults = try XCTUnwrap(legacy[index]["results"] as? [[String: Any]])
            var removed = try XCTUnwrap(originalResults.first)
            removed["method"] = index == 0 ? "chenggu" : "xingming"
            legacy[index]["results"] = index == 0 ? originalResults + [removed] : [removed]
        }
        try JSONSerialization.data(withJSONObject: legacy).write(to: readings)

        let restored = vault.load([OracleRun].self, from: "readings", fallback: [])
        XCTAssertEqual(restored.map(\.id), [mixed.id])
        XCTAssertEqual(restored.first?.plan.methods, [.bazi])
        XCTAssertEqual(restored.first?.plan.mandatoryMethods, [.bazi])
        XCTAssertEqual(restored.first?.results.map(\.headline), ["保留的盘面"])
        XCTAssertFalse(try String(contentsOf: readings, encoding: .utf8).contains("\"chenggu\""))

        let retainedMessage = message("保留原始对话")
        let conversation = OracleConversation(messages: [retainedMessage], pendingPlan: plan(question))
        let archive = OracleConversationArchive(activeConversationID: conversation.id, conversations: [conversation])
        try vault.save(archive, as: "conversation-history")
        let history = vault.directory.appendingPathComponent("conversation-history.json")
        var oldHistory = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: history)) as? [String: Any])
        var oldConversations = try XCTUnwrap(oldHistory["conversations"] as? [[String: Any]])
        oldConversations[0]["pendingPlan"] = legacy[1]["plan"]
        oldHistory["conversations"] = oldConversations
        try JSONSerialization.data(withJSONObject: oldHistory).write(to: history)

        let restoredHistory = vault.load(OracleConversationArchive.self, from: "conversation-history", fallback: .blank())
        XCTAssertEqual(restoredHistory.activeConversationID, conversation.id)
        XCTAssertEqual(restoredHistory.conversations.first?.messages.map(\.id), [retainedMessage.id])
        XCTAssertNil(restoredHistory.conversations.first?.pendingPlan)
    }

    @MainActor func testDeletingOtherChatKeepsCurrentTranscriptAndPermanentRecords() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        let oldID = store.activeConversationID
        store.messages = [message("旧卷")]
        store.newConversation()
        let currentID = store.activeConversationID
        let current = message("当前卷", seconds: 20)
        store.messages = [current]
        var profile = store.profile; profile.alias = "永久资料"
        store.saveProfile(profile)
        let run = OracleRun(input: OracleInput(question: "独立推演", profile: profile), plan: plan("独立推演"))
        store.runs = [run]
        store.deleteConversation(oldID)

        XCTAssertEqual(store.activeConversationID, currentID)
        XCTAssertEqual(store.messages.map(\.id), [current.id])
        XCTAssertEqual(store.profiles.first?.alias, "永久资料")
        XCTAssertEqual(store.runs.map(\.id), [run.id])
        XCTAssertFalse(store.conversations.contains { $0.id == oldID })
        let restarted = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertEqual(restarted.runs.map(\.id), [run.id])
        XCTAssertEqual(restarted.profiles.first?.alias, "永久资料")
    }

    @MainActor func testDeletingCurrentChatCreatesFreshEmptyChatAndDoesNotResurrectIt() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        let deletedID = store.activeConversationID
        store.messages = [message("待删除的当前卷")]
        var saved = store.profile; saved.alias = "留存测试人员"
        store.saveProfile(saved)
        store.checkpoint()
        store.deleteConversation(deletedID)
        XCTAssertNotEqual(store.activeConversationID, deletedID)
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertTrue(store.conversations.isEmpty)
        XCTAssertEqual(store.phase, .idle)
        let restarted = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertTrue(restarted.conversations.isEmpty)
        XCTAssertTrue(restarted.messages.isEmpty)
        XCTAssertNotEqual(restarted.activeConversationID, deletedID)
    }

    @MainActor func testClearingAllChatsRemovesCurrentAndArchivedDraftsButKeepsPermanentRecords() throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        var person = OracleProfile(); person.alias = "保留的人员"
        store.saveProfile(person)
        store.selfProfileID = person.id
        let reading = OracleRun(input: OracleInput(question: "保留的独立推演", profile: person),
                                plan: plan("保留的独立推演"))
        store.runs = [reading]
        let archivedID = store.activeConversationID
        store.messages = [message("归档中的聊天草稿")]
        store.summary = ConversationSummary(text: "归档中的摘要")
        var pending = plan("归档中的未完成问事")
        pending.draftParticipants = [person]; pending.draftNumbers = [8, 9, 10]
        store.pendingPlan = pending
        store.newConversation()

        let currentID = store.activeConversationID
        store.messages = [message("当前正在抽牌的聊天")]
        store.summary = ConversationSummary(text: "当前摘要")
        let tarotPlan = OraclePlan(intent: "当前抽牌", subject: "事件", methods: [.tarot],
                                   requiredFields: [], note: "", question: "当前正在抽牌的聊天")
        let request = OracleInteractionRequest(method: .tarot, kind: .tarot)
        var session = OracleInteractionSession(input: OracleInput(question: tarotPlan.question, profile: person),
                                               plan: tarotPlan, requests: [request])
        let draws = zip(session.availableTarotCards.prefix(3), request.tarotPositions).map {
            TarotDraw(cardID: $0.0.id, isReversed: false, position: $0.1)
        }
        XCTAssertTrue(session.saveProgress(.init(requestID: request.id, tarotDraws: draws, revealedCount: 1)))
        store.pendingInteraction = session
        store.showInteraction = true; store.phase = .awaitingInteraction
        store.notice = "旧提示"; store.intakeError = "旧资料错误"
        let oldFormID = store.intakeSessionID
        store.checkpoint()

        store.clearConversationHistory()

        XCTAssertFalse([archivedID, currentID].contains(store.activeConversationID))
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertTrue(store.conversations.isEmpty)
        XCTAssertTrue(store.summary.text.isEmpty)
        XCTAssertTrue(store.summary.coveredMessageIDs.isEmpty)
        XCTAssertNil(store.pendingPlan)
        XCTAssertNil(store.pendingInteraction)
        XCTAssertFalse(store.showIntake)
        XCTAssertFalse(store.showInteraction)
        XCTAssertFalse(store.canRetryAnalysis)
        XCTAssertEqual(store.phase, .idle)
        XCTAssertTrue(store.status.isEmpty)
        XCTAssertTrue(store.activities.isEmpty)
        XCTAssertNil(store.activityMessageID)
        XCTAssertNil(store.notice)
        XCTAssertNil(store.intakeError)
        XCTAssertNotEqual(store.intakeSessionID, oldFormID)
        XCTAssertEqual(store.profiles.map(\.id), [person.id])
        XCTAssertEqual(store.selfProfileID, person.id)
        XCTAssertEqual(store.runs.map(\.id), [reading.id])

        // A form or card sheet kept alive by SwiftUI cannot submit into the new chat.
        XCTAssertFalse(store.confirmGroupIntake(profiles: [person], numbers: [], sessionID: oldFormID))
        store.completeInteraction(.init(requestID: request.id, tarotDraws: draws, revealedCount: 3), sessionID: session.id)
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertEqual(store.runs.map(\.id), [reading.id])

        let archive = vault.load(OracleConversationArchive.self, from: ConversationHistory.filename, fallback: .blank())
        XCTAssertTrue(vault.contains(ConversationHistory.filename))
        XCTAssertTrue(archive.conversations.isEmpty)
        XCTAssertEqual(archive.activeConversationID, store.activeConversationID)
        let restarted = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertTrue(restarted.messages.isEmpty)
        XCTAssertTrue(restarted.conversations.isEmpty)
        XCTAssertNil(restarted.pendingPlan)
        XCTAssertNil(restarted.pendingInteraction)
        XCTAssertFalse(restarted.canRetryAnalysis)
        XCTAssertEqual(restarted.profiles.map(\.id), [person.id])
        XCTAssertEqual(restarted.selfProfileID, person.id)
        XCTAssertEqual(restarted.runs.map(\.id), [reading.id])
    }

    @MainActor func testClearingMigratedHistoryCannotReviveLegacyChatsOrPendingForms() throws {
        let vault = try temporaryVault()
        let oldMessages = [message("迁移前的聊天")]
        try vault.save(oldMessages, as: "conversation-100")
        try vault.save(oldMessages, as: "conversation-100.recovery-fixture")
        try vault.save(oldMessages, as: "conversation")
        try vault.save(ConversationSummary(text: "迁移前摘要"), as: "context")
        try vault.save(Optional(plan("迁移前的表单")), as: "pending-intake")
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertFalse(store.messages.isEmpty)
        XCTAssertNotNil(store.pendingPlan)

        store.clearConversationHistory()

        XCTAssertTrue(vault.legacyConversationArchiveNames().isEmpty)
        XCTAssertFalse(vault.contains("conversation-100.recovery-fixture"))

        // Canonical empty history remains authoritative even if an older app or
        // delayed migration leaves legacy files behind after the clear.
        try vault.save(oldMessages, as: "conversation-200")
        try vault.save(oldMessages, as: "conversation")
        try vault.save(ConversationSummary(text: "迟到的旧摘要"), as: "context")
        try vault.save(Optional(plan("迟到的旧表单")), as: "pending-intake")
        let restarted = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertTrue(restarted.messages.isEmpty)
        XCTAssertTrue(restarted.conversations.isEmpty)
        XCTAssertTrue(restarted.summary.text.isEmpty)
        XCTAssertNil(restarted.pendingPlan)
        XCTAssertNil(restarted.pendingInteraction)
        XCTAssertFalse(restarted.showIntake)
        XCTAssertFalse(restarted.canRetryAnalysis)
    }

    @MainActor func testEmptyNewChatsDoNotAccumulateAndOpeningDoesNotReorderHistory() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        let blankID = store.activeConversationID
        for _ in 0..<5 { store.newConversation() }
        XCTAssertEqual(store.activeConversationID, blankID)
        XCTAssertTrue(store.conversations.isEmpty)
        store.messages = [message("较早", seconds: 1)]
        store.newConversation()
        store.messages = [message("较新", seconds: 50)]
        store.newConversation()
        let before = store.conversations.map { ($0.id, $0.updatedAt) }
        store.openConversation(blankID)
        XCTAssertEqual(store.conversations.map(\.id), before.map(\.0))
        XCTAssertEqual(store.conversations.map(\.updatedAt), before.map(\.1))
    }

    @MainActor func testSwitchingCancelsQueuedWorkBeforeItCanAlterRestoredChat() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        let savedID = store.activeConversationID
        let savedMessage = message("已经保存的旧对话")
        store.messages = [savedMessage]
        store.newConversation()
        let interruptedID = store.activeConversationID
        store.send("一个排队中的新问题")
        XCTAssertTrue(store.isBusy)
        // No suspension occurred since send; its asynchronous closure has not run.
        store.openConversation(savedID)
        XCTAssertFalse(store.isBusy)
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(store.activeConversationID, savedID)
        XCTAssertEqual(store.messages.map(\.id), [savedMessage.id])
        XCTAssertNil(store.pendingPlan)
        XCTAssertEqual(store.conversations.first { $0.id == interruptedID }?.messages.count, 1)
    }

    @MainActor func testDeletingQueuedCurrentWorkCannotRecreateDeletedConversation() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        let deletedID = store.activeConversationID
        store.send("一个刚发出的待删除问题")
        XCTAssertTrue(store.conversations.contains { $0.id == deletedID })
        store.deleteConversation(deletedID)
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertTrue(store.conversations.isEmpty)
        let restarted = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertTrue(restarted.conversations.isEmpty)
    }

    @MainActor func testUnreadableCanonicalHistoryPreservesCopyWithoutRevivingLegacyArchive() async throws {
        let vault = try temporaryVault()
        try vault.save([message("不应复活的旧归档")], as: "conversation-100")
        try Data("invalid history json".utf8).write(to: vault.directory.appendingPathComponent("conversation-history.json"))
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertTrue(store.conversations.isEmpty)
        XCTAssertNotNil(store.notice)
        let files = try FileManager.default.contentsOfDirectory(atPath: vault.directory.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("conversation-history.recovery-") })
    }

    func testMalformedConversationKeepsOtherChatsAndPreservesOriginalArchive() throws {
        let vault = try temporaryVault()
        let first = OracleConversation(messages: [message("第一卷", seconds: 1)])
        let broken = OracleConversation(messages: [message("损坏的一卷", seconds: 2)])
        let third = OracleConversation(messages: [message("第三卷", seconds: 3)])
        let archive = OracleConversationArchive(activeConversationID: first.id, conversations: [first, broken, third])
        try vault.save(archive, as: ConversationHistory.filename)
        try vault.save([message("不应复活的旧归档")], as: "conversation-100")
        let source = vault.directory.appendingPathComponent(ConversationHistory.filename + ".json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
        var conversations = try XCTUnwrap(json["conversations"] as? [[String: Any]])
        conversations[1]["messages"] = "malformed messages"
        json["conversations"] = conversations
        let damaged = try JSONSerialization.data(withJSONObject: json)
        try damaged.write(to: source)

        let result = ConversationHistory.load(from: vault)
        XCTAssertEqual(result.archive.conversations.map(\.id), [third.id, first.id])
        XCTAssertEqual(result.archive.activeConversationID, first.id)
        XCTAssertTrue(result.recoveredUnreadableFile)
        XCTAssertTrue(result.recoveryCopyPreserved)
        XCTAssertFalse(result.needsInitialSave)
        XCTAssertEqual(try Data(contentsOf: source), damaged)
        let copies = try FileManager.default.contentsOfDirectory(at: vault.directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("conversation-history.recovery-") }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copies.first)), damaged)
    }

    func testInvalidActiveConversationIDDoesNotDiscardValidChats() throws {
        let vault = try temporaryVault()
        let conversation = OracleConversation(messages: [message("可恢复的一卷")])
        try vault.save(OracleConversationArchive(activeConversationID: conversation.id, conversations: [conversation]),
                       as: ConversationHistory.filename)
        let source = vault.directory.appendingPathComponent(ConversationHistory.filename + ".json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
        json["activeConversationID"] = "invalid UUID"
        try JSONSerialization.data(withJSONObject: json).write(to: source)

        let result = ConversationHistory.load(from: vault)
        XCTAssertEqual(result.archive.conversations.map(\.id), [conversation.id])
        XCTAssertTrue(result.recoveredUnreadableFile)
        XCTAssertTrue(result.recoveryCopyPreserved)
    }

    func testUnknownSchemaAndNullHistoryDoNotReviveLegacyChats() throws {
        let vault = try temporaryVault()
        let conversation = OracleConversation(messages: [message("未来版本的一卷")])
        try vault.save([message("不应复活的旧归档")], as: "conversation-100")
        var future = OracleConversationArchive(activeConversationID: conversation.id, conversations: [conversation])
        future.schemaVersion = 99
        try vault.save(future, as: ConversationHistory.filename)

        let unsupported = ConversationHistory.load(from: vault)
        XCTAssertTrue(unsupported.archive.conversations.isEmpty)
        XCTAssertTrue(unsupported.recoveredUnreadableFile)
        XCTAssertTrue(unsupported.recoveryCopyPreserved)
        XCTAssertFalse(unsupported.needsInitialSave)

        let source = vault.directory.appendingPathComponent(ConversationHistory.filename + ".json")
        try Data("null".utf8).write(to: source)
        let empty = ConversationHistory.load(from: vault)
        XCTAssertTrue(empty.archive.conversations.isEmpty)
        XCTAssertTrue(empty.recoveredUnreadableFile)
        XCTAssertTrue(empty.recoveryCopyPreserved)
        let copies = try FileManager.default.contentsOfDirectory(at: vault.directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("conversation-history.recovery-") }
        XCTAssertEqual(copies.count, 2)
    }
}
