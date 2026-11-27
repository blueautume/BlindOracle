import SwiftUI
import UIKit

struct ProfileFormError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct ProfileFormDraft: Identifiable {
    var profile: OracleProfile
    var id: UUID { profile.id }
    var birthDateKnown: Bool
    var birthDate: Date
    var lastValidBirthZoneID: String
    var birthDateChoiceChanged = false
    var birthTimeChoiceChanged = false
    var birthClockEdited = false
    var birthZoneEdited = false
    var editedFields: Set<OracleField> = []

    init(profile: OracleProfile) {
        var editable = profile
        // Preserve explicit markers from saved profiles before adding the
        // editor's defaults for missing data on a new, empty profile.
        editable.declaredUnknownFields = profile.declaredUnknownFields ?? profile.unknownFields
        if profile.birthDate == nil { editable.unknownFields.insert(.birthDate) }
        // Legacy profiles may default to birthTimeKnown even when no clock was recorded.
        if !profile.birthTimeKnown || editable.unknownFields.contains(.birthTime)
            || (profile.birthDate == nil && (profile.birthTimeText ?? "").isEmpty) {
            editable.birthTimeKnown = false
            editable.unknownFields.insert(.birthTime)
        }
        if profile.normalizedAlias.isEmpty, profile.birthDate == nil, !editable.birthTimeKnown,
           profile.birthPlace.isEmpty, profile.birthLatitude == nil, profile.birthLongitude == nil {
            editable.birthTimeZoneID = OracleProfile.defaultChinaTimeZoneID
            editable.unknownFields.insert(.birthTimeZone)
        }
        if profile.sex == "未提供" { editable.unknownFields.insert(.gender) }
        if profile.birthPlace.isEmpty { editable.unknownFields.insert(.birthPlace) }
        if profile.birthLatitude == nil || profile.birthLongitude == nil { editable.unknownFields.insert(.birthCoordinates) }
        if TimeZone(identifier: profile.currentTimeZoneID) == nil {
            editable.currentTimeZoneID = OracleProfile.defaultChinaTimeZoneID
        }
        self.profile = editable
        birthDateKnown = editable.birthDate != nil && !editable.unknownFields.contains(.birthDate)
        birthDate = Self.initialClockDate(for: editable)
        lastValidBirthZoneID = TimeZone(identifier: editable.birthTimeZoneID) == nil ? "UTC" : editable.birthTimeZoneID
    }

    var birthZone: TimeZone {
        TimeZone(identifier: profile.birthTimeZoneID) ?? TimeZone(identifier: lastValidBirthZoneID) ?? .gmt
    }

    mutating func setAlias(_ value: String) {
        editedFields.insert(.alias)
        profile.alias = value
        let present = !profile.normalizedAlias.isEmpty
        setAvailability(.alias, present: present, cleared: !present)
    }

    mutating func setGender(_ value: String) {
        editedFields.insert(.gender)
        profile.sex = value
        setAvailability(.gender, present: value != "未提供", cleared: value == "未提供")
    }

    mutating func setBirthDate(_ value: Date?) {
        editedFields.insert(.birthDate)
        birthDateChoiceChanged = true
        birthDateKnown = value != nil
        guard let value else { return }
        let calendar = birthCalendar
        let clock = calendar.dateComponents([.hour, .minute, .second], from: birthDate)
        var parts = calendar.dateComponents([.year, .month, .day], from: value)
        parts.hour = clock.hour
        parts.minute = clock.minute
        parts.second = clock.second
        birthDate = calendar.date(from: parts) ?? value
        confirmDefaultBirthZoneIfNeeded()
    }

    mutating func setBirthTime(_ value: Date?) {
        editedFields.insert(.birthTime)
        birthTimeChoiceChanged = true
        profile.birthTimeKnown = value != nil
        guard let value else { return }
        let calendar = birthCalendar
        let time = calendar.dateComponents([.hour, .minute], from: value)
        var parts = calendar.dateComponents([.year, .month, .day], from: birthDate)
        parts.hour = time.hour
        parts.minute = time.minute
        parts.second = 0
        birthDate = calendar.date(from: parts) ?? value
        confirmDefaultBirthZoneIfNeeded()
    }

    mutating func setBirthDistrict(_ district: ChinaDistrict) {
        editedFields.insert(.birthPlace)
        changeBirthZone(to: district.timeZone)
        profile.birthDistrictCode = district.id
        profile.birthPlace = district.fullName
        setAvailability(.birthPlace, present: true)
        setBirthCoordinates(latitude: district.latitude, longitude: district.longitude)
    }

    mutating func setCurrentDistrict(_ district: ChinaDistrict) {
        editedFields.insert(.currentLocation)
        profile.currentDistrictCode = district.id
        profile.currentPlace = district.fullName
        profile.currentLatitude = district.latitude
        profile.currentLongitude = district.longitude
        profile.currentTimeZoneID = district.timeZone
        setAvailability(.currentLocation, present: true)
    }

    mutating func setResolvedPlace(_ place: LocalPlace, purpose: LocationPurpose) {
        var located = profile
        guard place.apply(to: &located, purpose: purpose) else { return }
        switch purpose {
        case .birth:
            changeBirthZone(to: located.birthTimeZoneID)
            editedFields.formUnion([.birthPlace, .birthCoordinates])
        case .current:
            editedFields.insert(.currentLocation)
        }
        profile = located
    }

    mutating func setBirthCoordinates(latitude: Double?, longitude: Double?) {
        editedFields.insert(.birthCoordinates)
        profile.birthLatitude = latitude
        profile.birthLongitude = longitude
        let complete = latitude != nil && longitude != nil
        setAvailability(.birthCoordinates, present: complete, cleared: !complete)
    }

