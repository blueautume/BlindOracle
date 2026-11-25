import XCTest
@testable import BlindOracle

final class MultiPersonReadingTests: XCTestCase {
    private struct Call: Equatable, Sendable {
        let method: OracleMethod
        let profileID: UUID
        let name: String
    }
    private actor Calls {
        private var values: [Call] = []
        func append(_ value: Call) { values.append(value) }
        func snapshot() -> [Call] { values }
    }
    private struct MethodStart: Equatable, Sendable {
        let method: OracleMethod
        let participantID: UUID?
        let index: Int
        let total: Int
    }
    private actor RegistryEvents {
        private var starts: [MethodStart] = []
        private var resultIDs: [UUID] = []
        func start(_ method: OracleMethod, person: OracleProfile?, index: Int, total: Int) {
            starts.append(MethodStart(method: method, participantID: person?.id, index: index, total: total))
        }
        func progress(_ result: OracleResult) { resultIDs.append(result.id) }
        func snapshot() -> ([MethodStart], [UUID]) { (starts, resultIDs) }
    }
    private struct SnapshotPlugin: OraclePlugin {
        let method: OracleMethod
        let calls: Calls
        var descriptor: OraclePluginDescriptor {
            NativeCalendar.descriptor(method, summary: "多人输入测试", questions: [], output: "独立人员结果")
        }
        func calculate(_ input: OracleInput) async throws -> OracleResult {
            let name = input.profile.normalizedAlias
            await calls.append(Call(method: method, profileID: input.profile.id, name: name))
            return OracleResult(method: method, headline: "独立结果", rows: [.init("输入代称", name)],
                                evidence: [.init(id: "same-rule", statement: "EVIDENCE-\(name)-\(method.rawValue)")])
        }
    }

    private func person(_ name: String, birth: String = "1995-01-02T08:00:00+08:00") -> OracleProfile {
        var profile = OracleProfile()
        profile.alias = name
        profile.sex = "男"
        profile.birthDate = ISO8601DateFormatter().date(from: birth)!
        profile.birthTimeKnown = true
        profile.birthPlace = "北京"
        profile.birthTimeZoneID = "Asia/Shanghai"
        profile.birthLatitude = 39.9
        profile.birthLongitude = 116.4
        return profile
    }
    private func plan(methods: [OracleMethod] = [.bazi], people: [OracleProfile] = []) -> OraclePlan {
        var plan = OraclePlan(intent: "合作关系", subject: "多人", methods: methods, requiredFields: [],
                              note: "分别确认参与人的资料", question: "张三和李四的合作关系如何安排？")
        plan.participantIDs = people.map(\.id)
        plan.relationship = "合作"
        return plan
    }
    private func input(people: [OracleProfile]) -> OracleInput {
        var input = OracleInput(question: "张三和李四的合作关系如何安排？", profile: person("原本人"), seed: 42, subject: "多人")
        input.participants = people
        input.relationship = "合作"
        return input
    }
    private func temporaryVault() throws -> LocalVault {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("multi-person-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return LocalVault(directory: directory)
    }
    private func removing(_ fields: [String], from value: some Encodable) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        for field in fields { object.removeValue(forKey: field) }
        return try JSONSerialization.data(withJSONObject: object)
    }
    @MainActor private func waitUntilIdle(_ store: OracleStore) async throws {
        let deadline = Date().addingTimeInterval(5)
        while store.isBusy && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(store.isBusy)
    }

