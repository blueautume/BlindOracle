import XCTest
@testable import BlindOracle

@MainActor final class HomeQuestionTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func defaults() -> UserDefaults {
        let name = "test.homeQuestions." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    private func questions(_ count: Int) -> [HomeQuestion] {
        (0..<count).map { index in
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012x", index))!
            return HomeQuestion(id: id, zhHans: "问题\(index)", en: "Question \(index)")
        }
    }

    func testRefreshUsesWholePoolAndMinimizesAdjacentRepeatsAcrossCycles() async {
        for count in [4, 5, 6, 7, 20] {
            let all = questions(count)
            let store = HomeQuestions(defaults: defaults())
            await store.load(for: "user", environment: .production, now: date, timeZone: utc) { all }
            var previous = Set<UUID>()
            var firstDraws: [UUID] = []
            for _ in 0..<50 {
                let now = store.visible.map(\.id)
                XCTAssertEqual(Set(now).count, 3)
                XCTAssertLessThanOrEqual(previous.intersection(now).count, max(0, 6 - count), "pool size \(count)")
                firstDraws += now
                previous = Set(now)
                store.refresh()
            }
            XCTAssertEqual(Set(firstDraws.prefix(count)).count, count)
        }
    }

    func testAccountDayLanguageAndSavedRefreshOnDifferentDevices() async {
        let all = questions(30)
        let disk = defaults()
        let first = HomeQuestions(defaults: disk)
        let second = HomeQuestions(defaults: defaults())
        await first.load(for: "USER", environment: .sandbox, now: date, timeZone: utc) { all }
        await second.load(for: "user", environment: .sandbox, now: date, timeZone: utc) { all.reversed() }
        let original = first.visible
        XCTAssertEqual(original, second.visible)
        XCTAssertEqual(original.first?.text(in: .english), original.first?.en)
        XCTAssertEqual(original.first?.text(in: .simplifiedChinese), original.first?.zhHans)

        first.refresh()
        let refreshed = first.visible
        let restored = HomeQuestions(defaults: disk)
        await restored.load(for: "user", environment: .sandbox, now: date, timeZone: utc) { throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(restored.visible, refreshed)
        await second.load(for: "another-user", environment: .sandbox, now: date, timeZone: utc) { all }
        XCTAssertNotEqual(second.visible, original)
        let tomorrow = date.addingTimeInterval(86_400)
        await restored.load(for: "user", environment: .sandbox, now: tomorrow, timeZone: utc) { all }
        await second.load(for: "user", environment: .sandbox, now: tomorrow, timeZone: utc) { all }
        XCTAssertEqual(restored.visible, second.visible)
        XCTAssertNotEqual(second.visible, original)
    }

    func testCacheRespectsEditsRemovalsAndEmptyCatalogByEnvironment() async {
        let disk = defaults()
        let store = HomeQuestions(defaults: disk)
        await store.load(for: nil, environment: .production) { throw URLError(.cannotConnectToHost) }
        XCTAssertEqual(store.visible, HomeQuestion.bundled)
        XCTAssertFalse(store.canRefresh)
        store.refresh()
        XCTAssertEqual(store.visible, HomeQuestion.bundled)

        let all = questions(8)
        await store.load(for: nil, environment: .production) { all }
        let removed = store.visible[1].id
        let updated = all.filter { $0.id != removed }.map { HomeQuestion(id: $0.id, zhHans: "新" + $0.zhHans, en: "New " + $0.en) }
        await store.load(for: nil, environment: .production) { updated }
        XCTAssertEqual(store.visible.count, 3)
        XCTAssertTrue(store.visible.allSatisfy { $0.id != removed && $0.en.hasPrefix("New ") })
        let guestVisible = store.visible
        let relaunched = HomeQuestions(defaults: disk)
        await relaunched.load(for: nil, environment: .production) { throw URLError(.timedOut) }
        XCTAssertEqual(relaunched.visible, guestVisible)
        await relaunched.load(for: "user", environment: .production) { Array(updated.prefix(2)) }
        XCTAssertEqual(relaunched.visible.count, 2)
        XCTAssertFalse(relaunched.canRefresh)
        await relaunched.load(for: "user", environment: .production) { [] }
        await relaunched.load(for: "user", environment: .production) { throw URLError(.timedOut) }
        XCTAssertTrue(relaunched.visible.isEmpty)
        await relaunched.load(for: "user", environment: .sandbox) { throw URLError(.timedOut) }
        XCTAssertEqual(relaunched.visible, HomeQuestion.bundled)
    }

    func testSlowResponseCannotReplaceAnotherAccountOrEnvironment() async {
        let store = HomeQuestions(defaults: defaults())
        let first = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let synced = Task {
            await store.load(for: "first", environment: .sandbox) {
                first.continuation.yield()
                for await _ in resume.stream { break }
                return HomeQuestion.bundled
            }
        }
        for await _ in first.stream { break }
        await store.load(for: "second", environment: .production) { [] }
        resume.continuation.yield()
        await synced.value
        XCTAssertTrue(store.visible.isEmpty)
    }
}
