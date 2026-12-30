import Foundation
import MapKit
import ImageIO

/// RainViewer: Radar-Mosaik Europas aus den nationalen Wetterdiensten (Deutschland = DWD-Radar) – wie in der Web-App.
/// Kostenlos ohne Schlüssel; seit 2026 nur die letzten 2 Stunden (10-Min.-Schritte), Farbschema „Universal Blue“.
/// Die Zukunft wird wie in der Web-App aus dem jüngsten Bild und der gemessenen Zugbahn der Regenfelder berechnet.
enum RainViewer {
    struct Frame: Hashable { let time: Date; let path: String }
    struct Index { let host: String; let past: [Frame] }

    private struct Resp: Decodable {
        let host: String?
        let radar: Radar?
        struct Radar: Decodable { let past: [F]? }
        struct F: Decodable { let time: Double; let path: String }
    }

    static let z = 6            // ~1,6 km pro Pixel bei 48° N
    static let cols = 7, rows = 6

    static func load() async -> Index? {
        guard let url = URL(string: "https://api.rainviewer.com/public/weather-maps.json"),
              let res = try? await URLSession.shared.data(from: url),
              let r = try? JSONDecoder().decode(Resp.self, from: res.0) else { return nil }
        let past = (r.radar?.past ?? []).map { Frame(time: Date(timeIntervalSince1970: $0.time), path: $0.path) }
        return past.isEmpty ? nil : Index(host: r.host ?? "https://tilecache.rainviewer.com", past: past.sorted { $0.time < $1.time })
    }

