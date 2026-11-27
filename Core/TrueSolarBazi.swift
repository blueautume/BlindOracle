import Foundation

/// UTC calendar components of the returned Date are the apparent solar clock,
/// never the physical instant that must be compared with a solar term.
enum TrueSolarTime {
    /// NOAA/Meeus Julian-century formula: apparent minus mean solar time.
    /// https://gml.noaa.gov/grad/solcalc/main.js — calcEquationOfTime
    static func equationOfTimeMinutes(at date: Date) -> Double {
        let jd = date.timeIntervalSince1970 / 86_400 + 2_440_587.5
        let t = (jd - 2_451_545) / 36_525
        let radians = Double.pi / 180
        let longitude = (280.46646 + t * (36_000.76983 + t * 0.0003032))
            .truncatingRemainder(dividingBy: 360) * radians
        let anomaly = (357.52911 + t * (35_999.05029 - 0.0001537 * t)) * radians
        let eccentricity = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
        let seconds = 21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))
        let meanObliquity = 23 + (26 + seconds / 60) / 60
        let omega = (125.04 - 1934.136 * t) * radians
        let obliquity = (meanObliquity + 0.00256 * cos(omega)) * radians
        let y = pow(tan(obliquity / 2), 2)
        let equation = y * sin(2 * longitude) - 2 * eccentricity * sin(anomaly)
            + 4 * eccentricity * y * sin(anomaly) * cos(2 * longitude)
            - 0.5 * y * y * sin(4 * longitude)
            - 1.25 * eccentricity * eccentricity * sin(2 * anomaly)
        return 4 * equation / radians
    }

    /// East-positive longitude, 4 minutes/degree. DST is already in the instant.
    static func apparentDate(at instant: Date, longitude: Double) -> Date {
        instant.addingTimeInterval(longitude * 240 + equationOfTimeMinutes(at: instant) * 60)
    }
}

enum BaziBirthLocation {
    private static let districtsByID: [String: ChinaDistrict] = {
        let catalog = ChinaDistrictCatalog.shared
        var pending = catalog.provinces
        var result: [String: ChinaDistrict] = [:]
        while let district = pending.popLast() {
            result[district.id] = district
            pending.append(contentsOf: catalog.children(of: district))
        }
        return result
    }()

