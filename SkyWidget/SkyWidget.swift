import WidgetKit
import SwiftUI
import CoreLocation
import MapKit

// Widgets ohne Konfigurationsdialog: je Anzeige ein eigenes Widget in der Galerie.
// Sie laden die DWD-Daten selbst und brauchen keine Verbindung zur App.

struct SkyEntry: TimelineEntry {
    let date: Date
    let days: [DayPoint]
    let place: String
    let threshold: Int
    let now: HourPoint?
    let message: String?
    var radar: UIImage? = nil
    var radarTime: Date? = nil
    /// DWD-Radar direkt über dem Ort (5-Min.-Schritte, bis +2 h)
    var nowcast: [NowcastPoint] = []
    /// Messung der nächsten DWD-Station
    var current: CurrentWeather? = nil
    /// Wann die Daten geladen wurden
    var fetched = Date()
}

enum WidgetData {
    static func location() -> (Double, Double, SharedState) {
        let s = Shared.read()
        let lm = CLLocationManager()
        if lm.isAuthorizedForWidgetUpdates, let loc = lm.location, loc.timestamp.timeIntervalSinceNow > -6 * 3600 {
            return (loc.coordinate.latitude, loc.coordinate.longitude, s)
        }
        return (s.lat, s.lon, s)
    }

    static func entry(withTrend: Bool) async -> SkyEntry {
        let (lat, lon, s) = location()
        do {
            async let rd = try? DWD.radar(lat: lat, lon: lon, distance: 5_000)
            async let cur = try? DWD.current(lat: lat, lon: lon)
            let f = try await DWD.forecast(lat: lat, lon: lon)
            // gleicher Abgleich mit dem Radar wie in der App
            let nowcast = (await rd)?.nowcast ?? []
            let blended = Blend.apply(f.hours, nowcast: nowcast)
            var hours = blended
            if withTrend, let last = hours.last?.time {
                hours += await ECMWF.forecast(lat: lat, lon: lon).filter { $0.time > last }
            }
            let start = Fmt.calendar.dateInterval(of: .hour, for: Date())?.start ?? Date()
            var e = SkyEntry(date: Date(), days: hours.groupedByDay(limit: 15), place: s.place, threshold: s.threshold,
                             now: blended.first { $0.time >= start }, message: nil)
            e.nowcast = nowcast
            e.current = (await cur)?.0
            return e
        } catch {
            return SkyEntry(date: Date(), days: [], place: s.place, threshold: s.threshold, now: nil, message: "Keine Verbindung zum DWD")
        }
    }
}

// MARK: - Matrix-Widgets

struct MatrixProvider: TimelineProvider {
    func placeholder(in context: Context) -> SkyEntry {
        SkyEntry(date: Date(), days: [], place: "Berlin", threshold: 20, now: nil, message: "Lade …")
    }
    func getSnapshot(in context: Context, completion: @escaping (SkyEntry) -> Void) {
        Task { completion(await WidgetData.entry(withTrend: context.family == .systemLarge)) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SkyEntry>) -> Void) {
        Task {
            let e = await WidgetData.entry(withTrend: context.family == .systemLarge)
            completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(e.days.isEmpty ? 600 : 1800))))
        }
    }
}

/// Matrix, die den verfügbaren Platz mit so vielen Tagen wie möglich füllt
struct FillingMatrix: View {
    let days: [DayPoint]
    let param: WxParam
    let threshold: Int
    var numbers = true

    var body: some View {
        GeometryReader { g in
            let cell = floor(g.size.width / 27.1 * 10) / 10
            let axisH = max(8, cell * 0.78) + 5
            let rows = max(1, min(days.count, Int((g.size.height - axisH) / cell)))
            MatrixGrid(days: Array(days.prefix(rows)), param: param, numbers: numbers && cell >= 9,
                       threshold: threshold, cell: cell, bottomAxis: false)
                .frame(width: g.size.width, alignment: .topLeading)
        }
    }
}

struct WidgetHeader: View {
    let entry: SkyEntry
    let title: String
    var body: some View {
        HStack(spacing: 5) {
            if let n = entry.now {
                Image(systemName: WxIcon.symbol(n.icon, condition: n.condition)).symbolRenderingMode(.multicolor)
                    .font(.system(size: 13))
                Text(Fmt.temp(n.temp)).font(.system(size: 14, weight: .bold))
            }
            Text(entry.place).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.dim)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .foregroundStyle(.white)
    }
}

struct MatrixWidgetView: View {
    let entry: SkyEntry
    let param: WxParam

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeader(entry: entry, title: param.title)
            if entry.days.isEmpty {
                Spacer()
                Text(entry.message ?? "Lade …").font(.system(size: 13)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity)
                Spacer()
            } else {
                FillingMatrix(days: entry.days, param: param, threshold: entry.threshold)
            }
        }
        .padding(12)
        .containerBackground(for: .widget) { Color(hex: 0x335676) }
    }
}

// MARK: - Matrix + Radar

