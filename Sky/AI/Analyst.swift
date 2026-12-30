import Foundation

/// Ergebnis der Analyse (eigene Logik, läuft komplett auf dem iPhone)
struct Analysis {
    struct Reason: Identifiable { let id = UUID(); let text: String; let good: Bool }
    struct Tip: Identifiable { let id = UUID(); let key: String; let value: String; let warn: Bool }
    /// Satzteile für die Kurzfrist-Zeile; hervorgehobene Teile werden farbig gesetzt
    struct Part: Identifiable { let id = UUID(); let text: String; let highlight: Bool }

    let summary: String
    let nowcastLine: [Part]
    let confidence: Int
    let reasons: [Reason]
    let tips: [Tip]
    let dayConfidence: [Int]
}

enum Analyst {
    static let rainLimit = Rain.limit   // mm/h

    static func intensity(_ mmh: Double) -> String {
        switch mmh {
        case ..<0.5: "Etwas Niederschlag"
        case ..<2.5: "Leichter Regen"
        case ..<10: "Mäßiger Regen"
        case ..<25: "Starker Regen"
        default: "Unwetterartiger Regen"
        }
    }

    /// „Etwas Niederschlag noch 10 Min., nach 45 Min. erneut“ – aus dem DWD-Radar
    static func nowcastLine(_ pts: [NowcastPoint]) -> [Analysis.Part] {
        let now = Date()
        let fut = pts.filter { $0.time >= now.addingTimeInterval(-150) }
        guard !fut.isEmpty else { return [.init(text: "Radar wird geladen …", highlight: false)] }
        func mins(_ d: Date) -> Int { max(5, Int((d.timeIntervalSince(now) / 60 / 5).rounded()) * 5) }
        if fut[0].mmPerHour >= rainLimit {
            guard let endIdx = fut.firstIndex(where: { $0.mmPerHour < rainLimit }) else {
                return [.init(text: intensity(fut.map(\.mmPerHour).max() ?? 0) + " noch über ", highlight: false),
                        .init(text: "2 Std.", highlight: true)]
            }
            let peak = fut[..<endIdx].map(\.mmPerHour).max() ?? 0
            var parts: [Analysis.Part] = [.init(text: intensity(peak) + " noch ", highlight: false),
                                          .init(text: "\(mins(fut[endIdx].time)) Min.", highlight: true)]
            if let again = fut[endIdx...].first(where: { $0.mmPerHour >= rainLimit }) {
                parts.append(.init(text: ", nach ", highlight: false))
                parts.append(.init(text: "\(mins(again.time)) Min.", highlight: true))
                parts.append(.init(text: " erneut", highlight: false))
            }
            return parts
        }
        if let si = fut.firstIndex(where: { $0.mmPerHour >= rainLimit }) {
            let peak = fut[si...].prefix { $0.mmPerHour >= rainLimit }.map(\.mmPerHour).max() ?? 0
            return [.init(text: intensity(peak) + " in ", highlight: false), .init(text: "\(mins(fut[si].time)) Min.", highlight: true)]
        }
        return [.init(text: "Kein Niederschlag in den nächsten ", highlight: false), .init(text: "2 Std.", highlight: true)]
    }

