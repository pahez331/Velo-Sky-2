import Foundation
import CoreLocation

// MARK: - Wetterdaten

enum DataSource: String, Codable {
    case observed   // DWD-Messung (Station)
    case mosmix     // DWD-Punktvorhersage MOSMIX (statistisch auf die Station angepasst)
    case ecmwf      // ECMWF HRES – nur für die Tage nach MOSMIX (Tag 11–15)
    case model      // weiteres Modell nur für den Anbieter-Vergleich (ICON, MeteoSchweiz, Météo-France)
    case radar      // MOSMIX-Stunde, Regen durch das DWD-Radar ersetzt (−1 h … +2 h)
}

struct HourPoint: Identifiable, Codable {
    var id: Date { time }
    let time: Date
    var temp: Double
    var precip: Double          // mm in dieser Stunde
    var prob: Double?           // % für > 0,1 mm in dieser Stunde (nur Vorhersage)
    var cloud: Double           // %
    var sun: Double             // Sonnenminuten in dieser Stunde
    var wind: Double            // km/h
    var gust: Double            // km/h
    var windDir: Double         // Grad
    var pressure: Double?       // hPa
    var visibility: Double?     // m
    var condition: String       // dry, fog, rain, sleet, snow, hail, thunderstorm
    var icon: String            // clear-day, partly-cloudy-night, rain …
    var source: DataSource

    var isThunder: Bool { condition == "thunderstorm" || condition == "hail" }
    var isDay: Bool { !icon.hasSuffix("night") }
}

struct DayPoint: Identifiable {
    var id: Date { date }
    let date: Date
    let hours: [HourPoint]
    var tMax: Double { hours.map(\.temp).max() ?? 0 }
    var tMin: Double { hours.map(\.temp).min() ?? 0 }
    var precip: Double { hours.map(\.precip).reduce(0, +) }
    var probMax: Double { hours.compactMap(\.prob).max() ?? 0 }
    var sunHours: Double { hours.map(\.sun).reduce(0, +) / 60 }
    var gustMax: Double { hours.map(\.gust).max() ?? 0 }
    var source: DataSource { hours.contains { $0.source != .ecmwf } ? .mosmix : .ecmwf }
    /// Wetterlage tagsüber (für das Symbol)
    var icon: String {
        let day = hours.filter { (10...16).contains(Fmt.calendar.component(.hour, from: $0.time)) }
        let pool = day.isEmpty ? hours : day
        if pool.contains(where: \.isThunder) { return "thunderstorm" }
        let counts = Dictionary(grouping: pool, by: \.icon).mapValues(\.count)
        return counts.max { $0.value < $1.value }?.key ?? "cloudy"
    }
}

struct CurrentWeather: Codable {
    var temp: Double
    var condition: String
    var icon: String
    var wind: Double
    var gust: Double
    var windDir: Double
    var pressure: Double?
    var time: Date
    var stationName: String?
}

/// Niederschlag an deinem Ort im 5-Minuten-Takt (DWD-Radar, gemessen + 2 h Vorhersage)
struct NowcastPoint: Identifiable {
    var id: Date { time }
    let time: Date
    let mmPerHour: Double
}

struct Warning: Identifiable, Codable {
    let id: String
    let event: String
    let headline: String
    let description: String
    let instruction: String?
    let severity: String     // minor, moderate, severe, extreme
    let onset: Date
    let expires: Date?
}

struct StationTemp: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let temp: Double
    let name: String
}

// MARK: - Symbole und Texte (Bright-Sky-Icons → SF Symbols)

enum WxIcon {
    static func symbol(_ icon: String, condition: String = "dry") -> String {
        switch condition {
        case "thunderstorm", "hail": return "cloud.bolt.rain.fill"
        case "snow": return "cloud.snow.fill"
        case "sleet": return "cloud.sleet.fill"
        case "fog": return "cloud.fog.fill"
        default: break
        }
        switch icon {
        case "clear-day": return "sun.max.fill"
        case "clear-night": return "moon.stars.fill"
        case "partly-cloudy-day": return "cloud.sun.fill"
        case "partly-cloudy-night": return "cloud.moon.fill"
        case "cloudy": return "cloud.fill"
        case "fog": return "cloud.fog.fill"
        case "wind": return "wind"
        case "rain": return "cloud.rain.fill"
        case "sleet": return "cloud.sleet.fill"
        case "snow": return "cloud.snow.fill"
        case "hail": return "cloud.hail.fill"
        case "thunderstorm": return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    static func text(_ icon: String, condition: String) -> String {
        switch condition {
        case "thunderstorm": return "Gewitter"
        case "hail": return "Hagel"
        case "snow": return "Schnee"
        case "sleet": return "Schneeregen"
        case "fog": return "Nebel"
        case "rain": return "Regen"
        default: break
        }
        switch icon {
        case "clear-day", "clear-night": return "Klar"
        case "partly-cloudy-day", "partly-cloudy-night": return "Wolkig"
        case "cloudy": return "Bedeckt"
        case "wind": return "Windig"
        default: return "Wolkig"
        }
    }
}

// MARK: - Datumshilfen

enum Fmt {
    static let berlin = TimeZone(identifier: "Europe/Berlin")!

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = berlin
        c.locale = Locale(identifier: "de_DE")
        return c
    }()

    private static func f(_ format: String) -> DateFormatter {
        let d = DateFormatter()
        d.locale = Locale(identifier: "de_DE")
        d.timeZone = berlin
        d.dateFormat = format
        return d
    }

    static let hm = f("HH:mm")
    static let h = f("H")
    static let weekday = f("EE")
    static let weekdayLong = f("EEEE")
    static let dayMonth = f("d.M.")

    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static func parse(_ s: String) -> Date? { iso.date(from: s) ?? isoFrac.date(from: s) }

    /// Open-Meteo-Zeit ohne Zone (lokal)
    static let local: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = berlin
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f
    }()

    static func num(_ v: Double, _ digits: Int = 1) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = digits
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }

    static func temp(_ v: Double) -> String {
        let r = Int(v.rounded())
        return r < 0 ? "−\(-r)°" : "\(r)°"
    }

    /// „in 1 h“, „in 25 Min.“, „seit 10 Min.“
    static func relative(_ d: Date, from now: Date = Date()) -> String {
        let m = Int((d.timeIntervalSince(now) / 60).rounded())
        if m <= 0 { return "aktiv" }
        if m < 60 { return "in \(m) Min." }
        let h = Int((Double(m) / 60).rounded())
        return h < 24 ? "in \(h) h" : weekday.string(from: d)
    }
}

/// Stärke des Niederschlags in Worten (mm/h)
enum Intensity {
    static func text(_ mmh: Double) -> String {
        switch mmh {
        case ..<0.5: "Etwas Niederschlag"
        case ..<2.5: "Leichter Regen"
        case ..<10: "Mäßiger Regen"
        case ..<25: "Starker Regen"
        default: "Unwetterartiger Regen"
        }
    }
}
