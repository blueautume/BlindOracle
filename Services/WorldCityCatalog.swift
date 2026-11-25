import Foundation
import SQLite3

struct WorldCountry: Identifiable, Hashable, Sendable {
    let code: String
    let name: String
    var id: String { code }
}

struct WorldArea: Identifiable, Hashable, Sendable {
    /// GeoNames country-qualified administrative code, e.g. US.NY or JP.40.1852083.
    let id: String
    let name: String
    let countryCode: String
    let level: Int
}

struct WorldCity: Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
    let localizedName: String?
    let adminArea: String
    let countryCode: String
    let latitude: Double
    let longitude: Double
    let timeZoneID: String
    let population: Int64
}

/// Opens the bundled index on its actor so browsing never loads the full catalog
/// into memory or reads it on the main actor.
actor WorldCityCatalog {
    static let shared = WorldCityCatalog()

    private let databaseURL: URL?
    private var database: WorldCityDatabase?

    init(databaseURL: URL? = Bundle.main.url(
        forResource: "world-cities", withExtension: "sqlite", subdirectory: "Locations"
    )) {
        self.databaseURL = databaseURL
    }

    func countries() throws -> [WorldCountry] {
        try open().query("SELECT code, name FROM country ORDER BY name, code") { row in
            WorldCountry(code: row.text(0), name: row.text(1))
        }
    }

    func cities(countryCode: String, limit: Int = 150) throws -> [WorldCity] {
        try open().query("""
            SELECT \(Self.cityColumns) FROM city AS c
            \(Self.cityJoins)
            WHERE c.country_code = ?
            ORDER BY c.population DESC, c.id LIMIT ?
            """, [.text(countryCode.uppercased()), .integer(Self.boundedLimit(limit))], read: Self.city)
    }

    func areas(countryCode: String, parent: WorldArea? = nil) throws -> [WorldArea] {
        let code = countryCode.uppercased()
        guard let parentID = try browseAreaID(parent, countryCode: code) else { return [] }
        return try open().query("""
            SELECT code, name, country_code, level FROM browse_area
            WHERE country_code = ? AND parent_id = ?
            ORDER BY level, name, code
            """, [.text(code), .integer(parentID)]) { row in
            WorldArea(id: row.text(0), name: row.text(1), countryCode: row.text(2), level: Int(row.integer(3)))
        }
    }

    func directCities(countryCode: String, area: WorldArea? = nil, limit: Int = 150, offset: Int = 0) throws -> [WorldCity] {
        let code = countryCode.uppercased()
        guard let areaID = try browseAreaID(area, countryCode: code) else { return [] }
        return try open().query("""
            SELECT \(Self.cityColumns) FROM city AS c
            \(Self.cityJoins)
            WHERE c.country_code = ? AND c.browse_area_id = ?
            ORDER BY c.population DESC, c.id LIMIT ? OFFSET ?
            """, [.text(code), .integer(areaID), .integer(Self.boundedLimit(limit)), .integer(Int64(max(0, offset)))],
            read: Self.city)
    }

    func search(_ query: String, countryCode: String? = nil, limit: Int = 50) throws -> [WorldCity] {
        let parts = query.prefix(250).components(separatedBy: CharacterSet(charactersIn: ",，"))
        let cityKey = Self.searchKey(parts[0])
        guard !cityKey.isEmpty else { return [] }
        let qualifiers = parts.dropFirst().prefix(4).map(Self.searchKey).filter { !$0.isEmpty }
        var whereClause = ["n.key >= ?", "n.key < ?"]
        var arguments: [WorldCityDatabase.Value] = [.text(cityKey), .text(cityKey + "\u{10FFFF}")]
        if let countryCode {
            whereClause.append("c.country_code = ?")
            arguments.append(.text(countryCode.uppercased()))
        }
        for qualifier in qualifiers {
            whereClause.append("instr(a.qualifiers, ?) > 0")
            arguments.append(.text("|" + qualifier + "|"))
        }
        arguments += [.text(cityKey), .integer(Self.boundedLimit(limit))]
        return try open().query("""
            SELECT \(Self.cityColumns)
            FROM city_name AS n JOIN city AS c ON c.id = n.city_id
            \(Self.cityJoins)
            WHERE \(whereClause.joined(separator: " AND "))
            GROUP BY c.id
            ORDER BY MIN(n.key <> ?), c.population DESC, c.name, c.id
            LIMIT ?
            """, arguments, read: Self.city)
    }

    private func open() throws -> WorldCityDatabase {
        if let database { return database }
        guard let databaseURL else { throw WorldCityDatabase.Failure.missingResource }
        let opened = try WorldCityDatabase(url: databaseURL)
        database = opened
        return opened
    }

    private func browseAreaID(_ area: WorldArea?, countryCode: String) throws -> Int64? {
        guard let area else { return 0 }
        guard area.countryCode == countryCode else { return nil }
        return try open().query("SELECT id FROM browse_area WHERE country_code = ? AND code = ?",
                                [.text(countryCode), .text(area.id)]) { $0.integer(0) }.first
    }

    private static let cityColumns = """
        c.id, c.name, c.localized_name, a.name, c.country_code, c.latitude, c.longitude, z.name, c.population
        """

    private static let cityJoins = """
        JOIN area AS a ON a.id = c.area_id JOIN zone AS z ON z.id = c.zone_id
        """

    private static func boundedLimit(_ limit: Int) -> Int64 { Int64(max(1, min(limit, 250))) }

    private static func city(_ row: WorldCityDatabase.Row) -> WorldCity {
        WorldCity(
            id: row.integer(0), name: row.text(1), localizedName: row.optionalText(2), adminArea: row.text(3),
            countryCode: row.text(4), latitude: row.double(5), longitude: row.double(6),
            timeZoneID: row.text(7), population: row.integer(8)
        )
    }

    private static func searchKey(_ value: String) -> String {
        let folded = value.decomposedStringWithCompatibilityMapping.folding(
            options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")
        )
        var key = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.nonBaseCharacters.contains(scalar) || "'’ʼ".unicodeScalars.contains(scalar) { continue }
            if CharacterSet.alphanumerics.contains(scalar) {
                key.unicodeScalars.append(scalar)
            } else if !key.isEmpty, key.last != " " {
                key.append(" ")
            }
        }
        return key.trimmingCharacters(in: .whitespaces)
    }
}

