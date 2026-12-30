import Foundation

/// Eine Regel für „Regen“ in der ganzen App (Balken, stündlich, Matrix, Widgets, Live-Aktivität, Mitteilungen)
enum Rain {
    // Ein Zeitintervall Toleranz für einen knapp verschobenen Schauer.
    static func skill(_ observed: [Bool], _ forecast: [Bool]) -> Double {
        guard !observed.isEmpty, observed.count == forecast.count else { return 0 }
        var pending = Set(forecast.indices.filter { forecast[$0] })
        let events = observed.indices.filter { observed[$0] }
        let total = events.count + pending.count
        guard total > 0 else { return 1 }
        var hits = 0.0
        let misses = events.filter { pending.remove($0) == nil }
        hits = Double(events.count - misses.count)
        for i in misses {
            if pending.remove(i-1) != nil || pending.remove(i+1) != nil { hits += 0.7 }
        }
        return 2 * hits / Double(total)
    }

    /// Ab hier zählt es als Regen (mm/h). Darunter: trocken – kein Balken, keine Mitteilung.
    static let limit = 0.1
    /// So viel wird mindestens als Stundenmenge angezeigt, wenn das Radar Regen sieht („<0,1“)
    static let minShown = 0.05
}

/// Gleicht die Stundenvorhersage (MOSMIX) mit dem DWD-Radar ab.
/// Für die Stunden, die das Radar abdeckt (−1 h … +2 h), gilt das Radar: Menge, Wahrscheinlichkeit und Symbol
/// passen dann genau zum Regenbalken-Diagramm. Danach bleibt MOSMIX unverändert.
enum Blend {
    static func apply(_ hours: [HourPoint], nowcast: [NowcastPoint], now: Date = Date()) -> [HourPoint] {
        guard nowcast.count >= 6 else { return hours }
        return hours.map { h in
            let end = h.time.addingTimeInterval(3600)
            let pts = nowcast.filter { $0.time >= h.time && $0.time < end }
            // nur Stunden, die mindestens zur Hälfte vom Radar abgedeckt sind (12 Werte je Stunde)
            guard h.source != .observed, pts.count >= 6 else { return h }
            guard pts.count >= 11 || pts.contains(where: { $0.mmPerHour >= Rain.limit }) else { return h }
            var b = h
            let mean = pts.map(\.mmPerHour).reduce(0, +) / Double(pts.count)
            let wet = pts.contains { $0.mmPerHour >= Rain.limit }
            // Vorlauf in Stunden: je weiter in der Zukunft, desto vorsichtiger die Wahrscheinlichkeit
            let lead = max(0, h.time.timeIntervalSince(now) / 3600)
            if wet {
                b.precip = max(mean, Rain.minShown)
                b.prob = max(h.prob ?? 0, max(60, 95 - 15 * lead))
                if !h.isWet {
                    b.condition = h.temp <= 0.5 ? "snow" : "rain"
                    b.icon = h.temp <= 0.5 ? "snow" : "rain"
                }
            } else {
                b.precip = 0
                b.prob = min(h.prob ?? 0, 5 + 10 * lead)
                if h.isWet {
                    b.condition = "dry"
                    b.icon = h.cloud >= 80 ? "cloudy" : (h.isDay ? "partly-cloudy-day" : "partly-cloudy-night")
                }
            }
            b.source = h.source == .observed ? .observed : .radar
            return b
        }
    }
}

extension HourPoint {
    var isWet: Bool { ["rain", "sleet", "snow", "hail", "thunderstorm"].contains(condition) }
}
