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
    static func apply(_ hours: [HourPoint], nowcast: [NowcastPoint], now: Date = Date(), models: [[HourPoint]] = []) -> [HourPoint] {
        guard nowcast.count >= 6 || !models.isEmpty else { return hours }
        return hours.map { h in
            let end = h.time.addingTimeInterval(3600)
            let pts = nowcast.filter { $0.time >= h.time && $0.time < end }
            let lead = max(0, h.time.timeIntervalSince(now) / 3600)
            let votes = models.compactMap { series in series.first { $0.time == h.time } }
            // Ab der Radargrenze Modellmengen nur bei übereinstimmendem Regensignal mischen.
            if lead >= 2, lead < 24, h.source == .mosmix, h.isWet,
               votes.count >= 2, votes.allSatisfy({ $0.precip >= Rain.limit }) {
                var blended = h
                let iconWeight = lead < 6 ? 0.5 : 0.25
                blended.precip = h.precip * (0.75-iconWeight) + votes[0].precip * iconWeight + votes[1].precip * 0.25
                blended.source = .model
                return blended
            }
            // nur Stunden, die mindestens zur Hälfte vom Radar abgedeckt sind (12 Werte je Stunde)
            guard h.source != .observed, pts.count >= 6 else { return h }
            guard pts.count >= 11 || pts.contains(where: { $0.mmPerHour >= Rain.limit }) else { return h }
            var b = h
            let mean = pts.map(\.mmPerHour).reduce(0, +) / Double(pts.count)
            let wet = pts.contains { $0.mmPerHour >= Rain.limit }
            // Vorlauf in Stunden: je weiter in der Zukunft, desto vorsichtiger die Wahrscheinlichkeit
            let conflict = votes.contains { ($0.precip >= Rain.limit) != wet }
            if wet {
                b.precip = max(mean, Rain.minShown)
                b.prob = max(h.prob ?? 0, max(60, 95 - 15 * lead - (conflict ? 15 : 0)))
                if !h.isWet {
                    b.condition = h.temp <= 0.5 ? "snow" : "rain"
                    b.icon = h.temp <= 0.5 ? "snow" : "rain"
                }
            } else {
                b.precip = 0
                b.prob = min(h.prob ?? 0, 5 + 10 * lead + (conflict ? 15 : 0))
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

extension Rain {
    // Lokaler Blockvergleich für zwei Raster im Abstand von zehn Minuten.
    static func tracks(_ a: [[Int]], _ b: [[Int]]) -> [(CGPoint, CGPoint)] {
        let h = a.count, w = a.first?.count ?? 0
        guard h > 18, w > 18, b.count == h, (a+b).allSatisfy({ $0.count == w }) else { return [] }
        var result: [(CGPoint, CGPoint)] = []
        func point(_ x: Int, _ y: Int) -> CGPoint {
            CGPoint(x: (Double(x)+0.5)/Double(w), y: (Double(y)+0.5)/Double(h))
        }
        let step = max(18, min(h,w)/6)
        for y in stride(from: 9, to: h-9, by: step) {
            for x in stride(from: 9, to: w-9, by: step) {
                var cells: [(Int, Int, Int)] = []
                for j in y-6...y+6 {
                    for i in x-6...x+6 where a[j][i] >= 4 { cells.append((i,j,a[j][i])) }
                }
                guard cells.count >= 6 else { continue }
                var best = 0.0, runner = 0.0, dx = 0, dy = 0
                for v in -15...15 {
                    for u in -15...15 {
                        var sum = 0.0
                        for (i,j,z) in cells where (0..<w).contains(i+u) && (0..<h).contains(j+v) {
                            let q = max(0,b[j+v][i+u])
                            sum += Double(min(q,z))/Double(max(q,z))
                        }
                        if sum > best { runner = best; best = sum; dx = u; dy = v }
                        else { runner = max(runner,sum) }
                    }
                }
                guard best >= 0.65 * Double(cells.count), best-runner > 0.02 * best,
                      dx*dx+dy*dy >= 4 else { continue }
                result.append((point(x,y),point(x+dx,y+dy)))
            }
        }
        return result
    }
}

/// Vergleich je Vorlauf und Ereignis. Ein Zielzeitpunkt zählt je Klasse nur einmal.
struct RadarHistory: Codable {
    struct Sample: Codable {
        let target: Date
        let band: Int
        let wet: Bool
    }
    var site = ""
    var pending = [Sample]()
    var counts = [String: [Int]]()

    mutating func record(site location: String, data: RadarData, now: Date) {
        if site != location { self = RadarHistory(site: location) }
        let values = Dictionary(data.nowcast.map { ($0.time, $0.mmPerHour >= Rain.limit) }, uniquingKeysWith: { _, last in last })
        let measured = Set(data.frames.filter { $0.time == $0.issued && $0.time <= now }.map(\.time))
        var remaining = [Sample]()
        for sample in pending {
            if measured.contains(sample.target), let actual = values[sample.target] {
                let key = "\(sample.band)-\(sample.wet)"
                var tally = counts[key] ?? [0,0]
                tally[0] += actual ? 1 : 0
                tally[1] += 1
                counts[key] = tally
            } else if sample.target > now.addingTimeInterval(-3600) { remaining.append(sample) }
        }
        pending = remaining
        for frame in data.frames where frame.time > now {
            guard let issued = frame.issued, issued <= now, frame.time > issued, let wet = values[frame.time] else { continue }
            let band = Self.band(frame.time.timeIntervalSince(issued))
            if !pending.contains(where: { $0.target == frame.time && $0.band == band }) {
                pending.append(Sample(target: frame.time, band: band, wet: wet))
            }
        }
    }

    static func band(_ seconds: Double) -> Int { seconds <= 1800 ? 30 : seconds <= 3600 ? 60 : 120 }

    func rate(lead: Double, wet: Bool) -> String? {
        guard let tally = counts["\(Self.band(lead))-\(wet)"], tally.count == 2, tally[1] >= 100 else { return nil }
        return "Regen bei \(100*tally[0]/tally[1]) % von \(tally[1]) ähnlichen Radarwerten"
    }
}
