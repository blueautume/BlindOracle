import XCTest
@testable import BlindOracle

@MainActor
final class ConversationTopicFlowTests: XCTestCase {
    private let marriage = "我大概什么时候能结婚"
    private let relationship = "夫妻宫的测试线索"
    private let career = "官禄宫的测试线索"
    private let finance = "财帛宫的测试线索"
    private let marriageSpread = "定题婚期塔罗的独有线索"

    func testMarriageFromIntakeThroughCalculationThenRelationshipAndWork() async throws {
        let person = OracleProfile(alias: "测试本人", sex: "女", birthDate: Date(timeIntervalSince1970: 708_568_200),
            birthPlace: "上海市黄浦区", birthLatitude: 31.23, birthLongitude: 121.47,
            currentPlace: "上海市黄浦区", currentLatitude: 31.23, currentLongitude: 121.47)
        let question = marriage + "？"
        let plan = try proposal(question: question, action: "intake", operation: "calculate", relation: "newQuestion",
                                coverage: "changed", methods: ["bazi", "ziwei"])
        let fixture = try fixture(selfProfile: person, responses: [
            .plan(plan), .complete(#"{"text":"婚期的首轮解读已完成。"}"#)
        ])
        let store = fixture.store()
        try await send(question, to: store)
        XCTAssertTrue(store.showIntake)
        XCTAssertEqual(store.intakeParticipants.map(\.id), [person.id])
        let confirmed = AppLanguage.$override.withValue(.simplifiedChinese) {
            store.confirmGroupIntake(profiles: store.intakeParticipants, numbers: [], castingProfile: person)
        }
        XCTAssertTrue(confirmed)
        try await settle(store)
        let run = try XCTUnwrap(store.runs.first)
        XCTAssertEqual(run.synthesis?.text, "婚期的首轮解读已完成。")
        XCTAssertEqual(run.input.question, question)
        let natal = try XCTUnwrap(run.results.first { $0.method == .ziwei && $0.status == .complete })
        XCTAssertEqual(natal.participantID, person.id)
        let partnerRow = try XCTUnwrap(natal.rows.first { $0.label.hasPrefix("夫妻") })
        let workRow = try XCTUnwrap(natal.rows.first { $0.label.hasPrefix("官禄") })
        AnalysisURLProtocol.install([
            .checkedReply("感情方面的解读。", questionIncludes: [], includesEvidence: partnerRow.label, excludesEvidence: workRow.label),
            .checkedReply("工作方面的解读。", questionIncludes: [], includesEvidence: workRow.label, excludesEvidence: partnerRow.label)
        ], for: fixture.key)
        try await send("感情呢？", to: store)
        XCTAssertEqual(store.messages.last?.content, "感情方面的解读。")
        try await send("工作呢", to: store)
        XCTAssertEqual(store.messages.last?.content, "工作方面的解读。")
        XCTAssertEqual(store.runs.map(\.id), [run.id])
        XCTAssertTrue(store.messages.contains { $0.role == .user && $0.content == "已核对问事资料，开始推演。" })
        XCTAssertEqual(store.messages.filter { $0.role == .user && $0.isConversationTurn }.map(\.content), [question, "感情呢？", "工作呢"])
    }

    func testMarriageReadingThenThreeShortTopicsUseTheRelevantSavedEvidence() async throws {
        let person = OracleProfile(alias: "甲")
        let run = reading(people: [person], results: [chart(for: person), tarot()])
        let fixture = try fixture(run: run, selfProfile: person, responses: [
            .checkedReply("感情方面的答复", questionIncludes: [], includesEvidence: relationship, excludesEvidence: career),
            .checkedReply("工作方面的答复", questionIncludes: [], includesEvidence: career, excludesEvidence: marriageSpread),
            .checkedReply("财运方面的答复", questionIncludes: [], includesEvidence: finance, excludesEvidence: marriageSpread)
        ])
        let store = fixture.store()
        for (question, answer) in [("感情呢", "感情方面的答复"), ("工作呢", "工作方面的答复"), ("财运呢？？", "财运方面的答复")] {
            try await send(question, to: store)
            XCTAssertEqual(store.messages.last?.content, answer, question)
            XCTAssertEqual(store.messages.last?.runID, run.id, question)
            XCTAssertNil(store.pendingPlan, question)
        }
        XCTAssertEqual(store.messages.filter { $0.role == .user }.map(\.content), [marriage, "感情呢", "工作呢", "财运呢？？"])
        XCTAssertEqual(store.runs.map(\.id), [run.id])
        XCTAssertEqual(store.runs.first?.results.map(\.id), run.results.map(\.id))
    }

    func testTwoPeopleNeedOnlyOneSubjectSelectionAndItSurvivesRelaunch() async throws {
        let other = OracleProfile(alias: "甲青"), me = OracleProfile(alias: "乙安")
        let otherMarker = "甲青专属的工作证据"
        let ownMarker = "乙安专属的工作证据"
        let run = reading(people: [other, me], results: [chart(for: other, work: otherMarker), chart(for: me, work: ownMarker)])
        let fixture = try fixture(run: run, selfProfile: me, responses: [
            .checkedReply("这是你的工作解读", questionIncludes: [], includesEvidence: ownMarker, excludesEvidence: otherMarker)
        ])
        let store = fixture.store()
        try await send("工作呢", to: store)
        let clarification = try XCTUnwrap(store.messages.last?.content)
        XCTAssertTrue(clarification.contains(other.participantLabel), clarification)
        XCTAssertTrue(clarification.contains(me.participantLabel) || clarification.contains("你"), clarification)
        XCTAssertNil(store.pendingPlan)
        let restored = fixture.store()
        try await send("我的", to: restored)
        XCTAssertEqual(restored.messages.last?.content, "这是你的工作解读")
        XCTAssertEqual(restored.messages.filter { $0.role == .user }.suffix(2).map(\.content), ["工作呢", "我的"])
        XCTAssertEqual(restored.runs.map(\.id), [run.id])
        XCTAssertEqual(restored.runs.first?.results.map(\.participantID), [other.id, me.id])
        XCTAssertNil(restored.pendingPlan)
    }

    func testSelectedPersonRetryAfterConsentStillExcludesTheOtherPersonsEvidence() async throws {
        let suite = "BlindOracle.TopicConsent." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let consent = AIDataSharingConsentStore(defaults: defaults)
        let me = OracleProfile(alias: "乙安"), other = OracleProfile(alias: "甲青")
        let run = reading(people: [other, me], results: [chart(for: other, work: "对方专属线索"), chart(for: me, work: "本人专属线索")])
        let fixture = try fixture(run: run, selfProfile: me, consent: consent, responses: [
            .checkedReply("已解读本人的工作。", questionIncludes: [], includesEvidence: "本人专属线索", excludesEvidence: "对方专属线索")
        ])
        let store = fixture.store()
        try await send("工作呢", to: store)
        AppLanguage.$override.withValue(.simplifiedChinese) { store.send("我的") }
        try await settle(store, expectsRetry: true)
        XCTAssertNotEqual(store.messages.last?.content, "已解读本人的工作。")
        await consent.grant()
        let restored = fixture.store()
        AppLanguage.$override.withValue(.simplifiedChinese) { restored.retryAnalysis() }
        try await settle(restored)
        XCTAssertEqual(restored.messages.last?.content, "已解读本人的工作。")
        XCTAssertEqual(restored.messages.filter { $0.role == .user }.map(\.content), [run.input.question, "工作呢", "我的"])
        XCTAssertEqual(restored.runs.map(\.id), [run.id])
    }

    func testUnclearPersonReplyCanBeResolvedByTheFirstListedChoice() async throws {
        let first = OracleProfile(alias: "甲青"), second = OracleProfile(alias: "乙安")
        let firstMarker = "第一个人的工作线索"
        let secondMarker = "第二个人的工作线索"
        let run = reading(people: [first, second], results: [chart(for: first, work: firstMarker), chart(for: second, work: secondMarker)])
        let fixture = try fixture(run: run, selfProfile: second, responses: [
            .checkedReply("这是甲青的工作解读", questionIncludes: [], includesEvidence: firstMarker, excludesEvidence: secondMarker)
        ])
        let store = fixture.store()
        try await send("工作呢", to: store)
        let originalPrompt = store.messages.last?.content
        try await send("嗯", to: store)
        let choices = try XCTUnwrap(store.messages.last?.content)
        XCTAssertNotEqual(choices, originalPrompt)
        XCTAssertTrue(choices.contains(first.participantLabel) && choices.contains(second.participantLabel), choices)
        try await send("第一个", to: store)
        XCTAssertEqual(store.messages.last?.content, "这是甲青的工作解读")
        XCTAssertNil(store.pendingTopicClarification)
    }

    func testAddingTarotToWorkRequiresASeparateUnrevealedSpread() async throws {
        let person = OracleProfile(alias: "测试本人", sex: "女", birthDate: Date(timeIntervalSince1970: 708_568_200),
            birthPlace: "上海市黄浦区", birthLatitude: 31.23, birthLongitude: 121.47,
            currentPlace: "上海市黄浦区", currentLatitude: 31.23, currentLongitude: 121.47)
        let oldDraws = zip(["major-00", "cups-01", "swords-14"], TarotDeck.positions).map {
            TarotDraw(cardID: $0.0, isReversed: false, position: $0.1)
        }
        var marriageRun = reading(people: [person], results: [chart(for: person), tarot()])
        marriageRun.input.tarotDraws = oldDraws
        marriageRun.input.interactionResponses = [.init(requestID: OracleMethod.tarot.rawValue, tarotDraws: oldDraws, revealedCount: 3)]
        marriageRun.results = await AppLanguage.$override.withValue(.simplifiedChinese) {
            await PluginRegistry().calculate(marriageRun.input, methods: [.ziwei, .tarot]) { _ in }
        }
        let oldTarot = try XCTUnwrap(marriageRun.results.first { $0.method == .tarot && $0.status == .complete })
        let natal = try XCTUnwrap(marriageRun.results.first { $0.method == .ziwei && $0.status == .complete })
        let workRow = try XCTUnwrap(natal.rows.first { $0.label.hasPrefix("官禄") })
        let fixture = try fixture(run: marriageRun, selfProfile: person, responses: [
            .checkedReply("你的工作建议。", questionIncludes: [], includesEvidence: workRow.label, excludesEvidence: oldDraws[0].cardID)
        ])
        let store = fixture.store()
        try await send("工作呢", to: store)
        let workAnswer = try XCTUnwrap(store.messages.last)
        XCTAssertEqual(workAnswer.content, "你的工作建议。")
        let request = "给工作加塔罗"
        let plan = try proposal(question: request, action: "supplement", operation: "calculate", reference: workAnswer.id,
                                coverage: "additional", methods: ["tarot"])
        AnalysisURLProtocol.install([.plan(plan, requiringReference: workAnswer.id),
                                     .complete(#"{"text":"已按本次新抽的牌解读工作。"}"#)], for: fixture.key)
        try await send(request, to: store)
        if store.pendingPlan != nil {
            XCTAssertTrue(store.confirmGroupIntake(profiles: store.intakeParticipants, numbers: [], castingProfile: person))
        }
        let session = try XCTUnwrap(store.pendingInteraction, "工作问事需要实际抽牌")
        let drawRequest = try XCTUnwrap(session.currentRequest)
        XCTAssertEqual(drawRequest.kind, .tarot)
        XCTAssertNil(drawRequest.tarotClarification)
        XCTAssertEqual(session.draft?.revealedCount ?? 0, 0)
        XCTAssertTrue((session.input.tarotDraws ?? []).isEmpty)
        XCTAssertEqual(store.runs.map(\.id), [marriageRun.id])
        let oldIDs = Set(oldDraws.map(\.cardID))
        let freshCards = session.availableTarotCards.filter { !oldIDs.contains($0.id) }.prefix(3)
        let freshDraws = zip(freshCards, drawRequest.tarotPositions).map { card, position in
            TarotDraw(cardID: card.id, isReversed: TarotDeck.isReversed(seed: session.seed, cardID: card.id), position: position)
        }
        store.completeInteraction(.init(requestID: drawRequest.id, tarotDraws: freshDraws, revealedCount: 3), sessionID: session.id)
        try await settle(store)
        let workRun = try XCTUnwrap(store.runs.first { $0.id != marriageRun.id })
        let workTarot = try XCTUnwrap(workRun.results.first { $0.method == .tarot && $0.status == .complete })
        XCTAssertNotEqual(workTarot.id, oldTarot.id)
        XCTAssertFalse(workRun.reusedResultIDs?.contains(oldTarot.id) == true)
        XCTAssertEqual(workTarot.tarotDraws, freshDraws)
        XCTAssertEqual(workRun.synthesis?.text, "已按本次新抽的牌解读工作。")
        XCTAssertEqual(store.runs.first(where: { $0.id == marriageRun.id })?.input.tarotDraws, oldDraws)
    }

    func testTopicWithoutMatchingEvidenceDoesNotReuseMarriageTarotForWork() async throws {
        let person = OracleProfile(alias: "甲")
        let run = reading(people: [person], results: [tarot()])
        let question = "工作呢"
        let plan = try proposal(question: "工作", action: "intake", operation: "calculate",
                                relation: "newQuestion", coverage: "changed", methods: ["xiaoliuren"])
        let fixture = try fixture(run: run, selfProfile: person, responses: [.plan(plan)])
        let store = fixture.store()
        try await send(question, to: store)
        XCTAssertEqual(store.runs.map(\.id), [run.id])
        XCTAssertNil(store.messages.last?.runID)
        if let intake = store.pendingPlan {
            XCTAssertNil(intake.baseRunID)
            XCTAssertTrue(intake.question.contains("工作") || intake.question.contains("事业"), intake.question)
        } else {
            let reply = try XCTUnwrap(store.messages.last?.content)
            XCTAssertTrue(reply.contains("工作") || reply.contains("事业"), reply)
            XCTAssertFalse(reply.contains("还是换个新问题"), reply)
            try await send("新问题", to: store)
            XCTAssertNil(store.pendingTopicClarification)
            let plan = try XCTUnwrap(store.pendingPlan)
            XCTAssertTrue(plan.question.contains("工作") || plan.question.contains("事业"), plan.question)
            XCTAssertNil(plan.baseRunID)
        }
    }

    func testInvalidReferenceThenExplicitWorkReplyEscapesTheClarification() async throws {
        let person = OracleProfile(alias: "甲")
        let run = reading(people: [person], results: [chart(for: person), tarot()])
        let vague = "那件事应该怎么继续下去"
        let plan = try proposal(question: vague, reference: UUID())
        let fixture = try fixture(run: run, selfProfile: person, responses: [
            .plan(plan), .checkedReply("继续解读工作", questionIncludes: [], includesEvidence: career, excludesEvidence: marriageSpread)
        ])
        let store = fixture.store()
        try await send(vague, to: store)
        XCTAssertEqual(store.messages.last?.role, .assistant)
        XCTAssertNil(store.messages.last?.runID)
        try await send("接着问工作", to: store)
        XCTAssertEqual(store.messages.last?.content, "继续解读工作")
        XCTAssertNil(store.pendingPlan)
        XCTAssertEqual(store.runs.map(\.id), [run.id])
    }

    func testLegacyRepeatedTopicPromptsCanRecoverAnEarlierReadingAfterUpgrade() async throws {
        let person = OracleProfile(alias: "甲")
        let run = reading(people: [person], results: [chart(for: person), tarot()])
        let prompt = "你想接着问的是哪件事，还是换个新问题？"
        let legacyTurns: [ChatMessage] = [
            .init(role: .user, content: "工作呢"), .init(role: .assistant, content: prompt),
            .init(role: .user, content: "接着问工作"), .init(role: .assistant, content: prompt)
        ]
        let fixture = try fixture(run: run, selfProfile: person, priorTurns: legacyTurns, responses: [
            .checkedReply("继续说你的工作。", questionIncludes: [], includesEvidence: career, excludesEvidence: marriageSpread)
        ])
        let store = fixture.store()
        XCTAssertNil(store.pendingTopicClarification)
        try await send("接着问工作", to: store)
        XCTAssertEqual(store.messages.last?.content, "继续说你的工作。")
        XCTAssertEqual(store.messages.last?.runID, run.id)
        XCTAssertEqual(store.messages.filter { $0.content == prompt }.count, 2)
        XCTAssertNil(store.pendingTopicClarification)
    }

    func testNewQuestionAfterLegacyPromptInvitesTheNewQuestion() async throws {
        let me = OracleProfile(alias: "乙安")
        let run = reading(people: [me], results: [chart(for: me)])
        let legacy: [ChatMessage] = [.init(role: .user, content: "工作呢"),
            .init(role: .assistant, content: "你想接着问的是哪件事，还是换个新问题？")]
        let fresh = "明天面试先准备什么？"
        let plan = try proposal(question: fresh, relation: "newQuestion")
        let fixture = try fixture(run: run, selfProfile: me, priorTurns: legacy, responses: [
            .plan(plan), .checkedReply("先准备一个和岗位有关的案例。", questionIncludes: [fresh],
                                      includesEvidence: nil, excludesEvidence: career)
        ])
        let store = fixture.store()
        try await send("新问题", to: store)
        XCTAssertEqual(store.messages.last?.content, "好，你想问什么？")
        XCTAssertNil(store.pendingPlan)
        try await send(fresh, to: store)
        XCTAssertEqual(store.messages.last?.content, "先准备一个和岗位有关的案例。")
        XCTAssertNil(store.pendingTopicClarification)
    }

    func testChangingPeopleDuringTopicConfirmationUsesTheNewPerson() async throws {
        let me = OracleProfile(alias: "甲青"), other = OracleProfile(alias: "乙安")
        var yours = chart(for: other, work: "乙安的工作专属线索")
        yours.rows.removeAll { $0.label.hasPrefix("官禄") }
        yours.evidence.removeAll { $0.topic == "career" }
        let run = reading(people: [me, other], results: [chart(for: me), yours])
        let fixture = try fixture(run: run, selfProfile: me, responses: [
            .checkedReply("回到甲青的财运。", questionIncludes: ["甲青"], includesEvidence: finance, excludesEvidence: "乙安")
        ])
        let store = fixture.store()
        try await send("乙安的工作呢", to: store)
        XCTAssertEqual(store.pendingTopicClarification?.personID, other.id)
        try await send("对方的财运呢", to: store)
        XCTAssertEqual(store.messages.last?.content, "回到甲青的财运。")
        XCTAssertEqual(store.messages.last?.topicScope?.personID, me.id)
    }

    func testTwoPlannerRoutedFollowUpsKeepOnlyThePersonAndTopicPreviouslyChosen() async throws {
        let me = OracleProfile(alias: "乙安"), other = OracleProfile(alias: "甲青")
        let own = "乙安的工作专属证据", foreign = "甲青的工作专属证据"
        let run = reading(people: [other, me], results: [chart(for: other, work: foreign), chart(for: me, work: own)])
        let anchor = ChatMessage(role: .assistant, content: "此前两人的解读涉及" + foreign, kind: .reading, runID: run.id)
        let fixture = try fixture(run: run, selfProfile: me, anchor: anchor, responses: [
            .checkedReply("你的工作建议。", questionIncludes: [], includesEvidence: own, excludesEvidence: foreign)
        ])
        let store = fixture.store()
        try await send("我的工作呢", to: store)
        XCTAssertEqual(store.messages.last?.content, "你的工作建议。")
        for question in ["这条建议具体要怎么做", "如果第一步没有谈妥，还有什么选择"] {
            let last = try XCTUnwrap(store.messages.last)
            let plan = try proposal(question: question, reference: last.id)
            let reply = "这一轮继续看乙安的工作：" + question
            AnalysisURLProtocol.install([
                .plan(plan, requiringReference: last.id),
                .checkedReply(reply, questionIncludes: [question], includesEvidence: own, excludesEvidence: foreign,
                              excludedFromHistory: foreign)
            ], for: fixture.key)
            try await send(question, to: store)
            XCTAssertEqual(store.messages.last?.content, reply)
            XCTAssertEqual(store.messages.last?.runID, run.id)
            XCTAssertNil(store.pendingPlan)
        }
        XCTAssertEqual(store.runs.first?.results.map(\.id), run.results.map(\.id))
    }

    func testUnlistedTopicSurvivesConfirmationWithoutBorrowingTheOldReading() async throws {
        let person = OracleProfile(alias: "甲")
        let run = reading(people: [person], results: [chart(for: person)])
        let anchor = ChatMessage(role: .assistant, content: "婚期的答复。", kind: .reading, runID: run.id)
        let question = "创业项目呢"
        let first = try proposal(question: question, action: "clarify", operation: "clarify", relation: "ambiguous", coverage: "unknown")
        let second = try proposal(question: "创业项目可以怎么推进", relation: "newQuestion", evidence: "新问题")
        let fixture = try fixture(run: run, selfProfile: person, anchor: anchor, responses: [
            .plan(first),
            .plan(second, excludingReference: anchor.id, questionIncludes: ["用户本条消息：新问题\n", "创业项目"]),
            .checkedReply("创业项目可以先核对目标客户。", questionIncludes: ["创业项目"], includesEvidence: nil,
                          excludesEvidence: career, excludedFromHistory: anchor.content)
        ])
        let store = fixture.store()
        try await send(question, to: store)
        let prompt = try XCTUnwrap(store.messages.last?.content)
        XCTAssertTrue(prompt.contains("创业项目"), prompt)
        try await send("新问题", to: store)
        XCTAssertEqual(store.messages.last?.content, "创业项目可以先核对目标客户。")
        XCTAssertNil(store.messages.last?.runID)
        XCTAssertNil(store.pendingTopicClarification)
        XCTAssertEqual(store.messages.filter { $0.role == .user }.suffix(2).map(\.content), [question, "新问题"])
    }

    func testDetailSelectionGroundsPlanningInTheUsersActualReply() async throws {
        let original = "对于两个录用条件，我该先谈哪项"
        let offered = "你想先看薪资还是入职日期？"
        let first = try proposal(question: original, action: "clarify", operation: "clarify", relation: "ambiguous", coverage: "unknown", note: offered)
        for (choice, evidence, shouldAnswer) in [("第一个", "第一个", true), ("薪资", "薪资", true), ("第一个", "入职日期", false)] {
            let second = try proposal(question: "薪资怎么谈", action: shouldAnswer ? "reply" : "intake",
                operation: shouldAnswer ? "answer" : "calculate", relation: "newQuestion",
                evidence: evidence, coverage: shouldAnswer ? "existing" : "changed", methods: shouldAnswer ? [] : ["xiaoliuren"])
            var script: [AnalysisURLProtocol.Response] = [.plan(first),
                .plan(second, questionIncludes: ["用户本条消息：" + choice + "\n", original])]
            if shouldAnswer { script.append(.complete("先对齐薪资范围。")) }
            let fixture = try fixture(selfProfile: OracleProfile(alias: "甲"), responses: script)
            let store = fixture.store()
            try await send(original, to: store)
            XCTAssertEqual(store.messages.last?.content, offered)
            try await send(choice, to: store)
            if shouldAnswer { XCTAssertEqual(store.messages.last?.content, "先对齐薪资范围。") }
            XCTAssertEqual(store.messages.filter { $0.role == .user }.map(\.content), [original, choice])
            XCTAssertNil(store.pendingPlan)
            XCTAssertNil(store.pendingInteraction)
            XCTAssertTrue(store.runs.isEmpty)
        }
    }

    func testOrdinaryAnswerCanRecoverAnExtraQuestionMarkWithAnOfferedReference() async throws {
        let person = OracleProfile(alias: "甲")
        let run = reading(people: [person], results: [chart(for: person)])
        let anchor = ChatMessage(role: .assistant, content: "前面建议先把沟通安排好。", kind: .reading, runID: run.id)
        let question = "刚才提到沟通，可以展开讲讲这条建议吗"
        let plan = try proposal(question: question, reference: anchor.id, evidence: question + "？")
        let fixture = try fixture(run: run, selfProfile: person, anchor: anchor, responses: [
            .plan(plan, requiringReference: anchor.id),
            .complete("先约好一个双方都空闲的时间。")
        ])
        let store = fixture.store()
        try await send(question, to: store)
        XCTAssertEqual(store.messages.last?.content, "先约好一个双方都空闲的时间。")
        XCTAssertEqual(store.messages.last?.runID, run.id)
        XCTAssertNil(store.pendingPlan)
    }

    func testExtraQuestionMarkDoesNotAuthorizeCalculationOrRecasting() async throws {
        let person = OracleProfile(alias: "甲")
        for operation in ["calculate", "recast"] {
            let run = reading(people: [person], results: [chart(for: person)])
            let anchor = ChatMessage(role: .assistant, content: "已完成这次解读。", kind: .reading, runID: run.id)
            let question = "请重新计算我修改安排后的结果"
            let plan = try proposal(question: question, action: "intake", operation: operation, reference: anchor.id,
                                    evidence: question + "？", coverage: "changed", methods: ["ziwei"])
            let fixture = try fixture(run: run, selfProfile: person, anchor: anchor, responses: [.plan(plan)])
            let store = fixture.store()
            try await send(question, to: store)
            XCTAssertNil(store.pendingPlan, operation)
            XCTAssertNil(store.pendingInteraction, operation)
            XCTAssertNil(store.messages.last?.runID, operation)
            XCTAssertEqual(store.runs.map(\.id), [run.id], operation)
        }
    }

    private func chart(for person: OracleProfile, work: String? = nil) -> OracleResult {
        var result = OracleResult(method: .ziwei, headline: "紫微本命盘",
            rows: [.init("官禄（甲子）", work ?? career), .init("夫妻（乙丑）", relationship), .init("财帛（丙寅）", finance)],
            evidence: [.init(id: "career", statement: work ?? career, topic: "career"),
                       .init(id: "relationship", statement: relationship, topic: "relationship"),
                       .init(id: "finance", statement: finance, topic: "finance")])
        result.participantID = person.id
        result.participantName = person.participantLabel
        return result
    }

    private func tarot() -> OracleResult {
        OracleResult(method: .tarot, headline: marriageSpread, rows: [.init("建议", marriageSpread)],
                     evidence: [.init(id: "marriage", statement: marriageSpread, topic: "relationship")])
    }

    private func reading(people: [OracleProfile], results: [OracleResult]) -> OracleRun {
        let question = people.count > 1 ? "我们两人的关系如何发展？" : marriage
        let subject = people.count > 1 ? "多人" : "本人"
        let plan = OraclePlan(intent: question, subject: subject, methods: Array(Set(results.map(\.method))),
                              requiredFields: [], note: "", question: question)
        return OracleRun(input: OracleInput(question: question, profile: people[0], seed: 32, subject: subject, participants: people),
                         plan: plan, results: results, synthesis: .init(text: "之前这件事的解读。"))
    }

    private func proposal(question: String, action: String = "reply", operation: String = "answer", relation: String = "continuation",
                          reference: UUID? = nil, evidence: String? = nil, coverage: String = "existing", methods: [String] = [], note: String = "请继续。") throws -> String {
        var understanding: [String: Any] = ["relation": relation, "resolvedQuestion": question,
            "execution": ["operation": operation, "coverage": coverage, "evidence": evidence ?? question]]
        if let reference { understanding["referenceMessageID"] = reference.uuidString }
        let fields: [String: Any] = ["understanding": understanding, "action": action, "subject": "本人",
            "methods": methods, "intent": question, "note": note, "requiredFields": []]
        return String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
    }

    private struct Fixture {
        let vault: LocalVault
        let key: String
        let client: DeepSeekClient
        let quota: AIQuotaTaskService

        @MainActor func store() -> OracleStore {
            OracleStore(vault: vault, bootstrapCredential: false, aiClient: client, quotaEndService: quota)
        }
    }

    private func fixture(run: OracleRun? = nil, selfProfile: OracleProfile, anchor: ChatMessage? = nil,
                         priorTurns: [ChatMessage] = [], consent: AIDataSharingConsentStore? = nil, responses: [AnalysisURLProtocol.Response]) throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("topic-flow-" + UUID().uuidString)
        let vault = LocalVault(directory: directory)
        if let run {
            let conversation = OracleConversation(messages: [
                ChatMessage(role: .user, content: run.input.question),
                anchor ?? ChatMessage(role: .assistant, content: "之前这件事的解读。", kind: .reading, runID: run.id)
            ] + priorTurns)
            try vault.save([run], as: "readings")
            try vault.save(OracleConversationArchive(activeConversationID: conversation.id, conversations: [conversation]), as: ConversationHistory.filename)
        }
        try vault.save(run?.input.readingParticipants ?? [selfProfile], as: "profiles")
        try vault.save(selfProfile.id, as: "self-profile-id")
        let key = UUID().uuidString
        AnalysisURLProtocol.install(responses, for: key)
        addTeardownBlock {
            AnalysisURLProtocol.remove(key)
            try? FileManager.default.removeItem(at: directory)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AnalysisURLProtocol.self]
        return Fixture(vault: vault, key: key, client: DeepSeekClient(accessToken: key, sessionConfiguration: configuration, dataSharingConsent: consent),
                       quota: AIQuotaTaskService(directory: directory.appendingPathComponent("tickets")))
    }

    private func send(_ question: String, to store: OracleStore, file: StaticString = #filePath, line: UInt = #line) async throws {
        AppLanguage.$override.withValue(.simplifiedChinese) { store.send(question) }
        try await settle(store, file: file, line: line)
    }

    private func settle(_ store: OracleStore, expectsRetry: Bool = false, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while store.isBusy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.isBusy, file: file, line: line)
        XCTAssertEqual(store.canRetryAnalysis, expectsRetry, store.notice ?? store.status, file: file, line: line)
    }
}
