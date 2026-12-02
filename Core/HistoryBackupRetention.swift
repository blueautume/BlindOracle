import Foundation

enum HistoryBackupRetention {
    enum Slot: CaseIterable, Hashable, Sendable {
        case latest, thirtyMinutes, oneHour, sixHours, twelveHours, oneDay, sevenDays, oneMonth, sixMonths, oneYear

        func cutoff(asOf now: Date) -> Date? {
            switch self {
            case .latest: return now
            case .thirtyMinutes: return now.addingTimeInterval(-1800)
            case .oneHour: return now.addingTimeInterval(-3600)
            case .sixHours: return now.addingTimeInterval(-6 * 3600)
            case .twelveHours: return now.addingTimeInterval(-12 * 3600)
            case .oneDay: return now.addingTimeInterval(-86400)
            case .sevenDays: return now.addingTimeInterval(-7 * 86400)
            case .oneMonth: return calendar.date(byAdding: .month, value: -1, to: now)
            case .sixMonths: return calendar.date(byAdding: .month, value: -6, to: now)
            case .oneYear: return calendar.date(byAdding: .year, value: -1, to: now)
            }
        }
    }

    struct Plan {
        let datesBySlot: [Slot: Date]
        let retainedDates: Set<Date>
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    // A fixed UTC bucket supplies a real sample that can grow into an older recovery point.
    // The shorter periods nearer the present reflect the spacing of the requested restore times.
    private static let sampling: [(slot: Slot, period: TimeInterval)] = [
        (.thirtyMinutes, 15 * 60), (.oneHour, 30 * 60), (.sixHours, 2 * 3600),
        (.twelveHours, 4 * 3600), (.oneDay, 8 * 3600), (.sevenDays, 2 * 86400),
        (.oneMonth, 7 * 86400), (.sixMonths, 30 * 86400), (.oneYear, 60 * 86400)
    ]
    static let maximumConfirmedVersions = 32

    static func plan(_ dates: [Date], asOf now: Date) -> Plan {
        let ordered = Set(dates).sorted()
        guard let newest = ordered.last else { return Plan(datesBySlot: [:], retainedDates: []) }
        let past = ordered.filter { $0 <= now }
        var visible: [Slot: Date] = [.latest: newest]
        var mustKeep: Set<Date> = [newest]
        var candidates: [Date: TimeInterval] = [:]
        var youngerBound = now
        for (slot, period) in sampling {
            guard let cutoff = slot.cutoff(asOf: now) else { continue }
            if let older = past.last(where: { $0 <= cutoff }) {
                let newer = past.first(where: { $0 > cutoff })
                let nearest = newer.flatMap { $0.timeIntervalSince(cutoff) < cutoff.timeIntervalSince(older) ? $0 : nil } ?? older
                visible[slot] = nearest
                mustKeep.insert(nearest)
                // When the nearest annual point is on the new side, keep proof of real older history.
                if slot == .oneYear { mustKeep.insert(older) }
            }
            var lastBucket: Double?
            for date in past where date > cutoff && date <= youngerBound {
                let bucket = floor(date.timeIntervalSince1970 / period)
                if lastBucket != bucket {
                    candidates[date] = period
                    lastBucket = bucket
                }
            }
            youngerBound = cutoff
        }
        // Until an annual point exists, preserve the beginning of the available history.
        if visible[.oneYear] == nil, let first = past.first { mustKeep.insert(first) }
        if newest > now { return Plan(datesBySlot: visible, retainedDates: Set(ordered)) }

        var retained = mustKeep.union(candidates.keys)
        // A sparse or irregular upload cadence can occupy extra partial buckets. Thin the most
        // closely spaced candidates first, preserving every visible point and the oldest needed witness.
        while retained.count > maximumConfirmedVersions {
            let ascending = retained.sorted()
            var smallestGap = Double.infinity
            var redundant: Date?
            for (index, date) in ascending.enumerated() where !mustKeep.contains(date) {
                guard let period = candidates[date] else { continue }
                let previous = index > 0 ? date.timeIntervalSince(ascending[index - 1]) : .infinity
                let next = index + 1 < ascending.count ? ascending[index + 1].timeIntervalSince(date) : .infinity
                let gap = min(previous, next) / period
                if gap < smallestGap { smallestGap = gap; redundant = date }
            }
            guard let redundant else { break }
            retained.remove(redundant)
        }
        return Plan(datesBySlot: visible, retainedDates: retained)
    }
}