    mutating func clearBirthDistrict() {
        editedFields.formUnion([.birthPlace, .birthCoordinates])
        changeBirthZone(to: OracleProfile.defaultChinaTimeZoneID)
        profile.birthDistrictCode = nil
        profile.birthPlace = ""
        profile.birthLatitude = nil
        profile.birthLongitude = nil
        setAvailability(.birthPlace, present: false, cleared: true)
        setAvailability(.birthCoordinates, present: false, cleared: true)
    }

    mutating func clearCurrentLocation() {
        editedFields.insert(.currentLocation)
        profile.currentDistrictCode = nil
        profile.currentPlace = ""
        profile.currentLatitude = nil
        profile.currentLongitude = nil
        profile.currentTimeZoneID = OracleProfile.defaultChinaTimeZoneID
        setAvailability(.currentLocation, present: false, cleared: true)
    }

    private var birthCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = birthZone
        return calendar
    }

    private mutating func confirmDefaultBirthZoneIfNeeded() {
        if profile.unknownFields.contains(.birthTimeZone) || TimeZone(identifier: profile.birthTimeZoneID) == nil {
            changeBirthZone(to: OracleProfile.defaultChinaTimeZoneID)
        }
    }

    mutating func changeBirthZone(to identifier: String) {
        guard let zone = TimeZone(identifier: identifier) else { return }
        editedFields.insert(.birthTimeZone)
        if identifier != profile.birthTimeZoneID {
            let parts = birthCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: birthDate)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            if let converted = calendar.date(from: parts) { birthDate = converted }
        }
        profile.birthTimeZoneID = identifier
        lastValidBirthZoneID = identifier
        birthZoneEdited = true
        setAvailability(.birthTimeZone, present: true)
    }

    private mutating func setAvailability(_ field: OracleField, present: Bool, cleared: Bool = false) {
        var declared = profile.declaredUnknownFields ?? []
        if present {
            profile.unknownFields.remove(field)
            declared.remove(field)
        } else {
            profile.unknownFields.insert(field)
            if cleared { declared.insert(field) }
        }
        profile.declaredUnknownFields = declared
    }
    static var initialBirthDate: Date {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar.date(from: DateComponents(year: 1995, month: 1, day: 1, hour: 12))!
    }

    private static func initialClockDate(for profile: OracleProfile) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: profile.birthTimeZoneID) ?? TimeZone(secondsFromGMT: 0)!
        var parts = profile.birthDate.map { calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: $0) }
            ?? DateComponents(year: 1995, month: 1, day: 1, hour: 12, minute: 0, second: 0)
        if let text = profile.birthTimeText {
            let clock = text.split(separator: ":").compactMap { Int($0) }
            if (clock.count == 2 || clock.count == 3), (0...23).contains(clock[0]), (0...59).contains(clock[1]),
               clock.count == 2 || (0...59).contains(clock[2]) {
                parts.hour = clock[0]; parts.minute = clock[1]
                if clock.count == 3 { parts.second = clock[2] }
            }
        }
        return calendar.date(from: parts) ?? initialBirthDate
    }

    var draftProfile: OracleProfile {
        var value = profile
        normalizeClock(in: &value)
        var declared = value.declaredUnknownFields ?? []
        if birthDateChoiceChanged {
            if birthDateKnown { declared.remove(.birthDate) } else { declared.insert(.birthDate) }
        }
        if birthTimeChoiceChanged {
            if value.birthTimeKnown { declared.remove(.birthTime) } else { declared.insert(.birthTime) }
        }
        value.declaredUnknownFields = declared.intersection(value.unknownFields)
        return value
    }

    private func normalizeClock(in profile: inout OracleProfile) {
        // An alias edit must not round seconds or reconstruct an ambiguous
        // DST instant. Normalize the birth clock only after an explicit edit.
        if birthDateChoiceChanged || birthTimeChoiceChanged || birthClockEdited || birthZoneEdited {
          if birthDateKnown {
            let zone = TimeZone(identifier: profile.birthTimeZoneID)
                ?? TimeZone(identifier: lastValidBirthZoneID) ?? TimeZone(secondsFromGMT: 0)!
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: birthDate)
            if !profile.birthTimeKnown { components.hour = 12; components.minute = 0; components.second = 0 }
            let instant = calendar.date(from: components) ?? birthDate
            profile.birthDate = instant; profile.unknownFields.remove(.birthDate)
            profile.birthDateText = String(format: "%04d-%02d-%02d", components.year ?? 1995, components.month ?? 1, components.day ?? 1)
          } else {
            profile.birthDate = nil
            if birthDateChoiceChanged { profile.birthDateText = nil }
            profile.unknownFields.insert(.birthDate)
          }
          if profile.birthTimeKnown {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: profile.birthTimeZoneID)
                ?? TimeZone(identifier: lastValidBirthZoneID) ?? TimeZone(secondsFromGMT: 0)!
            let clock = calendar.dateComponents([.hour, .minute, .second], from: birthDate)
            let minuteText = String(format: "%02d:%02d", clock.hour ?? 0, clock.minute ?? 0)
            profile.birthTimeText = (clock.second ?? 0) == 0 ? minuteText : minuteText + String(format: ":%02d", clock.second ?? 0)
            profile.unknownFields.remove(.birthTime)
          } else {
            if birthTimeChoiceChanged { profile.birthTimeText = nil }
            profile.unknownFields.insert(.birthTime)
          }
        }
    }

    func validatedProfile() throws -> OracleProfile {
        var profile = self.profile
        let alias = profile.normalizedAlias
        profile.alias = alias.isEmpty ? nil : alias
        if (birthDateChoiceChanged || birthTimeChoiceChanged || birthClockEdited || birthZoneEdited),
           birthDateKnown, TimeZone(identifier: profile.birthTimeZoneID) == nil {
            throw ProfileFormError(message: L10n.text("出生资料暂无法保存，请重新选择出生地。", "Couldn’t save the birth details. Choose the birthplace again."))
        }
        normalizeClock(in: &profile)
        if profile.sex == "未提供" { profile.unknownFields.insert(.gender) } else { profile.unknownFields.remove(.gender) }
        let currentLocationError = ProfileFormError(message: L10n.text("当前所在地资料有误，请重新定位或清空。", "The current location is invalid. Locate it again or clear it."))
        guard TimeZone(identifier: profile.currentTimeZoneID) != nil else { throw currentLocationError }
        if let latitude = profile.currentLatitude, !(-90...90).contains(latitude) { throw currentLocationError }
        if let longitude = profile.currentLongitude, !(-180...180).contains(longitude) { throw currentLocationError }
        if profile.currentPlace.isEmpty && profile.currentLatitude == nil { profile.unknownFields.insert(.currentLocation) }
        if profile.birthPlace.isEmpty { profile.unknownFields.insert(.birthPlace) }
        if profile.declaredUnknownFields?.contains(.birthCoordinates) != true {
            if let latitude = profile.birthLatitude, !(-90...90).contains(latitude) {
                throw ProfileFormError(message: L10n.text("出生地坐标有误，请重新选择或清空出生地。", "The birthplace coordinates are invalid. Select a place again or clear it."))
            }
            if let longitude = profile.birthLongitude, !(-180...180).contains(longitude) {
                throw ProfileFormError(message: L10n.text("出生地坐标有误，请重新选择或清空出生地。", "The birthplace coordinates are invalid. Select a place again or clear it."))
            }
        }
        if profile.unknownFields.contains(.birthCoordinates) { profile.birthLatitude = nil; profile.birthLongitude = nil }
        if profile.birthLatitude == nil || profile.birthLongitude == nil { profile.unknownFields.insert(.birthCoordinates) }
        else if !(-90...90).contains(profile.birthLatitude!) || !(-180...180).contains(profile.birthLongitude!) {
            throw ProfileFormError(message: L10n.text("出生地坐标有误，请重新选择或清空出生地。", "The birthplace coordinates are invalid. Select a place again or clear it."))
        }
        else { profile.unknownFields.remove(.birthCoordinates) }
        profile.unknownFields.insert(.numbers)
        var declared = profile.declaredUnknownFields ?? []
        if birthDateChoiceChanged {
            if birthDateKnown { declared.remove(.birthDate) } else { declared.insert(.birthDate) }
        }
        if birthTimeChoiceChanged {
            if profile.birthTimeKnown { declared.remove(.birthTime) } else { declared.insert(.birthTime) }
        }
        // Filling a field resolves its old explicit-unknown marker. Merely
        // leaving a default field blank does not create a new declaration.
        profile.declaredUnknownFields = declared.intersection(profile.unknownFields)
        profile.updatedAt = Date()
        return profile
    }
    static let allowedBirthYears = 1900...2100

    static func allowedBirthDates(in timeZone: TimeZone) -> ClosedRange<Date> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let firstDay = calendar.date(from: DateComponents(year: allowedBirthYears.lowerBound, month: 1, day: 1))!
        let nextYear = calendar.date(from: DateComponents(year: allowedBirthYears.upperBound + 1, month: 1, day: 1))!
        return firstDay...nextYear.addingTimeInterval(-1)
    }
}

