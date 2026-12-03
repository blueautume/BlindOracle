import XCTest
import UIKit

final class InteractionUITests: XCTestCase {
    @MainActor func testLanguagePickerPersistsEnglishAcrossLaunches() {
        let app = XCUIApplication()
        let resetLanguage = ["--ui-testing-local", "--ui-testing-reset-language"]
        app.launchArguments = resetLanguage
        app.launch()
        defer {
            app.terminate()
            app.launchArguments = resetLanguage
            app.launch()
            app.terminate()
        }

        let draft = "An unsent question"
        let input = app.questionInput
        guard input.waitForExistence(timeout: 15) else { return XCTFail("Chat input was not shown") }
        input.tap()
        input.typeText(draft)
        app.staticTexts["瞎子"].firstMatch.tap()

        let data = app.tabBars.buttons["数据"]
        guard data.waitForExistence(timeout: 15) else { return XCTFail("Chinese Data tab was not shown") }
        data.tap()
        let settings = app.buttons["设置"]
        guard settings.waitForExistence(timeout: 5) else { return XCTFail("Settings button was not shown") }
        settings.tap()
        let languagePicker = app.buttons["appLanguagePicker"]
        guard languagePicker.waitForExistence(timeout: 5) else { return XCTFail("Language picker was not shown") }
        languagePicker.tap()
        let english = app.buttons["English"]
        guard english.waitForExistence(timeout: 5) else { return XCTFail("English was not offered in the picker") }
        english.tap()
        guard app.navigationBars["Settings"].waitForExistence(timeout: 5) else { return XCTFail("Settings did not switch to English") }
        app.buttons["Done"].tap()
        app.tabBars.buttons["Chat"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, draft)

        app.terminate()
        app.launchArguments = ["--ui-testing-local"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Chat"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.tabBars.buttons["Data"].exists)
    }

    @MainActor func testEnglishTarotReadingFromQuestionToSavedSpread() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset", "-oracle.appLanguage", "en"]
        app.launch()
        let input = app.questionInput
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        XCTAssertEqual(input.label, "What’s on your mind?")
        input.tap()
        input.typeText("Use only tarot. What should I consider before changing jobs?")
        app.buttons["sendQuestion"].tap()
        confirmIntake(in: app)

        let shuffle = app.buttons["shuffleTarot"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 15))
        XCTAssertEqual(shuffle.label, "Shuffle and choose cards")
        shuffle.tap()
        XCTAssertTrue(app.buttons["tarotCard-0"].waitForExistence(timeout: 5))
        for index in 0..<3 { app.buttons["tarotCard-\(index)"].tap() }

        let firstCard = app.buttons["revealTarot-0"]
        XCTAssertTrue(firstCard.waitForExistence(timeout: 5))
        for index in 0..<3 {
            let card = app.buttons["revealTarot-\(index)"]
            waitUntilEnabled(card)
            card.tap()
        }
        let confirm = app.buttons["confirmInteraction"]
        waitUntilEnabled(confirm)
        confirm.tap()

