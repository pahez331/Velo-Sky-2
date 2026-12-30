import Foundation
import MapKit
import CoreGraphics

/// Großwetterlage über Europa aus dem DWD-Modell ICON (über Open-Meteo, ein Abruf für ein Punktgitter):
/// Wind in Wolkenhöhe (700 hPa), Luftdruck auf Meereshöhe, Bewölkung – stündlich für die nächsten Stunden.
struct SynopticField {
    let lats: [Double]          // von Nord nach Süd
    let lons: [Double]          // von West nach Ost
    let times: [Date]
    /// [Zeit][Zeile][Spalte]
    let u: [[[Double]]]         // m/s nach Osten
    let v: [[[Double]]]         // m/s nach Norden
    let pressure: [[[Double]]]  // hPa
    let cloud: [[[Double]]]     // %

    private func ti(_ t: Date) -> (Int, Int, Double) {
        guard let first = times.first, times.count > 1 else { return (0, 0, 0) }
        let f = max(0, min(Double(times.count - 1), t.timeIntervalSince(first) / 3600))
        let a = Int(f), b = min(a + 1, times.count - 1)
        return (a, b, f - Double(a))
    }

    /// Bilineare Interpolation im Gitter + linear in der Zeit
    func value(_ g: [[[Double]]], lat: Double, lon: Double, time: Date) -> Double {
        guard !g.isEmpty, lats.count > 1, lons.count > 1 else { return 0 }
        let (a, b, ft) = ti(time)
        let fy = max(0, min(Double(lats.count - 1), (lats[0] - lat) / (lats[0] - lats[lats.count - 1]) * Double(lats.count - 1)))
        let fx = max(0, min(Double(lons.count - 1), (lon - lons[0]) / (lons[lons.count - 1] - lons[0]) * Double(lons.count - 1)))
        let y0 = Int(fy), x0 = Int(fx), y1 = min(y0 + 1, lats.count - 1), x1 = min(x0 + 1, lons.count - 1)
        let dy = fy - Double(y0), dx = fx - Double(x0)
        func at(_ k: Int) -> Double {
            let s = g[k]
            let top = s[y0][x0] * (1 - dx) + s[y0][x1] * dx
            let bot = s[y1][x0] * (1 - dx) + s[y1][x1] * dx
            return top * (1 - dy) + bot * dy
        }
        return at(a) * (1 - ft) + at(b) * ft
    }

