import Foundation
import Compression

/// Direkter Abruf der DWD-Punktvorhersage MOSMIX_L (Ausfallsicherung, falls Bright Sky nicht erreichbar ist).
/// Datei: KMZ (ZIP mit einer KML-Datei), ca. 100 Elemente, 240 Stunden.
enum MOSMIX {
    static func url(_ id: String) -> URL {
        URL(string: "https://opendata.dwd.de/weather/local_forecasts/mos/MOSMIX_L/single_stations/\(id)/kml/MOSMIX_L_LATEST_\(id).kmz")!
    }

    static func forecast(station id: String, lat: Double, lon: Double) async throws -> [HourPoint] {
        var req = URLRequest(url: url(id))
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
        guard let kml = unzipFirst(data) else { throw URLError(.cannotDecodeContentData) }
        return parse(kml: kml, lat: lat, lon: lon)
    }

    /// Erste Datei aus einem ZIP lesen (über das Inhaltsverzeichnis am Ende der Datei)
    static func unzipFirst(_ d: Data) -> Data? {
        let b = [UInt8](d)
        guard b.count > 22 else { return nil }
        func u16(_ i: Int) -> Int { Int(b[i]) | (Int(b[i + 1]) << 8) }
        func u32(_ i: Int) -> Int { u16(i) | (u16(i + 2) << 16) }
        var e = b.count - 22
        while e >= 0 && u32(e) != 0x06054b50 { e -= 1 }
        guard e >= 0 else { return nil }
        let cd = u32(e + 16)
        guard cd + 46 <= b.count, u32(cd) == 0x02014b50 else { return nil }
        let method = u16(cd + 10), csize = u32(cd + 20), usize = u32(cd + 24), lho = u32(cd + 42)
        guard lho + 30 <= b.count, u32(lho) == 0x04034b50 else { return nil }
        let start = lho + 30 + u16(lho + 26) + u16(lho + 28)
        guard start + csize <= b.count else { return nil }
        let comp = Array(b[start..<(start + csize)])
        if method == 0 { return Data(comp) }
        guard method == 8, usize > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: usize)
        let n = compression_decode_buffer(&out, usize, comp, comp.count, nil, COMPRESSION_ZLIB)
        return n > 0 ? Data(out[0..<n]) : nil
    }

    private final class KML: NSObject, XMLParserDelegate {
        var times: [Date] = []
        var values: [String: [Double?]] = [:]
        private var text = ""
        private var element: String?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes a: [String: String] = [:]) {
            text = ""
            if name.hasSuffix("Forecast") { element = a["dwd:elementName"] ?? a["elementName"] }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
            if name.hasSuffix("TimeStep") {
                if let d = Fmt.parse(text.trimmingCharacters(in: .whitespacesAndNewlines)) { times.append(d) }
            } else if name.hasSuffix("value"), let el = element {
                values[el] = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map { Double($0) }
                element = nil
            }
        }
    }

    static func parse(kml: Data, lat: Double, lon: Double) -> [HourPoint] {
        let k = KML()
        let p = XMLParser(data: kml)
        p.delegate = k
        p.parse()
        func v(_ key: String, _ i: Int) -> Double? {
            guard let a = k.values[key], i < a.count else { return nil }
            return a[i]
        }
        let n = k.times.count
        return (0..<n).map { i in
            let j = min(i + 1, n - 1)        // Summen gelten für die Stunde vor dem Zeitstempel
            let t = k.times[i]
            let cloud = v("N", i) ?? 50
            let ww = Int(v("ww", j) ?? 0)
            let cond = condition(ww)
            let day = Sun.elevation(lat: lat, lon: lon, date: t) > -0.8
            return HourPoint(time: t, temp: (v("TTT", i) ?? 273.15) - 273.15, precip: max(0, v("RR1c", j) ?? 0),
                             prob: v("R101", j), cloud: cloud, sun: (v("SunD1", j) ?? 0) / 60,
                             wind: (v("FF", j) ?? 0) * 3.6, gust: (v("FX1", j) ?? 0) * 3.6, windDir: v("DD", j) ?? 0,
                             pressure: v("PPPP", i).map { $0 / 100 }, visibility: v("VV", i),
                             condition: cond, icon: icon(cond, cloud: cloud, day: day), source: .mosmix)
        }
    }

    /// Wetterschlüssel ww (WMO) → Zustand
    static func condition(_ ww: Int) -> String {
        switch ww {
        case 95...99: return "thunderstorm"
        case 70...79, 85, 86: return "snow"
        case 66...69, 83, 84: return "sleet"
        case 40...49: return "fog"
        case 50...65, 80...82: return "rain"
        default: return "dry"
        }
    }

    static func icon(_ cond: String, cloud: Double, day: Bool) -> String {
        switch cond {
        case "thunderstorm", "snow", "sleet", "fog", "rain": return cond
        default:
            if cloud < 25 { return day ? "clear-day" : "clear-night" }
            if cloud < 75 { return day ? "partly-cloudy-day" : "partly-cloudy-night" }
            return "cloudy"
        }
    }
}

/// Sonnenstand (für Tag/Nacht ohne Netz)
enum Sun {
    static func elevation(lat: Double, lon: Double, date: Date) -> Double {
        let rad = Double.pi / 180
        let d = date.timeIntervalSince1970 / 86400 + 2440587.5 - 2451545.0
        let g = (357.529 + 0.98560028 * d) * rad
        let q = 280.459 + 0.98564736 * d
        let L = (q + 1.915 * sin(g) + 0.020 * sin(2 * g)) * rad
        let e = (23.439 - 0.00000036 * d) * rad
        let ra = atan2(cos(e) * sin(L), cos(L))
        let dec = asin(sin(e) * sin(L))
        let gmst = (18.697374558 + 24.06570982441908 * d).truncatingRemainder(dividingBy: 24)
        let lha = gmst * 15 * rad + lon * rad - ra
        let el = asin(sin(lat * rad) * sin(dec) + cos(lat * rad) * cos(dec) * cos(lha))
        return el / rad
    }

    static func isNight(lat: Double, lon: Double, date: Date = Date()) -> Bool { elevation(lat: lat, lon: lon, date: date) < -0.8 }
}