struct ProfileEditor: View {
    let creating: Bool
    let onSave: (OracleProfile) -> Bool
    @EnvironmentObject private var store: OracleStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ProfileFormDraft
    @State private var error: String?
    @FocusState private var focusedName: UUID?

    init(profile: OracleProfile, creating: Bool, onSave: @escaping (OracleProfile) -> Bool) {
        self.creating = creating; self.onSave = onSave
        _draft = State(initialValue: ProfileFormDraft(profile: profile))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PaperBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        HStack(alignment: .center, spacing: 16) {
                            OracleMark(size: 52)
                            VStack(alignment: .leading, spacing: 7) {
                                Text(L10n.text("写下已知，留白未知。", "Write down what you know.")).font(.system(size: 22, design: .serif)).foregroundStyle(InkTheme.ink)
                                Text(L10n.text("不必勉强记起每一件事。", "You can leave the rest blank.")).font(.system(size: 12, design: .serif)).foregroundStyle(InkTheme.secondary)
                            }
                        }
                        if !creating {
                            if store.selfProfileID == draft.id {
                                Label(L10n.text("本人档案", "Your profile"), systemImage: "person.crop.circle.badge.checkmark")
                                    .font(.system(size: 13)).foregroundStyle(InkTheme.sage)
                            } else {
                                Button { store.setSelfProfile(id: draft.id) } label: {
                                    Label(L10n.text("设为本人", "Set as your profile"), systemImage: "person.crop.circle")
                                        .font(.system(size: 13)).foregroundStyle(InkTheme.cinnabar)
                                }
                                .buttonStyle(.plain).accessibilityIdentifier("setSelfProfile")
                            }
                        }
                        ProfileFieldsView(draft: $draft, focusedName: $focusedName)
                        if let error { Text(error).font(.system(size: 12)).foregroundStyle(InkTheme.cinnabar) }
                        Button(action: confirm) {
                            HStack { Text(L10n.text("保存基础资料", "Save profile")); Image(systemName: "arrow.right") }
                        }.buttonStyle(InkPrimaryButton()).accessibilityIdentifier("confirmIntake")
                    }.frame(maxWidth: 620).padding(24).frame(maxWidth: .infinity)
                }.scrollDismissesKeyboard(.interactively).accessibilityIdentifier("profileEditorScroll")
                    .modifier(ProfileNameKeyboardDismissal(focusedName: $focusedName))
            }
            .navigationTitle(L10n.text("基础资料", "Profile")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L10n.text("稍后填写", "Finish later")) { dismiss() }.font(.system(size: 13)).foregroundStyle(InkTheme.secondary) } }
            .toolbarBackground(InkTheme.paper, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
        }.presentationDragIndicator(.visible)
    }

    private func confirm() {
        do {
            let profile = try draft.validatedProfile()
            if onSave(profile) { dismiss() }
            else { error = store.notice ?? L10n.text("档案暂未保存，请再试一次。", "Couldn’t save this profile. Please try again.") }
        } catch { self.error = error.localizedDescription }
    }
}