    /// Nordwestecke einer Kachel
    static func corner(x: Int, y: Int, z: Int) -> CLLocationCoordinate2D {
        let n = Double(1 << z)
        return CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * Double(y) / n))) * 180 / .pi, longitude: Double(x) / n * 360 - 180)
    }

    /// Gemessene Zugbahn für das Widget merken (km/h nach Osten/Norden)
    static func saveMotion(east: Double, north: Double) {
        AppGroup.defaults.set([east, north, Date().timeIntervalSince1970], forKey: "rainMotion")
    }
    static func savedMotion() -> (east: Double, north: Double)? {
        guard let a = AppGroup.defaults.array(forKey: "rainMotion") as? [Double], a.count == 3,
              Date().timeIntervalSince1970 - a[2] < 3 * 3600 else { return nil }
        return (a[0], a[1])
    }

    static func tile(lat: Double, lon: Double, z: Int) -> (x: Int, y: Int) {
        let n = Double(1 << z)
        let r = lat * .pi / 180
        return (Int((lon + 180) / 360 * n), Int((1 - log(tan(r) + 1 / cos(r)) / .pi) / 2 * n))
    }

    private static let tiles: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 4
        config.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 96 << 20, diskPath: "RainTiles")
        return URLSession(configuration: config)
    }()

    static func tileData(_ host: String, _ f: Frame, x: Int, y: Int, z: Int = RainViewer.z) async -> CGImage? {
        guard let u = URL(string: "\(host)\(f.path)/256/\(z)/\(x)/\(y)/2/1_1.png") else { return nil }
        var req = URLRequest(url: u); req.timeoutInterval = 20; req.cachePolicy = .returnCacheDataElseLoad
        guard let res = try? await tiles.data(for: req),
              (res.1 as? HTTPURLResponse)?.statusCode == 200,
              let src = CGImageSourceCreateWithData(res.0 as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

/// Ein Radarbild als Kachelraster (Bilder bleiben komprimiert, wenig Speicher)
struct RainMosaicFrame {
    let time: Date
    let tiles: [Int: CGImage]     // Schlüssel: row * cols + col
}

/// Ein Bild zum Zeichnen: grobe Ebene (Europa) + feine Ebene (Zoom 7 um den Ort), mit Deckkraft fürs Überblenden
struct RainLayer {
    let coarse: RainMosaicFrame
    let detail: RainMosaicFrame?
    let alpha: Double
}

struct RainMosaic {
    let x0: Int, y0: Int
    let frames: [RainMosaicFrame]
    /// feine Ebene: Zoom 7, 4 × 4 Kacheln (~840 km) um den Ort, gleiche Zeiten wie `frames`
    var dx0 = 0, dy0 = 0
    var detail: [Date: RainMosaicFrame] = [:]
    static let detailZ = 7, detailN = 4
    /// Zugbewegung der Regenfelder (km/h nach Osten/Norden)
    var east: Double, north: Double
    var measured: Bool
    /// Woher die Zugbahn stammt (für die Prüfung/Anzeige)
    var motionSource = "Wind"

    var rect: MKMapRect {
        let t = MKMapSize.world.width / Double(1 << RainViewer.z)
        return MKMapRect(x: Double(x0) * t, y: Double(y0) * t, width: Double(RainViewer.cols) * t, height: Double(RainViewer.rows) * t)
    }
    var detailRect: MKMapRect {
        let t = MKMapSize.world.width / Double(1 << RainMosaic.detailZ)
        return MKMapRect(x: Double(dx0) * t, y: Double(dy0) * t, width: Double(RainMosaic.detailN) * t, height: Double(RainMosaic.detailN) * t)
    }
    func layer(_ f: RainMosaicFrame, alpha: Double = 1) -> RainLayer { RainLayer(coarse: f, detail: detail[f.time], alpha: alpha) }
    var speed: Double { hypot(east, north) }
    var bearing: Double { (atan2(east, north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }

    /// Verschiebung des jüngsten Bildes in Kartenpunkten nach `minutes`
    func offset(minutes: Double, at c: CLLocationCoordinate2D) -> (x: Double, y: Double) {
        let dLat = north * minutes / 60 / 111.32
        let dLon = east * minutes / 60 / (111.32 * cos(c.latitude * .pi / 180))
        let a = MKMapPoint(c), b = MKMapPoint(CLLocationCoordinate2D(latitude: c.latitude + dLat, longitude: c.longitude + dLon))
        return (b.x - a.x, b.y - a.y)
    }

    /// Lädt alle Bilder rund um den Ort (~2900 × 2500 km) und misst die Zugbahn.
    static func load(_ idx: RainViewer.Index, around c: CLLocationCoordinate2D, windKmh: Double, windFrom: Double,
                     steering: (east: Double, north: Double)? = nil, nowcast: [NowcastPoint] = []) async -> RainMosaic? {
        let z = RainViewer.z, n = 1 << z
        let t = RainViewer.tile(lat: c.latitude, lon: c.longitude, z: z)
        let x0 = min(n - RainViewer.cols, max(0, t.x - RainViewer.cols / 2))
        let y0 = min(n - RainViewer.rows, max(0, t.y - RainViewer.rows / 2))
        let frames: [RainMosaicFrame] = await withTaskGroup(of: (Int, Int, CGImage?).self) { g in
            for (fi, f) in idx.past.enumerated() {
                for r in 0..<RainViewer.rows { for col in 0..<RainViewer.cols {
                    g.addTask { (fi, r * RainViewer.cols + col, await RainViewer.tileData(idx.host, f, x: x0 + col, y: y0 + r)) }
                } }
            }
            var acc = Array(repeating: [Int: CGImage](), count: idx.past.count)
            for await (fi, k, img) in g { if let img { acc[fi][k] = img } }
            return idx.past.enumerated().map { RainMosaicFrame(time: $0.element.time, tiles: acc[$0.offset]) }
        }
        let centerKey = (t.y - y0) * RainViewer.cols + t.x - x0
        let usable = frames.filter { $0.tiles[centerKey] != nil && $0.tiles.count >= RainViewer.cols * RainViewer.rows / 2 }
        guard let last = usable.last else { return nil }

        // Ersatz wie in der Web-App: Windschätzung (Wind kommt aus windFrom → Zug nach +180°)
        let sp = max(0, windKmh * 1.35), br = (windFrom + 180) * .pi / 180
        let fallback: (east: Double, north: Double) = (east: sp * sin(br), north: sp * cos(br))
        var m = RainMosaic(x0: x0, y0: y0, frames: usable, east: fallback.east, north: fallback.north, measured: false)
        m.motionSource = steering == nil ? "Bodenwind" : "Höhenwind 700 hPa"

        // feine Ebene (Zoom 7) um den Ort – schärfer beim Hineinzoomen
        let dz = RainMosaic.detailZ, dn = RainMosaic.detailN
        let td = RainViewer.tile(lat: c.latitude, lon: c.longitude, z: dz)
        m.dx0 = td.x - dn / 2; m.dy0 = td.y - dn / 2
        let dxs = m.dx0, dys = m.dy0
        let wanted = idx.past.filter { f in usable.contains { $0.time == f.time } }
        m.detail = await withTaskGroup(of: (Date, Int, CGImage?).self) { g -> [Date: RainMosaicFrame] in
            for f in wanted {
                for r in 0..<dn { for col in 0..<dn {
                    g.addTask { (f.time, r * dn + col, await RainViewer.tileData(idx.host, f, x: dxs + col, y: dys + r, z: dz)) }
                } }
            }
            var acc: [Date: [Int: CGImage]] = [:]
            for await (t, k, img) in g { if let img { acc[t, default: [:]][k] = img } }
            var out: [Date: RainMosaicFrame] = [:]
            for (t, tiles) in acc where tiles.count == dn * dn { out[t] = RainMosaicFrame(time: t, tiles: tiles) }
            return out
        }

        // Zugbahn: mehrere Bildpaare messen, mit Höhenwind und DWD-Nowcast gegenprüfen
        let cx = min(RainViewer.cols - 3, max(0, t.x - x0 - 1)), cy = min(RainViewer.rows - 3, max(0, t.y - y0 - 1))
        let n6 = Double(1 << z) * 256, rlat = c.latitude * .pi / 180
        let gx = (c.longitude + 180) / 360 * n6, gy = (1 - log(tan(rlat) + 1 / cos(rlat)) / .pi) / 2 * n6
        let loc = (x: gx - Double((x0 + cx) * 256), y: gy - Double((y0 + cy) * 256))
        let pick = Motion.choose(usable, cx: cx, cy: cy, lat: c.latitude, loc: loc, steering: steering,
                                 fallback: fallback, nowcast: nowcast)
        m.east = pick.east; m.north = pick.north; m.measured = pick.measured; m.motionSource = pick.source
        return m
    }
}

/// Zugbahn-Messung per Kreuzkorrelation, mit Plausibilitätsprüfung
enum Motion {
    typealias V = (east: Double, north: Double)

    /// Mittelwert abziehen – sonst gewinnt bei großflächigem Regen immer „keine Verschiebung“
    static func centered(_ f: [Float]) -> [Float] {
        let m = f.reduce(0, +) / Float(max(1, f.count))
        return f.map { $0 - m }
    }

    /// Misst die Bewegung zwischen mehreren Bildpaaren (je ~30 Min. Abstand) und nimmt den Median
    static func measure(_ frames: [RainMosaicFrame], cx: Int, cy: Int, lat: Double) -> (v: V, ncc: Double, spread: Double, pairs: Int)? {
        let fields = frames.suffix(7).compactMap { f -> (Date, [Float])? in
            guard let r = field(f, cx: cx, cy: cy), r.rain > 0.005 else { return nil }
            return (f.time, centered(r.f))
        }
        guard fields.count >= 2 else { return nil }
        let pxKm = 2.44601 * cos(lat * .pi / 180)
        var vs: [V] = [], nccs: [Double] = []
        for i in 0..<fields.count {
            guard let j = fields.indices.last(where: { fields[$0].0.timeIntervalSince(fields[i].0) <= 2400 }),
                  fields[j].0.timeIntervalSince(fields[i].0) >= 1200 else { continue }
            let s = shift(fields[i].1, fields[j].1, 768)
            let dtH = fields[j].0.timeIntervalSince(fields[i].0) / 3600
            let v = (east: s.sx * pxKm / dtH, north: -s.sy * pxKm / dtH)
            guard s.ncc >= 0.25, hypot(v.east, v.north) <= 160 else { continue }
            vs.append(v); nccs.append(s.ncc)
        }
        guard !vs.isEmpty else { return nil }
        func med(_ a: [Double]) -> Double { let s = a.sorted(); return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2 }
        let v = (east: med(vs.map(\.east)), north: med(vs.map(\.north)))
        let spread = med(vs.map { hypot($0.east - v.east, $0.north - v.north) })
        return (v, med(nccs), spread, vs.count)
    }

    /// Wählt die Zugbahn, die am besten zur DWD-Vorhersage für den Ort passt:
    /// Für jeden Kandidaten wird das jüngste Bild rückwärts entlang der Bahn abgetastet
    /// (was in t Minuten über dem Ort ist, liegt jetzt um v·t stromaufwärts) und mit dem DWD-Nowcast verglichen.
    static func choose(_ frames: [RainMosaicFrame], cx: Int, cy: Int, lat: Double, loc: (x: Double, y: Double),
                       steering: V?, fallback: V, nowcast: [NowcastPoint]) -> (east: Double, north: Double, measured: Bool, source: String) {
        struct Cand { let v: V; let name: String; let measured: Bool; let prior: Double; var score = 0.0 }
        let meas = measure(frames, cx: cx, cy: cy, lat: lat)
        var cands: [Cand] = []
        if let m = meas {
            // verlässlich, wenn die Paare zusammenpassen
            let good = m.pairs >= 2 && m.spread <= max(8, 0.35 * hypot(m.v.east, m.v.north))
            cands.append(Cand(v: m.v, name: "Radarmessung", measured: true, prior: good ? 0.06 : 0.02))
            if let st = steering {
                let mix: V = (east: (m.v.east + st.east) / 2, north: (m.v.north + st.north) / 2)
                cands.append(Cand(v: mix, name: "Radar + Höhenwind", measured: true, prior: 0.03))
            }
        }
        let base: V = steering ?? fallback
        cands.append(Cand(v: base, name: steering == nil ? "Bodenwind" : "Höhenwind 700 hPa", measured: false, prior: 0.01))
        if steering != nil { cands.append(Cand(v: fallback, name: "Bodenwind", measured: false, prior: 0)) }

        // Radar-Messung mit sehr wenig Bewegung bei kräftigem Höhenwind ist meist ein Messfehler
        if let st = steering, hypot(st.east, st.north) >= 20 {
            let lim = 0.25 * hypot(st.east, st.north)
            cands.removeAll { $0.name == "Radarmessung" && hypot($0.v.east, $0.v.north) < lim }
        }

        guard let last = frames.last, let f = field(last, cx: cx, cy: cy)?.f else {
            let c = cands.max { $0.prior < $1.prior } ?? Cand(v: base, name: "Wind", measured: false, prior: 0)
            return (c.v.east, c.v.north, c.measured, c.name)
        }
        let pxKm = 2.44601 * cos(lat * .pi / 180)
        let fut = nowcast.filter { $0.time > last.time.addingTimeInterval(240) && $0.time <= last.time.addingTimeInterval(7200) }
        func wet(_ v: V, _ mins: Double) -> Bool {
            let h = mins / 60
            let x = Int((loc.x - v.east * h / pxKm).rounded()), y = Int((loc.y + v.north * h / pxKm).rounded())
            var n = 0
            for dy in -1...1 { for dx in -1...1 {
                let xx = x + dx, yy = y + dy
                if xx >= 0, yy >= 0, xx < 768, yy < 768, f[yy * 768 + xx] > 0 { n += 1 }
            } }
            return n >= 3
        }
        let scored: [Cand] = cands.map { c in
            var c = c
            if fut.isEmpty { c.score = c.prior } else {
                let expected = fut.map { $0.mmPerHour >= Rain.limit }
                let predicted = fut.map { wet(c.v, $0.time.timeIntervalSince(last.time) / 60) }
                c.score = Rain.skill(expected, predicted) + c.prior
            }
            return c
        }
        let best = scored.max { $0.score < $1.score }!
        return (best.v.east, best.v.north, best.measured, best.name)
    }

    static func field(_ f: RainMosaicFrame, cx: Int, cy: Int) -> (f: [Float], rain: Double)? {
        let size = 768
        var px = [UInt8](repeating: 0, count: size * size * 4)
        var loaded = 0
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            for dy in 0..<3 { for dx in 0..<3 {
                guard let img = f.tiles[(cy + dy) * RainViewer.cols + cx + dx] else { continue }
                ctx.draw(img, in: CGRect(x: dx * 256, y: (2 - dy) * 256, width: 256, height: 256))
                loaded += 1
            } }
            return true
        }
        guard ok, loaded == 9 else { return nil }
        var out = [Float](repeating: 0, count: size * size)
        var rain = 0
        for i in 0..<(size * size) {
            let a = px[i * 4 + 3]
            if a < 40 { continue }
            let k = 255 / Float(a)   // Vormultiplikation rückgängig
            let lum = (0.299 * Float(px[i * 4]) * k + 0.587 * Float(px[i * 4 + 1]) * k + 0.114 * Float(px[i * 4 + 2]) * k) / 255
            out[i] = 0.6 + 0.4 * (1 - min(1, lum))
            rain += 1
        }
        return (out, Double(rain) / Double(size * size))
    }

    static func pool(_ f: [Float], _ w: Int, _ k: Int) -> [Float] {
        let nw = w / k
        var o = [Float](repeating: 0, count: nw * nw)
        let inv = 1 / Float(k * k)
        for y in 0..<nw { for x in 0..<nw {
            var s: Float = 0
            for j in 0..<k { let row = (y * k + j) * w + x * k; for i in 0..<k { s += f[row + i] } }
            o[y * nw + x] = s * inv
        } }
        return o
    }

    static func corr(_ A: [Float], _ B: [Float], _ w: Int, _ sx: Int, _ sy: Int) -> Float {
        let x0 = max(0, -sx), x1 = min(w, w - sx), y0 = max(0, -sy), y1 = min(w, w - sy)
        guard x1 > x0, y1 > y0 else { return 0 }
        var s: Float = 0
        A.withUnsafeBufferPointer { a in B.withUnsafeBufferPointer { b in
            for y in y0..<y1 {
                let ia = y * w, ib = (y + sy) * w + sx
                for x in x0..<x1 { s += a[ia + x] * b[ib + x] }
            }
        } }
        return s / Float((x1 - x0) * (y1 - y0))
    }

    static func ncc(_ A: [Float], _ B: [Float], _ w: Int, _ sx: Int, _ sy: Int) -> Double {
        let x0 = max(0, -sx), x1 = min(w, w - sx), y0 = max(0, -sy), y1 = min(w, w - sy)
        var s: Double = 0, ea: Double = 0, eb: Double = 0
        if x1 > x0, y1 > y0 {
            for y in y0..<y1 {
                let ia = y * w, ib = (y + sy) * w + sx
                for x in x0..<x1 { let a = Double(A[ia + x]), b = Double(B[ib + x]); s += a * b; ea += a * a; eb += b * b }
            }
        }
        return ea > 0 && eb > 0 ? s / sqrt(ea * eb) : 0
    }

    static func refine(_ A: [Float], _ B: [Float], _ w: Int, _ cx: Int, _ cy: Int, _ r: Int) -> (sx: Int, sy: Int) {
        var best: (v: Float, sx: Int, sy: Int) = (-1, cx, cy)
        for sy in (cy - r)...(cy + r) { for sx in (cx - r)...(cx + r) {
            let v = corr(A, B, w, sx, sy)
            if v > best.v { best = (v, sx, sy) }
        } }
        return (best.sx, best.sy)
    }

    /// Verschiebung (Pixel, Teilpixel) der Regenfelder von A nach B
    static func shift(_ A: [Float], _ B: [Float], _ w: Int) -> (sx: Double, sy: Double, ncc: Double) {
        let A4 = pool(A, w, 4), B4 = pool(B, w, 4)
        var best = refine(A4, B4, w / 4, 0, 0, 12)
        best = refine(pool(A, w, 2), pool(B, w, 2), w / 2, best.sx * 2, best.sy * 2, 2)
        best = refine(A, B, w, best.sx * 2, best.sy * 2, 2)
        let c0 = corr(A, B, w, best.sx, best.sy)
        func sub(_ m: Float, _ p: Float) -> Double {
            let d = m - 2 * c0 + p
            return d < 0 ? Double(max(-0.5, min(0.5, 0.5 * (m - p) / d))) : 0
        }
        let fx = sub(corr(A, B, w, best.sx - 1, best.sy), corr(A, B, w, best.sx + 1, best.sy))
        let fy = sub(corr(A, B, w, best.sx, best.sy - 1), corr(A, B, w, best.sx, best.sy + 1))
        return (Double(best.sx) + fx, Double(best.sy) + fy, ncc(A, B, w, best.sx, best.sy))
    }
}

/// Höhenwind in ~3 km (700 hPa): danach ziehen Schauer und Regenfelder meist (Open-Meteo, frei, ohne Konto)
enum Steering {
    private struct Resp: Decodable {
        let hourly: H?
        struct H: Decodable {
            let time: [String]?
            let wind_speed_700hPa: [Double?]?
            let wind_direction_700hPa: [Double?]?
        }
    }

    /// Zugrichtung in km/h nach Osten/Norden für die aktuelle Stunde
    static func load(lat: Double, lon: Double) async -> (east: Double, north: Double)? {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [.init(name: "latitude", value: String(lat)), .init(name: "longitude", value: String(lon)),
                        .init(name: "hourly", value: "wind_speed_700hPa,wind_direction_700hPa"),
                        .init(name: "forecast_days", value: "1"), .init(name: "timezone", value: "GMT")]
        guard let url = c.url, let res = try? await URLSession.shared.data(from: url),
              let h = (try? JSONDecoder().decode(Resp.self, from: res.0))?.hourly,
              let sp = h.wind_speed_700hPa, let dir = h.wind_direction_700hPa else { return nil }
        let i = min(sp.count - 1, max(0, Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "GMT")!, from: Date()).hour ?? 0))
        guard i >= 0, i < dir.count, let v = sp[i], let d = dir[i] else { return nil }
        let to = (d + 180) * .pi / 180
        return (v * sin(to), v * cos(to))
    }
}

/// Lokales DWD-Raster. Gültigkeit und Ausgabezeit sind getrennte Zeitpunkte.
struct LocalRadar {
    let time: Date
    let issued: Date
    let image: CGImage
    let corners: [CLLocationCoordinate2D]
    let arrows: [(CGPoint, CGPoint)]

    static func make(_ data: RadarData) -> [LocalRadar] {
        guard data.frameCorners != nil else { return [] }
        return data.frames.enumerated().compactMap { i, frame in
            let rows = frame.grid
            guard let w = rows.first?.count, w > 0, rows.allSatisfy({ $0.count == w }),
                  let issued = frame.issued else { return nil }
            var pixels = [UInt8]()
            pixels.reserveCapacity(w * rows.count * 4)
            for row in rows {
                for value in row {
                    let color: [UInt8]
                    switch value {
                    case ..<0: color = [140,140,140,120]
                    case 0: color = [0,0,0,0]
                    case 1...3: color = [140,210,245,180]
                    case 4...16: color = [40,150,235,215]
                    case 17...49: color = [15,70,180,235]
                    case 50...124: color = [255,200,60,245]
                    case 125...249: color = [230,50,40,255]
                    default: color = [240,60,200,255]
                    }
                    pixels += color
                }
            }
            guard let provider = CGDataProvider(data: Data(pixels) as CFData),
                  let image = CGImage(width: w, height: rows.count, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
            var arrows: [(CGPoint, CGPoint)] = []
            if i+2 < data.frames.count {
                let next = data.frames[i+2]
                if next.time.timeIntervalSince(frame.time) == 600 {
                    arrows = Rain.tracks(rows, next.grid)
                }
            }
            return LocalRadar(time: frame.time, issued: issued, image: image, corners: data.corners, arrows: arrows)
        }
    }
}