    /// Hoch- und Tiefdruckzentren zu einem Zeitpunkt (lokale Extremwerte im Gitter, verfeinert)
    func centers(at time: Date) -> [PressureCenter] {
        let (a, b, ft) = ti(time)
        guard pressure.indices.contains(a) else { return [] }
        let rows = lats.count, cols = lons.count
        var p = Array(repeating: Array(repeating: 0.0, count: cols), count: rows)
        for y in 0..<rows { for x in 0..<cols { p[y][x] = pressure[a][y][x] * (1 - ft) + pressure[b][y][x] * ft } }
        var out: [PressureCenter] = []
        for y in 1..<(rows - 1) { for x in 1..<(cols - 1) {
            let c = p[y][x]
            var isMax = true, isMin = true
            for yy in (y - 1)...(y + 1) { for xx in (x - 1)...(x + 1) where !(yy == y && xx == x) {
                if p[yy][xx] >= c { isMax = false }
                if p[yy][xx] <= c { isMin = false }
            } }
            guard (isMax && c >= 1018) || (isMin && c <= 1010) else { continue }
            // Lage mit einer Parabel zwischen den Nachbarn verfeinern
            func refine(_ l: Double, _ m: Double, _ r: Double) -> Double {
                let d = l - 2 * m + r
                return abs(d) < 1e-6 ? 0 : max(-0.5, min(0.5, 0.5 * (l - r) / d))
            }
            let ox = refine(p[y][x - 1], c, p[y][x + 1]), oy = refine(p[y - 1][x], c, p[y + 1][x])
            let lat = lats[y] + oy * (lats[1] - lats[0]), lon = lons[x] + ox * (lons[1] - lons[0])
            out.append(PressureCenter(high: isMax, hPa: Int(c.rounded()),
                                      coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon)))
        } }
        return out
    }

    // MARK: Abruf

    private struct Loc: Decodable { let hourly: Hourly? }
    private struct Hourly: Decodable {
        let time: [String]
        let wind_speed_700hPa: [Double?]?
        let wind_direction_700hPa: [Double?]?
        let pressure_msl: [Double?]?
        let cloud_cover: [Double?]?
    }

    /// Europa: 36–68° N, 12° W – 32° O
    static let north = 68.0, south = 36.0, west = -12.0, east = 32.0

    static func load(hours: Int = 13) async -> SynopticField? {
        let rows = 11, cols = 12
        let lats = (0..<rows).map { north - Double($0) * (north - south) / Double(rows - 1) }
        let lons = (0..<cols).map { west + Double($0) * (east - west) / Double(cols - 1) }
        var la: [String] = [], lo: [String] = []
        for y in lats { for x in lons { la.append(String(format: "%.2f", y)); lo.append(String(format: "%.2f", x)) } }
        for model in ["dwd_icon_seamless", "best_match"] {
            var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
            c.queryItems = [
                .init(name: "latitude", value: la.joined(separator: ",")),
                .init(name: "longitude", value: lo.joined(separator: ",")),
                .init(name: "hourly", value: "wind_speed_700hPa,wind_direction_700hPa,pressure_msl,cloud_cover"),
                .init(name: "models", value: model),
                .init(name: "wind_speed_unit", value: "ms"),
                .init(name: "forecast_hours", value: String(hours)),
                .init(name: "timezone", value: "GMT")
            ]
            guard let url = c.url, let res = try? await URLSession.shared.data(from: url),
                  let locs = try? JSONDecoder().decode([Loc].self, from: res.0), locs.count == rows * cols,
                  let t0 = locs.first?.hourly?.time else { continue }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT"); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            let times = t0.compactMap { f.date(from: $0) }
            let nt = times.count
            guard nt > 1 else { continue }
            var U = Array(repeating: Array(repeating: Array(repeating: 0.0, count: cols), count: rows), count: nt)
            var V = U, P = U, C = U
            for (k, l) in locs.enumerated() {
                let y = k / cols, x = k % cols
                guard let h = l.hourly else { continue }
                for t in 0..<nt {
                    let sp = (h.wind_speed_700hPa?[safe: t] ?? nil) ?? 0
                    let dir = (h.wind_direction_700hPa?[safe: t] ?? nil) ?? 0
                    // Richtung = woher der Wind kommt → Bewegung in Gegenrichtung
                    let r = dir * .pi / 180
                    U[t][y][x] = -sp * sin(r)
                    V[t][y][x] = -sp * cos(r)
                    P[t][y][x] = (h.pressure_msl?[safe: t] ?? nil) ?? 1013
                    C[t][y][x] = (h.cloud_cover?[safe: t] ?? nil) ?? 50
                }
            }
            return SynopticField(lats: lats, lons: lons, times: times, u: U, v: V, pressure: P, cloud: C)
        }
        return nil
    }
}

