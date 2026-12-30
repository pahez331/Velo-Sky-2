import SwiftUI

/// Angezeigter Parameter für Stundenbalken, Matrix und Widget
enum WxParam: String, CaseIterable, Identifiable, Codable {
    case temp, precip, prob, thunder, wind, sky, sun
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .temp: "thermometer.medium"
        case .precip: "drop"
        case .prob: "umbrella"
        case .thunder: "bolt"
        case .wind: "wind"
        case .sky: "cloud.sun"
        case .sun: "sun.max"
        }
    }
    var unit: String {
        switch self {
        case .temp: "°C"
        case .precip: "mm"
        case .prob: "%"
        case .thunder: "Gewitter"
        case .wind: "km/h Böen"
        case .sky: "/8 · mm · min"
        case .sun: "min"
        }
    }
    var title: String {
        switch self {
        case .temp: "Temperatur"
        case .precip: "Niederschlagsmenge"
        case .prob: "Niederschlagswahrscheinlichkeit"
        case .thunder: "Gewitter"
        case .wind: "Windböen"
        case .sky: "Wetterzustand"
        case .sun: "Sonnenscheindauer"
        }
    }
    func legend(threshold: Int) -> String {
        switch self {
        case .temp: "Lufttemperatur in 2 m Höhe. Blau = Frost, Grün = mild, Gelb bis Rot = warm."
        case .precip: "Niederschlag in der jeweiligen Stunde in mm. „<0,1“ = nur Tröpfeln. Eingefärbt nur, wenn die Regenwahrscheinlichkeit über 15 % liegt."
        case .prob: "Wahrscheinlichkeit für mehr als 0,1 mm Niederschlag in der Stunde (DWD MOSMIX). Eingefärbt ab \(threshold) %."
        case .thunder: "1 = Gewitter erwartet, 0 = kein Gewitter."
        case .wind: "Stärkste Windböe der Stunde in km/h."
        case .sky: "Grau: Bewölkung in Achteln (0 = klar, 8 = bedeckt). Blau: Niederschlag in mm. Gelb: Sonnenminuten."
        case .sun: "Sonnenminuten pro Stunde (max. 60)."
        }
    }
}

typealias RGB = (r: Double, g: Double, b: Double)

enum ParamStyle {
    private static func rgb(_ c: UInt32) -> RGB {
        (r: Double((c >> 16) & 0xFF) / 255, g: Double((c >> 8) & 0xFF) / 255, b: Double(c & 0xFF) / 255)
    }

    /// Feste Farbstufen wie in der Vorlage (gemessen aus den Referenzbildern)
    private static func band(_ v: Double, _ steps: [(Double, UInt32)]) -> RGB {
        var c = steps[0].1
        for (limit, col) in steps where v >= limit { c = col }
        return rgb(c)
    }
    private static let tempBands: [(Double, UInt32)] = [
        (-100, 0x8E6CF0), (-12.5, 0x5C7CF0), (-8.5, 0x4A9CF2), (-4.5, 0x5CCEF0), (0.5, 0x6AE599),
        (4.5, 0x66BF38), (8.5, 0xBFE548), (12.5, 0xE6E14A), (16.5, 0xF8D648), (20.5, 0xF7A845),
        (24.5, 0xF07A3A), (28.5, 0xE5483A), (32.5, 0xC2306A)]
    private static let precipBands: [(Double, UInt32)] = [
        (0, 0x93ADBC), (0.1, 0xB2FCFE), (0.25, 0x6BE8FC), (0.95, 0x4EADF4), (1.95, 0x2F6BF0), (5, 0x3A3FD0), (10, 0x8A3FD8)]
    private static let probBands: [(Double, UInt32)] = [
        (0, 0x315F86), (35, 0x3466CB), (50, 0x356ADA), (70, 0x366DE7), (85, 0x4B6CFF)]
    private static let windBands: [(Double, UInt32)] = [
        (0, 0x6AE599), (15, 0x66BF38), (30, 0xBFE548), (45, 0xF8D648), (60, 0xF7A845), (75, 0xF07A3A), (90, 0xE5483A)]
    private static let sunBands: [(Double, UInt32)] = [(1, 0x688280), (15, 0xA7A86A), (25, 0xF7CE46), (40, 0xFBE663)]

    static func value(_ p: WxParam, _ h: HourPoint) -> Double {
        switch p {
        case .temp: h.temp
        case .precip: h.precip
        case .prob: h.prob ?? 0
        case .thunder: h.isThunder ? 1 : 0
        case .wind: h.gust
        case .sky: h.precip >= 0.05 ? h.precip : (h.sun >= 20 ? h.sun : (h.cloud / 12.5).rounded())
        case .sun: h.sun
        }
    }

