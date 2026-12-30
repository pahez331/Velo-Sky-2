import Foundation
import CoreLocation
import SwiftUI
import WidgetKit
import MapKit

/// Standort: einmalig, auf ~100 m genau (spart Akku). Straße + Hausnummer für die Kopfzeile.
final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var coordinate: CLLocationCoordinate2D = Shared.home
    @Published var placeName: String = "Berlin"
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func update() async {
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            self.continuation = c
            if status == .notDetermined { manager.requestWhenInUseAuthorization() } else { manager.requestLocation() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in self?.finish() }
        }
    }

    /// Feste Adresse statt GPS
    func use(address: String) async {
        guard let mark = try? await CLGeocoder().geocodeAddressString(address).first, let loc = mark.location else { return }
        await MainActor.run {
            coordinate = loc.coordinate
            placeName = Self.name(mark)
        }
    }

    static func name(_ m: CLPlacemark) -> String {
        if let street = m.thoroughfare {
            return [street, m.subThoroughfare].compactMap { $0 }.joined(separator: " ")
        }
        return m.locality ?? "Mein Ort"
    }

    private func finish() { continuation?.resume(); continuation = nil }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        case .denied, .restricted: finish()
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { finish(); return }
        DispatchQueue.main.async { self.coordinate = loc.coordinate }
        CLGeocoder().reverseGeocodeLocation(loc) { [weak self] marks, _ in
            DispatchQueue.main.async {
                if let m = marks?.first { self?.placeName = Self.name(m) }
                self?.finish()
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { finish() }
}

/// Prüft, wie gut die Regenwahrscheinlichkeit hier stimmt: vorhergesagte % ↔ gemessener Regen
enum Calibration {
    private static let predKey = "calib.pred.v1"     // Stunde → vorhergesagte %
    private static let statKey = "calib.stats.v1"    // Klasse (0…9) → [Fälle, davon Regen]

    static func remember(_ hours: [HourPoint]) {
        var pred = UserDefaults.standard.dictionary(forKey: predKey) as? [String: Double] ?? [:]
        let now = Date()
        for h in hours where h.time > now && h.time < now.addingTimeInterval(6 * 3600) && h.source == .mosmix {
            if let p = h.prob { pred[key(h.time)] = p }
        }
        UserDefaults.standard.set(pred, forKey: predKey)
    }

    /// Gemessene Stunden gegen die gemerkte Vorhersage prüfen
    static func verify(_ hours: [HourPoint]) {
        var pred = UserDefaults.standard.dictionary(forKey: predKey) as? [String: Double] ?? [:]
        var stats = UserDefaults.standard.dictionary(forKey: statKey) as? [String: [Int]] ?? [:]
        for h in hours where h.source == .observed {
            let k = key(h.time)
            guard let p = pred[k] else { continue }
            let bucket = String(min(9, Int(p / 10)))
            var s = stats[bucket] ?? [0, 0]
            s[0] += 1
            if h.precip >= 0.1 { s[1] += 1 }
            stats[bucket] = s
            pred.removeValue(forKey: k)
        }
        let cutoff = Date().addingTimeInterval(-86400)
        pred = pred.filter { (Fmt.iso.date(from: $0.key) ?? .distantPast) > cutoff }
        UserDefaults.standard.set(pred, forKey: predKey)
        UserDefaults.standard.set(stats, forKey: statKey)
    }

    private static func key(_ d: Date) -> String { Fmt.iso.string(from: d) }

    struct Row: Identifiable { let id: Int; let range: String; let cases: Int; let rainShare: Double? }

    static func rows() -> [Row] {
        let stats = UserDefaults.standard.dictionary(forKey: statKey) as? [String: [Int]] ?? [:]
        return (0...9).map { b in
            let s = stats[String(b)] ?? [0, 0]
            return Row(id: b, range: "\(b * 10)–\(b * 10 + 10) %", cases: s[0],
                       rainShare: s[0] > 0 ? Double(s[1]) / Double(s[0]) : nil)
        }
    }

    /// Kleinste Klasse, ab der es hier in mindestens der Hälfte der Fälle geregnet hat (mind. 8 Fälle)
    static func suggestedThreshold() -> Int? {
        rows().first { $0.cases >= 8 && ($0.rainShare ?? 0) >= 0.5 }.map { $0.id * 10 }
    }

    static var totalCases: Int { rows().map(\.cases).reduce(0, +) }

    // MARK: Temperatur: vorhergesagt ↔ gemessen
    private static let tPredKey = "calib.tpred.v1"   // Stunde → vorhergesagte °C (3–6 h vorher)
    private static let tErrKey = "calib.terr.v1"     // [Zeitpunkt, Abweichung]

    static func rememberTemps(_ hours: [HourPoint]) {
        var pred = UserDefaults.standard.dictionary(forKey: tPredKey) as? [String: Double] ?? [:]
        let now = Date()
        for h in hours where h.source == .mosmix && h.time > now.addingTimeInterval(3 * 3600) && h.time < now.addingTimeInterval(6 * 3600) {
            if pred[key(h.time)] == nil { pred[key(h.time)] = h.temp }
        }
        UserDefaults.standard.set(pred, forKey: tPredKey)
    }

    static func verifyTemps(_ hours: [HourPoint]) {
        var pred = UserDefaults.standard.dictionary(forKey: tPredKey) as? [String: Double] ?? [:]
        var errs = UserDefaults.standard.array(forKey: tErrKey) as? [[Double]] ?? []
        for h in hours where h.source == .observed {
            let k = key(h.time)
            guard let p = pred[k] else { continue }
            errs.append([h.time.timeIntervalSince1970, abs(p - h.temp)])
            pred.removeValue(forKey: k)
        }
        let cutoff = Date().addingTimeInterval(-30 * 86400).timeIntervalSince1970
        errs = errs.filter { $0.count == 2 && $0[0] > cutoff }
        pred = pred.filter { (Fmt.iso.date(from: $0.key) ?? .distantPast) > Date().addingTimeInterval(-86400) }
        UserDefaults.standard.set(pred, forKey: tPredKey)
        UserDefaults.standard.set(errs, forKey: tErrKey)
    }

    /// Mittlere Abweichung der letzten 30 Tage und Zahl der Stunden
    static func tempStats() -> (mean: Double, count: Int)? {
        let errs = (UserDefaults.standard.array(forKey: tErrKey) as? [[Double]] ?? []).filter { $0.count == 2 }
        guard errs.count >= 3 else { return nil }
        return (errs.map { $0[1] }.reduce(0, +) / Double(errs.count), errs.count)
    }
}

@MainActor
final class WeatherStore: ObservableObject {
    @Published var hours: [HourPoint] = []          // Messung + MOSMIX (Tag 1–10)
    @Published var trendHours: [HourPoint] = []     // ECMWF nach MOSMIX (Tag 11–15)
    @Published var ecmwf: [HourPoint] = []
    /// Anbieter-Vergleich (DWD, ICON-D2, MeteoSchweiz, Météo-France, ECMWF)
    @Published var consensus: Consensus?
    @Published var current: CurrentWeather?
    @Published var regionalRain: [RegionalRain] = []
    @Published var radar: RadarData?                // kleiner Ausschnitt (Übersicht, Kurzfrist)
    @Published var clouds: [CloudFrame] = []
    @Published var cloudRect: MKMapRect?
    /// Wolkenvorhersage (Satellit + Höhenwind + ICON-Bewölkung) und Großwetterlage
    @Published var cloudForecast: [CloudFrame] = []
    @Published var synoptic: SynopticField?
    /// Niederschlag aus ICON für die Zeit nach dem Radar (+2 … +12 h)
    /// Regenradar Europa (RainViewer, letzte 2 h) für Karte und Vorschau
    @Published var rainMosaic: RainMosaic?
    private var rainLoaded: Date?
    @Published var radarHistory = RadarHistory()
    @Published var localRadar: [LocalRadar] = []
    private var rainRequest: UUID?
    private var pendingRefresh = false
    /// Neuestes Satellitenbild für die kleine Karte
    @Published var miniCloud: CloudFrame?
    @Published var miniCloudRect: MKMapRect?
    @Published var stations: [StationTemp] = []
    @Published var warnings: [Warning] = []
    @Published var analysis: Analysis?
    @Published var stationName: String?
    @Published var stationDistance: Double?
    @Published var loading = false
    @Published var mapLoading = false
    @Published var errorText: String?
    @Published var lastUpdate: Date?
    /// Stand der angezeigten Daten (bei Offline-Anzeige älter als lastUpdate)
    @Published var dataTime: Date?
    @Published var offline = false
    /// Quellen, die beim letzten Laden nicht erreichbar waren
    @Published var issues: [String] = []
    @Published var viaFallback = false
    @Published var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published var places: [Place] = PlaceBook.load()
    @Published var commuteStart: HourPoint?
    @Published var commuteEnd: HourPoint?

    let location = LocationManager()
    @AppStorage("useGPS") var useGPS = true
    @AppStorage("selectedPlace") var selectedPlace = ""          // leer = Standort
    @AppStorage("probThreshold") var threshold = 20
    @AppStorage("commute.work") var workMinutes = 450             // 7:30
    @AppStorage("commute.home") var homeMinutes = 1020            // 17:00
    @AppStorage("showClouds") var showClouds = true

    private var mapLoaded: Date?

    init() {
        if let c = Cache.load() {
            hours = c.hours; trendHours = c.trend; current = c.current; warnings = c.warnings
            stationName = c.stationName; stationDistance = c.stationDistance
            location.placeName = c.place
            location.coordinate = CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon)
            dataTime = c.saved
            analysis = Analyst.analyze(hours: c.hours, ecmwf: [], nowcast: [], days: days)
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
    }

    var placeName: String { location.placeName }
    var coordinate: CLLocationCoordinate2D { location.coordinate }
    var nowcast: [NowcastPoint] { radar?.nowcast ?? [] }
    var days: [DayPoint] { (hours + trendHours).groupedByDay(limit: 15) }
    var rainWindow: RainWindow? { RainWindow.from(nowcast) }
    var commute: Commute? { Commute.next(places: places, workMinutes: workMinutes, homeMinutes: homeMinutes) }

    func refreshIfNeeded() async {
        if let last = lastUpdate, Date().timeIntervalSince(last) < 600 { return }
        await refresh()
    }

    /// Ort wählen: leer = aktueller Standort
    func select(_ id: String) async {
        rainRequest = nil
        rainLoaded = nil
        rainMosaic = nil
        regionalRain = []
        localRadar = []
        radar = nil
        selectedPlace = id
        if loading { pendingRefresh = true; return }
        await refresh()
    }

    private func locate() async {
        if selectedPlace.isEmpty {
            await location.update()
        } else if let p = places.first(where: { $0.id.uuidString == selectedPlace }) {
            let r = await PlaceBook.resolve(p)
            places = PlaceBook.load()
            if let c = r.coordinate { location.coordinate = c; location.placeName = r.name }
        } else {
            await location.update()
        }
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer {
            loading = false
            if pendingRefresh {
                pendingRefresh = false
                Task { await refresh() }
            }
        }
        await locate()
        guard !pendingRefresh else { return }
        let lat = coordinate.latitude, lon = coordinate.longitude

        async let fc = try? DWD.forecast(lat: lat, lon: lon)
        async let cur = try? DWD.current(lat: lat, lon: lon)
        async let regional = RegionalRain.fetch(lat: lat, lon: lon)
        async let rd = DWD.regionalRadar(lat: lat, lon: lon)
        async let al = DWD.warnings(lat: lat, lon: lon)
        async let ec = ECMWF.forecast(lat: lat, lon: lon)
        async let mIcon = ECMWF.model(lat: lat, lon: lon, model: "dwd_icon_seamless", days: 7)
        async let mCH = ECMWF.model(lat: lat, lon: lon, model: "meteoswiss_icon_seamless", days: 6)
        async let mFR = ECMWF.model(lat: lat, lon: lon, model: "meteofrance_seamless", days: 5)

        let f = await fc
        let c = await cur
        let w = await al
        let e = await ec
        let r = await rd
        let comparison = await regional
        guard !pendingRefresh else { return }
        let rendered = await Task.detached(priority: .userInitiated) {
            r.map(LocalRadar.make) ?? []
        }.value
        guard !pendingRefresh else { return }
        if let r {
            let key = "radar.history.v1"
            var history = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(RadarHistory.self, from: $0) } ?? RadarHistory()
            let site = String(format: "%.2f,%.2f", lat, lon)
            history.record(site: site, data: r, now: Date())
            radarHistory = history
            UserDefaults.standard.set(try? JSONEncoder().encode(history), forKey: key)
        }
        regionalRain = comparison
        localRadar = rendered
        radar = r

        var miss: [String] = []
        if c == nil { miss.append("Messwerte") }
        if r == nil { miss.append("Radar") }
        if e.isEmpty { miss.append("ECMWF") }

        guard let f else {
            miss.insert("Vorhersage", at: 0)
            issues = miss
            offline = true
            if hours.isEmpty { errorText = "DWD nicht erreichbar. Zieh nach unten, um es erneut zu versuchen." }
            return
        }
        issues = miss
        offline = false
        errorText = nil
        viaFallback = f.viaFallback
        stationName = f.stationName
        stationDistance = f.stationDistance
        if let c { current = c.0 }
        warnings = w
        ecmwf = e
        let lastMosmix = f.hours.last?.time ?? Date()
        trendHours = e.filter { $0.time > lastMosmix }
        // Stündliche Werte der ersten Stunden an das Radar angleichen → passt zum Regenbalken-Diagramm
        let models = [await mIcon, await mCH, await mFR]
        guard !pendingRefresh else { return }
        hours = Blend.apply(f.hours, nowcast: r?.nowcast ?? [], models: [models[0], e])
        lastUpdate = Date()
        dataTime = Date()

        Calibration.verify(f.hours); Calibration.remember(f.hours)
        Calibration.verifyTemps(f.hours); Calibration.rememberTemps(f.hours)
        analysis = Analyst.analyze(hours: hours, ecmwf: e, nowcast: nowcast, days: days)

        // Anbieter-Vergleich: DWD (mit Radar abgeglichen) + drei Nachbarmodelle + ECMWF
        var series: [ProviderSeries] = []
        for (i, entry) in ProviderSeries.catalog.enumerated() {
            let hs: [HourPoint]
            switch entry.id {
            case "dwd": hs = Blend.apply(f.hours, nowcast: nowcast).filter { $0.source != .observed }
            case "ec": hs = e
            default: hs = models[i - 1]
            }
            if !hs.isEmpty { series.append(ProviderSeries(id: entry.id, name: entry.name, color: entry.color, hours: hs)) }
        }
        ProviderSkill.verify(observed: f.hours)
        ProviderSkill.remember(series)
        consensus = series.count >= 2 ? Consensus.make(series, weights: ProviderSkill.rates()) : nil
        if models.contains(where: \.isEmpty) { issues.append("Vergleichsmodelle") }

        Cache.save(CacheSnapshot(hours: hours, trend: trendHours, current: current, warnings: warnings,
                                 stationName: stationName, stationDistance: stationDistance, place: placeName,
                                 lat: lat, lon: lon, saved: Date()))
        Shared.write(SharedState(lat: lat, lon: lon, place: placeName, threshold: threshold))
        WidgetCenter.shared.reloadAllTimelines()

        Notify.rainIfNeeded(rainWindow, place: placeName)
        await LiveRain.update(rainWindow, nowcast: nowcast, place: placeName)
        BackgroundRefresh.schedule()

        await loadCommute()
        let mr = Satellite.rect(around: coordinate)
        async let mc = miniCloudFrame(mr)
        stations = await DWD.stationTemps(lat: lat, lon: lon)
        if let m = await mc { miniCloud = m; miniCloudRect = mr }
        if localRadar.isEmpty || rainMosaic != nil { await loadRain(force: true) }
        if mapLoaded != nil { mapLoaded = nil; await loadMapIfNeeded() }
    }

    /// Regenradar Europa (RainViewer) – höchstens alle 5 Min. neu
    func loadRain(force: Bool = false) async {
        if !force, let t = rainLoaded, Date().timeIntervalSince(t) < 5 * 60 { return }
        guard rainRequest == nil || force else { return }
        let request = UUID()
        rainRequest = request
        defer { if rainRequest == request { rainRequest = nil } }
        let c = coordinate, w = current?.wind ?? 0, d = current?.windDir ?? 235, nc = nowcast
        let m = await Task.detached(priority: .userInitiated) { () -> RainMosaic? in
            async let st = Steering.load(lat: c.latitude, lon: c.longitude)
            guard let idx = await RainViewer.load() else { return nil }
            return await RainMosaic.load(idx, around: c, windKmh: w, windFrom: d, steering: await st, nowcast: nc)
        }.value
        guard rainRequest == request, c.latitude == coordinate.latitude, c.longitude == coordinate.longitude else { return }
        if let m { rainMosaic = m; rainLoaded = Date(); issues.removeAll { $0 == "Radar Europa" }; RainViewer.saveMotion(east: m.east, north: m.north) }
        else if rainMosaic == nil, !issues.contains("Radar Europa") { issues.append("Radar Europa") }
    }

    /// Satellitenbilder Europa und Großwetterlage erst laden, wenn die Karte geöffnet wird
    private func loadFallbackIfNeeded() async {
        if localRadar.isEmpty { await loadRain() }
    }

    func loadMapIfNeeded() async {
        if let t = mapLoaded, Date().timeIntervalSince(t) < 5 * 60 { return }
        guard !mapLoading else { return }
        mapLoading = true
        defer { mapLoading = false }
        let eu = Satellite.europe
        async let rain: Void = loadFallbackIfNeeded()
        async let cl = cloudFrames(eu)
        async let fd = SynopticField.load()
        let frames = await cl
        let field = await fd
        await rain
        if !frames.isEmpty { cloudRect = eu; clouds = frames; issues.removeAll { $0 == "Satellit" } }
        else if showClouds, !issues.contains("Satellit") { issues.append("Satellit") }
        synoptic = field
        if field == nil, !issues.contains("Großwetterlage") { issues.append("Großwetterlage") }
        if let field, let last = frames.last {
            let until = Date().addingTimeInterval(2 * 3600 + 15 * 60)
            let made = await Task.detached(priority: .userInitiated) {
                CloudForecaster.make(base: last, rect: eu, field: field, until: until)
            }.value
            cloudForecast = made
        }
        mapLoaded = Date()
    }

    private func miniCloudFrame(_ r: MKMapRect) async -> CloudFrame? {
        showClouds ? await Satellite.latest(rect: r) : nil
    }

    private func cloudFrames(_ cr: MKMapRect) async -> [CloudFrame] {
        showClouds ? await Satellite.frames(rect: cr, px: 1400) : []
    }

    func loadCommute() async {
        guard let c = commute else { commuteStart = nil; commuteEnd = nil; return }
        let from = await PlaceBook.resolve(c.from), to = await PlaceBook.resolve(c.to)
        places = PlaceBook.load()
        func hour(_ p: Place) async -> HourPoint? {
            guard let co = p.coordinate else { return nil }
            let list: [HourPoint]
            if abs(co.latitude - coordinate.latitude) < 0.02 && abs(co.longitude - coordinate.longitude) < 0.02 { list = hours }
            else { list = (try? await DWD.forecast(lat: co.latitude, lon: co.longitude))?.hours ?? [] }
            return list.last { $0.time <= c.departure } ?? list.first
        }
        commuteStart = await hour(from)
        commuteEnd = await hour(to)
    }

    func savePlaces(_ p: [Place]) {
        PlaceBook.save(p)
        places = p
    }

    func thresholdChanged() {
        Shared.write(SharedState(lat: coordinate.latitude, lon: coordinate.longitude, place: placeName, threshold: threshold))
        WidgetCenter.shared.reloadAllTimelines()
    }

    var today: DayPoint? { days.first }

    /// Wetter jetzt – eine Quelle für Kachel, Hintergrund und Symbol:
    /// das Radar am Ort entscheidet, ob es regnet; sonst gilt die Messstation.
    var nowState: (condition: String, icon: String) {
        let now = Date()
        let station = (current?.condition ?? nowHour?.condition ?? "dry", current?.icon ?? nowHourIcon)
        guard let n = nowcast.min(by: { abs($0.time.timeIntervalSince(now)) < abs($1.time.timeIntervalSince(now)) }),
              abs(n.time.timeIntervalSince(now)) < 10 * 60 else { return station }
        let temp = current?.temp ?? nowHour?.temp ?? 5
        if n.mmPerHour >= Rain.limit {
            if station.0 == "thunderstorm" || station.0 == "hail" { return station }
            return temp <= 0.5 ? ("snow", "snow") : ("rain", "rain")
        }
        if ["rain", "sleet", "snow", "hail", "thunderstorm"].contains(station.0) {
            let cloud = nowHour?.cloud ?? 100
            return ("dry", cloud >= 80 ? "cloudy" : (isNight ? "partly-cloudy-night" : "partly-cloudy-day"))
        }
        return station
    }

    var backgroundCondition: String { nowState.condition }

    var nowHour: HourPoint? {
        let start = Fmt.calendar.dateInterval(of: .hour, for: Date())?.start ?? Date()
        return hours.first { $0.time >= start }
    }

    /// Punkte in der Matrix: Einigkeit der Anbieter, sonst die eigene Einschätzung
    var dayConfidence: [Int] {
        let own = analysis?.dayConfidence ?? []
        let byDate = Dictionary((consensus?.days ?? []).map { ($0.date, $0.confidence) }, uniquingKeysWith: { a, _ in a })
        return days.enumerated().map { i, d in byDate[d.date] ?? (i < own.count ? own[i] : 60) }
    }

    var nowHourIcon: String { nowHour?.icon ?? "cloudy" }

    /// Nach Sonnenuntergang (Sonnenstand am Ort)
    var isNight: Bool { Sun.isNight(lat: coordinate.latitude, lon: coordinate.longitude) }

    /// Luftdrucktendenz der letzten 3 h (hPa)
    var pressureTrend: Double? {
        let now = Date()
        guard let p0 = hours.last(where: { $0.time <= now && $0.pressure != nil })?.pressure,
              let p3 = hours.last(where: { $0.time <= now.addingTimeInterval(-3 * 3600) && $0.pressure != nil })?.pressure
        else { return nil }
        return p0 - p3
    }
}