private enum ProfileFormSpace: Hashable {
    case form
}

private struct ProfileNameFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct ProfileNameKeyboardDismissal: ViewModifier {
    let focusedName: FocusState<UUID?>.Binding
    @State private var nameFrames: [UUID: CGRect] = [:]

    func body(content: Content) -> some View {
        content
            .coordinateSpace(.named(ProfileFormSpace.form))
            .onPreferenceChange(ProfileNameFrames.self) { nameFrames = $0 }
            .contentShape(Rectangle())
            .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named(ProfileFormSpace.form)).onEnded { tap in
                if focusedName.wrappedValue != nil, !nameFrames.values.contains(where: { $0.contains(tap.location) }) {
                    focusedName.wrappedValue = nil
                }
            })
    }
}

private enum BirthDateCalendar: String {
    case gregorian = "公历"
    case lunar = "农历"

    var selectionPrompt: String {
        switch self {
        case .gregorian: L10n.text("选公历日期", "Choose a Gregorian date")
        case .lunar: L10n.text("选农历日期", "Choose a lunar date")
        }
    }
}

struct ProfileFieldsView: View {
    @Binding var draft: ProfileFormDraft
    let focusedName: FocusState<UUID?>.Binding
    var genderRequired = false
    var showsBirthTimeZone = false
    @EnvironmentObject private var store: OracleStore
    @StateObject private var currentLocation = LocationService()
    @StateObject private var birthLocation = LocationService()
    @State private var picker: ProfilePicker?
    @State private var birthDateCalendar: BirthDateCalendar = .gregorian
    @State private var birthResolution = LocationResolution()
    @State private var currentResolution = LocationResolution()
    @State private var baziPreview: (input: BaziPreviewInput, pillars: String?, guidance: String)?
    @State private var copiedBaziInput: BaziPreviewInput?

    /// Only birth inputs belong to a birth chart. The alias, sex and current-location
    /// edits must not invalidate the displayed Four Pillars.
    private struct BaziPreviewInput: Equatable {
        let profileID: UUID
        let birthDate: Date?
        let birthDateText: String?
        let birthTimeText: String?
        let birthTimeKnown: Bool
        let timeZoneID: String
        let place: String
        let districtCode: String?
        let latitude: Double?
        let longitude: Double?
        let unknownFields: Set<OracleField>
        let declaredUnknownFields: Set<OracleField>
        let languageCode: String

        var hasBirthDate: Bool {
            birthDate != nil && !unknownFields.contains(.birthDate) && !declaredUnknownFields.contains(.birthDate)
        }

        init(profile: OracleProfile) {
            profileID = profile.id
            birthDate = profile.birthDate
            birthDateText = profile.birthDateText
            birthTimeText = profile.birthTimeText
            birthTimeKnown = profile.birthTimeKnown
            timeZoneID = profile.birthTimeZoneID
            place = profile.birthPlace
            districtCode = profile.birthDistrictCode
            latitude = profile.birthLatitude
            longitude = profile.birthLongitude
            let fields: Set<OracleField> = [.birthDate, .birthTime, .birthPlace, .birthTimeZone, .birthCoordinates]
            unknownFields = profile.unknownFields.intersection(fields)
            declaredUnknownFields = (profile.declaredUnknownFields ?? []).intersection(fields)
            languageCode = AppLanguage.current.rawValue
        }
    }

    private var baziPreviewInput: BaziPreviewInput {
        BaziPreviewInput(profile: draft.draftProfile)
    }

    private struct LocationResolution {
        var waitingForGPS = false
        var lookup: Task<Void, Never>?
        var lookupID: UUID?
        var message: String?
    }

    private enum ProfilePicker: String, Identifiable {
        case date, time, birthDistrict, birthTimeZone, currentDistrict
        var id: String { rawValue }
    }

    static func correctionAnchor(profileID: UUID, field: OracleField) -> String {
        let section = switch field {
        case .birthPlace, .birthCoordinates: OracleField.birthPlace
        default: field
        }
        return "profile-field-\(profileID.uuidString)-\(section.rawValue)"
    }

    private var alias: Binding<String> {
        Binding(get: { draft.profile.alias ?? "" }, set: { draft.setAlias($0) })
    }

