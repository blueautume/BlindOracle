import Foundation
import NaturalLanguage

enum ConversationTopicFollowUp {
    enum Topic: CaseIterable, Sendable {
        case career, relationship, finances, studies, travel, family, housing, health

        var label: String { label(language: .current) }

        func label(language: AppLanguage) -> String {
            func name(_ chinese: String, _ english: String) -> String { L10n.text(chinese, english, language: language) }
            return switch self {
            case .career: name("工作", "work")
            case .relationship: name("感情", "relationships")
            case .finances: name("财运", "finances")
            case .studies: name("学业", "studies")
            case .travel: name("出行", "travel")
            case .family: name("家庭", "family")
            case .housing: name("住房", "housing")
            case .health: name("健康", "health")
            }
        }

        /// Used only after the user chooses a new reading of this broad topic.
        var overviewMethods: [OracleMethod] {
            switch self {
            case .career, .finances: [.ziwei, .bazi]
            case .relationship: [.tarot, .ziwei]
            case .studies, .family: [.tarot]
            case .travel, .housing: [.liuyao]
            case .health: []
            }
        }

        fileprivate var names: [String] {
            switch self {
            case .career: ["工作", "事业", "职业", "职场", "工作运", "事业运", "work", "job", "career"]
            case .relationship: ["感情", "恋爱", "爱情", "婚姻", "结婚", "姻缘", "情感", "桃花", "感情运", "relationships", "relationship", "love", "love life", "romance", "marriage"]
            case .finances: ["财运", "财务", "财富", "收入", "钱财", "finances", "finance", "money", "income"]
            case .studies: ["学业", "学习", "考试", "升学", "studies", "school", "education", "exams"]
            case .travel: ["出行", "旅行", "出差", "travel", "trips"]
            case .family: ["家庭", "家人", "亲情", "family"]
            case .housing: ["住房", "房子", "买房", "搬家", "housing", "moving"]
            case .health: ["健康", "身体", "health", "wellbeing"]
            }
        }

        fileprivate var evidenceTopic: String {
            switch self {
            case .career: "career"
            case .relationship: "relationship"
            case .finances: "finance"
            case .studies: "education"
            case .travel: "travel"
            case .family: "family"
            case .housing: "housing"
            case .health: "health"
            }
        }

        fileprivate var palaceLabels: [String] {
            switch self {
            case .career: ["官禄", "Career palace"]
            case .relationship: ["夫妻", "Partner palace"]
            case .finances: ["财帛", "Wealth palace"]
            case .travel: ["迁移", "Travel palace"]
            case .family: ["父母", "兄弟", "子女", "Parents palace", "Siblings palace", "Children palace"]
            case .housing: ["田宅", "Property palace"]
            case .studies, .health: []
            }
        }
    }

    /// Only standalone topic labels qualify. Preserve complete questions,
    /// negations, explicit calculations and changes of time for the planner.
    static func match(_ text: String, people: [OracleProfile] = []) -> Topic? {
        parse(text, people: people)?.topic
    }

    static func hasExplicitPerson(in text: String, people: [OracleProfile]) -> Bool {
        parse(text, people: people)?.person != nil
    }

