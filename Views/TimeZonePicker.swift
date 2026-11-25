import SwiftUI

struct PlacePicker: View {
    let title: String
    let onSelect: (ChinaDistrict) -> Void
    let onSelectPlace: (LocalPlace) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            browsePage(.countries)
                .navigationDestination(for: PlaceDestination.self) { destination in
                    switch destination {
                    case let .browse(scope):
                        browsePage(scope)
                    case .coordinates:
                        ManualCoordinatePicker(onSelect: select)
                    }
                }
        }
        .tint(InkTheme.cinnabar)
    }

    private func browsePage(_ scope: PlaceScope) -> some View {
        PlaceBrowsePage(scope: scope, rootTitle: title, onDistrict: select, onPlace: select)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("取消", "Cancel")) { dismiss() }
                        .accessibilityIdentifier("cancelChinaDistrictPicker")
                }
            }
    }

    private func select(_ district: ChinaDistrict) {
        onSelect(district)
        dismiss()
    }

    private func select(_ place: LocalPlace) {
        onSelectPlace(place)
        dismiss()
    }
}

private enum PlaceScope: Hashable {
    case countries
    case china
    case chinaDistrict(ChinaDistrict)
    case world(WorldCountry, area: WorldArea?)
}

private enum PlaceDestination: Hashable {
    case browse(PlaceScope)
    case coordinates
}

private struct PlaceBrowsePage: View {
    let scope: PlaceScope
    let rootTitle: String
    let onDistrict: (ChinaDistrict) -> Void
    let onPlace: (LocalPlace) -> Void

    private enum BrowseState {
        case loading
        case countries([WorldCountry])
        case world(areas: [WorldArea], cities: [WorldCity], hasMore: Bool)
        case unavailable
    }

    private struct OnlineRequest: Hashable {
        let query: String
        let id = UUID()
    }

    private enum OnlineState {
        case loading
        case places([LocalPlace])
        case unavailable
    }

    @State private var search = ""
    @State private var offlineResults: UnifiedPlaceSearch.Results?
    @State private var completedQuery: String?
    @State private var onlineRequest: OnlineRequest?
    @State private var onlineState: OnlineState?
    @State private var browse: BrowseState = .loading
    @State private var nextPageOffset: Int?
    @State private var pageLoadFailed = false

    private let domestic = ChinaDistrictCatalog.shared
    private static let pageSize = 150

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var title: String {
        switch scope {
        case .countries: rootTitle
        case .china: L10n.text("中国", "China")
        case let .chinaDistrict(district): district.displayName
        case let .world(country, area): area?.name ?? regionName(country.code, fallback: country.name)
        }
    }

    private var listIdentifier: String {
        switch scope {
        case .china, .chinaDistrict: "chinaDistrictPicker"
        case .countries, .world: "placePicker"
        }
    }

