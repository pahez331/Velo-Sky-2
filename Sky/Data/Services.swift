import Foundation
import CoreLocation
import UserNotifications
import BackgroundTasks
#if canImport(ActivityKit)
import ActivityKit
#endif

// MARK: - Orte (Zuhause, Arbeit, eigene)

struct Place: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var address: String
    var lat: Double?
    var lon: Double?
    var coordinate: CLLocationCoordinate2D? { lat.flatMap { la in lon.map { CLLocationCoordinate2D(latitude: la, longitude: $0) } } }
}

enum PlaceBook {
    private static let key = "places.v1"
    static let homeID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let workID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

    static func load() -> [Place] {
        if let d = UserDefaults.standard.data(forKey: key), let p = try? JSONDecoder().decode([Place].self, from: d), !p.isEmpty { return p }
        return [Place(id: homeID, name: "Zuhause", address: ""),
                Place(id: workID, name: "Arbeit", address: "")]
    }

    static func save(_ p: [Place]) {
        if let d = try? JSONEncoder().encode(p) { UserDefaults.standard.set(d, forKey: key) }
    }

    /// Koordinate besorgen (einmal nachschlagen, dann gespeichert)
    static func resolve(_ place: Place) async -> Place {
        if place.coordinate != nil { return place }
        guard let loc = try? await CLGeocoder().geocodeAddressString(place.address).first?.location else { return place }
        var p = place
        p.lat = loc.coordinate.latitude; p.lon = loc.coordinate.longitude
        var all = load()
        if let i = all.firstIndex(where: { $0.id == p.id }) { all[i] = p; save(all) }
        return p
    }
}

// MARK: - Zwischenspeicher (offline sofort Daten zeigen)

struct CacheSnapshot: Codable {
    var hours: [HourPoint]
    var trend: [HourPoint]
    var current: CurrentWeather?
    var warnings: [Warning]
    var stationName: String?
    var stationDistance: Double?
    var place: String
    var lat: Double
    var lon: Double
    var saved: Date
}

enum Cache {
    private static var url: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("velosky-cache.json")
    }
    static func save(_ s: CacheSnapshot) {
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: url, options: .atomic) }
    }
    static func load() -> CacheSnapshot? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CacheSnapshot.self, from: d)
    }
}

// MARK: - Regenfenster aus dem Radar

struct RainWindow: Equatable {
    let start: Date
    let end: Date?
    let peak: Double
    let ongoing: Bool

    static func from(_ pts: [NowcastPoint], limit: Double = Rain.limit) -> RainWindow? {
        let now = Date()
        let fut = pts.filter { $0.time >= now.addingTimeInterval(-150) }
        guard let si = fut.firstIndex(where: { $0.mmPerHour >= limit }) else { return nil }
        let rest = fut[si...]
        let ei = rest.firstIndex(where: { $0.mmPerHour < limit })
        let peak = (ei.map { Array(fut[si..<$0]) } ?? Array(rest)).map(\.mmPerHour).max() ?? 0
        return RainWindow(start: fut[si].time, end: ei.map { fut[$0].time }, peak: peak, ongoing: si == 0)
    }
}

// MARK: - Mitteilungen

enum Notify {
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func post(id: String, title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    /// „Regen in 15 Min.“ – höchstens einmal pro Regenereignis
    static func rainIfNeeded(_ w: RainWindow?, place: String) {
        guard UserDefaults.standard.bool(forKey: "notifyRain"), let w, !w.ongoing else { return }
        let mins = Int(w.start.timeIntervalSinceNow / 60)
        guard mins >= 0, mins <= 35 else { return }
        let last = UserDefaults.standard.double(forKey: "notifyRain.last")
        guard abs(w.start.timeIntervalSince1970 - last) > 45 * 60 else { return }
        UserDefaults.standard.set(w.start.timeIntervalSince1970, forKey: "notifyRain.last")
        let until = w.end.map { " bis \(Fmt.hm.string(from: $0))" } ?? ""
        post(id: "rain-\(Int(w.start.timeIntervalSince1970))", title: "Regen in \(max(5, mins)) Min.",
             body: "\(Analyst.intensity(w.peak)) in \(place)\(until).")
    }
}

// MARK: - Pendeln

struct Commute {
    enum Direction { case toWork, toHome }
    let direction: Direction
    let departure: Date
    let from: Place
    let to: Place

    var title: String { direction == .toWork ? "Fahrt zur Arbeit" : "Heimfahrt" }

    /// Nächste Fahrt (heute oder morgen), Zeiten in Minuten nach Mitternacht
    static func next(places: [Place], workMinutes: Int, homeMinutes: Int, now: Date = Date()) -> Commute? {
        guard let home = places.first(where: { $0.id == PlaceBook.homeID }),
              let work = places.first(where: { $0.id == PlaceBook.workID }) else { return nil }
        let cal = Fmt.calendar
        let day0 = cal.startOfDay(for: now)
        var options: [Commute] = []
        for d in 0...1 {
            let day = day0.addingTimeInterval(Double(d) * 86400)
            if cal.isDateInWeekend(day) { continue }
            options.append(Commute(direction: .toWork, departure: day.addingTimeInterval(Double(workMinutes) * 60), from: home, to: work))
            options.append(Commute(direction: .toHome, departure: day.addingTimeInterval(Double(homeMinutes) * 60), from: work, to: home))
        }
        return options.filter { $0.departure > now.addingTimeInterval(-20 * 60) }.min { $0.departure < $1.departure }
    }