    static func mm(_ v: Double) -> String { v <= 0.004 ? "0" : (v < 0.1 ? "<0,1" : Fmt.num(v, 1)) }

    static func text(_ p: WxParam, _ h: HourPoint) -> String {
        switch p {
        case .temp: return "\(Int(h.temp.rounded()))"
        case .precip: return mm(h.precip)
        case .prob: return h.prob.map { "\(Int($0.rounded()))" } ?? "–"
        case .thunder: return h.isThunder ? "1" : "0"
        case .wind: return "\(Int(h.gust.rounded()))"
        case .sky:
            if h.precip >= 0.05 { return mm(h.precip) }
            if h.sun >= 20 { return "\(Int(h.sun.rounded()))" }
            return "\(Int((h.cloud / 12.5).rounded()))"
        case .sun: return "\(Int(h.sun.rounded()))"
        }
    }

    /// Zellfarbe; nil = keine Füllung (z. B. unter der Regenschwelle)
    static func fill(_ p: WxParam, _ h: HourPoint, threshold: Int) -> RGB? {
        switch p {
        case .temp: return band(h.temp, tempBands)
        case .precip: return h.precip <= 0.004 || (h.prob.map { $0 <= 15 } ?? false) ? nil : band(h.precip, precipBands)
        case .prob:
            guard let pr = h.prob, pr >= Double(threshold) else { return nil }
            return band(pr, probBands)
        case .thunder: return h.isThunder ? rgb(0xF07A3A) : rgb(0xBCF94F)
        case .wind: return band(h.gust, windBands)
        case .sun: return h.sun < 1 ? nil : band(h.sun, sunBands)
        case .sky:
            if h.precip >= 0.05 && !(h.prob.map { $0 <= 15 } ?? false) { return band(h.precip, precipBands) }
            if h.sun >= 20 { return band(h.sun, sunBands) }
            return rgb(h.cloud >= 70 ? 0x7E8389 : 0x878D93)
        }
    }

    static func color(_ p: WxParam, _ h: HourPoint, threshold: Int) -> Color {
        guard let c = fill(p, h, threshold: threshold) else { return .clear }
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
    }

    static func barColor(_ p: WxParam, _ h: HourPoint, threshold: Int) -> Color {
        guard let c = fill(p, h, threshold: threshold) else { return Color.white.opacity(0.12) }
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
    }

    static func textColor(_ p: WxParam, _ h: HourPoint, threshold: Int) -> Color {
        guard let c = fill(p, h, threshold: threshold) else { return .white }
        let lum = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
        return lum > 0.42 ? Color(hex: 0x10202C) : .white
    }

    /// Stunden zu 3-h- bzw. 12-h-Blöcken zusammenfassen
    static func aggregate(_ hours: [HourPoint], step: Int) -> [HourPoint] {
        guard step > 1 else { return hours }
        return stride(from: 0, to: hours.count, by: step).map { i in
            let b = Array(hours[i..<min(i + step, hours.count)])
            let n = Double(b.count)
            var first = b[0]
            first.temp = step >= 12 ? (b.map(\.temp).max() ?? 0) : b.map(\.temp).reduce(0, +) / n
            first.precip = b.map(\.precip).reduce(0, +)
            first.prob = b.compactMap(\.prob).max()
            first.cloud = b.map(\.cloud).reduce(0, +) / n
            first.sun = b.map(\.sun).reduce(0, +)
            first.wind = b.map(\.wind).max() ?? 0
            first.gust = b.map(\.gust).max() ?? 0
            if b.contains(where: \.isThunder) { first.condition = "thunderstorm" }
            return first
        }
    }
}

/// Ampel für die Verlässlichkeit der Vorhersage
struct Ampel: View {
    let confidence: Int
    var compact = false

    var level: Int { confidence >= 75 ? 0 : (confidence >= 50 ? 1 : 2) }
    var label: String { ["Verlässlich", "Etwas unsicher", "Unsicher"][level] }
    static let colors: [Color] = [Color(hex: 0x3DDC84), Color(hex: 0xFFC93C), Color(hex: 0xFF5A4E)]

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach([2, 1, 0], id: \.self) { i in
                    Circle()
                        .fill(i == level ? Ampel.colors[i] : Ampel.colors[i].opacity(0.18))
                        .frame(width: compact ? 9 : 12, height: compact ? 9 : 12)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(Capsule().fill(Color.black.opacity(0.3)))
            Text(compact ? "\(confidence) %" : "\(label) · \(confidence) %")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Ampel.colors[level])
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vorhersage \(label), \(confidence) Prozent")
    }
}
