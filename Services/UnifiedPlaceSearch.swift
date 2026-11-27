import CoreLocation
import Foundation
import MapKit

enum UnifiedPlaceSearch {
    struct Results: Sendable {
        let districts: [ChinaDistrict]
        let cities: [WorldCity]
        let catalogUnavailable: Bool
    }

    static func search(_ query: String) async -> Results {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !Task.isCancelled else {
            return Results(districts: [], cities: [], catalogUnavailable: false)
        }
        async let districts = ChinaDistrictCatalog.shared.searchDistricts(query)
        let cities = try? await WorldCityCatalog.shared.search(query)
        return await Results(districts: districts, cities: cities ?? [], catalogUnavailable: cities == nil)
    }
}

actor ChinaDistrictSearchIndex {
    private struct Entry {
        let district: ChinaDistrict
        let path: [[String]]

        func rank(for key: String, terms: [String]) -> Int? {
            guard let names = path.last else { return nil }
            if names.contains(key) { return 0 }

            let ancestors = path.dropLast()
            if names.contains(where: { name in
                if key.hasSuffix(name), Self.matchesAncestors(key.dropLast(name.count), in: ancestors.map { $0 }) {
                    return true
                }
                return key.hasPrefix(name)
                    && Self.matchesAncestors(key.dropFirst(name.count), in: Array(ancestors.reversed()))
            }) { return 1 }

            if terms.count > 1,
               terms.contains(where: { term in names.contains(where: { $0.hasPrefix(term) }) }),
               terms.allSatisfy({ term in path.contains { $0.contains(where: { $0.hasPrefix(term) }) } }) {
                return 2
            }
            if names.contains(where: { $0.hasPrefix(key) }) { return 3 }
            if names.contains(where: { $0.contains(key) }) { return 4 }
            return nil
        }

        private static func matchesAncestors(_ query: Substring, in path: [[String]]) -> Bool {
            var candidates: Set<Substring> = [query]
            for labels in path {
                var remaining = candidates
                for candidate in candidates {
                    for label in labels where candidate.hasPrefix(label) {
                        remaining.insert(candidate.dropFirst(label.count))
                    }
                }
                candidates = remaining
            }
            return candidates.contains("")
        }
    }

    private let districts: [String: ChinaDistrict]
    private var nativeEntries: [Entry]?
    private var multilingualEntries: [Entry]?

    init(districts: [String: ChinaDistrict]) { self.districts = districts }

    func search(_ value: String) -> [ChinaDistrict] {
        let query = String(value.prefix(160))
        let key = Self.key(query)
        guard !key.isEmpty else { return [] }
        let terms = query.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(
            CharacterSet(charactersIn: ",，、")
        )).map(Self.key).filter { !$0.isEmpty }
        let includeLatin = key.utf8.contains { (97...122).contains($0) }
        guard let entries = entries(includeLatin: includeLatin) else { return [] }
        return entries.compactMap { entry -> (Int, ChinaDistrict)? in
            entry.rank(for: key, terms: terms).map { ($0, entry.district) }
        }.sorted { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            if lhs.1.components.count != rhs.1.components.count { return lhs.1.components.count < rhs.1.components.count }
            return lhs.1.id < rhs.1.id
        }.prefix(50).map { $0.1 }
    }

    private func entries(includeLatin: Bool) -> [Entry]? {
        if includeLatin, let multilingualEntries { return multilingualEntries }
        if !includeLatin, let nativeEntries { return nativeEntries }
        var entries = [Entry]()
        var cachedLabels = [String: [String]]()
        let country = includeLatin ? ["中国", "china", "cn"] : ["中国"]
        for district in districts.values where district.latitude != nil && district.longitude != nil {
            guard !Task.isCancelled else { return nil }
            let labels = district.components.map { component -> [String] in
                if let existing = cachedLabels[component] { return existing }
                let aliases = Self.labels(component, includeLatin: includeLatin)
                cachedLabels[component] = aliases
                return aliases
            }
            entries.append(Entry(district: district, path: [country] + labels))
        }
        if includeLatin { multilingualEntries = entries }
        else { nativeEntries = entries }
        return entries
    }

    private static func labels(_ value: String, includeLatin: Bool) -> [String] {
        let native = key(value)
        let suffixes = ["特别行政区", "自治区", "自治州", "自治县", "自治旗", "新区", "地区", "省", "市", "区", "县", "盟", "旗"]
        let suffix = suffixes.first { native.count > $0.count && native.hasSuffix($0) }
        let stem = suffix.map { String(native.dropLast($0.count)) } ?? native
        guard includeLatin else { return native == stem ? [native] : [native, stem] }
        let english = ChinaPlaceNames.english(value)
        let englishSuffixes = [" Autonomous Region", " Autonomous Prefecture", " Autonomous County",
                               " District", " County", " Prefecture", " League", " Banner", " SAR"]
        let englishSuffix = englishSuffixes.first { english.hasSuffix($0) }
        let shortEnglish = englishSuffix.map { String(english.dropLast($0.count)) } ?? english
        let knownAliases = ["成都市": "Chengdu", "浦东新区": "Pudong New Area"]
        let latin = [english, shortEnglish, native.applyingTransform(.mandarinToLatin, reverse: false),
                     stem.applyingTransform(.mandarinToLatin, reverse: false), knownAliases[native]]
            .compactMap { $0 }.map(key)
        return Set([native, stem] + latin).filter { !$0.isEmpty }.sorted()
    }

    private static func key(_ value: String) -> String {
        let simplified = value.utf8.allSatisfy({ $0 < 128 })
            ? value
            : value.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? value
        let folded = simplified.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                        locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}

