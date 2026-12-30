import Foundation

/// Ein Anbieter im Vergleich (alle frei, ohne Konto)
struct ProviderSeries: Identifiable {
    let id: String          // dwd, icon, ch, fr, ec
    let name: String
    let color: UInt32
    let hours: [HourPoint]

    static let catalog: [(id: String, name: String, color: UInt32, model: String?)] = [
        ("dwd", "DWD", 0xF3AE3D, nil),                               // MOSMIX (mit Radar abgeglichen)
        ("icon", "ICON-D2", 0xFFFFFF, "dwd_icon_seamless"),           // DWD-Modell, 2,2 km, danach ICON-EU
        ("ch", "MeteoSchweiz", 0x7CC4FF, "meteoswiss_icon_seamless"), // ICON-CH1/CH2, 1–2 km, 5 Tage
        ("fr", "Météo-France", 0xC9A0F5, "meteofrance_seamless"),     // AROME 1,3 km, danach ARPEGE
        ("ec", "ECMWF", 0xFF8FA3, nil)                                // IFS, 15 Tage
    ]
}

/// Wie einig sind sich die Anbieter? 0 = grün, 1 = gelb, 2 = rot
struct HourAgreement: Identifiable {
    var id: Date { time }
    let time: Date
    let level: Int
    let n: Int
    let rainy: Int
    let tMin: Double
    let tMax: Double
}

struct DayAgreement: Identifiable {
    var id: Date { date }
    let date: Date
    let level: Int
    let n: Int
    let rainy: Int
    let sums: [String: Double]      // Anbieter → Tagessumme mm (nur wenn der Tag abgedeckt ist)
    let tMax: [String: Double]
    var confidence: Int { [85, 60, 30][level] }
}

struct Consensus {
    let providers: [ProviderSeries]
    let hours: [HourAgreement]
    let days: [DayAgreement]
    let headline: String
    let summary: String
    let level: Int

    /// Regeln: Regen ja/nein (≥ 0,1 mm in der Stunde, am Tag ≥ 0,5 mm) und Temperaturspanne.
    /// Grün: alle gleich und Spanne ≤ 2°. Gelb: mindestens 60 % (nach Trefferquote gewichtet) gleich und Spanne ≤ 4°. Sonst rot.
    static func level(shareAgree: Double, spread: Double) -> Int {
        if shareAgree >= 0.999 && spread <= 2 { return 0 }
        if shareAgree >= 0.6 && spread <= 4 { return 1 }
        return 2
    }

    static func make(_ providers: [ProviderSeries], weights: [String: Double] = [:], now: Date = Date()) -> Consensus {
        let start = Fmt.calendar.dateInterval(of: .hour, for: now)?.start ?? now
        var lookup: [String: [Date: HourPoint]] = [:]
        for p in providers { lookup[p.id] = Dictionary(p.hours.map { ($0.time, $0) }, uniquingKeysWith: { a, _ in a }) }
        func w(_ id: String) -> Double { max(0.3, weights[id] ?? 1) }

        // Stunden: nächste 5 Tage
        var hours: [HourAgreement] = []
        for k in 0..<(5 * 24) {
            let t = start.addingTimeInterval(Double(k) * 3600)
            let pts = providers.compactMap { p in lookup[p.id]?[t].map { (p.id, $0) } }
            guard pts.count >= 2 else { continue }
            let wet = pts.filter { $0.1.precip >= Rain.limit }
            let wWet = wet.map { w($0.0) }.reduce(0, +), wAll = pts.map { w($0.0) }.reduce(0, +)
            let share = max(wWet, wAll - wWet) / wAll
            let temps = pts.map(\.1.temp)
            let lo = temps.min() ?? 0, hi = temps.max() ?? 0
            hours.append(HourAgreement(time: t, level: level(shareAgree: share, spread: hi - lo), n: pts.count, rainy: wet.count, tMin: lo, tMax: hi))
        }

        // Tage: bis 15 Tage, je Anbieter nur Tage mit ≥ 18 Stunden
        let dayStart = Fmt.calendar.startOfDay(for: now)
        var days: [DayAgreement] = []
        for d in 0..<15 {
            guard let date = Fmt.calendar.date(byAdding: .day, value: d, to: dayStart),
                  let next = Fmt.calendar.date(byAdding: .day, value: 1, to: date) else { continue }
            var sums: [String: Double] = [:], tmax: [String: Double] = [:]
            for p in providers {
                let hs = p.hours.filter { $0.time >= date && $0.time < next }
                guard hs.count >= 18 || (d == 0 && hs.count >= 4) else { continue }
                sums[p.id] = hs.map(\.precip).reduce(0, +)
                tmax[p.id] = hs.map(\.temp).max()
            }
            guard sums.count >= 2 else { continue }
            let wetIDs = sums.filter { $0.value >= 0.5 }.map(\.key)
            let wWet = wetIDs.map(w).reduce(0, +), wAll = sums.keys.map(w).reduce(0, +)
            let share = max(wWet, wAll - wWet) / wAll
            let spread = (tmax.values.max() ?? 0) - (tmax.values.min() ?? 0)
            days.append(DayAgreement(date: date, level: level(shareAgree: share, spread: spread), n: sums.count, rainy: wetIDs.count, sums: sums, tMax: tmax))
        }

        // Kurzfassung für die nächsten 24 h
        let next24 = hours.prefix(24)
        let worst = next24.map(\.level).max() ?? 0
        let n = next24.map(\.n).max() ?? providers.count
        let headline: String
        switch worst {
        case 0: headline = "Alle \(n) einig"
        case 1: headline = "Weitgehend einig"
        default:
            let t = next24.first { $0.level == 2 }?.time
            headline = t.map { "Uneinig ab \(Fmt.h.string(from: $0)) Uhr" } ?? "Uneinig"
        }
        let majority: (HourAgreement) -> Bool = { Double($0.rainy) > Double($0.n) / 2 }
        var summary = "Die nächsten 24 Stunden trocken."
        if let first = next24.first {
            let amounts = providers.map { p in p.hours.filter { $0.time >= start && $0.time < start.addingTimeInterval(86400) }.map(\.precip).reduce(0, +) }
                .filter { $0 > 0 }.sorted()
            let median = amounts.isEmpty ? 0 : amounts[amounts.count / 2]
            let mm = median >= 0.1 ? " (um \(Fmt.num(median, 1)) mm)" : ""
            if majority(first) {
                if let dry = next24.first(where: { !majority($0) }) { summary = "Regen jetzt, laut Mehrheit bis \(Fmt.h.string(from: dry.time)) Uhr\(mm)." }
                else { summary = "Regen, laut Mehrheit länger anhaltend\(mm)." }
            } else if let wet = next24.first(where: majority) {
                summary = "Bis \(Fmt.h.string(from: wet.time)) Uhr trocken, danach Regen\(mm)."
            } else if next24.contains(where: { $0.rainy > 0 }) {
                summary = "Meist trocken – nur einzelne Anbieter sehen etwas Regen."
            }
        }
        return Consensus(providers: providers, hours: hours, days: days, headline: headline, summary: summary, level: worst)
    }
}