struct ComboProvider: TimelineProvider {
    func placeholder(in context: Context) -> SkyEntry {
        SkyEntry(date: Date(), days: [], place: "Berlin", threshold: 20, now: nil, message: "Lade …")
    }
    func getSnapshot(in context: Context, completion: @escaping (SkyEntry) -> Void) {
        Task { completion(await entries(context).first ?? placeholder(in: context)) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SkyEntry>) -> Void) {
        Task {
            let list = await entries(context)
            completion(Timeline(entries: list, policy: .after(Date().addingTimeInterval(list.first?.days.isEmpty == false ? 1800 : 600))))
        }
    }

    /// Ein Eintrag je Viertelstunde (jetzt … +60 Min.): gleiches Regenradar wie in der App (RainViewer),
    /// für die Zukunft das jüngste Bild entlang der Zugbahn verschoben
    private func entries(_ context: Context) async -> [SkyEntry] {
        let base = await WidgetData.entry(withTrend: false)
        let (lat, lon, _) = WidgetData.location()
        let size = radarSize(context)
        let center = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        guard let snap = await snapshot(lat: lat, lon: lon, size: size) else { return [base] }
        if let data = try? await DWD.radar(lat: lat, lon: lon, distance: 45_000) {
            let now = Date()
            let frames = LocalRadar.make(data)
            let entries = stride(from: 0, through: 60, by: 15).compactMap { minute -> SkyEntry? in
                let t = now.addingTimeInterval(Double(minute)*60)
                guard let frame = frames.min(by: { abs($0.time.timeIntervalSince(t)) < abs($1.time.timeIntervalSince(t)) }),
                      abs(frame.time.timeIntervalSince(t)) <= 150 else { return nil }
                let a = snap.point(for: frame.corners[0])
                let b = snap.point(for: frame.corners[3])
                let c = snap.point(for: frame.corners[1])
                var entry = SkyEntry(date: t, days: base.days, place: base.place, threshold: base.threshold, now: base.now, message: base.message)
                entry.current = base.current
                entry.nowcast = data.nowcast
                entry.fetched = base.fetched
                entry.radarTime = frame.time
                entry.radar = UIGraphicsImageRenderer(size: snap.image.size).image { context in
                    snap.image.draw(at: .zero)
                    context.cgContext.concatenate(CGAffineTransform(a: b.x-a.x,b: b.y-a.y,c: c.x-a.x,d: c.y-a.y,tx: a.x,ty: a.y))
                    UIImage(cgImage: frame.image).draw(in: CGRect(x: 0,y: 0,width: 1,height: 1), blendMode: .normal, alpha: 0.85)
                }
                return entry
            }
            if let first = entries.first, first.date == now { return entries }
        }
        guard let idx = await RainViewer.load(), let last = idx.past.last else { return [base] }
        let z = 7
        let t0 = RainViewer.tile(lat: lat, lon: lon, z: z)
        let tiles = await withTaskGroup(of: (Int, Int, CGImage?).self) { g -> [(x: Int, y: Int, img: CGImage)] in
            for dy in -1...1 { for dx in -1...1 {
                let x = t0.x + dx, y = t0.y + dy
                g.addTask { (x, y, await RainViewer.tileData(idx.host, last, x: x, y: y, z: z)) }
            } }
            var out: [(x: Int, y: Int, img: CGImage)] = []
            for await (x, y, img) in g { if let img { out.append((x: x, y: y, img: img)) } }
            return out
        }
        let wind = base.now.map { (max(0, $0.wind * 1.35), ($0.windDir + 180) * .pi / 180) } ?? (0, 55 * .pi / 180)
        let fallback: (east: Double, north: Double) = (wind.0 * sin(wind.1), wind.0 * cos(wind.1))
        let motion = RainViewer.savedMotion() ?? fallback
        let now = Date()
        return stride(from: 0, through: 60, by: 15).map { m -> SkyEntry in
            let t = now.addingTimeInterval(Double(m) * 60)
            let mins = max(0, t.timeIntervalSince(last.time) / 60)
            let dLat = motion.north * mins / 60 / 111.32
            let dLon = motion.east * mins / 60 / (111.32 * cos(lat * .pi / 180))
            var e = SkyEntry(date: t, days: base.days, place: base.place, threshold: base.threshold, now: base.now, message: base.message)
            e.nowcast = base.nowcast
            e.current = base.current
            e.fetched = base.fetched
            e.radar = compose(snap, tiles: tiles, z: z, shift: (lat: dLat, lon: dLon), center: center)
            e.radarTime = t
            return e
        }
    }

    private func radarSize(_ context: Context) -> CGSize {
        let d = context.displaySize
        if context.family == .systemSmall { return d }
        let h = d.height - 24
        return context.family == .systemLarge ? CGSize(width: floor((d.width - 24) * 0.42), height: h) : CGSize(width: h, height: h)
    }