/// Exact address and landmark lookup is a separate, user-initiated action.
@MainActor
enum OnlinePlaceSearch {
    private enum Failure: LocalizedError {
        case unavailable, missingTimeZone

        var errorDescription: String? {
            switch self {
            case .unavailable:
                L10n.text("暂时无法通过 Apple 地图搜索。请重试或从地区列表选择。",
                          "Apple Maps search is unavailable. Try again or choose a place from the list.")
            case .missingTimeZone:
                L10n.text("没有找到带有效坐标和时区的地点。请换个名称或搜索附近城市。",
                          "No place with verified coordinates and a time zone was found. Try another name or search for a nearby city.")
            }
        }
    }

    static func search(_ value: String) async throws -> [LocalPlace] {
        let query = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(250))
        guard !query.isEmpty else { return [] }
        try Task.checkCancellation()
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = [.address, .pointOfInterest]
        let search = MKLocalSearch(request: request)
        let response: MKLocalSearch.Response
        do {
            response = try await withTaskCancellationHandler {
                try await search.start()
            } onCancel: {
                Task { @MainActor in search.cancel() }
            }
        } catch {
            try Task.checkCancellation()
            if (error as? MKError)?.code == .placemarkNotFound { return [] }
            throw Failure.unavailable
        }

        var places = [LocalPlace]()
        var seen = Set<String>()
        // A bounded reverse lookup recovers missing zones for top hits
        // without geocoding every candidate in a broad search.
        var reverseLookups = 0
        for item in response.mapItems.prefix(12) {
            try Task.checkCancellation()
            let details = placeDetails(item)
            guard let coordinate = details.coordinate, CLLocationCoordinate2DIsValid(coordinate),
                  let name = details.name else { continue }
            var timeZone = namedTimeZone(item.timeZone?.identifier)
            if timeZone == nil, reverseLookups < 3 {
                reverseLookups += 1
                timeZone = try? await Self.timeZone(at: coordinate)
                try Task.checkCancellation()
            }
            guard let timeZone else { continue }
            let place = LocalPlace(name: name, latitude: coordinate.latitude,
                                   longitude: coordinate.longitude, timeZone: timeZone)
            if seen.insert(place.id).inserted { places.append(place) }
        }
        guard !places.isEmpty || response.mapItems.isEmpty else { throw Failure.missingTimeZone }
        return places
    }

    private static func placeDetails(_ item: MKMapItem) -> (name: String?, coordinate: CLLocationCoordinate2D?) {
        if #available(iOS 26.0, *) {
            let address = item.addressRepresentations?.fullAddress(includingRegion: true, singleLine: true)
                ?? item.address?.fullAddress
            return (displayName(item.name, address: address), item.location.coordinate)
        }
        return legacyPlaceDetails(item)
    }

    @available(iOS, introduced: 17.0, deprecated: 26.0, message: "Older iOS search result fallback")
    private static func legacyPlaceDetails(_ item: MKMapItem) -> (name: String?, coordinate: CLLocationCoordinate2D?) {
        (displayName(item.name, address: item.placemark.title), item.placemark.location?.coordinate)
    }

    private static func displayName(_ name: String?, address: String?) -> String? {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let address = address?.split(whereSeparator: \.isNewline).joined(separator: ", ")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if address.isEmpty { return name.isEmpty ? nil : name }
        if name.isEmpty || address.localizedCaseInsensitiveContains(name) { return address }
        return name + ", " + address
    }

    private static func timeZone(at coordinate: CLLocationCoordinate2D) async throws -> String? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        if #available(iOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
            let candidates = try await withTaskCancellationHandler {
                try await request.mapItems
            } onCancel: {
                Task { @MainActor in request.cancel() }
            }
            return candidates.lazy.compactMap { namedTimeZone($0.timeZone?.identifier) }.first
        }
        return try await legacyTimeZone(at: location)
    }

    @available(iOS, introduced: 17.0, deprecated: 26.0, message: "Older iOS reverse lookup fallback")
    private static func legacyTimeZone(at location: CLLocation) async throws -> String? {
        let geocoder = CLGeocoder()
        let candidates = try await withTaskCancellationHandler {
            try await geocoder.reverseGeocodeLocation(location)
        } onCancel: {
            Task { @MainActor in geocoder.cancelGeocode() }
        }
        return candidates.lazy.compactMap { namedTimeZone($0.timeZone?.identifier) }.first
    }

    private static func namedTimeZone(_ identifier: String?) -> String? {
        guard let identifier,
              identifier.contains("/") || identifier == "GMT" || identifier == "UTC" else { return nil }
        return TimeZone(identifier: identifier)?.identifier
    }
}
