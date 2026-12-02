import Foundation
import XCTest
@testable import BlindOracle

@MainActor final class HistoryCloudBackupTests: XCTestCase {
    private func temporaryRoot() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CloudBackupTests-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func settings() -> UserDefaults {
        let name = "CloudBackupTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    private func store(_ root: URL) -> OracleStore {
        OracleStore(vault: LocalVault(directory: root.appendingPathComponent(UUID().uuidString)), bootstrapCredential: false)
    }

    func testFreshDeviceFindsBackupBeforeOptInAndRestoresThroughLocalVault() async throws {
        let root = temporaryRoot()
        let folder = root.appendingPathComponent("cloud")
        let original = store(root)
        var person = OracleProfile()
        person.alias = "云端合成样例"
        XCTAssertTrue(original.saveProfile(person, creating: true))
        let first = HistoryCloudBackup(testCloudDirectory: folder, defaults: settings())
        await first.configure(ownerID: "owner-a", store: original)
        XCTAssertFalse(first.isEnabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        await first.enable()
        XCTAssertEqual(first.snapshots.count, 1, first.statusText)
        let expected = try XCTUnwrap(first.snapshots.first)
        await first.backUpNow()
        XCTAssertEqual(first.snapshots, [expected], first.statusText)
        first.deactivate()

        let installed = store(root)
        let fresh = HistoryCloudBackup(testCloudDirectory: folder, defaults: settings())
        await fresh.configure(ownerID: "owner-a", store: installed)
        XCTAssertFalse(fresh.isEnabled)
        XCTAssertEqual(fresh.snapshots, [expected])
        await fresh.enable()
        XCTAssertEqual(fresh.snapshots, [expected], "An empty vault must not replace the existing cloud version.")
        fresh.disable()
        await fresh.restore(expected)
        XCTAssertEqual(installed.profiles.map(\.id), [person.id], fresh.statusText)
        XCTAssertFalse(fresh.isEnabled)
        fresh.deactivate()
    }

    func testSwitchingUsersPartitionsVersionsAndRequiresNewConsentOnReturn() async throws {
        let root = temporaryRoot()
        let folder = root.appendingPathComponent("cloud")
        let sharedDefaults = settings()
        let local = store(root)
        var person = OracleProfile(); person.alias = "A"
        XCTAssertTrue(local.saveProfile(person, creating: true))
        let cloud = HistoryCloudBackup(testCloudDirectory: folder, defaults: sharedDefaults)
        await cloud.configure(ownerID: "owner-a", store: local)
        await cloud.enable()
        let first = try XCTUnwrap(cloud.snapshots.first, cloud.statusText)
        cloud.deactivate()
        // Simulate the app being restarted and another user opening the same on-device library.
        let other = HistoryCloudBackup(testCloudDirectory: folder, defaults: sharedDefaults)
        await other.configure(ownerID: "owner-b", store: local)
        XCTAssertTrue(other.snapshots.isEmpty)
        XCTAssertFalse(other.isEnabled)
        var second = OracleProfile(); second.alias = "B"
        XCTAssertTrue(local.saveProfile(second, creating: true))
        await other.restore(first)
        await other.configure(ownerID: "owner-a", store: local)
        XCTAssertFalse(other.isEnabled)
        XCTAssertEqual(other.snapshots, [first])
        await other.backUpNow()
        XCTAssertEqual(other.snapshots, [first])
        other.deactivate()
    }

    func testRetentionOnlyRetiresConfirmedVersionsFromTheWritingDevice() async throws {
        let root = temporaryRoot(), local = store(root)
        let folder = root.appendingPathComponent("cloud")
        var person = OracleProfile(); person.alias = "a"
        XCTAssertTrue(local.saveProfile(person, creating: true))
        let first = HistoryCloudBackup(testCloudDirectory: folder, defaults: settings())
        await first.configure(ownerID: "owner", store: local)
        await first.enable()
        let olderDevice = try XCTUnwrap(first.snapshots.first)
        first.deactivate()

        let second = HistoryCloudBackup(testCloudDirectory: folder, defaults: settings())
        await second.configure(ownerID: "owner", store: local)
        await second.enable()
        for n in 1...8 {
            person.alias = "b-\(n)"
            XCTAssertTrue(local.saveProfile(person, creating: false))
            await second.backUpNow()
        }
        // All writes happen within half an hour, so only the latest slot has matured on either device.
        let versions = Set(second.snapshots.map(\.id))
        XCTAssertLessThan(versions.count, 10, second.statusText)
        XCTAssertTrue(second.snapshots.contains(olderDevice))
        XCTAssertEqual(second.restorePoints.count, 2)
        XCTAssertTrue(second.restorePoints.contains { $0.snapshot == olderDevice && $0.slots.contains(.latest) })
        await second.refresh()
        XCTAssertEqual(Set(second.snapshots.map(\.id)), versions, second.statusText)
        second.deactivate()
    }

    func testLegacyV1CloudFileRemainsDiscoverableAndRestoresWithLocalEditsTakingPrecedence() async throws {
        let root = temporaryRoot(), local = store(root)
        let folder = root.appendingPathComponent("cloud")
        let owner = "471beeebe5182262e215c7040f4f783ba79c30e8575c1da504a5b82bd6e9ab69"
        let archiveDirectory = folder.appendingPathComponent("HistoryBackups/v1/" + owner)
        try FileManager.default.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)

        // Frozen v1 wire format and immutable filename from the pre-retention schema.
        // The current app's encoder is intentionally not used to construct the fixture.
        let payload = #"{"date":"2025-01-01T00:00:00Z","history":{"activeConversationID":"00000000-0000-4000-8000-000000000002","conversations":[],"schemaVersion":1},"profiles":[{"alias":"V1 archive","birthPlace":"","birthTimeKnown":true,"birthTimeZoneID":"UTC","currentPlace":"","currentTimeZoneID":"UTC","declaredUnknownFields":[],"id":"00000000-0000-4000-8000-000000000001","sex":"unspecified","unknownFields":[],"updatedAt":"2025-01-01T00:00:00Z"}],"readings":[],"schemaVersion":1,"selfProfileID":"00000000-0000-4000-8000-000000000001"}"#
        let filename = "v1~471beeebe5182262e215~1735689600000~00000000-0000-4000-8000-000000000003~0~1~0~UUE=~1fb083dc250226a94a8222d99383ed7393ea5ebc80220e8ef6b257124e4a50ad.bohistory"
        var bytes = Data("BlindOracle-History-1\n".utf8)
        bytes.append(try XCTUnwrap(Data(base64Encoded: "yufYGB0fT3+XprlVJw+NWmRH0GvtSfYfPO/9W4or4Ls=")))
        bytes.append(contentsOf: payload.utf8)
        let file = archiveDirectory.appendingPathComponent(filename)
        try bytes.write(to: file)

        let cloud = HistoryCloudBackup(testCloudDirectory: folder, defaults: settings())
        defer { cloud.deactivate() }
        await cloud.configure(ownerID: "legacy-test-owner", store: local)
        let old = try XCTUnwrap(cloud.restorePoints.first?.snapshot)
        XCTAssertEqual(old.id, filename)
        XCTAssertEqual(old.profileCount, 1)
        XCTAssertFalse(cloud.isEnabled)
        await cloud.restore(old)
        var edited = try XCTUnwrap(local.profiles.first, cloud.statusText)
        XCTAssertEqual(edited.alias, "V1 archive")
        XCTAssertEqual(local.selfProfileID, edited.id)
        edited.alias = "edited on this device"
        XCTAssertTrue(local.saveProfile(edited, creating: false))
        var extra = OracleProfile()
        extra.alias = "local only"
        XCTAssertTrue(local.saveProfile(extra, creating: true))
        await cloud.restore(old)
        XCTAssertEqual(Set(local.profiles.map(\.id)), [edited.id, extra.id])
        XCTAssertEqual(local.profiles.first { $0.id == edited.id }?.alias, edited.alias)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testRestoreKeepsLocalReadingAndAddsMissingReadingWithItsChatReference() throws {
        let store = self.store(temporaryRoot())
        let plan = OraclePlan(intent: "工作", subject: "本人", methods: [.liuyao], requiredFields: [], note: "", question: "合成问题")
        let input = OracleInput(question: plan.question, profile: OracleProfile())
        let run = OracleRun(input: input, plan: plan, synthesis: .init(text: "云端旧解读"))
        var edited = run
        edited.synthesis = .init(text: "本地已修订")
        let missing = OracleRun(input: input, plan: plan, synthesis: .init(text: "仅备份有"))
        store.runs = [edited]
        let reply = ChatMessage(role: .assistant, content: "查看推演", kind: .reading, runID: missing.id)
        let chat = OracleConversation(id: store.activeConversationID, messages: [reply])
        let backup = HistoryBackup(profiles: [], selfProfileID: nil, readings: [run, missing],
                                   history: .init(activeConversationID: chat.id, conversations: [chat]))
        try store.restoreHistoryBackup(backup)
        try store.restoreHistoryBackup(backup)
        XCTAssertEqual(store.runs.map(\.id), [edited.id, missing.id])
        XCTAssertEqual(store.runs.map { $0.synthesis?.text }, ["本地已修订", "仅备份有"])
        XCTAssertEqual(store.messages.map(\.id), [reply.id])
        XCTAssertEqual(store.reading(for: try XCTUnwrap(store.messages.first))?.id, missing.id)
    }

    func testUnconfirmedUploadStaysBoundedAndLatestLocalChangesAreSavedWhenItCompletes() async throws {
        let root = temporaryRoot(), local = store(root)
        let folder = root.appendingPathComponent("cloud")
        let confirmations = root.appendingPathComponent("confirmed-uploads")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var person = OracleProfile()
        person.alias = "original"
        XCTAssertTrue(local.saveProfile(person, creating: true))

        let cloud = HistoryCloudBackup(testCloudDirectory: folder, defaults: settings(), isUploadConfirmed: { file in
            guard FileManager.default.fileExists(atPath: confirmations.path) else { return true }
            return FileManager.default.fileExists(atPath: confirmations.appendingPathComponent(file.lastPathComponent).path)
        })
        defer { cloud.deactivate() }
        await cloud.configure(ownerID: "owner", store: local)
        await cloud.enable()
        let original = try XCTUnwrap(cloud.snapshots.first)
        // Keep completed uploads confirmed and delay each subsequent archive.
        try FileManager.default.createDirectory(at: confirmations, withIntermediateDirectories: true)
        try Data().write(to: confirmations.appendingPathComponent(original.id))
        for index in 1...12 {
            person.alias = "revision \(index)"
            XCTAssertTrue(local.saveProfile(person, creating: false))
            await cloud.backUpNow()
        }
        let files = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        let archives = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "bohistory" }
        XCTAssertEqual(archives.count, 2)
        XCTAssertTrue(archives.contains { $0.lastPathComponent == original.id })
        XCTAssertEqual(cloud.snapshots, [original])
        let directory = try XCTUnwrap(archives.first?.deletingLastPathComponent())
        // Let only the previous transfer finish on each pass. A steady stream of pending
        // versions must still rotate confirmed files before staging the next upload.
        for index in 13...26 {
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".bohistory") }
            let pending = names.filter { !FileManager.default.fileExists(atPath: confirmations.appendingPathComponent($0).path) }
            XCTAssertEqual(pending.count, 1)
            XCTAssertLessThanOrEqual(names.count, 4)
            try Data().write(to: confirmations.appendingPathComponent(try XCTUnwrap(pending.first)))
            person.alias = "revision \(index)"
            XCTAssertTrue(local.saveProfile(person, creating: false))
            await cloud.backUpNow()
        }
        try FileManager.default.removeItem(at: confirmations)
        // The newest local revision is newer than even the last version in the transfer queue.
        person.alias = "revision 27"
        XCTAssertTrue(local.saveProfile(person, creating: false))
        await cloud.backUpNow()
        let latest = try XCTUnwrap(cloud.restorePoints.first { $0.slots.contains(.latest) }?.snapshot, cloud.statusText)
        XCTAssertNotEqual(latest.id, original.id)

        let fresh = store(root)
        let reader = HistoryCloudBackup(testCloudDirectory: folder, defaults: settings())
        defer { reader.deactivate() }
        await reader.configure(ownerID: "owner", store: fresh)
        await reader.restore(latest)
        XCTAssertEqual(fresh.profiles.first?.alias, "revision 27", reader.statusText)
    }

    func testClockRollbackKeepsExistingVersionsReadableAndPausesAllWritesFromThatInstallation() async throws {
        let root = temporaryRoot(), local = store(root)
        let folder = root.appendingPathComponent("cloud")
        var person = OracleProfile()
        person.alias = "before rollback"
        XCTAssertTrue(local.saveProfile(person, creating: true))
        let cloud = HistoryCloudBackup(testCloudDirectory: folder, defaults: settings())
        defer { cloud.deactivate() }
        await cloud.configure(ownerID: "clock-test", store: local)
        await cloud.enable()
        let initial = try XCTUnwrap(cloud.snapshots.first)
        let files = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        let file = try XCTUnwrap(files.compactMap { $0 as? URL }.first { $0.lastPathComponent == initial.id })
        let directory = file.deletingLastPathComponent()
        let history = try local.makeHistoryBackup()
        let futureSeconds = Int64(Date().timeIntervalSince1970) + 7 * 86_400
        let future = Date(timeIntervalSince1970: Double(futureSeconds))
        let preRollback = HistoryBackup(date: future, profiles: history.profiles, selfProfileID: history.selfProfileID,
                                       readings: history.readings, history: history.history)
        var fields = initial.id.components(separatedBy: "~")
        fields[2] = String(futureSeconds * 1_000)
        let futureFile = directory.appendingPathComponent(fields.joined(separator: "~"))
        let originalBytes = try preRollback.encoded()
        try originalBytes.write(to: futureFile)
        try FileManager.default.removeItem(at: file)
        await cloud.refresh()
        let existing = try XCTUnwrap(cloud.snapshots.first)
        XCTAssertEqual(existing.date, future)

        for alias in [person.alias, "after rollback"] {
            if alias != person.alias {
                person.alias = alias
                XCTAssertTrue(local.saveProfile(person, creating: false))
            }
            await cloud.backUpNow()
            XCTAssertEqual(cloud.statusText, L10n.text("设备时间早于已有备份，请检查系统日期与时间后重试。",
                                                       "Your device time is earlier than an existing backup. Check the system date and time, then retry."))
            XCTAssertEqual(cloud.snapshots, [existing])
            let stored = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".bohistory") }
            XCTAssertEqual(stored, [existing.id])
            XCTAssertEqual(try Data(contentsOf: futureFile), originalBytes)
        }
        let fresh = store(root)
        let reader = HistoryCloudBackup(testCloudDirectory: folder, defaults: settings())
        defer { reader.deactivate() }
        await reader.configure(ownerID: "clock-test", store: fresh)
        await reader.restore(existing)
        XCTAssertEqual(fresh.profiles.first?.alias, "before rollback", reader.statusText)
        // The clock anomaly of one installation must not block another installation from backing up.
        await reader.enable()
        XCTAssertEqual(reader.snapshots.count, 2, reader.statusText)
        XCTAssertTrue(reader.snapshots.contains(existing))
    }

    func testRetentionChoosesNearestActualVersionsAndBreaksTiesTowardOlderIncludingLeapMonthAndYear() throws {
        typealias Slot = HistoryBackupRetention.Slot
        let formatter = ISO8601DateFormatter()
        let now = try XCTUnwrap(formatter.date(from: "2024-03-31T12:00:00Z"))
        let day: TimeInterval = 86_400
        let expected: [Slot: Date] = [
            .latest: now,
            .thirtyMinutes: now.addingTimeInterval(-1_800), .oneHour: now.addingTimeInterval(-3_600),
            .sixHours: now.addingTimeInterval(-21_600), .twelveHours: now.addingTimeInterval(-43_200),
            .oneDay: now.addingTimeInterval(-day), .sevenDays: now.addingTimeInterval(-7 * day),
            .oneMonth: try XCTUnwrap(formatter.date(from: "2024-02-29T12:00:00Z")),
            .sixMonths: try XCTUnwrap(formatter.date(from: "2023-09-30T12:00:00Z")),
            .oneYear: try XCTUnwrap(formatter.date(from: "2023-03-31T12:00:00Z"))
        ]
        let cutoffs = expected.filter { $0.key != .latest }.map(\.value)
        let neighbors = cutoffs.flatMap { [$0.addingTimeInterval(-1), $0.addingTimeInterval(1)] }
        let exact = HistoryBackupRetention.plan((Array(expected.values) + neighbors).sorted(), asOf: now)
        XCTAssertEqual(exact.datesBySlot, expected)
        let missing = HistoryBackupRetention.plan((neighbors + [now, now]).sorted(by: >), asOf: now)
        for (slot, date) in expected {
            XCTAssertEqual(missing.datesBySlot[slot], slot == .latest ? now : date.addingTimeInterval(-1))
        }
        XCTAssertTrue(Set(missing.datesBySlot.values).isSubset(of: missing.retainedDates))
        let closerNewer = cutoffs.flatMap { [$0.addingTimeInterval(-60), $0.addingTimeInterval(15)] }
        let nearest = HistoryBackupRetention.plan(closerNewer + [now], asOf: now)
        for (slot, date) in expected {
            XCTAssertEqual(nearest.datesBySlot[slot], slot == .latest ? now : date.addingTimeInterval(15))
        }
    }

    func testSparseHistoryEmptyHistoryAndResumeAfterLongSleepOnlyOfferRealSaveDates() throws {
        let day: TimeInterval = 86_400
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(HistoryBackupRetention.plan([], asOf: now).datesBySlot.isEmpty)
        let first = now.addingTimeInterval(-day)
        let seed = HistoryBackupRetention.plan([first], asOf: first)
        XCTAssertEqual(seed.datesBySlot, [.latest: first])
        let beforeSleep = HistoryBackupRetention.plan([first, now], asOf: now)
        XCTAssertEqual(beforeSleep.datesBySlot[.oneDay], first)
        XCTAssertNil(beforeSleep.datesBySlot[.sevenDays])
        let wake = now.addingTimeInterval(400 * day)
        let sleeping = HistoryBackupRetention.plan(Array(beforeSleep.retainedDates), asOf: wake)
        XCTAssertEqual(Set(sleeping.datesBySlot.values), [now])
        let resumed = HistoryBackupRetention.plan(Array(beforeSleep.retainedDates) + [wake], asOf: wake)
        XCTAssertEqual(resumed.datesBySlot[.latest], wake)
        XCTAssertEqual(resumed.datesBySlot[.thirtyMinutes], wake)
        XCTAssertEqual(resumed.datesBySlot[.oneYear], now)
        XCTAssertEqual(Set(resumed.datesBySlot.values), [now, wake])
        let earlier = now.addingTimeInterval(-3 * 3_600)
        let clockAhead = now.addingTimeInterval(300)
        let rollback = HistoryBackupRetention.plan([clockAhead, earlier, first], asOf: now)
        XCTAssertEqual(rollback.datesBySlot[.oneHour], earlier)
        XCTAssertTrue(rollback.retainedDates.contains(clockAhead))
    }

    func testTwoYearsOfFrequentOnlinePruningProduceRollingShortAndLongRestorePoints() throws {
        let day: TimeInterval = 86_400
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2024-01-01T00:00:00Z"))
        let step: TimeInterval = 900
        let perDay = Int(day / step)
        var kept = Set<Date>()
        var firstAnnual: Date?
        var laterAnnual: Date?
        var peakFileCount = 0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        typealias Slot = HistoryBackupRetention.Slot
        let fixedAges: [Slot: TimeInterval] = [.thirtyMinutes: 1_800, .oneHour: 3_600, .sixHours: 21_600,
                                                .twelveHours: 43_200, .oneDay: day, .sevenDays: 7 * day]
        let errorBounds: [Slot: TimeInterval] = [.thirtyMinutes: 900, .oneHour: 1_800, .sixHours: 2 * 3_600,
                                                  .twelveHours: 4 * 3_600, .oneDay: 8 * 3_600, .sevenDays: 2 * day,
                                                  .oneMonth: 7 * day, .sixMonths: 40 * day, .oneYear: 50 * day]
        var worstErrors: [Slot: TimeInterval] = [:]
        for tick in 0...(731 * perDay) {
            let now = start.addingTimeInterval(Double(tick) * step)
            let offered = kept.union([now])
            let plan = HistoryBackupRetention.plan(Array(offered), asOf: now)
            guard plan.retainedDates.isSubset(of: offered), plan.datesBySlot[.latest] == now else {
                return XCTFail("Invented a restore date or lost the newest version at tick \(tick)")
            }
            kept = plan.retainedDates    // Deleted files never return in the next simulation step.
            peakFileCount = max(peakFileCount, kept.count)
            let dayIndex = tick / perDay
            if tick.isMultiple(of: perDay) || tick % perDay == dayIndex % perDay {
                var targets = fixedAges.mapValues { now.addingTimeInterval(-$0) }
                targets[.oneMonth] = calendar.date(byAdding: .month, value: -1, to: now)
                targets[.sixMonths] = calendar.date(byAdding: .month, value: -6, to: now)
                targets[.oneYear] = calendar.date(byAdding: .year, value: -1, to: now)
                for (slot, target) in targets where target >= start {
                    let actual = try XCTUnwrap(plan.datesBySlot[slot], "Missing \(slot) at day \(tick / perDay)")
                    worstErrors[slot] = max(worstErrors[slot, default: 0], abs(actual.timeIntervalSince(target)))
                }
            }
            if tick == 365 * perDay { XCTAssertNil(plan.datesBySlot[.oneYear]) }
            if tick == 366 * perDay {
                firstAnnual = plan.datesBySlot[.oneYear]
                XCTAssertEqual(firstAnnual, start)
            }
            if tick == 731 * perDay {
                XCTAssertEqual(plan.datesBySlot.count, 10)
                XCTAssertEqual(Set(plan.datesBySlot.values).count, 10)
                laterAnnual = plan.datesBySlot[.oneYear]
                XCTAssertGreaterThan(try XCTUnwrap(plan.datesBySlot[.sixMonths]), try XCTUnwrap(laterAnnual))
                XCTAssertGreaterThan(try XCTUnwrap(plan.datesBySlot[.oneMonth]), try XCTUnwrap(plan.datesBySlot[.sixMonths]))
            }
        }
        XCTAssertLessThanOrEqual(peakFileCount, 32)
        for (slot, limit) in errorBounds {
            XCTAssertLessThanOrEqual(try XCTUnwrap(worstErrors[slot]), limit, "\(slot)")
        }
        // The annual point must advance with time, even though every prior pruning pass was destructive.
        XCTAssertGreaterThan(try XCTUnwrap(laterAnnual).timeIntervalSince(try XCTUnwrap(firstAnnual)), 180 * day)
    }
}
