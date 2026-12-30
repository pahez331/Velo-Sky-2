import Foundation
import CoreLocation
import Compression
import CoreGraphics

/// Alle Wetterdaten des Deutschen Wetterdienstes, abgerufen über Bright Sky (freie, schlüssellose Schnittstelle
/// für die DWD-Open-Data). Keine Anmeldung, keine Kennung, kein Tracking.
enum DWD {
    static let base = "https://api.brightsky.dev"

    private static func get<T: Decodable>(_ path: String, _ q: [URLQueryItem], as: T.Type, timeout: Double = 25) async throws -> T {
        var c = URLComponents(string: base + path)!
        c.queryItems = q
        var req = URLRequest(url: c.url!)
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func getData(_ path: String, _ q: [URLQueryItem], timeout: Double = 25) async throws -> Data {
        var c = URLComponents(string: base + path)!
        c.queryItems = q
        var req = URLRequest(url: c.url!)
        req.timeoutInterval = timeout
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
        return data
    }

    // MARK: Vorhersage + Messwerte (MOSMIX, Stationen)

    private struct WeatherResp: Decodable { let weather: [Rec]; let sources: [Src] }
    private struct Rec: Decodable {
        let timestamp: String
        let source_id: Int?
        let temperature: Double?
        let precipitation: Double?
        let precipitation_probability: Double?
        let cloud_cover: Double?
        let sunshine: Double?
        let wind_speed: Double?
        let wind_gust_speed: Double?
        let wind_direction: Double?
        let pressure_msl: Double?
        let visibility: Double?
        let condition: String?
        let icon: String?
    }
    struct Src: Decodable {
        let id: Int
        let wmo_station_id: String?
        let observation_type: String?
        let station_name: String?
        let distance: Double?
        let lat: Double?
        let lon: Double?
    }

    struct ForecastResult {
        let hours: [HourPoint]
        let stationName: String?
        let stationDistance: Double?
        var stationID: String? = nil
        var viaFallback = false
    }

    static let stationKey = "mosmixStation"

    /// Heute 0 Uhr bis +10 Tage. Vergangene Stunden = Messung, kommende = MOSMIX.
    /// Fällt Bright Sky aus, wird die MOSMIX-Datei direkt beim DWD geladen (gleiche Daten, andere Leitung).
    static func forecast(lat: Double, lon: Double) async throws -> ForecastResult {
        let start = Fmt.calendar.startOfDay(for: Date())
        let end = start.addingTimeInterval(11 * 86400)
        do {
            let data = try await getData("/weather", [
                .init(name: "lat", value: String(lat)), .init(name: "lon", value: String(lon)),
                .init(name: "date", value: Fmt.iso.string(from: start)),
                .init(name: "last_date", value: Fmt.iso.string(from: end)),
                .init(name: "tz", value: "Europe/Berlin")
            ], timeout: 30)
            let r = try parseWeather(data)
            if let id = r.stationID { UserDefaults.standard.set(id, forKey: stationKey) }
            return r
        } catch {
            let id = UserDefaults.standard.string(forKey: stationKey) ?? "10384"
            let hours = try await MOSMIX.forecast(station: id, lat: lat, lon: lon)
            guard !hours.isEmpty else { throw error }
            return ForecastResult(hours: hours, stationName: "DWD direkt (Station \(id))", stationDistance: nil,
                                  stationID: id, viaFallback: true)
        }
    }

    static func parseWeather(_ data: Data) throws -> ForecastResult {
        let r = try JSONDecoder().decode(WeatherResp.self, from: data)
        var type: [Int: String] = [:]
        for s in r.sources { type[s.id] = s.observation_type }
        let recs = r.weather.compactMap { rec -> (Date, Rec)? in Fmt.parse(rec.timestamp).map { ($0, rec) } }
            .sorted { $0.0 < $1.0 }

        // Niederschlag, Wahrscheinlichkeit, Sonne, Wind gelten für die Stunde VOR dem Zeitstempel →
        // für die Stunde h…h+1 nehmen wir den Wert von h+1.
        var out: [HourPoint] = []
        for (i, (t, rec)) in recs.enumerated() {
            let next = i + 1 < recs.count ? recs[i + 1].1 : rec
            let obsType = rec.source_id.flatMap { type[$0] } ?? "forecast"
            out.append(HourPoint(
                time: t,
                temp: rec.temperature ?? next.temperature ?? 0,
                precip: max(0, next.precipitation ?? 0),
                prob: next.precipitation_probability,
                cloud: rec.cloud_cover ?? next.cloud_cover ?? 0,
                sun: max(0, next.sunshine ?? 0),
                wind: next.wind_speed ?? rec.wind_speed ?? 0,
                gust: next.wind_gust_speed ?? rec.wind_gust_speed ?? 0,
                windDir: next.wind_direction ?? rec.wind_direction ?? 0,
                pressure: rec.pressure_msl,
                visibility: rec.visibility,
                condition: next.condition ?? rec.condition ?? "dry",
                icon: rec.icon ?? "cloudy",
                source: obsType == "forecast" ? .mosmix : .observed))
        }
        let mosmix = r.sources.filter { $0.observation_type == "forecast" }.min { ($0.distance ?? 1e9) < ($1.distance ?? 1e9) }
        return ForecastResult(hours: out, stationName: mosmix?.station_name, stationDistance: mosmix?.distance,
                              stationID: mosmix?.wmo_station_id)
    }

    // MARK: Aktuelle Messung

    private struct CurResp: Decodable { let weather: Cur; let sources: [Src]? }
    private struct Cur: Decodable {
        let timestamp: String
        let source_id: Int?
        let temperature: Double?
        let condition: String?
        let icon: String?
        let pressure_msl: Double?
        let wind_speed_10: Double?
        let wind_direction_10: Double?
        let wind_gust_speed_10: Double?
        let wind_gust_speed_60: Double?
    }

    static func current(lat: Double, lon: Double) async throws -> (CurrentWeather, Src?) {
        let r = try await get("/current_weather", [.init(name: "lat", value: String(lat)), .init(name: "lon", value: String(lon)),
                                                    .init(name: "tz", value: "Europe/Berlin")], as: CurResp.self, timeout: 15)
        let w = r.weather
        let src = r.sources?.first { $0.id == w.source_id } ?? r.sources?.first
        return (CurrentWeather(temp: w.temperature ?? 0, condition: w.condition ?? "dry", icon: w.icon ?? "cloudy",
                               wind: w.wind_speed_10 ?? 0, gust: w.wind_gust_speed_10 ?? w.wind_gust_speed_60 ?? 0,
                               windDir: w.wind_direction_10 ?? 0, pressure: w.pressure_msl,
                               time: Fmt.parse(w.timestamp) ?? Date(), stationName: src?.station_name), src)
    }

    /// Temperaturen der Stationen rundherum (für die kleine Karte)
    static func stationTemps(lat: Double, lon: Double) async -> [StationTemp] {
        var points = [(lat, lon)]
        for k in 0..<8 {
            let a = Double(k) * .pi / 4
            points.append((lat + 0.22 * cos(a), lon + 0.33 * sin(a)))
        }
        return await withTaskGroup(of: StationTemp?.self) { group in
            for p in points {
                group.addTask {
                    guard let res = try? await current(lat: p.0, lon: p.1), let s = res.1, let la = s.lat, let lo = s.lon else { return nil }
                    let w = res.0
                    return StationTemp(id: String(s.id), coordinate: CLLocationCoordinate2D(latitude: la, longitude: lo),
                                       temp: w.temp, name: s.station_name ?? "")
                }
            }
            var seen = Set<String>(), out: [StationTemp] = []
            for await st in group { if let st, !seen.contains(st.id) { seen.insert(st.id); out.append(st) } }
            return out
        }
    }

    // MARK: Amtliche Warnungen

    private struct AlertResp: Decodable { let alerts: [Alert]? }
    private struct Alert: Decodable {
        let alert_id: String?
        let id: Int?
        let event_de: String?
        let headline_de: String?
        let description_de: String?
        let instruction_de: String?
        let severity: String?
        let onset: String?
        let expires: String?
    }

    static func warnings(lat: Double, lon: Double) async -> [Warning] {
        guard let r = try? await get("/alerts", [.init(name: "lat", value: String(lat)), .init(name: "lon", value: String(lon)),
                                                  .init(name: "tz", value: "Europe/Berlin")], as: AlertResp.self, timeout: 15)
        else { return [] }
        let now = Date()
        return (r.alerts ?? []).compactMap { a in
            guard let on = a.onset.flatMap(Fmt.parse) else { return nil }
            let ex = a.expires.flatMap(Fmt.parse)
            if let ex, ex < now { return nil }
            return Warning(id: a.alert_id ?? String(a.id ?? 0), event: a.event_de ?? "Warnung",
                           headline: a.headline_de ?? (a.event_de ?? "Warnung"), description: a.description_de ?? "",
                           instruction: a.instruction_de, severity: a.severity ?? "minor", onset: on, expires: ex)
        }
        .sorted { $0.onset < $1.onset }
    }

    // MARK: Radar (DWD RV-Komposit, 1 km, 5 Min., inkl. 2 h Vorhersage)

    private struct RadarResp: Decodable {
        let radar: [Frame]
        let geometry: Geo?
        let bbox: [Int]?
        let latlon_position: Pos?
    }
    private struct Frame: Decodable {
        let timestamp: String
        let source: String?
        let precipitation_5: Payload?
    }
    private enum Payload: Decodable {
        case packed(String), grid([[Int]])
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .packed(s) } else { self = .grid(try c.decode([[Int]].self)) }
        }
    }
    private struct Geo: Decodable {
        let points: [[Double]]
        enum K: String, CodingKey { case coordinates }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: K.self)
            // Bright Sky liefert [[lon, lat], …]; GeoJSON-Polygone wären eine Ebene tiefer
            if let flat = try? c.decode([[Double]].self, forKey: .coordinates) { points = flat }
            else { points = (try c.decode([[[Double]]].self, forKey: .coordinates)).first ?? [] }
        }
    }
    private struct Pos: Decodable { let x: Double; let y: Double }

    /// distance in Metern um den Ort; Zeitraum: −60 Min. bis +125 Min.
    static func regionalRadar(lat: Double, lon: Double) async -> RadarData? {
        if let wide = try? await radar(lat: lat, lon: lon, distance: 120_000),
           !wide.frames.isEmpty, wide.frameCorners != nil { return wide }
        guard !Task.isCancelled else { return nil }
        return try? await radar(lat: lat, lon: lon, distance: 45_000)
    }

    static func radar(lat: Double, lon: Double, distance: Int, packed: Bool = true, keepGrids: Bool = true) async throws -> RadarData {
        let now = Date()
        let data = try await getData("/radar", [
            .init(name: "lat", value: String(lat)), .init(name: "lon", value: String(lon)),
            .init(name: "distance", value: String(distance)),
            .init(name: "format", value: packed ? "compressed" : "plain"),
            .init(name: "date", value: Fmt.iso.string(from: now.addingTimeInterval(-62 * 60))),
            .init(name: "last_date", value: Fmt.iso.string(from: now.addingTimeInterval(125 * 60)))
        ], timeout: 40)
        let r = try parseRadar(data, keepGrids: keepGrids)
        if r.frames.isEmpty && packed { return try await radar(lat: lat, lon: lon, distance: min(distance, 40000), packed: false, keepGrids: keepGrids) }
        return r
    }

    static func parseRadar(_ data: Data, keepGrids: Bool = true) throws -> RadarData {
        let r = try JSONDecoder().decode(RadarResp.self, from: data)
        let corners = (r.geometry?.points ?? []).compactMap { p -> CLLocationCoordinate2D? in
            p.count >= 2 ? CLLocationCoordinate2D(latitude: p[1], longitude: p[0]) : nil
        }
        var hw: (Int, Int)? = nil
        var point: (x: Int, y: Int)? = nil
        if let b = r.bbox, b.count == 4 { hw = (b[2] - b[0] + 1, b[3] - b[1] + 1) }
        // latlon_position ist schon relativ zum Ausschnitt
        if let pos = r.latlon_position { point = (x: Int(pos.x.rounded(.down)), y: Int(pos.y.rounded(.down))) }
        var frames: [RadarFrame] = []
        for f in r.radar {
            guard let t = Fmt.parse(f.timestamp), let p = f.precipitation_5 else { continue }
            let grid: [[Int]]
            switch p {
            case .grid(let g): grid = g
            case .packed(let s):
                guard let g = unpack(s, hw) else { continue }
                grid = g
            }
            guard !grid.isEmpty else { continue }
            let issued = f.source?.components(separatedBy: "::").last.flatMap { Fmt.parse($0) }
            frames.append(RadarFrame(time: t, grid: keepGrids ? grid : [], issued: issued))
        }
        frames.sort { $0.time < $1.time }
        return RadarData(frames: frames, corners: corners, point: point)
    }

    /// base64 → zlib → Int16 (little endian) → Raster
    private static func unpack(_ b64: String, _ hw: (Int, Int)?) -> [[Int]]? {
        guard let data = Data(base64Encoded: b64), data.count > 2 else { return nil }
        let src = data.dropFirst(2)    // zlib-Kopf überspringen (Apple erwartet reines DEFLATE)
        let (h0, w0) = hw ?? (0, 0)
        let cap = max(1 << 20, (h0 + 2) * (w0 + 2) * 2 * 2)
        var dst = [UInt8](repeating: 0, count: cap)
        let n = src.withUnsafeBytes { s -> Int in
            guard let sp = s.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(&dst, cap, sp, src.count, nil, COMPRESSION_ZLIB)
        }
        guard n >= 2 else { return nil }
        let count = n / 2
        var vals = [Int](repeating: 0, count: count)
        for i in 0..<count { vals[i] = Int(Int16(bitPattern: UInt16(dst[2 * i]) | (UInt16(dst[2 * i + 1]) << 8))) }
        // Breite bestimmen (bbox mit oder ohne Randpixel)
        var w = 0
        for cand in [w0, w0 - 1, w0 + 1] where cand > 0 && count % cand == 0 {
            let rows = count / cand
            if abs(rows - h0) <= 1 || h0 == 0 { w = cand; break }
        }
        if w == 0 { w = Int(Double(count).squareRoot()) }
        guard w > 0 else { return nil }
        return stride(from: 0, to: count - w + 1, by: w).map { Array(vals[$0..<($0 + w)]) }
    }
}

