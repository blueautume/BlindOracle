import XCTest
import notify

final class AccountUITests: XCTestCase {
    @MainActor private func launch(_ extra: [String] = [], environment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset-language", "-oracle.appLanguage", "zh-Hans"] + extra
        app.launchEnvironment.merge(environment) { _, testValue in testValue }
        app.launch()
        return app
    }

    @MainActor private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor private func capture(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func reveal(_ element: XCUIElement, app: XCUIApplication) {
        for _ in 0..<5 {
            if element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

    @MainActor private func openDeletion(in app: XCUIApplication) {
        let data = app.tabBars.buttons["数据"]
        XCTAssertTrue(data.waitForExistence(timeout: 10)); data.tap()
        app.buttons["accountEntry"].tap()
        let deletion = app.buttons["deleteAccount"]
        XCTAssertTrue(deletion.waitForExistence(timeout: 5))
        reveal(deletion, app: app)
        deletion.tap()
        XCTAssertTrue(app.buttons["cancelAccountDeletion"].waitForExistence(timeout: 5))
    }

    @MainActor func testDataShowsAppleIdentityWithoutUsageBeforeOpeningAccountDetails() {
        let app = launch(["--ui-testing-reset", "--ui-testing-reading-library"])
        let data = app.tabBars.buttons["数据"]
        XCTAssertTrue(data.waitForExistence(timeout: 15)); data.tap()

        let summary = element("accountSummary", in: app)
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        // SwiftUI propagates this container identifier to its visible label
        // nodes; inspect all labels rather than whichever child sorts first.
        let summaryLabel = app.descendants(matching: .any).matching(identifier: "accountSummary")
            .allElementsBoundByIndex.map(\.label).joined(separator: " ")
        XCTAssertTrue(summaryLabel.contains("测试账号"), summaryLabel)
        XCTAssertTrue(summaryLabel.contains("tester@example.com"), summaryLabel)
        XCTAssertTrue(summaryLabel.contains("Apple"), summaryLabel)
        for hidden in ["%", "剩余", "token", "积分", "请求数", "累计", "1400", "1600"] {
            XCTAssertFalse(summaryLabel.lowercased().contains(hidden.lowercased()), summaryLabel)
        }
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "%", "剩余")).firstMatch.exists)
        XCTAssertFalse(element("remainingQuotaPercentage", in: app).exists)
        XCTAssertTrue(app.buttons["usageEntry"].exists)
        XCTAssertFalse(app.staticTexts["账号、余额与用量"].exists)
        XCTAssertFalse(app.buttons["账号、余额与用量"].exists)
        capture("data-apple-account-summary", app: app)

        let profile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profileRow-")).firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        let profileID = profile.identifier
        let entry = app.buttons["accountEntry"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5)); entry.tap()
        XCTAssertTrue(app.buttons["logoutAccount"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["人员资料、聊天与推演保存在当前设备，不随账号自动同步。"].exists)
        XCTAssertFalse(app.staticTexts["本机资料独立保存"].exists)
        XCTAssertFalse(app.staticTexts["发起在线解读时，所需问题、上下文与资料将经过账号服务器转交 AI 服务。"].exists)
        XCTAssertTrue(app.buttons["deleteAccount"].exists)
        XCTAssertFalse(element("remainingQuotaPercentage", in: app).exists)
        XCTAssertFalse(app.staticTexts["可用额度"].exists)
        XCTAssertFalse(app.buttons["topUpEntry"].exists)
        XCTAssertFalse(app.buttons["purchaseAllowance"].exists)
        capture("account-details", app: app)
        let logoutFrame = app.buttons["logoutAccount"].frame
        let deletion = app.buttons["deleteAccount"]
        XCTAssertGreaterThan(deletion.frame.minY - logoutFrame.maxY, 100)
        reveal(deletion, app: app)
        capture("account-separated-actions", app: app)
        deletion.tap()
        XCTAssertTrue(app.staticTexts["已购额度无法恢复"].waitForExistence(timeout: 5))
        #if BLINDORACLE_SANDBOX
        reveal(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Apple 授权保留")).firstMatch, app: app)
        #else
        reveal(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "撤销已知 Apple 登录授权")).firstMatch, app: app)
        #endif
        app.buttons["cancelAccountDeletion"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons[profileID].waitForExistence(timeout: 5))
    }

    @MainActor func testUsageContainsQuietAllowanceAndOpensPurchaseDetails() {
        let app = launch(["--ui-testing-reset", "--ui-testing-reading-library"])
        // iPad can expose the identifier on its top tab. The iPhone tab bar exposes its label.
        let data = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "dataTab", "数据")).firstMatch
        XCTAssertTrue(data.waitForExistence(timeout: 15)); data.tap()
        XCTAssertFalse(element("remainingQuotaPercentage", in: app).exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "100%")).firstMatch.exists)

        let usageEntry = app.buttons["usageEntry"]
        XCTAssertTrue(usageEntry.waitForExistence(timeout: 5)); usageEntry.tap()
        XCTAssertTrue(element("accountUsageView", in: app).waitForExistence(timeout: 5))
        let percentage = app.staticTexts["remainingQuotaPercentage"]
        XCTAssertTrue(percentage.waitForExistence(timeout: 5))
        XCTAssertEqual(percentage.label, "剩余 100%")
        XCTAssertTrue(element("remainingQuotaProgress", in: app).exists)
        for hidden in ["Token", "积分", "请求数", "累计"] {
            XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", hidden)).firstMatch.exists)
        }
        XCTAssertFalse(app.buttons["purchaseAllowance"].exists)
        capture("usage-quiet-allowance", app: app)

        let topUp = app.buttons["topUpEntry"]
        XCTAssertTrue(topUp.exists); topUp.tap()
        XCTAssertTrue(element("topUpPurchasePage", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["purchaseAllowance"].exists)
        let close = app.buttons["closeTopUp"]
        XCTAssertTrue(close.exists)
        capture("usage-purchase-details", app: app)
        // Review the local purchase page without invoking StoreKit's payment sheet.
        close.tap()
        XCTAssertTrue(element("topUpPurchasePage", in: app).waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["topUpEntry"].exists)
        XCTAssertEqual(app.staticTexts["remainingQuotaPercentage"].label, "剩余 100%")
    }

    @MainActor func testUsageSheetsShareTrailingCloseButton() {
        continueAfterFailure = false
        let app = launch(["--ui-testing-reset"])
        let data = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "dataTab", "数据")).firstMatch
        XCTAssertTrue(data.waitForExistence(timeout: 15)); data.tap()
        let usage = app.buttons["usageEntry"]
        XCTAssertTrue(usage.waitForExistence(timeout: 5)); usage.tap()

        let sheets = [(app.buttons["topUpEntry"], "closeTopUp", "top-up"),
                      (app.buttons["referralEntry"], "closeReferral", "referral"),
                      (app.staticTexts["remainingQuotaPercentage"], "closeTokenReceipts", "token-history")]
        var firstCloseSize: CGSize?
        for (entry, identifier, screenshot) in sheets {
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            entry.tap()
            let bar = app.navigationBars.containing(.button, identifier: identifier).firstMatch
            XCTAssertTrue(bar.waitForExistence(timeout: 5), identifier)
            let close = bar.buttons[identifier]
            XCTAssertEqual(close.label, "关闭")
            XCTAssertTrue(close.isHittable, identifier)

            let frame = close.frame
            let navigation = bar.frame
            XCTAssertTrue(navigation.insetBy(dx: -1, dy: -1).contains(CGPoint(x: frame.midX, y: frame.midY)), identifier)
            XCTAssertLessThanOrEqual(navigation.maxX - frame.midX, navigation.height * 1.5, identifier)
            if let firstCloseSize {
                // Sheet detents can slightly scale the same system toolbar control.
                XCTAssertEqual(frame.width, firstCloseSize.width, accuracy: max(3, firstCloseSize.width * 0.12), identifier)
                XCTAssertEqual(frame.height, firstCloseSize.height, accuracy: max(3, firstCloseSize.height * 0.12), identifier)
            } else {
                firstCloseSize = frame.size
            }
            capture("usage-\(screenshot)-close-button", app: app)
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5), identifier)
            XCTAssertTrue(app.navigationBars["使用情况"].waitForExistence(timeout: 5))
        }
    }

    @MainActor private func openTokenHistory(_ fixture: String) -> XCUIApplication {
        let app = launch(["--ui-testing-reset", fixture])
        let data = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "dataTab", "数据")).firstMatch
        XCTAssertTrue(data.waitForExistence(timeout: 15)); data.tap()
        let usage = app.buttons["usageEntry"]
        XCTAssertTrue(usage.waitForExistence(timeout: 5)); usage.tap()
        let balance = app.staticTexts["remainingQuotaPercentage"]
        XCTAssertTrue(balance.waitForExistence(timeout: 5)); balance.tap()
        XCTAssertTrue(app.navigationBars["Token记录"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor func testTokenHistoryListsCreditsChronologicallyAndScrollsToOlderReceipts() throws {
        continueAfterFailure = false
        let app = openTokenHistory("--ui-testing-token-history-layout")
        let navigation = app.navigationBars["Token记录"]
        let expected = [(101, "邀请好友 · W8MW 获赠", "1,250,000", "2026-12-01T13:20:00Z"),
                        (102, "购买补充额度", "800,000", "2026-12-01T12:05:00Z"),
                        (103, "运营赠送", "240,000", "2026-11-29T14:20:00Z")]
        var frames: [CGRect] = []
        for (id, title, amount, timestamp) in expected {
            let row = element("tokenReceipt-00000000-0000-0000-0000-000000000\(id)", in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            let date = try Date.ISO8601FormatStyle().parse(timestamp)
            let day = date.formatted(.dateTime.year().month(.abbreviated).day().locale(Locale(identifier: "zh-Hans")))
            XCTAssertTrue(row.label.contains(title), row.label)
            XCTAssertTrue(row.label.contains(amount), row.label)
            XCTAssertTrue(row.label.contains(day), row.label)
            frames.append(row.frame)
        }
        XCTAssertFalse(element("receiptMonthHeading", in: app).exists)
        XCTAssertFalse(app.staticTexts["2026年12月"].exists)
        XCTAssertFalse(app.staticTexts["2026年11月"].exists)
        let sameMonthGap = frames[1].minY - frames[0].maxY
        let crossMonthGap = frames[2].minY - frames[1].maxY
        XCTAssertGreaterThanOrEqual(sameMonthGap, -1)
        XCTAssertGreaterThanOrEqual(crossMonthGap, -1)
        XCTAssertEqual(crossMonthGap, sameMonthGap, accuracy: 2)
        capture("token-history-flat", app: app)

        let oldest = element("tokenReceipt-00000000-0000-0000-0000-000000000112", in: app)
        for _ in 0..<8 where !oldest.isHittable { app.swipeUp() }
        XCTAssertTrue(oldest.isHittable)
        XCTAssertTrue(oldest.label.contains("新用户赠送额度"), oldest.label)
        XCTAssertTrue(oldest.label.contains("300,000"), oldest.label)
        let close = navigation.buttons["closeTokenReceipts"]
        XCTAssertTrue(close.isHittable); close.tap()
        XCTAssertTrue(navigation.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["使用情况"].waitForExistence(timeout: 5))
    }

    @MainActor func testTokenHistoryRefreshPreservesRowsAndRetriesFirstPage() {
        continueAfterFailure = false
        let app = openTokenHistory("--ui-testing-token-history-refresh")
        let scroll = app.scrollViews["tokenHistoryScroll"]
        let original = element("tokenReceipt-00000000-0000-0000-0000-000000000101", in: app)
        let previousPage = element("tokenReceipt-00000000-0000-0000-0000-000000000104", in: app)
        let afterRetry = element("tokenReceipt-00000000-0000-0000-0000-000000000201", in: app)
        let afterSecondPull = element("tokenReceipt-00000000-0000-0000-0000-000000000202", in: app)
        let retry = app.buttons["tokenHistoryRetry"]
        let inlineLoading = element("tokenHistoryLoading", in: app)
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        XCTAssertTrue(previousPage.waitForExistence(timeout: 5))
        XCTAssertTrue(scroll.exists)

        @MainActor func pullToRefresh() {
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18))
            let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
            start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.12)
        }

        @MainActor func inspectPendingPull(_ request: Int, keeping first: XCUIElement, awaiting newRow: XCUIElement) {
            let name = "com.lihao.BlindOracle.uitest.receipt-refresh.\(request)"
            let pending = XCTDarwinNotificationExpectation(notificationName: name + ".pending")
            defer { notify_post(name + ".resume") }
            pullToRefresh()
            XCTAssertEqual(XCTWaiter.wait(for: [pending], timeout: 5), .completed)
            XCTAssertTrue(first.isHittable)
            XCTAssertTrue(original.isHittable)
            XCTAssertFalse(inlineLoading.exists)
            XCTAssertLessThanOrEqual(scroll.activityIndicators.count, 1)
            XCTAssertFalse(retry.exists)
            XCTAssertFalse(newRow.exists)
            if request == 2 { capture("token-history-refresh-keeps-rows", app: app) }
        }

        inspectPendingPull(2, keeping: previousPage, awaiting: afterRetry)
        XCTAssertTrue(retry.waitForExistence(timeout: 12))
        XCTAssertTrue(original.isHittable)
        XCTAssertTrue(previousPage.exists)
        XCTAssertFalse(afterRetry.exists)
        reveal(retry, app: app)
        retry.tap()
        XCTAssertTrue(afterRetry.waitForExistence(timeout: 8))
        XCTAssertTrue(afterRetry.label.contains("210,000"), afterRetry.label)
        XCTAssertFalse(retry.exists)

        inspectPendingPull(4, keeping: afterRetry, awaiting: afterSecondPull)
        XCTAssertTrue(afterSecondPull.waitForExistence(timeout: 12))
        XCTAssertTrue(afterSecondPull.label.contains("920,000"), afterSecondPull.label)
        XCTAssertTrue(afterRetry.exists)
        XCTAssertTrue(original.exists)
        XCTAssertFalse(retry.exists)
        app.buttons["closeTokenReceipts"].tap()
        XCTAssertTrue(app.navigationBars["使用情况"].waitForExistence(timeout: 5))
    }

    @MainActor private func openInvitation(_ options: [String] = []) -> XCUIApplication {
        let app = launch(["--ui-testing-reset"] + options)
        let data = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "dataTab", "数据")).firstMatch
        XCTAssertTrue(data.waitForExistence(timeout: 15))
        data.tap()
        app.buttons["usageEntry"].tap()
        let invitation = app.buttons["referralEntry"]
        XCTAssertTrue(invitation.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["refreshAccount"].exists)
        invitation.tap()
        XCTAssertTrue(app.textFields["friendReferralCode"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor func testReferralClaimAndTokenReceipts() {
        let app = openInvitation(["--ui-testing-referral-replay"])
        let field = app.textFields["friendReferralCode"]
        let claim = app.buttons["claimReferral"]
        let copy = app.buttons["copyReferralCode"]
        XCTAssertFalse(claim.isEnabled)
        XCTAssertTrue(app.staticTexts["referralRewardTerms"].label.contains("500,000"))
        capture("invitation-unbound", app: app)
        copy.tap()
        XCTAssertEqual(copy.label, "邀请码已复制")
        field.tap()
        field.typeText("ry7k2m")
        XCTAssertTrue(claim.isEnabled)
        capture("invitation-keyboard", app: app)
        claim.tap()
        let credit = app.staticTexts["referralCreditMessage"]
        XCTAssertTrue(credit.waitForExistence(timeout: 5))
        XCTAssertEqual(credit.label, "450,000 Token 已到账。")
        XCTAssertFalse(field.exists)
        XCTAssertEqual(element("acceptedInvitation", in: app).label, "你已经接受「好友 · 7K2M」的邀请。")
        capture("invitation-credited", app: app)
        app.buttons["closeReferral"].tap()
        let gauge = element("remainingQuotaProgress", in: app)
        XCTAssertTrue(gauge.waitForExistence(timeout: 5))
        gauge.tap()
        XCTAssertTrue(app.navigationBars["Token记录"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "接受好友 7K2M 邀请")).firstMatch.exists)
        app.buttons["closeTokenReceipts"].tap()
        app.buttons["referralEntry"].tap()
        XCTAssertTrue(element("acceptedInvitation", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(credit.exists)
        XCTAssertFalse(field.exists)
        capture("invitation-bound", app: app)
    }

    @MainActor func testReferralOnOlderServerShowsNoUnverifiedAmount() {
        let app = openInvitation(["--ui-testing-referral-legacy"])
        let terms = app.staticTexts["referralRewardTerms"]
        XCTAssertEqual(terms.label, "尚未受邀的朋友填入你的邀请码后，你和朋友都可获得赠送额度。")
        let field = app.textFields["friendReferralCode"]
        field.tap()
        field.typeText("RY7K2M\n")
        let credit = app.staticTexts["referralCreditMessage"]
        XCTAssertTrue(credit.waitForExistence(timeout: 5))
        XCTAssertEqual(credit.label, "可在 Token记录查看赠额。")
        XCTAssertFalse(field.exists)
    }

    @MainActor func testChangedReferralRewardRequiresAnotherConfirmation() {
        let app = openInvitation(["--ui-testing-referral-changed"])
        let field = app.textFields["friendReferralCode"]
        let terms = app.staticTexts["referralRewardTerms"]
        XCTAssertTrue(terms.label.contains("500,000"))
        field.tap()
        field.typeText("RY7K2M")
        app.buttons["claimReferral"].tap()
        let error = app.staticTexts["referralClaimError"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("650,000"))
        XCTAssertTrue(terms.label.contains("650,000"))
        XCTAssertEqual(field.value as? String, "RY7K2M")
        XCTAssertFalse(app.staticTexts["referralCreditMessage"].exists)
        capture("invitation-reconfirm", app: app)
        app.buttons["claimReferral"].tap()
        let credit = app.staticTexts["referralCreditMessage"]
        XCTAssertTrue(credit.waitForExistence(timeout: 5))
        XCTAssertEqual(credit.label, "650,000 Token 已到账。")
    }

    @MainActor func testDeletionRequiresExactAccountConfirmationAndCancellationKeepsRecords() {
        let app = launch(["--ui-testing-reset", "--ui-testing-reading-library"])
        openDeletion(in: app)
        let phrase = app.staticTexts["deletionConfirmationPhrase"]
        XCTAssertTrue(phrase.label.hasPrefix("我确认永久注销测试账号"))
        let confirmation = app.buttons["confirmPermanentDeletion"]
        XCTAssertFalse(confirmation.isEnabled)
        let input = app.textFields["deletionConfirmationInput"].exists
            ? app.textFields["deletionConfirmationInput"] : app.textViews["deletionConfirmationInput"]
        reveal(input, app: app)
        input.tap(); input.typeText("取消")
        XCTAssertFalse(confirmation.isEnabled)
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2))
        input.typeText(phrase.label + "x")
        XCTAssertFalse(confirmation.isEnabled, "A different account or extra character must not confirm deletion")
        input.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(confirmation.isEnabled)
        app.swipeUp()
        capture("account-deletion-typed-confirmation", app: app)
        app.buttons["cancelAccountDeletion"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profileRow-")).firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testDeletionConfirmationCanBeCopiedAndPastedBeforeSyntheticDeletion() {
        let app = launch(["--ui-testing-reset", "--ui-testing-reading-library"])
        openDeletion(in: app)
        capture("account-deletion-consequences", app: app)
        let copy = app.buttons["copyDeletionConfirmation"]
        reveal(copy, app: app); copy.tap()
        XCTAssertTrue(copy.label.contains("已复制"))
        let input = app.textFields["deletionConfirmationInput"].exists
            ? app.textFields["deletionConfirmationInput"] : app.textViews["deletionConfirmationInput"]
        reveal(input, app: app)
        input.tap(); input.press(forDuration: 1.2)
        let pastePredicate = NSPredicate(format: "label IN %@", ["粘贴", "Paste"])
        let menuPaste = app.menuItems.matching(pastePredicate).firstMatch
        let paste = menuPaste.exists ? menuPaste : app.buttons.matching(pastePredicate).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5)); paste.tap()
        let confirmation = app.buttons["confirmPermanentDeletion"]
        XCTAssertTrue(confirmation.isEnabled)
        app.swipeUp(); reveal(confirmation, app: app)
        capture("account-deletion-pasted-confirmation", app: app)
        // --ui-testing-local uses a synthetic server result; never deletes a real account.
        confirmation.tap()
        XCTAssertTrue(app.buttons["appleSignInButton"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        capture("account-deletion-completed-gate", app: app)
    }

    @MainActor private func launchEnglishLoginFailure(_ flag: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset-language", "-oracle.appLanguage", "en",
                               "--ui-testing-auth-signed-out", flag]
        app.launch()
        return app
    }

    /// Run this same case on iPhone and iPad; it reproduces the review login
    /// surface with a closed local fixture, without any Apple/network request.
    @MainActor func testSandboxLoginRestrictionOnPhoneAndPadDoesNotImplyServiceOutage() {
        let app = launchEnglishLoginFailure("--ui-testing-auth-proof-restricted")
        let button = app.buttons["appleSignInButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 10)); XCTAssertTrue(button.isEnabled)
        let message = app.staticTexts["accountMessage"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertEqual(message.label, "Test sign-in is currently restricted. Try again later or contact support if the issue continues.")
        XCTAssertFalse(message.label.contains("The account service is temporarily unavailable."))
        XCTAssertFalse(message.label.lowercased().contains("original account"))
        XCTAssertFalse(app.staticTexts["The sign-in service is temporarily unavailable. Please try again later."].exists)
        XCTAssertGreaterThanOrEqual(message.frame.minY, button.frame.maxY)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertFalse(element("signInProgress", in: app).exists)
        capture("login-business-restriction-phone-and-pad", app: app)
    }

    @MainActor func testStoreProofAndTemporaryServiceOnPhoneAndPadHaveDistinctRecoveryMessages() {
        let cases = [
            ("--ui-testing-auth-proof-invalid", "Your App Store credentials need to be verified again. Reopen the app and try signing in again, or contact support if it continues."),
            ("--ui-testing-auth-service-unavailable", "The sign-in service is temporarily unavailable. Please try again later.")
        ]
        for (flag, expected) in cases {
            let app = launchEnglishLoginFailure(flag)
            XCTAssertTrue(app.buttons["appleSignInButton"].waitForExistence(timeout: 10))
            let message = app.staticTexts["accountMessage"]
            XCTAssertTrue(message.waitForExistence(timeout: 5)); XCTAssertEqual(message.label, expected)
            XCTAssertFalse(message.label.contains("The account service is temporarily unavailable."))
            XCTAssertFalse(app.tabBars.firstMatch.exists)
            XCTAssertTrue(app.buttons["appleSignInButton"].isEnabled)
            capture(flag + "-phone-and-pad", app: app)
            app.terminate()
        }
    }

    @MainActor func testSignedOutLaunchCannotReachTabsDataOrSettingsButCanReadPrivacy() {
        let app = launch(["--ui-testing-auth-signed-out"])
        XCTAssertTrue(app.buttons["appleSignInButton"].waitForExistence(timeout: 10))
        XCTAssertTrue(element("accountGate", in: app).exists)
        XCTAssertFalse(element("accountLaunchScreen", in: app).exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertFalse(app.textFields["questionInput"].exists)
        XCTAssertFalse(app.buttons["settingsButton"].exists)
        XCTAssertFalse(app.buttons["accountEntry"].exists)
        let title = app.staticTexts["慢听一问，静观其变。"]
        XCTAssertTrue(title.exists)
        XCTAssertLessThan(title.frame.height, 60, "The Chinese title stays on one line")
        XCTAssertFalse(app.staticTexts["从一问开始，梳理此刻的心事。"].exists)
        XCTAssertFalse(app.staticTexts["请用你之前的 Apple 账号登录。沙盒测试账号仅用于系统购买。"].exists)
        XCTAssertFalse(app.staticTexts["本机资料与记录会保留，登录不会自动上传。"].exists)
        XCTAssertFalse(element("signInProgress", in: app).exists)
        let agreement = app.buttons["gateUserAgreement"]
        let privacy = app.buttons["gatePrivacyPolicy"]
        XCTAssertTrue(agreement.exists)
        XCTAssertTrue(privacy.exists)
        XCTAssertGreaterThan(agreement.frame.minY, app.buttons["appleSignInButton"].frame.maxY)
        capture("apple-sign-in-page", app: app)
        reveal(privacy, app: app); privacy.tap()
        XCTAssertTrue(app.staticTexts["隐私政策"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        capture("login-gate-privacy", app: app)
    }
    @MainActor func testLoginHidesEnvironmentHintsEvenWhenPreferencesRequestSandbox() {
        let app = launch(["--ui-testing-auth-signed-out", "-BLINDORACLE_SANDBOX", "YES"])
        XCTAssertTrue(app.buttons["appleSignInButton"].waitForExistence(timeout: 10))
        XCTAssertFalse(element("serviceEnvironmentNotice", in: app).exists)
        XCTAssertFalse(app.staticTexts["测试环境 · 购买不扣款"].exists)
        XCTAssertFalse(element("serviceEnvironmentBadge", in: app).exists)
        XCTAssertFalse(app.staticTexts["请用你之前的 Apple 账号登录。沙盒测试账号仅用于系统购买。"].exists)
        capture("build-environment-login", app: app)
    }

    @MainActor func testSignInProgressAndErrorKeepLoginLayoutStable() {
        // This fixture changes local account state only; it never starts Apple sign-in.
        let app = launch(["--ui-testing-auth-signed-out", "--ui-testing-auth-progress"])
        let signIn = app.buttons["appleSignInButton"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 10))
        let title = app.staticTexts["慢听一问，静观其变。"]
        XCTAssertTrue(title.exists)
        let initialButtonY = signIn.frame.minY
        let initialTitleY = title.frame.minY
        let progress = element("signInProgress", in: app)
        XCTAssertFalse(progress.exists)
        signIn.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertFalse(signIn.isEnabled)
        XCTAssertEqual(signIn.frame.minY, initialButtonY, accuracy: 1)
        XCTAssertEqual(title.frame.minY, initialTitleY, accuracy: 1)
        capture("login-progress-stable-layout", app: app)

        let error = app.staticTexts["accountMessage"]
        XCTAssertTrue(error.waitForExistence(timeout: 15))
        XCTAssertTrue(progress.waitForNonExistence(timeout: 5))
        XCTAssertTrue(signIn.isEnabled)
        XCTAssertEqual(signIn.frame.minY, initialButtonY, accuracy: 1)
        XCTAssertEqual(title.frame.minY, initialTitleY, accuracy: 1)
        capture("login-error-stable-layout", app: app)
    }

    @MainActor func testCompactEnvironmentBadgeSharesTheChatTitleRow() {
        let app = launch()
        let title = app.staticTexts["chatTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertFalse(element("serviceEnvironmentNotice", in: app).exists)
        #if BLINDORACLE_SANDBOX
        let badge = element("serviceEnvironmentBadge", in: app)
        XCTAssertTrue(badge.exists)
        XCTAssertEqual(badge.label, "测试")
        XCTAssertGreaterThanOrEqual(badge.frame.minX, title.frame.maxX)
        XCTAssertLessThan(abs(badge.frame.midY - title.frame.midY), 10)
        #else
        XCTAssertFalse(element("serviceEnvironmentBadge", in: app).exists)
        #endif
        capture("compact-chat-environment-badge", app: app)
    }

    @MainActor func testSavedSessionRestoresThroughDedicatedLaunchScreenWithoutShowingSignIn() {
        let app = launch(["--ui-testing-auth-restoring"])
        let launchScreen = element("accountLaunchScreen", in: app)
        XCTAssertTrue(launchScreen.waitForExistence(timeout: 5))
        capture("saved-session-launch-screen", app: app)
        XCTAssertFalse(app.buttons["appleSignInButton"].exists)
        XCTAssertFalse(element("accountGate", in: app).exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(identifier: "dataTab").firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(launchScreen.exists)
        XCTAssertFalse(app.buttons["appleSignInButton"].exists)
    }

    @MainActor func testSettingsRowsAndCloudBackupLayoutStayAlignedWhileSaving() throws {
        let app = launch(["--ui-testing-reset", "--ui-testing-reading-library", "--ui-testing-history-cloud",
                          "--ui-testing-history-cloud-layout"],
                         environment: ["ORACLE_UITEST_CLOUD_RUN_ID": UUID().uuidString])
        let data = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "dataTab", "数据")).firstMatch
        XCTAssertTrue(data.waitForExistence(timeout: 15))
        data.tap()
        app.buttons["settingsButton"].tap()

        let rowIDs = ["settingsAccountEntry", "settingsCloudBackupEntry", "appLanguagePicker", "oracleVoiceStylePicker"]
        let rows = rowIDs.map { element($0, in: app) }
        XCTAssertTrue(rows[0].waitForExistence(timeout: 5))
        let rowFrames = rows.map(\.frame)
        for (index, frame) in rowFrames.enumerated() {
            XCTAssertGreaterThanOrEqual(frame.height, 44, rowIDs[index])
            XCTAssertEqual(frame.height, rowFrames[0].height, accuracy: 1, rowIDs[index])
            XCTAssertEqual(frame.minX, rowFrames[0].minX, accuracy: 1, rowIDs[index])
            XCTAssertEqual(frame.width, rowFrames[0].width, accuracy: 1, rowIDs[index])
        }
        capture("settings-four-rows", app: app)
        rows[1].tap()

        let toggle = app.switches["historyBackupToggle"]
        let immediate = app.buttons["historyBackupNow"]
        let latest = app.staticTexts["historyBackupLatest"]
        let status = app.staticTexts["historyBackupStatus"]
        let heading = element("historyBackupRestoreHeading", in: app)
        let spinner = element("historyBackupSpinner", in: app)
        let enabled = NSPredicate(format: "enabled == true")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: toggle)], timeout: 10), .completed)
        toggle.tap()
        app.alerts.buttons["确认并开启"].tap()
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: immediate)], timeout: 10), .completed)
        XCTAssertTrue(heading.exists)
        XCTAssertTrue(status.exists)
        XCTAssertFalse(spinner.exists)
        let anchors = [latest, status, immediate, heading]
        let idle = anchors.map(\.frame)
        XCTAssertEqual(idle[0].minX, idle[1].minX, accuracy: 1)
        capture("history-backup-layout-idle", app: app)

        immediate.tap()
        XCTAssertTrue(spinner.waitForExistence(timeout: 5))
        let spinnerFrame = spinner.frame
        let busy = anchors.map(\.frame)
        XCTAssertFalse(immediate.isEnabled)
        XCTAssertGreaterThanOrEqual(spinnerFrame.minX, busy[1].maxX - 1)
        XCTAssertEqual(spinnerFrame.midY, busy[1].midY, accuracy: 2)
        capture("history-backup-layout-busy", app: app)
        XCTAssertTrue(spinner.waitForNonExistence(timeout: 15))
        XCTAssertTrue(immediate.isEnabled)
        let completed = anchors.map(\.frame)
        capture("history-backup-layout-completed", app: app)

        let report = XCTAttachment(string: "rows \(rowFrames)\nidle \(idle)\nbusy \(busy)\ncompleted \(completed)\nspinner \(spinnerFrame)")
        report.name = "history-backup-layout-frames"
        report.lifetime = .keepAlways
        add(report)
        for (index, before) in idle.enumerated() {
            for after in [busy[index], completed[index]] {
                XCTAssertEqual(before.minX, after.minX, accuracy: 1, anchors[index].identifier)
                XCTAssertEqual(before.minY, after.minY, accuracy: 1, anchors[index].identifier)
            }
        }
    }

    @MainActor func testHistoryBackupRequiresConsentAndCanRestoreWhileAutomaticBackupIsOff() {
        let app = launch(["--ui-testing-reset", "--ui-testing-reading-library", "--ui-testing-history-cloud"],
                         environment: ["ORACLE_UITEST_CLOUD_RUN_ID": UUID().uuidString])
        let data = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "dataTab", "数据")).firstMatch
        XCTAssertTrue(data.waitForExistence(timeout: 15))
        data.tap()
        app.buttons["settingsButton"].tap()
        let entry = app.buttons["settingsCloudBackupEntry"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()

        let toggle = app.switches["historyBackupToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let enabled = NSPredicate(format: "enabled == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: toggle)], timeout: 5), .completed)
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "测试账号", "其他账号")).firstMatch.waitForExistence(timeout: 5))
        alert.buttons["取消"].tap()
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(app.staticTexts["historyBackupLatest"].exists)

        toggle.tap()
        alert.buttons["确认并开启"].tap()
        let latest = app.staticTexts["historyBackupLatest"]
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        let immediate = app.buttons["historyBackupNow"]
        XCTAssertTrue(immediate.waitForExistence(timeout: 5))
        immediate.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: toggle)], timeout: 10), .completed)
        toggle.tap()
        XCTAssertFalse(immediate.exists)

        let restoreButtons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "historyBackupRestore-"))
        let restore = restoreButtons.firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        XCTAssertEqual(restoreButtons.count, 1)
        let info = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "historyBackupInfo-")).firstMatch
        reveal(restore, app: app)
        XCTAssertNotEqual(info.elementType, .button)
        XCTAssertTrue(info.label.contains("最新"))
        let actualDate = latest.label.replacingOccurrences(of: "最近云端备份 · ", with: "")
        XCTAssertFalse(actualDate.isEmpty)
        XCTAssertTrue(info.label.contains(actualDate))
        XCTAssertFalse(info.label.contains("份档案"))
        XCTAssertTrue(restore.label.contains("恢复"))
        XCTAssertTrue(restore.label.contains("最新"))
        let sourceDevice = restore.label.components(separatedBy: actualDate + " · ").last ?? ""
        XCTAssertFalse(sourceDevice.isEmpty)
        XCTAssertFalse(info.label.contains(sourceDevice))
        XCTAssertGreaterThanOrEqual(restore.frame.height, 44)
        XCTAssertGreaterThanOrEqual(restore.frame.width, 44)
        XCTAssertLessThan(info.frame.maxX, restore.frame.minX)

        info.tap()
        XCTAssertFalse(alert.exists)
        let gap = CGVector(dx: (info.frame.maxX + restore.frame.minX) / 2, dy: restore.frame.midY)
        app.coordinate(withNormalizedOffset: .zero).withOffset(gap).tap()
        XCTAssertFalse(alert.exists)
        restore.tap()
        let counts = alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "1 份档案", "10 条推演")).firstMatch
        XCTAssertTrue(counts.waitForExistence(timeout: 5))
        XCTAssertTrue(counts.label.contains(sourceDevice))
        alert.buttons["合并恢复"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        let status = app.staticTexts["historyBackupStatus"]
        let merged = NSPredicate(format: "label == %@", "所选备份已合并到本机。")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: merged, object: status)], timeout: 10), .completed)
        XCTAssertEqual(toggle.value as? String, "0")
        capture("history-backup-restore", app: app)

        // Start with an empty device library and the same test-only cloud archive.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-testing-reading-library" }
        app.launch()
        let discover = app.buttons["openDiscoveredCloudBackups"]
        XCTAssertTrue(discover.waitForExistence(timeout: 15))
        discover.tap()
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.tap()
        XCTAssertTrue(counts.waitForExistence(timeout: 5))
        alert.buttons["合并恢复"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: merged, object: status)], timeout: 10), .completed)
        app.buttons["closeHistoryCloudBackup"].tap()
        XCTAssertTrue(discover.waitForNonExistence(timeout: 5))
        data.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profileRow-")).firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testLogoutFromSettingsImmediatelyReturnsToGateAndDismissesSettings() {
        let app = launch()
        XCTAssertTrue(app.tabBars.buttons["数据"].waitForExistence(timeout: 10)); app.tabBars.buttons["数据"].tap()
        app.buttons["settingsButton"].tap()
        XCTAssertTrue(app.buttons["settingsAccountEntry"].waitForExistence(timeout: 5))
        app.buttons["settingsAccountEntry"].tap()
        XCUIDevice.shared.press(.home)
        app.activate()
        let logout = app.buttons["logoutAccount"]
        XCTAssertTrue(logout.waitForExistence(timeout: 5))
        logout.tap()
        app.alerts.buttons["退出"].tap()
        XCTAssertTrue(app.buttons["appleSignInButton"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertFalse(app.scrollViews["settingsScroll"].exists)
        XCTAssertFalse(app.buttons["settingsAccountEntry"].exists)
        capture("logout-login-gate", app: app)
    }
}
