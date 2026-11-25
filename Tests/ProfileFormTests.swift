import XCTest
@testable import BlindOracle

final class ProfileFormTests: XCTestCase {
    func testLunarLeapMonthSelectionClampsDayAndPreservesBirthClock() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        var profile = OracleProfile()
        profile.birthDate = calendar.date(from: DateComponents(year: 2023, month: 3, day: 21, hour: 8, minute: 30))
        var draft = ProfileFormDraft(profile: profile)
        var lunar = try XCTUnwrap(BirthLunarDate(date: draft.birthDate, timeZone: draft.birthZone))
        XCTAssertEqual(lunar.label, "2023年二月三十")
        let leapMonth = try XCTUnwrap(lunar.months.first { $0.month == -2 })
        lunar.selectMonth(leapMonth)
        XCTAssertEqual(lunar.label, "2023年闰二月廿九")

        draft.setBirthDate(try XCTUnwrap(lunar.solarDate(in: draft.birthZone)))
        let saved = try draft.validatedProfile()
        XCTAssertEqual(saved.birthDateText, "2023-04-19")
        XCTAssertEqual(saved.birthTimeText, "08:30")
        lunar.selectYear(2024)
        XCTAssertEqual(lunar.month, 2)
    }

    func testLunarDateBoundsFollowLocalGregorianBirthYears() throws {
        for zoneID in ["Asia/Shanghai", "America/New_York"] {
            let zone = try XCTUnwrap(TimeZone(identifier: zoneID))
            let dates = ProfileFormDraft.allowedBirthDates(in: zone)
            let first = try XCTUnwrap(BirthLunarDate(date: dates.lowerBound, timeZone: zone))
            let last = try XCTUnwrap(BirthLunarDate(date: dates.upperBound, timeZone: zone))
            XCTAssertEqual(first.label, "1899年腊月初一")
            XCTAssertEqual(first.months.map(\.month), [12])
            XCTAssertEqual(last.label, "2100年腊月初一")
            let lastMonth = try XCTUnwrap(last.months.last)
            XCTAssertEqual(BirthLunarDate.days(in: lastMonth), 1...1)
        }
    }

    func testLunarSelectionRejectsCivilDateSkippedInBirthZone() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Pacific/Apia"))
        let sameDateElsewhere = try XCTUnwrap(ISO8601DateFormatter().date(from: "2011-12-30T12:00:00Z"))
        let lunar = try XCTUnwrap(BirthLunarDate(date: sameDateElsewhere, timeZone: .gmt))
        XCTAssertNil(lunar.solarDate(in: zone))
    }

    func testLegacyProfileWithoutRecordedClockDoesNotDisplayOrSaveNoon() throws {
        var profile = OracleProfile()
        profile.alias = "陈平"
        let draft = ProfileFormDraft(profile: profile)
        XCTAssertFalse(draft.profile.birthTimeKnown)
        let saved = try draft.validatedProfile()
        XCTAssertNil(saved.birthDate)
        XCTAssertNil(saved.birthTimeText)
        XCTAssertTrue(saved.unknownFields.contains(.birthTime))
    }

    func testAliasOnlyValidationPreservesPreciseBirthdayAndDoesNotInventMissingFacts() throws {
        var profile = OracleProfile(); profile.alias = "陈平"
        profile.birthDate = Date(timeIntervalSince1970: 1_000_000_037)
        profile.birthDateText = "2001-09-09"; profile.birthTimeText = "09:46:37"
        profile.birthTimeKnown = true; profile.birthTimeZoneID = "Asia/Shanghai"
        profile.unknownFields = [.birthCoordinates, .birthPlace]
        var draft = ProfileFormDraft(profile: profile)
        draft.profile.alias = "陈平安"
        let saved = try draft.validatedProfile()
        XCTAssertEqual(saved.alias, "陈平安")
        XCTAssertEqual(saved.birthDate, profile.birthDate)
        XCTAssertEqual(saved.birthDateText, profile.birthDateText)
        XCTAssertEqual(saved.birthTimeText, profile.birthTimeText)
        XCTAssertEqual(saved.birthTimeZoneID, profile.birthTimeZoneID)
        XCTAssertNil(saved.birthLatitude); XCTAssertNil(saved.birthLongitude)
        XCTAssertTrue(saved.unknownFields.contains(.birthPlace))
    }

    func testUnknownDatesRemainUnknownAndTwoDraftsNeverShareClockState() throws {
        var first = ProfileFormDraft(profile: OracleProfile())
        var second = ProfileFormDraft(profile: OracleProfile())
        first.profile.alias = "甲"; second.profile.alias = "乙"
        first.birthDateKnown = true; first.birthDateChoiceChanged = true
        first.birthClockEdited = true
        first.profile.birthTimeZoneID = "Asia/Tokyo"
        first.profile.unknownFields.remove(.birthTimeZone)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        first.birthDate = calendar.date(from: DateComponents(year: 1990, month: 1, day: 2, hour: 12))!
        let savedFirst = try first.validatedProfile()
        let savedSecond = try second.validatedProfile()
        XCTAssertEqual(savedFirst.birthDateText, "1990-01-02")
        XCTAssertNotNil(savedFirst.birthDate)
        XCTAssertNil(savedSecond.birthDate); XCTAssertNil(savedSecond.birthDateText)
        XCTAssertFalse(savedSecond.birthTimeKnown)
        XCTAssertTrue(savedSecond.unknownFields.contains(.birthDate))
        XCTAssertTrue(savedSecond.unknownFields.contains(.birthTimeZone))
        XCTAssertNotEqual(savedFirst.id, savedSecond.id)
    }

    func testCanceledDraftRetainsClockEditsAlongsideInvalidCoordinatesAndMissingAlias() throws {
        var draft = ProfileFormDraft(profile: OracleProfile())
        draft.birthDateKnown = true; draft.birthDateChoiceChanged = true
        draft.profile.birthTimeKnown = true; draft.birthTimeChoiceChanged = true
        draft.birthClockEdited = true
        draft.profile.birthTimeZoneID = "Asia/Tokyo"
        draft.profile.unknownFields.remove(.birthTimeZone)
        draft.profile.currentLatitude = 91
        draft.profile.birthLongitude = 181
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        draft.birthDate = calendar.date(from: DateComponents(year: 1992, month: 6, day: 15, hour: 8, minute: 30))!
        XCTAssertThrowsError(try draft.validatedProfile())
        let snapshot = draft.draftProfile
        XCTAssertEqual(snapshot.birthDateText, "1992-06-15")
        XCTAssertEqual(snapshot.birthTimeText, "08:30")
        XCTAssertEqual(snapshot.birthDate, draft.birthDate)
        XCTAssertEqual(snapshot.currentLatitude, 91)
        XCTAssertEqual(snapshot.birthLongitude, 181)
        XCTAssertFalse(snapshot.unknownFields.contains(.birthDate))
        XCTAssertFalse(snapshot.unknownFields.contains(.birthTime))
        XCTAssertFalse(snapshot.declaredUnknownFields?.contains(.birthDate) == true)
        XCTAssertEqual(snapshot.normalizedAlias, "")
        let restored = ProfileFormDraft(profile: snapshot)
        XCTAssertEqual(restored.birthDate, draft.birthDate)
        XCTAssertTrue(restored.birthDateKnown)
        XCTAssertTrue(restored.profile.birthTimeKnown)
    }

    func testMissingAliasIsAcceptedAndInvalidCoordinatesPreventFinalSubmission() throws {
        var draft = ProfileFormDraft(profile: OracleProfile())
        let anonymous = try draft.validatedProfile()
        XCTAssertNil(anonymous.alias)
        draft.profile.alias = "甲"; draft.profile.currentLatitude = 91
        XCTAssertThrowsError(try draft.validatedProfile())
        draft.profile.currentLatitude = nil; draft.profile.currentTimeZoneID = "Invalid/Timezone"
        XCTAssertThrowsError(try draft.validatedProfile())
        draft.profile.currentTimeZoneID = "Asia/Shanghai"; draft.profile.birthLatitude = 91
        XCTAssertThrowsError(try draft.validatedProfile())
        XCTAssertEqual(draft.draftProfile.birthLatitude, 91)
    }
}