struct PressureCenter: Hashable {
    let high: Bool
    let hPa: Int
    let coordinate: CLLocationCoordinate2D
    static func == (a: PressureCenter, b: PressureCenter) -> Bool {
        a.high == b.high && a.hPa == b.hPa && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
    }
    func hash(into h: inout Hasher) { h.combine(high); h.combine(hPa); h.combine(coordinate.latitude); h.combine(coordinate.longitude) }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Wolkenvorhersage: Satellitenbild mit dem Höhenwind verschieben und mit der Zeit in die Modell-Bewölkung überblenden
enum CloudForecaster {
    static func make(base: CloudFrame, rect: MKMapRect, field: SynopticField, until: Date, step: TimeInterval = 30 * 60) -> [CloudFrame] {
        let W = 420
        let H = max(40, Int(Double(W) * rect.height / rect.width))
        guard var cur = rgba(base.image, W, H) else { return [] }
        // Breite/Länge je Pixelspalte/-zeile (Mercator: Länge hängt nur an x, Breite nur an y)
        let lonX = (0..<W).map { MKMapPoint(x: rect.minX + (Double($0) + 0.5) * rect.width / Double(W), y: rect.midY).coordinate.longitude }
        let latY = (0..<H).map { MKMapPoint(x: rect.midX, y: rect.minY + (Double($0) + 0.5) * rect.height / Double(H)).coordinate.latitude }
        let mpPerPx = rect.width / Double(W)
        var out: [CloudFrame] = []
        var t = base.time
        let sub: TimeInterval = 15 * 60
        let cs = 8                                   // Windfeld auf grobem Raster (alle 8 Pixel)
        let gw = W / cs + 2, gh = H / cs + 2
        while t < until {
            let next = t.addingTimeInterval(step)
            var tt = t
            while tt < next {
                // Verschiebung in Pixeln für einen Teilschritt
                var gx = Array(repeating: 0.0, count: gw * gh), gy = gx
                for j in 0..<gh { for i in 0..<gw {
                    let x = min(W - 1, i * cs), y = min(H - 1, j * cs)
                    let lat = latY[y], lon = lonX[x]
                    let m = MKMetersPerMapPointAtLatitude(lat) * mpPerPx       // Meter pro Pixel
                    gx[j * gw + i] = field.value(field.u, lat: lat, lon: lon, time: tt) * sub / m
                    gy[j * gw + i] = -field.value(field.v, lat: lat, lon: lon, time: tt) * sub / m
                } }
                var nxt = [UInt8](repeating: 0, count: W * H * 4)
                for y in 0..<H {
                    let j = min(gh - 1, y / cs)
                    for x in 0..<W {
                        let i = min(gw - 1, x / cs)
                        let sx = Int((Double(x) - gx[j * gw + i]).rounded()), sy = Int((Double(y) - gy[j * gw + i]).rounded())
                        let o = (y * W + x) * 4
                        if sx >= 0, sx < W, sy >= 0, sy < H {
                            let s = (sy * W + sx) * 4
                            nxt[o] = cur[s]; nxt[o + 1] = cur[s + 1]; nxt[o + 2] = cur[s + 2]; nxt[o + 3] = cur[s + 3]
                        } else {
                            nxt[o] = cur[o]; nxt[o + 1] = cur[o + 1]; nxt[o + 2] = cur[o + 2]; nxt[o + 3] = cur[o + 3]
                        }
                    }
                }
                cur = nxt
                tt = tt.addingTimeInterval(sub)
            }
            t = next
            // Überblenden zur Modell-Bewölkung: nach 6 h ganz Modell (Wolken entstehen/lösen sich auf)
            let w = min(1, t.timeIntervalSince(base.time) / (6 * 3600))
            var img = cur
            if w > 0 {
                for y in 0..<H { for x in 0..<W {
                    let c = field.value(field.cloud, lat: latY[y], lon: lonX[x], time: t) / 100
                    let o = (y * W + x) * 4
                    for k in 0..<3 {
                        let a = Double(img[o + k])
                        let model = a * (1 - c * 0.85) + 235 * c * 0.85     // Boden durchscheinend, Wolken weiß
                        img[o + k] = UInt8(max(0, min(255, a * (1 - w) + model * w)))
                    }
                } }
            }
            if let cg = image(img, W, H) { out.append(CloudFrame(time: t, image: cg)) }
        }
        return out
    }

    private static func rgba(_ img: CGImage, _ w: Int, _ h: Int) -> [UInt8]? {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? px : nil
    }

    private static func image(_ px: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
