import SwiftUI

struct ChinaDistrictPicker: View {
    let title: String
    let onSelect: (ChinaDistrict) -> Void
    let onSelectPlace: (LocalPlace) -> Void
    @Environment(\.dismiss) private var dismiss
    private let catalog = ChinaDistrictCatalog.shared

    var body: some View {
        NavigationStack {
            districtList(catalog.provinces, parent: nil)
                .navigationDestination(for: ChinaDistrict.self) { district in
                    districtList(catalog.children(of: district), parent: district)
                }
                .navigationDestination(for: WorldPlaceDestination.self) { destination in
                    switch destination {
                    case .world:
                        WorldCityPicker(country: nil, onSelect: select)
                    case let .country(country):
                        WorldCityPicker(country: country, onSelect: select)
                    case .coordinates:
                        ManualCoordinatePicker(onSelect: select)
                    }
                }
        }
        .tint(InkTheme.cinnabar)
    }

    private func districtList(_ districts: [ChinaDistrict], parent: ChinaDistrict?) -> some View {
        List {
            if parent == nil {
                NavigationLink(value: WorldPlaceDestination.world) {
                    Label(L10n.text("全球城市", "World cities"), systemImage: "globe")
                }
                .accessibilityIdentifier("openWorldCityPicker")
            }
            if let parent, let selectionTitle = parent.wholeAreaSelectionTitle {
                Button(selectionTitle) { select(parent) }
                    .foregroundStyle(InkTheme.ink)
                    .accessibilityIdentifier("chinaWholeCity-\(parent.id)")
            }
            if districts.isEmpty, parent == nil {
                Text(L10n.text("暂时无法读取地区列表。", "The list of regions couldn’t be loaded."))
                    .foregroundStyle(InkTheme.secondary)
            }
            ForEach(districts) { district in
                if catalog.children(of: district).isEmpty {
                    Button(district.displayName) { select(district) }
                        .foregroundStyle(InkTheme.ink)
                        .accessibilityIdentifier("chinaDistrict-\(district.id)")
                } else {
                    NavigationLink(value: district) { Text(district.displayName) }
                        .accessibilityIdentifier("chinaDistrict-\(district.id)")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(InkTheme.paper)
        .navigationTitle(parent?.displayName ?? title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L10n.text("取消", "Cancel")) { dismiss() }.accessibilityIdentifier("cancelChinaDistrictPicker")
            }
        }
        .accessibilityIdentifier("chinaDistrictPicker")
    }

    private func select(_ place: LocalPlace) {
        onSelectPlace(place)
        dismiss()
    }

    private func select(_ district: ChinaDistrict) {
        onSelect(district)
        dismiss()
    }
}

private enum WorldPlaceDestination: Hashable {
    case world
    case country(WorldCountry)
    case coordinates
}

private struct WorldCityPicker: View {
    let country: WorldCountry?
    let onSelect: (LocalPlace) -> Void

    private enum Results {
        case countries([WorldCountry])
        case cities([WorldCity])
        case unavailable
    }

    @State private var search = ""
    @State private var results: Results?
    @State private var completedQuery: String?

    private static let countryBrowseLimit = 150
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            Section {
                NavigationLink(value: WorldPlaceDestination.coordinates) {
                    Label(L10n.text("手动输入经纬度", "Enter coordinates"), systemImage: "location.circle")
                }
                .accessibilityIdentifier("openManualCoordinatePicker")
            }
            searchResults
        }
        .scrollContentBackground(.hidden)
        .background(InkTheme.paper)
        .navigationTitle(country.map { regionName($0.code, fallback: $0.name) } ?? L10n.text("全球城市", "World cities"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: L10n.text("搜索城市，例如东京或 Tokyo", "Search cities, e.g. Tokyo"))
        .task(id: query) { await load(query) }
        .accessibilityIdentifier("worldCityPicker")
    }

    @ViewBuilder private var searchResults: some View {
        if completedQuery != query {
            ProgressView().frame(maxWidth: .infinity)
        } else {
            switch results {
            case let .countries(countries):
                Section(L10n.text("国家或地区", "Country or region")) {
                    ForEach(countries) { country in
                        NavigationLink(regionName(country.code, fallback: country.name),
                                       value: WorldPlaceDestination.country(country))
                            .accessibilityIdentifier("worldCityCountry-\(country.code)")
                    }
                }
            case let .cities(cities):
                if cities.isEmpty {
                    Text(L10n.text("没有找到该城市。可以换个名称搜索，或手动输入坐标。", "No cities found. Try another spelling or enter coordinates."))
                        .foregroundStyle(InkTheme.secondary)
                } else {
                    Section {
                        ForEach(cities) { city in cityRow(city) }
                    } footer: {
                        if query.isEmpty && cities.count == Self.countryBrowseLimit {
                            Text(L10n.text("可搜索此国家或地区的其他城市。", "Search for other cities in this country or region."))
                        }
                    }
                }
            case .unavailable:
                Text(L10n.text("城市目录暂时无法读取。", "The city directory couldn’t be loaded."))
                    .foregroundStyle(InkTheme.secondary)
            case nil:
                EmptyView()
            }
        }
    }