private final class WorldCityDatabase {
    enum Failure: Error {
        case missingResource
        case sqlite(Int32)
        case unsupportedSchema
    }

    enum Value {
        case text(String)
        case integer(Int64)
    }

    struct Row {
        fileprivate let statement: OpaquePointer
        func text(_ column: Int32) -> String { optionalText(column) ?? "" }
        func optionalText(_ column: Int32) -> String? {
            guard let bytes = sqlite3_column_text(statement, column) else { return nil }
            return String(cString: bytes)
        }
        func integer(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    }

    private let handle: OpaquePointer

    init(url: URL) throws {
        var database: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
        guard status == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw Failure.sqlite(status)
        }
        handle = database
        let versions = try query("PRAGMA user_version") { $0.integer(0) }
        guard versions == [2] else { throw Failure.unsupportedSchema }
    }

    deinit { sqlite3_close(handle) }

    func query<Result>(
        _ sql: String, _ arguments: [Value] = [], read: (Row) -> Result
    ) throws -> [Result] {
        var prepared: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &prepared, nil)
        guard status == SQLITE_OK, let statement = prepared else { throw Failure.sqlite(status) }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, argument) in arguments.enumerated() {
            let index = Int32(offset + 1)
            let bound: Int32
            switch argument {
            case .text(let value): bound = sqlite3_bind_text(statement, index, value, -1, transient)
            case .integer(let value): bound = sqlite3_bind_int64(statement, index, value)
            }
            guard bound == SQLITE_OK else { throw Failure.sqlite(bound) }
        }
        var rows: [Result] = []
        while true {
            let stepped = sqlite3_step(statement)
            if stepped == SQLITE_DONE { return rows }
            guard stepped == SQLITE_ROW else { throw Failure.sqlite(stepped) }
            rows.append(read(Row(statement: statement)))
        }
    }
}