// MARK: - Zusätzliches Modell: ECMWF HRES (9 km) für Tag 11–15 und als Gegenprobe

enum ECMWF {
    private struct Resp: Decodable { let hourly: Hourly? }
    private struct Hourly: Decodable {
        let time: [String]
        let temperature_2m: [Double?]?
        let precipitation: [Double?]?
        let precipitation_probability: [Double?]?
        let cloud_cover: [Double?]?
        let wind_speed_10m: [Double?]?
        let wind_gusts_10m: [Double?]?
        let wind_direction_10m: [Double?]?
        let sunshine_duration: [Double?]?
        let weather_code: [Int?]?
        let is_day: [Int?]?
    }

    private static func v<T>(_ a: [T?]?, _ i: Int) -> T? { guard let a, i < a.count else { return nil }; return a[i] }

    static func forecast(lat: Double, lon: Double) async -> [HourPoint] {
        await model(lat: lat, lon: lon, endpoint: "ecmwf", model: "ecmwf_ifs", days: 15, source: .ecmwf)
    }

    /// Beliebiges Modell über Open-Meteo (frei, ohne Konto/Schlüssel)
    static func model(lat: Double, lon: Double, endpoint: String = "forecast", model: String, days: Int, source: DataSource = .model) async -> [HourPoint] {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/\(endpoint)")!
        c.queryItems = [
            .init(name: "latitude", value: String(lat)), .init(name: "longitude", value: String(lon)),
            .init(name: "hourly", value: "temperature_2m,precipitation,precipitation_probability,cloud_cover,wind_speed_10m,wind_gusts_10m,wind_direction_10m,sunshine_duration,weather_code,is_day"),
            .init(name: "models", value: model),
            .init(name: "forecast_days", value: String(days)),
            .init(name: "timezone", value: "Europe/Berlin")
        ]
        guard let url = c.url, let res = try? await URLSession.shared.data(from: url),
              let r = try? JSONDecoder().decode(Resp.self, from: res.0), let h = r.hourly else { return [] }
        var out: [HourPoint] = []
        for (i, t) in h.time.enumerated() {
            guard let d = Fmt.local.date(from: t), let temp = v(h.temperature_2m, i) else { continue }
            let j = min(i + 1, h.time.count - 1)   // Summen gelten für die Stunde davor
            let code = v(h.weather_code, j) ?? 3
            let day = (v(h.is_day, i) ?? 1) == 1
            out.append(HourPoint(time: d, temp: temp, precip: v(h.precipitation, j) ?? 0, prob: v(h.precipitation_probability, j),
                                 cloud: v(h.cloud_cover, i) ?? 0, sun: (v(h.sunshine_duration, j) ?? 0) / 60,
                                 wind: v(h.wind_speed_10m, j) ?? 0, gust: v(h.wind_gusts_10m, j) ?? 0,
                                 windDir: v(h.wind_direction_10m, j) ?? 0, pressure: nil, visibility: nil,
                                 condition: condition(code), icon: icon(code, cloud: v(h.cloud_cover, i) ?? 0, day: day),
                                 source: source))
        }
        return out
    }