    struct Verdict { let text: String; let warn: Bool }

    /// Einschätzung für die Abfahrtsstunde an Start und Ziel
    static func verdict(start: HourPoint?, end: HourPoint?) -> Verdict {
        let pts = [start, end].compactMap { $0 }
        guard !pts.isEmpty else { return Verdict(text: "Keine Daten", warn: false) }
        let prob = pts.compactMap(\.prob).max() ?? 0
        let rain = pts.map(\.precip).max() ?? 0
        let minT = pts.map(\.temp).min() ?? 5
        let gust = pts.map(\.gust).max() ?? 0
        var parts: [String] = []
        var warn = false
        if pts.contains(where: \.isThunder) { parts.append("Gewitter"); warn = true }
        if rain >= 0.3 || prob >= 50 { parts.append("Regen (\(Int(prob)) %)"); warn = true }
        else if prob >= 30 { parts.append("vielleicht Schauer (\(Int(prob)) %)") }
        if minT <= 1 && (rain > 0 || prob >= 30) { parts.append("Glättegefahr"); warn = true }
        else if minT <= 0 { parts.append("Frost") ; warn = true }
        if gust >= 55 { parts.append("Böen \(Int(gust)) km/h"); warn = true }
        return Verdict(text: parts.isEmpty ? "Trocken, \(Fmt.temp(minT))" : parts.joined(separator: " · "), warn: warn)
    }
}

// MARK: - Live-Aktivität

enum LiveRain {
    static func update(_ w: RainWindow?, nowcast: [NowcastPoint], place: String) async {
        #if canImport(ActivityKit)
        guard UserDefaults.standard.object(forKey: "liveActivity") == nil || UserDefaults.standard.bool(forKey: "liveActivity") else {
            await endAll(); return
        }
        let running = Activity<RainAttributes>.activities
        guard let w, w.start.timeIntervalSinceNow < 60 * 60 else { await endAll(); return }
        let now = Date()
        let next = nowcast.filter { $0.time >= now.addingTimeInterval(-150) }.prefix(13)
        var state = RainAttributes.ContentState(start: w.start, end: w.end, peak: w.peak, raining: w.ongoing)
        state.bars = next.map { (($0.mmPerHour * 10).rounded() / 10) }
        state.barsStart = next.first?.time ?? now
        let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(30 * 60))
        if let a = running.first {
            await a.update(content)
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            _ = try? Activity.request(attributes: RainAttributes(place: place), content: content, pushType: nil)
        }
        #endif
    }

    static func endAll() async {
        #if canImport(ActivityKit)
        for a in Activity<RainAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
        #endif
    }
}

// MARK: - Hintergrund-Aktualisierung

enum BackgroundRefresh {
    static let id = "de.patrick.velosky.refresh"

    static func schedule() {
        let r = BGAppRefreshTaskRequest(identifier: id)
        r.earliestBeginDate = Date().addingTimeInterval(20 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    /// Kurzer Lauf im Hintergrund: Radar am Ort prüfen, ggf. Mitteilung + Live-Aktivität, Pendel-Warnung
    static func run() async {
        schedule()
        let s = Shared.read()
        if let r = try? await DWD.radar(lat: s.lat, lon: s.lon, distance: 6000, packed: false) {
            let w = RainWindow.from(r.nowcast)
            Notify.rainIfNeeded(w, place: s.place)
            await LiveRain.update(w, nowcast: r.nowcast, place: s.place)
        }
        await commuteCheck()
    }

    static func commuteCheck() async {
        let d = UserDefaults.standard
        guard d.bool(forKey: "notifyCommute") else { return }
        let places = PlaceBook.load()
        let work = d.object(forKey: "commute.work") as? Int ?? 450
        let home = d.object(forKey: "commute.home") as? Int ?? 1020
        guard let c = Commute.next(places: places, workMinutes: work, homeMinutes: home) else { return }
        let lead = c.departure.timeIntervalSinceNow
        guard lead > 0, lead < 100 * 60 else { return }
        let key = "notifyCommute.\(Int(c.departure.timeIntervalSince1970))"
        guard !d.bool(forKey: key) else { return }
        let from = await PlaceBook.resolve(c.from), to = await PlaceBook.resolve(c.to)
        func hour(_ p: Place) async -> HourPoint? {
            guard let co = p.coordinate, let f = try? await DWD.forecast(lat: co.latitude, lon: co.longitude) else { return nil }
            return f.hours.last { $0.time <= c.departure } ?? f.hours.first
        }
        let v = Commute.verdict(start: await hour(from), end: await hour(to))
        guard v.warn else { return }
        d.set(true, forKey: key)
        Notify.post(id: key, title: "\(c.title) \(Fmt.hm.string(from: c.departure))", body: v.text)
    }
}