    func testLegacySinglePersonJSONNeedsNoNewGroupFields() throws {
        let profile = person("张三")
        var oldProfileObject = try XCTUnwrap(JSONSerialization.jsonObject(with: removing(["alias", "birthDateText", "birthTimeText"], from: profile)) as? [String: Any])
        oldProfileObject["displayName"] = "张三"
        let oldProfile = try JSONDecoder().decode(OracleProfile.self, from: JSONSerialization.data(withJSONObject: oldProfileObject))
        XCTAssertEqual(oldProfile.id, profile.id)
        XCTAssertEqual(oldProfile.normalizedAlias, "张三")
        var request = input(people: [profile])
        request.profile = oldProfile
        let legacy = try JSONDecoder().decode(OracleInput.self, from: removing(["participants", "relationship"], from: request))
        XCTAssertNil(legacy.participants)
        XCTAssertNil(legacy.relationship)
        XCTAssertEqual(legacy.readingParticipants.map(\.id), [profile.id])

        let oldPlan = try JSONDecoder().decode(OraclePlan.self, from: removing(["participantIDs", "participantNames", "profileUpdates", "relationship"], from: plan(people: [profile])))
        XCTAssertNil(oldPlan.participantIDs)
        XCTAssertNil(oldPlan.participantNames)
        XCTAssertNil(oldPlan.profileUpdates)
        XCTAssertNil(oldPlan.relationship)
        let result = OracleResult(method: .bazi, headline: "旧结果", rows: [])
        let oldResult = try JSONDecoder().decode(OracleResult.self, from: removing(["participantID", "participantName"], from: result))
        XCTAssertNil(oldResult.participantID)
        XCTAssertNil(oldResult.participantName)
        XCTAssertEqual(oldResult.displayTitle, OracleMethod.bazi.title)
    }

    func testExplicitEmptyParticipantsDoNotReuseLegacyProfileAndIDsAreDeduplicated() {
        let first = person("张三"), second = person("李四")
        var request = input(people: [])
        XCTAssertTrue(request.readingParticipants.isEmpty)
        request.participants = [first, first, second]
        XCTAssertEqual(request.readingParticipants.map(\.id), [first.id, second.id])
        request.participants = nil
        XCTAssertEqual(request.readingParticipants.map(\.id), [request.profile.id])
    }