    static func condition(_ c: Int) -> String {
        switch c {
        case 95...99: return "thunderstorm"
        case 71...77, 85, 86: return "snow"
        case 66, 67: return "sleet"
        case 45, 48: return "fog"
        case 51...65, 80...82: return "rain"
        default: return "dry"
        }
    }

    static func icon(_ c: Int, cloud: Double, day: Bool) -> String {
        switch condition(c) {
        case "thunderstorm": return "thunderstorm"
        case "snow": return "snow"
        case "sleet": return "sleet"
        case "fog": return "fog"
        case "rain": return "rain"
        default:
            if cloud < 25 { return day ? "clear-day" : "clear-night" }
            if cloud < 75 { return day ? "partly-cloudy-day" : "partly-cloudy-night" }
            return "cloudy"
        }
    }
}

// MARK: - Radar-Daten

struct RadarFrame: Identifiable {
    var id: Date { time }
    let time: Date
    let grid: [[Int]]          // 0,01 mm pro 5 Min., Zeile 0 = Norden
    var issued: Date? = nil
}

struct RadarData {
    let frames: [RadarFrame]
    let corners: [CLLocationCoordinate2D]
    let point: (x: Int, y: Int)?

    /// Niederschlag direkt über dem Ort (3×3 km gemittelt), mm/h
    var nowcast: [NowcastPoint] {
        frames.compactMap { f in
            let rows = f.grid.count
            let cols = f.grid.first?.count ?? 0
            guard rows > 0, cols > 0 else { return nil }
            let cy = min(rows - 1, max(0, point?.y ?? rows / 2))
            let cx = min(cols - 1, max(0, point?.x ?? cols / 2))
            var sum = 0.0, n = 0.0
            for y in max(0, cy - 1)...min(rows - 1, cy + 1) {
                let row = f.grid[y]
                let lo = max(0, cx - 1), hi = min(row.count - 1, cx + 1)
                guard hi >= lo else { continue }
                for x in lo...hi where row[x] >= 0 { sum += Double(row[x]); n += 1 }
            }
            guard n > 0 else { return nil }
            return NowcastPoint(time: f.time, mmPerHour: sum / n / 100 * 12)
        }
    }

    /// Ecken des Rasters (Bright Sky: oben links, unten links, unten rechts, oben rechts)
    var frameCorners: (tl: CLLocationCoordinate2D, tr: CLLocationCoordinate2D, bl: CLLocationCoordinate2D)? {
        guard corners.count >= 4 else { return nil }
        return (corners[0], corners[3], corners[1])
    }
}