    private func cityRow(_ city: WorldCity) -> some View {
        let title = L10n.text(city.localizedName ?? city.name, city.name)
        let region = regionName(city.countryCode, fallback: country?.name ?? city.countryCode)
        let subtitle = [city.adminArea, region].filter { !$0.isEmpty }.joined(separator: ", ")
        return Button {
            let name = [city.name, city.adminArea, Locale(identifier: "en").localizedString(forRegionCode: city.countryCode)
                        ?? country?.name ?? city.countryCode]
                .filter { !$0.isEmpty }.joined(separator: ", ")
            onSelect(LocalPlace(name: name, latitude: city.latitude, longitude: city.longitude,
                                timeZone: city.timeZoneID, catalogID: "geonames:\(city.id)"))
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).foregroundStyle(InkTheme.ink)
                Text(subtitle).font(.caption).foregroundStyle(InkTheme.secondary)
                Text("\(String(format: "%.4f", city.latitude))°, \(String(format: "%.4f", city.longitude))° · \(city.timeZoneID)")
                    .font(.caption2).foregroundStyle(InkTheme.secondary)
            }
        }
        .accessibilityIdentifier("worldCity-\(city.id)")
    }

    private func regionName(_ code: String, fallback: String) -> String {
        AppLanguage.current.locale.localizedString(forRegionCode: code) ?? fallback
    }

    private func load(_ requestedQuery: String) async {
        do {
            let response: Results
            let catalog = WorldCityCatalog.shared
            if !requestedQuery.isEmpty {
                try await Task.sleep(for: .milliseconds(160))
                response = .cities(try await catalog.search(requestedQuery, countryCode: country?.code))
            } else if let country {
                response = .cities(try await catalog.cities(countryCode: country.code, limit: Self.countryBrowseLimit))
            } else {
                let countries = try await catalog.countries()
                response = .countries(countries.sorted {
                    regionName($0.code, fallback: $0.name)
                        .localizedStandardCompare(regionName($1.code, fallback: $1.name)) == .orderedAscending
                })
            }
            guard !Task.isCancelled else { return }
            results = response
            completedQuery = requestedQuery
        } catch {
            guard !Task.isCancelled else { return }
            results = .unavailable
            completedQuery = requestedQuery
        }
    }
}

private struct ManualCoordinatePicker: View {
    let onSelect: (LocalPlace) -> Void

    @State private var name = ""
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var zone: String?
    @State private var choosingTimeZone = false

    private var place: LocalPlace? {
        guard let lat = coordinate(latitude), (-90...90).contains(lat),
              let lon = coordinate(longitude), (-180...180).contains(lon),
              let zone, TimeZone(identifier: zone) != nil else { return nil }
        let enteredName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = enteredName.isEmpty ? "\(String(format: "%.4f", lat))°, \(String(format: "%.4f", lon))°" : enteredName
        return LocalPlace(name: label, latitude: lat, longitude: lon, timeZone: zone)
    }

    var body: some View {
        Form {
            Section {
                TextField(L10n.text("地点名称（可留空）", "Place name (optional)"), text: $name)
                TextField(L10n.text("纬度（−90 至 90）", "Latitude (−90 to 90)"), text: $latitude)
                    .keyboardType(.numbersAndPunctuation).accessibilityIdentifier("manualLatitude")
                TextField(L10n.text("经度（−180 至 180）", "Longitude (−180 to 180)"), text: $longitude)
                    .keyboardType(.numbersAndPunctuation).accessibilityIdentifier("manualLongitude")
            } footer: {
                Text(L10n.text("南纬和西经填负数。", "Use negative values for south and west."))
            }
            Section {
                Button {
                    choosingTimeZone = true
                } label: {
                    LabeledContent(L10n.text("地点时区", "Local time zone"), value: zone ?? L10n.text("请选择", "Choose"))
                }
                .accessibilityIdentifier("manualCoordinateTimeZone")
            }
        }
        .scrollContentBackground(.hidden)
        .background(InkTheme.paper)
        .navigationTitle(L10n.text("手动输入经纬度", "Enter coordinates"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.text("使用此地点", "Use this location")) {
                    if let place { onSelect(place) }
                }
                .disabled(place == nil)
                .accessibilityIdentifier("confirmManualCoordinates")
            }
        }
        .sheet(isPresented: $choosingTimeZone) {
            LocationTimeZonePicker(title: L10n.text("选择地点时区", "Choose a local time zone")) { zone = $0 }
        }
        .accessibilityIdentifier("manualCoordinatePicker")
    }

    private func coordinate(_ value: String) -> Double? {
        let decimal = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "−", with: "-")
        return Double(decimal).flatMap { $0.isFinite ? $0 : nil }
    }
}

struct LocationTimeZonePicker: View {
    let title: String
    let onSelect: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private static let identifiers = ["UTC"] + TimeZone.knownTimeZoneIdentifiers.filter { $0 != "UTC" }

    var body: some View {
        NavigationStack {
            List(Self.identifiers.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { identifier in
                Button(identifier) { onSelect(identifier); dismiss() }
                    .foregroundStyle(InkTheme.ink)
            }
            .searchable(text: $search, prompt: L10n.text("搜索时区名称", "Search time zones"))
            .scrollContentBackground(.hidden).background(InkTheme.paper)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("取消", "Cancel")) { dismiss() } }
            }
        }
    }
}
