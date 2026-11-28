import XCTest
@testable import BlindOracle

final class GiftReceiptNotificationTests: XCTestCase {
    func testPushCarriesAccountAndTargetReceipt() throws {
        let account = UUID(), entry = UUID()
        let target = try XCTUnwrap(GiftReceiptNotification(payload: [
            "kind": "gift_arrival", "account_id": account.uuidString, "entry_id": entry.uuidString
        ]))
        XCTAssertEqual(target.accountID, account)
        XCTAssertEqual(target.entryID, entry)
    }

    func testLegacyPushCanOpenTheAccountsHistory() throws {
        let account = UUID()
        let target = try XCTUnwrap(GiftReceiptNotification(payload: ["kind": "gift_arrival", "account_id": account.uuidString]))
        XCTAssertEqual(target.accountID, account)
        XCTAssertNil(target.entryID)
    }

    func testUnrelatedOrUnscopedPushDoesNotNavigate() {
        XCTAssertNil(GiftReceiptNotification(payload: ["kind": "gift_arrival"]))
        XCTAssertNil(GiftReceiptNotification(payload: ["kind": "other", "account_id": UUID().uuidString]))
    }
}