    var body: some View {
        // The 44-point name and BaZi rows already supply most of the visible vertical inset.
        let verticalInset: CGFloat = 3.5
        PaperCard(topPadding: verticalInset, bottomPadding: verticalInset) {
            VStack(alignment: .leading, spacing: 0) {
                nameRow
                    .id(Self.correctionAnchor(profileID: draft.id, field: .alias))
                Divider()
                genderRow.id(Self.correctionAnchor(profileID: draft.id, field: .gender))
                Divider()
                birthDateRow.id(Self.correctionAnchor(profileID: draft.id, field: .birthDate))
                Divider()
                pickerRow(L10n.text("出生时刻", "Birth time"), value: draft.profile.birthTimeKnown ? clockText(isDate: false) : nil,
                          placeholder: L10n.text("选钟表时间", "Choose a time"), id: "profileBirthTime", clearID: "clearProfileBirthTime",
                          action: { picker = .time }, clear: { draft.setBirthTime(nil) })
                    .id(Self.correctionAnchor(profileID: draft.id, field: .birthTime))
                Divider()
                locationRow(L10n.text("出生地", "Birthplace"), value: displayPlace(code: draft.profile.birthDistrictCode, name: draft.profile.birthPlace) ?? (draft.profile.birthLatitude != nil || draft.profile.birthLongitude != nil ? L10n.text("已记录地点", "Location saved") : nil),
                            id: "profileBirthPlace", gpsID: "useCurrentLocationForBirthPlace", clearID: "clearProfileBirthPlace",
                            purpose: .birth, selection: .birthDistrict)
                    .id(Self.correctionAnchor(profileID: draft.id, field: .birthPlace))
                if showsBirthTimeZone {
                    Divider()
                    birthTimeZoneRow.id(Self.correctionAnchor(profileID: draft.id, field: .birthTimeZone))
                }
                Divider()
                locationRow(L10n.text("当前所在地", "Current location"), value: displayPlace(code: draft.profile.currentDistrictCode, name: draft.profile.currentPlace) ?? (draft.profile.currentLatitude != nil || draft.profile.currentLongitude != nil ? L10n.text("已定位", "Located") : nil),
                            id: "profileCurrentPlace", gpsID: "useCurrentLocation", clearID: "clearProfileCurrentPlace",
                            purpose: .current, selection: .currentDistrict)
                    .id(Self.correctionAnchor(profileID: draft.id, field: .currentLocation))
                Divider()
                baziPreviewRow
            }
        }
        .font(.system(size: 14, design: .serif))
        .foregroundStyle(InkTheme.ink)
        .sheet(item: $picker) { picker in
            switch picker {
            case .birthDistrict:
                PlacePicker(title: L10n.text("选择出生地", "Choose a birthplace"),
                            onSelect: { selectDistrict($0, purpose: .birth) },
                            onSelectPlace: { selectPlace($0, purpose: .birth) })
            case .birthTimeZone:
                LocationTimeZonePicker(title: L10n.text("选择出生地时区", "Choose a birth time zone")) {
                    draft.changeBirthZone(to: $0)
                }
            case .currentDistrict:
                PlacePicker(title: L10n.text("选择当前所在地", "Choose current location"),
                                    onSelect: { selectDistrict($0, purpose: .current) },
                                    onSelectPlace: { selectPlace($0, purpose: .current) })
            case .date, .time:
                BirthClockPicker(isDate: picker == .date, calendar: birthDateCalendar,
                                 value: draft.birthDate, timeZone: draft.birthZone) { value in
                    if picker == .date { draft.setBirthDate(value) }
                    else { draft.setBirthTime(value) }
                }
            }
        }
        .onReceive(currentLocation.$place) { receiveGPS($0, purpose: .current) }
        .onReceive(birthLocation.$place) { receiveGPS($0, purpose: .birth) }
        .onReceive(currentLocation.$message) { receiveGPSError($0, purpose: .current) }
        .onReceive(birthLocation.$message) { receiveGPSError($0, purpose: .birth) }
        .task(id: baziPreviewInput) {
            let profile = draft.draftProfile
            let input = BaziPreviewInput(profile: profile)
            guard input.hasBirthDate else {
                baziPreview = nil
                return
            }
            let calculation = await TrueSolarBaziEngine.shared.calculate(profile: profile)
            guard !Task.isCancelled, baziPreviewInput == input else { return }
            baziPreview = (input, calculation.previewPillars, calculation.previewPlaceholder)
        }
        .task(id: copiedBaziInput) {
            guard let copied = copiedBaziInput else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, copiedBaziInput == copied else { return }
            copiedBaziInput = nil
        }
        .onDisappear {
            cancelLocation(.birth)
            cancelLocation(.current)
        }
    }