    @MainActor func testLegacySelfMigrationNeverPromotesFriendAfterEmptyFirstProfileIsRemoved() throws {
        var friend = OracleProfile()
        friend.alias = "张三"
        var selfPlan = plan()
        selfPlan.subject = "本人"; selfPlan.participantIDs = nil

        let emptyFirstVault = try temporaryVault()
        try emptyFirstVault.save([OracleProfile(), friend], as: "profiles")
        let withoutSelf = OracleStore(vault: emptyFirstVault, bootstrapCredential: false)
        XCTAssertEqual(withoutSelf.profiles.map(\.id), [friend.id])
        XCTAssertNil(withoutSelf.selfProfileID)
        XCTAssertTrue(withoutSelf.defaultParticipants(for: selfPlan).isEmpty)
        let restartedWithoutSelf = OracleStore(vault: emptyFirstVault, bootstrapCredential: false)
        XCTAssertNil(restartedWithoutSelf.selfProfileID)
        XCTAssertTrue(restartedWithoutSelf.defaultParticipants(for: selfPlan).isEmpty)

        let knownFirstVault = try temporaryVault()
        let originalSelf = person("李四")
        try knownFirstVault.save([originalSelf, friend], as: "profiles")
        let location = knownFirstVault.directory.appendingPathComponent("profiles.json")
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: location)) as? [[String: Any]])
        legacy[0].removeValue(forKey: "alias")
        legacy[0]["displayName"] = "李四"
        try JSONSerialization.data(withJSONObject: legacy).write(to: location, options: .atomic)
        let withSelf = OracleStore(vault: knownFirstVault, bootstrapCredential: false)
        XCTAssertEqual(withSelf.selfProfileID, originalSelf.id)
        XCTAssertEqual(withSelf.defaultParticipants(for: selfPlan).map(\.id), [originalSelf.id])
        let restartedWithSelf = OracleStore(vault: knownFirstVault, bootstrapCredential: false)
        XCTAssertEqual(restartedWithSelf.selfProfileID, originalSelf.id)
    }

    func testRegistryCalculatesPersonalMethodsForEachPersonAndEventMethodOnlyOnce() async throws {
        let first = person("张三"), second = person("李四", birth: "1996-03-04T14:00:00+08:00")
        let calls = Calls()
        let registry = PluginRegistry(plugins: [SnapshotPlugin(method: .bazi, calls: calls), SnapshotPlugin(method: .meihua, calls: calls)])
        let request = input(people: [first, second])
        let results = await registry.calculate(request, methods: [.bazi, .meihua]) { _ in }
        let personal = results.filter { $0.method == .bazi }
        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(Set(results.map(\.id)).count, 3)
        XCTAssertEqual(Set(personal.compactMap(\.participantID)), [first.id, second.id])
        XCTAssertEqual(Set(personal.compactMap(\.participantName)), ["张三", "李四"])
        for result in personal {
            XCTAssertTrue(result.displayTitle.contains(try XCTUnwrap(result.participantName)))
            XCTAssertEqual(result.rows.first?.value, result.participantName)
        }
        XCTAssertEqual(results.filter { $0.method == .meihua }.count, 1)
        XCTAssertNil(results.first { $0.method == .meihua }?.participantID)
        let recorded = await calls.snapshot()
        XCTAssertEqual(Set(recorded.filter { $0.method == .bazi }.map(\.profileID)), [first.id, second.id])
        XCTAssertEqual(recorded.filter { $0.method == .meihua }.count, 1)
        XCTAssertFalse(recorded.filter { $0.method == .bazi }.contains { $0.profileID == request.profile.id })
    }

    func testNoParticipantDoesNotExecutePersonalPluginWithUnrelatedSavedPerson() async {
        let calls = Calls()
        let registry = PluginRegistry(plugins: [SnapshotPlugin(method: .bazi, calls: calls), SnapshotPlugin(method: .meihua, calls: calls)])
        _ = await registry.calculate(input(people: []), methods: [.bazi, .meihua]) { _ in }
        let recorded = await calls.snapshot()
        XCTAssertFalse(recorded.contains { $0.method == .bazi })
        XCTAssertEqual(recorded.filter { $0.method == .meihua }.count, 1)
    }

    func testRegistryReusesOnePersonWhileCalculatingAnotherAndANewMethod() async throws {
        let first = person("张三"), second = person("李四")
        let calls = Calls(), events = RegistryEvents()
        let registry = PluginRegistry(plugins: [SnapshotPlugin(method: .bazi, calls: calls), SnapshotPlugin(method: .meihua, calls: calls)])
        let request = input(people: [first, second])
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let originalInput = try encoder.encode(request)
        var cached = OracleResult(method: .bazi, status: .partial, headline: "沿用张三盘面", rows: [.init("原始值", "保留")])
        cached.participantID = first.id; cached.participantName = first.normalizedAlias
        var duplicate = cached; duplicate.id = UUID()
        var unrelatedPerson = cached; unrelatedPerson.id = UUID(); unrelatedPerson.participantID = UUID()
        let unrelatedMethod = OracleResult(method: .qimen, headline: "无关缓存", rows: [])
        let failed = OracleResult(method: .meihua, status: .failed, headline: "上次失败", rows: [])

        let results = await registry.calculate(request, methods: [.bazi, .meihua],
            onParticipantStart: { method, person, index, total in
                await events.start(method, person: person, index: index, total: total)
            }, reusedResults: [cached, duplicate, unrelatedPerson, unrelatedMethod, failed]) { result in
                await events.progress(result)
            }

        let recorded = await calls.snapshot()
        XCTAssertEqual(recorded, [Call(method: .bazi, profileID: second.id, name: second.normalizedAlias),
                                  Call(method: .meihua, profileID: request.profile.id, name: request.profile.normalizedAlias)])
        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(results.first?.id, cached.id)
        XCTAssertEqual(results.first?.rows, cached.rows)
        XCTAssertEqual(results.filter { $0.method == .bazi }.compactMap(\.participantID), [first.id, second.id])
        XCTAssertFalse(results.contains { [duplicate.id, unrelatedPerson.id, unrelatedMethod.id, failed.id].contains($0.id) })
        let (starts, resultIDs) = await events.snapshot()
        XCTAssertEqual(starts, [MethodStart(method: .bazi, participantID: second.id, index: 1, total: 2),
                                MethodStart(method: .meihua, participantID: nil, index: 2, total: 2)])
        XCTAssertEqual(resultIDs, Array(results.dropFirst()).map(\.id))
        XCTAssertEqual(try encoder.encode(request), originalInput)
        XCTAssertEqual(cached.rows, [.init("原始值", "保留")])
    }

    func testRegistryReusesEventMethodOnceWithoutReportingNewWork() async {
        let calls = Calls(), events = RegistryEvents()
        let registry = PluginRegistry(plugins: [SnapshotPlugin(method: .meihua, calls: calls)])
        let cached = OracleResult(method: .meihua, headline: "已有梅花", rows: [])
        let duplicate = OracleResult(method: .meihua, headline: "同方法重复缓存", rows: [])
        let results = await registry.calculate(input(people: [person("张三")]), methods: [.meihua],
            onParticipantStart: { method, person, index, total in
                await events.start(method, person: person, index: index, total: total)
            }, reusedResults: [cached, duplicate]) { result in
                await events.progress(result)
            }
        let recorded = await calls.snapshot()
        let (starts, resultIDs) = await events.snapshot()
        XCTAssertTrue(recorded.isEmpty)
        XCTAssertTrue(starts.isEmpty)
        XCTAssertTrue(resultIDs.isEmpty)
        XCTAssertEqual(results.map(\.id), [cached.id])
    }

    func testRegistryDoesNotReuseOmittedPairsOrEmitConflictingCachedEvidence() async {
        let first = person("张三"), second = person("李四")
        let calls = Calls(), events = RegistryEvents()
        let registry = PluginRegistry(plugins: [SnapshotPlugin(method: .bazi, calls: calls), SnapshotPlugin(method: .meihua, calls: calls)])
        var firstCached = OracleResult(method: .bazi, headline: "张三旧盘", rows: [])
        firstCached.participantID = first.id
        var secondCached = OracleResult(method: .bazi, headline: "李四旧盘", rows: [])
        secondCached.participantID = second.id
        let eventCached = OracleResult(method: .meihua, headline: "旧梅花", rows: [])
        let omissions = [OracleMethodOmission(method: .bazi, reason: "张三本次不采用", participantID: first.id),
                         OracleMethodOmission(method: .meihua, reason: "本次不采用梅花")]
        let results = await registry.calculate(input(people: [first, second]), methods: [.bazi, .meihua], omissions: omissions,
            onParticipantStart: { method, person, index, total in
                await events.start(method, person: person, index: index, total: total)
            }, reusedResults: [firstCached, secondCached, eventCached]) { result in
                await events.progress(result)
            }
        let recorded = await calls.snapshot()
        let (starts, resultIDs) = await events.snapshot()
        XCTAssertTrue(recorded.isEmpty)
        XCTAssertTrue(starts.isEmpty)
        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(results.filter { $0.status == .complete }.map(\.id), [secondCached.id])
        XCTAssertEqual(results.filter { $0.status == .unavailable }.count, 2)
        XCTAssertEqual(resultIDs, Array(results.dropFirst()).map(\.id))
        XCTAssertFalse(results.contains { $0.id == firstCached.id || $0.id == eventCached.id })
    }

    func testRegistryRetriesFailedAndUnavailableResultsWithoutGuessingLegacyOwners() async {
        let first = person("张三"), second = person("李四")
        let calls = Calls()
        let registry = PluginRegistry(plugins: [SnapshotPlugin(method: .bazi, calls: calls)])
        var failed = OracleResult(method: .bazi, status: .failed, headline: "失败", rows: [])
        failed.participantID = first.id
        var unavailable = OracleResult(method: .bazi, status: .unavailable, headline: "不可用", rows: [])
        unavailable.participantID = second.id
        let legacy = OracleResult(method: .bazi, headline: "未归属的旧结果", rows: [])
        let results = await registry.calculate(input(people: [first, second]), methods: [.bazi],
                                               reusedResults: [failed, unavailable, legacy]) { _ in }
        let recorded = await calls.snapshot()
        XCTAssertEqual(recorded.map(\.profileID), [first.id, second.id])
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.allSatisfy { $0.status == .complete })
        XCTAssertFalse(results.contains { [failed.id, unavailable.id, legacy.id].contains($0.id) })
    }

    @MainActor func testSavingAndUpdatingNamedPeoplePreservesSeparateIDsAndHistoricalInputs() throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        let first = person("张三"), second = person("李四")
        store.saveProfile(first, creating: true)
        store.saveProfile(second, creating: true)
        let savedSecond = try XCTUnwrap(store.profiles.first { $0.id == second.id })
        var selfPlan = plan()
        selfPlan.subject = "本人"; selfPlan.participantIDs = nil
        XCTAssertTrue(store.defaultParticipants(for: selfPlan).isEmpty)
        XCTAssertEqual(store.defaultParticipants(for: plan(people: [second])).map(\.id), [second.id])
        let request = input(people: [first, second])
        store.runs = [OracleRun(input: request, plan: plan(people: [first, second]))]
        store.checkpoint()
        var updated = first
        updated.birthPlace = "上海"
        store.saveProfile(updated, creating: false)
        XCTAssertEqual(store.profiles.filter { $0.normalizedAlias == "张三" }.map(\.id), [first.id])
        XCTAssertEqual(store.profiles.first { $0.id == second.id }, savedSecond)
        XCTAssertEqual(store.runs.first?.input.participants?.first?.birthPlace, "北京")
        let restarted = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertEqual(restarted.profiles.first { $0.id == first.id }?.birthPlace, "上海")
        XCTAssertEqual(restarted.profiles.first { $0.id == second.id }?.normalizedAlias, "李四")
        XCTAssertEqual(restarted.runs.first?.input.participants?.map(\.id), [first.id, second.id])
        XCTAssertEqual(restarted.runs.first?.input.participants?.first?.birthPlace, "北京")
    }

    @MainActor func testChatLeavesTwoNewPeopleUnarchivedAndManualCorrectionUpdatesOnlySelectedProfile() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        store.send("张三，男，1995年1月2日出生；李四，女，1996年3月4日出生")
        try await waitUntilIdle(store)
        XCTAssertTrue(store.profiles.isEmpty)
        XCTAssertTrue(vault.load([OracleProfile].self, from: "profiles", fallback: []).isEmpty)
        store.saveProfile(person("张三"), creating: true)
        var li = person("李四", birth: "1996-03-04T14:00:00+08:00")
        li.sex = "女"
        store.saveProfile(li, creating: true)
        let first = try XCTUnwrap(store.profiles.first { $0.normalizedAlias == "张三" })
        let second = try XCTUnwrap(store.profiles.first { $0.normalizedAlias == "李四" })
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNotEqual(first.birthDate, second.birthDate)
        store.send("更正张三的出生时间和出生地。")
        try await waitUntilIdle(store)
        let prefilled = try XCTUnwrap(store.intakeParticipants.first)
        XCTAssertEqual(prefilled.id, first.id)
        XCTAssertEqual(prefilled.birthDate, first.birthDate)
        XCTAssertEqual(prefilled.birthPlace, "北京")
        var draft = ProfileFormDraft(profile: prefilled)
        draft.setBirthTime(try XCTUnwrap(ISO8601DateFormatter().date(from: "1995-01-02T08:30:00+08:00")))
        draft.profile.birthPlace = "广州"
        draft.setBirthCoordinates(latitude: 23.13, longitude: 113.26)
        XCTAssertTrue(store.confirmGroupIntake(profiles: [try draft.validatedProfile()], numbers: [],
                                               editedFields: [first.id: [.birthTime, .birthPlace]], sessionID: store.intakeSessionID))
        let updated = try XCTUnwrap(store.profiles.first { $0.id == first.id })
        XCTAssertEqual(updated.birthTimeText, "08:30")
        XCTAssertEqual(updated.birthPlace, "广州")
        XCTAssertEqual(store.profiles.first { $0.id == second.id }, second)
        XCTAssertEqual(store.profiles.filter { $0.normalizedAlias == "张三" }.count, 1)
        let restarted = OracleStore(vault: vault, bootstrapCredential: false)
        XCTAssertEqual(restarted.profiles.first { $0.id == first.id }?.birthTimeText, "08:30")
        XCTAssertEqual(restarted.profiles.first { $0.id == first.id }?.birthPlace, "广州")
        let restoredSecond = try XCTUnwrap(restarted.profiles.first { $0.id == second.id })
        XCTAssertEqual(restoredSecond.normalizedAlias, second.normalizedAlias)
        XCTAssertEqual(restoredSecond.birthDate, second.birthDate)
        XCTAssertEqual(restoredSecond.birthDateText, second.birthDateText)
        XCTAssertEqual(restoredSecond.birthTimeText, second.birthTimeText)
        XCTAssertEqual(restoredSecond.unknownFields, second.unknownFields)
    }

    @MainActor func testAmbiguousSameNameChatCannotMergeEitherSavedPerson() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        let first = person("张三")
        var second = person("张三", birth: "2001-03-04T14:00:00+08:00")
        second.birthPlace = "上海"
        store.saveProfile(first, creating: true)
        store.saveProfile(second, creating: true)
        let before = store.profiles.filter { $0.normalizedAlias == "张三" }
        XCTAssertEqual(Set(before.map(\.id)), [first.id, second.id])
        store.send("张三出生地广州")
        try await waitUntilIdle(store)
        let after = store.profiles.filter { $0.normalizedAlias == "张三" }
        XCTAssertEqual(after, before)

        let previousSelf = person("李四")
        store.saveProfile(previousSelf, creating: true)
        store.setSelfProfile(id: previousSelf.id)
        store.send("我是张三")
        try await waitUntilIdle(store)
        XCTAssertEqual(store.selfProfileID, previousSelf.id)
        var selfPlan = plan()
        selfPlan.subject = "本人"; selfPlan.participantIDs = nil
        XCTAssertEqual(store.defaultParticipants(for: selfPlan).map(\.id), [previousSelf.id])
    }

    @MainActor func testSelfAndNewPersonStatementsCannotOverwritePendingOtherPersonsBirthDate() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        let selected = person("张三"), own = person("李四", birth: "1996-03-04T14:00:00+08:00")
        store.saveProfile(selected, creating: true)
        store.saveProfile(own, creating: true)
        store.setSelfProfile(id: own.id)
        var pending = plan(people: [selected])
        pending.subject = "他人"
        let selfStatement = "我的生日是1991年2月3日"
        store.pendingPlan = pending
        store.send(selfStatement)
        try await waitUntilIdle(store)
        XCTAssertEqual(store.profiles.first { $0.id == selected.id }?.birthDate, selected.birthDate)
        XCTAssertEqual(store.profiles.first { $0.id == own.id }?.birthDate, own.birthDate)

        let wronglyAssigned = ProfileUpdate(id: selected.id, alias: selected.normalizedAlias, birthDate: "1991-02-03")
        XCTAssertTrue(ProfileDirectory.groundedUpdates([wronglyAssigned], in: selfStatement,
                                                       profiles: store.profiles, contextIDs: [own.id]).isEmpty)
        let unnamed = ProfileUpdate(birthDate: "1991-02-03")
        let groundedSelf = ProfileDirectory.groundedUpdates([unnamed], in: selfStatement,
                                                            profiles: store.profiles, contextIDs: [own.id])
        XCTAssertEqual(groundedSelf.map(\.id), [own.id])

        let newPersonStatement = "另外一位朋友出生日期2000年1月1日"
        store.pendingPlan = pending
        store.send(newPersonStatement)
        try await waitUntilIdle(store)
        XCTAssertEqual(store.profiles.first { $0.id == selected.id }?.birthDate, selected.birthDate)
        XCTAssertEqual(store.profiles.first { $0.id == own.id }?.birthDate, own.birthDate)
        XCTAssertTrue(ProfileDirectory.groundedUpdates([ProfileUpdate(birthDate: "2000-01-01")], in: newPersonStatement,
                                                       profiles: store.profiles, contextIDs: []).isEmpty)
        store.pendingPlan = pending
        store.send("出生日期1992年4月5日")
        try await waitUntilIdle(store)
        XCTAssertEqual(store.profiles.first { $0.id == selected.id }?.birthDate, selected.birthDate)
        XCTAssertEqual(store.profiles.first { $0.id == own.id }?.birthDate, own.birthDate)
        XCTAssertEqual(store.intakeParticipants.first?.birthDate, selected.birthDate)
    }

    @MainActor func testGroupTarotWithoutTwoParticipantsOpensUnifiedFormBeforeInteraction() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        store.send("我们一起用塔罗看看友情")
        try await waitUntilIdle(store)
        XCTAssertEqual(store.pendingPlan?.subject, "多人")
        XCTAssertEqual(store.pendingPlan?.methods, [.tarot])
        XCTAssertTrue(store.showIntake)
        XCTAssertTrue(store.pendingPlan?.requestedFields?.isEmpty ?? true)
        XCTAssertEqual(store.phase, .awaitingIntake)
        XCTAssertNil(store.pendingInteraction)
        XCTAssertFalse(store.showInteraction)
        XCTAssertTrue(store.runs.isEmpty)
    }

    @MainActor func testGroupIntakeRequiresTwoDistinctPeopleAndKeepsAnonymousSnapshot() async throws {
        let vault = try temporaryVault()
        let store = OracleStore(vault: vault, bootstrapCredential: false)
        let first = person("张三"), second = person("李四")
        store.pendingPlan = plan(people: [first, second])
        store.confirmGroupIntake(profiles: [first, first], numbers: [])
        XCTAssertTrue(store.runs.isEmpty)
        XCTAssertNotNil(store.pendingPlan)
        var unnamed = second
        unnamed.alias = nil
        store.confirmGroupIntake(profiles: [first, unnamed], numbers: [])
        try await waitUntilIdle(store)
        let run = try XCTUnwrap(store.runs.first)
        XCTAssertEqual(run.input.participants?.map(\.id), [first.id, second.id])
        XCTAssertEqual(run.input.participants?.last?.participantLabel, unnamed.anonymousCode)
        XCTAssertEqual(run.input.relationship, "合作")
        XCTAssertEqual(Set(run.results.compactMap(\.participantID)), [first.id, second.id])
        XCTAssertTrue(store.profiles.isEmpty)
        XCTAssertTrue(vault.load([OracleProfile].self, from: "profiles", fallback: []).isEmpty)
    }

    func testAIPayloadIncludesEachPersonsSameMethodEvidenceWithoutMerging() async throws {
        let first = person("张三"), second = person("李四")
        let calls = Calls()
        let registry = PluginRegistry(plugins: [SnapshotPlugin(method: .bazi, calls: calls)])
        let request = input(people: [first, second])
        let results = await registry.calculate(request, methods: [.bazi]) { _ in }
        let run = OracleRun(input: request, plan: plan(people: [first, second]), results: results)
        let payload = try ReadingContextBuilder.payload(run: run)
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(payload.contains(first.id.uuidString))
        XCTAssertTrue(payload.contains(second.id.uuidString))
        XCTAssertTrue(payload.contains("EVIDENCE-张三-bazi"))
        XCTAssertTrue(payload.contains("EVIDENCE-李四-bazi"))
        XCTAssertTrue(payload.contains("合作"))
    }

    func testMultiplePeopleKeepIndependentResultsWithDisagreementsInTheBody() throws {
        let first = person("张三"), second = person("李四")
        var firstResult = OracleResult(method: .bazi, headline: "第一人的盘面", rows: [])
        firstResult.participantID = first.id; firstResult.participantName = first.normalizedAlias
        var secondResult = OracleResult(method: .bazi, headline: "第二人的盘面", rows: [])
        secondResult.participantID = second.id; secondResult.participantName = second.normalizedAlias
        var run = OracleRun(input: input(people: [first, second]), plan: plan(methods: [.bazi, .meihua], people: [first, second]),
                            results: [firstResult, secondResult, .init(method: .meihua, headline: "问事结果", rows: [])])
        run.synthesis = ReadingSynthesis(text: "张三的盘面倾向先沟通，李四的盘面倾向先核对分工；分歧在于推进条件尚未一致。")
        let encoded = try JSONEncoder().encode(run)
        let decoded = try JSONDecoder().decode(OracleRun.self, from: encoded)
        XCTAssertEqual(decoded.results.filter { $0.method == .bazi }.compactMap(\.participantID), [first.id, second.id])
        XCTAssertEqual(decoded.synthesis?.text, run.synthesis?.text)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(object["weightsSnapshot"])
        XCTAssertNil(object["selectedAlternative"])
        let synthesis = try XCTUnwrap(object["synthesis"] as? [String: Any])
        XCTAssertNil(synthesis["alternatives"])
    }
}
