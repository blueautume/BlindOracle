import Foundation
import CryptoKit
import Combine

struct HomeQuestion: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let zhHans: String
    let en: String

    enum CodingKeys: String, CodingKey { case id, zhHans = "zh_hans", en }

    func text(in language: AppLanguage) -> String { language.isEnglish ? en : zhHans }

    static let bundled = [
        HomeQuestion(id: UUID(uuidString: "53a376b3-faaa-5108-b9c4-106b20b15c01")!,
                     zhHans: "最近的工作，该进还是该守？", en: "Is it time to make a move at work, or should I stay put?"),
        HomeQuestion(id: UUID(uuidString: "53a376b3-faaa-5108-b9c4-106b20b15c02")!,
                     zhHans: "这段关系，我该如何往前走？", en: "How should I move forward in this relationship?"),
        HomeQuestion(id: UUID(uuidString: "53a376b3-faaa-5108-b9c4-106b20b15c03")!,
                     zhHans: "心里有件事，想听一句建议。", en: "Something’s on my mind. Can you offer some advice?")
    ]
}

struct HomeQuestionCatalog: Decodable, Sendable { let questions: [HomeQuestion] }

@MainActor final class HomeQuestions: ObservableObject {
    @Published private(set) var visible: [HomeQuestion] = []
    @Published private(set) var canRefresh = false
    private let defaults: UserDefaults
    private var pool: [HomeQuestion] = []
    private var selectionKey = ""
    private var day = ""
    private var generation = UUID()

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load(for userID: String?, environment: ServiceEnvironment, now: Date = Date(),
              timeZone: TimeZone = .autoupdatingCurrent, fetch: () async throws -> [HomeQuestion]) async {
        let request = UUID()
        generation = request
        let namespace = "oracle.homeQuestions." + environment.rawValue
        let key = namespace + ".pool"
        let identity = userID.map { "account." + $0.lowercased() } ?? guestID(in: namespace)
        selectionKey = namespace + ".draw." + SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        day = "\(parts.year!)-\(parts.month!)-\(parts.day!)"
        let cached = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([HomeQuestion].self, from: $0) }
        pool = cached ?? HomeQuestion.bundled
        draw()
        do {
            let received = try await fetch()
            guard generation == request, !Task.isCancelled else { return }
            var ids = Set<UUID>()
            let valid = received.filter {
                !$0.zhHans.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !$0.en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && ids.insert($0.id).inserted
            }
            guard received.isEmpty || !valid.isEmpty else { return }
            if let data = try? JSONEncoder().encode(valid) { defaults.set(data, forKey: key) }
            pool = valid
            draw()
        } catch {
            // A successful empty catalog is cached, too. Offline and legacy servers keep that choice.
        }
    }

    func refresh() {
        guard canRefresh else { return }
        draw(advance: true)
    }

    private func guestID(in namespace: String) -> String {
        let key = namespace + ".guest"
        if let saved = defaults.string(forKey: key) { return saved }
        let id = "guest." + UUID().uuidString
        defaults.set(id, forKey: key)
        return id
    }

    private struct Draw: Codable {
        var day: String
        var known = Set<UUID>()
        var shown: [UUID] = []
        var remaining: [UUID] = []
        var cycle = 0
    }

    private func sorted(_ ids: Set<UUID>, cycle: Int) -> [UUID] {
        let seed = "\(selectionKey)|\(day)|\(cycle)|"
        return ids.map { id in
            (id, SHA256.hash(data: Data((seed + id.uuidString).utf8)))
        }.sorted { $0.1.lexicographicallyPrecedes($1.1) }.map(\.0)
    }

    private func draw(advance: Bool = false) {
        canRefresh = pool.count > 3
        guard canRefresh else {
            visible = pool
            return
        }
        let live = Set(pool.map(\.id))
        var draw = defaults.data(forKey: selectionKey).flatMap { try? JSONDecoder().decode(Draw.self, from: $0) } ?? Draw(day: day)
        if draw.day != day { draw = Draw(day: day) }
        draw.remaining.removeAll { !live.contains($0) }
        draw.shown.removeAll { !live.contains($0) }
        draw.remaining += sorted(live.subtracting(draw.known), cycle: draw.cycle)
        draw.known = live
        let previous = Set(draw.shown)
        if advance { draw.shown.removeAll() }
        while draw.shown.count < 3 {
            let next = draw.remaining.firstIndex { !previous.contains($0) && !draw.shown.contains($0) }
                ?? draw.remaining.firstIndex { !draw.shown.contains($0) }
            if let next {
                draw.shown.append(draw.remaining.remove(at: next))
            } else {
                // Finish the previous cycle first. At the boundary prefer both new cards and new neighbors.
                draw.cycle += 1
                draw.remaining = sorted(live.subtracting(draw.shown), cycle: draw.cycle)
            }
        }
        if let data = try? JSONEncoder().encode(draw) { defaults.set(data, forKey: selectionKey) }
        let byID = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0) })
        visible = draw.shown.compactMap { byID[$0] }
    }
}