    private func snapshot(lat: Double, lon: Double, size: CGSize) async -> MKMapSnapshotter.Snapshot? {
        let o = MKMapSnapshotter.Options()
        let meters = 90_000.0
        o.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                      latitudinalMeters: meters, longitudinalMeters: meters * size.width / max(1, size.height))
        o.size = size
        o.scale = 2
        o.mapType = .mutedStandard
        o.pointOfInterestFilter = .excludingAll
        o.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        return try? await MKMapSnapshotter(options: o).start()
    }

    private func compose(_ s: MKMapSnapshotter.Snapshot, tiles: [(x: Int, y: Int, img: CGImage)], z: Int,
                         shift: (lat: Double, lon: Double), center: CLLocationCoordinate2D) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 2
        return UIGraphicsImageRenderer(size: s.image.size, format: fmt).image { ctx in
            s.image.draw(at: .zero)
            let cg = ctx.cgContext
            cg.saveGState()
            cg.setAlpha(0.85)
            cg.interpolationQuality = .medium
            for t in tiles {
                let nw = RainViewer.corner(x: t.x, y: t.y, z: z), se = RainViewer.corner(x: t.x + 1, y: t.y + 1, z: z)
                let a = s.point(for: CLLocationCoordinate2D(latitude: nw.latitude + shift.lat, longitude: nw.longitude + shift.lon))
                let b = s.point(for: CLLocationCoordinate2D(latitude: se.latitude + shift.lat, longitude: se.longitude + shift.lon))
                UIImage(cgImage: t.img).draw(in: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
            }
            cg.restoreGState()
            let p = s.point(for: center)
            cg.setFillColor(UIColor.white.cgColor)
            cg.fillEllipse(in: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
            cg.setFillColor(UIColor.systemBlue.cgColor)
            cg.fillEllipse(in: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
        }
    }
}

struct ComboWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SkyEntry
    let param: WxParam

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                WidgetHeader(entry: entry, title: family == .systemLarge ? param.title : "")
                if entry.days.isEmpty {
                    Spacer()
                    Text(entry.message ?? "Lade …").font(.system(size: 12)).foregroundStyle(Theme.dim)
                    Spacer()
                } else {
                    FillingMatrix(days: entry.days, param: param, threshold: entry.threshold, numbers: family == .systemLarge)
                }
            }
            ZStack(alignment: .topLeading) {
                if let img = entry.radar {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Color.black.opacity(0.25)
                    Text("Radar …").font(.system(size: 11)).foregroundStyle(Theme.dim).padding(6)
                }
                if let t = entry.radarTime {
                    Text(Fmt.hm.string(from: t)).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white).fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                        .padding(5)
                }
            }
            .frame(width: radarWidth)
            .frame(maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(12)
        .containerBackground(for: .widget) { Color(hex: 0x335676) }
    }

    private var radarWidth: CGFloat? {
        guard let img = entry.radar else { return family == .systemLarge ? 140 : 120 }
        return img.size.width
    }
}

// MARK: - Widgets

struct RainProbWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkyRainProb", provider: MatrixProvider()) { MatrixWidgetView(entry: $0, param: .prob) }
            .configurationDisplayName("Regenwahrscheinlichkeit")
            .description("DWD-Matrix: Tage × Stunden.")
            .supportedFamilies([.systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}

struct PrecipWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkyPrecip", provider: MatrixProvider()) { MatrixWidgetView(entry: $0, param: .precip) }
            .configurationDisplayName("Niederschlagsmenge")
            .description("DWD-Matrix: Tage × Stunden.")
            .supportedFamilies([.systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}

struct TempWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkyTemp", provider: MatrixProvider()) { MatrixWidgetView(entry: $0, param: .temp) }
            .configurationDisplayName("Temperatur")
            .description("DWD-Matrix: Tage × Stunden.")
            .supportedFamilies([.systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}

struct SkyStateWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkyState", provider: MatrixProvider()) { MatrixWidgetView(entry: $0, param: .sky) }
            .configurationDisplayName("Wetterzustand")
            .description("DWD-Matrix: Tage × Stunden.")
            .supportedFamilies([.systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}

struct ComboRainWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkyComboRain", provider: ComboProvider()) { ComboWidgetView(entry: $0, param: .prob) }
            .configurationDisplayName("Matrix + Radar")
            .description("Links Regenwahrscheinlichkeit, rechts das Regenradar (zeigt die nächste Stunde in Viertelstunden).")
            .supportedFamilies([.systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}

struct ComboStateWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkyComboState", provider: ComboProvider()) { ComboWidgetView(entry: $0, param: .sky) }
            .configurationDisplayName("Wetterzustand + Radar")
            .description("Links der Wetterzustand, rechts das Regenradar.")
            .supportedFamilies([.systemMedium, .systemLarge])
            .contentMarginsDisabled()
    }
}

@main
struct SkyWidgets: WidgetBundle {
    var body: some Widget {
        RainProbWidget()
        PrecipWidget()
        TempWidget()
        SkyStateWidget()
        ComboRainWidget()
        ComboStateWidget()
        LockWidget()
        RainLiveActivity()
        SmallWidgets().body
    }
}
