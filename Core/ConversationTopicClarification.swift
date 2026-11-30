import Foundation

/// Rebuild a topic-specific view from its saved source after a retry or a later reference.
struct ConversationTopicScope: Codable, Sendable {
    let wording: String
    let sourceRunID: UUID
    let personID: UUID?
    var selfProfileID: UUID? = nil

    func isSameTopic(as other: Self, people: [OracleProfile]) -> Bool {
        guard personID == other.personID, sourceRunID == other.sourceRunID,
              let topic = ConversationTopicFollowUp.match(wording, people: people) else { return false }
        return ConversationTopicFollowUp.match(other.wording, people: people) == topic
    }

    func projection(from run: OracleRun, question: String) -> OracleRun? {
        guard run.id == sourceRunID,
              let topic = ConversationTopicFollowUp.match(wording, people: run.input.readingParticipants) else { return nil }
        return ConversationTopicFollowUp.sourceRun(for: topic, wording: question, in: run, personID: personID,
                                                  selfProfileID: selfProfileID)
    }
}

/// A single unanswered conversation turn. Intake forms and casting interactions have their own state.
struct ConversationTopicClarification: Codable, Sendable {
    struct Person: Codable, Equatable, Sendable {
        let id: UUID
        let label: String

        init(_ profile: OracleProfile) {
            id = profile.id
            label = profile.participantLabel
        }
    }

    enum Kind: Codable, Sendable {
        case selectPerson(topic: String, people: [Person])
        case confirmNewTopic(String)
        case identifyTopic
        case awaitingNewQuestion
    }

    enum Resolution: Equatable {
        case newQuestion(String)
        case continueTopic(String)
        case redirectTopic(String)
        case supplement(String)
        case person(Person, topic: String)
        case askForNewQuestion
        case showChoices(String)
        case finish(String)
        case ordinaryMessage
    }

    let originMessageID: UUID
    let kind: Kind
    var originalQuestion: String = ""
    var sourceRunID: UUID? = nil
    var personID: UUID? = nil
    var didShowChoices: Bool = false
    var displayedPrompt: String? = nil

    func prompt(language: AppLanguage) -> String {
        switch kind {
        case let .selectPerson(topic, people):
            let names = Self.choices(people, language: language)
            return L10n.text("想看谁的\(topic)？可以选\(names)。",
                             "Whose \(topic) would you like to look at? Choose from \(names).", language: language)
        case let .confirmNewTopic(topic):
            return L10n.text("要把\(topic)作为一个新问题来看吗？",
                             "Would you like to start a new reading about \(topic)?", language: language)
        case .identifyTopic:
            return L10n.text("你想接着问哪件事？可以告诉我上次问的主题，也可以直接说新问题。",
                             "Which earlier topic did you mean? You can name it or ask a new question.", language: language)
        case .awaitingNewQuestion:
            return L10n.text("好，你想问什么？", "What would you like to ask?", language: language)
        }
    }