    static func analyze(hours: [HourPoint], ecmwf: [HourPoint], nowcast: [NowcastPoint], days: [DayPoint]) -> Analysis {
        let now = Date()
        let next24 = hours.filter { $0.time >= now.addingTimeInterval(-3600) && $0.time <= now.addingTimeInterval(24 * 3600) && ($0.source == .mosmix || $0.source == .radar) }
        let next12 = next24.filter { $0.time <= now.addingTimeInterval(12 * 3600) }
        let ecLookup = Dictionary(ecmwf.map { ($0.time, $0) }, uniquingKeysWith: { a, _ in a })

        // 1) Gegenprobe DWD MOSMIX ↔ ECMWF (nächste 24 h)
        var pairs = 0, rainAgree = 0
        var tempDiff = 0.0
        for h in next24 {
            guard let e = ecLookup[h.time] else { continue }
            pairs += 1
            if (h.precip >= 0.2) == (e.precip >= 0.2) { rainAgree += 1 }
            tempDiff += abs(h.temp - e.temp)
        }
        let agree = pairs > 0 ? Double(rainAgree) / Double(pairs) : 0.8
        let meanDT = pairs > 0 ? tempDiff / Double(pairs) : 1.5

        // 2) Unklare Regenwahrscheinlichkeit (Werte um 50 %) senkt die Sicherheit
        let probs = next12.compactMap(\.prob)
        let vague = probs.isEmpty ? 0 : probs.map { 1 - abs($0 - 50) / 50 }.reduce(0, +) / Double(probs.count)

        var conf = 95.0 - (1 - agree) * 45 - min(15, meanDT * 4) - vague * 18
        if !nowcast.isEmpty { conf += 4 }
        let confidence = Int(min(95, max(30, conf)).rounded())

        // 3) Kernaussage
        let line = nowcastLine(nowcast).map(\.text).joined()
        var summary: String
        if let t = next12.first(where: \.isThunder) {
            summary = "Gewitter möglich ab \(Fmt.h.string(from: t.time)) Uhr, Böen bis \(Int(next12.map(\.gust).max() ?? 0)) km/h."
        } else if let r = next24.first(where: { $0.precip >= 0.2 || ($0.prob ?? 0) >= 50 }) {
            let total = next24.map(\.precip).reduce(0, +)
            summary = r.time <= now ? line + "."
                : "Trocken bis etwa \(Fmt.h.string(from: r.time)) Uhr, danach Niederschlag (≈ \(Fmt.num(total)) mm in 24 h)."
        } else {
            summary = "Die nächsten 24 Stunden bleiben voraussichtlich trocken."
        }
        let morning = hours.filter {
            let h = Fmt.calendar.component(.hour, from: $0.time)
            return $0.time > now && $0.time < now.addingTimeInterval(30 * 3600) && (4...8).contains(h)
        }
        let frost = morning.map(\.temp).min() ?? 99
        if frost <= 0.5 { summary += " Frühmorgens Frost bis \(Fmt.temp(frost)) – Glättegefahr." }

        // 4) Begründungen
        var reasons: [Analysis.Reason] = []
        reasons.append(.init(text: "Grundlage ist die DWD-Punktvorhersage MOSMIX – statistisch an die Messstation angepasst.", good: true))
        if pairs > 0 {
            let pct = Int((agree * 100).rounded())
            reasons.append(.init(text: pct >= 85 ? "Das europäische Modell ECMWF bestätigt den Verlauf (\(pct) % Übereinstimmung beim Regen)."
                                              : "ECMWF sieht den Regen teils anders (\(pct) % Übereinstimmung) – daher vorsichtiger.",
                                 good: pct >= 85))
        }
        if !nowcast.isEmpty { reasons.append(.init(text: "Für die nächsten 2 Stunden zählt das DWD-Radar: \(line).", good: true)) }
        if vague > 0.5 {
            reasons.append(.init(text: "Die Regenwahrscheinlichkeit liegt oft um 50 % – Schauer sind schwer genau zu treffen.", good: false))
        }

        // 5) Alltagstipps
        var tips: [Analysis.Tip] = []
        if let r = next12.first(where: { $0.precip >= 0.2 || ($0.prob ?? 0) >= 50 }) {
            tips.append(.init(key: "Fahrrad", value: r.time <= now ? "Gerade nass" : "Trocken bis \(Fmt.h.string(from: r.time)) Uhr", warn: r.time <= now))
        } else {
            tips.append(.init(key: "Fahrrad", value: "12 h trocken", warn: false))
        }
        let maxProb = next12.compactMap(\.prob).max() ?? 0
        tips.append(.init(key: "Schirm", value: maxProb >= 50 ? "Mitnehmen (\(Int(maxProb)) %)" : "Nicht nötig", warn: maxProb >= 50))
        tips.append(.init(key: "Auto", value: frost <= 0.5 ? "Frost – Scheibe kratzen" : "Kein Frost", warn: frost <= 0.5))
        let gust = next12.map(\.gust).max() ?? 0
        tips.append(.init(key: "Wind", value: gust >= 50 ? "Böen bis \(Int(gust)) km/h" : "Ruhig (bis \(Int(gust)) km/h)", warn: gust >= 50))

        // 6) Verlässlichkeit je Tag: Vorlauf + Gegenprobe mit ECMWF
        let ecByDate = Dictionary(ecmwf.groupedByDay(limit: 15).map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })
        let dayConf = days.enumerated().map { i, d -> Int in
            var c = 94.0 - Double(i) * 4.5
            if d.source == .ecmwf { c -= 12 }
            if let e = ecByDate[d.date], d.source != .ecmwf {
                c -= min(15, abs(d.tMax - e.tMax) * 3)
                if (d.precip >= 1) != (e.precip >= 1) { c -= 10 }
            }
            if i == 0 { c = max(c, Double(confidence)) }
            return Int(max(25, min(95, c)))
        }

        return Analysis(summary: summary, nowcastLine: nowcastLine(nowcast), confidence: confidence,
                        reasons: reasons, tips: tips, dayConfidence: dayConf)
    }
}