        let reference = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "readingData-")).firstMatch
        XCTAssertTrue(reference.waitForExistence(timeout: 30))
        XCTAssertEqual(reference.label, "View reading")
        for _ in 0..<5 where !reference.isHittable { app.swipeUp() }
        let originalReferenceID = reference.identifier
        reference.tap()
        let resultQuestion = app.staticTexts["runResultsQuestion"]
        XCTAssertTrue(resultQuestion.waitForExistence(timeout: 10))
        let originalQuestion = resultQuestion.label
        XCTAssertTrue(app.otherElements["savedTarotSpread"].exists)
        XCTAssertTrue(app.staticTexts["Initial spread · 3 cards"].exists)

        app.buttons["closeRunResults"].tap()
        input.tap()
        input.typeText("Explain the Advice card without drawing again.")
        app.buttons["sendQuestion"].tap()
        let followUp = app.staticTexts.containing(NSPredicate(
            format: "label CONTAINS %@", "Using your saved reading."
        )).firstMatch
        XCTAssertTrue(followUp.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["shuffleTarot"].exists)
        XCTAssertFalse(app.buttons["confirmIntake"].exists)

        let followUpReference = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND identifier != %@", "readingData-", originalReferenceID
        )).firstMatch
        XCTAssertTrue(followUpReference.waitForExistence(timeout: 5))
        for _ in 0..<5 where !followUpReference.isHittable { app.swipeUp() }
        followUpReference.tap()
        XCTAssertTrue(resultQuestion.waitForExistence(timeout: 10))
        XCTAssertEqual(resultQuestion.label, originalQuestion)
        XCTAssertTrue(app.otherElements["savedTarotSpread"].exists)
    }

    @MainActor func testKeyboardSendSubmitsWrappedQuestionOnceWithoutInsertingANewline() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset", "--ui-testing-reading-library",
                               "-oracle.appLanguage", "zh-Hans"]
        app.launch()
        let input = app.questionInput
        let send = app.buttons["sendQuestion"]
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        XCTAssertFalse(send.isEnabled)
        input.tap()
        let singleLineHeight = input.frame.height
        let question = "这个卦象里的建议具体是什么意思？我最近刚接手一个项目，想把接下来一周最该关注的事情理清楚，请结合刚才的结果详细解释一下。"
        input.typeText(question)
        XCTAssertEqual(input.value as? String, question)
        XCTAssertGreaterThan(input.frame.height, singleLineHeight + 5)

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let names = ["发送", "Send"]
        let keyboardSend = keyboard.descendants(matching: .any).matching(
            NSPredicate(format: "label IN[c] %@ OR identifier IN[c] %@", names, names)
        ).firstMatch
        let showsSendKey = keyboardSend.exists
        if showsSendKey { keyboardSend.tap() } else { input.typeText("\n") }

        let transcript = app.scrollViews["chatTranscript"]
        let sent = transcript.staticTexts.matching(NSPredicate(format: "label == %@", question))
        guard sent.firstMatch.waitForExistence(timeout: 8) else {
            return XCTFail("The keyboard did not send the wrapped question. Draft after Return: \(String(reflecting: input.value))")
        }
        XCTAssertTrue(showsSendKey, "The software keyboard should offer its Send action")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        let draft = input.value as? String ?? ""
        XCTAssertTrue(draft.isEmpty || draft == input.placeholderValue || draft == "说说你想问的事…")
        XCTAssertFalse(draft.contains("\n"))
        XCTAssertEqual(sent.count, 1)

        input.tap()
        input.typeText("   ")
        XCTAssertFalse(send.isEnabled)
        input.typeText("\n")
        XCTAssertEqual(input.value as? String, "   ")
        XCTAssertEqual(sent.count, 1)
    }

    @MainActor func testBubbleMenuCopiesReadingTextAndOffersQuoteOnUserMessages() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset", "--ui-testing-reading-library",
                               "--ui-testing-archived-conflicts", "-oracle.appLanguage", "zh-Hans"]
        app.launch()
        let transcript = app.scrollViews["chatTranscript"]
        let input = app.questionInput
        let question = "推演删除测试10"
        let answer = "第10份测试解读。"
        let details = "原记录分歧：一处倾向先推进，另一处倾向先核对条件。"
        let copy = app.buttons["拷贝"]
        let quote = app.buttons["引用"]

        let userText = transcript.staticTexts[question]
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        let initialDraft = input.value as? String
        for _ in 0..<6 where !userText.isHittable { transcript.swipeUp() }
        userText.press(forDuration: 1.2)
        guard quote.waitForExistence(timeout: 5) else { return XCTFail("Missing user message menu") }
        XCTAssertTrue(copy.isHittable)
        quote.tap()
        XCTAssertTrue(quote.waitForNonExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, initialDraft)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["sendQuestion"].isEnabled)
        let pending = app.descendants(matching: .any).matching(identifier: "pendingQuote").firstMatch
        XCTAssertEqual(pending.label, "我：" + question)
        app.buttons["removePendingQuote"].tap()
        XCTAssertTrue(pending.waitForNonExistence(timeout: 5))
        app.staticTexts["chatTitle"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))

        transcript.staticTexts[answer].press(forDuration: 1.2)
        guard copy.waitForExistence(timeout: 5) else { return XCTFail("Missing reading menu") }
        XCTAssertTrue(quote.isHittable)
        let menu = app.menus.containing(.button, identifier: "引用").firstMatch
        if menu.exists {
            XCTAssertEqual(Set(menu.buttons.allElementsBoundByIndex.map(\.label)), ["拷贝", "引用"])
        }
        for label in ["查询", "翻译", "搜索网页", "Look Up", "Translate", "Search Web"] {
            XCTAssertFalse(app.buttons[label].exists)
        }
        capture("reading-bubble-menu", in: app)
        copy.tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 5))

        let references = transcript.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "readingData-"))
        let reference = try XCTUnwrap(references.allElementsBoundByIndex.last)
        reference.tap()
        let result = app.staticTexts["runResultsQuestion"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertEqual(result.label, question)
        app.buttons["closeRunResults"].tap()

        input.tap()
        input.press(forDuration: 1.2)
        let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["粘贴", "Paste"])).firstMatch
        guard paste.waitForExistence(timeout: 5) else { return XCTFail("Missing paste action in composer") }
        paste.tap()
        XCTAssertEqual(input.value as? String, answer + "\n\n" + details)
    }

    @MainActor func testWholeMessageQuotePreservesDraftAndLinksBackAfterRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset", "--ui-testing-reading-library",
                               "-oracle.appLanguage", "zh-Hans"]
        app.launch()
        let transcript = app.scrollViews["chatTranscript"]
        let input = app.questionInput
        let keyboard = app.keyboards.firstMatch
        let pending = app.descendants(matching: .any).matching(identifier: "pendingQuote").firstMatch
        let remove = app.buttons["removePendingQuote"]
        let firstSource = "推演删除测试10"
        let secondSource = "第8份测试解读。"
        let question = "请解释这个结果的建议。"
        guard input.waitForExistence(timeout: 15) else { return XCTFail("Missing chat composer") }

        func beginQuote(_ text: String) {
            let source = transcript.staticTexts[text]
            for _ in 0..<8 where !source.isHittable {
                if text == firstSource { transcript.swipeUp(velocity: .slow) }
                else { transcript.swipeDown(velocity: .slow) }
            }
            guard source.isHittable else { return XCTFail("Missing source message: \(text)") }
            source.press(forDuration: 1.2)
            let quote = app.buttons["引用"]
            guard quote.waitForExistence(timeout: 5) else { return XCTFail("Missing quote menu") }
            quote.tap()
            XCTAssertTrue(pending.waitForExistence(timeout: 5))
            XCTAssertEqual(pending.label, (text == firstSource ? "我：" : "瞎子：") + text)
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        }

        beginQuote(firstSource)
        XCTAssertFalse(app.buttons["sendQuestion"].isEnabled)
        input.typeText(question)
        remove.tap()
        XCTAssertTrue(pending.waitForNonExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, question)
        app.staticTexts["chatTitle"].tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))

        beginQuote(firstSource)
        app.staticTexts["chatTitle"].tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        beginQuote(secondSource)
        XCTAssertFalse(pending.label.contains(firstSource))
        XCTAssertEqual(input.value as? String, question)
        input.typeText("\n")
        XCTAssertTrue(pending.waitForNonExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))

        let sentQuotes = transcript.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "sentQuote-"))
        let reference = sentQuotes.firstMatch
        XCTAssertTrue(reference.waitForExistence(timeout: 8))
        XCTAssertEqual(reference.label, "瞎子：" + secondSource)
        let followUp = "谢谢你的解释。"
        input.tap()
        input.typeText(followUp)
        app.buttons["sendQuestion"].tap()
        XCTAssertTrue(transcript.staticTexts[followUp].waitForExistence(timeout: 8))

        app.terminate()
        app.launchArguments.removeAll { ["--ui-testing-reset", "--ui-testing-reading-library"].contains($0) }
        app.launch()
        guard input.waitForExistence(timeout: 15) else { return XCTFail("History did not restore") }
        let plainBubble = transcript.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "userBubble-")
        ).containing(.staticText, identifier: followUp).firstMatch
        for _ in 0..<8 where !plainBubble.isHittable { transcript.swipeDown() }
        XCTAssertTrue(plainBubble.exists)
        XCTAssertEqual(plainBubble.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "sentQuote-")).count, 0)

        for _ in 0..<8 where !reference.isHittable { transcript.swipeDown() }
        XCTAssertTrue(reference.isHittable)
        XCTAssertEqual(reference.label, "瞎子：" + secondSource)
        reference.tap()
        let source = transcript.staticTexts[secondSource]
        let reachedSource = NSPredicate { _, _ in source.isHittable && transcript.frame.intersects(source.frame) }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: reachedSource, object: nil)], timeout: 5), .completed)
    }

    @MainActor func testPastingParagraphsKeepsTheDraftAndLimitsComposerHeightToFiveLines() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset"]
        app.launch()
        let input = app.questionInput
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap()
        let oneLineHeight = input.frame.height
        let paragraphs = ["先说工作。", "项目刚刚开始。", "周期是三个月。", "目前只有两位同事。",
                          "希望一周内看到进展。", "我负责协调。", "同事负责技术。", "下周一同步计划。"]
            .joined(separator: "\n")
        UIPasteboard.general.string = paragraphs
        input.press(forDuration: 1.2)
        let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["粘贴", "Paste"])).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        XCTAssertEqual(input.value as? String, paragraphs)
        XCTAssertGreaterThan(input.frame.height, oneLineHeight * 4)
        XCTAssertLessThanOrEqual(input.frame.height, oneLineHeight * 5 + 1)
        XCTAssertTrue(app.buttons["sendQuestion"].isEnabled)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "userBubble-")).firstMatch.exists)
    }

    @MainActor func testTappingOutsideComposerDismissesKeyboardAndPreservesDraft() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset", "--ui-testing-reading-library"]
        app.launch()
        let input = app.questionInput
        let transcript = app.scrollViews["chatTranscript"]
        XCTAssertTrue(transcript.staticTexts["第10份测试解读。"].waitForExistence(timeout: 15))
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        let restingBottom = input.frame.maxY
        let keyboard = app.keyboards.firstMatch
        func assertComposerRaised(line: UInt = #line) {
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5), line: line)
            let keyboardTop = keyboard.frame.minY
            if UIDevice.current.userInterfaceIdiom == .phone, keyboardTop < restingBottom {
                let raised = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    input.frame.maxY <= keyboardTop + 1
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [raised], timeout: 5), .completed,
                               "Composer bottom \(input.frame.maxY), resting \(restingBottom), keyboard \(keyboard.frame)", line: line)
            }
        }
        func assertComposerRestored(line: UInt = #line) {
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), line: line)
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                abs(input.frame.maxY - restingBottom) <= 3
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed,
                           "Composer bottom is \(input.frame.maxY), expected \(restingBottom)", line: line)
        }
        input.tap(); input.typeText("先留下这句话")
        assertComposerRaised()
        app.staticTexts["chatTitle"].tap()
        assertComposerRestored()
        XCTAssertEqual(input.value as? String, "先留下这句话")
        input.tap(); input.typeText("，再继续")
        let continuedDraft = try XCTUnwrap(input.value as? String)
        XCTAssertTrue(continuedDraft.contains("先留下这句话"))
        XCTAssertTrue(continuedDraft.contains("，再继续"))
        assertComposerRaised()
        // The transcript has a 24-point horizontal inset outside every message bubble.
        transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.3)).tap()
        assertComposerRestored()
        XCTAssertEqual(input.value as? String, continuedDraft)
        XCTAssertTrue(app.buttons["sendQuestion"].isEnabled)
    }

    @MainActor func testTarotSelectionAndRevealedCardsSurviveRelaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset"]
        app.launch()
        let input = app.questionInput
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap(); input.typeText("用塔罗看看这次选择有哪些启发")
        app.buttons["sendQuestion"].tap()
        confirmIntake(in: app)
        let shuffle = app.buttons["shuffleTarot"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 15))
        capture("tarot-shuffle", in: app)
        shuffle.tap()
        let first = app.buttons["tarotCard-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 5)); first.tap()
        app.buttons["tarotCard-1"].tap()
        capture("tarot-card-selection", in: app)
        app.buttons["tarotCard-2"].tap()
        let revealFirst = app.buttons["revealTarot-0"]
        XCTAssertTrue(revealFirst.waitForExistence(timeout: 5))
        waitUntilEnabled(revealFirst)
        revealFirst.tap()
        waitUntilEnabled(app.buttons["revealTarot-1"])
        XCTAssertFalse(app.buttons["confirmInteraction"].isEnabled)
        let firstCard = revealFirst.label
        app.buttons["deferInteraction"].tap()
        app.terminate()
        app.launchArguments = ["--ui-testing-local"]
        app.launch()
        XCTAssertTrue(app.buttons["interactionCard"].waitForExistence(timeout: 15)); app.buttons["interactionCard"].tap()
        XCTAssertTrue(app.buttons["revealTarot-0"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["revealTarot-0"].label, firstCard)
        XCTAssertFalse(app.buttons["revealTarot-0"].isEnabled)
        let revealSecond = app.buttons["revealTarot-1"]
        waitUntilEnabled(revealSecond)
        revealSecond.tap()
        let revealThird = app.buttons["revealTarot-2"]
        waitUntilEnabled(revealThird)
        revealThird.tap()
        waitUntilEnabled(app.buttons["confirmInteraction"])
        capture("tarot-three-cards", in: app)
        app.buttons["confirmInteraction"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "这次推演已完成")).firstMatch.waitForExistence(timeout: 30))
    }

    @MainActor func testChangingTopicDuringTarotKeepsThePendingSelectionInHistory() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset"]
        app.launch()
        let original = "用塔罗看看这次选择有哪些启发"
        send(original, in: app)
        confirmIntake(in: app)
        let shuffle = app.buttons["shuffleTarot"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 15)); shuffle.tap()
        XCTAssertTrue(app.buttons["tarotCard-0"].waitForExistence(timeout: 5))
        for index in 0..<3 { app.buttons["tarotCard-\(index)"].tap() }
        let first = app.buttons["revealTarot-0"]
        let second = app.buttons["revealTarot-1"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        waitUntilEnabled(first); first.tap()
        waitUntilEnabled(second)
        let originalCard = first.label
        app.buttons["deferInteraction"].tap()
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))

        let next = "换个问题，只用八字看看我同事王安的事业"
        send(next, in: app)
        let form = app.scrollViews["intakeFormScroll"]
        XCTAssertTrue(form.waitForExistence(timeout: 15))
        XCTAssertTrue(form.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "王安的事业")).firstMatch.exists)
        XCTAssertFalse(form.staticTexts[original].exists)
        XCTAssertFalse(app.buttons["interactionCard"].exists)
        app.terminate()
        app.launchArguments = ["--ui-testing-local"]
        app.launch()
        XCTAssertTrue(form.waitForExistence(timeout: 15))
        XCTAssertTrue(form.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "王安的事业")).firstMatch.exists)
        dismissReadingDetailsSheet(in: app)
        XCTAssertTrue(form.waitForNonExistence(timeout: 5))

        app.buttons["historyButton"].tap()
        let history = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "historyRow-", original)).firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10)); history.tap()
        let resume = app.buttons["interactionCard"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10)); resume.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertEqual(first.label, originalCard)
        XCTAssertFalse(first.isEnabled)
        XCTAssertTrue(second.isEnabled)
        XCTAssertFalse(app.buttons["confirmInteraction"].isEnabled)
        XCTAssertFalse(shuffle.exists)
    }

    @MainActor func testTarotClarificationResumesTheFourthCardAndKeepsTheOriginalSpread() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset"]
        app.launch()
        send("用塔罗看看这次选择有哪些启发", in: app)
        confirmIntake(in: app)
        let shuffle = app.buttons["shuffleTarot"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 15)); shuffle.tap()
        XCTAssertTrue(app.buttons["tarotCard-0"].waitForExistence(timeout: 5))
        for index in 0..<3 { app.buttons["tarotCard-\(index)"].tap() }
        for index in 0..<3 {
            let card = app.buttons["revealTarot-\(index)"]
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            waitUntilEnabled(card); card.tap()
        }
        let confirm = app.buttons["confirmInteraction"]
        waitUntilEnabled(confirm)
        let initialCards = (0..<3).map { app.buttons["revealTarot-\($0)"].label }
        confirm.tap()
        let originalReference = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "readingData-")).firstMatch
        XCTAssertTrue(originalReference.waitForExistence(timeout: 30))
        let originalID = originalReference.identifier

        let focus = "行动前最值得核实的条件"
        send("补抽一张，\(focus)", in: app)
        XCTAssertTrue(app.staticTexts["tarotClarificationFocus"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["tarotClarificationFocus"].label, focus)
        XCTAssertTrue(app.buttons["cancelTarotClarification"].exists)
        XCTAssertFalse(app.buttons["confirmIntake"].exists)
        shuffle.tap()
        XCTAssertTrue(app.buttons["tarotCard-0"].waitForExistence(timeout: 5)); app.buttons["tarotCard-0"].tap()
        let clarificationCard = app.buttons["revealTarot-0"]
        XCTAssertTrue(clarificationCard.waitForExistence(timeout: 5))
        waitUntilEnabled(clarificationCard)
        XCTAssertFalse(app.buttons["revealTarot-1"].exists)
        clarificationCard.tap()
        waitUntilEnabled(confirm)
        XCTAssertFalse(app.buttons["cancelTarotClarification"].exists)
        let revealedLabel = clarificationCard.label
        let revealedName = try XCTUnwrap(revealedLabel.split(separator: "，").dropFirst().first)
        XCTAssertFalse(initialCards.contains { $0.split(separator: "，").dropFirst().first == revealedName })
        app.buttons["deferInteraction"].tap()
        app.terminate()
        app.launchArguments = ["--ui-testing-local"]
        app.launch()

        let resume = app.buttons["interactionCard"]
        XCTAssertTrue(resume.waitForExistence(timeout: 15)); resume.tap()
        XCTAssertTrue(clarificationCard.waitForExistence(timeout: 5))
        XCTAssertEqual(clarificationCard.label, revealedLabel)
        XCTAssertFalse(clarificationCard.isEnabled)
        XCTAssertFalse(app.buttons["shuffleTarot"].exists)
        waitUntilEnabled(confirm); confirm.tap()

        let newReference = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier != %@",
            "readingData-", originalID)).firstMatch
        XCTAssertTrue(newReference.waitForExistence(timeout: 30))
        for _ in 0..<5 where !newReference.isHittable { app.scrollViews["chatTranscript"].swipeUp() }
        XCTAssertTrue(newReference.isHittable); newReference.tap()
        let results = app.scrollViews["runResultsSheet"]
        XCTAssertTrue(results.waitForExistence(timeout: 10))
        for label in initialCards {
            XCTAssertTrue(results.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch.exists)
        }
        let savedFocus = app.staticTexts["savedTarotClarificationFocus-0"]
        for _ in 0..<5 where !savedFocus.isHittable { results.swipeUp() }
        XCTAssertEqual(savedFocus.label, focus)
        XCTAssertTrue(results.descendants(matching: .any).matching(NSPredicate(format: "label == %@", revealedLabel)).firstMatch.exists)
    }

    @MainActor func testSelectedNumbersReachMeihuaAfterSixCoinCasts() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset", "--ui-testing-location-fixture",
                               "--ui-testing-reset-language", "-oracle.appLanguage", "zh-Hans"]
        app.launch()
        selectCastingMode(method: "meihua", mode: "threeNumbers", in: app)
        send("只用梅花和六爻报数，看看这次出行如何安排", in: app)
        XCTAssertTrue(app.buttons["confirmIntake"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.scrollViews.matching(identifier: "intakeFormScroll").count, 1)
        XCTAssertFalse(app.textFields["intakeNumber-0"].exists)
        confirmIntake(in: app)
        let firstNumber = app.textFields["interactionNumber-0"]
        XCTAssertTrue(firstNumber.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["confirmInteraction"].isEnabled)
        for (index, value) in ["8", "8", "6"].enumerated() {
            let field = app.textFields["interactionNumber-\(index)"]
            field.tap(); field.typeText(value)
        }
        let dismissKeyboard = app.buttons["dismissNumberKeyboard"]
        XCTAssertTrue(dismissKeyboard.waitForExistence(timeout: 5)); dismissKeyboard.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let confirmNumbers = app.buttons["confirmInteraction"]
        waitUntilEnabled(confirmNumbers)
        capture("three-numbers-filled-in-interaction", in: app)
        confirmNumbers.tap()
        let cast = app.buttons["castCoins"]
        XCTAssertTrue(cast.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "castCoins").count, 1)
        XCTAssertFalse(app.buttons["confirmIntake"].exists)
        XCTAssertFalse(app.buttons["confirmInteraction"].exists)
        for index in 0..<6 {
            waitUntilEnabled(cast)
            cast.tap()
            if index == 2 { capture("six-coins-halfway", in: app) }
        }
        openCompletedCoinHexagram(in: app)
        let confirm = app.buttons["confirmInteraction"]
        waitUntilEnabled(confirm)
        capture("six-coins-complete", in: app)
        confirm.tap()
        openResults(in: app)
        let numbers = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "8、8、6")).firstMatch
        for _ in 0..<10 where !numbers.isHittable { app.scrollViews["runResultsSheet"].swipeUp() }
        XCTAssertTrue(numbers.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "三数法")).firstMatch.exists)
        capture("numbers-in-meihua-result", in: app)
    }

    @MainActor func testBronzeCoinTapResumeAndCompleteSixLines() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset", "--ui-testing-reset-language",
                               "-oracle.appLanguage", "zh-Hans"]
        app.launch()
        send("只用六爻看看这次出行如何安排", in: app)
        confirmIntake(in: app)

        let cast = app.buttons["castCoins"]
        let confirm = app.buttons["confirmInteraction"]
        let progress = app.staticTexts["coinCastProgress"]
        let lineTitle = app.staticTexts["coinLineTitle"]
        let viewHexagram = app.buttons["viewCoinHexagram"]

        @MainActor func expectCastingLayout(action: XCUIElement, line: UInt = #line) {
            let title = app.descendants(matching: .any).matching(identifier: "coinCastTitle").firstMatch
            let question = app.staticTexts["coinCastQuestion"]
            let screen = app.frame
            let viewport = app.scrollViews["interactionScroll"].frame.intersection(screen)
            var previousBottom = viewport.minY
            for element in [title, question, app.images["coinTray"], progress, lineTitle, action] {
                XCTAssertTrue(element.exists, element.identifier, line: line)
                let frame = element.frame
                XCTAssertGreaterThan(frame.height, 0, element.identifier, line: line)
                XCTAssertTrue(screen.insetBy(dx: -1, dy: -1).contains(frame), element.identifier, line: line)
                XCTAssertGreaterThanOrEqual(frame.minY + 1, previousBottom, element.identifier, line: line)
                previousBottom = frame.maxY
            }
            XCTAssertEqual(title.frame.minX, question.frame.minX, accuracy: 4, line: line)
            XCTAssertFalse(app.staticTexts["coinCastHint"].exists, line: line)
            XCTAssertFalse(app.staticTexts["六爻　/　铜钱法"].exists, line: line)
            XCTAssertLessThanOrEqual(lineTitle.frame.maxY, viewport.maxY + 1, line: line)
            XCTAssertGreaterThanOrEqual(action.frame.minY + 1, viewport.maxY, action.identifier, line: line)
        }

        @MainActor func expectCount(_ count: Int, line: UInt = #line) {
            let expected = NSPredicate(format: "label == %@", "已得 \(count) / 6 爻")
            let update = XCTNSPredicateExpectation(predicate: expected, object: progress)
            XCTAssertEqual(XCTWaiter.wait(for: [update], timeout: 5), .completed, line: line)
            XCTAssertFalse(confirm.exists, line: line)
            if count < 6 {
                XCTAssertFalse(viewHexagram.exists, line: line)
                waitUntilEnabled(cast)
                XCTAssertTrue(cast.isHittable, line: line)
            }
        }

        XCTAssertTrue(cast.waitForExistence(timeout: 15))
        expectCount(0)
        XCTAssertEqual(cast.label, "掷三钱")
        XCTAssertFalse(app.staticTexts["听风者"].exists)
        expectCastingLayout(action: cast)
        let initialActionFrame = cast.frame

        @MainActor func expectFixedAction(_ action: XCUIElement, line: UInt = #line) {
            XCTAssertTrue(action.isHittable, action.identifier, line: line)
            let frame = action.frame
            XCTAssertEqual(frame.minX, initialActionFrame.minX, accuracy: 1, action.identifier, line: line)
            XCTAssertEqual(frame.minY, initialActionFrame.minY, accuracy: 1, action.identifier, line: line)
            XCTAssertEqual(frame.width, initialActionFrame.width, accuracy: 1, action.identifier, line: line)
            XCTAssertEqual(frame.height, initialActionFrame.height, accuracy: 1, action.identifier, line: line)
        }

        capture("bronze-coins-ready", in: app)
        cast.tap()
        expectCount(1)
        expectCastingLayout(action: cast)
        expectFixedAction(cast)
        XCTAssertTrue(lineTitle.waitForExistence(timeout: 5))
        let firstLine = lineTitle.label
        XCTAssertFalse(firstLine.isEmpty)
        capture("bronze-coins-first-line", in: app)

        app.buttons["deferInteraction"].tap()
        XCTAssertTrue(cast.waitForNonExistence(timeout: 5))
        let resume = app.buttons["interactionCard"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        for _ in 0..<5 where !resume.isHittable { app.scrollViews["chatTranscript"].swipeUp() }
        XCTAssertTrue(resume.isHittable)
        resume.tap()
        XCTAssertTrue(cast.waitForExistence(timeout: 10))
        expectCount(1)
        expectFixedAction(cast)
        XCTAssertEqual(lineTitle.label, firstLine)

        for count in 2...6 {
            cast.tap()
            expectCount(count)
        }
        XCTAssertFalse(cast.exists)
        XCTAssertTrue(viewHexagram.isHittable)
        expectCastingLayout(action: viewHexagram)
        expectFixedAction(viewHexagram)
        capture("bronze-coins-complete", in: app)
        openCompletedCoinHexagram(in: app)
        expectFixedAction(confirm)
        let reviewTitle = app.staticTexts["coinReviewTitle"]
        let reviewQuestion = app.staticTexts["coinReviewQuestion"]
        XCTAssertEqual(reviewTitle.label, "六爻成卦")
        XCTAssertTrue(reviewQuestion.exists)
        XCTAssertEqual(reviewTitle.frame.minX, reviewQuestion.frame.minX, accuracy: 4)
        XCTAssertLessThanOrEqual(reviewTitle.frame.maxY, reviewQuestion.frame.minY + 1)
        XCTAssertFalse(app.staticTexts["六爻　/　铜钱法"].exists)
        XCTAssertFalse(app.staticTexts["听风者"].exists)
        let original = app.staticTexts["coinOriginalName"]
        XCTAssertTrue(original.exists)
        XCTAssertFalse(original.label.isEmpty)
        let changed = app.staticTexts["coinChangedName"]
        let hasChangedHexagram = changed.exists
        if hasChangedHexagram { XCTAssertFalse(changed.label.isEmpty) }

        let names = ["老阴", "少阳", "少阴", "老阳"]
        var lineNames: [String] = []
        for index in 0..<6 {
            let row = app.descendants(matching: .any).matching(identifier: "castLine-\(index)").firstMatch
            XCTAssertTrue(row.exists, "Missing cast record \(index + 1)")
            lineNames.append(try XCTUnwrap(names.first(where: { row.label.contains($0) }), row.label))
        }
        XCTAssertTrue(firstLine.contains(lineNames[0]))
        XCTAssertEqual(hasChangedHexagram, lineNames.contains("老阴") || lineNames.contains("老阳"))
        waitUntilEnabled(confirm)
        capture("bronze-coins-hexagram-details", in: app)
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))
    }

    @MainActor func testYarrowInteractionUsesThreeChangesAndCompletesSixLines() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset", "--ui-testing-reset-language",
                               "-oracle.appLanguage", "zh-Hans"]
        app.launch()
        selectCastingMode(method: "liuyao", mode: "yarrow", in: app)
        send("只用六爻蓍草看看明天出行如何安排", in: app)
        confirmIntake(in: app)
        let cast = app.buttons["castCoins"]
        XCTAssertTrue(cast.waitForExistence(timeout: 10))
        XCTAssertTrue(cast.label.contains("归奇"))
        XCTAssertFalse(cast.label.contains("铜钱"))
        for index in 0..<6 {
            waitUntilEnabled(cast)
            cast.tap()
            if index == 0 {
                XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "三变余")).firstMatch.waitForExistence(timeout: 5))
                capture("yarrow-three-changes", in: app)
            }
        }
        let confirm = app.buttons["confirmInteraction"]
        waitUntilEnabled(confirm)
        confirm.tap()
        openResults(in: app)
        let castingStyle = app.descendants(matching: .any).matching(identifier: "resultRow-liuyao-0").firstMatch
        XCTAssertTrue(castingStyle.waitForExistence(timeout: 10))
        XCTAssertTrue(castingStyle.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "蓍草")).firstMatch.exists)
    }

    @MainActor func testManualLiuyaoRequiresSixResultsAndRestoresAnEditedIncompleteDraft() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-local", "--ui-testing-reset", "--ui-testing-reset-language",
                               "-oracle.appLanguage", "zh-Hans"]
        app.launch()
        selectCastingMode(method: "liuyao", mode: "manual", in: app)
        send("只用六爻看看这次出行如何安排", in: app)
        confirmIntake(in: app)
        let progress = app.staticTexts["manualLineProgress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 10))
        XCTAssertTrue(progress.label.contains("0 / 6"))
        XCTAssertFalse(app.buttons["castCoins"].exists)
        XCTAssertFalse(app.buttons["generateNumbers"].exists)
        XCTAssertFalse(app.buttons["manualLine-1-6"].isEnabled)
        let confirm = app.buttons["confirmInteraction"]
        XCTAssertFalse(confirm.isEnabled)
        let interactionScroll = app.scrollViews["interactionScroll"]
        let navigation = app.navigationBars.containing(.button, identifier: "deferInteraction").firstMatch
        @MainActor func revealManualOption(_ option: XCUIElement, scrollingUp: Bool) {
            XCTAssertTrue(interactionScroll.waitForExistence(timeout: 10))
            XCTAssertTrue(navigation.exists)
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            @MainActor func fitsAboveFooter() -> Bool {
                let frame = option.frame
                let top = max(interactionScroll.frame.minY, navigation.frame.maxY) + 8
                let bottom = min(interactionScroll.frame.maxY, confirm.frame.minY) - 8
                return frame.height > 0 && frame.minY >= top && frame.maxY <= bottom && option.isHittable
            }
            for _ in 0..<12 {
                if fitsAboveFooter() { break }
                if scrollingUp { interactionScroll.swipeUp() }
                else { interactionScroll.swipeDown() }
            }
            XCTAssertTrue(fitsAboveFooter(),
                          "Manual option must be fully above the fixed confirmation footer before tapping. "
                          + "Option: \(option.frame), navigation: \(navigation.frame), confirm: \(confirm.frame).\n\(app.debugDescription)")
        }
        for (index, value) in [6, 7, 8, 9, 7].enumerated() {
            let option = app.buttons["manualLine-\(index)-\(value)"]
            revealManualOption(option, scrollingUp: true)
            option.tap()
            XCTAssertTrue(option.isSelected, "Failed to select \(option.identifier).\n\(app.debugDescription)")
            XCTAssertFalse(confirm.isEnabled)
        }
        let correction = app.buttons["manualLine-0-9"]
        revealManualOption(correction, scrollingUp: false)
        correction.tap()
        XCTAssertTrue(correction.isSelected)
        XCTAssertTrue(progress.label.contains("5 / 6"))
        XCTAssertFalse(confirm.isEnabled)
        capture("manual-liuyao-five-lines-with-correction", in: app)
        app.buttons["deferInteraction"].tap()

        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-testing-reset" }
        app.launch()
        let resume = app.buttons["interactionCard"]
        XCTAssertTrue(resume.waitForExistence(timeout: 15)); resume.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 10))
        XCTAssertTrue(progress.label.contains("5 / 6"))
        XCTAssertTrue(app.buttons["manualLine-0-9"].isSelected)
        XCTAssertFalse(app.buttons["manualLine-0-6"].isSelected)
        XCTAssertFalse(confirm.isEnabled)
        XCTAssertFalse(app.buttons["castCoins"].exists)
        let finalLine = app.buttons["manualLine-5-8"]
        revealManualOption(finalLine, scrollingUp: true)
        finalLine.tap()
        waitUntilEnabled(confirm)
        capture("manual-liuyao-six-entered-lines", in: app)
        confirm.tap()
        openResults(in: app)
        let method = app.descendants(matching: .any).matching(identifier: "resultRow-liuyao-0").firstMatch
        XCTAssertTrue(method.waitForExistence(timeout: 10))
        XCTAssertTrue(method.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "实体铜钱投掷录入")).firstMatch.exists)
        let values = app.descendants(matching: .any).matching(identifier: "resultRow-liuyao-1").firstMatch
        XCTAssertTrue(values.staticTexts["9 7 8 9 7 8"].exists)
        capture("manual-liuyao-exact-entered-results", in: app)
    }

    @MainActor private func send(_ question: String, in app: XCUIApplication) {
        let input = app.questionInput
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        input.tap(); input.typeText(question)
        app.buttons["sendQuestion"].tap()
    }

    @MainActor private func confirmIntake(in app: XCUIApplication) {
        let confirm = app.buttons["confirmIntake"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15))
        XCTAssertTrue(app.scrollViews["intakeFormScroll"].exists)
        for _ in 0..<24 where !confirm.isHittable { app.scrollViews["intakeFormScroll"].swipeUp() }
        XCTAssertTrue(confirm.isHittable)
        confirm.tap()
    }

    @MainActor private func openResults(in app: XCUIApplication) {
        let summary = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "这次推演已完成")).firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 30))
        let reference = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "readingData-")).firstMatch
        for _ in 0..<5 where !reference.isHittable { app.swipeUp() }
        XCTAssertTrue(reference.isHittable)
        reference.tap()
        XCTAssertTrue(app.staticTexts["runResultsQuestion"].waitForExistence(timeout: 10))
    }

    @MainActor private func waitUntilEnabled(_ element: XCUIElement) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
    }

    @MainActor private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