    func continuedQuestion(for topic: String, language: AppLanguage) -> String {
        let original = originalQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return topic }
        return L10n.text("关于\(topic)，我想问的是「\(original)」。",
                         "About \(topic), my question is “\(original)”.", language: language)
    }

    func resolve(_ reply: String, language: AppLanguage, selfProfileID: UUID? = nil, people: [OracleProfile] = []) -> Resolution {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let choice = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
        let stop = Resolution.finish(L10n.text("好，这一问先放下。", "Okay, we can leave this question here.", language: language))
        let leaveOpen = unresolved(language: language)
        if Self.matches(choice, #"^(?:算了|(?:先|暂时)?不(?:问|看|算|聊)了|取消(?:这次|本次)?(?:问事|提问)?|先到这里|never ?mind|cancel|stop|drop it)$"#) { return stop }

        if Self.isNewQuestionChoice(choice) {
            switch kind {
            case let .confirmNewTopic(topic): return .newQuestion(topic)
            case .awaitingNewQuestion: return leaveOpen
            case .identifyTopic, .selectPerson: return .askForNewQuestion
            }
        }
        // A complete new question takes precedence even when it happens to mention a participant or earlier topic.
        let separators = "，,：:。.!！?？\n"
        if let separator = text.firstIndex(where: { separators.contains($0) }),
           Self.isNewQuestionChoice(String(text[..<separator])) {
            let remainder = text[separator...].drop { $0.isWhitespace || separators.contains($0) }
            if !remainder.isEmpty { return .newQuestion(String(remainder)) }
        }
        if case let .selectPerson(topic, people) = kind {
            // Compare a complete selection. In particular, a name inside a negation or a separate question is not a choice.
            let subject = NSRegularExpression.escapedPattern(for: topic)
            let prefix = #"^(?:(?:就|只)?(?:看|问|选)|是|我(?:想|要)(?:看|问|选)|just |only )?"#
            let suffix = "(?:的(?:" + subject + ")?|['’]s(?:\\s+" + subject + ")?)?(?:呢|吧)?$"
            let isSelf = Self.matches(choice, prefix + "(?:我自己|我|本人)" + suffix)
                || ["me", "myself", "mine", "my own"].contains(choice)
            let isOther = Self.matches(choice, prefix + "(?:对方|另一个人|另一位|他|她)" + suffix)
                || ["the other person", "the other one", "their own", "him", "her"].contains(choice)
            let chosen: [Person]
            if let index = Self.ordinal(choice, count: people.count) {
                chosen = [people[index]]
            } else if isSelf {
                chosen = people.filter { $0.id == selfProfileID }
            } else if isOther {
                chosen = people.contains { $0.id == selfProfileID } ? people.filter { $0.id != selfProfileID } : []
            } else {
                chosen = people.filter { person in
                    Self.matches(choice, prefix + NSRegularExpression.escapedPattern(for: person.label) + suffix)
                }
            }
            if chosen.count == 1 { return .person(chosen[0], topic: topic) }
            if isSelf || isOther || !chosen.isEmpty || Self.matches(choice, #"^(?:第[一二三四五六七八九十\d]+(?:个|位|人)?|\d+)$"#) {
                return leaveOpen
            }
        }
        if case let .confirmNewTopic(topic) = kind {
            if ["好", "好的", "是", "行", "好啊", "yes please", "sure", "ok", "okay"].contains(choice)
                || ConversationalIntake.isConfirmation(text) { return .newQuestion(topic) }
            if ["不", "不要", "不算", "不了", "不用", "不需要", "no", "no thanks"].contains(choice) { return stop }
            let previousOnly = #"^(?:我)?(?:只(?:想|能)?|还是)?(?:用|沿用|按|看)(?:上次|上一个|之前|原来|刚才|原|旧)(?:的)?(?:结果|盘面|盘|卦象|卦)(?:(?:看|问)(?:"# + NSRegularExpression.escapedPattern(for: topic) + #")?)?(?:就好|就行|吧)?$"#
            let continueOriginal = #"^(?:(?:接着|继续|还是)(?:看|问|用)?(?:原来|之前|刚才|上次)的(?:那个|那一个)?|(?:continue|keep) (?:the )?(?:original|previous) (?:one|reading))$"#
            if Self.matches(choice, previousOnly) || Self.matches(choice, continueOriginal)
                || Self.matches(choice, #"^(?:only |just )?(?:use|keep) (?:the |my )?(?:original|previous|saved|old) (?:reading|chart|results?)$"#) {
                if didShowChoices { return leaveOpen }
                return .showChoices(L10n.text("要单独看\(topic)，可以回复“新问题”，也可以直接发你想问的事。",
                                              "Reply “new question” to start a reading about \(topic), or send the question itself.", language: language))
            }
        }
        if case .awaitingNewQuestion = kind, let earlier = Self.explicitEarlierTopic(text) {
            if Self.isUnclear(earlier) { return leaveOpen }
            if ConversationTopicFollowUp.hasExplicitPerson(in: earlier, people: people) { return .redirectTopic(text) }
            return .continueTopic(ConversationTopicFollowUp.match(earlier)?.label(language: language) ?? earlier)
        }
        // Preserve ownership in the user's own words so the source reading can resolve it again.
        // Normalizing "her work" to "work" here would inherit the previous person's selection.
        switch kind {
        case .identifyTopic, .confirmNewTopic:
            if ConversationTopicFollowUp.hasExplicitPerson(in: text, people: people) { return .redirectTopic(text) }
        default: break
        }
        if let topic = ConversationTopicFollowUp.match(text) {
            switch kind {
            case .awaitingNewQuestion: return .newQuestion(text)
            case let .selectPerson(previous, _):
                return ConversationTopicFollowUp.match(previous) == topic ? leaveOpen : .ordinaryMessage
            case let .confirmNewTopic(previous) where ConversationTopicFollowUp.match(previous) == topic:
                return .newQuestion(previous)
            case .identifyTopic, .confirmNewTopic: return .continueTopic(topic.label(language: language))
            }
        }
        if Self.isUnclear(choice) { return leaveOpen }
        if case .identifyTopic = kind {
            var selectedOption = Self.ordinal(choice, count: 12) != nil || ["前者", "后者", "the former", "the latter"].contains(choice)
            if let subject = Self.explicitEarlierTopic(text) {
                if Self.isUnclear(subject) { return leaveOpen }
                selectedOption = Self.ordinal(subject, count: 12) != nil || ["前者", "后者", "the former", "the latter"].contains(subject)
                if !selectedOption { return .continueTopic(subject) }
            }
            if let displayedPrompt, !originalQuestion.isEmpty {
                if selectedOption {
                    guard Self.matches(displayedPrompt, #"还是|或(?:者)?|\bor\b|(?:2|二)[.．、)）]"#) else { return leaveOpen }
                } else if !Self.isDetailReply(text) { return .ordinaryMessage }
                // The offered choices are already present in the assistant's transcript turn.
                // Only the two user utterances belong in a clarified request, even for “the second one”.
                return .supplement(L10n.text("原问题：\(originalQuestion)\n用户补充：\(text)",
                                             "Original question: \(originalQuestion)\nUser clarification: \(text)", language: language))
            }
            if selectedOption { return leaveOpen }
        }
        // Free-form replies can contain a new request, a correction, or a reaction. Keep their full wording.
        if case .awaitingNewQuestion = kind { return .newQuestion(text) }
        return .ordinaryMessage
    }

    private func unresolved(language: AppLanguage) -> Resolution {
        if case let .selectPerson(_, people) = kind, !didShowChoices {
            let options = Self.choices(people, language: language)
            return .showChoices(L10n.text("可选\(options)。回复代称或序号都可以。",
                                          "The choices are \(options). Reply with a name or number.", language: language))
        }
        return .finish(L10n.text("等你想好，可以直接告诉我想问谁、想了解哪件事。",
                                 "When you’re ready, tell me who or what you’d like to ask about.", language: language))
    }

    private static func choices(_ people: [Person], language: AppLanguage) -> String {
        people.enumerated().map { "\($0.offset + 1). \($0.element.label)" }.joined(separator: language.isEnglish ? ", " : "、")
    }

    private static func ordinal(_ choice: String, count: Int) -> Int? {
        if count == 2 {
            if ["前者", "前一个", "the former"].contains(choice) { return 0 }
            if ["后者", "后一个", "the latter"].contains(choice) { return 1 }
        }
        let chinese = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "十一", "十二"]
        let english = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth"]
        return (0..<count).first { index in
            let number = String(index + 1)
            if choice == number { return true }
            let numerals = index < chinese.count ? number + "|" + chinese[index] : number
            if matches(choice, "^(?:(?:就|只)?(?:看|选|问))?第(?:" + numerals + ")(?:个|位|人|个选项)?(?:的)?$") { return true }
            return index < english.count && matches(choice, "^(?:the )?" + english[index] + "(?: (?:one|person))?$")
        }
    }

    private static func isUnclear(_ choice: String) -> Bool {
        choice.isEmpty || ConversationalIntake.isUnknown(choice) || ConversationalIntake.isConfirmation(choice)
            || matches(choice, #"^(?:嗯+|啊+|哦+|那?[这那](?:个|件事|个问题)(?:呢|吧)?|刚才(?:的|那个|那件事)?|先前的|上一个|接着问?|继续(?:问|看)?|随便|都行|还是那个|是|好(?:的)?|他(?:的)?|她(?:的)?|it|that(?: one)?|same(?: one)?|the previous one|go on|continue|whatever|him|her|hmm+|uh)$"#)
    }

    private static func explicitEarlierTopic(_ text: String) -> String? {
        let pattern = #"^(?:(?:还是|我想)?(?:接着|继续)(?:问|聊|说)(?:一下|一问)?|回到(?:刚才|之前|前面)?(?:说的|问的)?|(?:continue|go back to|keep talking about)\s+)"#
        guard let prefix = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let subject = text[prefix.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !subject.isEmpty else { return nil }
        return subject
    }

    private static func isDetailReply(_ text: String) -> Bool {
        // Compound requests, full questions and feedback need their usual conversational route.
        if ReadingExecutionPolicy.isExplicitCalculationCommand(text)
            || ReadingContinuationPolicy.explicitlyChangesScope(text)
            || !ReadingContinuationPolicy.requestedCalculationMethods(in: text).isEmpty { return false }
        if matches(text, #"[，,。；;！？!?\n].*\S|[？?]|为什么|为何|怎么|怎样|如何|什么时|能不能|要不要|该不该|会不会|能否|[吗么]\s*[。.!！]?$|^(?:what|when|where|why|how|who|can|could|would|should|will|is|are|do|does)\b"#) { return false }
        if matches(text, #"^(?:你(?:好|又|一直|太|真|到底|根本|能|别|不要|在|听)|谢谢|多谢|别再问|又问|问过了|不对|搞错了|不是这个意思|别聊|再见|不想聊|hello\b|hi\b|thanks?\b|you\b|stop\b|bye\b|that['’]s wrong\b)"#) { return false }
        return text.count <= 80 && text.split(whereSeparator: \.isWhitespace).count <= 10
    }

    private static func isNewQuestionChoice(_ text: String) -> Bool {
        let choice = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
        return matches(choice, #"^(?:(?:我想|我要|那就)?(?:换(?:个|一个)?(?:新)?(?:问题|话题)|(?:问(?:个|一个)?)?新(?:问题|话题)|问点别的|聊点别的)(?:吧)?|(?:a )?new (?:question|topic))$"#)
            || EnglishConversation.isBareTopicSwitch(choice)
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