    /// A label to use in a clarification after planning failed. Unlike a
    /// recognized overview topic, this does not imply chart coverage or methods.
    static func namedSubject(in text: String) -> String? {
        let wording = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wording.isEmpty, wording.count <= 64, match(wording) == nil else { return nil }
        let zh = #"[\p{Han}]{2,16}"#
        let explicit = #"^(?:(?:我)?(?:想问|想聊|想了解)|换个话题[，,：:]?\s*(?:我想问|想问|聊聊|问问)?|改问)("#
            + zh + #")(?:这?方面|这个话题|这件事)[呢吧]?[？?。！!]*$"#
        let short = #"^(?:那|还有|至于|接着问|继续问|想问|改问)?("# + zh + #")呢[？?。！!]*$"#
        let english = #"^(?:what about|how about|(?:i(?:'d like| want) to|let['’]s) (?:ask|talk) about)\s+(?:the |a |an )?([a-z]+(?:[ -][a-z]+){0,3})[?.!]*$"#
        let source = wording as NSString
        for pattern in [explicit, short, english] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let hit = regex.firstMatch(in: wording, range: NSRange(location: 0, length: source.length)) else { continue }
            let name = source.substring(with: hit.range(at: 1))
            return isSpecificNounPhrase(name, language: pattern == english ? .english : .simplifiedChinese) ? name : nil
        }
        return nil
    }

    private static func isSpecificNounPhrase(_ name: String, language: NLLanguage) -> Bool {
        guard match(name) == nil, !ReadingContinuationPolicy.mentionsMethod(in: name) else { return false }
        // Generic nouns, dates and deictic terms can tag as nouns too.
        let vague = #"以前|以后|刚才|上次|下次|未来|之前|之后|牌面|卦象|命盘|盘面|排盘|重算|重抽|再算|时间|时候|时机|日期|[本这上下前后明今昨去](?:半?[年月周天]|半年|星期)|[一二三四五六七八九十]+[年月周日天]|对方|双方|别人|本人|同一个|另外|问题|事情|话题|\b(?:previous|next|last|same|other|future|past|tomorrow|today|yesterday|time|date|week|month|year|question|topic)\b"#
        let generic = ["选择", "安排", "计划", "方案", "项目", "方法", "结果", "资料", "情况", "方面", "意思",
                       "plan", "project", "result", "method", "details", "situation"]
        guard !EnglishConversation.matches(name, vague), !generic.contains(name.lowercased()) else { return false }

        // Only promote standalone nouns and noun compounds. E.g. 创业 in
        // 创业项目 is a nominal modifier; a free imperative before 项目 is not.
        let compound = #"^(?:(?:创业|合作|毕业|科研|留学|租赁)(?:项目|论文|合同|申请)|(?:startup|research|rental|job) (?:project|contract|application))$"#
        if EnglishConversation.matches(name, compound) { return true }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = name
        let range = name.startIndex..<name.endIndex
        tagger.setLanguage(language, range: range)
        let words = tagger.tags(in: range, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace])
        let modifiers: Set<String> = ["创业", "毕业", "留学", "设计", "租赁", "研究"]
        let nounEndings: Set<String> = ["领养", "摄影", "培训", "规划"]
        guard let last = words.last, words.contains(where: { $0.0 == .noun }),
              last.0 == .noun || (words.count > 1 && nounEndings.contains(String(name[last.1]))) else { return false }
        return words.dropLast().allSatisfy { token in
            token.0 == .noun || modifiers.contains(String(name[token.1]))
        }
    }

    private static let topicsByName = Dictionary(uniqueKeysWithValues: Topic.allCases.flatMap { topic in
        topic.names.map { ($0, topic) }
    })

    private static func alternatives(_ values: [String]) -> String {
        values.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")
    }

    private static let topicPattern = "(" + alternatives(Array(topicsByName.keys)) + ")"

    private static func parse(_ text: String, people: [OracleProfile]) -> (topic: Topic, person: String?)? {
        let wording = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = people.map(\.participantLabel).filter { wording.localizedCaseInsensitiveContains($0) }
        let zhPeople = alternatives(["我自己", "我", "本人", "对方", "另一位", "他", "她"] + labels)
        let enPeople = alternatives(["my", "his", "her", "the other person's", "the other person’s"] + labels.map { $0 + "'s" } + labels.map { $0 + "’s" })
        let zh = #"^(?:(?:那|那么|还有|至于|接着|继续|再|我想|就|只)\s*)*(?:(?:问问|问|看看|看)\s*)?(?:("#
            + zhPeople + #")(?:的)?\s*)?"# + topicPattern + #"(?:方面|这方面)?(?:呢|怎么样|如何|吧)?[？?。.!！\s]*$"#
        let en = #"^(?:(?:and|then)\s+)?(?:(?:what about|how about|as for|let['’]s (?:talk|ask) about)\s+)?(?:("#
            + enPeople + #")\s+)?"# + topicPattern + #"[?.!\s]*$"#
        let source = wording as NSString
        for pattern in [zh, en] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: wording, range: NSRange(location: 0, length: source.length)),
                  let topic = topicsByName[source.substring(with: match.range(at: 2)).lowercased()] else { continue }
            let person = match.range(at: 1)
            return (topic, person.location == NSNotFound ? nil : source.substring(with: person))
        }
        return nil
    }

    /// A missing or deleted latest answer cannot lend an older reading.
    /// Clarification recovery can supply its own previously captured source ID.
    static func context(in transcript: [ChatMessage], runs: [OracleRun]) -> OracleRun? {
        guard let latest = transcript.last(where: { $0.isConversationTurn || $0.deletedRunID != nil }),
              latest.role == .assistant, latest.deletedRunID == nil, let id = latest.runID else { return nil }
        return runs.first { $0.id == id }
    }

    static func candidates(in anchor: OracleRun) -> [OracleProfile] { anchor.input.readingParticipants }

    /// An explicit self or other-person reference must not silently select the
    /// only person when that person contradicts the wording.
    static func selection(for wording: String, in anchor: OracleRun, selfProfileID: UUID?,
                          previousPersonID: UUID? = nil) -> OracleProfile? {
        let people = candidates(in: anchor)
        guard let parsed = parse(wording, people: people) else { return nil }
        guard let target = parsed.person?.lowercased() else {
            if let previousPersonID { return people.first { $0.id == previousPersonID } }
            return people.count == 1 ? people[0] : nil
        }
        switch target {
        case "我", "我自己", "本人", "my":
            if let selfProfileID { return people.first { $0.id == selfProfileID } }
            return anchor.input.subject == "本人" && people.count == 1 ? people[0] : nil
        case "对方", "另一位", "the other person's", "the other person’s":
            guard let basis = previousPersonID ?? selfProfileID, people.contains(where: { $0.id == basis }) else {
                return anchor.input.subject == "他人" && people.count == 1 ? people[0] : nil
            }
            let others = people.filter { $0.id != basis }
            return others.count == 1 ? others[0] : nil
        case "他", "她", "his", "her":
            let others = selfProfileID.map { id in people.filter { $0.id != id } }
                ?? (anchor.input.subject == "他人" ? people : [])
            return others.count == 1 ? others[0] : nil
        default:
            let name = target.replacingOccurrences(of: #"['’]s$"#, with: "", options: .regularExpression)
            let named = people.filter { $0.participantLabel.lowercased() == name }
            return named.count == 1 ? named[0] : nil
        }
    }

    /// A transient view for interpretation. Preserve the source ID, chart
    /// time and confirmed person. Rebuild the input and plan so a
    /// previous draw, relationship, question or synthesis cannot enter the reply.
    static func sourceRun(for topic: Topic, wording: String, in anchor: OracleRun, personID: UUID?,
                          selfProfileID: UUID? = nil) -> OracleRun? {
        let people = candidates(in: anchor)
        let selected: OracleProfile?
        if let personID { selected = people.first { $0.id == personID } }
        else { selected = people.count == 1 ? people[0] : nil }
        guard let person = selected else { return nil }

        let results = anchor.results.compactMap { result -> OracleResult? in
            guard result.method.usesPersonalProfile, result.status == .complete || result.status == .partial,
                  result.participantID == person.id || (result.participantID == nil && people.count == 1) else { return nil }
            guard var projection = projected(result, for: topic) else { return nil }
            projection.participantID = person.id
            projection.participantName = person.participantLabel
            return projection
        }
        guard !results.isEmpty else { return nil }
        let subject: String
        if let selfProfileID { subject = person.id == selfProfileID ? "本人" : "他人" }
        else if people.count == 1 { subject = anchor.input.subject }
        else { subject = person.participantLabel }
        let input = OracleInput(question: wording, profile: CastingLocationDraft.applying(anchor.input.profile, to: person), castingDate: anchor.input.castingDate,
                                seed: anchor.input.seed, subject: subject, participants: [person])
        let methods = OracleMethod.allCases.filter { method in results.contains { $0.method == method } }
        let plan = OraclePlan(intent: topic.label, subject: subject, methods: methods, requiredFields: [], note: "", question: wording)
        return OracleRun(id: anchor.id, input: input, plan: plan, results: results, completedAt: anchor.completedAt)
    }

    private static func projected(_ result: OracleResult, for topic: Topic) -> OracleResult? {
        // Health questions must be scoped in conversation. A natal chart has
        // no medical evidence to project, including nominal "health" palaces.
        guard topic != .health else { return nil }
        var projection = result
        projection.evidence = result.evidence.filter { $0.topic == topic.evidenceTopic }
        let rows = result.rows.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        switch result.method {
        case .bazi:
            // This method returns the birth pillars themselves, independently
            // of the original question. They support a limited personal reading.
            guard [.career, .relationship, .finances, .studies].contains(topic),
                  rows.contains(where: { ["日柱", "Day pillar", "日主", "Day Master"].contains($0.label) }) else { return nil }
            projection.rows = rows.filter { row in
                let labels = ["年柱", "月柱", "日柱", "时柱", "日主", "天干十神", "地支藏干", "起运", "交运", "大运",
                              "Year pillar", "Month pillar", "Day pillar", "Hour pillar", "Day Master", "Ten Gods",
                              "Hidden stems", "Luck cycle", "Gregorian cycle", "Current luck", "本次起问"]
                return labels.contains(where: row.label.hasPrefix)
            }
            projection.evidence += result.evidence.filter { ["personal", "uncertainty"].contains($0.topic) }
        case .ziwei:
            projection.rows = rows.filter { row in
                topic.palaceLabels.contains { row.label.hasPrefix($0) }
            }
        case .astrology:
            let labels: [String]
            switch topic {
            case .career: labels = ["天顶 MC", "Midheaven (MC)", "第10宫宫头", "House 10 cusp"]
            case .relationship: labels = ["第7宫宫头", "House 7 cusp", "本命金星", "Natal Venus"]
            case .finances: labels = ["第2宫宫头", "House 2 cusp"]
            case .family, .housing: labels = ["第4宫宫头", "House 4 cusp"]
            case .studies, .travel: labels = ["第9宫宫头", "House 9 cusp"]
            case .health: labels = []
            }
            projection.rows = rows.filter { labels.contains($0.label) }
        default: return nil
        }
        guard !projection.rows.isEmpty || !projection.evidence.isEmpty else { return nil }
        projection.headline = result.method.progressName
        return projection
    }
}