    var body: some View {
        List {
            if query.isEmpty {
                if case .countries = scope { coordinatesSection }
                browseContents
            } else {
                searchContents
                coordinatesSection
            }
        }
        .scrollContentBackground(.hidden)
        .background(InkTheme.paper)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: L10n.text("搜索城市、区县或地点", "Search cities, districts or places"))
        .task { await loadBrowse() }
        .task(id: query) { await loadOffline(query) }
        .task(id: onlineRequest) { await loadOnline(onlineRequest) }
        .task(id: nextPageOffset) {
            if let nextPageOffset { await loadMore(offset: nextPageOffset) }
        }
        .onChange(of: query) { _, _ in
            onlineRequest = nil
            onlineState = nil
        }
        .accessibilityIdentifier(listIdentifier)
    }

    private var coordinatesSection: some View {
        Section {
            NavigationLink(value: PlaceDestination.coordinates) {
                Label(L10n.text("手动输入经纬度", "Enter coordinates"), systemImage: "location.circle")
            }
            .accessibilityIdentifier("openManualCoordinatePicker")
        }
    }

    @ViewBuilder private var browseContents: some View {
        switch scope {
        case .countries:
            countryList
        case .china:
            domesticList(domestic.provinces, parent: nil)
        case let .chinaDistrict(parent):
            domesticList(domestic.children(of: parent), parent: parent)
        case let .world(country, area):
            worldList(country: country, area: area)
        }
    }

    @ViewBuilder private var countryList: some View {
        Section(L10n.text("国家或地区", "Country or region")) {
            NavigationLink(L10n.text("中国", "China"), value: PlaceDestination.browse(.china))
                .accessibilityIdentifier("placeCountry-CN")
            switch browse {
            case let .countries(countries):
                ForEach(countries) { country in
                    NavigationLink(regionName(country.code, fallback: country.name),
                                   value: PlaceDestination.browse(.world(country, area: nil)))
                        .accessibilityIdentifier("placeCountry-\(country.code)")
                }
            case .loading:
                loadingRow
            case .unavailable:
                unavailableRow
            case .world:
                EmptyView()
            }
        }
    }

    @ViewBuilder private func domesticList(_ districts: [ChinaDistrict], parent: ChinaDistrict?) -> some View {
        if let parent, let selectionTitle = parent.wholeAreaSelectionTitle {
            Section {
                districtRow(parent, title: selectionTitle, id: "chinaWholeCity-\(parent.id)")
            }
        }
        Section {
            ForEach(districts) { district in
                if domestic.children(of: district).isEmpty {
                    districtRow(district)
                } else {
                    NavigationLink(district.displayName, value: PlaceDestination.browse(.chinaDistrict(district)))
                        .accessibilityIdentifier("chinaDistrict-\(district.id)")
                }
            }
            if districts.isEmpty, parent == nil { unavailableRow }
        }
    }

    @ViewBuilder private func worldList(country: WorldCountry, area: WorldArea?) -> some View {
        switch browse {
        case let .world(areas, cities, hasMore):
            if !areas.isEmpty {
                Section(area == nil ? L10n.text("省级行政区", "States and provinces") : L10n.text("下级行政区", "Administrative subdivisions")) {
                    ForEach(areas) { subdivision in
                        NavigationLink(subdivision.name, value: PlaceDestination.browse(.world(country, area: subdivision)))
                            .accessibilityIdentifier("worldArea-\(subdivision.id)")
                    }
                }
            }
            if !cities.isEmpty {
                Section(L10n.text("城市与地点", "Cities and localities")) {
                    ForEach(cities) { city in cityRow(city, fallback: country.name) }
                    if hasMore {
                        Button(L10n.text("加载更多地点", "Load more places")) {
                            nextPageOffset = cities.count
                        }
                        .disabled(nextPageOffset != nil)
                        .accessibilityIdentifier("loadMoreWorldPlaces")
                        if nextPageOffset != nil { loadingRow }
                        if pageLoadFailed { unavailableRow }
                    }
                }
            }
            if areas.isEmpty && cities.isEmpty {
                Text(L10n.text("此地区暂无可选地点。可搜索附近地点或手动输入经纬度。", "There are no listed places in this area. Search for a nearby place or enter coordinates."))
                    .foregroundStyle(InkTheme.secondary)
                coordinatesSection
            }
        case .loading:
            loadingRow
        case .unavailable:
            unavailableRow
            coordinatesSection
        case .countries:
            EmptyView()
        }
    }

    @ViewBuilder private var searchContents: some View {
        if completedQuery != query {
            loadingRow
        } else if let results = offlineResults {
            if results.districts.isEmpty && results.cities.isEmpty {
                Text(results.catalogUnavailable
                     ? L10n.text("离线地点目录暂时无法读取。", "One or more offline place catalogs couldn't be loaded.")
                     : L10n.text("未找到地点。可换个名称，或在线查找地址或地标。", "No places found. Try another spelling or look up an address or landmark online."))
                    .foregroundStyle(InkTheme.secondary)
            } else {
                Section(L10n.text("离线结果", "Offline results")) {
                    ForEach(results.districts) { district in districtRow(district) }
                    ForEach(results.cities) { city in cityRow(city) }
                }
            }
            onlineSection
        }
    }

    @ViewBuilder private var onlineSection: some View {
        Section {
            if onlineRequest?.query == query {
                switch onlineState {
                case .loading: loadingRow
                case let .places(places):
                    if places.isEmpty {
                        Text(L10n.text("Apple 地图未找到可使用的地点。", "Apple Maps didn't find a usable location."))
                            .foregroundStyle(InkTheme.secondary)
                    } else {
                        ForEach(Array(places.enumerated()), id: \.offset) { _, place in
                            Button { onPlace(place) } label: {
                                placeLabel(place.displayName, subtitle: nil, coordinates: coordinateLabel(place))
                            }
                        }
                    }
                case .unavailable:
                    Text(L10n.text("暂时无法在线查找。可重试或手动输入经纬度。", "Online lookup is unavailable. Try again or enter coordinates."))
                        .foregroundStyle(InkTheme.secondary)
                case nil: EmptyView()
                }
            }
            Button {
                onlineState = .loading
                onlineRequest = OnlineRequest(query: query)
            } label: {
                Label(L10n.text("在线查找地址或地点", "Look up an address or place online"), systemImage: "magnifyingglass")
            }
            .disabled(onlineRequest?.query == query && onlineIsLoading)
            .accessibilityIdentifier("onlinePlaceSearch")
        } footer: {
            Text(L10n.text("点击后会将搜索内容发送给 Apple 地图。", "Tapping sends your search to Apple Maps."))
        }
    }

    private var onlineIsLoading: Bool {
        if case .loading = onlineState { return true }
        return false
    }

    private var loadingRow: some View { ProgressView().frame(maxWidth: .infinity) }

    private var unavailableRow: some View {
        Text(L10n.text("地点目录暂时无法读取。", "The place catalog couldn't be loaded."))
            .foregroundStyle(InkTheme.secondary)
    }

    private func districtRow(_ district: ChinaDistrict, title: String? = nil, id: String? = nil) -> some View {
        Button { onDistrict(district) } label: {
            placeLabel(title ?? district.displayName,
                       subtitle: L10n.text("中国 · \(district.components.joined(separator: " · "))", "\(district.fullDisplayName), China"),
                       coordinates: district.localPlace.map(coordinateLabel))
        }
        .accessibilityIdentifier(id ?? "chinaDistrict-\(district.id)")
    }

    private func cityRow(_ city: WorldCity, fallback: String? = nil) -> some View {
        let region = regionName(city.countryCode, fallback: fallback ?? city.countryCode)
        let subtitle = [city.adminArea, region].filter { !$0.isEmpty }.joined(separator: ", ")
        let canonicalCountry = Locale(identifier: "en").localizedString(forRegionCode: city.countryCode) ?? fallback ?? city.countryCode
        let name = [city.name, city.adminArea, canonicalCountry].filter { !$0.isEmpty }.joined(separator: ", ")
        let place = LocalPlace(name: name, latitude: city.latitude, longitude: city.longitude,
                               timeZone: city.timeZoneID, catalogID: "geonames:\(city.id)")
        return Button { onPlace(place) } label: {
            placeLabel(L10n.text(city.localizedName ?? city.name, city.name), subtitle: subtitle,
                       coordinates: coordinateLabel(place))
        }
        .accessibilityIdentifier("worldCity-\(city.id)")
    }

    private func placeLabel(_ title: String, subtitle: String?, coordinates: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(InkTheme.ink)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.caption).foregroundStyle(InkTheme.secondary)
            }
            if let coordinates {
                Text(coordinates).font(.caption2).foregroundStyle(InkTheme.secondary)
            }
        }
    }

    private func coordinateLabel(_ place: LocalPlace) -> String {
        "\(String(format: "%.4f", place.latitude))°, \(String(format: "%.4f", place.longitude))° · \(place.timeZone)"
    }

    private func regionName(_ code: String, fallback: String) -> String {
        AppLanguage.current.locale.localizedString(forRegionCode: code) ?? fallback
    }

    private func loadBrowse() async {
        guard case .loading = browse else { return }
        do {
            let catalog = WorldCityCatalog.shared
            let loaded: BrowseState
            switch scope {
            case .countries:
                let countries = try await catalog.countries()
                loaded = .countries(countries.sorted {
                    regionName($0.code, fallback: $0.name)
                        .localizedStandardCompare(regionName($1.code, fallback: $1.name)) == .orderedAscending
                })
            case let .world(country, area):
                let areas = try await catalog.areas(countryCode: country.code, parent: area)
                let cities = try await catalog.directCities(countryCode: country.code, area: area, limit: Self.pageSize + 1)
                loaded = .world(areas: areas, cities: Array(cities.prefix(Self.pageSize)), hasMore: cities.count > Self.pageSize)
            case .china, .chinaDistrict:
                return
            }
            guard !Task.isCancelled else { return }
            browse = loaded
        } catch {
            if !Task.isCancelled { browse = .unavailable }
        }
    }

    private func loadMore(offset: Int) async {
        guard case let .world(country, area) = scope,
              case let .world(areas, cities, _) = browse, cities.count == offset else { return }
        pageLoadFailed = false
        do {
            let next = try await WorldCityCatalog.shared.directCities(
                countryCode: country.code, area: area, limit: Self.pageSize + 1, offset: offset
            )
            guard !Task.isCancelled else { return }
            browse = .world(areas: areas, cities: cities + next.prefix(Self.pageSize), hasMore: next.count > Self.pageSize)
        } catch {
            guard !Task.isCancelled else { return }
            pageLoadFailed = true
        }
        nextPageOffset = nil
    }

    private func loadOffline(_ requestedQuery: String) async {
        guard !requestedQuery.isEmpty else { return }
        do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
        let results = await UnifiedPlaceSearch.search(requestedQuery)
        guard !Task.isCancelled, query == requestedQuery else { return }
        offlineResults = results
        completedQuery = requestedQuery
    }

    private func loadOnline(_ request: OnlineRequest?) async {
        guard let request, onlineIsLoading else { return }
        let state: OnlineState
        do { state = .places(try await OnlinePlaceSearch.search(request.query)) }
        catch { state = .unavailable }
        guard !Task.isCancelled, onlineRequest == request, query == request.query else { return }
        onlineState = state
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