    /// Only a specifically selected district can restore a missing legacy pair.
    /// Withdrawals, invalid/partial points and current location never supply it.
    static func coordinates(for profile: OracleProfile) -> (latitude: Double, longitude: Double)? {
        let withdrawn = profile.declaredUnknownFields ?? profile.unknownFields
        guard !withdrawn.contains(.birthPlace), !withdrawn.contains(.birthCoordinates) else { return nil }
        if let latitude = profile.birthLatitude, let longitude = profile.birthLongitude {
            // The form marks an empty place label as missing even when the
            // coordinate pair is confirmed. Actual withdrawals are checked
            // above, including legacy records without a declaration set.
            guard !profile.unknownFields.contains(.birthCoordinates),
                  latitude.isFinite, longitude.isFinite,
                  (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
            return (latitude, longitude)
        }
        guard profile.birthLatitude == nil, profile.birthLongitude == nil,
              let code = profile.birthDistrictCode, let district = districtsByID[code],
              let latitude = district.latitude, let longitude = district.longitude,
              latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        return (latitude, longitude)
    }
}

struct BaziCalculation: Sendable {
    let result: OracleResult
    /// A complete set of original Chinese pillars for copying.
    let rawPillars: String?
    let partialPillars: String?
    var previewPillars: String? { rawPillars ?? partialPillars }
    let previewPlaceholder: String
}

/// Previews and formal readings share one uninterrupted actor calculation.
/// LunarSwift reference objects never escape to the UI or another actor.
actor TrueSolarBaziEngine {
    static let shared = TrueSolarBaziEngine()
    static let resultVersion = "2.1.0"
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let termZone = TimeZone(secondsFromGMT: 28_800)!

    func calculate(profile: OracleProfile, asOf: Date? = nil) async -> BaziCalculation {
        guard !profile.unknownFields.contains(.birthDate),
              profile.declaredUnknownFields?.contains(.birthDate) != true,
              let birth = profile.birthDate, birth.timeIntervalSince1970.isFinite else {
            return unavailable(L10n.text("请先填写出生日期。", "Enter a birth date first."))
        }
        guard !profile.unknownFields.contains(.birthTimeZone),
              profile.declaredUnknownFields?.contains(.birthTimeZone) != true,
              let zone = TimeZone(identifier: profile.birthTimeZoneID) else {
            return unavailable(L10n.text("出生时区不确定，暂无法计算真太阳时八字。", "The birth time zone is uncertain. The apparent-solar chart cannot be calculated."))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard (1900...2100).contains(calendar.component(.year, from: birth)) else {
            return unavailable(L10n.text("出生日期须在1900–2100年之间。", "The birth date must be between 1900 and 2100."))
        }
        guard let point = BaziBirthLocation.coordinates(for: profile) else {
            return unavailable(L10n.text("请先选择出生地；真太阳时八字需要已确认的出生地经纬度。", "Choose a birthplace first. Confirmed birth coordinates are needed for the apparent-solar chart."))
        }
        let hasTime = profile.birthTimeKnown && !profile.unknownFields.contains(.birthTime)
            && profile.declaredUnknownFields?.contains(.birthTime) != true
        if !hasTime {
            return uncertainTime(profile: profile, birth: birth, longitude: point.longitude, calendar: calendar, asOf: asOf)
        }
        return complete(profile: profile, birth: birth, longitude: point.longitude)
    }

    private func complete(profile: OracleProfile, birth: Date, longitude: Double) -> BaziCalculation {
        // Solar terms are tabulated at fixed UTC+8, not historical Shanghai DST.
        let physical = solar(birth, zone: termZone).lunar
        let termChart = physical.eightChar
        termChart.sect = 2
        let apparent = TrueSolarTime.apparentDate(at: birth, longitude: longitude)
        let apparentSolar = solar(apparent, zone: utc)
        let solarChart = apparentSolar.lunar.eightChar
        solarChart.sect = 2
        let year = termChart.year, month = termChart.month
        let day = solarChart.day, hour = solarChart.time
        let pillars = [year, month, day, hour]
        let dayMaster = String(day.prefix(1))
        let equation = TrueSolarTime.equationOfTimeMinutes(at: birth)
        let civilOffset = Double(TimeZone(identifier: profile.birthTimeZoneID)!.secondsFromGMT(for: birth)) / 60
        let longitudeCorrection = longitude * 4 - civilOffset
        var rows: [OracleRow] = [
            .init(L10n.text("排盘口径", "Chart rules"), rules),
            .init(L10n.text("公历", "Gregorian date"), solar(birth, zone: TimeZone(identifier: profile.birthTimeZoneID)!).ymdhms + " · " + profile.birthTimeZoneID),
            .init(L10n.text("真太阳时", "Apparent solar time"), apparentSolar.ymdhms),
            .init(L10n.text("出生经度", "Birth longitude"), String(format: "%.6f°", longitude)),
            .init(L10n.text("经度及时制校正", "Longitude and civil-offset correction"), String(format: "%+.3f min", longitudeCorrection)),
            .init(L10n.text("均时差", "Equation of time"), String(format: "%+.3f min", equation)),
            .init(L10n.text("农历", "Lunar date"), NativeCalendar.lunarDate(physical)),
            .init(L10n.text("年柱", "Year pillar"), decoratedPillar(year)),
            .init(L10n.text("月柱", "Month pillar"), decoratedPillar(month)),
            .init(L10n.text("日柱", "Day pillar"), decoratedPillar(day)),
            .init(L10n.text("时柱", "Hour pillar"), decoratedPillar(hour)),
            .init(L10n.text("日主", "Day Master"), NativeCalendar.stemBranch(dayMaster)),
            .init(L10n.text("天干十神", "Ten Gods of the heavenly stems"),
                  L10n.text("年：\(god(dayMaster, year)) / 月：\(god(dayMaster, month)) / 时：\(god(dayMaster, hour))",
                            "Year: \(englishGod(god(dayMaster, year))) / Month: \(englishGod(god(dayMaster, month))) / Hour: \(englishGod(god(dayMaster, hour)))")),
            .init(L10n.text("地支藏干", "Hidden stems of the earthly branches"),
                  zip([L10n.text("年", "Year"), L10n.text("月", "Month"), L10n.text("日", "Day"), L10n.text("时", "Hour")], pillars)
                    .map { label, value in "\(label)：\(NativeCalendar.stemBranch(hiddenStems(value)))" }.joined(separator: " / ")),
            .init(L10n.text("日柱旬空", "Day pillar void branches"), NativeCalendar.stemBranch(LunarUtil.getXunKong(ganZhi: day)))
        ]
        var counts = Dictionary(uniqueKeysWithValues: NativeCalendar.elements.map { ($0, 0) })
        for element in pillars.map(elements).joined() { counts[String(element), default: 0] += 1 }
        rows.append(.init(L10n.text("五行表层计数", "Unweighted Five Element counts"),
                          NativeCalendar.elements.enumerated().map { "\(NativeCalendar.element($0.offset)) \(counts[$0.element] ?? 0)" }.joined(separator: " · ")))
        var limitations = baseLimitations
        let gender = chartGender(profile)
        if let gender {
            // Preserve the actual birth-to-Jie interval and physical month pillar.
            let yun = termChart.getYun(gender: gender, sect: 2)
            rows.append(.init(L10n.text("起运", "Luck cycle start"),
                              L10n.text("\(yun.startYear)年\(yun.startMonth)月\(yun.startDay)日后 · \(yun.forward ? "顺排" : "逆排")",
                                        "In \(yun.startYear) years, \(yun.startMonth) months, \(yun.startDay) days · \(yun.forward ? "forward" : "backward")")))
            rows.append(.init(L10n.text("交运公历", "Gregorian cycle start"), yun.startSolar.ymdhms + " · UTC+08:00"))
            for item in yun.getDaYun(n: 9).dropFirst() {
                rows.append(.init(L10n.text("大运 \(item.startYear)–\(item.endYear)", "Luck cycle \(item.startYear)–\(item.endYear)"),
                                  L10n.text("\(item.ganZhi) · 虚岁\(item.startAge)–\(item.endAge)", "\(NativeCalendar.stemBranch(item.ganZhi)) · East Asian age \(item.startAge)–\(item.endAge)")))
            }
        } else {
            limitations.append(L10n.text("排盘性别未确定，本次未输出起运与大运。", "Chart gender is unknown, so luck cycles and their start are unavailable."))
        }
        let result = OracleResult(method: .bazi, version: Self.resultVersion, status: gender != nil ? .complete : .partial,
                                  headline: pillars.map { NativeCalendar.stemBranch($0) }.joined(separator: " "), rows: rows,
                                  evidence: [.init(id: "bazi-day-master", statement: L10n.text("真太阳时日主\(dayMaster)，实际交节月支\(month.suffix(1))；未把缺少某行等同于需要补某行。", "The apparent-solar Day Master is \(NativeCalendar.stemBranch(dayMaster)); the month branch follows the actual solar-term instant. A missing element alone does not imply a need to add it."), topic: "personal")],
                                  limitations: limitations, provenance: provenance)
        return BaziCalculation(result: result, rawPillars: pillars.joined(separator: " "), partialPillars: nil, previewPlaceholder: "")
    }

    private func uncertainTime(profile: OracleProfile, birth: Date, longitude: Double, calendar: Calendar, asOf: Date?) -> BaziCalculation {
        guard let interval = calendar.dateInterval(of: .day, for: birth) else {
            return unavailable(L10n.text("无法确认出生日期在当地时区的范围。", "The birth date's range in its local time zone cannot be confirmed."))
        }
        let first = interval.start, last = interval.end.addingTimeInterval(-1)
        let firstLunar = solar(first, zone: termZone).lunar
        let early = firstLunar.eightChar
        let late = solar(last, zone: termZone).lunar.eightChar
        early.sect = 2; late.sect = 2
        let firstApparent = TrueSolarTime.apparentDate(at: first, longitude: longitude)
        let lastApparent = TrueSolarTime.apparentDate(at: last, longitude: longitude)
        var solarCalendar = Calendar(identifier: .gregorian)
        solarCalendar.timeZone = utc
        var cursor = solarCalendar.startOfDay(for: firstApparent)
        let lastDay = solarCalendar.startOfDay(for: lastApparent)
        var days: [String] = []
        while cursor <= lastDay {
            let chart = solar(cursor, zone: utc).lunar.eightChar
            chart.sect = 2
            if !days.contains(chart.day) { days.append(chart.day) }
            guard let next = solarCalendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        let pillars = [early.year == late.year ? early.year : "_", early.month == late.month ? early.month : "_",
                       days.count == 1 ? days[0] : "_", "_"]
        let displayed = pillars.map { NativeCalendar.stemBranch($0) }
        var rows: [OracleRow] = []
        let gender = chartGender(profile)
        let timeLimit = L10n.text("出生时辰未确定，完整八字待定。", "Birth time is unknown; the complete Four Pillars are pending.")
        var limits = [timeLimit]
        if let gender, let asOf {
            let nextJie = physicalDate(firstLunar.nextJie.solar)
            rows += uncertainLuckRows(birthDay: interval, jie: nextJie, gender: gender, asOf: asOf)
            limits.append(L10n.text("大运按出生当天可能的时刻计算，交运范围采用 UTC+08:00。", "Luck cycles use the possible birth times that day. Transition ranges use UTC+08:00."))
        } else if gender == nil {
            limits.append(L10n.text("排盘性别未确定，本次不输出起运与大运。", "Chart gender is unknown, so luck cycles and their start are unavailable."))
        }
        rows += [
            .init(L10n.text("排盘口径", "Chart rules"), rules),
            .init(L10n.text("公历日期", "Gregorian date"), solar(birth, zone: calendar.timeZone).ymd + " · " + profile.birthTimeZoneID),
            .init(L10n.text("真太阳日期范围", "Apparent-solar date range"), solar(firstApparent, zone: utc).ymd + " – " + solar(lastApparent, zone: utc).ymd),
            .init(L10n.text("年柱", "Year pillar"), displayed[0]),
            .init(L10n.text("月柱", "Month pillar"), displayed[1]),
            .init(L10n.text("日柱", "Day pillar"), displayed[2]),
            .init(L10n.text("时柱", "Hour pillar"), "_")
        ]
        var evidence = [OracleEvidence(id: "bazi-unknown-time", statement: L10n.text("按出生地民用日期的完整实际时间范围枚举真太阳日期；未用保存的中午或其他占位时刻代替真实出生时辰。", "The full actual interval of the local civil date determines the possible apparent-solar dates. A saved noon or other placeholder is never treated as the real birth time."), strength: 0.1, topic: "uncertainty")]
        if early.year != late.year || early.month != late.month {
            let year = candidates(early.year, late.year), month = candidates(early.month, late.month)
            evidence.append(.init(id: "bazi-term-boundary", statement: L10n.text("交节日候选年柱为\(year)，月柱为\(month)。", "Solar-term day candidates: year pillar \(year), month pillar \(month)."), topic: "uncertainty"))
        }
        if days.count > 1 {
            let possibleDays = days.map { NativeCalendar.stemBranch($0) }.joined(separator: " / ")
            evidence.append(.init(id: "bazi-possible-day-pillars", statement: L10n.text("真太阳时跨日，日柱候选为\(possibleDays)。", "Apparent solar time crosses a date boundary. Possible day pillars: \(possibleDays)."), topic: "uncertainty"))
        }
        let result = OracleResult(method: .bazi, version: Self.resultVersion, status: .partial,
                                  headline: displayed.joined(separator: " "),
                                  rows: rows,
                                  evidence: evidence, limitations: limits + baseLimitations,
                                  provenance: provenance)
        return BaziCalculation(result: result, rawPillars: nil, partialPillars: pillars.joined(separator: " "), previewPlaceholder: timeLimit)
    }

    private struct LuckScenario {
        let forward: Bool
        let pillars: [String]
        let startingAge: ClosedRange<Int>
        let starts: [ClosedRange<Date>]

        // Zero means the first cycle might not have started yet.
        func possibleSteps(at date: Date) -> [Int] {
            starts.indices.filter { step in
                (step == 0 || starts[step - 1].lowerBound <= date) && date < starts[step].upperBound
            }
        }

        func currentPillar(for step: Int) -> String {
            step == 0 ? L10n.text("尚未起运", "Before the first luck cycle") : NativeCalendar.stemBranch(pillars[step - 1])
        }
    }

    private func uncertainLuckRows(birthDay: DateInterval, jie: Date, gender: Int, asOf: Date) -> [OracleRow] {
        let segments = birthDay.start < jie && jie < birthDay.end
            ? [DateInterval(start: birthDay.start, end: jie), DateInterval(start: jie, end: birthDay.end)]
            : [birthDay]
        let birthYear = solar(birthDay.start, zone: termZone).year
        let queryYear = solar(asOf, zone: termZone).year
        let displayedSteps = 8
        let stepCount = max(displayedSteps + 1, (queryYear - birthYear) / 10 + 2)
        let scenarios = segments.map { luckScenario(births: $0, gender: gender, stepCount: stepCount) }
        let steps = scenarios.map { $0.possibleSteps(at: asOf) }
        let before = L10n.text("交节前", "Before the solar term")
        let after = L10n.text("交节后", "After the solar term")
        let labels = scenarios.count == 2 ? [before, after] : [""]
        var candidates: [String] = []
        var transitions: [String] = []
        var detail: [OracleRow] = []
        for (index, scenario) in scenarios.enumerated() {
            let prefix = labels[index].isEmpty ? "" : labels[index] + " · "
            for step in steps[index] {
                let pillar = scenario.currentPillar(for: step)
                if !candidates.contains(pillar) { candidates.append(pillar) }
            }
            if let first = steps[index].first {
                transitions.append(prefix + luckDateRange(scenario.starts[first]))
            }
            let direction = scenario.forward ? L10n.text("顺排", "forward") : L10n.text("逆排", "backward")
            detail.append(.init(prefix + L10n.text("起运年龄范围", "Starting age range"),
                                luckAgeRange(scenario.startingAge) + " · " + direction))
            for step in 0..<displayedSteps {
                let pillar = NativeCalendar.stemBranch(scenario.pillars[step])
                detail.append(.init(prefix + L10n.text("大运第 \(step + 1) 步", "Luck cycle \(step + 1)"),
                                    pillar + " · " + luckDateRange(scenario.starts[step])))
            }
        }
        guard !candidates.isEmpty else { return detail }
        let currentLabel = candidates.count == 1
            ? L10n.text("当前大运", "Current luck cycle") : L10n.text("当前大运候选", "Possible current luck cycles")
        let transitionLabel = candidates.count == 1
            ? L10n.text("下次换运日期范围", "Next transition date range") : L10n.text("相关换运日期范围", "Relevant transition date ranges")
        let queryDate = solar(asOf, zone: termZone).ymd
        return [
            .init(currentLabel, candidates.joined(separator: " / ") + " · " + L10n.text("截至本次问事 \(queryDate)", "As of this reading, \(queryDate)")),
            .init(transitionLabel, transitions.joined(separator: " / "))
        ] + detail
    }

    private func luckScenario(births: DateInterval, gender: Int, stepCount: Int) -> LuckScenario {
        let first = solar(births.start, zone: termZone).lunar.eightChar.getYun(gender: gender, sect: 2)
        let pillars = (1...stepCount).map { step in DaYun(yun: first, index: (step - 1) % 60 + 1).ganZhi }
        let firstAge = luckAgeInHours(first)
        var ages = firstAge...firstAge
        var starts: [ClosedRange<Date>] = []
        var cursor = births.start
        while cursor < births.end {
            let seconds = cursor.timeIntervalSince1970
            let nextMinute = Date(timeIntervalSince1970: (floor(seconds / 60) + 1) * 60)
            let next = min(births.end, nextMinute)
            let yun = cursor == births.start ? first : solar(cursor, zone: termZone).lunar.eightChar.getYun(gender: gender, sect: 2)
            let age = luckAgeInHours(yun)
            ages = min(ages.lowerBound, age)...max(ages.upperBound, age)
            let start = yun.startSolar
            // Sect 2 keeps a constant offset in each clock minute. Calendar clamping
            // can shift window extrema, so carry each minute through each anniversary.
            let remainingSeconds = next.timeIntervalSince(cursor) - 1
            for step in 0..<stepCount {
                let earliest = physicalDate(start.nextYear(years: step * 10))
                let latest = earliest.addingTimeInterval(remainingSeconds)
                if step == starts.count {
                    starts.append(earliest...latest)
                } else {
                    let bounds = starts[step]
                    starts[step] = min(bounds.lowerBound, earliest)...max(bounds.upperBound, latest)
                }
            }
            cursor = next
        }
        return LuckScenario(forward: first.forward, pillars: pillars, startingAge: ages, starts: starts)
    }

    private func luckAgeInHours(_ yun: Yun) -> Int {
        ((yun.startYear * 12 + yun.startMonth) * 30 + yun.startDay) * 24 + yun.startHour
    }

    private func luckAgeRange(_ ages: ClosedRange<Int>) -> String {
        let showHours = ages.lowerBound != ages.upperBound && ages.lowerBound / 24 == ages.upperBound / 24
        func age(_ hours: Int) -> String {
            let days = hours / 24
            let years = days / 360, months = days / 30 % 12, remainingDays = days % 30
            if showHours {
                let remainingHours = hours % 24
                return L10n.text("\(years)年\(months)个月\(remainingDays)天\(remainingHours)小时", "\(years)y \(months)m \(remainingDays)d \(remainingHours)h")
            }
            return L10n.text("\(years)年\(months)个月\(remainingDays)天", "\(years)y \(months)m \(remainingDays)d")
        }
        let first = age(ages.lowerBound), last = age(ages.upperBound)
        return first == last ? first : L10n.text("\(first) 至 \(last)", "\(first) to \(last)")
    }

    private func luckDateRange(_ dates: ClosedRange<Date>) -> String {
        let first = solar(dates.lowerBound, zone: termZone)
        let last = solar(dates.upperBound, zone: termZone)
        if first.ymd == last.ymd && dates.lowerBound != dates.upperBound {
            return L10n.text("\(first.ymdhms) 至 \(last.ymdhms)", "\(first.ymdhms) to \(last.ymdhms)")
        }
        return first.ymd == last.ymd ? first.ymd : L10n.text("\(first.ymd) 至 \(last.ymd)", "\(first.ymd) to \(last.ymd)")
    }

    private func unavailable(_ message: String) -> BaziCalculation {
        var result = NativeCalendar.unavailable(.bazi, message)
        result.version = Self.resultVersion
        return BaziCalculation(result: result, rawPillars: nil, partialPillars: nil, previewPlaceholder: message)
    }

    private func chartGender(_ profile: OracleProfile) -> Int? {
        guard !profile.unknownFields.contains(.gender), profile.declaredUnknownFields?.contains(.gender) != true,
              ["男", "女"].contains(profile.sex) else { return nil }
        return profile.sex == "男" ? 1 : 0
    }

    /// Input range validation happens before this helper; corrected clock dates
    /// may cross 1899-12-31 or 2101-01-01 and remain valid calculation coordinates.
    private func solar(_ date: Date, zone: TimeZone) -> Solar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return Solar(year: c.year!, month: c.month!, day: c.day!, hour: c.hour!, minute: c.minute!, second: c.second!)
    }

    private func physicalDate(_ solar: Solar) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = termZone
        return calendar.date(from: DateComponents(year: solar.year, month: solar.month, day: solar.day,
                                                  hour: solar.hour, minute: solar.minute, second: solar.second))!
    }

    private func candidates(_ first: String, _ last: String) -> String {
        first == last ? NativeCalendar.stemBranch(first)
            : L10n.text("交节前\(first) / 交节后\(last)", "Before: \(NativeCalendar.stemBranch(first)) / after: \(NativeCalendar.stemBranch(last))")
    }
    private func elements(_ pillar: String) -> String {
        (LunarUtil.WU_XING_GAN[String(pillar.prefix(1))] ?? "") + (LunarUtil.WU_XING_ZHI[String(pillar.suffix(1))] ?? "")
    }
    private func decoratedPillar(_ pillar: String) -> String {
        "\(NativeCalendar.stemBranch(pillar)) · \(NativeCalendar.fiveElements(elements(pillar))) · \(NativeCalendar.pinyin(LunarUtil.NAYIN[pillar] ?? ""))"
    }
    private func hiddenStems(_ pillar: String) -> String {
        LunarUtil.ZHI_HIDE_GAN[String(pillar.suffix(1))]?.joined() ?? ""
    }
    private func god(_ dayMaster: String, _ pillar: String) -> String {
        LunarUtil.SHI_SHEN[dayMaster + String(pillar.prefix(1))] ?? ""
    }
    private func englishGod(_ value: String) -> String {
        ["比肩": "Peer", "劫财": "Rob Wealth", "食神": "Eating God", "伤官": "Hurting Officer", "正财": "Direct Wealth", "偏财": "Indirect Wealth", "正官": "Direct Officer", "七杀": "Seven Killings", "正印": "Direct Resource", "偏印": "Indirect Resource"][value] ?? value
    }
    private var rules: String {
        L10n.text("真太阳时定日/时柱 · 实际立春换年/十二节换月 · sect 2 零点换日", "Apparent solar time for day/hour · actual Start of Spring and solar-term instants for year/month · sect 2 midnight day boundary")
    }
    private var baseLimitations: [String] {
        [L10n.text("五行计数为未加权的天干地支本气计数，不直接判断日主强弱或喜用神。", "Element counts are unweighted primary stem/branch counts. They do not determine Day Master strength or favorable elements."),
         L10n.text("真太阳时按出生经度与NOAA/Meeus均时差本地计算；地区坐标是代表点，临近换日、时辰或交节边界时需核对出生地点和原始钟表记录。", "Apparent solar time uses birth longitude and the on-device NOAA/Meeus equation of time. Area coordinates are representative points; verify the original birthplace and clock record near day, hour or term boundaries.")]
    }
    private var provenance: String {
        "6tail/lunar-swift MIT · NOAA/Meeus equation of time · on-device apparent-solar day/hour + fixed UTC+08:00 physical solar terms"
    }
}