    private var baziPreviewRow: some View {
        let input = baziPreviewInput
        // Keep the row and its trailing button in place while updating this chart.
        let shownPreview = input.hasBirthDate && baziPreview?.input.profileID == input.profileID ? baziPreview : nil
        let pillars = shownPreview?.pillars
        let isCurrent = shownPreview?.input == input
        let value = pillars ?? (isCurrent ? shownPreview?.guidance : nil) ?? (input.hasBirthDate
            ? L10n.text("正在计算八字", "Calculating BaZi")
            : L10n.text("请填写出生日期", "Enter a birth date"))
        let copied = copiedBaziInput == input
        return HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(L10n.text("八字", "BaZi"))
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                Text(value)
                    .foregroundStyle(pillars == nil ? InkTheme.secondary : InkTheme.ink)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(3)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(L10n.text("八字", "BaZi"))
            .accessibilityValue(value)
            .accessibilityHint(L10n.text("随出生资料自动更新。时辰留空时，日柱按填写的出生日期计算。", "Updates automatically with birth details. When birth time is blank, the day pillar uses the entered birth date."))
            .accessibilityIdentifier("profileBaziPreview")
            if pillars != nil {
                Button {
                    guard let preview = baziPreview, preview.input == baziPreviewInput, let pillars = preview.pillars else { return }
                    UIPasteboard.general.string = pillars
                    copiedBaziInput = preview.input
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 14))
                        .foregroundStyle(InkTheme.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isCurrent)
                .accessibilityLabel(copied ? L10n.text("已复制八字", "BaZi copied") : L10n.text("复制八字", "Copy BaZi"))
                .accessibilityIdentifier("copyProfileBazi")
            }
        }
        .frame(minHeight: 44)
    }

    private var nameRow: some View {
        let title = OracleField.alias.title
        return HStack(spacing: 10) {
            Text(title).accessibilityHidden(true)
            TextField(draft.profile.anonymousCode, text: alias)
                .multilineTextAlignment(.trailing)
                .textContentType(.nickname)
                .autocorrectionDisabled()
                .focused(focusedName, equals: draft.id)
                .submitLabel(.done)
                .onSubmit { focusedName.wrappedValue = nil }
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: ProfileNameFrames.self,
                                               value: [draft.id: geometry.frame(in: .named(ProfileFormSpace.form))])
                    }.allowsHitTesting(false)
                }
                .accessibilityLabel(title)
                .accessibilityIdentifier("profileAlias")
            if !alias.wrappedValue.isEmpty {
                clearButton(title, id: "clear-profileAlias") { alias.wrappedValue = "" }
            }
        }.frame(minHeight: 44)
    }

    private var genderRow: some View {
        let title = OracleField.gender.title
        let gender: String? = switch draft.profile.sex {
        case "男": L10n.text("男", "Male")
        case "女": L10n.text("女", "Female")
        default: nil
        }
        let placeholder = genderRequired ? L10n.text("请选择", "Choose") : L10n.text("可留空", "Optional")
        return HStack(spacing: 10) {
            Text(title).accessibilityHidden(true)
            Text(genderRequired ? L10n.text("必填", "Required") : L10n.text("可选", "Optional"))
                .font(.system(size: 10))
                .foregroundStyle(genderRequired ? InkTheme.cinnabar : InkTheme.secondary)
                .accessibilityIdentifier("profileGenderRequirement")
            Menu {
                Button(L10n.text("男", "Male")) { draft.setGender("男") }
                Button(L10n.text("女", "Female")) { draft.setGender("女") }
            } label: {
                pickerValue(gender, placeholder: placeholder)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(gender ?? L10n.text("未填写", "Not entered"))
            .accessibilityHint(genderRequired ? L10n.text("紫微斗数排盘需要选择。", "Required for a Zi Wei chart.") : L10n.text("可以留空，八字不会输出大运。", "Optional. BaZi luck cycles will be unavailable."))
            .accessibilityIdentifier("profileGender")
            if gender != nil {
                clearButton(title, id: "clearProfileGender") { draft.setGender("未提供") }
            }
        }
        .frame(minHeight: 44)
    }

    private var birthDateRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                birthDateControls
                Spacer(minLength: 0)
                birthDateValue
            }
            VStack(alignment: .leading, spacing: 0) {
                birthDateControls
                HStack {
                    Spacer(minLength: 0)
                    birthDateValue
                }
            }
        }
    }

    private var birthDateControls: some View {
        HStack(spacing: 8) {
            Button(L10n.text("出生日期", "Birth date")) { picker = .date }
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .fixedSize()
                .accessibilityHidden(true)
            Picker(L10n.text("出生日期历法", "Birth date calendar"), selection: $birthDateCalendar) {
                Text(L10n.text("公历", "Gregorian")).tag(BirthDateCalendar.gregorian)
                Text(L10n.text("农历", "Lunar")).tag(BirthDateCalendar.lunar)
            }
            .pickerStyle(.segmented)
            .frame(width: AppLanguage.current.isEnglish ? 150 : 92)
            .accessibilityIdentifier("profileBirthCalendar")
        }
    }

    private var birthDateValue: some View {
        let value: String? = if !draft.birthDateKnown { nil }
        else if birthDateCalendar == .lunar {
            BirthLunarDate(date: draft.birthDate, timeZone: draft.birthZone)?.label ?? L10n.text("超出农历换算范围", "Outside the supported lunar calendar range")
        } else { clockText(isDate: true) }
        return HStack(spacing: 0) {
            Button { picker = .date } label: {
                pickerValue(value, placeholder: birthDateCalendar.selectionPrompt)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("出生日期", "Birth date"))
            .accessibilityValue(value ?? L10n.text("未填写", "Not entered"))
            .accessibilityIdentifier("profileBirthDate")
            if value != nil { clearButton(L10n.text("出生日期", "Birth date"), id: "clearProfileBirthDate") { draft.setBirthDate(nil) } }
        }
    }

    private var birthTimeZoneRow: some View {
        let title = L10n.text("出生地时区", "Birth time zone")
        let value = draft.profile.unknownFields.contains(.birthTimeZone) ? nil : draft.profile.birthTimeZoneID
        return Button { picker = .birthTimeZone } label: {
            HStack(spacing: 8) {
                Text(title).foregroundStyle(InkTheme.ink)
                Spacer(minLength: 6)
                pickerValue(value, placeholder: L10n.text("选时区", "Choose a time zone"))
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title)
        .accessibilityValue(value ?? L10n.text("未填写", "Not entered"))
        .accessibilityIdentifier("profileBirthTimeZone")
    }

    private func pickerRow(_ title: String, value: String?, placeholder: String, id: String, clearID: String,
                           action: @escaping () -> Void, clear: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button(action: action) {
                HStack(spacing: 8) {
                    Text(title).foregroundStyle(InkTheme.ink)
                    Spacer(minLength: 6)
                    pickerValue(value, placeholder: placeholder)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(value ?? L10n.text("未填写", "Not entered"))
            .accessibilityIdentifier(id)
            if value != nil { clearButton(title, id: clearID, action: clear) }
        }
    }

    private func locationRow(_ title: String, value: String?, id: String, gpsID: String, clearID: String,
                             purpose: LocationPurpose, selection: ProfilePicker) -> some View {
        let state = resolution(for: purpose).wrappedValue
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(title)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityHidden(true)
                Button { requestGPS(purpose) } label: {
                    Group {
                        if state.waitingForGPS { ProgressView().controlSize(.small) }
                        else { Image(systemName: "location").foregroundStyle(InkTheme.cinnabar) }
                    }
                    .frame(width: 44, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(state.waitingForGPS)
                .accessibilityLabel(L10n.text("用当前位置填写", "Use current location for ") + title)
                .accessibilityIdentifier(gpsID)
                Button { picker = selection } label: {
                    pickerValue(value, placeholder: L10n.text("省/市/区", "Province, city, or district"))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(value ?? L10n.text("未填写", "Not entered"))
                .accessibilityIdentifier(id)
                if value != nil { clearButton(title, id: clearID) { clearLocation(purpose) } }
            }
            if state.lookupID != nil {
                Label(L10n.text("正在补充地区坐标", "Looking up coordinates"), systemImage: "mappin")
                    .font(.system(size: 11)).foregroundStyle(InkTheme.secondary).padding(.bottom, 8)
            } else if let message = state.message {
                Text(message).font(.system(size: 11)).foregroundStyle(InkTheme.secondary)
                    .padding(.bottom, 8).accessibilityIdentifier(id + "Message")
            }
        }
    }

    private func pickerValue(_ value: String?, placeholder: String) -> some View {
        HStack(spacing: 8) {
            Text(value ?? placeholder)
                .foregroundStyle(InkTheme.secondary)
                .multilineTextAlignment(.trailing)
            if value == nil {
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(InkTheme.cinnabar)
            }
        }
    }

    private func clearButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(InkTheme.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("清空", "Clear ") + title)
        .accessibilityIdentifier(id)
    }

    private func clockText(isDate: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.current.locale
        formatter.timeZone = draft.birthZone
        if AppLanguage.current.isEnglish {
            if isDate { formatter.dateStyle = .medium }
            else { formatter.timeStyle = .short }
        } else {
            formatter.dateFormat = isDate ? "yyyy-MM-dd" : "HH:mm"
        }
        return formatter.string(from: draft.birthDate)
    }

    private func displayPlace(code: String?, name: String) -> String? {
        guard !name.isEmpty else { return nil }
        return ChinaDistrictCatalog.shared.displayName(for: code, canonical: name)
    }

    private func selectDistrict(_ district: ChinaDistrict, purpose: LocationPurpose) {
        cancelLocation(purpose)
        switch purpose {
        case .birth: draft.setBirthDistrict(district)
        case .current: draft.setCurrentDistrict(district)
        }
        guard district.localPlace == nil else { return }
        let lookupID = UUID()
        let client = store.hasCredential ? store.client : nil
        let state = resolution(for: purpose)
        state.wrappedValue.lookupID = lookupID
        state.wrappedValue.lookup = Task { @MainActor in
            do {
                let parentTask = store.quotaTaskID
                let quotaID = parentTask ?? UUID()
                let place = try await AIQuotaTaskScope.$stage.withValue(AIQuotaStage(taskID: quotaID, stageID: "geocoding:" + district.id)) {
                    try await LocationService.resolveChinaDistrict(district, using: client)
                }
                if parentTask == nil { await AIQuotaTaskService.shared.end(quotaID, status: "completed") }
                guard !Task.isCancelled, state.wrappedValue.lookupID == lookupID else { return }
                switch purpose {
                case .birth: draft.setBirthCoordinates(latitude: place.latitude, longitude: place.longitude)
                case .current:
                    draft.profile.currentLatitude = place.latitude
                    draft.profile.currentLongitude = place.longitude
                }
            } catch {
                guard !Task.isCancelled, state.wrappedValue.lookupID == lookupID else { return }
                state.wrappedValue.message = L10n.text("地区已选定，坐标暂未取得。", "Place selected. Coordinates are currently unavailable.")
            }
            state.wrappedValue.lookupID = nil
            state.wrappedValue.lookup = nil
        }
    }

    private func selectPlace(_ place: LocalPlace, purpose: LocationPurpose) {
        cancelLocation(purpose)
        draft.setResolvedPlace(place, purpose: purpose)
    }

    private func requestGPS(_ purpose: LocationPurpose) {
        cancelLocation(purpose)
        resolution(for: purpose).wrappedValue.waitingForGPS = true
        locationService(for: purpose).request()
    }

    private func receiveGPS(_ place: LocalPlace?, purpose: LocationPurpose) {
        let state = resolution(for: purpose)
        guard state.wrappedValue.waitingForGPS, let place else { return }
        state.wrappedValue.waitingForGPS = false
        draft.setResolvedPlace(place, purpose: purpose)
    }

    private func receiveGPSError(_ message: String?, purpose: LocationPurpose) {
        let state = resolution(for: purpose)
        guard state.wrappedValue.waitingForGPS, let message else { return }
        state.wrappedValue.waitingForGPS = false
        state.wrappedValue.message = message
    }

    private func clearLocation(_ purpose: LocationPurpose) {
        cancelLocation(purpose)
        switch purpose {
        case .birth: draft.clearBirthDistrict()
        case .current: draft.clearCurrentLocation()
        }
    }

    private func cancelLocation(_ purpose: LocationPurpose) {
        let state = resolution(for: purpose)
        state.wrappedValue.lookup?.cancel()
        state.wrappedValue = LocationResolution()
        locationService(for: purpose).cancel()
    }

    private func resolution(for purpose: LocationPurpose) -> Binding<LocationResolution> {
        switch purpose {
        case .birth: $birthResolution
        case .current: $currentResolution
        }
    }

    private func locationService(for purpose: LocationPurpose) -> LocationService {
        switch purpose {
        case .birth: birthLocation
        case .current: currentLocation
        }
    }
}

private struct BirthClockPicker: View {
    let isDate: Bool
    let timeZone: TimeZone
    let onSelect: (Date) -> Void
    private let allowed: ClosedRange<Date>
    @Environment(\.dismiss) private var dismiss
    @State private var value: Date
    @State private var lunarDate: BirthLunarDate?

    init(isDate: Bool, calendar: BirthDateCalendar, value: Date, timeZone: TimeZone, onSelect: @escaping (Date) -> Void) {
        self.isDate = isDate
        self.timeZone = timeZone
        self.onSelect = onSelect
        allowed = ProfileFormDraft.allowedBirthDates(in: timeZone)
        let initialValue = isDate ? min(max(value, allowed.lowerBound), allowed.upperBound) : value
        _value = State(initialValue: initialValue)
        _lunarDate = State(initialValue: isDate && calendar == .lunar ? BirthLunarDate(date: initialValue, timeZone: timeZone) : nil)
    }

    var body: some View {
        let selected = lunarDate == nil ? value : lunarDate?.solarDate(in: timeZone)
        NavigationStack {
            VStack {
                if let selection = Binding($lunarDate) {
                    BirthLunarWheel(selection: selection)
                } else if isDate {
                    DatePicker(L10n.text("公历日期", "Gregorian date"), selection: $value, in: allowed, displayedComponents: .date)
                } else {
                    DatePicker(L10n.text("钟表时间", "Local time"), selection: $value, displayedComponents: .hourAndMinute)
                }
                if selected == nil {
                    Text(L10n.text("所选日期在出生地时区中不存在。", "That date does not exist in the birthplace’s time zone."))
                        .font(.footnote)
                        .foregroundStyle(InkTheme.cinnabar)
                }
            }
            .labelsHidden()
            .datePickerStyle(.wheel)
            .environment(\.calendar, Calendar(identifier: .gregorian))
            .environment(\.timeZone, timeZone)
            .accessibilityIdentifier("birthClockPicker")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(InkTheme.paper)
            .navigationTitle(isDate ? L10n.text("选择出生日期", "Choose a birth date") : L10n.text("选择出生时刻", "Choose a birth time"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("取消", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("确定", "Confirm")) {
                        guard let selected else { return }
                        onSelect(selected)
                        dismiss()
                    }
                    .disabled(selected == nil)
                    .accessibilityIdentifier("confirmBirthClock")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(InkTheme.cinnabar)
    }
}

struct BirthLunarDate {
    private(set) var year: Int
    private(set) var month: Int
    var day: Int

    private static let firstSolar = Solar(year: ProfileFormDraft.allowedBirthYears.lowerBound, month: 1, day: 1, hour: 12)
    private static let lastSolar = Solar(year: ProfileFormDraft.allowedBirthYears.upperBound, month: 12, day: 31, hour: 12)
    static let years = firstSolar.lunar.year...lastSolar.lunar.year

    init?(date: Date, timeZone: TimeZone) {
        guard let solar = NativeCalendar.solar(date, timeZoneID: timeZone.identifier) else { return nil }
        let lunar = solar.lunar
        year = lunar.year; month = lunar.month; day = lunar.day
    }

    var label: String {
        L10n.text("\(year)年\(Self.monthLabel(month))\(LunarUtil.DAY[day])", "Lunar \(year) · \(Self.monthLabel(month)) · Day \(day)")
    }

    var months: [LunarMonth] {
        LunarYear.fromYear(lunarYear: year).monthsInYear.filter { Self.days(in: $0) != nil }
    }

    static func monthLabel(_ month: Int) -> String {
        L10n.text(
            (month < 0 ? "闰" : "") + LunarUtil.MONTH[abs(month)] + "月",
            "\(month < 0 ? "Leap month" : "Month") \(abs(month))"
        )
    }

    static func days(in month: LunarMonth) -> ClosedRange<Int>? {
        let first = max(1, Int(ceil(firstSolar.julianDay - month.firstJulianDay)) + 1)
        let last = min(month.dayCount, Int(floor(lastSolar.julianDay - month.firstJulianDay)) + 1)
        return first <= last ? first...last : nil
    }

    mutating func selectYear(_ year: Int) {
        self.year = year
        let months = self.months
        if let newMonth = months.first(where: { $0.month == month })
            ?? months.first(where: { $0.month == abs(month) })
            ?? months.first {
            selectMonth(newMonth)
        }
    }

    mutating func selectMonth(_ month: LunarMonth) {
        guard let days = Self.days(in: month) else { return }
        self.month = month.month
        day = min(max(day, days.lowerBound), days.upperBound)
    }

    func solarDate(in timeZone: TimeZone) -> Date? {
        guard let month = months.first(where: { $0.month == self.month }),
              Self.days(in: month)?.contains(day) == true else { return nil }
        let solar = Solar.fromJulianDay(julianDay: month.firstJulianDay + Double(day - 1))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let civilDate = DateComponents(year: solar.year, month: solar.month, day: solar.day)
        var noon = civilDate
        noon.hour = 12
        guard let date = calendar.date(from: noon),
              calendar.dateComponents([.year, .month, .day], from: date) == civilDate else { return nil }
        return date
    }
}

private struct BirthLunarWheel: View {
    @Binding var selection: BirthLunarDate

    var body: some View {
        let months = selection.months
        HStack(spacing: 0) {
            Picker(L10n.text("农历年", "Lunar year"), selection: Binding(get: { selection.year }, set: { selection.selectYear($0) })) {
                ForEach(BirthLunarDate.years, id: \.self) { year in
                    Text(L10n.text("\(year)年", String(year))).tag(year)
                }
            }
            .frame(maxWidth: .infinity)
            .clipped()
            Picker(L10n.text("农历月", "Lunar month"), selection: Binding(get: { selection.month }, set: { month in
                if let selected = months.first(where: { $0.month == month }) { selection.selectMonth(selected) }
            })) {
                ForEach(months, id: \.month) { Text(BirthLunarDate.monthLabel($0.month)).tag($0.month) }
            }
            .frame(maxWidth: .infinity)
            .clipped()
            if let month = months.first(where: { $0.month == selection.month }),
               let days = BirthLunarDate.days(in: month) {
                Picker(L10n.text("农历日", "Lunar day"), selection: $selection.day) {
                    ForEach(days, id: \.self) { Text(L10n.text(LunarUtil.DAY[$0], String($0))).tag($0) }
                }
                .frame(maxWidth: .infinity)
                .clipped()
            }
        }
        .pickerStyle(.wheel)
        .labelsHidden()
    }
}