/// Trefferquote je Anbieter: Vorhersage 6–24 h vorher gegen die DWD-Messung (nur auf dem Gerät gespeichert)
enum ProviderSkill {
    private static let keyPending = "skill.pending"   // "id|zeit" → 1/0 (Regen vorhergesagt)
    private static let keyResults = "skill.results"   // id → [zeit, Treffer 1/0, …]

    static func remember(_ providers: [ProviderSeries], now: Date = Date()) {
        var pending = UserDefaults.standard.dictionary(forKey: keyPending) as? [String: Int] ?? [:]
        for p in providers {
            for h in p.hours where h.time > now.addingTimeInterval(6 * 3600) && h.time < now.addingTimeInterval(24 * 3600) {
                let k = "\(p.id)|\(Int(h.time.timeIntervalSince1970))"
                if pending[k] == nil { pending[k] = h.precip >= Rain.limit ? 1 : 0 }
            }
        }
        let cut = now.addingTimeInterval(-2 * 86400).timeIntervalSince1970
        pending = pending.filter { Double($0.key.split(separator: "|").last ?? "0") ?? 0 > cut }
        UserDefaults.standard.set(pending, forKey: keyPending)
    }

    static func verify(observed: [HourPoint], now: Date = Date()) {
        var pending = UserDefaults.standard.dictionary(forKey: keyPending) as? [String: Int] ?? [:]
        var results = UserDefaults.standard.dictionary(forKey: keyResults) as? [String: [Double]] ?? [:]
        let obs = Dictionary(observed.filter { $0.source == .observed }.map { (Int($0.time.timeIntervalSince1970), $0.precip >= Rain.limit) },
                             uniquingKeysWith: { a, _ in a })
        for (k, predicted) in pending {
            let parts = k.split(separator: "|")
            guard parts.count == 2, let t = Int(parts[1]), let wet = obs[t] else { continue }
            results[String(parts[0]), default: []] += [Double(t), (predicted == 1) == wet ? 1 : 0]
            pending[k] = nil
        }
        let cut = now.addingTimeInterval(-30 * 86400).timeIntervalSince1970
        for (id, list) in results {
            var kept: [Double] = []
            for i in stride(from: 0, to: list.count - 1, by: 2) where list[i] > cut { kept += [list[i], list[i + 1]] }
            results[id] = kept
        }
        UserDefaults.standard.set(pending, forKey: keyPending)
        UserDefaults.standard.set(results, forKey: keyResults)
    }

    /// Trefferquote 0…1 (erst ab 24 geprüften Stunden)
    static func rates() -> [String: Double] {
        let results = UserDefaults.standard.dictionary(forKey: keyResults) as? [String: [Double]] ?? [:]
        var out: [String: Double] = [:]
        for (id, list) in results {
            let hits = stride(from: 1, to: list.count, by: 2).map { list[$0] }
            if hits.count >= 24 { out[id] = hits.reduce(0, +) / Double(hits.count) }
        }
        return out
    }
}