/// Open-Meteo liefert die Menge der jeweils vorangehenden Viertelstunde.
struct RegionalRain {
    let end: Date
    let wet: [String]
    let dry: [String]

    static func fetch(lat: Double, lon: Double) async -> [RegionalRain] {
        let models = [("icon_d2","DWD"), ("meteofrance_arome_france_hd","FR"),
                      ("meteoswiss_icon_ch1","CH"), ("knmi_harmonie_arome_europe","KNMI")]
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [.init(name:"latitude",value:String(lat)), .init(name:"longitude",value:String(lon)),
                        .init(name:"minutely_15",value:"precipitation"), .init(name:"forecast_minutely_15",value:"10"),
                        .init(name:"timeformat",value:"unixtime"), .init(name:"models",value:models.map { $0.0 }.joined(separator:","))]
        struct Response: Decodable { let minutely_15: [String:[Double?]] }
        guard let url = c.url, let (data,_) = try? await URLSession.shared.data(for: URLRequest(url:url,timeoutInterval:10)),
              let values = try? JSONDecoder().decode(Response.self,from:data).minutely_15,
              let times = values["time"] else { return [] }
        return times.indices.compactMap { i in
            guard let stamp = times[i] else { return nil }
            var wet = [String](), dry = [String]()
            for (key,name) in models {
                guard let amounts = values["precipitation_"+key], i < amounts.count,
                      let mm = amounts[i], mm >= 0 else { continue }
                if mm * 4 >= Rain.limit { wet.append(name) } else { dry.append(name) }
            }
            guard wet.count + dry.count >= 2 else { return nil }
            return RegionalRain(end:Date(timeIntervalSince1970:stamp),wet:wet,dry:dry)
        }
    }
}
