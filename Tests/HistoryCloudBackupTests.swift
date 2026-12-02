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
        XCTAssertEqual(second.snapshots.count, 8, second.statusText)
        XCTAssertTrue(second.snapshots.contains(olderDevice))
        await second.refresh()
        XCTAssertEqual(second.snapshots.count, 8, second.statusText)
        second.deactivate()
    }
}
